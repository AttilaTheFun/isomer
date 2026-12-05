import IsomerFFI
import Testing

@Suite struct BridgeableTests {
    @Test func bytesCrossAsOneBuffer() throws {
        let body = (0..<30_000).map { UInt8(truncatingIfNeeded: $0) }
        let value = body.bridgeValue
        guard case .bytes(let raw) = value else {
            Issue.record("[UInt8] encoded as \(value), not .bytes")
            return
        }
        #expect(raw == body)
        #expect(try [UInt8](bridgeValue: value) == body)
    }

    @Test func otherArraysCrossAsLists() throws {
        let numbers: [Int32] = [1, -2, 3]
        let value = numbers.bridgeValue
        guard case .list(let items) = value else {
            Issue.record("[Int32] encoded as \(value), not .list")
            return
        }
        #expect(items.count == 3)
        #expect(try [Int32](bridgeValue: value) == numbers)
    }

    @Test func bytesAreNotAnotherArray() {
        // A byte buffer is [UInt8] alone: another element type refuses it.
        #expect(throws: (any Error).self) { try [Int32](bridgeValue: .bytes([1, 2, 3])) }
    }
}
