// CAMetalDisplayLink (Apple's frame callback for a Metal layer, iOS 17 and
// macOS 14) and the registry a platform's host drives it through: the host
// asks the display for a frame (requestAnimationFrame, Choreographer) and
// says when one comes; each display link on that surface then gets its
// update, a drawable acquired for it.

import Foundation
import Metal

/// A range of frame rates a display link would like (Apple's).
public struct CAFrameRateRange: Equatable, Sendable {
    public var minimum: Float
    public var maximum: Float
    public var preferred: Float?

    public init(minimum: Float, maximum: Float, preferred: Float? = nil) {
        self.minimum = minimum
        self.maximum = maximum
        self.preferred = preferred
    }

    public init(minimum: Float, maximum: Float, __preferred: Float) {
        self.init(minimum: minimum, maximum: maximum, preferred: __preferred)
    }

    /// The display's own rate.
    public static let `default` = CAFrameRateRange(minimum: 0, maximum: 0, preferred: 0)

    public func isEqual(to range: CAFrameRateRange) -> Bool { self == range }
}

@available(iOS 17.0, macOS 14.0, tvOS 17.0, visionOS 1.0, *)
public protocol CAMetalDisplayLinkDelegate: AnyObject {
    /// A frame is due: render into `update.drawable` and present it.
    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update)
}

/// Calls its delegate once a display frame with a drawable of its layer, as
/// Apple's does: requestAnimationFrame's frames on the web, Choreographer's
/// on Android. A frame no drawable is free for is skipped. A page hidden or
/// an activity stopped gets no frames, and none are made up after.
@available(iOS 17.0, macOS 14.0, tvOS 17.0, visionOS 1.0, *)
open class CAMetalDisplayLink: NSObject {
    /// What a frame hands the delegate.
    open class Update: NSObject {
        public let drawable: any CAMetalDrawable
        /// When the frame is due to start, on CACurrentMediaTime's clock.
        public let targetTimestamp: CFTimeInterval
        /// When it is due on screen.
        public let targetPresentationTimestamp: CFTimeInterval

        init(drawable: any CAMetalDrawable, targetTimestamp: CFTimeInterval, targetPresentationTimestamp: CFTimeInterval) {
            self.drawable = drawable
            self.targetTimestamp = targetTimestamp
            self.targetPresentationTimestamp = targetPresentationTimestamp
        }
    }

    public let metalLayer: CAMetalLayer
    open weak var delegate: (any CAMetalDisplayLinkDelegate)?
    /// Frames come no faster than `maximum` (0: the display's rate).
    open var preferredFrameRateRange: CAFrameRateRange = .default
    /// Frames of latency the app would like; the platform's own here.
    open var preferredFrameLatency: Float = 2
    open var isPaused = false {
        didSet { CADisplayRegistry.changed(self) }
    }

    private var added = false
    private var invalidated = false
    private var pacer = CAFramePacer()

    public init(metalLayer: CAMetalLayer) {
        self.metalLayer = metalLayer
        super.init()
    }

    /// Starts the link: frames come on the main thread. As on Apple's, the
    /// run loop keeps it (here, the display registry) until it is removed or
    /// invalidated; once invalidated it can't be added again.
    open func add(to runloop: RunLoop, forMode mode: RunLoop.Mode) {
        guard !invalidated else {
            #if DEBUG
            print("[QuartzCore] CAMetalDisplayLink.add(to:forMode:) after invalidate(): an invalidated link stays stopped")
            #endif
            return
        }
        added = true
        CADisplayRegistry.register(self)
    }

    open func remove(from runloop: RunLoop, forMode mode: RunLoop.Mode) {
        added = false
        CADisplayRegistry.unregister(self)
    }

    /// Stops it for good, letting go of its delegate.
    open func invalidate() {
        invalidated = true
        added = false
        delegate = nil
        CADisplayRegistry.unregister(self)
    }

    /// Whether it wants frames now.
    var wantsFrames: Bool { added && !isPaused && metalLayer.hasCurrentSurface }

    /// A display frame at `timestamp` (seconds), `interval` apart: the
    /// delegate's update, unless the rate asked for skips it or no drawable
    /// is free.
    func frame(at timestamp: CFTimeInterval, interval: CFTimeInterval) {
        guard wantsFrames else { return }
        guard pacer.shouldFire(at: timestamp, maximum: Double(preferredFrameRateRange.maximum)) else { return }
        metalLayer._refreshMetrics()
        guard let drawable = metalLayer.nextDrawable() else { return }
        delegate?.metalDisplayLink(self, needsUpdate: Update(
            drawable: drawable, targetTimestamp: timestamp + interval,
            targetPresentationTimestamp: timestamp + interval * Double(max(preferredFrameLatency, 1))))
    }
}

/// Which display frames a link with a maximum frame rate takes: each frame
/// adds the time since the last one to what has built up, and a frame is
/// taken once that reaches the target period (within half a display frame),
/// the period then taken off. So 30 a second comes out as 30 at 60, 75, 120
/// or 144 Hz, from the frames' own timestamps rather than a measured
/// interval that may not have settled. A gap (a hidden page) starts it over.
package struct CAFramePacer {
    private var previous: Double?
    private var accumulated: Double = 0

    package init() {}

    /// Whether the display frame at `timestamp` (seconds) is taken, for at
    /// most `maximum` a second (0: every frame).
    package mutating func shouldFire(at timestamp: Double, maximum: Double) -> Bool {
        defer { previous = timestamp }
        guard maximum > 0, let previous else {
            accumulated = 0
            return true
        }
        let period = 1 / maximum
        let delta = timestamp - previous
        accumulated += delta
        if accumulated > 2 * period || delta > 0.25 {
            accumulated = 0
            return true
        }
        guard accumulated + delta / 2 >= period else { return false }
        accumulated -= period
        return true
    }
}

/// What a platform's host gives Isomer's QuartzCore: its surfaces' sizes, a
/// drawable a frame, and frames when asked (package-level: the hosts are
/// Isomer's own). Called on the main thread, as Metal's layers are used.
package protocol CADisplayHost: AnyObject {
    /// A surface's backing size in pixels, nil when there is none.
    func drawableSize(surface: Int32) -> (width: Int, height: Int)?
    func setDrawableSize(surface: Int32, width: Int, height: Int)
    /// Its size in points and its scale.
    func metrics(surface: Int32) -> (width: Double, height: Double, scale: Double)?
    /// Whether a drawable may be taken now (false: one is out this frame),
    /// and takes it.
    func takeDrawable(surface: Int32) -> Bool
    /// Asks for one display frame for the surface: the host calls
    /// `CADisplayRegistry.frame(surface:timestamp:)` when it comes.
    func requestFrame(surface: Int32)
}

/// The display links alive and the host that drives them (main thread).
package enum CADisplayRegistry {
    nonisolated(unsafe) package static var host: (any CADisplayHost)?
    // Advance only when a host retires. Layers bound before its initial
    // installation still work when the host appears.
    nonisolated(unsafe) private(set) static var generation: UInt64 = 0

    /// The links added and not yet removed or invalidated, held as a run
    /// loop holds its timers: one made and added without being kept goes on.
    nonisolated(unsafe) private static var links: [CAMetalDisplayLink] = []
    /// Surfaces with a frame asked for and not yet come.
    nonisolated(unsafe) private static var requested: Set<Int32> = []
    /// The display's frame interval, measured (1/60 s until measured).
    nonisolated(unsafe) private static var interval: CFTimeInterval = 1.0 / 60
    nonisolated(unsafe) private static var lastTimestamp: [Int32: CFTimeInterval] = [:]

    private static var live: [CAMetalDisplayLink] { links }

    static func register(_ link: CAMetalDisplayLink) {
        if !links.contains(where: { $0 === link }) { links.append(link) }
        changed(link)
    }

    static func unregister(_ link: CAMetalDisplayLink) {
        links.removeAll { $0 === link }
    }

    /// A link started, unpaused or moved: its surface gets a frame asked for.
    static func changed(_ link: CAMetalDisplayLink) {
        guard link.wantsFrames else { return }
        request(link.metalLayer._surface)
    }

    private static func request(_ surface: Int32) {
        guard let host, requested.insert(surface).inserted else { return }
        host.requestFrame(surface: surface)
    }

    /// The host's display frame for `surface`, at `timestamp` seconds on
    /// CACurrentMediaTime's clock: each link of the surface's update, then
    /// the next frame asked for while one still wants it. One frame asked at
    /// a time, so none pile up while the surface is hidden.
    package static func frame(surface: Int32, timestamp: CFTimeInterval) {
        requested.remove(surface)
        if let last = lastTimestamp[surface] {
            let delta = timestamp - last
            // A plausible display interval (not a gap while hidden or paused).
            if delta > 1.0 / 250, delta < 1.0 / 20 { interval = interval * 0.9 + delta * 0.1 }
        }
        lastTimestamp[surface] = timestamp
        let surfaceLinks = live.filter { $0.metalLayer._surface == surface }
        for link in surfaceLinks { link.frame(at: timestamp, interval: interval) }
        if surfaceLinks.contains(where: \.wantsFrames) { request(surface) }
    }

    /// The host's surface changed size or scale: the layers bound to it
    /// read it again at their next frame.
    package static func surfaceChanged(_ surface: Int32) {
        for link in live where link.metalLayer._surface == surface { link.metalLayer._refreshMetrics() }
    }

    /// Surface numbers belong to one host. Its links must never start
    /// drawing on an unrelated canvas that reuses a number.
    package static func uninstall() {
        generation &+= 1
        host = nil
        requested.removeAll()
        lastTimestamp.removeAll()
        interval = 1.0 / 60
        for link in live { link.invalidate() }
    }

    /// A host installed: links waiting for one get their frames asked for.
    package static func install(_ newHost: any CADisplayHost) {
        host = newHost
        requested.removeAll()
        for link in live { changed(link) }
    }
}
