//
//  OpenPGPPacketParser.swift
//  MacPGP
//
//  Extracted from SigningService to isolate low-level OpenPGP packet parsing utilities.
//

import Foundation
import RNPKit

/// The signer identity carried in a signature's subpackets.
nonisolated struct SignatureIssuer: Equatable {
    /// From the Issuer Fingerprint subpacket (type 33), uppercase hex.
    let fingerprint: String?
    /// From the Issuer Key ID subpacket (type 16), or derived from `fingerprint`.
    let keyID: String?

    /// The full fingerprint when present: it identifies the signer reliably,
    /// unlike the 64-bit key ID.
    var preferredIdentifier: String? {
        fingerprint ?? keyID
    }
}

nonisolated internal enum OpenPGPPacketParser {

    /// Extracts the issuer (signer's) 8-byte key ID from a PGP signature if present.
    ///
    /// Accepts either an ASCII-armored PGP signature/message or raw signature packet bytes and parses OpenPGP packets to locate a signature packet and its Issuer subpacket.
    /// - Parameter signatureData: Armored or raw signature data to inspect.
    /// - Returns: A 16-character uppercase hex string representing the 8-byte issuer key ID if found, `nil` otherwise.
    static func extractIssuerKeyID(from signatureData: Data) -> String? {
        extractIssuer(from: signatureData)?.keyID
    }

    /// Extracts the issuer of the first signature packet in `signatureData`
    /// (armored or binary). Reads v4 and v6 (RFC 9580) signatures and both the
    /// Issuer Fingerprint (type 33) and Issuer Key ID (type 16) subpackets.
    static func extractIssuer(from signatureData: Data) -> SignatureIssuer? {
        let packetData: Data
        if let armoredString = String(data: signatureData, encoding: .utf8),
           let normalizedArmoredString = PGPArmorDetector.normalizedArmoredText(from: armoredString) {
            guard let dearmoredData = try? Armor.readArmored(normalizedArmoredString) else {
                return nil
            }
            packetData = dearmoredData
        } else {
            packetData = signatureData
        }

        let bytes = [UInt8](packetData)
        var offset = 0

        while offset < bytes.count {
            guard let packet = readPacket(in: bytes, offset: &offset) else {
                return nil
            }

            guard packet.bodyRange.upperBound <= bytes.count else {
                return nil
            }

            if packet.tag == 2 {
                return extractIssuer(fromSignaturePacketBody: Array(bytes[packet.bodyRange]))
            }
        }

        return nil
    }

    private static func extractIssuer(fromSignaturePacketBody packetBody: [UInt8]) -> SignatureIssuer? {
        // v4: version, type, public-key algorithm, hash algorithm, then 2-octet
        // subpacket area lengths. v6 (RFC 9580) uses 4-octet lengths.
        let lengthFieldSize: Int
        switch packetBody.first {
        case 4: lengthFieldSize = 2
        case 6: lengthFieldSize = 4
        default: return nil
        }

        let hashedLengthOffset = 4
        guard let hashedSubpacketLength = readScalar(packetBody, at: hashedLengthOffset, size: lengthFieldSize) else {
            return nil
        }
        let hashedSubpacketStart = hashedLengthOffset + lengthFieldSize
        let hashedSubpacketEnd = hashedSubpacketStart + hashedSubpacketLength

        guard hashedSubpacketEnd + lengthFieldSize <= packetBody.count else {
            return nil
        }

        var issuer = IssuerSubpackets()
        issuer.scan(packetBody, range: hashedSubpacketStart ..< hashedSubpacketEnd)

        if let unhashedSubpacketLength = readScalar(packetBody, at: hashedSubpacketEnd, size: lengthFieldSize) {
            let unhashedSubpacketStart = hashedSubpacketEnd + lengthFieldSize
            let unhashedSubpacketEnd = unhashedSubpacketStart + unhashedSubpacketLength
            if unhashedSubpacketEnd <= packetBody.count {
                issuer.scan(packetBody, range: unhashedSubpacketStart ..< unhashedSubpacketEnd)
            }
        }

        return issuer.result
    }

    /// Collects the first Issuer Key ID and Issuer Fingerprint subpackets seen.
    nonisolated private struct IssuerSubpackets {
        var keyID: String?
        var fingerprint: String?
        /// Where the key ID sits inside the fingerprint for its key version: the
        /// low 64 bits for v4, the high 64 bits for v5/v6.
        var keyIDFromFingerprint: String?

        var result: SignatureIssuer? {
            let resolvedKeyID = keyID ?? keyIDFromFingerprint
            guard fingerprint != nil || resolvedKeyID != nil else { return nil }
            return SignatureIssuer(fingerprint: fingerprint, keyID: resolvedKeyID)
        }

        /// Stops at the first malformed subpacket, keeping what was found before it.
        mutating func scan(_ bytes: [UInt8], range: Range<Int>) {
            var offset = range.lowerBound

            while offset < range.upperBound {
                guard let (subpacketLength, lengthFieldSize) = OpenPGPPacketParser.readSubpacketLength(
                    in: bytes,
                    offset: offset,
                    upperBound: range.upperBound
                ) else {
                    return
                }

                offset += lengthFieldSize

                guard subpacketLength > 0, offset + subpacketLength <= range.upperBound else {
                    return
                }

                let type = bytes[offset] & 0x7F
                let body = bytes[(offset + 1) ..< (offset + subpacketLength)]

                switch type {
                case 16 where keyID == nil && body.count == 8:
                    keyID = hex(body)
                case 33 where fingerprint == nil:
                    readIssuerFingerprint(body)
                default:
                    break
                }

                offset += subpacketLength
            }
        }

        private mutating func readIssuerFingerprint(_ body: ArraySlice<UInt8>) {
            guard let version = body.first else { return }
            let fingerprintBytes = body.dropFirst()

            switch (version, fingerprintBytes.count) {
            case (4, 20):
                fingerprint = hex(fingerprintBytes)
                keyIDFromFingerprint = hex(fingerprintBytes.suffix(8))
            case (5, 32), (6, 32):
                fingerprint = hex(fingerprintBytes)
                keyIDFromFingerprint = hex(fingerprintBytes.prefix(8))
            default:
                break
            }
        }

        private func hex(_ bytes: ArraySlice<UInt8>) -> String {
            bytes.map { String(format: "%02X", $0) }.joined()
        }
    }

    private static func readScalar(_ bytes: [UInt8], at offset: Int, size: Int) -> Int? {
        guard offset >= 0, offset + size <= bytes.count else {
            return nil
        }

        return bytes[offset ..< (offset + size)].reduce(0) { ($0 << 8) | Int($1) }
    }

    private static func readPacket(in bytes: [UInt8], offset: inout Int) -> (tag: UInt8, bodyRange: Range<Int>)? {
        guard offset < bytes.count else {
            return nil
        }

        let packetHeader = bytes[offset]
        guard (packetHeader & 0x80) != 0 else {
            return nil
        }

        let isNewFormat = (packetHeader & 0x40) != 0
        let packetTag: UInt8
        let packetLength: Int
        let bodyStart: Int

        if isNewFormat {
            packetTag = packetHeader & 0x3F
            let lengthOffset = offset + 1

            guard let (resolvedLength, headerLength) = readNewFormatPacketLength(in: bytes, offset: lengthOffset) else {
                return nil
            }

            packetLength = resolvedLength
            bodyStart = lengthOffset + headerLength
        } else {
            packetTag = (packetHeader & 0x3C) >> 2
            let lengthType = packetHeader & 0x03
            let lengthOffset = offset + 1

            guard let (resolvedLength, headerLength) = readOldFormatPacketLength(
                in: bytes,
                offset: lengthOffset,
                lengthType: lengthType
            ) else {
                return nil
            }

            packetLength = resolvedLength
            bodyStart = lengthOffset + headerLength
        }

        let bodyEnd = bodyStart + packetLength
        guard bodyStart <= bodyEnd, bodyEnd <= bytes.count else {
            return nil
        }

        offset = bodyEnd
        return (packetTag, bodyStart ..< bodyEnd)
    }

    private static func readNewFormatPacketLength(in bytes: [UInt8], offset: Int) -> (length: Int, headerLength: Int)? {
        guard offset < bytes.count else {
            return nil
        }

        let firstOctet = bytes[offset]

        switch firstOctet {
        case 0 ..< 192:
            return (Int(firstOctet), 1)
        case 192 ..< 224:
            guard offset + 1 < bytes.count else {
                return nil
            }

            let secondOctet = bytes[offset + 1]
            let length = ((Int(firstOctet) - 192) << 8) + Int(secondOctet) + 192
            return (length, 2)
        case 255:
            guard offset + 4 < bytes.count else {
                return nil
            }

            let length = (Int(bytes[offset + 1]) << 24) |
                         (Int(bytes[offset + 2]) << 16) |
                         (Int(bytes[offset + 3]) << 8) |
                         Int(bytes[offset + 4])
            return (length, 5)
        case 224 ..< 255:
            return nil
        default:
            return nil
        }
    }

    private static func readOldFormatPacketLength(in bytes: [UInt8], offset: Int, lengthType: UInt8) -> (length: Int, headerLength: Int)? {
        switch lengthType {
        case 0:
            guard offset < bytes.count else {
                return nil
            }
            return (Int(bytes[offset]), 1)
        case 1:
            guard offset + 1 < bytes.count else {
                return nil
            }
            let length = (Int(bytes[offset]) << 8) | Int(bytes[offset + 1])
            return (length, 2)
        case 2:
            guard offset + 3 < bytes.count else {
                return nil
            }
            let length = (Int(bytes[offset]) << 24) |
                         (Int(bytes[offset + 1]) << 16) |
                         (Int(bytes[offset + 2]) << 8) |
                         Int(bytes[offset + 3])
            return (length, 4)
        case 3:
            guard offset <= bytes.count else {
                return nil
            }
            return (bytes.count - offset, 0)
        default:
            return nil
        }
    }

    fileprivate static func readSubpacketLength(in bytes: [UInt8], offset: Int, upperBound: Int) -> (length: Int, headerLength: Int)? {
        guard offset < upperBound else {
            return nil
        }

        let firstOctet = bytes[offset]

        switch firstOctet {
        case 0 ..< 192:
            return (Int(firstOctet), 1)
        case  192 ..< 255:
            guard offset + 1 < upperBound else {
                return nil
            }

            let secondOctet = bytes[offset + 1]
            let length = ((Int(firstOctet) - 192) << 8) + Int(secondOctet) + 192
            return (length, 2)
        case 255:
            guard offset + 4 < upperBound else {
                return nil
            }

            let length = (Int(bytes[offset + 1]) << 24) |
                         (Int(bytes[offset + 2]) << 16) |
                         (Int(bytes[offset + 3]) << 8) |
                         Int(bytes[offset + 4])
            return (length, 5)
        default:
            return nil
        }
    }
}
