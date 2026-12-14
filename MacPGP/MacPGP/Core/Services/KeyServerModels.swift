import Foundation

nonisolated enum UploadFailureReason {
    case sanitizeArmoredKey
    case armorKey
    case multipleKeysBundled
    case invalidKeyData
    case encodeArmoredKeyData

    var localizedDescription: String {
        switch self {
        case .sanitizeArmoredKey:
            return NSLocalizedString(
                "error.upload_failed.reason.sanitize_armored_key",
                comment: "Reason when armored key data could not be sanitized before upload"
            )
        case .armorKey:
            return NSLocalizedString("error.upload_failed.reason.armor_key", comment: "Reason when key data could not be armored before upload")
        case .multipleKeysBundled:
            return NSLocalizedString(
                "error.upload_failed.reason.multiple_keys_bundled",
                comment: "Reason when multiple keys are bundled in a single upload payload"
            )
        case .invalidKeyData:
            return NSLocalizedString("error.upload_failed.reason.invalid_key_data", comment: "Reason when uploaded key data cannot be parsed")
        case .encodeArmoredKeyData:
            return NSLocalizedString("error.upload_failed.reason.encode_armored_key_data", comment: "Reason when armored key data cannot be encoded for upload")
        }
    }
}

nonisolated enum KeyServerError: LocalizedError {
    case invalidURL
    case networkError(underlying: Error)
    case serverError(statusCode: Int)
    case invalidResponse
    case keyNotFound
    case uploadFailed(reason: String)
    case timeout
    case noEnabledServers
    case insecureTransportNotAllowed(host: String)
    case insecureUploadProhibited(host: String)
    /// The key material returned by the server did not contain the full
    /// fingerprint of the search result the user selected.
    case fingerprintMismatch
    /// The selected result only carried a key ID shorter than 64 bits, which
    /// cannot identify a key safely.
    case ambiguousKeyID

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return NSLocalizedString("error.invalid_url.description", comment: "Error description when the keyserver URL is invalid")
        case .networkError(let error):
            return String(format: NSLocalizedString(
                "error.network_error.description",
                comment: "Error description when a network error occurs connecting to keyserver"
            ), error.localizedDescription)
        case .serverError(let statusCode):
            return String(format: NSLocalizedString(
                "error.server_error.description",
                comment: "Error description when the keyserver returns an HTTP error"
            ), statusCode)
        case .invalidResponse:
            return NSLocalizedString("error.invalid_response.description", comment: "Error description when the keyserver returns an invalid response")
        case .keyNotFound:
            return NSLocalizedString("error.key_not_found_server.description", comment: "Error description when a key is not found on the keyserver")
        case .uploadFailed(let reason):
            return String(format: NSLocalizedString("error.upload_failed.description", comment: "Error description when key upload to keyserver fails"), reason)
        case .timeout:
            return NSLocalizedString("error.timeout.description", comment: "Error description when keyserver request times out")
        case .noEnabledServers:
            return NSLocalizedString("error.no_enabled_servers.description", comment: "Error description when no keyservers are enabled in configuration")
        case .insecureTransportNotAllowed(let host):
            return String(format: NSLocalizedString(
                "error.insecure_transport.description",
                comment: "Error description when a keyserver request is blocked because it uses insecure transport"
            ), host)
        case .insecureUploadProhibited(let host):
            return String(format: NSLocalizedString(
                "error.insecure_upload.description",
                comment: "Error description when a key upload is blocked because the keyserver uses insecure transport"
            ), host)
        case .fingerprintMismatch:
            return NSLocalizedString(
                "error.fingerprint_mismatch.description",
                comment: "Error description when a fetched key does not match the selected search result's fingerprint"
            )
        case .ambiguousKeyID:
            return NSLocalizedString("error.ambiguous_key_id.description", comment: "Error description when a keyserver result only has a short key ID")
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .invalidURL:
            return NSLocalizedString("error.invalid_url.recovery", comment: "Recovery suggestion when the keyserver URL is invalid")
        case .networkError:
            return NSLocalizedString("error.network_error.recovery", comment: "Recovery suggestion when a network error occurs")
        case .serverError:
            return NSLocalizedString("error.server_error.recovery", comment: "Recovery suggestion when the keyserver returns an error")
        case .invalidResponse:
            return NSLocalizedString("error.invalid_response.recovery", comment: "Recovery suggestion when the keyserver returns invalid data")
        case .keyNotFound:
            return NSLocalizedString("error.key_not_found_server.recovery", comment: "Recovery suggestion when a key is not found on the keyserver")
        case .uploadFailed:
            return NSLocalizedString("error.upload_failed.recovery", comment: "Recovery suggestion when key upload fails")
        case .timeout:
            return NSLocalizedString("error.timeout.recovery", comment: "Recovery suggestion when keyserver request times out")
        case .noEnabledServers:
            return NSLocalizedString("error.no_enabled_servers.recovery", comment: "Recovery suggestion when no keyservers are enabled")
        case .insecureTransportNotAllowed:
            return NSLocalizedString(
                "error.insecure_transport.recovery",
                comment: "Recovery suggestion when a keyserver request is blocked because it uses insecure transport"
            )
        case .insecureUploadProhibited:
            return NSLocalizedString(
                "error.insecure_upload.recovery",
                comment: "Recovery suggestion when a key upload is blocked because the keyserver uses insecure transport"
            )
        case .fingerprintMismatch:
            return NSLocalizedString(
                "error.fingerprint_mismatch.recovery",
                comment: "Recovery suggestion when a fetched key does not match the selected search result"
            )
        case .ambiguousKeyID:
            return NSLocalizedString(
                "error.fingerprint_mismatch.recovery",
                comment: "Recovery suggestion when a fetched key does not match the selected search result"
            )
        }
    }
}

nonisolated struct KeySearchResult: Identifiable, Hashable, Sendable {
    let id: String
    let fingerprint: String
    let shortKeyID: String
    let userIDs: [String]
    let algorithm: String
    let keySize: Int
    let creationDate: Date?
    let expirationDate: Date?
    let isRevoked: Bool
    let keyData: Data?

    var primaryUserID: String? {
        userIDs.first
    }

    var displayName: String {
        primaryUserID ?? shortKeyID
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: KeySearchResult, rhs: KeySearchResult) -> Bool {
        lhs.id == rhs.id
    }
}
