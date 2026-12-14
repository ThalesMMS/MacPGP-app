@testable import RNPKit
import Testing

@Suite("RNP password buffer")
struct RNPPasswordBufferTests {
    @Test("copies fitting password and terminates without clobbering spare capacity")
    func copiesFittingPasswordAndTerminates() {
        let sentinel = CChar(0x7f)
        var buffer = [CChar](repeating: sentinel, count: 8)

        let copied = buffer.withUnsafeMutableBufferPointer { pointer in
            RNPPasswordBuffer.copy("secret", into: pointer.baseAddress, bufferLength: pointer.count)
        }

        #expect(copied)
        #expect(Array(buffer[0 ... 6]) == [115, 101, 99, 114, 101, 116, 0])
        #expect(buffer[7] == sentinel)
    }

    @Test("rejects password that would not fit")
    func rejectsPasswordThatWouldNotFit() {
        let sentinel = CChar(0x7f)
        var buffer = [CChar](repeating: sentinel, count: 6)

        let copied = buffer.withUnsafeMutableBufferPointer { pointer in
            RNPPasswordBuffer.copy("secret", into: pointer.baseAddress, bufferLength: pointer.count)
        }

        #expect(copied == false)
        #expect(buffer == [CChar](repeating: sentinel, count: 6))
    }
}
