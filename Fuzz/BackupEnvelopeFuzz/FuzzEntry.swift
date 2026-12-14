import Foundation

/// libFuzzer entry point: parsing and validating an attacker-supplied backup
/// envelope header. Key derivation is deliberately not reached: it is costly by
/// design and would cut throughput to a few runs per second.
@_cdecl("LLVMFuzzerTestOneInput")
public nonisolated func fuzzOneInput(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> CInt {
    let input = Data(bytes: bytes, count: count)
    _ = EncryptedBackupEnvelope.detectedVersion(input)
    _ = try? EncryptedBackupEnvelope.validatedHeader(of: input)
    return 0
}
