// The Foundation of the wasm Swift SDK, and the one Android's apps build
// against, have no RunLoop, which CAMetalDisplayLink's
// add(to:forMode:) and remove(from:forMode:) name: just what those take, so
// code written for Apple's (`link.add(to: .main, forMode: .default)`)
// compiles unchanged. Nothing here runs a run loop or keeps timers (the
// host's display frames drive the link). On every other platform
// Foundation's RunLoop is used. It moves into the SDK's Foundation at its
// next release, and goes from here in the same change (docs/open_items.md),
// so that there is never a RunLoop in both.

#if os(WASI) || os(Android)
public final class RunLoop {
    public static let main = RunLoop()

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
