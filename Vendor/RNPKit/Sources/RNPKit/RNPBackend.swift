import Foundation
import RNPBridge

enum RNPPasswordBuffer {
    static func copy(
        _ password: String,
        into buffer: UnsafeMutablePointer<CChar>?,
        bufferLength: Int
    ) -> Bool {
        guard
            let buffer,
            bufferLength > 1
        else {
            return false
        }

        let byteCount = password.utf8.count
        guard byteCount + 1 <= bufferLength else {
            return false
        }

        // librnp owns this callback buffer after return and is responsible for
        // clearing it. Rejecting oversize passphrases avoids silent truncation.
        return password.withCString { cString in
            memcpy(buffer, cString, byteCount)
            buffer[byteCount] = 0
            return true
        }
    }
}

private func rnpPasswordCallback(
    _ ffi: OpaquePointer?,
    _ context: UnsafeMutableRawPointer?,
    _ key: OpaquePointer?,
    _ pgpContext: UnsafePointer<CChar>?,
    _ buffer: UnsafeMutablePointer<CChar>?,
    _ bufferLength: Int
) -> Bool {
    guard let context else {
        return false
    }

    let box = Unmanaged<RNPBackend.PasswordProviderBox>.fromOpaque(context).takeUnretainedValue()
    guard let password = box.password(for: key) else {
        return false
    }

    return RNPPasswordBuffer.copy(password, into: buffer, bufferLength: bufferLength)
}

private func rnpCancellableInputReader(
    _ context: UnsafeMutableRawPointer?,
    _ buffer: UnsafeMutableRawPointer?,
    _ length: Int,
    _ bytesRead: UnsafeMutablePointer<Int>?
) -> Bool {
    guard let context, let buffer, let bytesRead else {
        return false
    }

    let box = Unmanaged<RNPBackend.CancellableInputContext>.fromOpaque(context).takeUnretainedValue()
    return box.read(into: buffer, length: length, bytesRead: bytesRead)
}

private func rnpEmptyInputReader(
    _ context: UnsafeMutableRawPointer?,
    _ buffer: UnsafeMutableRawPointer?,
    _ length: Int,
    _ bytesRead: UnsafeMutablePointer<Int>?
) -> Bool {
    bytesRead?.pointee = 0
    return true
}

private func rnpCancellableInputCloser(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let box = Unmanaged<RNPBackend.CancellableInputContext>.fromOpaque(context).takeRetainedValue()
    box.close()
}

private func rnpCancellableOutputWriter(
    _ context: UnsafeMutableRawPointer?,
    _ buffer: UnsafeRawPointer?,
    _ length: Int
) -> Bool {
    guard let context, let buffer else {
        return false
    }

    let box = Unmanaged<RNPBackend.CancellableOutputContext>.fromOpaque(context).takeUnretainedValue()
    return box.write(buffer, length: length)
}

private func rnpCancellableOutputCloser(_ context: UnsafeMutableRawPointer?, _ discard: Bool) {
    guard let context else { return }
    let box = Unmanaged<RNPBackend.CancellableOutputContext>.fromOpaque(context).takeRetainedValue()
    box.close(discard: discard)
}

enum RNPBackend {
    private static let publicKeyFormat = "GPG"
    private static let secretKeyFormat = "GPG"
    typealias CancellationCheck = @Sendable () -> Bool

    final class PasswordProviderBox {
        let resolver: (Key) -> String?
        let keysByFingerprint: [String: Key]

        /// `ffi` must already contain `keys`: their primary and subkey
        /// fingerprints are read from it rather than from a new FFI per key.
        init(keys: [Key], ffi: OpaquePointer?, resolver: @escaping (Key) -> String?) {
            self.resolver = resolver
            var keysByFingerprint: [String: Key] = [:]
            for key in keys {
                let fingerprints = (try? RNPBackend.fingerprints(for: key, in: ffi)) ?? [key.fingerprint]
                for fingerprint in fingerprints {
                    if let existing = keysByFingerprint[fingerprint], existing.isSecret {
                        continue
                    }
                    keysByFingerprint[fingerprint] = key
                }
            }
            self.keysByFingerprint = keysByFingerprint
        }

        func password(for handle: OpaquePointer?) -> String? {
            if let handle, let fingerprint = try? RNPBackend.fingerprint(of: handle), let key = keysByFingerprint[fingerprint] {
                return resolver(key)
            }

            return nil
        }
    }

    final class CancellableInputContext {
        private let handle: FileHandle
        private let isCancelled: CancellationCheck

        init(path: String, isCancelled: @escaping CancellationCheck) throws {
            self.handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            self.isCancelled = isCancelled
        }

        func read(
            into buffer: UnsafeMutableRawPointer,
            length: Int,
            bytesRead: UnsafeMutablePointer<Int>
        ) -> Bool {
            bytesRead.pointee = 0

            guard length > 0 else {
                return true
            }

            guard !isCancelled() else {
                return false
            }

            do {
                let data = try handle.read(upToCount: length) ?? Data()
                data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: data.count)
                bytesRead.pointee = data.count
                return !isCancelled()
            } catch {
                return false
            }
        }

        func close() {
            handle.closeFile()
        }
    }

    final class CancellableOutputContext {
        private let url: URL
        private let handle: FileHandle
        private let isCancelled: CancellationCheck
        private var cancelled = false

        init(path: String, isCancelled: @escaping CancellationCheck) throws {
            self.url = URL(fileURLWithPath: path)
            self.isCancelled = isCancelled

            if FileManager.default.fileExists(atPath: path) {
                try FileManager.default.removeItem(at: url)
            }
            // Owner-only, like librnp's own file outputs: this may be plaintext.
            guard FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw NSError(
                    domain: NSCocoaErrorDomain,
                    code: CocoaError.fileWriteUnknown.rawValue,
                    userInfo: [NSLocalizedDescriptionKey: "Unable to create RNP output file at \(path)"]
                )
            }
            self.handle = try FileHandle(forWritingTo: url)
        }

        func write(_ buffer: UnsafeRawPointer, length: Int) -> Bool {
            guard !isCancelled() else {
                cancelled = true
                return false
            }

            do {
                try handle.write(contentsOf: Data(bytes: buffer, count: length))
                if isCancelled() {
                    cancelled = true
                    return false
                }
                return true
            } catch {
                return false
            }
        }

        func close(discard: Bool) {
            handle.closeFile()
            if discard || cancelled || isCancelled() {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    static func readKeys(from data: Data, permissive: Bool = true) throws -> [Key] {
        guard !data.isEmpty else {
            return []
        }

        return try withFFI { ffi in
            let importedFingerprints = try importKeys(data, into: ffi, permissive: permissive)
            var seenFingerprints = Set<String>()
            var exported: [Key] = []

            for importedFingerprint in importedFingerprints {
                let handle = try locateKey(fingerprint: importedFingerprint, in: ffi)
                defer { _ = rnp_key_handle_destroy(handle) }

                let primaryFingerprint = try primaryFingerprint(of: handle)
                guard seenFingerprints.insert(primaryFingerprint).inserted else {
                    continue
                }

                let primaryHandle = try locateKey(fingerprint: primaryFingerprint, in: ffi)
                defer { _ = rnp_key_handle_destroy(primaryHandle) }
                exported.append(try exportKey(from: primaryHandle))
            }

            return exported
        }
    }

    static func encrypt(
        _ data: Data,
        addSignature: Bool,
        using keys: [Key],
        passphraseForKey: ((Key) -> String?)?
    ) throws -> Data {
        let recipientKeys = keys.compactMap { key -> Key? in
            guard key.capabilities.canEncrypt, let publicKey = key.publicKey else {
                return nil
            }
            return Key(secretKey: nil, publicKey: publicKey)
        }
        let signingKeys = addSignature ? keys.compactMap { key -> Key? in
            guard key.isSecret, key.capabilities.canSign, let secretKey = key.secretKey else {
                return nil
            }
            return Key(secretKey: secretKey, publicKey: nil)
        } : []

        if addSignature && signingKeys.isEmpty {
            throw RNPError.missingSigningKey
        }

        return try withFFI(keys: keys, passphraseForKey: passphraseForKey) { ffi in
            let input = try makeInput(from: data)
            defer { _ = rnp_input_destroy(input) }

            let output = try makeOutput()
            defer { _ = rnp_output_destroy(output) }

            var operation: OpaquePointer?
            try check(
                rnp_op_encrypt_create(&operation, ffi, input, output),
                context: "create encrypt operation"
            )
            defer {
                if let operation {
                    _ = rnp_op_encrypt_destroy(operation)
                }
            }

            for key in recipientKeys {
                let primaryHandle = try locateKey(fingerprint: key.fingerprint, in: ffi)
                defer { _ = rnp_key_handle_destroy(primaryHandle) }

                let handle = try defaultKey(for: "encrypt", from: primaryHandle)
                defer { _ = rnp_key_handle_destroy(handle) }
                try check(
                    rnp_op_encrypt_add_recipient(operation, handle),
                    context: "add encryption recipient"
                )
            }

            for key in signingKeys {
                let primaryHandle = try locateKey(fingerprint: key.fingerprint, in: ffi)
                defer { _ = rnp_key_handle_destroy(primaryHandle) }

                let handle = try defaultKey(for: "sign", from: primaryHandle)
                defer { _ = rnp_key_handle_destroy(handle) }
                try check(
                    rnp_op_encrypt_add_signature(operation, handle, nil),
                    context: "add encryption signature"
                )
            }

            try check(rnp_op_encrypt_set_armor(operation, false), context: "disable encryption armor")
            try check(rnp_op_encrypt_execute(operation), context: "encrypt data")
            return try outputData(output)
        }
    }

    static func decrypt(
        _ data: Data,
        using keys: [Key],
        passphraseForKey: ((Key) -> String?)?
    ) throws -> Data {
        try withFFI(keys: keys, passphraseForKey: passphraseForKey) { ffi in
            let input = try makeInput(from: data)
            defer { _ = rnp_input_destroy(input) }

            let output = try makeOutput()
            defer { _ = rnp_output_destroy(output) }

            try runDecryption(ffi: ffi, input: input, output: output, context: "decrypt data") { _ in }
            return try outputData(output)
        }
    }

    static func sign(
        _ data: Data,
        detached: Bool,
        using keys: [Key],
        passphraseForKey: ((Key) -> String?)?
    ) throws -> Data {
        guard let signingKey = keys.first(where: { $0.isSecret && $0.capabilities.canSign }) else {
            throw RNPError.missingSigningKey
        }

        return try withFFI(keys: keys, passphraseForKey: passphraseForKey) { ffi in
            let input = try makeInput(from: data)
            defer { _ = rnp_input_destroy(input) }

            let output = try makeOutput()
            defer { _ = rnp_output_destroy(output) }

            var operation: OpaquePointer?
            let createResult: rnp_result_t = detached
                ? rnp_op_sign_detached_create(&operation, ffi, input, output)
                : rnp_op_sign_create(&operation, ffi, input, output)

            try check(createResult, context: "create sign operation")
            defer {
                if let operation {
                    _ = rnp_op_sign_destroy(operation)
                }
            }

            let primaryHandle = try locateKey(fingerprint: signingKey.fingerprint, in: ffi)
            defer { _ = rnp_key_handle_destroy(primaryHandle) }

            let handle = try defaultKey(for: "sign", from: primaryHandle)
            defer { _ = rnp_key_handle_destroy(handle) }

            try check(
                rnp_op_sign_add_signature(operation, handle, nil),
                context: "add signing key"
            )
            try check(rnp_op_sign_set_hash(operation, "SHA256"), context: "set sign hash")
            try check(rnp_op_sign_set_armor(operation, false), context: "disable sign armor")
            try check(rnp_op_sign_execute(operation), context: "sign data")
            return try outputData(output)
        }
    }

    /// Produces a cleartext-signed (`-----BEGIN PGP SIGNED MESSAGE-----`) message
    /// using librnp's native cleartext operation, which applies the canonical
    /// dash-escaping and line-ending rules. The result is always armored.
    static func signCleartext(
        _ data: Data,
        using keys: [Key],
        passphraseForKey: ((Key) -> String?)?
    ) throws -> Data {
        guard let signingKey = keys.first(where: { $0.isSecret && $0.capabilities.canSign }) else {
            throw RNPError.missingSigningKey
        }

        return try withFFI(keys: keys, passphraseForKey: passphraseForKey) { ffi in
            let input = try makeInput(from: data)
            defer { _ = rnp_input_destroy(input) }

            let output = try makeOutput()
            defer { _ = rnp_output_destroy(output) }

            var operation: OpaquePointer?
            try check(
                rnp_op_sign_cleartext_create(&operation, ffi, input, output),
                context: "create cleartext sign operation"
            )
            defer {
                if let operation {
                    _ = rnp_op_sign_destroy(operation)
                }
            }

            let primaryHandle = try locateKey(fingerprint: signingKey.fingerprint, in: ffi)
            defer { _ = rnp_key_handle_destroy(primaryHandle) }

            let handle = try defaultKey(for: "sign", from: primaryHandle)
            defer { _ = rnp_key_handle_destroy(handle) }

            try check(
                rnp_op_sign_add_signature(operation, handle, nil),
                context: "add cleartext signing key"
            )
            try check(rnp_op_sign_set_hash(operation, "SHA256"), context: "set cleartext sign hash")
            try check(rnp_op_sign_execute(operation), context: "cleartext sign data")
            return try outputData(output)
        }
    }

    static func verify(
        _ data: Data,
        signature: Data?,
        using keys: [Key]
    ) throws {
        _ = try inspect(data, signature: signature, using: keys, passphraseForKey: nil)
    }

    // MARK: - Streaming file operations

    /// Encrypts a file directly from `inputPath` to `outputPath`. librnp streams the
    /// file in bounded internal buffers, so neither the full input nor the full
    /// output is materialized in memory. Armored output is produced by librnp as it
    /// writes, so large armored output streams too.
    static func encryptFile(
        inputPath: String,
        outputPath: String,
        armored: Bool,
        addSignature: Bool,
        using keys: [Key],
        passphraseForKey: ((Key) -> String?)?,
        isCancelled: CancellationCheck? = nil
    ) throws {
        let recipientKeys = keys.compactMap { key -> Key? in
            guard key.capabilities.canEncrypt, let publicKey = key.publicKey else { return nil }
            return Key(secretKey: nil, publicKey: publicKey)
        }
        let signingKeys = addSignature ? keys.compactMap { key -> Key? in
            guard key.isSecret, key.capabilities.canSign, let secretKey = key.secretKey else { return nil }
            return Key(secretKey: secretKey, publicKey: nil)
        } : []
        if addSignature && signingKeys.isEmpty {
            throw RNPError.missingSigningKey
        }

        try withFFI(keys: keys, passphraseForKey: passphraseForKey) { ffi in
            try checkCancellation(isCancelled)
            let input = try makeInput(fromPath: inputPath, isCancelled: isCancelled)
            defer { _ = rnp_input_destroy(input) }
            let output = try makeOutput(toPath: outputPath, isCancelled: isCancelled)
            defer { _ = rnp_output_destroy(output) }

            var operation: OpaquePointer?
            try check(rnp_op_encrypt_create(&operation, ffi, input, output), context: "create encrypt operation")
            defer { if let operation { _ = rnp_op_encrypt_destroy(operation) } }

            for key in recipientKeys {
                let primaryHandle = try locateKey(fingerprint: key.fingerprint, in: ffi)
                defer { _ = rnp_key_handle_destroy(primaryHandle) }
                let handle = try defaultKey(for: "encrypt", from: primaryHandle)
                defer { _ = rnp_key_handle_destroy(handle) }
                try check(rnp_op_encrypt_add_recipient(operation, handle), context: "add encryption recipient")
            }
            for key in signingKeys {
                let primaryHandle = try locateKey(fingerprint: key.fingerprint, in: ffi)
                defer { _ = rnp_key_handle_destroy(primaryHandle) }
                let handle = try defaultKey(for: "sign", from: primaryHandle)
                defer { _ = rnp_key_handle_destroy(handle) }
                try check(rnp_op_encrypt_add_signature(operation, handle, nil), context: "add encryption signature")
            }

            try check(rnp_op_encrypt_set_armor(operation, armored), context: "set encryption armor")
            let executeResult = rnp_op_encrypt_execute(operation)
            try checkCancellation(isCancelled)
            try check(executeResult, context: "encrypt file")
        }
    }

    /// Decrypts a file directly from `inputPath` to `outputPath` without buffering
    /// the whole payload in memory.
    static func decryptFile(
        inputPath: String,
        outputPath: String,
        using keys: [Key],
        passphraseForKey: ((Key) -> String?)?,
        isCancelled: CancellationCheck? = nil
    ) throws {
        try withFFI(keys: keys, passphraseForKey: passphraseForKey) { ffi in
            try checkCancellation(isCancelled)
            let input = try makeInput(fromPath: inputPath, isCancelled: isCancelled)
            defer { _ = rnp_input_destroy(input) }
            let output = try makeOutput(toPath: outputPath, isCancelled: isCancelled)
            defer { _ = rnp_output_destroy(output) }
            try runDecryption(
                ffi: ffi,
                input: input,
                output: output,
                isCancelled: isCancelled,
                context: "decrypt file"
            ) { _ in }
        }
    }

    /// Streams decryption from `inputPath` to `outputPath` while trying every
    /// secret key in `keys` (librnp selects the matching recipient), and reports
    /// the key id librnp actually used so the caller can attribute the result.
    /// Neither the ciphertext nor the plaintext is buffered in memory at once.
    ///
    /// Like the other decryption paths it runs through `runDecryption`, whose
    /// `rnp_op_verify` operation also makes the used recipient queryable;
    /// signatures are intentionally ignored here (this is a decryption path, not
    /// a verification path).
    static func decryptFileTryingKeys(
        inputPath: String,
        outputPath: String,
        using keys: [Key],
        passphraseForKey: ((Key) -> String?)?,
        isCancelled: CancellationCheck? = nil
    ) throws -> String? {
        try withFFI(keys: keys, passphraseForKey: passphraseForKey) { ffi in
            try checkCancellation(isCancelled)
            let input = try makeInput(fromPath: inputPath, isCancelled: isCancelled)
            defer { _ = rnp_input_destroy(input) }
            let output = try makeOutput(toPath: outputPath, isCancelled: isCancelled)
            defer { _ = rnp_output_destroy(output) }

            // A decrypted message that is ALSO signed can report signature-related
            // verdicts; those are not decryption failures. Only genuine decrypt/key
            // failures (including RNP_ERROR_BAD_PASSWORD -> invalidPassphrase) throw.
            return try runDecryption(
                ffi: ffi,
                input: input,
                output: output,
                isCancelled: isCancelled,
                context: "decrypt file",
                isTolerated: { result in
                    result == RNP_ERROR_NO_SIGNATURES_FOUND ||
                        result == RNP_ERROR_SIGNATURE_INVALID ||
                        result == RNP_ERROR_SIGNATURE_EXPIRED ||
                        result == RNP_ERROR_VERIFICATION_FAILED
                }
            ) { operation in
                try usedRecipientPrimaryFingerprint(from: operation, ffi: ffi)
            }
        }
    }

    /// Path-based signature verification. The signed content streams from
    /// `inputPath`; for inline/embedded signatures the recovered content is
    /// discarded to a null sink so nothing is buffered. For detached signatures
    /// `signaturePath` supplies the (small) signature. Returns the per-signature
    /// verdicts; callers derive the outcome.
    static func verifyFile(
        inputPath: String,
        signaturePath: String?,
        using keys: [Key],
        passphraseForKey: ((Key) -> String?)? = nil,
        isCancelled: CancellationCheck? = nil
    ) throws -> [VerifiedSignature] {
        try withFFI(keys: keys, passphraseForKey: passphraseForKey) { ffi in
            try checkCancellation(isCancelled)
            let input = try makeInput(fromPath: inputPath, isCancelled: isCancelled)
            defer { _ = rnp_input_destroy(input) }

            if let signaturePath {
                let signatureInput = try makeInput(fromPath: signaturePath, isCancelled: isCancelled)
                defer { _ = rnp_input_destroy(signatureInput) }

                var operation: OpaquePointer?
                try check(
                    rnp_op_verify_detached_create(&operation, ffi, input, signatureInput),
                    context: "create detached verify operation"
                )
                defer { if let operation { _ = rnp_op_verify_destroy(operation) } }

                let executeResult = rnp_op_verify_execute(operation)
                try checkCancellation(isCancelled)
                let signatures = try collectSignatures(from: operation)

                // Tolerate per-signature verdicts so callers get a typed status;
                // only genuine operational failures propagate (mirrors inspectDetached).
                if executeResult != RNP_SUCCESS &&
                    executeResult != RNP_ERROR_VERIFICATION_FAILED &&
                    executeResult != RNP_ERROR_SIGNATURE_INVALID &&
                    executeResult != RNP_ERROR_SIGNATURE_EXPIRED &&
                    executeResult != RNP_ERROR_KEY_NOT_FOUND &&
                    executeResult != RNP_ERROR_NO_SUITABLE_KEY &&
                    executeResult != RNP_ERROR_NO_SIGNATURES_FOUND {
                    try check(executeResult, context: "verify detached file signature")
                }
                return signatures
            }

            let output = try makeNullOutput()
            defer { _ = rnp_output_destroy(output) }

            var operation: OpaquePointer?
            try check(
                rnp_op_verify_create(&operation, ffi, input, output),
                context: "create verify operation"
            )
            defer { if let operation { _ = rnp_op_verify_destroy(operation) } }

            // NB: unlike decryptFileTryingKeys, do NOT set
            // RNP_VERIFY_IGNORE_SIGS_ON_DECRYPT here — this is the verification
            // path, so an encrypted+signed file must still have its embedded
            // signature verified rather than reported as unsigned. The
            // RNP_ERROR_DECRYPT_FAILED tolerance below covers the no-key case.
            let executeResult = rnp_op_verify_execute(operation)
            try checkCancellation(isCancelled)
            let signatures = try collectSignatures(from: operation)

            // Mirrors inspectInline's tolerance list.
            if executeResult != RNP_SUCCESS &&
                executeResult != RNP_ERROR_NO_SIGNATURES_FOUND &&
                executeResult != RNP_ERROR_KEY_NOT_FOUND &&
                executeResult != RNP_ERROR_NO_SUITABLE_KEY &&
                executeResult != RNP_ERROR_DECRYPT_FAILED &&
                executeResult != RNP_ERROR_VERIFICATION_FAILED &&
                executeResult != RNP_ERROR_SIGNATURE_INVALID &&
                executeResult != RNP_ERROR_SIGNATURE_EXPIRED {
                try check(executeResult, context: "verify file")
            }
            return signatures
        }
    }

    /// Signs a file directly from `inputPath` to `outputPath` without buffering the
    /// whole payload in memory.
    static func signFile(
        inputPath: String,
        outputPath: String,
        detached: Bool,
        armored: Bool,
        using keys: [Key],
        passphraseForKey: ((Key) -> String?)?,
        isCancelled: CancellationCheck? = nil
    ) throws {
        guard let signingKey = keys.first(where: { $0.isSecret && $0.capabilities.canSign }) else {
            throw RNPError.missingSigningKey
        }

        try withFFI(keys: keys, passphraseForKey: passphraseForKey) { ffi in
            try checkCancellation(isCancelled)
            let input = try makeInput(fromPath: inputPath, isCancelled: isCancelled)
            defer { _ = rnp_input_destroy(input) }
            let output = try makeOutput(toPath: outputPath, isCancelled: isCancelled)
            defer { _ = rnp_output_destroy(output) }

            var operation: OpaquePointer?
            let createResult: rnp_result_t = detached
                ? rnp_op_sign_detached_create(&operation, ffi, input, output)
                : rnp_op_sign_create(&operation, ffi, input, output)
            try check(createResult, context: "create sign operation")
            defer { if let operation { _ = rnp_op_sign_destroy(operation) } }

            let primaryHandle = try locateKey(fingerprint: signingKey.fingerprint, in: ffi)
            defer { _ = rnp_key_handle_destroy(primaryHandle) }
            let handle = try defaultKey(for: "sign", from: primaryHandle)
            defer { _ = rnp_key_handle_destroy(handle) }

            try check(rnp_op_sign_add_signature(operation, handle, nil), context: "add signing key")
            try check(rnp_op_sign_set_hash(operation, "SHA256"), context: "set sign hash")
            try check(rnp_op_sign_set_armor(operation, armored), context: "set sign armor")
            let executeResult = rnp_op_sign_execute(operation)
            try checkCancellation(isCancelled)
            try check(executeResult, context: "sign file")
        }
    }

    static func inspect(
        _ data: Data,
        signature: Data?,
        using keys: [Key],
        passphraseForKey: ((Key) -> String?)?
    ) throws -> MessageInspection {
        let isArmored = String(data: data.prefix(32), encoding: .utf8)?.contains("-----BEGIN PGP") == true
        let contents = (try? guessContents(for: data)) ?? "unknown"

        return try withFFI(keys: keys, passphraseForKey: passphraseForKey) { ffi in
            if let signature {
                return try inspectDetached(data, signature: signature, contents: contents, isArmored: isArmored, ffi: ffi)
            }
            return try inspectInline(data, contents: contents, isArmored: isArmored, ffi: ffi)
        }
    }

    static func exportRevocation(
        for key: Key,
        hash: String?,
        reasonCode: String,
        reason: String?,
        passphraseForKey: ((Key) -> String?)?
    ) throws -> Data {
        try withFFI(keys: [key], passphraseForKey: passphraseForKey) { ffi in
            let handle = try locateKey(fingerprint: key.fingerprint, in: ffi)
            defer { _ = rnp_key_handle_destroy(handle) }

            let output = try makeOutput()
            defer { _ = rnp_output_destroy(output) }

            try check(
                rnp_key_export_revocation(
                    handle,
                    output,
                    UInt32(RNP_KEY_EXPORT_ARMORED),
                    hash,
                    reasonCode,
                    reason
                ),
                context: "export revocation certificate"
            )
            return try outputData(output)
        }
    }

    static func mergeKey(_ existing: Key, with incoming: Key) throws -> Key {
        guard existing.fingerprint == incoming.fingerprint else {
            throw makeError("Cannot merge keys with different fingerprints")
        }

        // withFFI de-duplicates imports by fingerprint, so import the incoming
        // payloads explicitly: librnp merges the packets of a key that is
        // imported again, so exporting it afterwards yields the union. librnp
        // only folds public-side updates (revocations, user IDs, subkeys) into
        // the secret key when a secret key is imported, so the secret parts are
        // (re-)imported after the incoming public part.
        return try withFFI(keys: [existing]) { ffi in
            if let publicKey = incoming.publicKey {
                _ = try importKeys(publicKey.exportedData, into: ffi)
            }
            for secretKey in [existing.secretKey, incoming.secretKey].compactMap({ $0 }) {
                _ = try importKeys(secretKey.exportedData, into: ffi)
            }

            let handle = try locateKey(fingerprint: existing.fingerprint, in: ffi)
            defer { _ = rnp_key_handle_destroy(handle) }
            return try exportKey(from: handle)
        }
    }

    static func applyRevocation(
        _ certificate: Data,
        to key: Key,
        passphraseForKey: ((Key) -> String?)?
    ) throws -> Key {
        try withFFI(keys: [key], passphraseForKey: passphraseForKey) { ffi in
            let input = try makeInput(from: certificate)
            defer { _ = rnp_input_destroy(input) }

            try check(
                rnp_import_signatures(ffi, input, 0, nil),
                context: "import revocation certificate"
            )

            let handle = try locateKey(fingerprint: key.fingerprint, in: ffi)
            defer { _ = rnp_key_handle_destroy(handle) }
            return try exportKey(from: handle)
        }
    }

    static func setExpiration(
        _ expirationDate: Date?,
        for key: Key,
        passphraseForKey: ((Key) -> String?)?
    ) throws -> Key {
        try withFFI(keys: [key], passphraseForKey: passphraseForKey) { ffi in
            let handle = try locateKey(fingerprint: key.fingerprint, in: ffi)
            defer { _ = rnp_key_handle_destroy(handle) }

            let seconds: UInt32
            if let expirationDate {
                let rawSeconds = expirationDate.timeIntervalSince(key.metadata.creationDate)
                if rawSeconds <= 0 {
                    seconds = 0
                } else {
                    guard rawSeconds <= Double(UInt32.max) else {
                        throw makeError("Expiration interval exceeds supported range")
                    }
                    seconds = UInt32(rawSeconds.rounded(.down))
                }
            } else {
                seconds = 0
            }

            try check(
                rnp_key_set_expiration(handle, seconds),
                context: "set key expiration"
            )
            return try exportKey(from: handle)
        }
    }

    static func generateKey(
        algorithm: KeyGenerator.Algorithm,
        keyBitsLength: Int32,
        userID: String,
        passphrase: String
    ) throws -> Key {
        try withFFI { ffi in
            var handle: OpaquePointer?

            switch algorithm {
            case .RSA:
                let bits = UInt32(max(2048, keyBitsLength))
                try check(
                    rnp_generate_key_rsa(
                        ffi,
                        bits,
                        bits,
                        userID,
                        passphrase,
                        &handle
                    ),
                    context: "generate RSA key"
                )
            case .ECDSA:
                let curveName = curveName(for: Int(keyBitsLength))
                try check(
                    rnp_generate_key_ec(ffi, curveName, userID, passphrase, &handle),
                    context: "generate ECDSA key"
                )
            case .edDSA:
                try check(
                    rnp_generate_key_25519(ffi, userID, passphrase, &handle),
                    context: "generate EdDSA key"
                )
            }

            guard let handle else {
                throw makeError("Key generation did not return a key handle")
            }
            defer { _ = rnp_key_handle_destroy(handle) }

            return try exportKey(from: handle)
        }
    }

    static func guessContents(for data: Data) throws -> String {
        let input = try makeInput(from: data)
        defer { _ = rnp_input_destroy(input) }

        var raw: UnsafeMutablePointer<CChar>?
        try check(rnp_guess_contents(input, &raw), context: "guess OpenPGP contents")
        return string(fromAllocated: raw)
    }

    static func armor(_ data: Data, type: PGPArmorType) throws -> String {
        let input = try makeInput(from: data)
        defer { _ = rnp_input_destroy(input) }

        let output = try makeOutput()
        defer { _ = rnp_output_destroy(output) }

        try check(rnp_enarmor(input, output, type.rawValue), context: "armor data")
        let armored = try outputData(output)
        guard let string = String(data: armored, encoding: .utf8) else {
            throw makeError("Failed to decode armored data as UTF-8")
        }
        return string
    }

    static func dearmor(_ string: String) throws -> Data {
        let input = try makeInput(from: Data(string.utf8))
        defer { _ = rnp_input_destroy(input) }

        let output = try makeOutput()
        defer { _ = rnp_output_destroy(output) }

        try check(rnp_dearmor(input, output), context: "dearmor data")
        return try outputData(output)
    }

    private static func inspectInline(
        _ data: Data,
        contents: String,
        isArmored: Bool,
        ffi: OpaquePointer?
    ) throws -> MessageInspection {
        let input = try makeInput(from: data)
        defer { _ = rnp_input_destroy(input) }

        let output = try makeOutput()
        defer { _ = rnp_output_destroy(output) }

        var operation: OpaquePointer?
        try check(
            rnp_op_verify_create(&operation, ffi, input, output),
            context: "create verify operation"
        )
        defer {
            if let operation {
                _ = rnp_op_verify_destroy(operation)
            }
        }

        _ = rnp_op_verify_set_flags(operation, UInt32(RNP_VERIFY_IGNORE_SIGS_ON_DECRYPT))
        let executeResult = rnp_op_verify_execute(operation)
        let signatures = try collectSignatures(from: operation)
        let recipients = try collectRecipients(from: operation)
        let protection = try protectionInfo(from: operation)
        let fileInfo = try literalFileInfo(from: operation)
        let outputData = try? outputData(output)

        // Tolerate per-signature verdicts so collectSignatures yields a typed
        // status (the per-signature status, not the aggregate execute result, is
        // authoritative); only genuine operational failures propagate.
        if executeResult != RNP_SUCCESS &&
            executeResult != RNP_ERROR_NO_SIGNATURES_FOUND &&
            executeResult != RNP_ERROR_KEY_NOT_FOUND &&
            executeResult != RNP_ERROR_NO_SUITABLE_KEY &&
            executeResult != RNP_ERROR_DECRYPT_FAILED &&
            executeResult != RNP_ERROR_VERIFICATION_FAILED &&
            executeResult != RNP_ERROR_SIGNATURE_INVALID &&
            executeResult != RNP_ERROR_SIGNATURE_EXPIRED {
            try check(executeResult, context: "inspect OpenPGP message")
        }

        return MessageInspection(
            contents: contents,
            isArmored: isArmored,
            isEncrypted: !recipients.isEmpty || protection != nil,
            isSigned: !signatures.isEmpty,
            recipientKeyIDs: recipients,
            protection: protection,
            signatures: signatures,
            literalFilename: fileInfo.filename,
            literalMTime: fileInfo.modifiedAt,
            outputData: outputData
        )
    }

    private static func inspectDetached(
        _ data: Data,
        signature: Data,
        contents: String,
        isArmored: Bool,
        ffi: OpaquePointer?
    ) throws -> MessageInspection {
        let input = try makeInput(from: data)
        defer { _ = rnp_input_destroy(input) }

        let signatureInput = try makeInput(from: signature)
        defer { _ = rnp_input_destroy(signatureInput) }

        var operation: OpaquePointer?
        try check(
            rnp_op_verify_detached_create(&operation, ffi, input, signatureInput),
            context: "create detached verify operation"
        )
        defer {
            if let operation {
                _ = rnp_op_verify_destroy(operation)
            }
        }

        let executeResult = rnp_op_verify_execute(operation)
        let signatures = try collectSignatures(from: operation)

        // Tolerate per-signature verdicts (invalid/failed/expired/missing-key) so
        // callers get a typed `VerifiedSignature.status` instead of a thrown
        // error; only genuine operational failures propagate.
        if executeResult != RNP_SUCCESS &&
            executeResult != RNP_ERROR_VERIFICATION_FAILED &&
            executeResult != RNP_ERROR_SIGNATURE_INVALID &&
            executeResult != RNP_ERROR_SIGNATURE_EXPIRED &&
            executeResult != RNP_ERROR_KEY_NOT_FOUND &&
            executeResult != RNP_ERROR_NO_SUITABLE_KEY &&
            executeResult != RNP_ERROR_NO_SIGNATURES_FOUND {
            try check(executeResult, context: "inspect detached signature")
        }

        return MessageInspection(
            contents: contents,
            isArmored: isArmored,
            isEncrypted: false,
            isSigned: !signatures.isEmpty,
            recipientKeyIDs: [],
            protection: nil,
            signatures: signatures,
            literalFilename: nil,
            literalMTime: nil,
            outputData: nil
        )
    }

    private static func literalFileInfo(from operation: OpaquePointer?) throws -> (filename: String?, modifiedAt: Date?) {
        var rawFilename: UnsafeMutablePointer<CChar>?
        var mtime: UInt32 = 0
        let result = rnp_op_verify_get_file_info(operation, &rawFilename, &mtime)
        if result != RNP_SUCCESS {
            return (nil, nil)
        }

        let filename = string(fromAllocated: rawFilename)
        let date = mtime == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(mtime))
        return (filename.isEmpty ? nil : filename, date)
    }

    private static func protectionInfo(from operation: OpaquePointer?) throws -> ProtectionInfo? {
        var modePointer: UnsafeMutablePointer<CChar>?
        var cipherPointer: UnsafeMutablePointer<CChar>?
        var isIntegrityVerified = false
        let result = rnp_op_verify_get_protection_info(operation, &modePointer, &cipherPointer, &isIntegrityVerified)
        if result != RNP_SUCCESS {
            return nil
        }

        return ProtectionInfo(
            mode: string(fromAllocated: modePointer).nilIfEmpty,
            cipher: string(fromAllocated: cipherPointer).nilIfEmpty,
            isIntegrityVerified: isIntegrityVerified
        )
    }

    private static func collectRecipients(from operation: OpaquePointer?) throws -> [String] {
        var count: Int = 0
        guard rnp_op_verify_get_recipient_count(operation, &count) == RNP_SUCCESS else {
            return []
        }

        return try (0..<count).compactMap { index in
            var recipient: OpaquePointer?
            try check(
                rnp_op_verify_get_recipient_at(operation, index, &recipient),
                context: "read message recipient"
            )

            var rawKeyID: UnsafeMutablePointer<CChar>?
            try check(
                rnp_recipient_get_keyid(recipient, &rawKeyID),
                context: "read recipient key id"
            )

            return string(fromAllocated: rawKeyID).nilIfEmpty
        }
    }

    /// Reports the key id of the recipient librnp actually used to decrypt, after
    /// a verify/decrypt operation has executed. Returns nil when librnp cannot
    /// attribute a recipient (e.g. hidden/wildcard recipient key ids), in which
    /// case the decryption still succeeded — only the attribution is unavailable.
    private static func usedRecipientKeyID(from operation: OpaquePointer?) throws -> String? {
        var recipient: OpaquePointer?
        guard rnp_op_verify_get_used_recipient(operation, &recipient) == RNP_SUCCESS,
              recipient != nil else {
            return nil
        }
        var rawKeyID: UnsafeMutablePointer<CChar>?
        guard rnp_recipient_get_keyid(recipient, &rawKeyID) == RNP_SUCCESS else {
            return nil
        }
        return string(fromAllocated: rawKeyID).nilIfEmpty
    }

    /// Resolves the used recipient to the fingerprint of its *primary* key, so
    /// the caller can attribute a streamed decryption back to a `Key` keyed by
    /// primary fingerprint. The recipient is typically an encryption subkey;
    /// `rnp_key_get_primary_fprint` walks to the primary, falling back to the
    /// key's own fingerprint when the recipient is itself a primary key. Returns
    /// nil (decryption still succeeded) when attribution is unavailable.
    private static func usedRecipientPrimaryFingerprint(
        from operation: OpaquePointer?,
        ffi: OpaquePointer?
    ) throws -> String? {
        guard let keyID = try usedRecipientKeyID(from: operation) else { return nil }

        var handle: OpaquePointer?
        guard rnp_locate_key(ffi, "keyid", keyID, &handle) == RNP_SUCCESS, handle != nil else {
            return nil
        }
        defer { _ = rnp_key_handle_destroy(handle) }

        var rawFingerprint: UnsafeMutablePointer<CChar>?
        if rnp_key_get_primary_fprint(handle, &rawFingerprint) == RNP_SUCCESS,
           let primary = string(fromAllocated: rawFingerprint).nilIfEmpty {
            return primary.uppercased()
        }
        rawFingerprint = nil
        if rnp_key_get_fprint(handle, &rawFingerprint) == RNP_SUCCESS,
           let own = string(fromAllocated: rawFingerprint).nilIfEmpty {
            return own.uppercased()
        }
        return nil
    }

    private static func collectSignatures(from operation: OpaquePointer?) throws -> [VerifiedSignature] {
        var count: Int = 0
        guard rnp_op_verify_get_signature_count(operation, &count) == RNP_SUCCESS else {
            return []
        }

        return try (0..<count).map { index in
            var signature: OpaquePointer?
            try check(
                rnp_op_verify_get_signature_at(operation, index, &signature),
                context: "read verified signature"
            )

            let status = rnp_op_verify_signature_get_status(signature)

            var keyHandle: OpaquePointer?
            let keyResult = rnp_op_verify_signature_get_key(signature, &keyHandle)
            defer {
                if let keyHandle {
                    _ = rnp_key_handle_destroy(keyHandle)
                }
            }

            var createdAt: UInt32 = 0
            var expiresAfter: UInt32 = 0
            _ = rnp_op_verify_signature_get_times(signature, &createdAt, &expiresAfter)

            var keyID: UnsafeMutablePointer<CChar>?
            var fingerprint: UnsafeMutablePointer<CChar>?
            if keyResult == RNP_SUCCESS, let keyHandle {
                _ = rnp_key_get_keyid(keyHandle, &keyID)
                _ = rnp_key_get_fprint(keyHandle, &fingerprint)
            }

            return VerifiedSignature(
                keyID: string(fromAllocated: keyID).nilIfEmpty,
                fingerprint: string(fromAllocated: fingerprint).nilIfEmpty,
                creationDate: createdAt == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(createdAt)),
                expiresAfter: expiresAfter == 0 ? nil : TimeInterval(expiresAfter),
                statusCode: status,
                isValid: status == RNP_SUCCESS || status == RNP_ERROR_SIGNATURE_EXPIRED
            )
        }
    }

    private static func exportAllPrimaryKeys(from ffi: OpaquePointer?) throws -> [Key] {
        var iterator: OpaquePointer?
        try check(
            rnp_identifier_iterator_create(ffi, &iterator, "fingerprint"),
            context: "create key iterator"
        )
        defer {
            if let iterator {
                _ = rnp_identifier_iterator_destroy(iterator)
            }
        }

        var exported: [Key] = []
        var seenFingerprints = Set<String>()

        while true {
            var identifier: UnsafePointer<CChar>?
            let result = rnp_identifier_iterator_next(iterator, &identifier)
            if result != RNP_SUCCESS {
                break
            }

            guard let identifier else {
                continue
            }

            let fingerprint = String(cString: identifier).uppercased()
            if seenFingerprints.contains(fingerprint) {
                continue
            }

            let handle = try locateKey(fingerprint: fingerprint, in: ffi)
            defer { _ = rnp_key_handle_destroy(handle) }

            var isPrimary = false
            _ = rnp_key_is_primary(handle, &isPrimary)
            guard isPrimary else {
                continue
            }

            exported.append(try exportKey(from: handle))
            seenFingerprints.insert(fingerprint)
        }

        return exported
    }

    private static func exportKey(from handle: OpaquePointer?) throws -> Key {
        let metadata = try metadata(for: handle)

        var hasPublic = false
        var hasSecret = false
        _ = rnp_key_have_public(handle, &hasPublic)
        _ = rnp_key_have_secret(handle, &hasSecret)

        let publicData = hasPublic
            ? try export(handle: handle, flags: UInt32(RNP_KEY_EXPORT_PUBLIC | RNP_KEY_EXPORT_SUBKEYS))
            : nil
        let secretData = hasSecret
            ? try export(handle: handle, flags: UInt32(RNP_KEY_EXPORT_SECRET | RNP_KEY_EXPORT_SUBKEYS))
            : nil

        return Key(publicData: publicData, secretData: secretData, metadata: metadata)
    }

    private static func metadata(for handle: OpaquePointer?) throws -> Key.Metadata {
        let fingerprint = try fingerprint(of: handle)
        let shortKeyID = try keyID(of: handle)
        let userIDs = try self.userIDs(of: handle)
        let algorithm = try self.algorithm(of: handle)
        let keySize = try self.keySize(of: handle)
        let creationDate = try self.creationDate(of: handle)
        let expirationDate = try self.expirationDate(of: handle)
        let isRevoked = try self.isRevoked(handle)
        let revokedDate = try self.revokedDate(of: handle)
        let capabilities = try self.capabilities(of: handle)

        return Key.Metadata(
            fingerprint: fingerprint,
            shortKeyID: shortKeyID,
            userIDs: userIDs,
            primaryAlgorithm: algorithm,
            primaryKeySize: keySize,
            creationDate: creationDate,
            expirationDate: expirationDate,
            isRevoked: isRevoked,
            revokedDate: revokedDate,
            capabilities: capabilities
        )
    }

    private static func export(handle: OpaquePointer?, flags: UInt32) throws -> Data {
        let output = try makeOutput()
        defer { _ = rnp_output_destroy(output) }

        try check(rnp_key_export(handle, output, flags), context: "export key")
        return try outputData(output)
    }

    private static func fingerprint(of handle: OpaquePointer?) throws -> String {
        var raw: UnsafeMutablePointer<CChar>?
        try check(rnp_key_get_fprint(handle, &raw), context: "read key fingerprint")
        return string(fromAllocated: raw)
    }

    private static func keyID(of handle: OpaquePointer?) throws -> String {
        var raw: UnsafeMutablePointer<CChar>?
        try check(rnp_key_get_keyid(handle, &raw), context: "read key id")
        return string(fromAllocated: raw)
    }

    private static func userIDs(of handle: OpaquePointer?) throws -> [String] {
        var count: Int = 0
        try check(rnp_key_get_uid_count(handle, &count), context: "read key user id count")

        return try (0..<count).compactMap { index in
            var raw: UnsafeMutablePointer<CChar>?
            try check(rnp_key_get_uid_at(handle, index, &raw), context: "read key user id")
            let value = string(fromAllocated: raw)
            return value.isEmpty ? nil : value
        }
    }

    private static func algorithm(of handle: OpaquePointer?) throws -> PublicKeyAlgorithm {
        var raw: UnsafeMutablePointer<CChar>?
        try check(rnp_key_get_alg(handle, &raw), context: "read key algorithm")
        return PublicKeyAlgorithm.from(rnp: string(fromAllocated: raw))
    }

    private static func keySize(of handle: OpaquePointer?) throws -> Int {
        var bits: UInt32 = 0
        try check(rnp_key_get_bits(handle, &bits), context: "read key size")

        let keySize = Int(bits)
        let algorithm = try self.algorithm(of: handle)
        if (algorithm == .eddsa || algorithm == .curve25519 || algorithm == .ecdh) && keySize == 255 {
            return 256
        }

        return keySize
    }

    private static func creationDate(of handle: OpaquePointer?) throws -> Date {
        var timestamp: UInt32 = 0
        try check(rnp_key_get_creation(handle, &timestamp), context: "read key creation date")
        return Date(timeIntervalSince1970: TimeInterval(timestamp))
    }

    private static func expirationDate(of handle: OpaquePointer?) throws -> Date? {
        var expiresAfter: UInt32 = 0
        try check(rnp_key_get_expiration(handle, &expiresAfter), context: "read key expiration")
        guard expiresAfter > 0 else {
            return nil
        }
        let createdAt = try creationDate(of: handle)
        return createdAt.addingTimeInterval(TimeInterval(expiresAfter))
    }

    private static func isRevoked(_ handle: OpaquePointer?) throws -> Bool {
        var revoked = false
        try check(rnp_key_is_revoked(handle, &revoked), context: "read key revocation state")
        return revoked
    }

    private static func revokedDate(of handle: OpaquePointer?) throws -> Date? {
        var signature: OpaquePointer?
        guard rnp_key_get_revocation_signature(handle, &signature) == RNP_SUCCESS else {
            return nil
        }
        defer {
            if let signature {
                _ = rnp_signature_handle_destroy(signature)
            }
        }

        var createdAt: UInt32 = 0
        guard rnp_signature_get_creation(signature, &createdAt) == RNP_SUCCESS, createdAt > 0 else {
            return nil
        }

        return Date(timeIntervalSince1970: TimeInterval(createdAt))
    }

    private static func capabilities(of handle: OpaquePointer?) throws -> KeyCapabilities {
        var signKey: OpaquePointer?
        let signResult = rnp_key_get_default_key(handle, "sign", 0, &signKey)
        if let signKey {
            _ = rnp_key_handle_destroy(signKey)
        }

        var encryptKey: OpaquePointer?
        let encryptResult = rnp_key_get_default_key(handle, "encrypt", 0, &encryptKey)
        if let encryptKey {
            _ = rnp_key_handle_destroy(encryptKey)
        }

        return KeyCapabilities(
            canEncrypt: encryptResult == RNP_SUCCESS,
            canSign: signResult == RNP_SUCCESS
        )
    }

    private static func locateKey(fingerprint: String, in ffi: OpaquePointer?) throws -> OpaquePointer? {
        var handle: OpaquePointer?
        try check(
            rnp_locate_key(ffi, "fingerprint", fingerprint, &handle),
            context: "locate key \(fingerprint)"
        )

        guard let handle else {
            throw makeError(
                "Key \(fingerprint) was not found",
                result: rnp_result_t(RNP_ERROR_KEY_NOT_FOUND)
            )
        }

        return handle
    }

    private static func defaultKey(for usage: String, from handle: OpaquePointer?) throws -> OpaquePointer? {
        var defaultHandle: OpaquePointer?
        try check(
            rnp_key_get_default_key(handle, usage, 0, &defaultHandle),
            context: "select default \(usage) key"
        )

        guard let defaultHandle else {
            throw makeError(
                "No default \(usage) key available",
                result: rnp_result_t(RNP_ERROR_NO_SUITABLE_KEY)
            )
        }

        return defaultHandle
    }

    /// `permissive` skips packets librnp cannot parse instead of failing, which
    /// suits user-supplied imports; MacPGP's own keyring is read strictly so a
    /// damaged key is reported instead of silently dropped (issue #175).
    private static func importKeys(_ data: Data, into ffi: OpaquePointer?, permissive: Bool = true) throws -> [String] {
        let input = try makeInput(from: data)
        defer { _ = rnp_input_destroy(input) }

        var flags = UInt32(RNP_LOAD_SAVE_PUBLIC_KEYS | RNP_LOAD_SAVE_SECRET_KEYS)
        if permissive {
            flags |= UInt32(RNP_LOAD_SAVE_PERMISSIVE)
        }
        var results: UnsafeMutablePointer<CChar>?
        try check(rnp_import_keys(ffi, input, flags, &results), context: "import key material")
        return parseImportedFingerprints(from: string(fromAllocated: results))
    }

    private static func withFFI<T>(
        keys: [Key] = [],
        passphraseForKey: ((Key) -> String?)? = nil,
        body: (OpaquePointer?) throws -> T
    ) throws -> T {
        var ffi: OpaquePointer?
        try publicKeyFormat.withCString { pubFormat in
            try secretKeyFormat.withCString { secFormat in
                try check(rnp_ffi_create(&ffi, pubFormat, secFormat), context: "create RNP ffi")
            }
        }
        defer {
            if let ffi {
                _ = rnp_ffi_destroy(ffi)
            }
        }

        var importedPayloads = Set<String>()
        for key in keys {
            if let publicKey = key.publicKey {
                let publicIdentifier = "\(key.fingerprint):public"
                if importedPayloads.insert(publicIdentifier).inserted {
                    _ = try importKeys(publicKey.exportedData, into: ffi)
                }
            }

            if let secretKey = key.secretKey {
                let secretIdentifier = "\(key.fingerprint):secret"
                if importedPayloads.insert(secretIdentifier).inserted {
                    _ = try importKeys(secretKey.exportedData, into: ffi)
                }
            }
        }

        // Built after the import so the box can map fingerprints from this FFI
        // (issue #178).
        var passwordProvider: Unmanaged<PasswordProviderBox>?
        if let passphraseForKey {
            let box = PasswordProviderBox(keys: keys, ffi: ffi, resolver: passphraseForKey)
            passwordProvider = Unmanaged.passRetained(box)
            try check(
                rnp_ffi_set_pass_provider(ffi, rnpPasswordCallback, passwordProvider?.toOpaque()),
                context: "configure password provider"
            )
        }
        defer {
            passwordProvider?.release()
        }

        return try body(ffi)
    }

    private static func makeInput(from data: Data) throws -> OpaquePointer? {
        var input: OpaquePointer?
        if data.isEmpty {
            // librnp rejects zero-length memory input (RNP_ERROR_SHORT_BUFFER), but
            // an empty message is valid content, so read it from a callback that
            // is at end of input straight away (issue #179).
            try check(
                rnp_input_from_callback(&input, rnpEmptyInputReader, nil, nil),
                context: "create RNP input"
            )
            return input
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                throw makeError("Cannot create RNP input from empty buffer")
            }

            try check(
                rnp_input_from_memory(&input, baseAddress, data.count, true),
                context: "create RNP input"
            )
        }
        return input
    }

    private static func makeOutput() throws -> OpaquePointer? {
        var output: OpaquePointer?
        try check(rnp_output_to_memory(&output, 0), context: "create RNP output")
        return output
    }

    /// Creates an RNP input that streams directly from a file path, so librnp reads
    /// the file in bounded internal buffers instead of loading it into memory.
    private static func makeInput(
        fromPath path: String,
        isCancelled: CancellationCheck? = nil
    ) throws -> OpaquePointer? {
        var input: OpaquePointer?
        if let isCancelled {
            let context = try CancellableInputContext(path: path, isCancelled: isCancelled)
            let opaqueContext = Unmanaged.passRetained(context).toOpaque()
            let result = rnp_input_from_callback(
                &input,
                rnpCancellableInputReader,
                rnpCancellableInputCloser,
                opaqueContext
            )
            if result != RNP_SUCCESS {
                Unmanaged<CancellableInputContext>.fromOpaque(opaqueContext).release()
                try check(result, context: "create cancellable RNP input from path")
            }
            return input
        }

        try check(rnp_input_from_path(&input, path), context: "create RNP input from path")
        return input
    }

    /// Creates an RNP output that streams directly to a file path, so librnp writes
    /// the result in bounded internal buffers instead of accumulating it in memory.
    private static func makeOutput(
        toPath path: String,
        isCancelled: CancellationCheck? = nil
    ) throws -> OpaquePointer? {
        var output: OpaquePointer?
        if let isCancelled {
            let context = try CancellableOutputContext(path: path, isCancelled: isCancelled)
            let opaqueContext = Unmanaged.passRetained(context).toOpaque()
            let result = rnp_output_to_callback(
                &output,
                rnpCancellableOutputWriter,
                rnpCancellableOutputCloser,
                opaqueContext
            )
            if result != RNP_SUCCESS {
                let retainedContext = Unmanaged<CancellableOutputContext>.fromOpaque(opaqueContext).takeRetainedValue()
                retainedContext.close(discard: true)
                try check(result, context: "create cancellable RNP output to path")
            }
            return output
        }

        try check(
            rnp_output_to_file(&output, path, UInt32(RNP_OUTPUT_FILE_OVERWRITE)),
            context: "create RNP output to path"
        )
        return output
    }

    /// Creates an RNP output that discards everything written to it, so a verify
    /// operation can recover (and throw away) inline-signed content without ever
    /// buffering it. Used for path-based verification of large signed files.
    private static func makeNullOutput() throws -> OpaquePointer? {
        var output: OpaquePointer?
        try check(rnp_output_to_null(&output), context: "create RNP null output")
        return output
    }

    /// Runs a decryption through `rnp_op_verify` with the same flag `rnp_decrypt`
    /// uses (signatures are ignored), then refuses output that is not integrity
    /// protected before `body` sees the operation (issue #171).
    private static func runDecryption<T>(
        ffi: OpaquePointer?,
        input: OpaquePointer?,
        output: OpaquePointer?,
        isCancelled: CancellationCheck? = nil,
        context: String,
        isTolerated: (rnp_result_t) -> Bool = { _ in false },
        body: (OpaquePointer?) throws -> T
    ) throws -> T {
        var operation: OpaquePointer?
        try check(
            rnp_op_verify_create(&operation, ffi, input, output),
            context: "create decrypt operation"
        )
        defer { if let operation { _ = rnp_op_verify_destroy(operation) } }

        _ = rnp_op_verify_set_flags(operation, UInt32(RNP_VERIFY_IGNORE_SIGS_ON_DECRYPT))
        let executeResult = rnp_op_verify_execute(operation)
        try checkCancellation(isCancelled)

        if executeResult != RNP_SUCCESS && !isTolerated(executeResult) {
            try check(executeResult, context: context)
        }

        try requireIntegrityProtection(operation)
        return try body(operation)
    }

    /// librnp reports mode `cfb` for a Symmetrically Encrypted Data packet without
    /// MDC, and `valid` is only true when MDC or AEAD protection was present and
    /// verified. Unauthenticated CFB plaintext is malleable, so it is refused.
    /// Input that was not encrypted at all (`none`) is left to the caller.
    private static func requireIntegrityProtection(_ operation: OpaquePointer?) throws {
        var modePointer: UnsafeMutablePointer<CChar>?
        var isValid = false
        try check(
            rnp_op_verify_get_protection_info(operation, &modePointer, nil, &isValid),
            context: "read message protection"
        )

        let mode = string(fromAllocated: modePointer)
        guard mode == "none" || isValid else {
            throw RNPError.missingIntegrityProtection
        }
    }

    private static func checkCancellation(_ isCancelled: CancellationCheck?) throws {
        if isCancelled?() == true {
            throw CancellationError()
        }
    }

    private static func outputData(_ output: OpaquePointer?) throws -> Data {
        var rawBuffer: UnsafeMutablePointer<UInt8>?
        var length: Int = 0
        let result = rnp_output_memory_get_buf(output, &rawBuffer, &length, true)
        if result != RNP_SUCCESS && rawBuffer == nil && length == 0 {
            // Nothing was written (an empty plaintext), so librnp has no buffer
            // to hand out (issue #179).
            return Data()
        }
        try check(result, context: "read RNP output")

        guard let rawBuffer else {
            return Data()
        }

        defer {
            rnp_buffer_destroy(rawBuffer)
        }

        return Data(bytes: rawBuffer, count: length)
    }

    private static func string(fromAllocated raw: UnsafeMutablePointer<CChar>?) -> String {
        guard let raw else {
            return ""
        }

        defer {
            rnp_buffer_destroy(raw)
        }

        return String(cString: raw)
    }

    private static func parseImportedFingerprints(from results: String) -> [String] {
        guard
            !results.isEmpty,
            let data = results.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let keys = json["keys"] as? [[String: Any]]
        else {
            return []
        }

        return keys.compactMap { keyInfo in
            (keyInfo["fingerprint"] as? String)?.uppercased()
        }
    }

    private static func primaryFingerprint(of handle: OpaquePointer?) throws -> String {
        var raw: UnsafeMutablePointer<CChar>?
        if rnp_key_get_primary_fprint(handle, &raw) == RNP_SUCCESS {
            let primaryFingerprint = string(fromAllocated: raw)
            if !primaryFingerprint.isEmpty {
                return primaryFingerprint.uppercased()
            }
        }

        return try fingerprint(of: handle)
    }

    private static func fingerprints(for key: Key, in ffi: OpaquePointer?) throws -> [String] {
        let handle = try locateKey(fingerprint: key.fingerprint, in: ffi)
        defer { _ = rnp_key_handle_destroy(handle) }

        var fingerprints = [try fingerprint(of: handle)]
        var subkeyCount = 0
        _ = rnp_key_get_subkey_count(handle, &subkeyCount)

        for index in 0..<subkeyCount {
            var subkey: OpaquePointer?
            try check(
                rnp_key_get_subkey_at(handle, index, &subkey),
                context: "read key subkey"
            )
            defer {
                if let subkey {
                    _ = rnp_key_handle_destroy(subkey)
                }
            }

            fingerprints.append(try fingerprint(of: subkey))
        }

        return fingerprints
    }

    private static func curveName(for keyBitsLength: Int) -> String {
        switch keyBitsLength {
        case 384:
            return "NIST P-384"
        case 521:
            return "NIST P-521"
        default:
            return "NIST P-256"
        }
    }

    private static func check(_ result: rnp_result_t, context: String) throws {
        guard result == RNP_SUCCESS else {
            throw makeError(context, result: result)
        }
    }

    private static func makeError(
        _ context: String,
        result: rnp_result_t = rnp_result_t(RNP_ERROR_GENERIC)
    ) -> Error {
        if result == RNP_ERROR_BAD_PASSWORD {
            return RNPError.invalidPassphrase
        }

        return NSError(
            domain: RNPError.errorDomain,
            code: Int(result),
            userInfo: [
                NSLocalizedDescriptionKey: "\(context) failed (\(result))",
                "RNPErrorCode": result
            ]
        )
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
