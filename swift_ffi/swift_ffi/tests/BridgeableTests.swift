import Foundation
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

    @Test func dataCrossesAsBytes() throws {
        for count in [0, 1, 1 << 20] {
            let data = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            let value = data.bridgeValue
            guard case .bytes(let raw) = value else {
                Issue.record("Data encoded as \(value), not .bytes")
                return
            }
            #expect(raw.count == count)
            #expect(try Data(bridgeValue: value) == data)
            // The same wire form as [UInt8]: either reads the other's.
            #expect(try [UInt8](bridgeValue: value) == [UInt8](data))
            #expect(try Data(bridgeValue: [UInt8](data).bridgeValue) == data)
            #expect(try Data(bridgeValue: SwiftFFIBlob.decode(SwiftFFIBlob.encode(value))) == data)
        }
        #expect(throws: (any Error).self) { try Data(bridgeValue: .string("x")) }
        let bytes: [UInt8] = [9, 8, 7]
        let copied = bytes.withUnsafeBytes { SwiftFFIBridge.data($0.baseAddress, Int32($0.count)) }
        #expect(copied == Data([9, 8, 7]))
        #expect(SwiftFFIBridge.data(nil, 0).isEmpty)
    }

    @Test func bytesAreNotAnotherArray() {
        // A byte buffer is [UInt8] alone: another element type refuses it.
        #expect(throws: (any Error).self) { try [Int32](bridgeValue: .bytes([1, 2, 3])) }
    }
}
