import Foundation
import RNPBridge

extension RNPBackend {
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

    static func exportKey(from handle: OpaquePointer?) throws -> Key {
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

    static func fingerprint(of handle: OpaquePointer?) throws -> String {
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

        return try (0 ..< count).compactMap { index in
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

    static func locateKey(fingerprint: String, in ffi: OpaquePointer?) throws -> OpaquePointer? {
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

    static func defaultKey(for usage: String, from handle: OpaquePointer?) throws -> OpaquePointer? {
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

    static func primaryFingerprint(of handle: OpaquePointer?) throws -> String {
        var raw: UnsafeMutablePointer<CChar>?
        if rnp_key_get_primary_fprint(handle, &raw) == RNP_SUCCESS {
            let primaryFingerprint = string(fromAllocated: raw)
            if !primaryFingerprint.isEmpty {
                return primaryFingerprint.uppercased()
            }
        }

        return try fingerprint(of: handle)
    }

    static func fingerprints(for key: Key, in ffi: OpaquePointer?) throws -> [String] {
        let handle = try locateKey(fingerprint: key.fingerprint, in: ffi)
        defer { _ = rnp_key_handle_destroy(handle) }

        var fingerprints = [try fingerprint(of: handle)]
        var subkeyCount = 0
        _ = rnp_key_get_subkey_count(handle, &subkeyCount)

        for index in 0 ..< subkeyCount {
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
}
