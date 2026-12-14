//
//  StreamingFileCryptoTests.swift
//  MacPGPTests
//
//  Coverage for the streaming/path-based file flows from issue #142:
//  auto-detect file decryption (which must stream and still report the key that
//  succeeded) and path-based file verification. These exercise the behavior the
//  scripts/check-streaming-file-paths.sh guard protects.
//

import Foundation
@testable import MacPGP
import RNPKit
import Testing

@MainActor
@Suite("Streaming File Crypto Tests (#142)")
struct StreamingFileCryptoTests {

    // MARK: - Helpers

    private func createTestKeyPair(email: String, passphrase: String) throws -> PGPKeyModel {
        let keyGen = KeyGenerator()
        keyGen.keyBitsLength = 2048
        let key = try keyGen.generate(for: email, passphrase: passphrase)
        return PGPKeyModel(from: key)
    }

    private struct Environment {
        let keyring: KeyringService
        let encryption: EncryptionService
        let signing: SigningService
        let verification: VerificationService
        let alice: PGPKeyModel
        let bob: PGPKeyModel
    }

    private func makeEnvironment() throws -> Environment {
        let keyring = KeyringService()
        let encryption = EncryptionService(keyringService: keyring)
        let signing = SigningService(keyringService: keyring)
        let verification = VerificationService(keyringService: keyring)
        let alice = try createTestKeyPair(email: "alice@stream.local", passphrase: "alice-secret-pass")
        let bob = try createTestKeyPair(email: "bob@stream.local", passphrase: "bob-secret-pass")
        try? keyring.addKey(alice.rawKey)
        try? keyring.addKey(bob.rawKey)
        return Environment(
            keyring: keyring,
            encryption: encryption,
            signing: signing,
            verification: verification,
            alice: alice,
            bob: bob
        )
    }

    private func cleanup(_ keyring: KeyringService, _ keys: [PGPKeyModel], _ files: [URL]) {
        for key in keys { try? keyring.deleteKey(key) }
        for file in files { try? FileManager.default.removeItem(at: file) }
    }

    private func writeTempFile(_ content: Data, ext: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("stream-\(UUID().uuidString).\(ext)")
        try content.write(to: url)
        return url
    }

    private func fileSize(of url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    private final class CancellationProbe: @unchecked Sendable {
        private let lock = NSLock()
        private let cancelAfterChecks: Int
        private var checks = 0

        init(cancelAfterChecks: Int) {
            self.cancelAfterChecks = cancelAfterChecks
        }

        func isCancelled() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            checks += 1
            return checks > cancelAfterChecks
        }

        var checkCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return checks
        }
    }

    // MARK: - Auto-detect streaming decryption

    @Test("Auto-detect file decryption attributes the correct key among several")
    func testTryDecryptFileAttributesCorrectKey() throws {
        let env = try makeEnvironment()
        let plaintext = "Auto-detect streaming decryption attributes the recipient."
        let plainFile = try writeTempFile(Data(plaintext.utf8), ext: "txt")

        // Encrypt to Bob only; keyring holds both Alice and Bob secret keys.
        let encryptedFile = try env.encryption.encrypt(file: plainFile, for: [env.bob], armored: false)
        try? FileManager.default.removeItem(at: plainFile)

        let (outputURL, foundKey) = try env.encryption.tryDecrypt(
            file: encryptedFile,
            passphrase: "bob-secret-pass"
        )
        defer { cleanup(env.keyring, [env.alice, env.bob], [encryptedFile, outputURL]) }

        #expect(foundKey.fingerprint == env.bob.fingerprint)
        let decrypted = try Data(contentsOf: outputURL)
        #expect(String(data: decrypted, encoding: .utf8) == plaintext)
    }

    @Test("Auto-detect async file decryption attributes the correct key")
    func testTryDecryptAsyncFileAttributesCorrectKey() async throws {
        let env = try makeEnvironment()
        let plaintext = "Async streaming auto-detect decryption."
        let plainFile = try writeTempFile(Data(plaintext.utf8), ext: "txt")

        let encryptedFile = try env.encryption.encrypt(file: plainFile, for: [env.bob], armored: true)
        try? FileManager.default.removeItem(at: plainFile)

        let (outputURL, foundKey) = try await env.encryption.tryDecryptAsync(
            file: encryptedFile,
            passphrase: "bob-secret-pass"
        )
        defer { cleanup(env.keyring, [env.alice, env.bob], [encryptedFile, outputURL]) }

        #expect(foundKey.fingerprint == env.bob.fingerprint)
        let decrypted = try Data(contentsOf: outputURL)
        #expect(String(data: decrypted, encoding: .utf8) == plaintext)
    }

    @Test("Auto-detect file decryption with the wrong passphrase throws")
    func testTryDecryptFileWrongPassphraseThrows() throws {
        let env = try makeEnvironment()
        let plainFile = try writeTempFile(Data("secret".utf8), ext: "txt")
        let encryptedFile = try env.encryption.encrypt(file: plainFile, for: [env.bob], armored: false)
        try? FileManager.default.removeItem(at: plainFile)
        defer { cleanup(env.keyring, [env.alice, env.bob], [encryptedFile]) }

        #expect(throws: OperationError.self) {
            _ = try env.encryption.tryDecrypt(file: encryptedFile, passphrase: "wrong-pass")
        }
    }

    @Test("Auto-detect streaming preserves a multi-megabyte binary file")
    func testTryDecryptStreamsLargeBinaryFile() async throws {
        let env = try makeEnvironment()

        // 4 MiB of random data exercises the streaming path (no fixture stored).
        var payload = Data(count: 4 * 1024 * 1024)
        payload.withUnsafeMutableBytes { buffer in
            if let base = buffer.baseAddress { arc4random_buf(base, buffer.count) }
        }
        let plainFile = try writeTempFile(payload, ext: "bin")
        let encryptedFile = try env.encryption.encrypt(file: plainFile, for: [env.bob], armored: false)
        try? FileManager.default.removeItem(at: plainFile)

        let (outputURL, foundKey) = try await env.encryption.tryDecryptAsync(
            file: encryptedFile,
            passphrase: "bob-secret-pass"
        )
        defer { cleanup(env.keyring, [env.alice, env.bob], [encryptedFile, outputURL]) }

        #expect(foundKey.fingerprint == env.bob.fingerprint)
        #expect(try Data(contentsOf: outputURL) == payload)
    }

    // MARK: - Cancellable streaming

    @Test("RNP file encryption cancellation predicate interrupts streaming")
    func testRNPEncryptFileCancellationInterruptsStreaming() throws {
        let env = try makeEnvironment()

        var payload = Data(count: 8 * 1024 * 1024)
        payload.withUnsafeMutableBytes { buffer in
            if let base = buffer.baseAddress { arc4random_buf(base, buffer.count) }
        }

        let plainFile = try writeTempFile(payload, ext: "bin")
        let outputFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("cancelled-stream-\(UUID().uuidString).gpg")
        let probe = CancellationProbe(cancelAfterChecks: 3)
        defer { cleanup(env.keyring, [env.alice, env.bob], [plainFile, outputFile]) }

        #expect(throws: CancellationError.self) {
            try RNP.encryptFile(
                inputPath: plainFile.path,
                outputPath: outputFile.path,
                armored: false,
                addSignature: false,
                using: [env.bob.rawKey],
                isCancelled: probe.isCancelled
            )
        }
        #expect(probe.checkCount > 3)
        #expect(FileManager.default.fileExists(atPath: outputFile.path) == false)
    }

    @Test("Try-decrypt file attribution does not guess a key without a fingerprint match")
    func testTryDecryptFileAttributionDoesNotGuessMissingFingerprint() throws {
        let env = try makeEnvironment()
        defer { cleanup(env.keyring, [env.alice, env.bob], []) }
        let candidates = KeyringDecryptionCandidates([
            (model: env.alice, key: env.alice.rawKey),
            (model: env.bob, key: env.bob.rawKey)
        ])

        let attributed = try candidates.model(forUsedFingerprint: env.bob.fingerprint.lowercased())
        #expect(attributed.fingerprint == env.bob.fingerprint)
        #expect(throws: OperationError.self) {
            _ = try candidates.model(forUsedFingerprint: nil)
        }
        #expect(throws: OperationError.self) {
            _ = try candidates.model(forUsedFingerprint: String(repeating: "A", count: 40))
        }
    }

    // MARK: - Path-based verification

    @Test("Path-based async detached verification is valid for an untampered file")
    func testVerifyAsyncDetachedValid() async throws {
        let env = try makeEnvironment()
        let content = "Detached path-based verification content."
        let originalFile = try writeTempFile(Data(content.utf8), ext: "txt")

        let signatureFile = try env.signing.sign(
            file: originalFile,
            using: env.alice,
            passphrase: "alice-secret-pass",
            detached: true,
            armored: true
        )
        defer { cleanup(env.keyring, [env.alice, env.bob], [originalFile, signatureFile]) }

        let result = try await env.verification.verifyAsync(file: originalFile, signatureFile: signatureFile)
        #expect(result.isValid)
        #expect(result.signerKey?.fingerprint == env.alice.fingerprint)
    }

    @Test("Path-based async detached verification fails when the file is tampered")
    func testVerifyAsyncDetachedTamperedFails() async throws {
        let env = try makeEnvironment()
        let originalFile = try writeTempFile(Data("original content".utf8), ext: "txt")

        let signatureFile = try env.signing.sign(
            file: originalFile,
            using: env.alice,
            passphrase: "alice-secret-pass",
            detached: true,
            armored: true
        )
        // Tamper with the signed content after signing.
        try Data("tampered content!".utf8).write(to: originalFile)
        defer { cleanup(env.keyring, [env.alice, env.bob], [originalFile, signatureFile]) }

        let result = try await env.verification.verifyAsync(file: originalFile, signatureFile: signatureFile)
        #expect(result.isValid == false)
    }

    // MARK: - Bounded Quick Look metadata

    @Test("Quick Look metadata for a large file reports recipients and the real size from a bounded read")
    func testMetadataBoundedForLargeFile() throws {
        let env = try makeEnvironment()

        // 4 MiB > the 512 KiB header limit, so extraction must take the bounded
        // path and still report the true file size and recipients.
        var payload = Data(count: 4 * 1024 * 1024)
        payload.withUnsafeMutableBytes { buffer in
            if let base = buffer.baseAddress { arc4random_buf(base, buffer.count) }
        }
        let plainFile = try writeTempFile(payload, ext: "bin")
        let encryptedFile = try env.encryption.encrypt(file: plainFile, for: [env.bob], armored: false)
        try? FileManager.default.removeItem(at: plainFile)
        defer { cleanup(env.keyring, [env.alice, env.bob], [encryptedFile]) }

        let onDiskSize = fileSize(of: encryptedFile)
        #expect(onDiskSize > Int64(PGPMetadataExtractor.defaultMetadataHeaderByteLimit))

        let metadata = try PGPMetadataExtractor().extractMetadata(from: encryptedFile)
        #expect(!metadata.recipientKeyIDs.isEmpty)
        // Reports the real file size, not the bounded prefix length.
        #expect(metadata.fileSize == onDiskSize)
        #expect(metadata.fileSize > Int64(PGPMetadataExtractor.defaultMetadataHeaderByteLimit))
    }

    @Test("Quick Look metadata only falls back to a whole-file read under the cap (#180)")
    func testMetadataFallbackIsBounded() throws {
        let env = try makeEnvironment()
        let plainFile = try writeTempFile(Data(repeating: 0x41, count: 64 * 1024), ext: "bin")
        let encryptedFile = try env.encryption.encrypt(file: plainFile, for: [env.bob], armored: false)
        try? FileManager.default.removeItem(at: plainFile)
        defer { cleanup(env.keyring, [env.alice, env.bob], [encryptedFile]) }
        let size = fileSize(of: encryptedFile)

        // A 16-byte header cannot be parsed, so only the whole-file fallback can
        // succeed. Above the cap it must not run.
        #expect(throws: Error.self) {
            _ = try PGPMetadataExtractor().extractMetadata(from: encryptedFile, maxHeaderBytes: 16, maxFullReadBytes: size - 1)
        }

        let metadata = try PGPMetadataExtractor().extractMetadata(from: encryptedFile, maxHeaderBytes: 16, maxFullReadBytes: size)
        #expect(!metadata.recipientKeyIDs.isEmpty)
    }

    @Test("Quick Look metadata for a small file still extracts recipients")
    func testMetadataSmallFile() throws {
        let env = try makeEnvironment()
        let plainFile = try writeTempFile(Data("small payload".utf8), ext: "txt")
        let encryptedFile = try env.encryption.encrypt(file: plainFile, for: [env.bob], armored: false)
        try? FileManager.default.removeItem(at: plainFile)
        defer { cleanup(env.keyring, [env.alice, env.bob], [encryptedFile]) }

        let metadata = try PGPMetadataExtractor().extractMetadata(from: encryptedFile)
        #expect(!metadata.recipientKeyIDs.isEmpty)
        #expect(metadata.fileSize == fileSize(of: encryptedFile))
    }
}
