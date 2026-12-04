// Apple's C-style `os_log` and its signposts, for code written against them:
// `os_log` writes as Logger does (its `%{public}@`-style privacy marks
// accepted and dropped, the rest formatted as `String(format:)` does), and
// the signposts compile and do nothing (there is no Instruments to read them
// off Apple's platforms): `OSSignposter`, `os_signpost`, `OSSignpostID`.

import Foundation

// MARK: - os_log

/// The message with its arguments: Apple's privacy and type marks
/// (`%{public}@`, `%{private}d`, `%{bool}d`) reduced to the plain
/// conversion, then formatted.
func _osLogFormatted(_ format: StaticString, _ arguments: [CVarArg]) -> String {
    let text = format.withUTF8Buffer { String(decoding: $0, as: UTF8.self) }
    var plain = ""
    plain.reserveCapacity(text.utf8.count)
    var index = text.startIndex
    while index < text.endIndex {
        let character = text[index]
        plain.append(character)
        index = text.index(after: index)
        // `%{…}`: drop the braces and what they say.
        if character == "%", index < text.endIndex, text[index] == "{",
           let close = text[index...].firstIndex(of: "}") {
            index = text.index(after: close)
        }
    }
    return arguments.isEmpty ? plain.replacingOccurrences(of: "%%", with: "%") : String(format: plain, arguments: arguments)
}

/// Writes `message`, formatted with `args`, to `log` at `type`.
public func os_log(
    _ message: StaticString, dso: UnsafeRawPointer? = nil, log: OSLog = .default,
    type: OSLogType = .default, _ args: CVarArg...
) {
    Logger(log).write(type, _osLogFormatted(message, args))
}

/// Writes `message`, formatted with `args`, to `log` at `type`.
public func os_log(
    _ type: OSLogType, dso: UnsafeRawPointer? = nil, log: OSLog = .default,
    _ message: StaticString, _ args: CVarArg...
) {
    Logger(log).write(type, _osLogFormatted(message, args))
}

/// Writes an interpolated message to `log` at `type`, as Logger does. A
/// plain literal takes the C-style form above; an interpolation, this one.
@_disfavoredOverload
public func os_log(
    _ type: OSLogType = .default, dso: UnsafeRawPointer? = nil, log: OSLog = .default,
    _ message: OSLogMessage
) {
    Logger(log).write(type, message.text)
}

// MARK: - Signposts

extension OSLog {
    /// The categories Apple's tools treat specially.
    public enum Category: Sendable {
        case pointsOfInterest
        case dynamicTracing
        case dynamicStackTracing
    }

    public convenience init(subsystem: String, category: Category) {
        let name = switch category {
        case .pointsOfInterest: "PointsOfInterest"
        case .dynamicTracing: "DynamicTracing"
        case .dynamicStackTracing: "DynamicStackTracing"
        }
        self.init(subsystem: subsystem, category: name)
    }

    /// The log Instruments' Points of Interest read on Apple's platforms.
    public static let pointsOfInterest = OSLog(subsystem: "", category: .pointsOfInterest)

    /// Whether signposts to this log are recorded: never, off Apple's
    /// platforms.
    public var signpostsEnabled: Bool { false }
}

/// A signpost's identity: which interval an end belongs to.
public struct OSSignpostID: Comparable, Hashable, Sendable {
    public let rawValue: UInt64

    public init(_ value: UInt64) { rawValue = value }
    public init(log: OSLog) { rawValue = OSSignpostID.next() }
    public init(log: OSLog, object: AnyObject) {
        rawValue = UInt64(UInt(bitPattern: ObjectIdentifier(object).hashValue))
    }

    public static let exclusive = OSSignpostID(0xEEEE_B0B5_B2B2_EEEE)
    public static let invalid = OSSignpostID(~0)
    public static let null = OSSignpostID(0)

    public static func < (a: OSSignpostID, b: OSSignpostID) -> Bool { a.rawValue < b.rawValue }

    private static let counter = OSSignpostCounter()
    private static func next() -> UInt64 { counter.next() }
}

private final class OSSignpostCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 1

    func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        value &+= 1
        return value
    }
}

/// Whether a signpost begins an interval, ends one or marks a moment.
public enum OSSignpostType: Sendable {
    case event
    case begin
    case end
}

/// Marks a signpost (recorded nowhere off Apple's platforms).
public func os_signpost(
    _ type: OSSignpostType, dso: UnsafeRawPointer? = nil, log: OSLog, name: StaticString,
    signpostID: OSSignpostID = .exclusive
) {}

/// Marks a signpost with a formatted message (recorded nowhere off Apple's
/// platforms).
public func os_signpost(
    _ type: OSSignpostType, dso: UnsafeRawPointer? = nil, log: OSLog, name: StaticString,
    signpostID: OSSignpostID = .exclusive, _ format: StaticString, _ arguments: CVarArg...
) {}

/// An interval begun, to be ended (`OSSignposter.endInterval`).
public struct OSSignpostIntervalState: Sendable {
    public let signpostID: OSSignpostID
}

/// Signposts for a subsystem and category: they compile, cost next to
/// nothing and are recorded nowhere off Apple's platforms.
public struct OSSignposter: @unchecked Sendable {
    let log: OSLog

    public init() { log = .default }
    public init(subsystem: String, category: String) { log = OSLog(subsystem: subsystem, category: category) }
    public init(subsystem: String, category: OSLog.Category) { log = OSLog(subsystem: subsystem, category: category) }
    public init(logger: Logger) { log = logger.log }
    public init(logHandle: OSLog) { log = logHandle }

    public static let disabled = OSSignposter(logHandle: .disabled)

    public var isEnabled: Bool { false }

    public func makeSignpostID() -> OSSignpostID { OSSignpostID(log: log) }
    public func makeSignpostID(from object: AnyObject) -> OSSignpostID { OSSignpostID(log: log, object: object) }

    public func emitEvent(_ name: StaticString, id: OSSignpostID = .exclusive) {}
    public func emitEvent(_ name: StaticString, id: OSSignpostID = .exclusive, _ message: OSLogMessage) {}

    public func beginInterval(_ name: StaticString, id: OSSignpostID = .exclusive) -> OSSignpostIntervalState {
        OSSignpostIntervalState(signpostID: id)
    }

    public func beginInterval(
        _ name: StaticString, id: OSSignpostID = .exclusive, _ message: OSLogMessage
    ) -> OSSignpostIntervalState {
        OSSignpostIntervalState(signpostID: id)
    }

    public func beginAnimationInterval(
        _ name: StaticString, id: OSSignpostID = .exclusive, _ message: OSLogMessage
    ) -> OSSignpostIntervalState {
        OSSignpostIntervalState(signpostID: id)
    }

    public func endInterval(_ name: StaticString, _ state: OSSignpostIntervalState) {}
    public func endInterval(_ name: StaticString, _ state: OSSignpostIntervalState, _ message: OSLogMessage) {}

    public func withIntervalSignpost<T>(
        _ name: StaticString, id: OSSignpostID = .exclusive, around task: () throws -> T
    ) rethrows -> T {
        try task()
    }

    public func withIntervalSignpost<T>(
        _ name: StaticString, id: OSSignpostID = .exclusive, _ message: OSLogMessage, around task: () throws -> T
    ) rethrows -> T {
        try task()
    }
}
