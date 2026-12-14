//
//  KeyringTransactionTests.swift
//  MacPGPTests
//
//  Coverage for the transactional keyring mutation boundary (issue #144):
//  a persistence failure must leave in-memory keys (and the committed on-disk
//  generation) unchanged, multi-key import is all-or-nothing, delete cannot
//  partially strip auxiliary state, and the persistence layer publishes one
//  atomic generation with staging recovery and surfaced metadata corruption.
//

import Foundation
@testable import MacPGP
import RNPKit
import Testing

// MARK: - Failure-injecting persistence fake

private final class FaultyKeyringPersistence: KeyringPersisting {
    var storedKeys: [Key]
    var failSave = false
    var failLoad = false
    var failRemoveVerification = false
    var failRemoveTrust = false
    var importStash: [Key] = []
    private(set) var savedCount = 0
    private(set) var removedVerifications: [String] = []
    private(set) var removedTrusts: [String] = []

    let shouldSyncSharedContainer = false

    init(keys: [Key] = [], failLoad: Bool = false) {
        self.storedKeys = keys
        self.failLoad = failLoad
    }

    func loadKeys() throws -> [Key] {
        if failLoad {
            throw CocoaError(.fileReadCorruptFile)
        }
        return storedKeys
    }

    func saveKeys(_ keys: [Key]) throws {
        if failSave {
            throw OperationError.persistenceError(underlying: KeyringTransactionError.stagedValidationMismatch)
        }
        storedKeys = keys
        savedCount += 1
    }

    func importKey(from url: URL) throws -> [Key] { importStash }
    func importKey(from data: Data) throws -> [Key] { importStash }
    func importKey(fromArmored string: String) throws -> [Key] { importStash }
    func exportKey(_ key: Key, armored: Bool) throws -> Data { Data() }
    func exportPublicKey(_ key: Key, armored: Bool) throws -> Data { Data() }
    func deleteKey(withFingerprint fingerprint: String, from keys: inout [Key]) {
        keys.removeAll { $0.fingerprint == fingerprint }
    }
    func loadMetadata() -> KeyringMetadata { KeyringMetadata() }
    func updateVerificationStatus(forFingerprint fingerprint: String, isVerified: Bool, verificationDate: Date?, verificationMethod: String?) throws {}
    func removeVerificationStatus(forFingerprint fingerprint: String) throws {
        if failRemoveVerification {
            throw KeyringCleanupTestError.verification
        }
        removedVerifications.append(fingerprint)
    }
    func updateTrustLevel(forFingerprint fingerprint: String, trustLevel: TrustLevel, notes: String?) throws {}
    func removeTrustLevel(forFingerprint fingerprint: String) throws {
        if failRemoveTrust {
            throw KeyringCleanupTestError.trust
        }
        removedTrusts.append(fingerprint)
    }
}

private enum KeyringCleanupTestError: Error, LocalizedError {
    case verification
    case trust
    case passphrase

    var errorDescription: String? {
        switch self {
        case .verification: return "verification cleanup failed"
        case .trust: return "trust cleanup failed"
        case .passphrase: return "passphrase cleanup failed"
        }
    }
}

private final class FaultyPassphraseDeleter: KeyPassphraseDeleting {
    var error: Error?
    private(set) var deletedFingerprints: [String] = []

    init(error: Error? = nil) {
        self.error = error
    }

    func deletePassphrase(for key: PGPKeyModel) throws {
        if let error {
            throw error
        }
        deletedFingerprints.append(key.fingerprint)
    }
}

private func makeKey() throws -> Key {
    let generator = KeyGenerator()
    generator.keyAlgorithm = .RSA
    generator.keyBitsLength = 2048
    return try generator.generate(
        for: "keyring-txn-\(UUID().uuidString)@example.com",
        passphrase: "TestPassword123!"
    )
}

@MainActor
@Suite("Keyring transaction — in-memory boundary (#144)", .serialized)
struct KeyringTransactionMemoryTests {

    @Test("addKey: a persistence failure leaves in-memory keys unchanged")
    func testAddKeyRollbackOnPersistenceFailure() throws {
        let persistence = FaultyKeyringPersistence()
        let service = KeyringService(persistence: persistence, autoSave: { true })
        #expect(service.keys.isEmpty)

        persistence.failSave = true
        let key = try makeKey()
        #expect(throws: Error.self) { try service.addKey(key) }

        // Memory unchanged; nothing was published.
        #expect(service.keys.isEmpty)
        #expect(persistence.storedKeys.isEmpty)
    }

    @Test("addKey: success publishes and persists")
    func testAddKeySuccess() throws {
        let persistence = FaultyKeyringPersistence()
        let service = KeyringService(persistence: persistence, autoSave: { true })

        let key = try makeKey()
        try service.addKey(key)

        #expect(service.keys.contains { $0.fingerprint == key.fingerprint })
        #expect(persistence.storedKeys.contains { $0.fingerprint == key.fingerprint })
        #expect(persistence.savedCount == 1)
    }

    @Test("deleteKey: a persistence failure keeps the key and does not strip metadata")
    func testDeleteKeyRollbackKeepsKeyAndMetadata() throws {
        let existing = try makeKey()
        let persistence = FaultyKeyringPersistence(keys: [existing])
        let service = KeyringService(persistence: persistence, autoSave: { true })
        guard let model = service.keys.first(where: { $0.fingerprint == existing.fingerprint }) else {
            Issue.record("seed key not loaded"); return
        }

        persistence.failSave = true
        #expect(throws: Error.self) { try service.deleteKey(model) }

        // The authoritative keyring commit failed, so the key remains AND the
        // auxiliary metadata/Keychain cleanup never ran (no partial removal).
        #expect(service.keys.contains { $0.fingerprint == existing.fingerprint })
        #expect(persistence.storedKeys.contains { $0.fingerprint == existing.fingerprint })
        #expect(persistence.removedVerifications.isEmpty)
        #expect(persistence.removedTrusts.isEmpty)
    }

    @Test("deleteKey: auxiliary cleanup failures are surfaced after the key is deleted")
    func testDeleteKeySurfacesAuxiliaryCleanupFailures() throws {
        let existing = try makeKey()
        let persistence = FaultyKeyringPersistence(keys: [existing])
        persistence.failRemoveVerification = true
        persistence.failRemoveTrust = true
        let passphraseDeleter = FaultyPassphraseDeleter(error: KeyringCleanupTestError.passphrase)
        let service = KeyringService(
            persistence: persistence,
            autoSave: { true },
            passphraseDeleter: passphraseDeleter
        )
        let model = try #require(service.keys.first(where: { $0.fingerprint == existing.fingerprint }))

        let result = try service.deleteKey(model)

        #expect(service.keys.isEmpty)
        #expect(persistence.storedKeys.isEmpty)
        #expect(result.cleanupFailures == [
            .verificationStatus("verification cleanup failed"),
            .trustLevel("trust cleanup failed"),
            .passphrase("passphrase cleanup failed")
        ])
        #expect(result.userFacingWarning?.contains("Key deleted, but cleanup failed") == true)
    }

    @Test("deleted key cleanup can be retried without restoring the key")
    func testDeletedKeyCleanupCanBeRetried() throws {
        let existing = try makeKey()
        let persistence = FaultyKeyringPersistence(keys: [existing])
        let passphraseDeleter = FaultyPassphraseDeleter(error: KeyringCleanupTestError.passphrase)
        let service = KeyringService(
            persistence: persistence,
            autoSave: { true },
            passphraseDeleter: passphraseDeleter
        )
        let model = try #require(service.keys.first(where: { $0.fingerprint == existing.fingerprint }))

        _ = try service.deleteKey(model)
        passphraseDeleter.error = nil
        let retry = service.cleanupDeletedKeyArtifacts(for: model)

        #expect(retry.cleanupFailures.isEmpty)
        #expect(service.keys.isEmpty)
        #expect(persistence.storedKeys.isEmpty)
        #expect(passphraseDeleter.deletedFingerprints == [model.fingerprint])
    }

    @Test("KeyringViewModel presents cleanup warnings with a retry path")
    func testKeyringViewModelPresentsCleanupWarningWithRetryPath() throws {
        let existing = try makeKey()
        let persistence = FaultyKeyringPersistence(keys: [existing])
        let passphraseDeleter = FaultyPassphraseDeleter(error: KeyringCleanupTestError.passphrase)
        let service = KeyringService(
            persistence: persistence,
            autoSave: { true },
            passphraseDeleter: passphraseDeleter
        )
        let viewModel = KeyringViewModel(keyringService: service)
        let model = try #require(service.keys.first(where: { $0.fingerprint == existing.fingerprint }))

        viewModel.confirmDelete(model)
        viewModel.deleteKey()

        #expect(service.keys.isEmpty)
        #expect(viewModel.showingAlert)
        #expect(viewModel.canRetryCleanup)
        #expect(viewModel.alertMessage?.contains("Key deleted, but cleanup failed") == true)

        passphraseDeleter.error = nil
        viewModel.retryDeletedKeyCleanup()

        #expect(viewModel.showingAlert)
        #expect(!viewModel.canRetryCleanup)
        #expect(viewModel.alertMessage?.contains("Cleanup completed") == true)
    }

    @Test("KeyringViewModel clears cleanup retry state before generic errors")
    func testKeyringViewModelClearsCleanupRetryStateBeforeGenericErrors() throws {
        let existing = try makeKey()
        let persistence = FaultyKeyringPersistence(keys: [existing])
        let passphraseDeleter = FaultyPassphraseDeleter(error: KeyringCleanupTestError.passphrase)
        let service = KeyringService(
            persistence: persistence,
            autoSave: { true },
            passphraseDeleter: passphraseDeleter
        )
        let viewModel = KeyringViewModel(keyringService: service)
        let model = try #require(service.keys.first(where: { $0.fingerprint == existing.fingerprint }))

        viewModel.confirmDelete(model)
        viewModel.deleteKey()
        #expect(viewModel.canRetryCleanup)

        viewModel.presentError("Export failed: disk full")

        #expect(viewModel.showingAlert)
        #expect(!viewModel.canRetryCleanup)
        #expect(viewModel.alertTitle == String(localized: "common.error", defaultValue: "Error", comment: "Generic error alert title"))
        #expect(viewModel.alertMessage == "Export failed: disk full")
    }

    @Test("KeyringViewModel clears cleanup title before generic success alerts")
    func testKeyringViewModelClearsCleanupTitleBeforeGenericSuccessAlerts() throws {
        let existing = try makeKey()
        let persistence = FaultyKeyringPersistence(keys: [existing])
        let passphraseDeleter = FaultyPassphraseDeleter(error: KeyringCleanupTestError.passphrase)
        let service = KeyringService(
            persistence: persistence,
            autoSave: { true },
            passphraseDeleter: passphraseDeleter
        )
        let viewModel = KeyringViewModel(keyringService: service)
        let model = try #require(service.keys.first(where: { $0.fingerprint == existing.fingerprint }))

        viewModel.confirmDelete(model)
        viewModel.deleteKey()
        #expect(viewModel.canRetryCleanup)

        viewModel.presentSuccess("Key uploaded successfully")

        #expect(viewModel.showingAlert)
        #expect(!viewModel.canRetryCleanup)
        #expect(viewModel.alertTitle == String(localized: "common.success", defaultValue: "Success", comment: "Generic success alert title"))
        #expect(viewModel.alertMessage == "Key uploaded successfully")
    }

    @Test("import is all-or-nothing: a persistence failure adds none of the keys")
    func testImportIsAtomic() throws {
        let persistence = FaultyKeyringPersistence()
        persistence.importStash = [try makeKey(), try makeKey()]
        let service = KeyringService(persistence: persistence, autoSave: { true })

        persistence.failSave = true
        #expect(throws: Error.self) { _ = try service.importKey(from: Data()) }

        #expect(service.keys.isEmpty)
        #expect(persistence.storedKeys.isEmpty)
    }

    @Test("import success adds every key in one commit")
    func testImportSuccessAtomic() throws {
        let persistence = FaultyKeyringPersistence()
        let keys = [try makeKey(), try makeKey()]
        persistence.importStash = keys
        let service = KeyringService(persistence: persistence, autoSave: { true })

        let imported = try service.importKey(from: Data())

        #expect(imported.count == 2)
        #expect(persistence.savedCount == 1) // single transaction, not one save per key
        for key in keys {
            #expect(service.keys.contains { $0.fingerprint == key.fingerprint })
        }
    }

    @Test("load failure: mutations are refused so the on-disk keyring is never overwritten (#168)")
    func testLoadFailureBlocksMutations() throws {
        let existing = try makeKey()
        let persistence = FaultyKeyringPersistence(keys: [existing], failLoad: true)
        let service = KeyringService(persistence: persistence, autoSave: { true })

        #expect(service.loadError != nil)
        #expect(service.keys.isEmpty)

        let key = try makeKey()
        persistence.importStash = [key]
        #expect(throws: Error.self) { try service.addKey(key) }
        #expect(throws: Error.self) { try service.importKey(from: Data([0x01])) }
        #expect(throws: Error.self) { try service.saveKeys() }

        // Nothing was committed over the keyring that is still on disk.
        #expect(persistence.savedCount == 0)
        #expect(persistence.storedKeys.map(\.fingerprint) == [existing.fingerprint])
    }

    @Test("load failure: the blocked error explains why the change was refused (#168)")
    func testLoadFailureErrorIsTyped() throws {
        let persistence = FaultyKeyringPersistence(failLoad: true)
        let service = KeyringService(persistence: persistence, autoSave: { true })

        do {
            try service.addKey(makeKey())
            Issue.record("addKey should have thrown")
        } catch OperationError.persistenceError(let underlying) {
            #expect(underlying as? KeyringTransactionError == .keyringNotLoaded)
        }
    }

    @Test("load failure: a successful reload clears the block (#168)")
    func testReloadAfterLoadFailureUnblocksMutations() throws {
        let existing = try makeKey()
        let persistence = FaultyKeyringPersistence(keys: [existing], failLoad: true)
        let service = KeyringService(persistence: persistence, autoSave: { true })
        #expect(service.loadError != nil)

        persistence.failLoad = false
        service.loadKeys()
        #expect(service.loadError == nil)

        let key = try makeKey()
        try service.addKey(key)
        #expect(Set(persistence.storedKeys.map(\.fingerprint)) == [existing.fingerprint, key.fingerprint])
    }

    // MARK: - Merging updated key material (#169)

    private func revokedPublicCopy(of key: Key) throws -> Key {
        let certificate = try key.exportRevocation(
            hash: "SHA256",
            reasonCode: "retired",
            reason: "merge test",
            passphraseForKey: { _ in "TestPassword123!" }
        )
        let revoked = try key.applyRevocation(certificate)
        return Key(secretKey: nil, publicKey: revoked.publicKey)
    }

    @Test("importing an updated public copy merges the revocation and keeps the secret key (#169)")
    func testImportMergesRevocationIntoExistingSecretKey() throws {
        let existing = try makeKey()
        let persistence = FaultyKeyringPersistence(keys: [existing])
        let service = KeyringService(persistence: persistence, autoSave: { true })
        #expect(service.keys.first?.isRevoked == false)

        try service.addKey(try revokedPublicCopy(of: existing))

        let model = try #require(service.keys.first { $0.fingerprint == existing.fingerprint })
        #expect(model.isRevoked)
        #expect(model.isSecretKey)
        #expect(service.keys.count == 1)
    }

    @Test("a merged revocation survives saving and reloading the keyring (#169)")
    func testMergedRevocationSurvivesPersistenceRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacPGP-MergeRoundTrip-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let existing = try makeKey()
        let service = KeyringService(persistence: KeyringPersistence(directoryOverride: directory), autoSave: { true })
        try service.addKey(existing)
        try service.addKey(try revokedPublicCopy(of: existing))

        let reloaded = KeyringService(persistence: KeyringPersistence(directoryOverride: directory), autoSave: { true })
        let model = try #require(reloaded.keys.first { $0.fingerprint == existing.fingerprint })
        #expect(model.isRevoked)
        #expect(model.isSecretKey)
    }

    @Test("applyRefreshedKey only touches the requested key and reports a change (#169)")
    func testApplyRefreshedKeyIgnoresOtherKeys() throws {
        let existing = try makeKey()
        let persistence = FaultyKeyringPersistence(keys: [existing])
        let service = KeyringService(persistence: persistence, autoSave: { true })
        let model = try #require(service.keys.first)

        let injected = try makeKey()
        persistence.importStash = [Key(secretKey: nil, publicKey: injected.publicKey), try revokedPublicCopy(of: existing)]

        let changed = try service.applyRefreshedKey(model, from: Data([0x01]))

        #expect(changed)
        #expect(service.keys.map(\.fingerprint) == [existing.fingerprint])
        #expect(service.keys.first?.isRevoked == true)
    }

    @Test("applyRefreshedKey reports no change and does not save when nothing is new (#169)")
    func testApplyRefreshedKeyNoChange() throws {
        let existing = try makeKey()
        let persistence = FaultyKeyringPersistence(keys: [existing])
        let service = KeyringService(persistence: persistence, autoSave: { true })
        let model = try #require(service.keys.first)

        persistence.importStash = [Key(secretKey: nil, publicKey: existing.publicKey)]

        let changed = try service.applyRefreshedKey(model, from: Data([0x01]))

        #expect(!changed)
        #expect(persistence.savedCount == 0)
    }

    @Test("applyRefreshedKey rejects data that does not contain the requested key (#169)")
    func testApplyRefreshedKeyRequiresMatchingKey() throws {
        let existing = try makeKey()
        let persistence = FaultyKeyringPersistence(keys: [existing])
        let service = KeyringService(persistence: persistence, autoSave: { true })
        let model = try #require(service.keys.first)

        persistence.importStash = [try makeKey()]

        #expect(throws: Error.self) { try service.applyRefreshedKey(model, from: Data([0x01])) }
        #expect(service.keys.map(\.fingerprint) == [existing.fingerprint])
        #expect(persistence.savedCount == 0)
    }
}

@Suite("Keyring transaction — persistence layer (#144)")
struct KeyringTransactionPersistenceTests {

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("MacPGP-KeyringTxnTests-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("a committed save publishes one atomic generation containing both keyrings")
    func testAtomicGeneration() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let persistence = KeyringPersistence(directoryOverride: dir)

        try persistence.saveKeys([makeKey()])

        #expect(FileManager.default.fileExists(atPath: persistence.currentDirectory.path))
        #expect(FileManager.default.fileExists(atPath: persistence.currentDirectory.appendingPathComponent("pubring.gpg").path))
        #expect(FileManager.default.fileExists(atPath: persistence.currentDirectory.appendingPathComponent("secring.gpg").path))
        // Legacy flat files are not used by a freshly published generation.
        #expect(!FileManager.default.fileExists(atPath: persistence.legacyPublicKeyringPath.path))
    }

    @Test("a truncated keyring fails the strict load and is never overwritten (#175)")
    @MainActor
    func testTruncatedKeyringIsReadOnly() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let persistence = KeyringPersistence(directoryOverride: dir)
        let first = try makeKey()
        let second = try makeKey()
        try persistence.saveKeys([first, second])

        // Cut the tail of the second key out of secring.gpg.
        let secring = persistence.currentDirectory.appendingPathComponent("secring.gpg")
        let truncated = try Data(contentsOf: secring).dropLast(40)
        try Data(truncated).write(to: secring)

        #expect(throws: Error.self) { _ = try persistence.loadKeys() }

        let service = KeyringService(persistence: persistence, autoSave: { true })
        #expect(service.loadError != nil)
        // Readable keys are still shown, read-only.
        #expect(service.keys.contains { $0.fingerprint == first.fingerprint })

        #expect(throws: Error.self) { try service.addKey(makeKey()) }
        #expect(try Data(contentsOf: secring) == Data(truncated))
    }

    @Test("legacy flat keyrings are read, then migrated to a generation on first save")
    func testLegacyMigration() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let persistence = KeyringPersistence(directoryOverride: dir)
        let key = try makeKey()

        // Simulate the pre-#144 flat layout: keyrings directly under the dir.
        try PublicKeyExport.export(key).write(to: persistence.legacyPublicKeyringPath)
        try key.export().write(to: persistence.legacySecretKeyringPath)

        // Read path falls back to legacy when no generation exists.
        let loadedLegacy = try persistence.loadKeys()
        #expect(loadedLegacy.contains { $0.fingerprint == key.fingerprint })

        // First save publishes current/ and removes the legacy files.
        try persistence.saveKeys(loadedLegacy)
        #expect(FileManager.default.fileExists(atPath: persistence.currentDirectory.path))
        #expect(!FileManager.default.fileExists(atPath: persistence.legacyPublicKeyringPath.path))
        #expect(!FileManager.default.fileExists(atPath: persistence.legacySecretKeyringPath.path))

        // A fresh instance reads the migrated generation.
        let reopened = KeyringPersistence(directoryOverride: dir)
        #expect(try reopened.loadKeys().contains { $0.fingerprint == key.fingerprint })
    }

    @Test("interrupted staging directories are discarded on startup")
    func testStaleStagingRecovery() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = KeyringPersistence(directoryOverride: dir) // creates the keyring dir

        let staging = dir.appendingPathComponent(".staging-interrupted", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        #expect(FileManager.default.fileExists(atPath: staging.path))

        // Creating another instance must not touch it (issue #176): it could be
        // the staging directory of a commit that is still in progress.
        _ = KeyringPersistence(directoryOverride: dir)
        #expect(FileManager.default.fileExists(atPath: staging.path))

        // The owner's explicit startup recovery discards it.
        KeyringPersistence(directoryOverride: dir).recoverInterruptedCommit()
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    @Test("corrupt metadata is surfaced (quarantined) rather than silently presented as empty")
    func testMetadataCorruptionQuarantined() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let persistence = KeyringPersistence(directoryOverride: dir)

        try Data("{ this is not valid json".utf8).write(to: persistence.metadataPath)

        let metadata = persistence.loadMetadata()
        #expect(metadata.verifications.isEmpty)
        #expect(metadata.trusts.isEmpty)

        // The unreadable file is preserved under a .corrupt name, not overwritten.
        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(entries.contains { $0.hasPrefix("metadata.json.corrupt-") })
        #expect(!FileManager.default.fileExists(atPath: persistence.metadataPath.path))
    }
}
