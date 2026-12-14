import Foundation
import RNPBridge

public struct Fingerprint: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue.uppercased()
    }

    public var description: String {
        rawValue
    }
}

public struct KeyUser: Hashable, Sendable {
    public let userID: String

    public init(userID: String) {
        self.userID = userID
    }
}

public enum PublicKeyAlgorithm: String, Sendable, Hashable {
    case rsa
    case ecdsa
    case eddsa
    case ecdh
    case curve25519
    case dsa
    case elgamal
    case unknown

    static func from(rnp name: String) -> PublicKeyAlgorithm {
        switch name.uppercased() {
        case "RSA":
            return .rsa
        case "ECDSA":
            return .ecdsa
        case "EDDSA", "ED25519":
            return .eddsa
        case "ECDH":
            return .ecdh
        case "X25519", "CURVE25519":
            return .curve25519
        case "DSA":
            return .dsa
        case "ELGAMAL":
            return .elgamal
        default:
            return .unknown
        }
    }
}

public struct KeyCapabilities: Hashable, Sendable {
    public let canEncrypt: Bool
    public let canSign: Bool

    public init(canEncrypt: Bool, canSign: Bool) {
        self.canEncrypt = canEncrypt
        self.canSign = canSign
    }
}

public struct PublicKey: Hashable, Sendable {
    public let exportedData: Data
    public let fingerprint: Fingerprint
    public let users: [KeyUser]
    public let algorithm: PublicKeyAlgorithm
    public let keySize: Int
    public let capabilities: KeyCapabilities
    let metadata: Key.Metadata

    init(exportedData: Data, metadata: Key.Metadata) {
        self.exportedData = exportedData
        self.fingerprint = Fingerprint(metadata.fingerprint)
        self.users = metadata.userIDs.map { KeyUser(userID: $0) }
        self.algorithm = metadata.primaryAlgorithm
        self.keySize = metadata.primaryKeySize
        self.capabilities = metadata.capabilities
        self.metadata = metadata
    }
}

public struct SecretKey: Hashable, Sendable {
    public let exportedData: Data
    public let fingerprint: Fingerprint
    let metadata: Key.Metadata

    init(exportedData: Data, metadata: Key.Metadata) {
        self.exportedData = exportedData
        self.fingerprint = Fingerprint(metadata.fingerprint)
        self.metadata = metadata
    }
}

public struct Key: Hashable, Sendable {
    public struct Metadata: Hashable, Sendable {
        public let fingerprint: String
        public let shortKeyID: String
        public let userIDs: [String]
        public let primaryAlgorithm: PublicKeyAlgorithm
        public let primaryKeySize: Int
        public let creationDate: Date
        public let expirationDate: Date?
        public let isRevoked: Bool
        public let revokedDate: Date?
        public let capabilities: KeyCapabilities

        public init(
            fingerprint: String,
            shortKeyID: String,
            userIDs: [String],
            primaryAlgorithm: PublicKeyAlgorithm,
            primaryKeySize: Int,
            creationDate: Date,
            expirationDate: Date?,
            isRevoked: Bool,
            revokedDate: Date?,
            capabilities: KeyCapabilities
        ) {
            self.fingerprint = fingerprint.uppercased()
            self.shortKeyID = shortKeyID.uppercased()
            self.userIDs = userIDs
            self.primaryAlgorithm = primaryAlgorithm
            self.primaryKeySize = primaryKeySize
            self.creationDate = creationDate
            self.expirationDate = expirationDate
            self.isRevoked = isRevoked
            self.revokedDate = revokedDate
            self.capabilities = capabilities
        }
    }

    public let publicKey: PublicKey?
    public let secretKey: SecretKey?
    public let metadata: Metadata

    public init(secretKey: SecretKey?, publicKey: PublicKey?) {
        // Programmer-only invariant: `Key` is only ever constructed from a librnp
        // key handle that exports at least one of a public or secret payload (see
        // RNPBackend.exportKey). It is not reachable from user input or imported
        // data — librnp never yields a key handle with neither payload — so this
        // remains a precondition rather than a thrown error. Key *generation*
        // failures are handled via KeyGenerationError (see KeyGenerator).
        guard let metadata = publicKey.map(\.metadata) ?? secretKey.map(\.metadata) else {
            preconditionFailure("Key requires at least a public or secret key payload")
        }

        self.publicKey = publicKey
        self.secretKey = secretKey
        self.metadata = metadata
    }

    init(publicData: Data?, secretData: Data?, metadata: Metadata) {
        self.publicKey = publicData.map { PublicKey(exportedData: $0, metadata: metadata) }
        self.secretKey = secretData.map { SecretKey(exportedData: $0, metadata: metadata) }
        self.metadata = metadata
    }

    public var fingerprint: String {
        metadata.fingerprint
    }

    public var shortKeyID: String {
        metadata.shortKeyID
    }

    public var expirationDate: Date? {
        metadata.expirationDate
    }

    public var isSecret: Bool {
        secretKey != nil
    }

    public var isRevoked: Bool {
        metadata.isRevoked
    }

    public var userIDs: [String] {
        metadata.userIDs
    }

    public var capabilities: KeyCapabilities {
        metadata.capabilities
    }

    public func export() throws -> Data {
        if let secretKey {
            return secretKey.exportedData
        }
        if let publicKey {
            return publicKey.exportedData
        }
        return Data()
    }

    public func exportPublic() throws -> Data {
        guard let publicKey else {
            throw RNPError.missingPublicKey
        }
        return publicKey.exportedData
    }

    public func exportRevocation(
        hash: String? = nil,
        reasonCode: String = "no",
        reason: String? = nil,
        passphraseForKey: ((Key) -> String?)? = nil
    ) throws -> Data {
        try RNPBackend.exportRevocation(
            for: self,
            hash: hash,
            reasonCode: reasonCode,
            reason: reason,
            passphraseForKey: passphraseForKey
        )
    }

    public func applyRevocation(
        _ certificate: Data,
        passphraseForKey: ((Key) -> String?)? = nil
    ) throws -> Key {
        try RNPBackend.applyRevocation(
            certificate,
            to: self,
            passphraseForKey: passphraseForKey
        )
    }

    public func setExpiration(
        _ expirationDate: Date?,
        passphraseForKey: ((Key) -> String?)? = nil
    ) throws -> Key {
        try RNPBackend.setExpiration(
            expirationDate,
            for: self,
            passphraseForKey: passphraseForKey
        )
    }

    /// Returns this key with `other`'s packets merged in, the way librnp merges
    /// an import into an existing key: new signatures (revocations, expiration
    /// updates), user IDs and subkeys are added, and secret material from either
    /// side is kept. Both keys must have the same primary fingerprint.
    public func merging(_ other: Key) throws -> Key {
        try RNPBackend.mergeKey(self, with: other)
    }
}

public enum PGPArmorType: String, Sendable {
    case message = "message"
    case publicKey = "public key"
    case secretKey = "secret key"
    case signature = "signature"
    case cleartext = "cleartext"
}

public struct ProtectionInfo: Hashable, Sendable {
    public let mode: String?
    public let cipher: String?
    /// True only when MDC or AEAD protection was present and verified, which
    /// requires the message to have been decrypted.
    public let isIntegrityVerified: Bool
}

/// Signature verification metadata returned by RNP.
/// `isValid` reflects mathematical validity at signature creation time and may still be `true`
/// for signatures that have since expired. Use `isExpired` to distinguish that case.
public struct VerifiedSignature: Hashable, Sendable {
    public let keyID: String?
    public let fingerprint: String?
    public let creationDate: Date?
    public let expiresAfter: TimeInterval?
    public let statusCode: UInt32
    public let isValid: Bool

    public init(
        keyID: String?,
        fingerprint: String?,
        creationDate: Date?,
        expiresAfter: TimeInterval?,
        statusCode: UInt32,
        isValid: Bool
    ) {
        self.keyID = keyID
        self.fingerprint = fingerprint
        self.creationDate = creationDate
        self.expiresAfter = expiresAfter
        self.statusCode = statusCode
        self.isValid = isValid
    }

    public var isExpired: Bool {
        statusCode == RNP_ERROR_SIGNATURE_EXPIRED
    }

    /// Typed classification of librnp's per-signature status, so callers derive
    /// the security outcome from the verified status rather than matching raw
    /// codes or localized error text.
    public enum Status: Sendable, Equatable {
        /// Cryptographically valid and current.
        case valid
        /// Verified, but the signature or its key has expired.
        case expired
        /// Failed cryptographic verification.
        case invalid
        /// The signer's key was not available to verify against.
        case keyNotFound
        /// An unrecognized status; treated as not valid (fail closed).
        case unknown
    }

    public var status: Status {
        switch statusCode {
        case UInt32(truncatingIfNeeded: RNP_SUCCESS):
            return .valid
        case UInt32(truncatingIfNeeded: RNP_ERROR_SIGNATURE_EXPIRED):
            return .expired
        case UInt32(truncatingIfNeeded: RNP_ERROR_SIGNATURE_INVALID),
             UInt32(truncatingIfNeeded: RNP_ERROR_VERIFICATION_FAILED):
            return .invalid
        case UInt32(truncatingIfNeeded: RNP_ERROR_KEY_NOT_FOUND),
             UInt32(truncatingIfNeeded: RNP_ERROR_NO_SUITABLE_KEY):
            return .keyNotFound
        default:
            return .unknown
        }
    }
}

public struct MessageInspection: Sendable {
    public let contents: String
    public let isArmored: Bool
    public let isEncrypted: Bool
    public let isSigned: Bool
    public let recipientKeyIDs: [String]
    public let protection: ProtectionInfo?
    public let signatures: [VerifiedSignature]
    public let literalFilename: String?
    public let literalMTime: Date?
    public let outputData: Data?
}

public enum RNPError: Error, Equatable {
    public static let errorDomain = "RNPKit"

    case missingPublicKey
    case missingSecretKey
    case missingDecryptedOutput
    case missingSigningKey
    case invalidPassphrase
    /// The message decrypted, but it carries no MDC/AEAD integrity protection.
    case missingIntegrityProtection
}
