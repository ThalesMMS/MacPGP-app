import Foundation
import RNPKit

@MainActor
@Observable
final class KeyServerService {
    private(set) var isSearching = false
    private(set) var isUploading = false
    private(set) var isFetching = false
    private(set) var lastError: KeyServerError?
    private(set) var searchResults: [KeySearchResult] = []

    private let urlSession: URLSession
    private var currentTask: URLSessionTask?
    private var activeSearchID: UUID?

    init(configuration: URLSessionConfiguration = .default) {
        self.urlSession = URLSession(configuration: configuration)
    }

    // MARK: - Transport Security

    /// Enforces MacPGP's insecure-transport policy at the service boundary so that an
    /// enabled server toggle alone can never trigger a plaintext request:
    /// - Secure (HKPS/HTTPS) servers are always allowed.
    /// - Insecure (HKP/HTTP) search/fetch/refresh requires an explicit opt-in
    ///   (`server.allowInsecure`).
    /// - Uploading key material over insecure transport is always prohibited,
    ///   regardless of the opt-in.
    private func ensureTransportAllowed(for server: KeyServerConfig, isUpload: Bool) throws {
        guard !server.isSecure else { return }

        let error: KeyServerError
        if isUpload {
            error = .insecureUploadProhibited(host: server.hostname)
        } else if server.allowInsecure {
            return
        } else {
            error = .insecureTransportNotAllowed(host: server.hostname)
        }

        lastError = error
        throw error
    }

    /// Maps a transport-layer error to a typed `KeyServerError`, so an actual
    /// request timeout surfaces the `.timeout` case (and its recovery copy)
    /// rather than a generic `.networkError`.
    private nonisolated static func mapTransportError(_ error: Error) -> KeyServerError {
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return .timeout
        }
        return .networkError(underlying: error)
    }

    // MARK: - Search Operations

    func search(query: String, on server: KeyServerConfig) async throws -> [KeySearchResult] {
        guard !query.isEmpty else { return [] }

        try ensureTransportAllowed(for: server, isUpload: false)

        let searchID = UUID()
        activeSearchID = searchID
        isSearching = true
        lastError = nil
        defer { finishSearch(searchID) }

        // Build search URL using HKP protocol
        guard let searchURL = buildSearchURL(query: query, server: server) else {
            throw KeyServerError.invalidURL
        }

        var request = URLRequest(url: searchURL)
        request.timeoutInterval = server.timeout

        do {
            let (data, response) = try await urlSession.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw KeyServerError.invalidResponse
            }

            guard (200...299).contains(httpResponse.statusCode) else {
                if httpResponse.statusCode == 404 {
                    throw KeyServerError.keyNotFound
                }
                throw KeyServerError.serverError(statusCode: httpResponse.statusCode)
            }

            let results = try await Self.parseSearchResults(data)
            if isCurrentSearch(searchID) {
                searchResults = results
            }
            return results

        } catch let error as KeyServerError {
            if isCurrentSearch(searchID) {
                lastError = error
            }
            throw error
        } catch {
            let wrappedError = Self.mapTransportError(error)
            if isCurrentSearch(searchID) {
                lastError = wrappedError
            }
            throw wrappedError
        }
    }

    private func isCurrentSearch(_ searchID: UUID) -> Bool {
        activeSearchID == searchID
    }

    private func finishSearch(_ searchID: UUID) {
        guard isCurrentSearch(searchID) else { return }
        isSearching = false
        activeSearchID = nil
    }

    // MARK: - Fetch Operations

    func fetchKey(fingerprint: String, from server: KeyServerConfig) async throws -> Data {
        try ensureTransportAllowed(for: server, isUpload: false)

        isFetching = true
        lastError = nil
        defer { isFetching = false }

        guard let fetchURL = buildFetchURL(fingerprint: fingerprint, server: server) else {
            throw KeyServerError.invalidURL
        }

        var request = URLRequest(url: fetchURL)
        request.timeoutInterval = server.timeout

        do {
            let (data, response) = try await urlSession.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw KeyServerError.invalidResponse
            }

            guard (200...299).contains(httpResponse.statusCode) else {
                if httpResponse.statusCode == 404 {
                    throw KeyServerError.keyNotFound
                }
                throw KeyServerError.serverError(statusCode: httpResponse.statusCode)
            }

            return data

        } catch let error as KeyServerError {
            lastError = error
            throw error
        } catch {
            let wrappedError = Self.mapTransportError(error)
            lastError = wrappedError
            throw wrappedError
        }
    }

    func fetchKey(keyID: String, from server: KeyServerConfig) async throws -> Data {
        return try await fetchKey(fingerprint: keyID, from: server)
    }

    /// Fetches a key and binds it to the search result the user selected: the
    /// returned material must contain a key whose fingerprint matches
    /// `expectedFingerprint`. Returns the armored public key of only the matching
    /// key, so a server response that bundles or substitutes keys cannot import
    /// anything the user did not select. Throws `.fingerprintMismatch` otherwise.
    func fetchValidatedKey(matching expectedFingerprint: String, from server: KeyServerConfig) async throws -> Data {
        // 32-bit short key IDs are trivially collidable, so they can never bind
        // a response to the selected key (issue #172).
        guard Self.normalizeFingerprint(expectedFingerprint).count >= Self.minimumKeyIDHexLength else {
            lastError = .ambiguousKeyID
            throw KeyServerError.ambiguousKeyID
        }

        let data = try await fetchKey(fingerprint: expectedFingerprint, from: server)
        do {
            return try await Self.validatedKeyData(data, matching: expectedFingerprint)
        } catch let error as KeyServerError {
            lastError = error
            throw error
        }
    }

    private nonisolated static func validatedKeyData(_ data: Data, matching expectedFingerprint: String) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let keys: [Key]
            do {
                keys = try RNPKeyMaterialOperations.readKeys(from: data)
            } catch {
                throw KeyServerError.invalidResponse
            }

            let expected = normalizeFingerprint(expectedFingerprint)
            guard expected.count >= minimumKeyIDHexLength else { throw KeyServerError.ambiguousKeyID }

            guard let match = keys.first(where: { key in
                let actual = normalizeFingerprint(key.fingerprint)
                // A full fingerprint must match exactly; a 64-bit key ID (when the
                // selected result only carried one) matches as a suffix.
                if expected.count >= fullFingerprintHexLength {
                    return actual == expected
                }
                return actual.hasSuffix(expected)
            }) else {
                throw KeyServerError.fingerprintMismatch
            }

            // Re-export only the matching key (armored) so bundled extras are dropped.
            let publicKeyData = try PublicKeyExport.export(match)
            let armored = try Armor.armored(publicKeyData, as: .publicKey)
            guard let armoredData = armored.data(using: .utf8) else {
                throw KeyServerError.invalidResponse
            }
            return armoredData
        }.value
    }

    /// A 64-bit key ID. Anything shorter (32-bit short IDs) is refused.
    nonisolated static let minimumKeyIDHexLength = 16
    /// A v4 fingerprint; v6 fingerprints are longer and also match exactly.
    nonisolated static let fullFingerprintHexLength = 40

    private nonisolated static func normalizeFingerprint(_ fingerprint: String) -> String {
        fingerprint.uppercased().filter(\.isHexDigit)
    }

    // MARK: - Upload Operations

    func uploadKey(_ keyData: Data, to server: KeyServerConfig) async throws {
        try ensureTransportAllowed(for: server, isUpload: true)

        isUploading = true
        lastError = nil
        defer { isUploading = false }

        guard let uploadURL = buildUploadURL(server: server) else {
            throw KeyServerError.invalidURL
        }

        let armoredPayload = String(data: keyData, encoding: .utf8)
        let isArmoredPayload = armoredPayload?.contains("-----BEGIN PGP") == true

        let armoredData: Data
        do {
            armoredData = try await Self.sanitizedPublicArmoredKeyData(from: keyData)
        } catch let error as KeyServerError {
            lastError = error
            throw error
        } catch {
            let reason: UploadFailureReason = isArmoredPayload ? .sanitizeArmoredKey : .armorKey
            let wrappedError = KeyServerError.uploadFailed(reason: reason.localizedDescription)
            lastError = wrappedError
            throw wrappedError
        }

        // Prepare form data for HKP upload
        var request = URLRequest(url: uploadURL)
        request.httpMethod = "POST"
        request.timeoutInterval = server.timeout

        let boundary = "Boundary-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"keytext\"\r\n\r\n".data(using: .utf8)!)
        body.append(armoredData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        request.httpBody = body

        do {
            let (_, response) = try await urlSession.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw KeyServerError.invalidResponse
            }

            guard (200...299).contains(httpResponse.statusCode) else {
                throw KeyServerError.serverError(statusCode: httpResponse.statusCode)
            }

        } catch let error as KeyServerError {
            lastError = error
            throw error
        } catch {
            let wrappedError = Self.mapTransportError(error)
            lastError = wrappedError
            throw wrappedError
        }
    }

    private nonisolated static func sanitizedPublicArmoredKeyData(from keyData: Data) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            try sanitizedPublicArmoredKeyDataSynchronously(from: keyData)
        }.value
    }

    private nonisolated static func sanitizedPublicArmoredKeyDataSynchronously(from keyData: Data) throws -> Data {
        let keys = try RNPKeyMaterialOperations.readKeys(from: keyData)
        guard keys.count <= 1 else {
            throw KeyServerError.uploadFailed(reason: UploadFailureReason.multipleKeysBundled.localizedDescription)
        }
        guard let firstKey = keys.first else {
            throw KeyServerError.uploadFailed(reason: UploadFailureReason.invalidKeyData.localizedDescription)
        }

        let publicKeyData = try PublicKeyExport.export(firstKey)
        let armoredString = try Armor.armored(publicKeyData, as: .publicKey)
        guard let armoredData = armoredString.data(using: .utf8) else {
            throw KeyServerError.uploadFailed(reason: UploadFailureReason.encodeArmoredKeyData.localizedDescription)
        }

        return armoredData
    }

    // MARK: - Utility

    func clearResults() {
        searchResults = []
    }

    func clearError() {
        lastError = nil
    }
}
