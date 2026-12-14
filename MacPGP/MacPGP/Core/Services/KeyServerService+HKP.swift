import Foundation

extension KeyServerService {
    func buildSearchURL(query: String, server: KeyServerConfig) -> URL? {
        guard let baseURL = server.transportURL else { return nil }

        // HKP search endpoint: /pks/lookup?op=index&search=<query>
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/pks/lookup"
        components?.queryItems = [
            URLQueryItem(name: "op", value: "index"),
            URLQueryItem(name: "search", value: query),
            URLQueryItem(name: "options", value: "mr") // Machine-readable format
        ]

        return components?.url
    }

    func buildFetchURL(fingerprint: String, server: KeyServerConfig) -> URL? {
        guard let baseURL = server.transportURL else { return nil }

        // HKP fetch endpoint: /pks/lookup?op=get&search=0x<fingerprint>
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/pks/lookup"
        components?.queryItems = [
            URLQueryItem(name: "op", value: "get"),
            URLQueryItem(name: "search", value: "0x\(fingerprint)"),
            URLQueryItem(name: "options", value: "mr")
        ]

        return components?.url
    }

    func buildUploadURL(server: KeyServerConfig) -> URL? {
        guard let baseURL = server.transportURL else { return nil }

        // HKP upload endpoint: /pks/add
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/pks/add"

        return components?.url
    }

    /// Parses an HKP machine-readable key server search response into individual search results.
    /// - Returns: An array of parsed search results.
    nonisolated static func parseSearchResults(_ data: Data) async throws -> [KeySearchResult] {
        try await Task.detached(priority: .userInitiated) {
            try HKPIndexParser.parse(data)
        }.value
    }
}
