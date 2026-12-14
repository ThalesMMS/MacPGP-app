import Foundation
import RNPBridge

/// Password-based key derivation through the Botan library that is statically
/// linked into RNPBridge for librnp.
public enum PasswordHashing {
    public enum Failure: Error, Equatable {
        case invalidInput
        case derivationFailed(code: Int32)
    }

    /// Argon2id (RFC 9106). `memoryKiB` is the memory cost in KiB, `iterations`
    /// the number of passes and `parallelism` the number of lanes.
    public static func argon2id(
        passphrase: Data,
        salt: Data,
        memoryKiB: Int,
        iterations: Int,
        parallelism: Int,
        outputLength: Int = 32
    ) throws -> Data {
        // botan_pwdhash calls strlen() on the passphrase when its length is 0.
        guard !passphrase.isEmpty, !salt.isEmpty, outputLength > 0,
              memoryKiB > 0, iterations > 0, parallelism > 0 else {
            throw Failure.invalidInput
        }

        var output = Data(count: outputLength)
        let status = output.withUnsafeMutableBytes { outputBytes in
            passphrase.withUnsafeBytes { passphraseBytes in
                salt.withUnsafeBytes { saltBytes in
                    botan_pwdhash(
                        "Argon2id",
                        memoryKiB,
                        iterations,
                        parallelism,
                        outputBytes.bindMemory(to: UInt8.self).baseAddress,
                        outputLength,
                        passphraseBytes.bindMemory(to: CChar.self).baseAddress,
                        passphrase.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress,
                        salt.count
                    )
                }
            }
        }

        guard status == 0 else {
            output.resetBytes(in: 0 ..< output.count)
            throw Failure.derivationFailed(code: status)
        }
        return output
    }
}
