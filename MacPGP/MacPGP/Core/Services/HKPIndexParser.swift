import Foundation

/// Parses HKP machine-readable (`options=mr`) key index responses. Kept free of
/// networking and actor isolation so the parser of this untrusted input can be
/// unit tested and fuzzed on its own (issue #185).
nonisolated enum HKPIndexParser {
    /// Accumulates the records of one key from an HKP machine-readable response.
    nonisolated private struct HKPKeyRecord {
        /// The identifier from the `pub` record's first field (a key ID on
        /// standard servers, or a full fingerprint on some).
        var pubField: String
        /// The full fingerprint from a following `fpr` record, when present.
        var fpr: String?
        var algo: String
        var keylen: Int
        var creation: Date?
        var expiration: Date?
        var revoked: Bool
        var uids: [String] = []

        /// The authoritative fingerprint: the `fpr` record if the server provided
        /// one, otherwise the `pub` field.
        var fingerprint: String { fpr ?? pubField }
    }

    static func parse(_ data: Data) throws -> [KeySearchResult] {
        // Parse the HKP machine-readable format:
        //   info:<version>:<count>
        //   pub:<keyid|fingerprint>:<algo>:<keylen>:<creation>:<expiration>:<flags>
        //   fpr:<fingerprint>                      (optional, follows its pub)
        //   uid:<escaped uid>:<creation>:<expiration>:<flags>

        guard let responseString = String(data: data, encoding: .utf8) else {
            throw KeyServerError.invalidResponse
        }

        var results: [KeySearchResult] = []
        var currentKey: HKPKeyRecord?

        func flush() {
            if let key = currentKey {
                results.append(createSearchResult(from: key))
            }
        }

        let lines = responseString.components(separatedBy: .newlines)

        for line in lines {
            let components = line.components(separatedBy: ":")
            guard let recordType = components.first else { continue }

            switch recordType {
            case "pub":
                flush()

                guard components.count >= 6 else {
                    currentKey = nil
                    continue
                }
                let pubField = components[1]
                let algo = components[2]
                let keylen = Int(components[3]) ?? 0
                let creationTimestamp = TimeInterval(components[4]) ?? 0
                let creation = creationTimestamp > 0 ? Date(timeIntervalSince1970: creationTimestamp) : nil

                var expiration: Date?
                if !components[5].isEmpty, let expirationTimestamp = TimeInterval(components[5]) {
                    expiration = Date(timeIntervalSince1970: expirationTimestamp)
                }

                let revoked = components.count >= 7 && components[6].contains("r")

                currentKey = HKPKeyRecord(
                    pubField: pubField,
                    fpr: nil,
                    algo: algo,
                    keylen: keylen,
                    creation: creation,
                    expiration: expiration,
                    revoked: revoked
                )

            case "fpr":
                // The fpr record carries the full fingerprint and is authoritative
                // over the pub field's identifier.
                guard components.count >= 2, !components[1].isEmpty else { continue }
                currentKey?.fpr = components[1]

            case "uid":
                guard components.count >= 2 else { continue }
                let uid = components[1].removingPercentEncoding ?? components[1]
                // A revoked uid flag does not revoke the key; key revocation comes
                // from the pub record's flags.
                currentKey?.uids.append(uid)

            default:
                continue
            }
        }

        flush()
        return results
    }

    private static func createSearchResult(from key: HKPKeyRecord) -> KeySearchResult {
        let fingerprint = key.fingerprint

        return KeySearchResult(
            id: fingerprint,
            fingerprint: fingerprint,
            shortKeyID: String(fingerprint.suffix(16)),
            userIDs: key.uids,
            algorithm: normalizedAlgorithm(key.algo),
            keySize: key.keylen,
            creationDate: key.creation,
            expirationDate: key.expiration,
            isRevoked: key.revoked,
            keyData: nil
        )
    }

    /// Maps an OpenPGP public-key algorithm identifier (RFC 4880 §9.1) from an
    /// HKP record to a user-facing name, so search results never display a raw
    /// numeric code.
    private static func normalizedAlgorithm(_ raw: String) -> String {
        switch raw {
        case "1", "2", "3": return "RSA"
        case "16", "20": return "ElGamal"
        case "17": return "DSA"
        case "18": return "ECDH"
        case "19": return "ECDSA"
        case "22": return "EdDSA"
        default: return raw.isEmpty ? "Unknown" : "Algorithm \(raw)"
        }
    }
}
