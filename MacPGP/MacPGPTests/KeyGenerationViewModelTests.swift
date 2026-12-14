import Foundation
@testable import MacPGP
import RNPKit
import Testing

private final class KeyGenerationViewModelTestPersistence: KeyringPersisting {
    private var storedKeys: [Key]
    let shouldSyncSharedContainer = false

    init(keys: [Key] = []) {
        self.storedKeys = keys
    }

    func loadKeys() throws -> [Key] { storedKeys }
    func saveKeys(_ keys: [Key]) throws { storedKeys = keys }
    func importKey(from url: URL) throws -> [Key] { [] }
    func importKey(from data: Data) throws -> [Key] { [] }
    func importKey(fromArmored string: String) throws -> [Key] { [] }
    func exportKey(_ key: Key, armored: Bool) throws -> Data { Data() }
    func exportPublicKey(_ key: Key, armored: Bool) throws -> Data { Data() }
    func deleteKey(withFingerprint fingerprint: String, from keys: inout [Key]) {
        keys.removeAll { $0.fingerprint == fingerprint }
    }
    func loadMetadata() -> KeyringMetadata { KeyringMetadata() }
    func updateVerificationStatus(forFingerprint fingerprint: String, isVerified: Bool, verificationDate: Date?, verificationMethod: String?) throws {}
    func removeVerificationStatus(forFingerprint fingerprint: String) throws {}
    func updateTrustLevel(forFingerprint fingerprint: String, trustLevel: TrustLevel, notes: String?) throws {}
    func removeTrustLevel(forFingerprint fingerprint: String) throws {}
}

@MainActor
@Suite("KeyGenerationViewModel Tests", .serialized, .serializedGlobalDefaults)
struct KeyGenerationViewModelTests {
    private enum TestDefaultsKeys {
        static let defaultKeySize = "defaultKeySize"
        static let defaultKeyAlgorithm = "defaultKeyAlgorithm"
    }

    @Test("fresh default key generation starts on EdDSA 256")
    func freshDefaultKeyGenerationStartsOnEdDSA256() {
        defer { cleanupDefaultKeyGenerationPreferences() }
        cleanupDefaultKeyGenerationPreferences()

        let viewModel = makeViewModel()

        #expect(viewModel.algorithm == .eddsa)
        #expect(viewModel.availableKeySizes == [256])
        #expect(viewModel.keySize == 256)
    }

    @Test("stored RSA default remains available for compatibility")
    func storedRSADefaultRemainsAvailableForCompatibility() {
        defer { cleanupDefaultKeyGenerationPreferences() }
        cleanupDefaultKeyGenerationPreferences()
        UserDefaults.standard.set(KeyAlgorithm.rsa.rawValue, forKey: TestDefaultsKeys.defaultKeyAlgorithm)
        UserDefaults.standard.set(4096, forKey: TestDefaultsKeys.defaultKeySize)

        let viewModel = makeViewModel()

        #expect(viewModel.algorithm == .rsa)
        #expect(viewModel.availableKeySizes == [2048, 3072, 4096])
        #expect(viewModel.keySize == 4096)
    }

    @Test("changing algorithm resets an unsupported key size")
    func changingAlgorithmResetsUnsupportedKeySize() {
        let viewModel = makeViewModel()
        viewModel.keySize = 4096

        viewModel.updateAlgorithm(.eddsa)

        #expect(viewModel.algorithm == .eddsa)
        #expect(viewModel.availableKeySizes == [256])
        #expect(viewModel.keySize == 256)
    }

    @Test("validation requires a usable identity and matching strong passphrases")
    func validationRequiresIdentityAndMatchingStrongPassphrases() {
        let viewModel = makeViewModel()
        viewModel.name = "Test User"
        viewModel.email = "test@example.com"
        viewModel.passphrase = "Abcd1234!"
        viewModel.confirmPassphrase = "Abcd1234!"

        #expect(viewModel.isValid)
        #expect(viewModel.isValidEmail)
        #expect(viewModel.passphraseMatch)

        viewModel.email = "not-an-email"
        #expect(!viewModel.isValidEmail)
        #expect(!viewModel.isValid)

        viewModel.email = "test@example.com"
        viewModel.confirmPassphrase = "Abcd1234?"
        #expect(!viewModel.passphraseMatch)
        #expect(!viewModel.isValid)
    }

    private func makeViewModel() -> KeyGenerationViewModel {
        KeyGenerationViewModel(
            keyringService: KeyringService(persistence: KeyGenerationViewModelTestPersistence())
        )
    }

    private func cleanupDefaultKeyGenerationPreferences() {
        UserDefaults.standard.removeObject(forKey: TestDefaultsKeys.defaultKeyAlgorithm)
        UserDefaults.standard.removeObject(forKey: TestDefaultsKeys.defaultKeySize)
    }
}
