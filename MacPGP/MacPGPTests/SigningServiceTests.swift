//
//  SigningServiceTests.swift
//  MacPGPTests
//
//  Created by auto-claude on 04/02/26.
//

import Foundation
@testable import MacPGP
import RNPKit
import Testing

@MainActor
@Suite("SigningService Tests")
struct SigningServiceTests {

    // MARK: - Test Helpers

    func makeIsolatedKeyring() -> KeyringService {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SigningServiceTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Keyring", isDirectory: true)

        return KeyringService(persistence: KeyringPersistence(directoryOverride: directory))
    }

    func createTestKeyPair(email: String, passphrase: String) throws -> PGPKeyModel {
        let keyGen = KeyGenerator()
        keyGen.keyBitsLength = 2048
        let key = try keyGen.generate(for: email, passphrase: passphrase)
        return PGPKeyModel(from: key)
    }

    private struct Environment {
        let service: SigningService
        let keyring: KeyringService
        let signerKey: PGPKeyModel
    }

    private func setupTestEnvironment() throws -> Environment {
        let keyring = makeIsolatedKeyring()

        let signerKey = try createTestKeyPair(email: "signer@test.local", passphrase: "signer-pass")

        try? keyring.addKey(signerKey.rawKey)

        let service = SigningService(keyringService: keyring)

        return Environment(
            service: service,
            keyring: keyring,
            signerKey: signerKey
        )
    }

    func cleanupTestKeys(keyring: KeyringService, keys: [PGPKeyModel]) {
        for key in keys {
            try? keyring.deleteKey(key)
        }
    }

    // MARK: - Data Signing Tests

    @Test("Sign data successfully with detached signature")
    func testSignDataDetached() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testData = Data("Hello, World!".utf8)

        let signedData = try env.service.sign(
            data: testData,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: true,
            armored: true
        )

        #expect(!signedData.isEmpty)
        #expect(signedData != testData)

        if let armoredString = String(data: signedData, encoding: .utf8) {
            #expect(armoredString.contains("-----BEGIN PGP SIGNATURE-----"))
        }
    }

    @Test("Sign data successfully with inline signature")
    func testSignDataInline() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testData = Data("Inline signature test".utf8)

        let signedData = try env.service.sign(
            data: testData,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: false,
            armored: true
        )

        #expect(!signedData.isEmpty)

        if let armoredString = String(data: signedData, encoding: .utf8) {
            #expect(armoredString.contains("-----BEGIN PGP MESSAGE-----"))
        }
    }

    @Test("Sign data without armor")
    func testSignDataBinary() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testData = Data("Binary signature".utf8)

        let signedData = try env.service.sign(
            data: testData,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: true,
            armored: false
        )

        #expect(!signedData.isEmpty)

        let dataString = String(data: signedData, encoding: .utf8)
        #expect(dataString == nil || !dataString!.contains("-----BEGIN PGP"))
    }

    @Test("Sign data throws error with wrong passphrase")
    func testSignDataWrongPassphrase() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testData = Data("Test".utf8)

        #expect(throws: OperationError.self) {
            try env.service.sign(
                data: testData,
                using: env.signerKey,
                passphrase: "wrong-passphrase",
                detached: true
            )
        }
    }

    @Test("Sign data throws error with key not found")
    func testSignDataKeyNotFound() throws {
        let keyring = KeyringService()
        let service = SigningService(keyringService: keyring)

        let fakeKey = try createTestKeyPair(email: "fake@test.local", passphrase: "pass")
        let testData = Data("Test".utf8)

        #expect(throws: OperationError.self) {
            try service.sign(
                data: testData,
                using: fakeKey,
                passphrase: "pass",
                detached: true
            )
        }
    }

    // MARK: - Message Signing Tests

    @Test("Sign message with cleartext signature")
    func testSignMessageCleartext() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testMessage = "This is a cleartext signed message"

        let signedMessage = try env.service.sign(
            message: testMessage,
            using: env.signerKey,
            passphrase: "signer-pass",
            cleartext: true,
            detached: false,
            armored: true
        )

        #expect(!signedMessage.isEmpty)
        #expect(signedMessage.contains("-----BEGIN PGP SIGNED MESSAGE-----"))
        #expect(signedMessage.contains("-----BEGIN PGP SIGNATURE-----"))
        #expect(signedMessage.contains(testMessage))
    }

    @Test("Sign message with inline signature")
    func testSignMessageInline() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testMessage = "Inline signed message"

        let signedMessage = try env.service.sign(
            message: testMessage,
            using: env.signerKey,
            passphrase: "signer-pass",
            cleartext: false,
            detached: false,
            armored: true
        )

        #expect(!signedMessage.isEmpty)
        #expect(signedMessage.contains("-----BEGIN PGP MESSAGE-----"))
    }

    @Test("Sign message with detached signature")
    func testSignMessageDetached() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testMessage = "Message with detached signature"

        let signature = try env.service.sign(
            message: testMessage,
            using: env.signerKey,
            passphrase: "signer-pass",
            cleartext: false,
            detached: true,
            armored: true
        )

        #expect(!signature.isEmpty)
        #expect(signature.contains("-----BEGIN PGP SIGNATURE-----"))
        #expect(!signature.contains(testMessage))
    }

    @Test("Sign message without armor returns base64")
    func testSignMessageBinary() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testMessage = "Binary message signature"

        let signature = try env.service.sign(
            message: testMessage,
            using: env.signerKey,
            passphrase: "signer-pass",
            cleartext: false,
            detached: true,
            armored: false
        )

        #expect(!signature.isEmpty)
        #expect(!signature.contains("-----BEGIN PGP"))

        let decoded = Data(base64Encoded: signature)
        #expect(decoded != nil)
    }

    @Test("Sign message with wrong passphrase throws error")
    func testSignMessageWrongPassphrase() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testMessage = "Test message"

        #expect(throws: OperationError.self) {
            try env.service.sign(
                message: testMessage,
                using: env.signerKey,
                passphrase: "wrong-pass",
                cleartext: true
            )
        }
    }

    // MARK: - File Signing Tests

    @Test("Sign file with detached signature")
    func testSignFileDetached() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let tempDir = FileManager.default.temporaryDirectory
        let testFile = tempDir.appendingPathComponent("test-sign-\(UUID().uuidString).txt")
        let testContent = "File content to sign"
        try testContent.write(to: testFile, atomically: true, encoding: .utf8)

        defer {
            try? FileManager.default.removeItem(at: testFile)
        }

        let signatureFile = try env.service.sign(
            file: testFile,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: true,
            armored: true
        )

        defer {
            try? FileManager.default.removeItem(at: signatureFile)
        }

        #expect(FileManager.default.fileExists(atPath: signatureFile.path))
        #expect(signatureFile.pathExtension == "asc")

        let signatureContent = try String(contentsOf: signatureFile, encoding: .utf8)
        #expect(signatureContent.contains("-----BEGIN PGP SIGNATURE-----"))
    }

    @Test("Sign file with inline signature")
    func testSignFileInline() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let tempDir = FileManager.default.temporaryDirectory
        let testFile = tempDir.appendingPathComponent("test-inline-\(UUID().uuidString).txt")
        let testContent = "Inline signed file"
        try testContent.write(to: testFile, atomically: true, encoding: .utf8)

        defer {
            try? FileManager.default.removeItem(at: testFile)
        }

        let signedFile = try env.service.sign(
            file: testFile,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: false,
            armored: true
        )

        defer {
            try? FileManager.default.removeItem(at: signedFile)
        }

        #expect(FileManager.default.fileExists(atPath: signedFile.path))
        #expect(signedFile.pathExtension == "asc")

        let signedContent = try String(contentsOf: signedFile, encoding: .utf8)
        #expect(signedContent.contains("-----BEGIN PGP MESSAGE-----"))
    }

    @Test("Sign file with binary signature")
    func testSignFileBinary() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let tempDir = FileManager.default.temporaryDirectory
        let testFile = tempDir.appendingPathComponent("test-binary-sig-\(UUID().uuidString).txt")
        let testContent = "Binary signature file"
        try testContent.write(to: testFile, atomically: true, encoding: .utf8)

        defer {
            try? FileManager.default.removeItem(at: testFile)
        }

        let signatureFile = try env.service.sign(
            file: testFile,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: true,
            armored: false
        )

        defer {
            try? FileManager.default.removeItem(at: signatureFile)
        }

        #expect(FileManager.default.fileExists(atPath: signatureFile.path))
        #expect(signatureFile.pathExtension == "sig")
    }

    @Test("Sign file with custom output path")
    func testSignFileCustomOutput() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let tempDir = FileManager.default.temporaryDirectory
        let testFile = tempDir.appendingPathComponent("test-custom-\(UUID().uuidString).txt")
        let customOutput = tempDir.appendingPathComponent("custom-signature-\(UUID().uuidString).sig")
        let testContent = "Custom output test"
        try testContent.write(to: testFile, atomically: true, encoding: .utf8)

        defer {
            try? FileManager.default.removeItem(at: testFile)
            try? FileManager.default.removeItem(at: customOutput)
        }

        let outputFile = try env.service.sign(
            file: testFile,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: true,
            outputURL: customOutput,
            armored: false
        )

        #expect(outputFile == customOutput)
        #expect(FileManager.default.fileExists(atPath: outputFile.path))
    }

    @Test("Sign file with wrong passphrase throws error")
    func testSignFileWrongPassphrase() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let tempDir = FileManager.default.temporaryDirectory
        let testFile = tempDir.appendingPathComponent("test-wrong-pass-\(UUID().uuidString).txt")
        let testContent = "Test content"
        try testContent.write(to: testFile, atomically: true, encoding: .utf8)

        defer {
            try? FileManager.default.removeItem(at: testFile)
        }

        #expect(throws: OperationError.self) {
            try env.service.sign(
                file: testFile,
                using: env.signerKey,
                passphrase: "wrong-passphrase",
                detached: true
            )
        }
    }
}

extension SigningServiceTests {
    // MARK: - Data Verification Tests

    @Test("Verify signed data successfully")
    func testVerifyData() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testData = Data("Data to verify".utf8)

        let signedData = try env.service.sign(
            data: testData,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: false,
            armored: true
        )

        let result = try env.service.verify(data: signedData)

        #expect(result.isValid)
        #expect(result.message == "Signature is valid")
    }

    @Test("Verify detached signature successfully")
    func testVerifyDetachedSignature() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testData = Data("Data with detached signature".utf8)

        let signature = try env.service.sign(
            data: testData,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: true,
            armored: false
        )

        let result = try env.service.verify(data: testData, signature: signature)

        #expect(result.isValid)
    }

    @Test("Verify unsigned malformed data returns verification error")
    func testVerifyUnsignedData() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let unsignedData = Data("This is just plain text, not signed".utf8)

        let result = try env.service.verify(data: unsignedData)

        #expect(!result.isValid)
        #expect(result.isError)
    }

    @Test("Verify without keys returns verification error")
    func testVerifyWithoutKeysReturnsErrorState() throws {
        let keyring = makeIsolatedKeyring()
        let service = SigningService(keyringService: keyring)

        let result = try service.verify(data: Data("unsigned".utf8))

        #expect(!result.isValid)
        #expect(result.isError)
        #expect(result.message == "No keys available for verification")
    }

    @Test("Verify invalid signature returns invalid")
    func testVerifyInvalidSignature() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testData = Data("Original data".utf8)
        let tamperedData = Data("Tampered data".utf8)

        let signature = try env.service.sign(
            data: testData,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: true,
            armored: false
        )

        let result = try env.service.verify(data: tamperedData, signature: signature)

        #expect(!result.isValid)
    }

    // MARK: - Message Verification Tests

    @Test("Verify cleartext signed message successfully")
    func testVerifyCleartextMessage() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testMessage = "Cleartext message to verify"

        let signedMessage = try env.service.sign(
            message: testMessage,
            using: env.signerKey,
            passphrase: "signer-pass",
            cleartext: true,
            detached: false,
            armored: true
        )

        let result = try env.service.verify(message: signedMessage)

        #expect(result.isValid)
        // Cleartext verification returns librnp's recovered canonical content
        // (normalized line endings, line-ending terminated); compare modulo that.
        #expect(result.originalMessage?.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: CharacterSet(charactersIn: "\n")) == testMessage)
    }

    @Test("Verify inline signed message successfully")
    func testVerifyInlineMessage() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testMessage = "Inline signed message"

        let signedMessage = try env.service.sign(
            message: testMessage,
            using: env.signerKey,
            passphrase: "signer-pass",
            cleartext: false,
            detached: false,
            armored: true
        )

        let result = try env.service.verify(message: signedMessage)

        #expect(result.isValid)
    }

    @Test("Verify message with detached signature successfully")
    func testVerifyMessageDetachedSignature() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testMessage = "Message for detached verification"

        let signature = try env.service.sign(
            message: testMessage,
            using: env.signerKey,
            passphrase: "signer-pass",
            cleartext: false,
            detached: true,
            armored: true
        )

        let result = try env.service.verify(message: testMessage, signature: signature)

        #expect(result.isValid)
    }

    @Test("Verify tampered cleartext message returns invalid")
    func testVerifyTamperedCleartextMessage() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let testMessage = "Original message"

        let signedMessage = try env.service.sign(
            message: testMessage,
            using: env.signerKey,
            passphrase: "signer-pass",
            cleartext: true,
            detached: false,
            armored: true
        )

        let tamperedMessage = signedMessage.replacingOccurrences(of: "Original message", with: "Tampered message")

        let result = try env.service.verify(message: tamperedMessage)

        #expect(!result.isValid)
    }

    // MARK: - File Verification Tests

    @Test("Verify signed file successfully")
    func testVerifyFile() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let tempDir = FileManager.default.temporaryDirectory
        let testFile = tempDir.appendingPathComponent("verify-file-\(UUID().uuidString).txt")
        let testContent = "File to verify"
        try testContent.write(to: testFile, atomically: true, encoding: .utf8)

        defer {
            try? FileManager.default.removeItem(at: testFile)
        }

        let signatureFile = try env.service.sign(
            file: testFile,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: true,
            armored: true
        )

        defer {
            try? FileManager.default.removeItem(at: signatureFile)
        }

        let result = try env.service.verify(file: testFile, signatureFile: signatureFile)

        #expect(result.isValid)
    }

    @Test("Verify inline signed file successfully")
    func testVerifyInlineSignedFile() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let tempDir = FileManager.default.temporaryDirectory
        let testFile = tempDir.appendingPathComponent("inline-verify-\(UUID().uuidString).txt")
        let testContent = "Inline signed file content"
        try testContent.write(to: testFile, atomically: true, encoding: .utf8)

        defer {
            try? FileManager.default.removeItem(at: testFile)
        }

        let signedFile = try env.service.sign(
            file: testFile,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: false,
            armored: true
        )

        defer {
            try? FileManager.default.removeItem(at: signedFile)
        }

        let result = try env.service.verify(file: signedFile)

        #expect(result.isValid)
    }

    @Test("Verify tampered file returns invalid")
    func testVerifyTamperedFile() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let tempDir = FileManager.default.temporaryDirectory
        let testFile = tempDir.appendingPathComponent("tampered-\(UUID().uuidString).txt")
        let testContent = "Original file content"
        try testContent.write(to: testFile, atomically: true, encoding: .utf8)

        defer {
            try? FileManager.default.removeItem(at: testFile)
        }

        let signatureFile = try env.service.sign(
            file: testFile,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: true,
            armored: true
        )

        defer {
            try? FileManager.default.removeItem(at: signatureFile)
        }

        let tamperedContent = "Tampered file content"
        try tamperedContent.write(to: testFile, atomically: true, encoding: .utf8)

        let result = try env.service.verify(file: testFile, signatureFile: signatureFile)

        #expect(!result.isValid)
    }

    // MARK: - Round-trip Integration Tests

    @Test("Full sign-verify round trip for data")
    func testDataSignVerifyRoundTrip() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let originalData = Data("Round trip test data 🔐".utf8)

        let signed = try env.service.sign(
            data: originalData,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: false,
            armored: true
        )

        let verified = try env.service.verify(data: signed)

        #expect(verified.isValid)
        #expect(verified.message == "Signature is valid")
    }

    @Test("Full sign-verify round trip for cleartext message")
    func testCleartextMessageRoundTrip() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let originalMessage = "Round trip cleartext message 📝"

        let signed = try env.service.sign(
            message: originalMessage,
            using: env.signerKey,
            passphrase: "signer-pass",
            cleartext: true
        )

        let verified = try env.service.verify(message: signed)

        #expect(verified.isValid)
        // Recovered canonical content (see #138): compare modulo line endings.
        let recovered = verified.originalMessage?
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
        #expect(recovered == originalMessage)
    }

    @Test("Full sign-verify round trip for file")
    func testFileSignVerifyRoundTrip() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let tempDir = FileManager.default.temporaryDirectory
        let testFile = tempDir.appendingPathComponent("roundtrip-\(UUID().uuidString).txt")
        let testContent = "File round trip test 📁"
        try testContent.write(to: testFile, atomically: true, encoding: .utf8)

        defer {
            try? FileManager.default.removeItem(at: testFile)
        }

        let signatureFile = try env.service.sign(
            file: testFile,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: true,
            armored: true
        )

        defer {
            try? FileManager.default.removeItem(at: signatureFile)
        }

        let verified = try env.service.verify(file: testFile, signatureFile: signatureFile)

        #expect(verified.isValid)
    }

    @Test("Detached signature round trip for data")
    func testDetachedSignatureRoundTrip() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let originalData = Data("Detached signature test".utf8)

        let signature = try env.service.sign(
            data: originalData,
            using: env.signerKey,
            passphrase: "signer-pass",
            detached: true,
            armored: false
        )

        let verified = try env.service.verify(data: originalData, signature: signature)

        #expect(verified.isValid)
    }

    @Test("Detached signature round trip for message")
    func testDetachedMessageSignatureRoundTrip() throws {
        let env = try setupTestEnvironment()
        defer { cleanupTestKeys(keyring: env.keyring, keys: [env.signerKey]) }

        let originalMessage = "Message with detached sig"

        let signature = try env.service.sign(
            message: originalMessage,
            using: env.signerKey,
            passphrase: "signer-pass",
            cleartext: false,
            detached: true,
            armored: true
        )

        let verified = try env.service.verify(message: originalMessage, signature: signature)

        #expect(verified.isValid)
    }

    // MARK: - VerificationResult / VerificationOutcome

    @Test("VerificationResult.valid has correct outcome, computed properties and copy")
    func testVerificationResultValidFactory() {
        let result = VerificationResult.valid(signer: nil, date: nil)

        #expect(result.outcome == .valid)
        #expect(result.isValid)
        #expect(!result.isError)
        #expect(result.title == "Signature Valid")
        #expect(result.symbolName == "checkmark.seal.fill")
        #expect(result.message == "Signature is valid")
        #expect(result.signerKey == nil)
        #expect(result.signatureDate == nil)
        #expect(result.originalMessage == nil)
    }

    @Test("VerificationResult.valid preserves signer key and date")
    func testVerificationResultValidWithSignerAndDate() {
        let date = Date(timeIntervalSince1970: 1_000_000)
        let result = VerificationResult.valid(signer: nil, date: date, originalMessage: "hello")

        #expect(result.isValid)
        #expect(result.signatureDate == date)
        #expect(result.originalMessage == "hello")
    }

    @Test("VerificationResult.invalid has correct outcome, computed properties and copy")
    func testVerificationResultInvalidFactory() {
        let result = VerificationResult.invalid(reason: "Bad signature bytes")

        #expect(result.outcome == .invalidSignature)
        #expect(!result.isValid)
        #expect(!result.isError)
        #expect(result.title == "Signature Invalid")
        #expect(result.symbolName == "xmark.seal.fill")
        #expect(result.message == "Bad signature bytes")
        #expect(result.signerKey == nil)
        #expect(result.signatureDate == nil)
    }

    @Test("VerificationResult.verificationError has correct outcome, computed properties and copy")
    func testVerificationResultVerificationErrorFactory() {
        let result = VerificationResult.verificationError(reason: "No keys available for verification")

        #expect(result.outcome == .error)
        #expect(!result.isValid)
        #expect(result.isError)
        #expect(result.title == "Verification Error")
        #expect(result.symbolName == "exclamationmark.triangle.fill")
        #expect(result.message == "No keys available for verification")
        #expect(result.signerKey == nil)
        #expect(result.signatureDate == nil)
    }

    @Test("VerificationOutcome enum covers all three distinct cases")
    func testVerificationOutcomeAllCases() {
        let valid = VerificationResult.valid(signer: nil, date: nil)
        let invalid = VerificationResult.invalid(reason: "bad")
        let error = VerificationResult.verificationError(reason: "missing keys")

        // Each has a distinct outcome
        #expect(valid.outcome != invalid.outcome)
        #expect(valid.outcome != error.outcome)
        #expect(invalid.outcome != error.outcome)
    }

    @Test("isValid and isError are mutually exclusive for valid result")
    func testValidResultIsNotAnError() {
        let result = VerificationResult.valid(signer: nil, date: nil)
        #expect(result.isValid && !result.isError)
    }

    @Test("isValid and isError are mutually exclusive for invalidSignature result")
    func testInvalidSignatureResultIsNeitherValidNorError() {
        let result = VerificationResult.invalid(reason: "reason")
        #expect(!result.isValid && !result.isError)
    }

    @Test("isValid and isError are mutually exclusive for error result")
    func testErrorResultIsNotValid() {
        let result = VerificationResult.verificationError(reason: "reason")
        #expect(!result.isValid && result.isError)
    }

    @Test("Verify with no keys in isolated keyring returns verificationError outcome")
    func testVerifyWithNoKeysReturnsErrorOutcome() throws {
        let keyring = makeIsolatedKeyring()
        let service = SigningService(keyringService: keyring)

        let result = try service.verify(message: "unsigned message")

        #expect(result.outcome == .error)
        #expect(result.isError)
        #expect(!result.isValid)
    }
}
