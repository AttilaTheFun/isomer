import IsomerFFI
import Testing

/// Blobs decoded in place: every tag round-trips, and a truncated blob or a
/// corrupt count throws rather than trapping.
@Suite struct BlobTests {
    @Test func everyTagRoundTrips() throws {
        let value = BridgeValue.structure(name: "Response", fields: [
            .void,
            .int(-7),
            .int32(Int32.min),
            .double(2.5),
            .bool(true),
            .string("héllo, wörld"),
            .bytes((0..<1_000).map { UInt8(truncatingIfNeeded: $0 * 7) }),
            .list([.int(1), .string(""), .bytes([])]),
            .handle(bits: 0xDEAD_BEEF_0000_0001, interface: "Tile"),
            .foreign(bits: 42, interface: "Callback"),
        ])
        #expect(try SwiftFFIBlob.decode(SwiftFFIBlob.encode(value)) == value)
    }

    @Test func sequencesDecodeEachBlob() throws {
        let values: [BridgeValue] = [.int(1), .string("two"), .bytes([3])]
        let blob = values.flatMap { SwiftFFIBlob.encode($0) }
        #expect(try SwiftFFIBlob.decodeSequence(blob) == values)
    }

    @Test func truncatedBlobsThrow() {
        let blob = SwiftFFIBlob.encode(.structure(name: "S", fields: [.string("abc"), .bytes([1, 2, 3])]))
        for length in 0..<blob.count {
            #expect(throws: (any Error).self) { try SwiftFFIBlob.decode(Array(blob[..<length])) }
        }
    }

    @Test func corruptCountsThrow() {
        // A .bytes blob (tag, aux, count) whose count is beyond the blob,
        // negative, and beyond a 32-bit Int.
        for count: Int64 in [5, -1, Int64(Int32.max) + 1, .max] {
            var blob: [UInt8] = []
            withUnsafeBytes(of: SwiftFFIBlob.Tag.bytes.littleEndian) { blob.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(0).littleEndian) { blob.append(contentsOf: $0) }
            withUnsafeBytes(of: count.littleEndian) { blob.append(contentsOf: $0) }
            blob += [1, 2, 3]
            #expect(throws: (any Error).self) { try SwiftFFIBlob.decode(blob) }
        }
    }
}
