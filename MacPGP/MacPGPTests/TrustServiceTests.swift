//
//  TrustServiceTests.swift
//  MacPGPTests
//
//  Created by auto-claude on 10/02/26.
//

import Foundation
@testable import MacPGP
import RNPKit
import Testing

@MainActor
@Suite("TrustService Tests")
struct TrustServiceTests {

    // MARK: - Helper Methods

    /// Create a mock key model with specified trust level
    private func createMockKey(
        email: String,
        trustLevel: TrustLevel,
        isSecret: Bool = false,
        isExpired: Bool = false,
        isRevoked: Bool = false
    ) throws -> PGPKeyModel {
        let keyGen = KeyGenerator()
        keyGen.keyBitsLength = 2048
        let rawKey = try keyGen.generate(for: email, passphrase: "test")

        let key = PGPKeyModel(
            from: rawKey,
            isVerified: trustLevel != .unknown,
            verificationDate: trustLevel != .unknown ? Date() : nil,
            verificationMethod: trustLevel != .unknown ? .trusted : nil,
            trustLevel: trustLevel
        )

        if isExpired || isRevoked {
            // Expiration is now derived from `expirationDate`; force expiry by
            // copying with a date in the past.
            return PGPKeyModel(
                copying: key,
                expirationDate: isExpired ? Date().addingTimeInterval(-3600) : nil,
                isRevoked: isRevoked
            )
        }

        return key
    }

    // MARK: - Helper Method Tests

    @Test("Get certifying keys filters by trust level")
    func testGetCertifyingKeys() {
        let keyringService = KeyringService()
        let trustService = TrustService(keyringService: keyringService)

        let certifyingKeys = trustService.getCertifyingKeys()

        // Certifying keys must have full or ultimate trust
        for key in certifyingKeys {
            #expect(key.trustLevel == .full || key.trustLevel == .ultimate)
        }

        // All certifying keys should have canCertify == true
        for key in certifyingKeys {
            #expect(key.trustLevel.canCertify == true)
        }
    }

    @Test("Is key valid for encryption - valid key")
    func testIsKeyValidForEncryptionValid() throws {
        let keyringService = KeyringService()
        let trustService = TrustService(keyringService: keyringService)

        let validKey = try createMockKey(email: "valid@test.com", trustLevel: .full)

        let isValid = trustService.isKeyValidForEncryption(validKey)

        #expect(isValid == true)
    }

    @Test("Is key valid for encryption - never trust key")
    func testIsKeyValidForEncryptionNever() throws {
        let keyringService = KeyringService()
        let trustService = TrustService(keyringService: keyringService)

        let neverKey = try createMockKey(email: "never@test.com", trustLevel: .never)

        let isValid = trustService.isKeyValidForEncryption(neverKey)

        #expect(isValid == false)
    }

    @Test("Is key valid for encryption - expired key")
    func testIsKeyValidForEncryptionExpired() throws {
        let keyringService = KeyringService()
        let trustService = TrustService(keyringService: keyringService)

        let expiredKey = try createMockKey(email: "expired@test.com", trustLevel: .full, isExpired: true)

        let isValid = trustService.isKeyValidForEncryption(expiredKey)

        #expect(isValid == false)
    }

    @Test("Is key valid for encryption - revoked key")
    func testIsKeyValidForEncryptionRevoked() throws {
        let keyringService = KeyringService()
        let trustService = TrustService(keyringService: keyringService)

        let revokedKey = try createMockKey(email: "revoked@test.com", trustLevel: .full, isRevoked: true)

        let isValid = trustService.isKeyValidForEncryption(revokedKey)

        #expect(isValid == false)
    }

    @Test("Is key valid for encryption - unknown trust key is still valid")
    func testIsKeyValidForEncryptionUnknown() throws {
        let keyringService = KeyringService()
        let trustService = TrustService(keyringService: keyringService)

        let unknownKey = try createMockKey(email: "unknown@test.com", trustLevel: .unknown)

        let isValid = trustService.isKeyValidForEncryption(unknownKey)

        // Unknown trust keys are still valid for encryption
        #expect(isValid == true)
    }

    @Test("Get trust warning for never-trusted key")
    func testGetTrustWarningNever() throws {
        let keyringService = KeyringService()
        let trustService = TrustService(keyringService: keyringService)

        let neverKey = try createMockKey(email: "never@test.com", trustLevel: .never)

        let warning = trustService.getTrustWarning(for: neverKey)

        #expect(warning != nil)
        #expect(warning?.contains("Never Trust") == true)
    }

    @Test("Get trust warning for unknown key")
    func testGetTrustWarningUnknown() throws {
        let keyringService = KeyringService()
        let trustService = TrustService(keyringService: keyringService)

        let unknownKey = try createMockKey(email: "unknown@test.com", trustLevel: .unknown)

        let warning = trustService.getTrustWarning(for: unknownKey)

        #expect(warning != nil)
        #expect(warning?.contains("unknown trust level") == true)
    }

    @Test("Get trust warning for expired key")
    func testGetTrustWarningExpired() throws {
        let keyringService = KeyringService()
        let trustService = TrustService(keyringService: keyringService)

        let expiredKey = try createMockKey(email: "expired@test.com", trustLevel: .full, isExpired: true)

        let warning = trustService.getTrustWarning(for: expiredKey)

        #expect(warning != nil)
        #expect(warning?.contains("expired") == true)
    }

    @Test("Get trust warning for revoked key")
    func testGetTrustWarningRevoked() throws {
        let keyringService = KeyringService()
        let trustService = TrustService(keyringService: keyringService)

        let revokedKey = try createMockKey(email: "revoked@test.com", trustLevel: .full, isRevoked: true)

        let warning = trustService.getTrustWarning(for: revokedKey)

        #expect(warning != nil)
        #expect(warning?.contains("revoked") == true)
    }

    @Test("Get trust warning returns nil for fully trusted key")
    func testGetTrustWarningNone() throws {
        let keyringService = KeyringService()
        let trustService = TrustService(keyringService: keyringService)

        let ultimateKey = try createMockKey(email: "ultimate@test.com", trustLevel: .ultimate, isSecret: true)

        let warning = trustService.getTrustWarning(for: ultimateKey)

        #expect(warning == nil)
    }
}
