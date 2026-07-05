import Foundation

private struct TryDecryptionResult: @unchecked Sendable {
    let decryptedData: Data
    let key: PGPKeyModel
}

final class EncryptionService {
    private let keyringService: KeyringService
    private let trustService: TrustService
    private let clock: DateProviding

    init(keyringService: KeyringService, clock: DateProviding = SystemDateProvider()) {
        self.keyringService = keyringService
        self.clock = clock
        self.trustService = TrustService(keyringService: keyringService, clock: clock)
    }

    func encrypt(
        data: Data,
        for recipients: [PGPKeyModel],
        signedBy signer: PGPKeyModel? = nil,
        passphrase: String? = nil,
        armored: Bool = true
    ) throws -> Data {
        guard !recipients.isEmpty else {
            throw OperationError.recipientKeyMissing
        }

        let material = try encryptionMaterial(for: recipients, signedBy: signer)

        return try Self.performEncryption(
            data: data,
            using: material,
            passphrase: passphrase,
            armored: armored
        )
    }

    func encryptionMaterial(
        for recipients: [PGPKeyModel],
        signedBy signer: PGPKeyModel?
    ) throws -> KeyringEncryptionMaterial {
        let validatedRecipients = try validatedRecipientsForEncryption(recipients)
        return try keyringService.encryptionMaterial(for: validatedRecipients, signedBy: signer)
    }

    private func validatedRecipientsForEncryption(_ recipients: [PGPKeyModel]) throws -> [PGPKeyModel] {
        guard !recipients.isEmpty else {
            throw OperationError.recipientKeyMissing
        }

        return try recipients.map { recipient in
            let currentRecipient = keyringService.key(withFingerprint: recipient.fingerprint) ?? recipient
            guard trustService.isKeyValidForEncryption(currentRecipient) else {
                throw encryptionValidationError(for: currentRecipient)
            }
            return currentRecipient
        }
    }

    private func encryptionValidationError(for recipient: PGPKeyModel) -> OperationError {
        if recipient.isRevoked {
            return .keyRevoked
        }

        if recipient.isExpired(asOf: clock.now) {
            return .keyExpired
        }

        if recipient.trustLevel == .never {
            return .recipientKeyUntrusted(keyID: recipient.shortKeyID)
        }

        return .encryptionFailed(underlying: nil)
    }

    func decryptionMaterial(for key: PGPKeyModel) throws -> KeyringDecryptionMaterial {
        try keyringService.decryptionMaterial(for: key)
    }

    func tryDecryptionCandidates() -> KeyringDecryptionCandidates {
        keyringService.decryptionCandidates()
    }

    nonisolated private static func performEncryption(
        data: Data,
        using material: KeyringEncryptionMaterial,
        passphrase: String?,
        armored: Bool
    ) throws -> Data {
        try material.encrypt(data: data, passphrase: passphrase, armored: armored)
    }

    nonisolated private static func performDecryption(
        data: Data,
        using material: KeyringDecryptionMaterial,
        passphrase: String
    ) throws -> Data {
        try material.decrypt(data: data, passphrase: passphrase)
    }

    nonisolated private static func performTryDecryption(
        data: Data,
        using candidates: KeyringDecryptionCandidates,
        passphrase: String
    ) throws -> TryDecryptionResult {
        let result = try candidates.decrypt(data: data, passphrase: passphrase)
        return TryDecryptionResult(decryptedData: result.0, key: result.1)
    }

    func encrypt(
        message: String,
        for recipients: [PGPKeyModel],
        signedBy signer: PGPKeyModel? = nil,
        passphrase: String? = nil,
        armored: Bool = true
    ) throws -> String {
        guard let messageData = message.data(using: .utf8) else {
            throw OperationError.encryptionFailed(underlying: nil)
        }

        let encryptedData = try encrypt(
            data: messageData,
            for: recipients,
            signedBy: signer,
            passphrase: passphrase,
            armored: armored
        )

        if armored {
            return String(data: encryptedData, encoding: .utf8) ?? ""
        } else {
            return encryptedData.base64EncodedString()
        }
    }

    func encryptAsync(
        message: String,
        for recipients: [PGPKeyModel],
        signedBy signer: PGPKeyModel? = nil,
        passphrase: String? = nil,
        armored: Bool = true
    ) async throws -> String {
        guard let messageData = message.data(using: .utf8) else {
            throw OperationError.encryptionFailed(underlying: nil)
        }

        let material = try encryptionMaterial(for: recipients, signedBy: signer)
        let encryptedData = try await Task.detached {
            try Self.performEncryption(
                data: messageData,
                using: material,
                passphrase: passphrase,
                armored: armored
            )
        }.value

        if armored {
            return String(data: encryptedData, encoding: .utf8) ?? ""
        } else {
            return encryptedData.base64EncodedString()
        }
    }

    func decrypt(
        data: Data,
        using key: PGPKeyModel,
        passphrase: String
    ) throws -> Data {
        let material = try decryptionMaterial(for: key)
        return try Self.performDecryption(data: data, using: material, passphrase: passphrase)
    }

    func decrypt(
        message: String,
        using key: PGPKeyModel,
        passphrase: String
    ) throws -> String {
        guard let messageData = message.data(using: .utf8) else {
            throw OperationError.decryptionFailed(underlying: nil)
        }

        let decryptedData = try decrypt(data: messageData, using: key, passphrase: passphrase)

        guard let decryptedString = String(data: decryptedData, encoding: .utf8) else {
            throw OperationError.decryptionFailed(underlying: nil)
        }

        return decryptedString
    }

    func decryptAsync(
        message: String,
        using key: PGPKeyModel,
        passphrase: String
    ) async throws -> String {
        guard let messageData = message.data(using: .utf8) else {
            throw OperationError.decryptionFailed(underlying: nil)
        }

        let material = try decryptionMaterial(for: key)
        let decryptedData = try await Task.detached {
            try Self.performDecryption(data: messageData, using: material, passphrase: passphrase)
        }.value

        guard let decryptedString = String(data: decryptedData, encoding: .utf8) else {
            throw OperationError.decryptionFailed(underlying: nil)
        }

        return decryptedString
    }

    /// Attempts to decrypt the given data by trying each secret key in the keyring with the provided passphrase.
    /// - Parameters:
    ///   - data: Encrypted input bytes to attempt decryption on.
    ///   - passphrase: Passphrase to use when unlocking secret keys.
    /// - Returns: A tuple `(Data, PGPKeyModel)` where `Data` is the decrypted bytes and `PGPKeyModel` is the secret key that successfully decrypted the data.
    /// - Throws: `OperationError.invalidPassphrase` when matching keys reject the passphrase, otherwise `OperationError.decryptionFailed` if none of the secret keys can decrypt the data.
    func tryDecrypt(data: Data, passphrase: String) throws -> (Data, PGPKeyModel) {
        let result = try Self.performTryDecryption(
            data: data,
            using: tryDecryptionCandidates(),
            passphrase: passphrase
        )

        return (result.decryptedData, result.key)
    }

    func tryDecryptAsync(data: Data, passphrase: String) async throws -> (Data, PGPKeyModel) {
        let candidates = tryDecryptionCandidates()
        let result = try await Task.detached {
            try Self.performTryDecryption(data: data, using: candidates, passphrase: passphrase)
        }.value

        return (result.decryptedData, result.key)
    }

}
