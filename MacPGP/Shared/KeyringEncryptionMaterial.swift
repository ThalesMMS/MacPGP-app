import Foundation
import RNPKit

nonisolated struct KeyringEncryptionMaterial: @unchecked Sendable {
    private let recipientKeys: [Key]
    private let signerKey: Key?

    init(recipientKeys: [Key], signerKey: Key?) {
        self.recipientKeys = recipientKeys
        self.signerKey = signerKey
    }

    func encrypt(data: Data, passphrase: String?, armored: Bool) throws -> Data {
        do {
            var encryptedData: Data

            if let signerKey, let passphrase {
                var allKeys = recipientKeys
                allKeys.append(signerKey)
                encryptedData = try RNP.encrypt(
                    data,
                    addSignature: true,
                    using: allKeys,
                    passphraseForKey: { _ in passphrase }
                )
            } else {
                encryptedData = try RNP.encrypt(data, addSignature: false, using: recipientKeys)
            }

            if armored {
                let armoredString = try Armor.armored(encryptedData, as: .message)
                encryptedData = armoredString.data(using: .utf8) ?? encryptedData
            }

            return encryptedData
        } catch RNPError.invalidPassphrase {
            throw OperationError.invalidPassphrase
        } catch RNPError.missingSigningKey {
            throw OperationError.signerKeyMissing
        } catch {
            throw OperationError.encryptionFailed(underlying: error)
        }
    }

    func encryptFile(
        inputPath: String,
        outputPath: String,
        passphrase: String?,
        armored: Bool,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) throws {
        do {
            if let signerKey, let passphrase {
                var allKeys = recipientKeys
                allKeys.append(signerKey)
                try RNP.encryptFile(
                    inputPath: inputPath,
                    outputPath: outputPath,
                    armored: armored,
                    addSignature: true,
                    using: allKeys,
                    passphraseForKey: { _ in passphrase },
                    isCancelled: isCancelled
                )
            } else {
                try RNP.encryptFile(
                    inputPath: inputPath,
                    outputPath: outputPath,
                    armored: armored,
                    addSignature: false,
                    using: recipientKeys,
                    isCancelled: isCancelled
                )
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch RNPError.invalidPassphrase {
            throw OperationError.invalidPassphrase
        } catch RNPError.missingSigningKey {
            throw OperationError.signerKeyMissing
        } catch let error as OperationError {
            throw error
        } catch {
            throw OperationError.encryptionFailed(underlying: error)
        }
    }
}
