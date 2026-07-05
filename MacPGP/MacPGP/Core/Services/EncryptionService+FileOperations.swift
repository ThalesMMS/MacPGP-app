import Foundation

nonisolated private struct TryDecryptionFileResult: @unchecked Sendable {
    let outputURL: URL
    let key: PGPKeyModel
}

nonisolated private final class FileCryptoCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func checkCancellation() throws {
        if isCancelled {
            throw CancellationError()
        }
    }
}

extension EncryptionService {
    /// Encrypts the file at the given URL for the specified recipients, optionally signs it and writes the encrypted data to disk.
    /// - Parameters:
    ///   - file: The URL of the input file to encrypt.
    ///   - recipients: Recipient public key models used to encrypt the file; must not be empty.
    ///   - signer: Optional key model used to sign the encrypted output.
    ///   - passphrase: Optional passphrase used when signing with an encrypted secret key.
    ///   - outputURL: Optional destination URL or directory for the encrypted file. If `nil` a default filename and extension (`.asc` for armored, `.gpg` otherwise) is used. If a directory is provided the original filename plus extension is appended.
    ///   - armored: When `true` produce ASCII-armored output (`.asc`), otherwise produce binary OpenPGP output (`.gpg`).
    ///   - progressCallback: Optional callback invoked with progress states: `0.0` (start), `0.3` (after read), `0.7` (after encrypt), and `1.0` (after write).
    /// - Returns: The file URL where the encrypted output was written.
    func encrypt(
        file: URL,
        for recipients: [PGPKeyModel],
        signedBy signer: PGPKeyModel? = nil,
        passphrase: String? = nil,
        outputURL: URL? = nil,
        armored: Bool = false,
        progressCallback: ((Double) -> Void)? = nil
    ) throws -> URL {
        progressCallback?(0.0)

        let material = try encryptionMaterial(for: recipients, signedBy: signer)
        let outputPath = Self.resolvedEncryptedOutputURL(for: file, outputURL: outputURL, armored: armored)
        progressCallback?(0.3)

        try FileEncryptionOrchestrator.encryptFile(
            input: file,
            output: outputPath,
            material: material,
            passphrase: passphrase,
            armored: armored,
            scopedBy: outputURL,
            afterWrite: { progressCallback?(0.7) }
        )

        progressCallback?(1.0)
        return outputPath
    }

    /// Decrypts a file using the specified PGP key and writes the decrypted bytes to disk.
    /// - Parameters:
    ///   - file: The URL of the encrypted input file to read.
    ///   - using: The `PGPKeyModel` whose secret material will be used to decrypt the file.
    ///   - passphrase: The passphrase to unlock the secret key when required.
    ///   - outputURL: Optional destination URL. If `nil` or a directory, the output filename is derived from the input file (removing `.asc`/`.gpg` if present, otherwise appending `.decrypted`). If a file URL is provided, it is used as-is.
    ///   - progressCallback: Optional callback invoked with progress updates: `0.0`, `0.3`, `0.7`, and `1.0`.
    /// - Returns: The URL where the decrypted file was written.
    /// - Throws: An error if reading the input file, decrypting the data, or writing the output file fails.
    func decrypt(
        file: URL,
        using key: PGPKeyModel,
        passphrase: String,
        outputURL: URL? = nil,
        progressCallback: ((Double) -> Void)? = nil
    ) throws -> URL {
        progressCallback?(0.0)

        let material = try decryptionMaterial(for: key)
        let outputPath = Self.resolvedDecryptedOutputURL(for: file, outputURL: outputURL)
        progressCallback?(0.3)

        try SecureScopedFileAccess.withSecurityScopedAccess(to: file) { inputScoped in
            try SecureScopedFileAccess.writeFileWithoutOverwriting(
                finalOutput: outputPath,
                scopedBy: outputURL,
                afterWrite: { progressCallback?(0.7) },
                write: { tempPath in
                    try Self.performStreamingDecryption(
                        inputPath: inputScoped.path,
                        outputPath: tempPath,
                        using: material,
                        passphrase: passphrase
                    )
                }
            )
        }
        progressCallback?(1.0)
        return outputPath
    }

    /// Encrypts the file at `file` for the specified `recipients`, optionally signs it, and writes the encrypted result to disk.
    /// - Parameters:
    ///   - file: The file URL to read and encrypt.
    ///   - recipients: The recipient key models to encrypt for; must not be empty.
    ///   - signer: Optional key model used to sign the encrypted output.
    ///   - passphrase: Optional passphrase used for signing key operations when a signer is provided.
    ///   - outputURL: Optional destination URL or directory for the encrypted file. If `nil` or a directory, the final output path is resolved via `resolvedEncryptedOutputURL(for:outputURL:armored:)`.
    ///   - armored: When `true`, produce ASCII-armored output (uses `.asc` extension); when `false`, produce binary output (uses `.gpg` extension).
    ///   - progressCallback: Optional callback invoked with progress updates at 0.0, 0.3, 0.7, and 1.0.
    /// - Returns: The file URL where the encrypted data was written.
    func encryptAsync(
        file: URL,
        for recipients: [PGPKeyModel],
        signedBy signer: PGPKeyModel? = nil,
        passphrase: String? = nil,
        outputURL: URL? = nil,
        armored: Bool = false,
        commitGate: FileCommitGate? = nil,
        progressCallback: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        progressCallback?(0.0)
        let material = try encryptionMaterial(for: recipients, signedBy: signer)
        let outputPath = Self.resolvedEncryptedOutputURL(for: file, outputURL: outputURL, armored: armored)
        let cancellation = FileCryptoCancellationToken()

        let worker = Task.detached {
            try cancellation.checkCancellation()
            await MainActor.run { progressCallback?(0.3) }

            try FileEncryptionOrchestrator.encryptFile(
                input: file,
                output: outputPath,
                material: material,
                passphrase: passphrase,
                armored: armored,
                scopedBy: outputURL,
                afterWrite: { progressCallback?(0.7) },
                canCommit: { commitGate?.isAuthorized ?? true },
                isCancelled: { cancellation.isCancelled }
            )

            try cancellation.checkCancellation()
            await MainActor.run { progressCallback?(1.0) }
            return outputPath
        }

        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            cancellation.cancel()
            worker.cancel()
        }
    }

    /// Decrypts a file with the provided key and passphrase, writes the decrypted bytes to disk, and returns the file URL of the written output.
    /// - Parameters:
    ///   - file: The URL of the encrypted input file to decrypt.
    ///   - key: The PGP key model whose secret material will be used to decrypt the file.
    ///   - passphrase: The passphrase to unlock the secret key, if required.
    ///   - outputURL: An optional destination URL or directory for the decrypted file; if `nil` a default location is used.
    ///   - progressCallback: An optional callback invoked on the main actor with progress updates (`0.0`, `0.3`, `0.7`, `1.0`).
    /// - Returns: The URL where the decrypted file was written.
    func decryptAsync(
        file: URL,
        using key: PGPKeyModel,
        passphrase: String,
        outputURL: URL? = nil,
        commitGate: FileCommitGate? = nil,
        progressCallback: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        progressCallback?(0.0)
        let material = try decryptionMaterial(for: key)
        let outputPath = Self.resolvedDecryptedOutputURL(for: file, outputURL: outputURL)
        let cancellation = FileCryptoCancellationToken()

        let worker = Task.detached {
            try cancellation.checkCancellation()
            await MainActor.run { progressCallback?(0.3) }

            try SecureScopedFileAccess.withSecurityScopedAccess(to: file) { inputScoped in
                try SecureScopedFileAccess.writeFileWithoutOverwriting(
                    finalOutput: outputPath,
                    scopedBy: outputURL,
                    afterWrite: { progressCallback?(0.7) },
                    canCommit: { commitGate?.isAuthorized ?? true },
                    write: { tempPath in
                        try Self.performStreamingDecryption(
                            inputPath: inputScoped.path,
                            outputPath: tempPath,
                            using: material,
                            passphrase: passphrase,
                            isCancelled: { cancellation.isCancelled }
                        )
                    }
                )
            }

            try cancellation.checkCancellation()
            await MainActor.run { progressCallback?(1.0) }
            return outputPath
        }

        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            cancellation.cancel()
            worker.cancel()
        }
    }

    /// Attempts decryption of the file by trying available secret keys and writes the decrypted bytes to disk.
    /// - Parameters:
    ///   - file: The URL of the encrypted file to read and decrypt.
    ///   - passphrase: The passphrase used when attempting to unlock secret keys during decryption.
    ///   - outputURL: Optional destination URL or directory for the decrypted output; if `nil` a default output URL is used. If a directory is provided, the original filename with the default decrypted name is appended.
    ///   - progressCallback: Optional callback invoked with progress values (0.0, 0.3, 0.7, 1.0) during read, decrypt, and write stages.
    /// - Returns: A tuple containing the resolved output `URL` where the decrypted file was written and the `PGPKeyModel` that successfully decrypted the data.
    /// - Throws: If reading the source file, decrypting the data, or writing the decrypted output fails.
    func tryDecrypt(
        file: URL,
        passphrase: String,
        outputURL: URL? = nil,
        progressCallback: ((Double) -> Void)? = nil
    ) throws -> (URL, PGPKeyModel) {
        progressCallback?(0.0)

        let candidates = tryDecryptionCandidates()
        let resolvedOutputURL = Self.resolvedDecryptedOutputURL(for: file, outputURL: outputURL)
        progressCallback?(0.3)

        let key: PGPKeyModel = try SecureScopedFileAccess.withSecurityScopedAccess(to: file) { inputScoped in
            var attributed: PGPKeyModel?
            try SecureScopedFileAccess.writeFileWithoutOverwriting(
                finalOutput: resolvedOutputURL,
                scopedBy: outputURL,
                afterWrite: { progressCallback?(0.7) },
                write: { tempPath in
                    attributed = try Self.performStreamingTryDecryption(
                        inputPath: inputScoped.path,
                        outputPath: tempPath,
                        using: candidates,
                        passphrase: passphrase
                    )
                }
            )
            guard let attributed else {
                throw OperationError.decryptionFailed(underlying: nil)
            }
            return attributed
        }

        progressCallback?(1.0)
        return (resolvedOutputURL, key)
    }

    /// Attempts to decrypt the file at `file` by trying secret keys from the keyring, writes the decrypted bytes to disk, and returns the file URL and key that succeeded.
    /// - Parameters:
    ///   - file: The URL of the encrypted file to read and decrypt.
    ///   - passphrase: The passphrase to use when attempting secret-key decryption.
    ///   - outputURL: The destination file URL or directory. If `nil`, a default decrypted output path is used; if a directory, the input filename (with decrypted extension rules applied) is appended.
    ///   - progressCallback: Optional callback invoked on the main actor with progress values 0.0, 0.3, 0.7, and 1.0 to indicate stages of the operation.
    /// - Returns: A tuple containing the resolved output `URL` where the decrypted file was written and the `PGPKeyModel` that successfully decrypted the file.
    /// - Throws: An error if reading the input file, performing decryption, or writing the output file fails.
    func tryDecryptAsync(
        file: URL,
        passphrase: String,
        outputURL: URL? = nil,
        commitGate: FileCommitGate? = nil,
        progressCallback: (@Sendable (Double) -> Void)? = nil
    ) async throws -> (URL, PGPKeyModel) {
        progressCallback?(0.0)
        let candidates = tryDecryptionCandidates()
        let resolvedOutputURL = Self.resolvedDecryptedOutputURL(for: file, outputURL: outputURL)
        let cancellation = FileCryptoCancellationToken()

        let worker = Task.detached {
            try cancellation.checkCancellation()
            await MainActor.run { progressCallback?(0.3) }

            // Stream directly between paths so neither the ciphertext nor the
            // plaintext is buffered. The commit gate still ensures no decrypted
            // file is promoted after a cancel or Lock MacPGP mid-operation.
            let key: PGPKeyModel = try SecureScopedFileAccess.withSecurityScopedAccess(to: file) { inputScoped in
                var attributed: PGPKeyModel?
                try SecureScopedFileAccess.writeFileWithoutOverwriting(
                    finalOutput: resolvedOutputURL,
                    scopedBy: outputURL,
                    afterWrite: { progressCallback?(0.7) },
                    canCommit: { commitGate?.isAuthorized ?? true },
                    write: { tempPath in
                        attributed = try Self.performStreamingTryDecryption(
                            inputPath: inputScoped.path,
                            outputPath: tempPath,
                            using: candidates,
                            passphrase: passphrase,
                            isCancelled: { cancellation.isCancelled }
                        )
                    }
                )
                guard let attributed else {
                    throw OperationError.decryptionFailed(underlying: nil)
                }
                return attributed
            }

            try cancellation.checkCancellation()
            await MainActor.run { progressCallback?(1.0) }
            return TryDecryptionFileResult(outputURL: resolvedOutputURL, key: key)
        }

        let result = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            cancellation.cancel()
            worker.cancel()
        }

        return (result.outputURL, result.key)
    }

    /// Streams decryption directly between file paths via the backend.
    nonisolated private static func performStreamingDecryption(
        inputPath: String,
        outputPath: String,
        using material: KeyringDecryptionMaterial,
        passphrase: String,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) throws {
        try material.decryptFile(
            inputPath: inputPath,
            outputPath: outputPath,
            passphrase: passphrase,
            isCancelled: isCancelled
        )
    }

    /// Streams auto-detect decryption from `inputPath` to `outputPath`, trying all
    /// available secret keys, and returns the key that librnp used. Neither the
    /// ciphertext nor the plaintext is materialized in memory — this is the
    /// file-mode counterpart of `performTryDecryption`, which stays Data-based for
    /// small/text inputs.
    nonisolated private static func performStreamingTryDecryption(
        inputPath: String,
        outputPath: String,
        using candidates: KeyringDecryptionCandidates,
        passphrase: String,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) throws -> PGPKeyModel {
        try candidates.decryptFile(
            inputPath: inputPath,
            outputPath: outputPath,
            passphrase: passphrase,
            isCancelled: isCancelled
        )
    }

    /// Resolves the destination URL for an encrypted output file.
    /// - Parameters:
    ///   - file: The original input file URL to be encrypted.
    ///   - outputURL: Optional user-provided output URL; if `nil` a default is derived from `file`.
    ///   - armored: If `true` use the `.asc` extension; otherwise use `.gpg`.
    /// - Returns: The final output `URL` to write the encrypted data to. If `outputURL` is `nil` returns `file` with the chosen extension; if `outputURL` is a directory appends `file`'s basename and the chosen extension; otherwise returns `outputURL` as-is.
    private static func resolvedEncryptedOutputURL(for file: URL, outputURL: URL?, armored: Bool) -> URL {
        let outputExtension = PGPFileExtensions.encryptedOutputExtension(armored: armored)
        let defaultOutputURL = file.appendingPathExtension(outputExtension)

        guard let outputURL else {
            return defaultOutputURL
        }

        guard isDirectoryURL(outputURL) else {
            return outputURL
        }

        return outputURL
            .appendingPathComponent(file.lastPathComponent)
            .appendingPathExtension(outputExtension)
    }

    /// Determine the filesystem URL where a decrypted version of `file` should be written.
    /// - Parameters:
    ///   - file: The original file URL being decrypted; used to derive a default output filename when none is provided or when `outputURL` is a directory.
    ///   - outputURL: An optional desired output location. If `nil`, the default decrypted output URL is returned. If `outputURL` is a directory, the default filename for the decrypted file is appended; otherwise `outputURL` is returned as-is.
    /// - Returns: The resolved destination URL for the decrypted file.
    private static func resolvedDecryptedOutputURL(for file: URL, outputURL: URL?) -> URL {
        let defaultOutputURL = defaultDecryptedOutputURL(for: file)

        guard let outputURL else {
            return defaultOutputURL
        }

        guard isDirectoryURL(outputURL) else {
            return outputURL
        }

        return outputURL.appendingPathComponent(defaultOutputURL.lastPathComponent)
    }

    /// Produces the default output URL for a decrypted file.
    /// - Parameter file: The original encrypted file URL.
    /// - Returns: The URL with a supported PGP extension removed if present; otherwise the URL with the `.decrypted` extension appended.
    private static func defaultDecryptedOutputURL(for file: URL) -> URL {
        PGPFileExtensions.defaultDecryptedOutputURL(for: file)
    }

    /// Determines whether the given URL refers to a directory on disk.
    /// - Returns: `true` if the URL is a directory, `false` otherwise.
    private static func isDirectoryURL(_ url: URL) -> Bool {
        if url.hasDirectoryPath {
            return true
        }

        let resourceValues = try? url.resourceValues(forKeys: [.isDirectoryKey])
        return resourceValues?.isDirectory == true
    }
}
