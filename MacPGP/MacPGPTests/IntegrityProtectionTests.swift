//
//  IntegrityProtectionTests.swift
//  MacPGPTests
//
//  Coverage for issue #171: a message encrypted with a legacy Symmetrically
//  Encrypted Data packet (tag 9, no MDC) must be refused by every decryption
//  path, and a file decryption must not leave plaintext behind.
//
//  Fixtures: `no_mdc_testkey.asc` is an RSA key (passphrase below) and
//  `no_mdc_message.asc` is a PKESK + SED message encrypted to its subkey.
//

import Foundation
import RNPKit
import Testing
@testable import MacPGP

@Suite("Integrity protection (#171)")
struct IntegrityProtectionTests {
    private let passphrase = "TestPassword123!"

    private final class BundleToken {}

    private func fixtureURL(_ name: String) throws -> URL {
        let bundle = Bundle(for: BundleToken.self)
        guard let url = bundle.url(forResource: name, withExtension: "asc", subdirectory: "Resources")
            ?? bundle.url(forResource: name, withExtension: "asc") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return url
    }

    private func fixtureKey() throws -> Key {
        let keys = try RNP.readKeys(from: Data(contentsOf: fixtureURL("no_mdc_testkey")))
        return try #require(keys.first)
    }

    @Test("in-memory decryption refuses a message without MDC")
    func testInMemoryDecryptionRefusesNoMDC() throws {
        let key = try fixtureKey()
        let message = try Data(contentsOf: fixtureURL("no_mdc_message"))

        #expect(throws: OperationError.self) {
            _ = try PGPDecryption.decrypt(data: message, using: key, passphrase: passphrase)
        }
        do {
            _ = try PGPDecryption.decrypt(data: message, usingAnySecretKeyIn: [key], passphrase: passphrase)
            Issue.record("decryption should have been refused")
        } catch OperationError.integrityProtectionMissing {
            // expected
        }
    }

    @Test("file decryption refuses a message without MDC and publishes no output")
    func testFileDecryptionRefusesNoMDC() throws {
        let key = try fixtureKey()
        let input = try fixtureURL("no_mdc_message")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacPGP-IntegrityTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("plaintext.txt")
        let material = KeyringDecryptionMaterial(key: key)

        do {
            try SecureScopedFileAccess.writeFileWithoutOverwriting(finalOutput: output, scopedBy: nil) { tempPath in
                try material.decryptFile(inputPath: input.path, outputPath: tempPath, passphrase: passphrase)
            }
            Issue.record("decryption should have been refused")
        } catch OperationError.integrityProtectionMissing {
            // expected
        }

        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(leftovers.isEmpty)
    }

    @Test("integrity-protected messages still decrypt")
    func testProtectedMessageDecrypts() throws {
        let key = try fixtureKey()
        let plaintext = Data("integrity protected".utf8)
        let ciphertext = try RNP.encrypt(plaintext, addSignature: false, using: [key])

        #expect(try PGPDecryption.decrypt(data: ciphertext, using: key, passphrase: passphrase) == plaintext)
    }

    @Test("the refusal maps to a user-facing error")
    func testErrorMapping() {
        #expect(OperationError.from(RNPError.missingIntegrityProtection).errorDescription
            == OperationError.integrityProtectionMissing.errorDescription)
        #expect(OperationError.integrityProtectionMissing.errorDescription?.isEmpty == false)
    }
}
