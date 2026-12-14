import Foundation
@testable import MacPGP
import RNPKit
import Security
import Testing

@Suite("KeychainManager Tests")
struct KeychainManagerTests {
    private static let migratedDataProtectionMarker = Data("MacPGP.DataProtectionKeychain".utf8)

    @Test("generated key passphrase is stored, retrieved, and deleted by canonical key")
    func generatedKeyPassphraseRoundTripsByCanonicalKey() throws {
        let key = try makeGeneratedKey()
        let manager = makeManager()
        let passphrase = "KeychainTest-\(UUID().uuidString)"

        cleanupPassphrase(for: key, manager: manager)
        defer { cleanupPassphrase(for: key, manager: manager) }

        try manager.storePassphrase(passphrase, for: key)

        #expect(try manager.retrievePassphrase(for: key) == passphrase)
        #expect(try manager.retrievePassphrase(forKeyID: key.fingerprint) == passphrase)

        try manager.deletePassphrase(for: key)

        #expect(try manager.retrievePassphrase(for: key) == nil)
        #expect(try manager.retrievePassphrase(forKeyID: key.fingerprint) == nil)
    }

    @Test("legacy short key ID passphrase migrates to fingerprint on retrieval")
    func legacyShortKeyIDPassphraseMigratesToFingerprint() throws {
        let key = try makeGeneratedKey()
        let manager = makeManager()
        let passphrase = "LegacyKeychainTest-\(UUID().uuidString)"

        cleanupPassphrase(for: key, manager: manager)
        defer { cleanupPassphrase(for: key, manager: manager) }

        try manager.storePassphrase(passphrase, forKeyID: key.shortKeyID)

        #expect(try manager.retrievePassphrase(for: key) == passphrase)
        #expect(try manager.retrievePassphrase(forKeyID: key.fingerprint) == passphrase)
        #expect(try manager.retrievePassphrase(forKeyID: key.shortKeyID) == nil)
    }

    @Test("stores passphrases in the data protection keychain")
    func storesPassphrasesInDataProtectionKeychain() throws {
        let serviceName = makeServiceName()
        let manager = KeychainManager(serviceName: serviceName)
        let keyID = "data-protection-\(UUID().uuidString)"
        let passphrase = "DataProtectionKeychainTest-\(UUID().uuidString)"
        let supportsDataProtectionKeychain = dataProtectionKeychainIsAvailable(serviceName: serviceName)
        defer { cleanupPassphrase(serviceName: serviceName, keyID: keyID) }

        try manager.storePassphrase(passphrase, forKeyID: keyID)

        #expect(manager.hasStoredPassphrase(forKeyID: keyID))
        #expect(try manager.retrievePassphrase(forKeyID: keyID) == passphrase)
        if supportsDataProtectionKeychain {
            #expect(try rawPassphrase(serviceName: serviceName, keyID: keyID, useDataProtectionKeychain: true) == passphrase)
        } else {
            #expect(try rawPassphrase(serviceName: serviceName, keyID: keyID, useDataProtectionKeychain: false) == passphrase)
        }
    }

    @Test("legacy login keychain passphrase migrates to data protection keychain")
    func legacyLoginKeychainPassphraseMigratesToDataProtectionKeychain() throws {
        let serviceName = makeServiceName()
        let manager = KeychainManager(serviceName: serviceName)
        let keyID = "legacy-login-\(UUID().uuidString)"
        let passphrase = "LegacyLoginKeychainTest-\(UUID().uuidString)"
        defer { cleanupPassphrase(serviceName: serviceName, keyID: keyID) }

        try storeRawPassphrase(
            passphrase,
            serviceName: serviceName,
            keyID: keyID,
            useDataProtectionKeychain: false
        )

        #expect(try manager.retrievePassphrase(forKeyID: keyID) == passphrase)
        if try rawPassphrase(
            serviceName: serviceName,
            keyID: keyID,
            useDataProtectionKeychain: true,
            generic: Self.migratedDataProtectionMarker
        ) == passphrase {
            #expect(try rawPassphrase(serviceName: serviceName, keyID: keyID, useDataProtectionKeychain: false) == nil)
        } else {
            #expect(try rawPassphrase(serviceName: serviceName, keyID: keyID, useDataProtectionKeychain: false) == passphrase)
        }
    }

    @Test("deleteAll removes data protection and legacy login keychain passphrases")
    func deleteAllRemovesDataProtectionAndLegacyLoginKeychainPassphrases() throws {
        let serviceName = makeServiceName()
        let manager = KeychainManager(serviceName: serviceName)
        let dataProtectionKeyID = "delete-all-data-protection-\(UUID().uuidString)"
        let legacyKeyID = "delete-all-legacy-\(UUID().uuidString)"
        let supportsDataProtectionKeychain = dataProtectionKeychainIsAvailable(serviceName: serviceName)
        defer {
            cleanupPassphrase(serviceName: serviceName, keyID: dataProtectionKeyID)
            cleanupPassphrase(serviceName: serviceName, keyID: legacyKeyID)
        }

        if supportsDataProtectionKeychain {
            try storeRawPassphrase(
                "delete-all-data-protection",
                serviceName: serviceName,
                keyID: dataProtectionKeyID,
                useDataProtectionKeychain: true
            )
        }
        try storeRawPassphrase(
            "delete-all-legacy",
            serviceName: serviceName,
            keyID: legacyKeyID,
            useDataProtectionKeychain: false
        )

        try manager.deleteAllPassphrases()

        if supportsDataProtectionKeychain {
            #expect(try rawPassphrase(serviceName: serviceName, keyID: dataProtectionKeyID, useDataProtectionKeychain: true) == nil)
        }
        #expect(try rawPassphrase(serviceName: serviceName, keyID: legacyKeyID, useDataProtectionKeychain: false) == nil)
    }

    @Test("storePassphrase zeroes encoded passphrase buffer after keychain write")
    func storePassphraseZeroesEncodedPassphraseBufferAfterKeychainWrite() throws {
        let secItem = PassphraseDataCaptureSecItemClient()
        let manager = KeychainManager(serviceName: makeServiceName(), secItem: secItem)
        let passphrase = "SensitiveKeychainPassphrase123!"

        try manager.storePassphrase(passphrase, forKeyID: "zeroing-\(UUID().uuidString)")

        let capturedBytesDuringAdd = try #require(secItem.valueDataBytesDuringAdd)
        #expect(capturedBytesDuringAdd == Array(passphrase.utf8))

        let capturedValueData = try #require(secItem.capturedValueData)
        #expect(capturedValueData.length == passphrase.utf8.count)
        let bytes = capturedValueData.bytes.bindMemory(to: UInt8.self, capacity: capturedValueData.length)
        let capturedBytesAfterWrite = Array(UnsafeBufferPointer(start: bytes, count: capturedValueData.length))
        #expect(capturedBytesAfterWrite == Array(repeating: 0, count: passphrase.utf8.count))
    }

    @Test("a failed overwrite keeps the previously stored passphrase (#174)")
    func failedOverwriteKeepsPreviousPassphrase() throws {
        let secItem = InMemorySecItemClient()
        let manager = KeychainManager(serviceName: makeServiceName(), secItem: secItem, allowsLegacyFallbackForNewWrites: false)
        let keyID = "overwrite-\(UUID().uuidString)"

        try manager.storePassphrase("old-passphrase", forKeyID: keyID)

        secItem.failingWriteStatus = errSecInteractionNotAllowed
        #expect(throws: OperationError.self) { try manager.storePassphrase("new-passphrase", forKeyID: keyID) }

        secItem.failingWriteStatus = nil
        #expect(try manager.retrievePassphrase(forKeyID: keyID) == "old-passphrase")
    }

    @Test("storing again replaces the passphrase in place (#174)")
    func storingAgainReplacesPassphrase() throws {
        let secItem = InMemorySecItemClient()
        let manager = KeychainManager(serviceName: makeServiceName(), secItem: secItem, allowsLegacyFallbackForNewWrites: false)
        let keyID = "replace-\(UUID().uuidString)"

        try manager.storePassphrase("first", forKeyID: keyID)
        try manager.storePassphrase("second", forKeyID: keyID)

        #expect(try manager.retrievePassphrase(forKeyID: keyID) == "second")
    }

    @Test("new passphrases are only accessible on this device (#174)")
    func newPassphrasesAreThisDeviceOnly() throws {
        let secItem = InMemorySecItemClient()
        let manager = KeychainManager(serviceName: makeServiceName(), secItem: secItem, allowsLegacyFallbackForNewWrites: false)
        let keyID = "accessibility-\(UUID().uuidString)"

        try manager.storePassphrase("first", forKeyID: keyID)
        #expect(secItem.lastWrittenAccessibility == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)

        try manager.storePassphrase("second", forKeyID: keyID)
        #expect(secItem.lastWrittenAccessibility == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    }

    private func makeGeneratedKey() throws -> PGPKeyModel {
        let generator = KeyGenerator()
        generator.keyAlgorithm = .RSA
        generator.keyBitsLength = 2048

        let key = try generator.generate(
            for: "keychain-manager-\(UUID().uuidString)@example.com",
            passphrase: "TestPassword123!"
        )

        return PGPKeyModel(from: key)
    }

    private func makeManager() -> KeychainManager {
        KeychainManager(serviceName: makeServiceName())
    }

    private func makeServiceName() -> String {
        "com.macpgp.keychain.tests.\(UUID().uuidString)"
    }

    private func cleanupPassphrase(for key: PGPKeyModel, manager: KeychainManager) {
        try? manager.deletePassphrase(forKeyID: key.fingerprint)
        try? manager.deletePassphrase(forKeyID: key.shortKeyID)
    }

    private func cleanupPassphrase(serviceName: String, keyID: String) {
        try? deleteRawPassphrase(serviceName: serviceName, keyID: keyID, useDataProtectionKeychain: true)
        try? deleteRawPassphrase(serviceName: serviceName, keyID: keyID, useDataProtectionKeychain: false)
    }

    private func dataProtectionKeychainIsAvailable(serviceName: String) -> Bool {
        let keyID = "data-protection-probe-\(UUID().uuidString)"
        var query = rawPassphraseQuery(
            serviceName: serviceName,
            keyID: keyID,
            useDataProtectionKeychain: true
        )
        query[kSecValueData as String] = Data("probe".utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            return false
        }

        try? deleteRawPassphrase(
            serviceName: serviceName,
            keyID: keyID,
            useDataProtectionKeychain: true
        )
        return true
    }

    private func storeRawPassphrase(
        _ passphrase: String,
        serviceName: String,
        keyID: String,
        useDataProtectionKeychain: Bool
    ) throws {
        try deleteRawPassphrase(
            serviceName: serviceName,
            keyID: keyID,
            useDataProtectionKeychain: useDataProtectionKeychain
        )

        var query = rawPassphraseQuery(
            serviceName: serviceName,
            keyID: keyID,
            useDataProtectionKeychain: useDataProtectionKeychain
        )
        query[kSecValueData as String] = Data(passphrase.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    private func rawPassphrase(
        serviceName: String,
        keyID: String,
        useDataProtectionKeychain: Bool,
        generic: Data? = nil
    ) throws -> String? {
        var query = rawPassphraseQuery(
            serviceName: serviceName,
            keyID: keyID,
            useDataProtectionKeychain: useDataProtectionKeychain,
            generic: generic
        )
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        switch status {
        case errSecSuccess:
            guard let data = result as? Data else {
                return nil
            }
            return String(data: data, encoding: .utf8)
        case errSecItemNotFound:
            return nil
        default:
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    private func deleteRawPassphrase(
        serviceName: String,
        keyID: String,
        useDataProtectionKeychain: Bool
    ) throws {
        let query = rawPassphraseQuery(
            serviceName: serviceName,
            keyID: keyID,
            useDataProtectionKeychain: useDataProtectionKeychain
        )

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    private func rawPassphraseQuery(
        serviceName: String,
        keyID: String,
        useDataProtectionKeychain: Bool,
        generic: Data? = nil
    ) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: keyID
        ]

        if useDataProtectionKeychain {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        if let generic {
            query[kSecAttrGeneric as String] = generic
        }

        return query
    }
}

private final class PassphraseDataCaptureSecItemClient: SecItemClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _capturedValueData: NSData?
    private var _valueDataBytesDuringAdd: [UInt8]?

    var capturedValueData: NSData? {
        lock.lock(); defer { lock.unlock() }
        return _capturedValueData
    }

    var valueDataBytesDuringAdd: [UInt8]? {
        lock.lock(); defer { lock.unlock() }
        return _valueDataBytesDuringAdd
    }

    func add(_ attributes: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        let dict = attributes as NSDictionary
        if let valueData = dict[kSecValueData as String] as? NSData {
            let bytes = valueData.bytes.bindMemory(to: UInt8.self, capacity: valueData.length)
            lock.lock()
            _capturedValueData = valueData
            _valueDataBytesDuringAdd = Array(UnsafeBufferPointer(start: bytes, count: valueData.length))
            lock.unlock()
        }
        return errSecSuccess
    }

    func copyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        errSecItemNotFound
    }

    func update(_ query: CFDictionary, _ attributesToUpdate: CFDictionary) -> OSStatus {
        // Matches copyMatching: no item exists yet, so writes fall through to add.
        errSecItemNotFound
    }

    func delete(_ query: CFDictionary) -> OSStatus {
        errSecItemNotFound
    }
}

/// Minimal in-memory Keychain keyed by (Data Protection flag, account).
private final class InMemorySecItemClient: SecItemClient, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    private var _failingWriteStatus: OSStatus?
    private var _lastWrittenAccessibility: String?

    var failingWriteStatus: OSStatus? {
        get { lock.lock(); defer { lock.unlock() }; return _failingWriteStatus }
        set { lock.lock(); _failingWriteStatus = newValue; lock.unlock() }
    }

    var lastWrittenAccessibility: String? {
        lock.lock(); defer { lock.unlock() }
        return _lastWrittenAccessibility
    }

    private func itemKey(_ query: NSDictionary) -> String {
        let usesDataProtection = (query[kSecUseDataProtectionKeychain as String] as? Bool) == true
        return "\(usesDataProtection):\(query[kSecAttrAccount as String] as? String ?? "")"
    }

    private func copyValue(_ attributes: NSDictionary) -> Data? {
        guard let value = attributes[kSecValueData as String] as? NSData else { return nil }
        return Data(bytes: value.bytes, count: value.length)
    }

    func add(_ attributes: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        let dict = attributes as NSDictionary
        lock.lock(); defer { lock.unlock() }
        if let status = _failingWriteStatus { return status }
        let key = itemKey(dict)
        guard items[key] == nil else { return errSecDuplicateItem }
        items[key] = copyValue(dict)
        _lastWrittenAccessibility = dict[kSecAttrAccessible as String] as? String
        return errSecSuccess
    }

    func copyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        let dict = query as NSDictionary
        lock.lock(); defer { lock.unlock() }
        guard let value = items[itemKey(dict)] else { return errSecItemNotFound }
        if (dict[kSecReturnData as String] as? Bool) == true {
            result?.pointee = value as CFData
        }
        return errSecSuccess
    }

    func update(_ query: CFDictionary, _ attributesToUpdate: CFDictionary) -> OSStatus {
        let key = itemKey(query as NSDictionary)
        let attributes = attributesToUpdate as NSDictionary
        lock.lock(); defer { lock.unlock() }
        if let status = _failingWriteStatus { return status }
        guard items[key] != nil else { return errSecItemNotFound }
        if let value = copyValue(attributes) {
            items[key] = value
        }
        if let accessibility = attributes[kSecAttrAccessible as String] as? String {
            _lastWrittenAccessibility = accessibility
        }
        return errSecSuccess
    }

    func delete(_ query: CFDictionary) -> OSStatus {
        let key = itemKey(query as NSDictionary)
        lock.lock(); defer { lock.unlock() }
        return items.removeValue(forKey: key) == nil ? errSecItemNotFound : errSecSuccess
    }
}
