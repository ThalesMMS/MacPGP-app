import Foundation

enum PassphraseLookup {
    @MainActor
    static func cachedPassphrase(for key: PGPKeyModel) -> String? {
        PassphraseCache.shared.passphrase(for: key)
    }

    static func retrieveStoredPassphrase(
        for key: PGPKeyModel,
        completion: @escaping @MainActor (String?) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let stored = try? KeychainManager.shared.retrievePassphrase(for: key)

            Task { @MainActor in
                completion(stored)
            }
        }
    }
}
