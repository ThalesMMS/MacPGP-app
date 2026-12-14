//
//  EncryptedBackupEnvelopeTests.swift
//  MacPGPTests
//
//  Coverage for issue #127: versioned, self-describing, authenticated backup
//  envelope with V1 read-compatibility and bounded KDF parameters.
//

import CryptoKit
import Foundation
@testable import MacPGP
import Testing

@Suite("Encrypted Backup Envelope Tests")
struct EncryptedBackupEnvelopeTests {
    private let passphrase = "correct horse battery staple"
    private let plaintext = Data("-----BEGIN MACPGP BACKUP-----\nsecret keyring contents\n".utf8)

    private func fixedNonce() throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data: Data(repeating: 0x24, count: 12))
    }

    private func fixedSalt() -> Data {
        Data(repeating: 0x42, count: 16)
    }

    /// Assemble a V2 (or, with `magic`, V3) envelope from an explicit header and
    /// ciphertext body, used to exercise the open path with headers that `seal`
    /// would reject.
    private func makeV2Envelope(
        header: BackupEnvelopeHeader,
        combined: Data,
        magic: Data = EncryptedBackupEnvelope.v2Magic
    ) throws -> Data {
        let headerData = try EncryptedBackupEnvelope.encodeHeader(header)
        var out = magic
        let len = UInt32(headerData.count)
        out.append(contentsOf: [
            UInt8((len >> 24) & 0xFF), UInt8((len >> 16) & 0xFF),
            UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)
        ])
        out.append(headerData)
        out.append(combined)
        return out
    }

    private func validHeader(version: Int = 2, kdf: String? = nil, cipher: String? = nil, iterations: Int = 600_000) -> BackupEnvelopeHeader {
        BackupEnvelopeHeader(
            version: version,
            kdf: kdf ?? EncryptedBackupEnvelope.kdfPBKDF2HMACSHA256,
            kdfParams: BackupKDFParameters(iterations: iterations, keyLength: 32),
            salt: fixedSalt(),
            cipher: cipher ?? EncryptedBackupEnvelope.cipherAES256GCM,
            createdAt: nil
        )
    }

    // MARK: - Round trips

    @Test("New backups use the V3 (Argon2id) envelope and round trip (#182)")
    func testV3RoundTrip() throws {
        let sealed = try EncryptedBackupEnvelope.seal(plaintext, passphrase: passphrase)
        #expect(sealed.starts(with: EncryptedBackupEnvelope.v3Magic))
        #expect(EncryptedBackupEnvelope.detectedVersion(sealed) == 3)

        let opened = try EncryptedBackupEnvelope.open(sealed, passphrase: passphrase)
        #expect(opened == plaintext)
    }

    @Test("V2 envelope still opens (read compatibility)")
    func testV2RoundTrip() throws {
        let sealed = try EncryptedBackupEnvelope.sealV2(
            plaintext, passphrase: passphrase, salt: fixedSalt(), nonce: AES.GCM.Nonce(),
            iterations: 600_000, createdAt: nil
        )
        #expect(sealed.starts(with: EncryptedBackupEnvelope.v2Magic))
        #expect(EncryptedBackupEnvelope.detectedVersion(sealed) == 2)

        let opened = try EncryptedBackupEnvelope.open(sealed, passphrase: passphrase)
        #expect(opened == plaintext)
    }

    @Test("V1 legacy envelope still opens (read compatibility)")
    func testV1ReadCompatibility() throws {
        let sealedV1 = try EncryptedBackupEnvelope.sealV1(
            plaintext, passphrase: passphrase, salt: fixedSalt(), nonce: fixedNonce()
        )
        #expect(sealedV1.starts(with: EncryptedBackupEnvelope.v1Magic))
        #expect(EncryptedBackupEnvelope.detectedVersion(sealedV1) == 1)

        let opened = try EncryptedBackupEnvelope.open(sealedV1, passphrase: passphrase)
        #expect(opened == plaintext)
    }

    // MARK: - Deterministic test vector

    @Test("Deterministic V2 seal is byte-stable and self-describing")
    func testDeterministicVector() throws {
        let first = try EncryptedBackupEnvelope.sealV2(
            plaintext, passphrase: passphrase, salt: fixedSalt(), nonce: fixedNonce(),
            iterations: 600_000, createdAt: nil
        )
        let second = try EncryptedBackupEnvelope.sealV2(
            plaintext, passphrase: passphrase, salt: fixedSalt(), nonce: fixedNonce(),
            iterations: 600_000, createdAt: nil
        )
        #expect(first == second, "Identical inputs must produce identical envelopes")

        // The header is self-describing and decodes to the declared parameters.
        let magicEnd = EncryptedBackupEnvelope.v2Magic.count
        let headerLength = Int(first[magicEnd]) << 24 | Int(first[magicEnd + 1]) << 16
            | Int(first[magicEnd + 2]) << 8 | Int(first[magicEnd + 3])
        let headerData = first.subdata(in: (magicEnd + 4) ..< (magicEnd + 4 + headerLength))
        let header = try EncryptedBackupEnvelope.decodeHeader(headerData)
        #expect(header.version == 2)
        #expect(header.kdf == EncryptedBackupEnvelope.kdfPBKDF2HMACSHA256)
        #expect(header.cipher == EncryptedBackupEnvelope.cipherAES256GCM)
        #expect(header.kdfParams.iterations == 600_000)
        #expect(header.kdfParams.keyLength == 32)
        #expect(header.salt == fixedSalt())

        #expect(try EncryptedBackupEnvelope.open(first, passphrase: passphrase) == plaintext)
    }

    @Test("V3 header records the Argon2id cost (#182)")
    func testV3HeaderIsSelfDescribing() throws {
        let sealed = try EncryptedBackupEnvelope.sealV3(
            plaintext, passphrase: passphrase, salt: fixedSalt(), nonce: fixedNonce(),
            memoryKiB: 8 * 1024, iterations: 1, parallelism: 1, createdAt: nil
        )

        let magicEnd = EncryptedBackupEnvelope.v3Magic.count
        let headerLength = Int(sealed[magicEnd]) << 24 | Int(sealed[magicEnd + 1]) << 16
            | Int(sealed[magicEnd + 2]) << 8 | Int(sealed[magicEnd + 3])
        let header = try EncryptedBackupEnvelope.decodeHeader(
            sealed.subdata(in: (magicEnd + 4) ..< (magicEnd + 4 + headerLength))
        )
        #expect(header.version == 3)
        #expect(header.kdf == EncryptedBackupEnvelope.kdfArgon2id)
        #expect(header.kdfParams == BackupKDFParameters(iterations: 1, keyLength: 32, memoryKiB: 8 * 1024, parallelism: 1))
        #expect(try EncryptedBackupEnvelope.open(sealed, passphrase: passphrase) == plaintext)
    }

    @Test("validatedHeader parses V2/V3 headers without deriving a key (#185)")
    func testValidatedHeader() throws {
        let v3 = try EncryptedBackupEnvelope.sealV3(
            plaintext, passphrase: passphrase, salt: fixedSalt(), nonce: fixedNonce(),
            memoryKiB: 8 * 1024, iterations: 1, parallelism: 1, createdAt: nil
        )
        #expect(try EncryptedBackupEnvelope.validatedHeader(of: v3)?.kdf == EncryptedBackupEnvelope.kdfArgon2id)

        let v1 = try EncryptedBackupEnvelope.sealV1(plaintext, passphrase: passphrase, salt: fixedSalt(), nonce: fixedNonce())
        #expect(try EncryptedBackupEnvelope.validatedHeader(of: v1) == nil)

        #expect(throws: BackupEnvelopeError.malformed) {
            _ = try EncryptedBackupEnvelope.validatedHeader(of: Data("not an envelope".utf8))
        }
        let outOfBounds = try makeV2Envelope(header: validHeader(iterations: 2_000_000_000), combined: Data(repeating: 0, count: 40))
        #expect(throws: BackupEnvelopeError.kdfParametersOutOfBounds) {
            _ = try EncryptedBackupEnvelope.validatedHeader(of: outOfBounds)
        }
    }

    // MARK: - Unicode normalization (#182)

    private let nfcPassphrase = "senha com acentuação é ótima".precomposedStringWithCanonicalMapping
    private var nfdPassphrase: String { nfcPassphrase.decomposedStringWithCanonicalMapping }

    @Test("V3 opens with the passphrase in either normalization form")
    func testV3NormalizesPassphrase() throws {
        #expect(Data(nfcPassphrase.utf8) != Data(nfdPassphrase.utf8))
        let sealed = try EncryptedBackupEnvelope.sealV3(
            plaintext, passphrase: nfdPassphrase, salt: fixedSalt(), nonce: fixedNonce(),
            memoryKiB: 8 * 1024, iterations: 1, parallelism: 1, createdAt: nil
        )

        #expect(try EncryptedBackupEnvelope.open(sealed, passphrase: nfcPassphrase) == plaintext)
        #expect(try EncryptedBackupEnvelope.open(sealed, passphrase: nfdPassphrase) == plaintext)
    }

    @Test("V2 sealed with one normalization form opens with the other")
    func testV2NormalizationFallback() throws {
        let sealed = try EncryptedBackupEnvelope.sealV2(
            plaintext, passphrase: nfdPassphrase, salt: fixedSalt(), nonce: fixedNonce(),
            iterations: 100_000, createdAt: nil
        )

        #expect(try EncryptedBackupEnvelope.open(sealed, passphrase: nfcPassphrase) == plaintext)
        #expect(throws: BackupEnvelopeError.authenticationFailed) {
            _ = try EncryptedBackupEnvelope.open(sealed, passphrase: "a different passphrase")
        }
    }

    // MARK: - Tampering

    @Test("Wrong passphrase fails authentication")
    func testWrongPassphrase() throws {
        let sealed = try EncryptedBackupEnvelope.seal(plaintext, passphrase: passphrase)
        #expect(throws: BackupEnvelopeError.authenticationFailed) {
            _ = try EncryptedBackupEnvelope.open(sealed, passphrase: "wrong passphrase")
        }
    }

    @Test("Tampering with the ciphertext or tag fails authentication")
    func testTamperedCiphertext() throws {
        var sealed = try EncryptedBackupEnvelope.seal(plaintext, passphrase: passphrase)
        sealed[sealed.count - 1] ^= 0xFF // flip a tag byte
        #expect(throws: BackupEnvelopeError.authenticationFailed) {
            _ = try EncryptedBackupEnvelope.open(sealed, passphrase: passphrase)
        }
    }

    @Test("Tampering with the authenticated header fails to open")
    func testTamperedHeader() throws {
        var sealed = try EncryptedBackupEnvelope.sealV2(
            plaintext, passphrase: passphrase, salt: fixedSalt(), nonce: fixedNonce(),
            iterations: 600_000, createdAt: nil
        )
        // Flip a byte inside the JSON header (just past the magic + length prefix).
        let headerByteIndex = EncryptedBackupEnvelope.v2Magic.count + 4 + 2
        sealed[headerByteIndex] ^= 0x01
        // Either the JSON no longer decodes (malformed) or the AAD no longer
        // authenticates — both are typed failures, never a crash.
        #expect(throws: BackupEnvelopeError.self) {
            _ = try EncryptedBackupEnvelope.open(sealed, passphrase: passphrase)
        }
    }

    @Test("Truncated envelope is rejected, not trapped")
    func testTruncated() throws {
        let sealed = try EncryptedBackupEnvelope.seal(plaintext, passphrase: passphrase)
        let truncated = sealed.prefix(EncryptedBackupEnvelope.v2Magic.count + 6)
        #expect(throws: BackupEnvelopeError.self) {
            _ = try EncryptedBackupEnvelope.open(Data(truncated), passphrase: passphrase)
        }
    }

    @Test("Non-envelope data is reported as malformed")
    func testNotAnEnvelope() {
        #expect(!EncryptedBackupEnvelope.isEncryptedBackup(Data("hello".utf8)))
        #expect(throws: BackupEnvelopeError.malformed) {
            _ = try EncryptedBackupEnvelope.open(Data("not an envelope at all".utf8), passphrase: passphrase)
        }
    }

    // MARK: - Unknown version / KDF / cipher

    @Test("Unknown envelope version is rejected with a typed error")
    func testUnsupportedVersion() throws {
        let envelope = try makeV2Envelope(header: validHeader(version: 3), combined: Data(repeating: 0, count: 40))
        #expect(throws: BackupEnvelopeError.unsupportedVersion(3)) {
            _ = try EncryptedBackupEnvelope.open(envelope, passphrase: passphrase)
        }
    }

    @Test("Unknown KDF identifier is rejected with a typed error")
    func testUnsupportedKDF() throws {
        let envelope = try makeV2Envelope(header: validHeader(kdf: "argon2id"), combined: Data(repeating: 0, count: 40))
        #expect(throws: BackupEnvelopeError.unsupportedKDF("argon2id")) {
            _ = try EncryptedBackupEnvelope.open(envelope, passphrase: passphrase)
        }
    }

    @Test("Unknown cipher identifier is rejected with a typed error")
    func testUnsupportedCipher() throws {
        let envelope = try makeV2Envelope(header: validHeader(cipher: "ChaCha20-Poly1305"), combined: Data(repeating: 0, count: 40))
        #expect(throws: BackupEnvelopeError.unsupportedCipher("ChaCha20-Poly1305")) {
            _ = try EncryptedBackupEnvelope.open(envelope, passphrase: passphrase)
        }
    }

    // MARK: - Parameter bounds

    @Test("KDF parameter bounds are enforced")
    func testKDFParameterBounds() {
        // Valid
        #expect(throws: Never.self) {
            try EncryptedBackupEnvelope.validateKDFParameters(iterations: 600_000, keyLength: 32, saltLength: 16)
        }
        // Too few iterations
        #expect(throws: BackupEnvelopeError.kdfParametersOutOfBounds) {
            try EncryptedBackupEnvelope.validateKDFParameters(iterations: 50_000, keyLength: 32, saltLength: 16)
        }
        // Too many iterations
        #expect(throws: BackupEnvelopeError.kdfParametersOutOfBounds) {
            try EncryptedBackupEnvelope.validateKDFParameters(iterations: 50_000_000, keyLength: 32, saltLength: 16)
        }
        // Wrong key length
        #expect(throws: BackupEnvelopeError.kdfParametersOutOfBounds) {
            try EncryptedBackupEnvelope.validateKDFParameters(iterations: 600_000, keyLength: 16, saltLength: 16)
        }
        // Salt too short / too long
        #expect(throws: BackupEnvelopeError.kdfParametersOutOfBounds) {
            try EncryptedBackupEnvelope.validateKDFParameters(iterations: 600_000, keyLength: 32, saltLength: 4)
        }
        #expect(throws: BackupEnvelopeError.kdfParametersOutOfBounds) {
            try EncryptedBackupEnvelope.validateKDFParameters(iterations: 600_000, keyLength: 32, saltLength: 128)
        }
    }

    @Test("Out-of-bounds Argon2id cost is rejected before key derivation (#182)")
    func testRejectsExcessiveArgon2Cost() throws {
        for parameters in [
            BackupKDFParameters(iterations: 3, keyLength: 32, memoryKiB: 64 * 1024 * 1024, parallelism: 4),
            BackupKDFParameters(iterations: 1_000, keyLength: 32, memoryKiB: 64 * 1024, parallelism: 4),
            BackupKDFParameters(iterations: 3, keyLength: 32, memoryKiB: 64 * 1024, parallelism: 255),
            BackupKDFParameters(iterations: 3, keyLength: 32, memoryKiB: nil, parallelism: nil)
        ] {
            let header = BackupEnvelopeHeader(
                version: 3,
                kdf: EncryptedBackupEnvelope.kdfArgon2id,
                kdfParams: parameters,
                salt: fixedSalt(),
                cipher: EncryptedBackupEnvelope.cipherAES256GCM,
                createdAt: nil
            )
            let envelope = try makeV2Envelope(header: header, combined: Data(repeating: 0, count: 40), magic: EncryptedBackupEnvelope.v3Magic)
            #expect(throws: BackupEnvelopeError.kdfParametersOutOfBounds) {
                _ = try EncryptedBackupEnvelope.open(envelope, passphrase: passphrase)
            }
        }
    }

    @Test("A V3 envelope must declare Argon2id (#182)")
    func testV3RejectsOtherKDF() throws {
        let envelope = try makeV2Envelope(
            header: validHeader(version: 3),
            combined: Data(repeating: 0, count: 40),
            magic: EncryptedBackupEnvelope.v3Magic
        )
        #expect(throws: BackupEnvelopeError.unsupportedKDF(EncryptedBackupEnvelope.kdfPBKDF2HMACSHA256)) {
            _ = try EncryptedBackupEnvelope.open(envelope, passphrase: passphrase)
        }
    }

    @Test("Excessive declared KDF iterations are rejected before key derivation")
    func testRejectsExcessiveIterationsOnOpen() throws {
        // A header that declares an absurd iteration count must be rejected by the
        // bounds check before any expensive derivation runs.
        let envelope = try makeV2Envelope(
            header: validHeader(iterations: 2_000_000_000),
            combined: Data(repeating: 0, count: 40)
        )
        #expect(throws: BackupEnvelopeError.kdfParametersOutOfBounds) {
            _ = try EncryptedBackupEnvelope.open(envelope, passphrase: passphrase)
        }
    }
}
