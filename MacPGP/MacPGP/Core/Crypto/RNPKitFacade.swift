import Foundation
import RNPKit

nonisolated struct KeyringDecryptionMaterial: @unchecked Sendable {
    private let key: Key

    init(key: Key) {
        self.key = key
    }

    func decrypt(data: Data, passphrase: String) throws -> Data {
        try PGPDecryption.decrypt(data: data, using: key, passphrase: passphrase)
    }

    func decryptFile(
        inputPath: String,
        outputPath: String,
        passphrase: String,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) throws {
        guard key.isSecret else {
            throw OperationError.noSecretKey
        }

        do {
            try RNP.decryptFile(
                inputPath: inputPath,
                outputPath: outputPath,
                using: [key],
                passphraseForKey: { _ in passphrase },
                isCancelled: isCancelled
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch RNPError.invalidPassphrase {
            throw OperationError.invalidPassphrase
        } catch RNPError.missingIntegrityProtection {
            throw OperationError.integrityProtectionMissing
        } catch let error as OperationError {
            throw error
        } catch {
            throw OperationError.decryptionFailed(underlying: error)
        }
    }
}

nonisolated struct KeyringDecryptionCandidates: @unchecked Sendable {
    private struct Entry: @unchecked Sendable {
        let model: PGPKeyModel
        let key: Key
    }

    private let entries: [Entry]

    init(_ pairs: [(model: PGPKeyModel, key: Key)]) {
        self.entries = pairs.map { Entry(model: $0.model, key: $0.key) }
    }

    func decrypt(data: Data, passphrase: String) throws -> (Data, PGPKeyModel) {
        let result = try PGPDecryption.decrypt(
            data: data,
            usingAnySecretKeyIn: entries.map(\.key),
            passphrase: passphrase
        )

        guard let entry = entries.first(where: { $0.key.fingerprint == result.key.fingerprint }) else {
            throw OperationError.keyNotFound(keyID: result.key.shortKeyID)
        }

        return (result.decryptedData, entry.model)
    }

    func decryptFile(
        inputPath: String,
        outputPath: String,
        passphrase: String,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) throws -> PGPKeyModel {
        guard !entries.isEmpty else {
            throw OperationError.noSecretKey
        }

        do {
            let usedFingerprint = try RNP.decryptFileTryingKeys(
                inputPath: inputPath,
                outputPath: outputPath,
                using: entries.map(\.key),
                passphraseForKey: { _ in passphrase },
                isCancelled: isCancelled
            )

            return try model(forUsedFingerprint: usedFingerprint)
        } catch is CancellationError {
            throw CancellationError()
        } catch RNPError.invalidPassphrase {
            throw OperationError.invalidPassphrase
        } catch RNPError.missingIntegrityProtection {
            throw OperationError.integrityProtectionMissing
        } catch let error as OperationError {
            throw error
        } catch {
            throw OperationError.decryptionFailed(underlying: error)
        }
    }

    func model(forUsedFingerprint usedFingerprint: String?) throws -> PGPKeyModel {
        guard let usedFingerprint else {
            throw OperationError.keyNotFound(keyID: "unknown recipient")
        }
        guard let match = entries.first(where: {
            $0.key.fingerprint.caseInsensitiveCompare(usedFingerprint) == .orderedSame
        }) else {
            throw OperationError.keyNotFound(keyID: usedFingerprint)
        }
        return match.model
    }
}

nonisolated struct KeyringSigningMaterial: @unchecked Sendable {
    private let key: Key
    private let isSecret: Bool
    private let isRevoked: Bool
    private let isExpired: Bool

    init(key: Key, isSecret: Bool, isRevoked: Bool, isExpired: Bool) {
        self.key = key
        self.isSecret = isSecret
        self.isRevoked = isRevoked
        self.isExpired = isExpired
    }

    func signData(_ data: Data, passphrase: String, detached: Bool, armored: Bool) throws -> Data {
        try validateSigningAllowed()

        do {
            var signedData = try RNP.sign(
                data,
                detached: detached,
                using: [key],
                passphraseForKey: { _ in passphrase }
            )

            if armored {
                let armorType: PGPArmorType = detached ? .signature : .message
                let armoredString = try Armor.armored(signedData, as: armorType)
                signedData = armoredString.data(using: .utf8) ?? signedData
            }

            return signedData
        } catch RNPError.invalidPassphrase {
            throw OperationError.invalidPassphrase
        } catch {
            throw OperationError.signingFailed(underlying: error)
        }
    }

    func signCleartext(_ data: Data, passphrase: String) throws -> Data {
        try validateSigningAllowed()

        do {
            return try RNP.signCleartext(
                data,
                using: [key],
                passphraseForKey: { _ in passphrase }
            )
        } catch RNPError.invalidPassphrase {
            throw OperationError.invalidPassphrase
        } catch let error as OperationError {
            throw error
        } catch {
            throw OperationError.signingFailed(underlying: error)
        }
    }

    func signFile(
        inputPath: String,
        outputPath: String,
        passphrase: String,
        detached: Bool,
        armored: Bool
    ) throws {
        try validateSigningAllowed()

        do {
            try RNP.signFile(
                inputPath: inputPath,
                outputPath: outputPath,
                detached: detached,
                armored: armored,
                using: [key],
                passphraseForKey: { _ in passphrase }
            )
        } catch RNPError.invalidPassphrase {
            throw OperationError.invalidPassphrase
        } catch let error as OperationError {
            throw error
        } catch {
            throw OperationError.signingFailed(underlying: error)
        }
    }

    private func validateSigningAllowed() throws {
        guard isSecret else {
            throw OperationError.noSecretKey
        }
        if isRevoked {
            throw OperationError.keyRevoked
        }
        if isExpired {
            throw OperationError.keyExpired
        }
    }
}

nonisolated struct KeyringVerificationMaterial: @unchecked Sendable {
    private let keys: [Key]

    init(keys: [Key]) {
        self.keys = keys
    }

    var isEmpty: Bool {
        keys.isEmpty
    }

    func inspect(data: Data, signature: Data? = nil) throws -> MessageInspection {
        try RNP.inspect(data, withSignature: signature, using: keys)
    }

    func verifyFile(inputPath: String, signaturePath: String?) throws -> [VerifiedSignature] {
        try RNP.verifyFile(inputPath: inputPath, signaturePath: signaturePath, using: keys)
    }
}

nonisolated enum RNPKeyMaterialOperations {
    static func readKeys(from data: Data) throws -> [Key] {
        try RNP.readKeys(from: data)
    }

    static func merge(_ existing: Key, with incoming: Key) throws -> Key {
        try existing.merging(incoming)
    }

    static func extendExpiration(
        for key: PGPKeyModel,
        newExpirationDate: Date,
        passphrase: String
    ) throws -> PGPKeyModel {
        let updatedKey = try key.rawKey.setExpiration(
            newExpirationDate,
            passphraseForKey: { _ in passphrase }
        )

        return PGPKeyModel(
            from: updatedKey,
            isVerified: key.isVerified,
            verificationDate: key.verificationDate,
            verificationMethod: key.verificationMethod,
            trustLevel: key.trustLevel
        )
    }

    static func exportRevocation(
        for key: PGPKeyModel,
        reasonCode: String,
        reason: String,
        passphrase: String
    ) throws -> Data {
        try key.rawKey.exportRevocation(
            hash: "SHA256",
            reasonCode: reasonCode,
            reason: reason,
            passphraseForKey: { _ in passphrase }
        )
    }

    static func applyRevocation(to key: PGPKeyModel, certificate: Data) throws -> PGPKeyModel {
        let updatedKey = try key.rawKey.applyRevocation(certificate)
        guard updatedKey.isRevoked else {
            throw OperationError.unknownError(message: "Revocation certificate did not revoke the key")
        }

        return PGPKeyModel(
            from: updatedKey,
            isVerified: key.isVerified,
            verificationDate: key.verificationDate,
            verificationMethod: key.verificationMethod,
            trustLevel: key.trustLevel
        )
    }
}
