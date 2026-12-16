import Foundation
import IsomerFFI
import Testing

// Foundation's `Data` through the macro-expanded C ABI: a parameter and a
// return ((ptr, len) in, a byte box out), a struct field, a Result payload,
// a closure's argument and result, and an interface method's — empty, small
// and about a megabyte, each way.

@ExportedStruct
public struct Packet {
    public let payload: Data
    public let label: String
}

@ExportedFunction
public func reversedData(_ data: Data) -> Data {
    Data(data.reversed())
}

@ExportedFunction
public func makeData(count: Int) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 7) })
}

@ExportedFunction
public func packetSize(_ packet: Packet) -> Int {
    packet.payload.count
}

@ExportedFunction
public func loadData(count: Int) -> Result<Data, any Error> {
    .success(makeData(count: count))
}

@ExportedFunction
public func makeDataReverser() -> (Data) -> Data {
    { Data($0.reversed()) }
}

@ExportedInterface
public protocol DataStore {
    func put(_ data: Data) -> Data
}

final class EchoStore: DataStore {
    func put(_ data: Data) -> Data { data }
}

private let sizes = [0, 3, 1 << 20]

private func takeBox(_ box: UnsafeMutableRawPointer?) -> [UInt8] {
    Unmanaged<SwiftFFIStringBox>.fromOpaque(box!).takeRetainedValue().bytes
}

private func sample(_ count: Int) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 1) })
}

@Suite struct DataTests {
    @Test(arguments: sizes) func dataCrossesAsAParameterAndAReturn(count: Int) {
        let data = sample(count)
        let result = data.withUnsafeBytes { swift_ffi_reversedData($0.baseAddress, Int32($0.count)) }
        #expect(takeBox(result) == [UInt8](data.reversed()))
        #expect(takeBox(swift_ffi_makeData(count)) == [UInt8](makeData(count: count)))
    }

    @Test(arguments: sizes) func dataCrossesInErasedPositions(count: Int) throws {
        let data = sample(count)
        // A struct field.
        let packet = SwiftFFIBlob.encode(Packet(payload: data, label: "p").bridgeValue)
        #expect(packet.withUnsafeBytes { swift_ffi_packetSize($0.baseAddress, Int32($0.count)) } == count)
        // A Result payload (the throwing convention: the bytes, as [UInt8]'s).
        var error: UnsafeMutableRawPointer?
        let loaded = swift_ffi_loadData(count, &error)
        #expect(error == nil)
        #expect(takeBox(loaded) == [UInt8](makeData(count: count)))
        // A returned closure's argument and result.
        let handle = swift_ffi_makeDataReverser()
        defer { swiftFFIClosureRelease(handle) }
        let args = SwiftFFIBlob.encode(data.bridgeValue)
        let reversed = args.withUnsafeBytes { swiftFFIClosureCall(handle, $0.baseAddress, Int32($0.count)) }
        #expect(try Data(bridgeValue: SwiftFFIBlob.decode(takeBox(reversed))) == Data(data.reversed()))
        // An interface method's argument and result.
        let store = Unmanaged.passRetained(SwiftFFIBox_DataStore(EchoStore())).toOpaque()
        defer { swiftFFIRelease_DataStore(store) }
        let echoed = args.withUnsafeBytes { swiftFFIInvoke_DataStore(store, 0, $0.baseAddress, Int32($0.count)) }
        #expect(try Data(bridgeValue: SwiftFFIBlob.decode(takeBox(echoed))) == data)
    }
}
