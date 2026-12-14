import Foundation

nonisolated enum FileEncryptionOrchestrator {
    static func encryptFile(
        input: URL,
        output: URL,
        material: KeyringEncryptionMaterial,
        passphrase: String? = nil,
        armored: Bool,
        scopedBy outputScope: URL?,
        overwriteExistingOutput: Bool = false,
        afterWrite: (() -> Void)? = nil,
        canCommit: () -> Bool = { true },
        isCancelled: (@Sendable () -> Bool)? = nil
    ) throws {
        try SecureScopedFileAccess.withSecurityScopedAccess(to: input) { inputScoped in
            try SecureScopedFileAccess.writeFileWithoutOverwriting(
                finalOutput: output,
                scopedBy: outputScope,
                overwrite: overwriteExistingOutput,
                afterWrite: afterWrite,
                canCommit: canCommit
            ) { temporaryPath in
                try material.encryptFile(
                    inputPath: inputScoped.path,
                    outputPath: temporaryPath,
                    passphrase: passphrase,
                    armored: armored,
                    isCancelled: isCancelled
                )
            }
        }
    }
}
