import IsomerFFI
import SwiftABI
import Testing

// Closures across the bridge, through the macro-expanded C ABI itself: an
// export's returned closure as a handle (called, failing, released), an
// interface method's closure argument both ways, and dependencies injected
// as instances or factory closures.

final class Tracked {
    nonisolated(unsafe) static var alive = 0
    init() { Tracked.alive += 1 }
    deinit { Tracked.alive -= 1 }
}

struct Negative: Error, CustomStringConvertible {
    var description: String { "negative" }
}

@ExportedFunction
public func makeRepeater(prefix: String) -> (String, Int) -> String {
    { name, count in String(repeating: prefix + name, count: count) }
}

@ExportedFunction
public func makeDoubler() -> (Int) throws -> Int {
    { value in
        if value < 0 { throw Negative() }
        return value * 2
    }
}

@ExportedFunction
public func makeTracked() -> () -> Int {
    let tracked = Tracked()
    return { Tracked.alive + (tracked === tracked ? 0 : 1) }
}

@ExportedInterface
public protocol Ticker {
    func tick(every interval: Int, _ onTick: @escaping (Int) -> String) -> String
}

final class SwiftTicker: Ticker {
    func tick(every interval: Int, _ onTick: @escaping (Int) -> String) -> String {
        onTick(interval) + "/" + onTick(interval * 2)
    }
}

@ExportedEnum
public enum ClosureTestKey: String {
    case instance
    case factory
    case untyped
}

/// Calls a closure handle with `args`, answering its result blob.
private func call(_ handle: UnsafeMutableRawPointer, _ args: [BridgeValue]) -> [UInt8] {
    let bytes = args.flatMap { SwiftFFIBlob.encode($0) }
    let box = bytes.withUnsafeBytes { swiftFFIClosureCall(handle, $0.baseAddress, Int32($0.count)) }
    return Unmanaged<SwiftFFIStringBox>.fromOpaque(box).takeRetainedValue().bytes
}

/// A consumer's closure, natively: a bridge_closure answering "tick <n>".
private let tickInvoke: @convention(c) (
    UnsafeMutableRawPointer?, UnsafeRawPointer?, Int64,
    UnsafeMutablePointer<bridge_buf>?, UnsafeMutablePointer<bridge_buf>?
) -> Void = { _, args, length, result, _ in
    let bytes = Array(UnsafeRawBufferPointer(start: args, count: Int(length)))
    guard case .int(let value)? = try? SwiftFFIBlob.decodeSequence(bytes).first else { return }
    let answer = SwiftFFIBlob.encode(.string("tick \(value)"))
    let pointer = bridge_alloc(Int64(answer.count))!
    answer.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: answer.count) }
    result?.pointee = bridge_buf(ptr: pointer, len: Int64(answer.count))
}

/// A consumer's implementation of Ticker: calls Swift's closure (a handle)
/// with 7, then releases it.
private final class ConsumerTicker: SwiftFFIDispatcher, @unchecked Sendable {
    func invoke(_ args: [UInt8]) throws -> [UInt8] {
        let values = try SwiftFFIBlob.decodeSequence(args)
        guard values.count == 3, case .handle(let bits, "closure") = values[2],
            let handle = UnsafeMutableRawPointer(bitPattern: UInt(bits))
        else { throw BridgeDecodingError("unexpected \(values)") }
        defer { swiftFFIClosureRelease(handle) }
        return call(handle, [.int(7)])
    }
}

@Suite(.serialized) struct ClosureTests {
    @Test func aReturnedClosureIsCalledThroughItsHandle() throws {
        let prefix = Array("Ada".utf8)
        let handle = prefix.withUnsafeBytes { swift_ffi_makeRepeater($0.baseAddress, Int32($0.count)) }
        defer { swiftFFIClosureRelease(handle) }
        let result = call(handle, [.string("!"), .int(2)])
        #expect(try String(bridgeValue: SwiftFFIBlob.decode(result)) == "Ada!Ada!")
        // Called again: the closure is the same one.
        #expect(try String(bridgeValue: SwiftFFIBlob.decode(call(handle, [.string("?"), .int(1)]))) == "Ada?")
    }

    @Test func aThrowingClosureAnswersAnErrorBlob() throws {
        let handle = swift_ffi_makeDoubler()
        defer { swiftFFIClosureRelease(handle) }
        #expect(try Int(bridgeValue: SwiftFFIBlob.decode(call(handle, [.int(21)]))) == 42)
        #expect(SwiftFFIBlob.errorMessage(of: call(handle, [.int(-1)])) == "negative")
        // A wrong argument is an ERROR blob too, not a trap.
        #expect(SwiftFFIBlob.errorMessage(of: call(handle, [])) != nil)
        #expect(SwiftFFIBlob.errorMessage(of: call(handle, [.string("x")])) != nil)
    }

    @Test func releasingTheHandleReleasesTheClosure() throws {
        let before = Tracked.alive
        let handle = swift_ffi_makeTracked()
        #expect(Tracked.alive == before + 1)
        #expect(try Int(bridgeValue: SwiftFFIBlob.decode(call(handle, []))) == before + 1)
        swiftFFIClosureRelease(handle)
        #expect(Tracked.alive == before)
    }

    @Test func aConsumerClosureReachesASwiftOwnedInstance() throws {
        let instance = Unmanaged.passRetained(SwiftFFIBox_Ticker(SwiftTicker())).toOpaque()
        defer { swiftFFIRelease_Ticker(instance) }
        var closure = bridge_closure(ctx: nil, invoke: tickInvoke, retain: nil, release: nil)
        let result = withUnsafePointer(to: &closure) { pointer -> [UInt8] in
            let args = SwiftFFIBlob.encode(.int(3))
                + SwiftFFIBlob.encode(.foreign(bits: UInt64(UInt(bitPattern: pointer)), interface: "closure"))
            let box = args.withUnsafeBytes { swiftFFIInvoke_Ticker(instance, 0, $0.baseAddress, Int32($0.count)) }
            return Unmanaged<SwiftFFIStringBox>.fromOpaque(box).takeRetainedValue().bytes
        }
        #expect(try String(bridgeValue: SwiftFFIBlob.decode(result)) == "tick 3/tick 6")
    }

    @Test func aSwiftClosureReachesAConsumerImplementation() {
        let ticker: any Ticker = SwiftFFIForeign_Ticker(dispatcher: ConsumerTicker())
        var seen: [Int] = []
        let answer = ticker.tick(every: 5) { value in
            seen.append(value)
            return "seen \(value)"
        }
        #expect(answer == "seen 7")
        #expect(seen == [7])
    }

    @Test func dependenciesAreInstancesOrFactories() {
        var made = 0
        let factory: () -> any Ticker = {
            made += 1
            return SwiftTicker()
        }
        installDependencies([
            ClosureTestKey.instance: SwiftTicker() as any Ticker,
            ClosureTestKey.factory: factory,
        ])
        defer { swiftFFIDependencyResolver = nil }
        func resolve(_ key: ClosureTestKey) -> (any Ticker)? {
            (dependencies[key] as? () -> any Ticker)?() ?? dependencies[key] as? any Ticker
        }
        #expect(resolve(.instance) != nil)
        #expect(made == 0, "a factory runs where it is first used")
        #expect(resolve(.factory)?.tick(every: 1) { "\($0)" } == "1/2")
        #expect(made == 1)
        #expect(resolve(.untyped) == nil)
    }
}
