// The wasm Swift SDK's Foundation has no RunLoop, which CAMetalDisplayLink's
// add(to:forMode:) names: the run loop and modes it is used with, so code
// written for Apple's (`link.add(to: .main, forMode: .default)`) compiles
// unchanged. On every other platform Foundation's RunLoop is used. Nothing
// runs a run loop here: the host's display frames drive the link.

#if os(WASI)
public final class RunLoop {
    public static let main = RunLoop()
    public static var current: RunLoop { main }

    private init() {}

    public struct Mode: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(_ rawValue: String) { self.rawValue = rawValue }
        public static let `default` = Mode("kCFRunLoopDefaultMode")
        public static let common = Mode("kCFRunLoopCommonModes")
    }
}
#endif
