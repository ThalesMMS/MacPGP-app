import Foundation
@testable import MacPGP
import RNPKit
import Testing

@MainActor
@Suite("ServicesProvider Tests")
struct ServicesProviderTests {
    @Test("Services provider reads live keyring mutations")
    func servicesProviderReadsLiveKeyringMutations() throws {
        let keyring = makeIsolatedKeyring()
        let provider = ServicesProvider(keyringService: keyring)

        #expect(provider.availableEncryptionKeys().isEmpty)
        #expect(provider.availableDecryptionKeys().isEmpty)
        #expect(provider.availableSigningKeys().isEmpty)

        let key = try makeSecretKey(email: "services-provider-\(UUID().uuidString)@example.com")
        try keyring.addKey(key.rawKey)

        #expect(provider.availableEncryptionKeys().contains { $0.fingerprint == key.fingerprint })
        #expect(provider.availableDecryptionKeys().contains { $0.fingerprint == key.fingerprint })
        #expect(provider.availableSigningKeys().contains { $0.fingerprint == key.fingerprint })

        try keyring.deleteKey(key)

        #expect(provider.availableEncryptionKeys().isEmpty)
        #expect(provider.availableDecryptionKeys().isEmpty)
        #expect(provider.availableSigningKeys().isEmpty)
    }

    private func makeIsolatedKeyring() -> KeyringService {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ServicesProviderTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Keyring", isDirectory: true)

        return KeyringService(persistence: KeyringPersistence(directoryOverride: directory))
    }

    private func makeSecretKey(email: String) throws -> PGPKeyModel {
        let generator = KeyGenerator()
        generator.keyBitsLength = 2048
        return PGPKeyModel(from: try generator.generate(for: email, passphrase: "TestPassword123!"))
    }
}
