import Foundation

/// Signing orchestration service.
///
/// Responsibility boundary: signing-only operations (cleartext/attached/detached), plus a small
/// backward-compatible facade that forwards verification entry points to `VerificationService`.

internal final class SigningService {
    private let verificationService: VerificationService
    private let keyringService: KeyringService
    private let clock: DateProviding

    init(keyringService: KeyringService, clock: DateProviding = SystemDateProvider()) {
        self.keyringService = keyringService
        self.clock = clock
        self.verificationService = VerificationService(keyringService: keyringService)
    }

    private func signingMaterial(for key: PGPKeyModel) throws -> KeyringSigningMaterial {
        // Capture expiration against the current time at operation start, not the
        // value cached when the model was built.
        try keyringService.signingMaterial(for: key, asOf: clock.now)
    }

    nonisolated private static func signData(
        _ data: Data,
        using material: KeyringSigningMaterial,
        passphrase: String,
        detached: Bool,
        armored: Bool
    ) throws -> Data {
        try material.signData(data, passphrase: passphrase, detached: detached, armored: armored)
    }

    nonisolated private static func signMessage(
        _ message: String,
        using material: KeyringSigningMaterial,
        passphrase: String,
        options: MessageSigningOptions
    ) throws -> String {
        guard let messageData = message.data(using: .utf8) else {
            throw OperationError.signingFailed(underlying: nil)
        }

        if options.cleartext && !options.detached && options.armored {
            // Use librnp's native cleartext signing so dash-escaping and
            // line-ending normalization follow the OpenPGP canonical rules
            // instead of being assembled by hand.
            let signed = try material.signCleartext(messageData, passphrase: passphrase)
            return String(data: signed, encoding: .utf8) ?? ""
        }

        let signedData = try signData(
            messageData,
            using: material,
            passphrase: passphrase,
            detached: options.detached,
            armored: options.armored
        )

        if options.armored {
            return String(data: signedData, encoding: .utf8) ?? ""
        } else {
            return signedData.base64EncodedString()
        }
    }

    nonisolated private static func signFile(
        _ file: URL,
        using material: KeyringSigningMaterial,
        passphrase: String,
        options: FileSigningOptions,
        commitGate: FileCommitGate? = nil
    ) throws -> URL {
        let outputPath: URL
        if let output = options.outputURL {
            outputPath = output
        } else {
            let outputExtension = PGPFileExtensions.signedOutputExtension(detached: options.detached, armored: options.armored)
            outputPath = file.appendingPathExtension(outputExtension)
        }

        try SecureScopedFileAccess.withSecurityScopedAccess(to: file) { inputScoped in
            try SecureScopedFileAccess.writeFileWithoutOverwriting(
                finalOutput: outputPath,
                scopedBy: options.outputURL,
                overwrite: true,
                canCommit: { commitGate?.isAuthorized ?? true },
                write: { tempPath in
                    try material.signFile(
                        inputPath: inputScoped.path,
                        outputPath: tempPath,
                        passphrase: passphrase,
                        detached: options.detached,
                        armored: options.armored
                    )
                }
            )
        }
        return outputPath
    }

    func sign(
        data: Data,
        using key: PGPKeyModel,
        passphrase: String,
        detached: Bool = false,
        armored: Bool = true
    ) throws -> Data {
        let material = try signingMaterial(for: key)
        return try Self.signData(
            data,
            using: material,
            passphrase: passphrase,
            detached: detached,
            armored: armored
        )
    }

    func sign(
        message: String,
        using key: PGPKeyModel,
        passphrase: String,
        cleartext: Bool = true,
        detached: Bool = false,
        armored: Bool = true
    ) throws -> String {
        let material = try signingMaterial(for: key)
        return try Self.signMessage(
            message,
            using: material,
            passphrase: passphrase,
            options: MessageSigningOptions(cleartext: cleartext, detached: detached, armored: armored)
        )
    }

    func signAsync(
        message: String,
        using key: PGPKeyModel,
        passphrase: String,
        options: MessageSigningOptions
    ) async throws -> String {
        let material = try signingMaterial(for: key)

        return try await Task.detached(priority: .userInitiated) {
            try Self.signMessage(
                message,
                using: material,
                passphrase: passphrase,
                options: options
            )
        }.value
    }

    func sign(
        file: URL,
        using key: PGPKeyModel,
        passphrase: String,
        detached: Bool = true,
        outputURL: URL? = nil,
        armored: Bool = true
    ) throws -> URL {
        let material = try signingMaterial(for: key)
        return try Self.signFile(
            file,
            using: material,
            passphrase: passphrase,
            options: FileSigningOptions(detached: detached, outputURL: outputURL, armored: armored)
        )
    }

    func signAsync(
        file: URL,
        using key: PGPKeyModel,
        passphrase: String,
        options: FileSigningOptions,
        commitGate: FileCommitGate?
    ) async throws -> URL {
        let material = try signingMaterial(for: key)

        return try await Task.detached(priority: .userInitiated) {
            try Self.signFile(
                file,
                using: material,
                passphrase: passphrase,
                options: options,
                commitGate: commitGate
            )
        }.value
    }

    // MARK: - Verification facade

    func verify(message: String) throws -> VerificationResult {
        try verificationService.verify(message: message)
    }

    func verify(message: String, signature: String) throws -> VerificationResult {
        try verificationService.verify(message: message, signature: signature)
    }

    func verifyAsync(message: String, signature: String) async throws -> VerificationResult {
        try await verificationService.verifyAsync(message: message, signature: signature)
    }

    func verifyAsync(message: String) async throws -> VerificationResult {
        try await verificationService.verifyAsync(message: message)
    }

    func verify(data: Data) throws -> VerificationResult {
        try verificationService.verify(data: data)
    }

    func verify(data: Data, signature: Data) throws -> VerificationResult {
        try verificationService.verify(data: data, signature: signature)
    }

    func verifyAsync(data: Data) async throws -> VerificationResult {
        try await verificationService.verifyAsync(data: data)
    }

    func verifyAsync(data: Data, signature: Data) async throws -> VerificationResult {
        try await verificationService.verifyAsync(data: data, signature: signature)
    }

    func verify(file: URL) throws -> VerificationResult {
        try verificationService.verify(file: file)
    }

    func verify(file: URL, signatureFile: URL?) throws -> VerificationResult {
        try verificationService.verify(file: file, signatureFile: signatureFile)
    }

    func verifyAsync(file: URL) async throws -> VerificationResult {
        try await verificationService.verifyAsync(file: file)
    }

    func verifyAsync(file: URL, signatureFile: URL?) async throws -> VerificationResult {
        try await verificationService.verifyAsync(file: file, signatureFile: signatureFile)
    }
}
