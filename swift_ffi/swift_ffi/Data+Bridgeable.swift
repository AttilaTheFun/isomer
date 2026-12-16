// Foundation's `Data` as a bridgeable value: the same wire form as `[UInt8]`
// (`.bytes`; `(ptr, len)` in the C ABI, a byte box out), copied in one bulk
// copy each way, never element by element. Consumers see it as they see
// `[UInt8]`: Kotlin `ByteArray`, TypeScript `Uint8Array`, C++
// `std::vector<uint8_t>`, C `(const uint8_t *, len)`, Rust `Vec<u8>`.
//
// Foundation is the SDK's on every platform swift_ffi builds for (Apple's,
// corelibs' on Linux and Windows, Isomer's SDKs' on Android and the web), so
// this needs no dependency; FoundationEssentials, where the toolchain has
// it, is enough and lighter. A toolchain with neither builds without `Data`.

#if canImport(FoundationEssentials)
import FoundationEssentials
#elseif canImport(Foundation)
import Foundation
#endif

#if canImport(FoundationEssentials) || canImport(Foundation)

extension Data: Bridgeable {
    public init(bridgeValue: BridgeValue) throws {
        guard case .bytes(let bytes) = bridgeValue else {
            throw BridgeDecodingError("expected Data, got \(bridgeValue)")
        }
        self.init(bytes)
    }

    public var bridgeValue: BridgeValue { .bytes([UInt8](self)) }
}

extension SwiftFFIBridge {
    /// Copies a (pointer, length) parameter into `Data`, in one copy.
    public static func data(_ pointer: UnsafeRawPointer?, _ length: Int32) -> Data {
        guard let pointer, length > 0 else { return Data() }
        return Data(bytes: pointer, count: Int(length))
    }

    /// `Data`'s bytes for a byte box, in one copy.
    public static func bytes(_ data: Data) -> [UInt8] {
        [UInt8](data)
    }
}

#endif
