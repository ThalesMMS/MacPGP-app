import CommonCrypto
import CryptoKit
import Foundation
import RNPKit

/// Errors produced while sealing or opening an encrypted backup envelope.
///
/// Every failure maps to a specific, recoverable case. Wrong passphrase, tampered
/// header/salt, truncated body, and a modified authentication tag are all reported
/// as typed errors and never trap.
nonisolated enum BackupEnvelopeError: LocalizedError, Equatable {
    case passphraseRequired
    case malformed
    case truncated
    case unsupportedVersion(Int)
    case unsupportedKDF(String)
    case unsupportedCipher(String)
    case kdfParametersOutOfBounds
    /// AES-GCM authentication failed: wrong passphrase, or the header/ciphertext/tag was modified.
    case authenticationFailed

    var errorDescription: String? {
        switch self {
        case .passphraseRequired:
            return NSLocalizedString("error.backup_envelope.passphrase_required", comment: "Encrypted backup requires a passphrase")
        case .malformed:
            return NSLocalizedString("error.backup_envelope.malformed", comment: "Encrypted backup header is malformed")
        case .truncated:
            return NSLocalizedString("error.backup_envelope.truncated", comment: "Encrypted backup file is incomplete or truncated")
        case .unsupportedVersion(let version):
            return String(format: NSLocalizedString(
                "error.backup_envelope.unsupported_version",
                comment: "Encrypted backup uses an unsupported envelope version"
            ), version)
        case .unsupportedKDF(let kdf):
            return String(format: NSLocalizedString(
                "error.backup_envelope.unsupported_kdf",
                comment: "Encrypted backup uses an unsupported key-derivation function"
            ), kdf)
        case .unsupportedCipher(let cipher):
            return String(format: NSLocalizedString("error.backup_envelope.unsupported_cipher", comment: "Encrypted backup uses an unsupported cipher"), cipher)
        case .kdfParametersOutOfBounds:
            return NSLocalizedString(
                "error.backup_envelope.kdf_parameters_out_of_bounds",
                comment: "Encrypted backup declares key-derivation parameters outside the allowed range"
            )
        case .authenticationFailed:
            return NSLocalizedString(
                "error.backup_envelope.authentication_failed",
                comment: "Encrypted backup could not be authenticated: wrong passphrase or the file was modified"
            )
        }
    }
}

/// Serialized key-derivation parameters carried in a V2/V3 envelope header.
/// V3 (Argon2id) adds the memory cost and lane count; they are absent from V2
/// headers, which keeps V2 header bytes (the AES-GCM associated data) unchanged.
nonisolated struct BackupKDFParameters: Codable, Equatable {
    let iterations: Int
    let keyLength: Int
    var memoryKiB: Int?
    var parallelism: Int?
}

/// The self-describing, authenticated header of a V2 encrypted backup envelope.
///
/// The whole header is serialized into the envelope and authenticated as AES-GCM
/// associated data, so tampering with the version, KDF, parameters, salt, or
/// cipher fails authentication instead of silently downgrading security.
nonisolated struct BackupEnvelopeHeader: Codable, Equatable {
    let version: Int
    let kdf: String
    let kdfParams: BackupKDFParameters
    let salt: Data
    let cipher: String
    let createdAt: Date?
}

/// Versioned encrypted-backup envelope.
///
/// - V3 (current): `MACPGP-ENC-V3\n` magic, then the same layout as V2, with an
///   Argon2id KDF (memory cost, passes and lanes serialized and bounds-checked)
///   over the NFC-normalized passphrase.
/// - V2 (read-only): `MACPGP-ENC-V2\n` magic, a big-endian `UInt32` header length, a
///   JSON header (`BackupEnvelopeHeader`) that is authenticated as AES-GCM
///   associated data, then the AES-256-GCM sealed box (`nonce || ciphertext || tag`).
///   KDF is PBKDF2-HMAC-SHA256 with a serialized, bounds-checked iteration count.
/// - V1 (legacy, read-only): `MACPGP-ENC-V1\n` magic, a 16-byte salt, then an
///   AES-256-GCM sealed box with PBKDF2-HMAC-SHA256 at a fixed 100k iterations and
///   no associated data. Retained so existing backups still restore.
///
/// See `docs/BACKUP_FORMAT.md` for the format specification, migration policy, and
/// security rationale.
nonisolated enum EncryptedBackupEnvelope {
    // MARK: - Constants

    static let v1Magic = Data("MACPGP-ENC-V1\n".utf8)
    static let v2Magic = Data("MACPGP-ENC-V2\n".utf8)
    static let v3Magic = Data("MACPGP-ENC-V3\n".utf8)

    static let kdfPBKDF2HMACSHA256 = "PBKDF2-HMAC-SHA256"
    static let kdfArgon2id = "Argon2id"
    static let cipherAES256GCM = "AES-256-GCM"

    /// Argon2id cost for new (V3) backups: RFC 9106's second recommended option
    /// (64 MiB, 3 passes, 4 lanes). A memory-hard KDF makes offline guessing of
    /// a backup passphrase far more expensive than PBKDF2 (issue #182).
    static let argon2DefaultMemoryKiB = 64 * 1024
    static let argon2DefaultIterations = 3
    static let argon2DefaultParallelism = 4

    /// Bounds on attacker-controlled Argon2id parameters, enforced before any
    /// derivation or allocation.
    static let argon2MemoryKiBRange = (8 * 1024) ... (1024 * 1024)
    static let argon2IterationsRange = 1 ... 10
    static let argon2ParallelismRange = 1 ... 16

    /// Calibrated PBKDF2-HMAC-SHA256 work factor for new (V2) backups. 600k matches
    /// the OWASP 2023 recommendation for PBKDF2-HMAC-SHA256 and is comfortably fast
    /// on supported Apple Silicon Macs. See `docs/BACKUP_FORMAT.md`.
    static let defaultIterations = 600_000
    static let keyLength = 32
    static let v2SaltLength = 16

    /// Bounds on attacker-controlled KDF parameters, enforced before any expensive
    /// derivation or large allocation.
    static let minIterations = 100_000
    static let maxIterations = 10_000_000
    static let minSaltLength = 8
    static let maxSaltLength = 64
    static let maxHeaderLength = 64 * 1024

    private static let v1Iterations = 100_000
    private static let v1SaltLength = 16
    private static let gcmNonceLength = 12
    private static let gcmTagLength = 16

    // MARK: - Detection

    static func isEncryptedBackup(_ data: Data) -> Bool {
        detectedVersion(data) != nil
    }

    static func detectedVersion(_ data: Data) -> Int? {
        if data.starts(with: v3Magic) { return 3 }
        if data.starts(with: v2Magic) { return 2 }
        if data.starts(with: v1Magic) { return 1 }
        return nil
    }

    // MARK: - Seal (V3)

    /// Seals `plaintext` into a current V3 envelope with a random salt and nonce.
    static func seal(_ plaintext: Data, passphrase: String, createdAt: Date? = nil) throws -> Data {
        let salt = Data((0 ..< v2SaltLength).map { _ in UInt8.random(in: 0 ... 255) })
        return try sealV3(
            plaintext,
            passphrase: passphrase,
            salt: salt,
            nonce: AES.GCM.Nonce(),
            createdAt: createdAt
        )
    }

    /// Deterministic V3 seal with explicit salt/nonce/cost. Used by `seal` and by
    /// tests/fixtures.
    static func sealV3(
        _ plaintext: Data,
        passphrase: String,
        salt: Data,
        nonce: AES.GCM.Nonce,
        memoryKiB: Int = argon2DefaultMemoryKiB,
        iterations: Int = argon2DefaultIterations,
        parallelism: Int = argon2DefaultParallelism,
        createdAt: Date?
    ) throws -> Data {
        guard !passphrase.isEmpty else { throw BackupEnvelopeError.passphraseRequired }
        let kdfParams = BackupKDFParameters(
            iterations: iterations,
            keyLength: keyLength,
            memoryKiB: memoryKiB,
            parallelism: parallelism
        )
        try validateArgon2Parameters(kdfParams, saltLength: salt.count)

        let header = BackupEnvelopeHeader(
            version: 3,
            kdf: kdfArgon2id,
            kdfParams: kdfParams,
            salt: salt,
            cipher: cipherAES256GCM,
            createdAt: createdAt
        )
        let headerData = try encodeHeader(header)
        let key = try deriveArgon2Key(passphrase: normalizedPassphrase(passphrase), salt: salt, parameters: kdfParams)
        let sealedBox = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: headerData)
        guard let combined = sealedBox.combined else { throw BackupEnvelopeError.malformed }
        return assembleEnvelope(magic: v3Magic, headerData: headerData, combined: combined)
    }

    /// Deterministic V2 seal with explicit salt/nonce/iterations. Used by `seal` and
    /// by tests/fixtures.
    static func sealV2(
        _ plaintext: Data,
        passphrase: String,
        salt: Data,
        nonce: AES.GCM.Nonce,
        iterations: Int,
        createdAt: Date? = nil
    ) throws -> Data {
        guard !passphrase.isEmpty else { throw BackupEnvelopeError.passphraseRequired }
        try validateKDFParameters(iterations: iterations, keyLength: keyLength, saltLength: salt.count)

        let header = BackupEnvelopeHeader(
            version: 2,
            kdf: kdfPBKDF2HMACSHA256,
            kdfParams: BackupKDFParameters(iterations: iterations, keyLength: keyLength),
            salt: salt,
            cipher: cipherAES256GCM,
            createdAt: createdAt
        )
        let headerData = try encodeHeader(header)
        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: iterations, keyLength: keyLength)
        let sealedBox = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: headerData)
        guard let combined = sealedBox.combined else { throw BackupEnvelopeError.malformed }
        return assembleEnvelope(magic: v2Magic, headerData: headerData, combined: combined)
    }

    private static func assembleEnvelope(magic: Data, headerData: Data, combined: Data) -> Data {
        var output = Data()
        output.append(magic)
        output.append(bigEndianLength(headerData.count))
        output.append(headerData)
        output.append(combined)
        return output
    }

    /// Legacy V1 seal (no associated data, fixed 100k iterations). Retained only so
    /// V1 read-compatibility can be exercised with deterministic fixtures.
    static func sealV1(_ plaintext: Data, passphrase: String, salt: Data, nonce: AES.GCM.Nonce) throws -> Data {
        guard !passphrase.isEmpty else { throw BackupEnvelopeError.passphraseRequired }
        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: v1Iterations, keyLength: keyLength)
        let sealedBox = try AES.GCM.seal(plaintext, using: key, nonce: nonce)
        guard let combined = sealedBox.combined else { throw BackupEnvelopeError.malformed }

        var output = Data()
        output.append(v1Magic)
        output.append(salt)
        output.append(combined)
        return output
    }

    // MARK: - Open (V1 + V2 + V3)

    static func open(_ data: Data, passphrase: String) throws -> Data {
        guard !passphrase.isEmpty else { throw BackupEnvelopeError.passphraseRequired }
        switch detectedVersion(data) {
        case 3: return try openV3(data, passphrase: passphrase)
        case 2: return try withPassphraseForms(passphrase) { try openV2(data, passphrase: $0) }
        case 1: return try withPassphraseForms(passphrase) { try openV1(data, passphrase: $0) }
        default: throw BackupEnvelopeError.malformed
        }
    }

    /// V3 derives its key from the NFC form, so the same visible passphrase
    /// opens it whether it was typed or pasted in another normalization form.
    static func normalizedPassphrase(_ passphrase: String) -> String {
        passphrase.precomposedStringWithCanonicalMapping
    }

    /// V1/V2 derived their key from the passphrase bytes exactly as entered. If
    /// those fail to authenticate, retry with the NFC and NFD forms of the same
    /// passphrase before reporting a wrong passphrase.
    private static func withPassphraseForms(_ passphrase: String, open: (String) throws -> Data) throws -> Data {
        var candidates = [passphrase]
        for form in [passphrase.precomposedStringWithCanonicalMapping, passphrase.decomposedStringWithCanonicalMapping]
        where !candidates.contains(where: { Data($0.utf8) == Data(form.utf8) }) {
            candidates.append(form)
        }

        for candidate in candidates.dropLast() {
            do {
                return try open(candidate)
            } catch BackupEnvelopeError.authenticationFailed {
                continue
            }
        }
        return try open(candidates[candidates.count - 1])
    }

    /// Parses and validates a V2/V3 header (format, KDF, cipher and parameter
    /// bounds) without deriving a key. Returns nil for V1, which has no header.
    static func validatedHeader(of data: Data) throws -> BackupEnvelopeHeader? {
        switch detectedVersion(data) {
        case 3: return try readValidatedEnvelope(data, magic: v3Magic, version: 3).header
        case 2: return try readValidatedEnvelope(data, magic: v2Magic, version: 2).header
        case 1: return nil
        default: throw BackupEnvelopeError.malformed
        }
    }

    private static func openV3(_ data: Data, passphrase: String) throws -> Data {
        let envelope = try readValidatedEnvelope(data, magic: v3Magic, version: 3)
        let key = try deriveArgon2Key(
            passphrase: normalizedPassphrase(passphrase),
            salt: envelope.header.salt,
            parameters: envelope.header.kdfParams
        )
        return try openSealedBox(envelope.combined, using: key, authenticating: envelope.headerData)
    }

    private static func openV2(_ data: Data, passphrase: String) throws -> Data {
        let envelope = try readValidatedEnvelope(data, magic: v2Magic, version: 2)
        let key = try deriveKey(
            passphrase: passphrase,
            salt: envelope.header.salt,
            iterations: envelope.header.kdfParams.iterations,
            keyLength: envelope.header.kdfParams.keyLength
        )
        return try openSealedBox(envelope.combined, using: key, authenticating: envelope.headerData)
    }

    private struct ParsedEnvelope {
        let header: BackupEnvelopeHeader
        let headerData: Data
        let combined: Data
    }

    /// Reads a V2/V3 envelope and checks its header against `version`'s KDF,
    /// cipher and parameter bounds, before any expensive derivation.
    private static func readValidatedEnvelope(
        _ data: Data,
        magic: Data,
        version: Int
    ) throws -> ParsedEnvelope {
        let envelope = try readHeaderedEnvelope(data, magic: magic)
        let header = envelope.header
        let expectedKDF = version == 3 ? kdfArgon2id : kdfPBKDF2HMACSHA256
        guard header.version == version else { throw BackupEnvelopeError.unsupportedVersion(header.version) }
        guard header.kdf == expectedKDF else { throw BackupEnvelopeError.unsupportedKDF(header.kdf) }
        guard header.cipher == cipherAES256GCM else { throw BackupEnvelopeError.unsupportedCipher(header.cipher) }

        if version == 3 {
            try validateArgon2Parameters(header.kdfParams, saltLength: header.salt.count)
        } else {
            try validateKDFParameters(
                iterations: header.kdfParams.iterations,
                keyLength: header.kdfParams.keyLength,
                saltLength: header.salt.count
            )
        }
        return envelope
    }

    /// Splits a V2/V3 envelope into its decoded header, the raw header bytes
    /// (the AES-GCM associated data) and the sealed box.
    private static func readHeaderedEnvelope(
        _ data: Data,
        magic: Data
    ) throws -> ParsedEnvelope {
        let bytes = Data(data) // normalize indices to 0-based
        let magicEnd = magic.count
        guard bytes.count >= magicEnd + 4 else { throw BackupEnvelopeError.truncated }

        let headerLength = Int(bytes[magicEnd]) << 24
            | Int(bytes[magicEnd + 1]) << 16
            | Int(bytes[magicEnd + 2]) << 8
            | Int(bytes[magicEnd + 3])
        guard headerLength > 0, headerLength <= maxHeaderLength else { throw BackupEnvelopeError.malformed }

        let headerStart = magicEnd + 4
        let headerEnd = headerStart + headerLength
        guard bytes.count >= headerEnd + gcmNonceLength + gcmTagLength else { throw BackupEnvelopeError.truncated }

        let headerData = bytes.subdata(in: headerStart ..< headerEnd)
        let combined = bytes.subdata(in: headerEnd ..< bytes.count)
        return try ParsedEnvelope(header: decodeHeader(headerData), headerData: headerData, combined: combined)
    }

    private static func openSealedBox(_ combined: Data, using key: SymmetricKey, authenticating headerData: Data) throws -> Data {
        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.SealedBox(combined: combined)
        } catch {
            throw BackupEnvelopeError.malformed
        }
        do {
            return try AES.GCM.open(sealedBox, using: key, authenticating: headerData)
        } catch {
            throw BackupEnvelopeError.authenticationFailed
        }
    }

    private static func openV1(_ data: Data, passphrase: String) throws -> Data {
        let bytes = Data(data)
        let headerLength = v1Magic.count
        let minimumTotal = headerLength + v1SaltLength + gcmNonceLength + gcmTagLength
        guard bytes.count >= minimumTotal else { throw BackupEnvelopeError.truncated }

        let salt = bytes.subdata(in: headerLength ..< (headerLength + v1SaltLength))
        let combined = bytes.subdata(in: (headerLength + v1SaltLength) ..< bytes.count)

        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: v1Iterations, keyLength: keyLength)

        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.SealedBox(combined: combined)
        } catch {
            throw BackupEnvelopeError.malformed
        }
        do {
            return try AES.GCM.open(sealedBox, using: key)
        } catch {
            throw BackupEnvelopeError.authenticationFailed
        }
    }

    // MARK: - Parameter validation

    static func validateKDFParameters(iterations: Int, keyLength: Int, saltLength: Int) throws {
        guard iterations >= minIterations, iterations <= maxIterations else {
            throw BackupEnvelopeError.kdfParametersOutOfBounds
        }
        guard keyLength == self.keyLength else {
            throw BackupEnvelopeError.kdfParametersOutOfBounds
        }
        guard saltLength >= minSaltLength, saltLength <= maxSaltLength else {
            throw BackupEnvelopeError.kdfParametersOutOfBounds
        }
    }

    static func validateArgon2Parameters(_ parameters: BackupKDFParameters, saltLength: Int) throws {
        guard let memoryKiB = parameters.memoryKiB, argon2MemoryKiBRange.contains(memoryKiB),
              let parallelism = parameters.parallelism, argon2ParallelismRange.contains(parallelism),
              argon2IterationsRange.contains(parameters.iterations),
              parameters.keyLength == keyLength,
              saltLength >= minSaltLength, saltLength <= maxSaltLength else {
            throw BackupEnvelopeError.kdfParametersOutOfBounds
        }
    }

    // MARK: - Header encoding

    static func encodeHeader(_ header: BackupEnvelopeHeader) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(header)
    }

    static func decodeHeader(_ data: Data) throws -> BackupEnvelopeHeader {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(BackupEnvelopeHeader.self, from: data)
        } catch {
            throw BackupEnvelopeError.malformed
        }
    }

    private static func bigEndianLength(_ value: Int) -> Data {
        let length = UInt32(value)
        return Data([
            UInt8((length >> 24) & 0xFF),
            UInt8((length >> 16) & 0xFF),
            UInt8((length >> 8) & 0xFF),
            UInt8(length & 0xFF)
        ])
    }

    // MARK: - PBKDF2

    static func deriveKey(passphrase: String, salt: Data, iterations: Int, keyLength: Int) throws -> SymmetricKey {
        guard let passphraseData = passphrase.data(using: .utf8) else {
            throw BackupEnvelopeError.malformed
        }
        let keyData = try pbkdf2(password: passphraseData, salt: salt, iterations: iterations, keyLength: keyLength)
        return SymmetricKey(data: keyData)
    }

    /// `parameters` must already have passed `validateArgon2Parameters`.
    static func deriveArgon2Key(passphrase: String, salt: Data, parameters: BackupKDFParameters) throws -> SymmetricKey {
        guard let memoryKiB = parameters.memoryKiB, let parallelism = parameters.parallelism else {
            throw BackupEnvelopeError.kdfParametersOutOfBounds
        }
        do {
            let keyData = try PasswordHashing.argon2id(
                passphrase: Data(passphrase.utf8),
                salt: salt,
                memoryKiB: memoryKiB,
                iterations: parameters.iterations,
                parallelism: parallelism,
                outputLength: parameters.keyLength
            )
            return SymmetricKey(data: keyData)
        } catch {
            throw BackupEnvelopeError.malformed
        }
    }

    private static func pbkdf2(password: Data, salt: Data, iterations: Int, keyLength: Int) throws -> Data {
        var derivedKey = Data(repeating: 0, count: keyLength)
        let status = derivedKey.withUnsafeMutableBytes { derivedKeyBytes in
            salt.withUnsafeBytes { saltBytes in
                password.withUnsafeBytes { passwordBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.baseAddress?.assumingMemoryBound(to: Int8.self),
                        password.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        derivedKeyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        keyLength
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw BackupEnvelopeError.malformed
        }
        return derivedKey
    }
}
