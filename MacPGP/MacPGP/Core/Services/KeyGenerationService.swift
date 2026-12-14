import Foundation
import RNPKit

nonisolated struct KeyGenerationParameters {
    var name: String
    var email: String
    var comment: String?
    var passphrase: String
    var algorithm: KeyAlgorithm
    var keySize: Int
    var expirationMonths: Int?

    var userID: String {
        var result = name
        if let comment = comment, !comment.isEmpty {
            result += " (\(comment))"
        }
        result += " <\(email)>"
        return result
    }

    init(
        name: String,
        email: String,
        comment: String? = nil,
        passphrase: String,
        algorithm: KeyAlgorithm = .eddsa,
        keySize: Int = 256,
        expirationMonths: Int? = 24
    ) {
        self.name = name
        self.email = email
        self.comment = comment
        self.passphrase = passphrase
        self.algorithm = algorithm
        self.keySize = keySize
        self.expirationMonths = expirationMonths
    }
}

nonisolated final class KeyGenerationService: Sendable {
    static let shared = KeyGenerationService()

    private let makeGenerator: @Sendable () -> KeyGenerator

    /// - Parameter makeGenerator: factory for the underlying RNPKit generator.
    ///   Tests inject a generator backed by a throwing closure to exercise
    ///   failure handling without invoking librnp.
    init(makeGenerator: @escaping @Sendable () -> KeyGenerator = { KeyGenerator() }) {
        self.makeGenerator = makeGenerator
    }

    func generateKey(with parameters: KeyGenerationParameters) throws -> Key {
        let keyGenerator = makeGenerator()

        keyGenerator.keyBitsLength = Int32(parameters.keySize)

        switch parameters.algorithm {
        case .rsa:
            keyGenerator.keyAlgorithm = .RSA
        case .ecdsa:
            keyGenerator.keyAlgorithm = .ECDSA
        case .eddsa:
            keyGenerator.keyAlgorithm = .edDSA
        default:
            keyGenerator.keyAlgorithm = .RSA
        }

        let key = try keyGenerator.generate(
            for: parameters.userID,
            passphrase: parameters.passphrase
        )

        if let expirationMonths = parameters.expirationMonths,
           expirationMonths > 0,
           let expirationDate = Calendar.current.date(byAdding: .month, value: expirationMonths, to: Date()) {
            return try key.setExpiration(
                expirationDate,
                passphraseForKey: { _ in parameters.passphrase }
            )
        }

        return key
    }

    func generateKeyAsync(
        with parameters: KeyGenerationParameters,
        progress: @escaping @MainActor (Double) -> Void = { _ in }
    ) async throws -> Key {
        await progress(0.1)

        do {
            let key = try await Task.detached(priority: .userInitiated) {
                try self.generateKey(with: parameters)
            }.value

            await progress(1.0)

            return key
        } catch {
            throw OperationError.keyGenerationFailed(underlying: error)
        }
    }

    func validatePassphrase(_ passphrase: String) -> [PassphraseValidationIssue] {
        PassphrasePolicy.issues(for: passphrase)
    }

    /// Evaluates the strength of a passphrase.
    /// - Returns: A `PassphraseStrength` value indicating the passphrase's strength.
    func passphraseStrength(_ passphrase: String) -> PassphraseStrength {
        PassphrasePolicy.strength(of: passphrase)
    }
}
