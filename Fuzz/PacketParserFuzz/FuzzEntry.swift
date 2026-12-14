import Foundation

/// libFuzzer entry point: signature packet and armor parsing of untrusted bytes.
@_cdecl("LLVMFuzzerTestOneInput")
public nonisolated func fuzzOneInput(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> CInt {
    let input = Data(bytes: bytes, count: count)
    _ = OpenPGPPacketParser.extractIssuer(from: input)
    _ = PGPArmorDetector.normalizedArmoredText(from: String(decoding: input, as: Unicode.UTF8.self))
    return 0
}
