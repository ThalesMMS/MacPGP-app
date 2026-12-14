import Foundation

/// libFuzzer entry point: HKP machine-readable index responses from a keyserver.
@_cdecl("LLVMFuzzerTestOneInput")
public nonisolated func fuzzOneInput(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> CInt {
    if let results = try? HKPIndexParser.parse(Data(bytes: bytes, count: count)) {
        for result in results {
            _ = result.displayName
            _ = result.creationDate?.formatted()
            _ = result.expirationDate?.formatted()
        }
    }
    return 0
}
