// The benchmark's native bench host on iOS, the same file in every
// framework's app (benchmarks/README.md, "What is measured, and how").
//
// An interaction starts at its first touch (UIWindow.sendEvent, swapped once
// for every window, before any framework sees the event), or at
// `begin(kind)` where the span starts in the app's own code (search: the
// query reached it; its latency and work start there). When the app reports the change it asked for
// (`changed(kind)`), the host records:
//
// - latency: from the touch's end (`UITouch.timestamp`, the clock of
//   CACurrentMediaTime) or begin()'s time, to the first frame the app
//   submitted after the report, rounded up to the next vsync on a persistent
//   CADisplayLink's grid. A frame is submitted by a Core Animation commit (a
//   main run loop observer ordered after Core Animation's own) or, in an app
//   that draws with Metal (Flutter, Compose Multiplatform), by its Metal
//   layer presenting a frame (a CAMetalLayer drawable presented, or a
//   framework's own IOSurface layer's contents set). An estimate: the
//   display shows the frame a vsync or two later, after the render
//   server's work.
// - work: the process's CPU time over all its threads (getrusage), from the
//   interaction's start to 1000 ms after the report, less the rate it spends
//   over a quiet window (1500 to 2000 ms after the report) scaled to the
//   work's window.
//
// Scrolling: each touch that moves (a fling) records the frames from its
// start to 1.5 s after it lifts, as intervals between frames: the display
// link's (the main thread's frames), or a Metal app's presented drawables.
//
// Drags (`installForDrags`, the drag repro's apps): each touch from down to
// up is a drag, recorded as its display frames' intervals (a CADisplayLink
// on the main run loop, which a busy main thread delays) and the CPU time
// the main thread and the whole process spent over it, per frame.
//
// Results are kept per kind, in milliseconds, in an invisible label on the
// key window (accessibility identifier "bench-results", its value JSON:
// `{"ready":true,"tap.latency":[41.6,…],"tap.work":[…],"count.tap":33,…}`),
// which the XCUITest harness reads, and logged (subsystem "dev.isomer.bench").

import ObjectiveC
import QuartzCore
import UIKit
import os

@objc(BenchHost)
@MainActor
public final class BenchHost: NSObject {
    @objc public static let shared = BenchHost()

    /// The work's window ends this long after the report (s): a press
    /// animation can go on 800 ms after it.
    private nonisolated static let settle = 1.0
    /// The quiet window: from this long after the report…
    private nonisolated static let idleFrom = 1.5
    /// …to this long after it.
    private nonisolated static let idleTo = 2.0
    /// An interaction begun this long ago and never reported is dropped.
    private nonisolated static let stale = 2.0
    /// A fling's frames are kept until this long after its touch lifts.
    private nonisolated static let flingTail = 1.5

    private var results: [String: [Double]] = [:]
    private var counts: [String: Int] = [:]
    private var ready = false
    private let label = UILabel(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    private let log = Logger(subsystem: "dev.isomer.bench", category: "bench")
    private var links: [CADisplayLink] = []
    private var recordingDrags = false
    private var drag: Drag?
    /// Counters of the app's own, read at each drag's start and end and
    /// recorded per frame as `drag.<name>` (Isomer's tree head: the node
    /// views it evaluated, its ops by kind).
    public var counters: (() -> [String: Double])?

    private struct Drag {
        let link: CADisplayLink
        var timestamps: [CFTimeInterval] = []
        let mainCPU: Double
        let processCPU: Double
        let counters: [String: Double]
    }

    /// An interaction under way: when it started, the process's CPU time
    /// then, and the latency's start.
    private struct Interaction {
        let start: CFTimeInterval
        let cpu: Double
        var input: CFTimeInterval
    }

    /// A reported interaction, waiting for its frame and its readings.
    private struct Pending {
        let kind: String
        let input: CFTimeInterval
        let report: CFTimeInterval
        let interaction: Interaction
        var presented: CFTimeInterval?
    }

    private var current: Interaction?
    private var begun: [String: CFTimeInterval] = [:]
    private var pending: [Int: Pending] = [:]
    private var nextPending = 0

    /// The persistent display link's last vsync and its period.
    private var grid: CADisplayLink?
    private var lastVsync: CFTimeInterval = 0
    private var period: CFTimeInterval = 1.0 / 60
    /// Recent vsyncs the display link was called at, for flings.
    private var ticks: [CFTimeInterval] = []
    private var touchStart: (time: CFTimeInterval, point: CGPoint)?

    /// Watches every window's touches; call once, as the app starts.
    @objc public func install() {
        Self.swapSendEvent()
        label.accessibilityIdentifier = "bench-results"
        label.isAccessibilityElement = true
        label.alpha = 0.011
        if !recordingDrags { startClock() }
        publish()
    }

    /// The drag repro's apps: installed, recording drags, and the results
    /// label up at the first frame (no call from the app's own code needed).
    @objc public func installForDrags() {
        recordingDrags = true
        install()
        contentReady()
    }

    // MARK: Frames

    /// The persistent display link (the vsync grid), the run loop observer
    /// after Core Animation's commit, and Metal's presents.
    private func startClock() {
        guard grid == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        grid = link
        // Core Animation commits at order 2000000 before the run loop waits
        // and as it exits; this runs just after.
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue, true, 2_000_001
        ) { _, _ in
            MainActor.assumeIsolated { BenchHost.shared.committed() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        FrameClock.shared.swapNextDrawable()
    }

    @objc private func tick(_ link: CADisplayLink) {
        lastVsync = link.timestamp
        if link.duration > 0 { period = link.duration }
        ticks.append(link.timestamp)
        if ticks.count > 600 { ticks.removeFirst(ticks.count - 600) }
        // A Metal app's frames: the first drawable presented after each report.
        guard FrameClock.shared.drawsWithMetal else { return }
        for (id, waiting) in pending where waiting.presented == nil {
            if let present = FrameClock.shared.firstPresent(after: waiting.report) {
                pending[id]?.presented = vsync(after: present)
            }
        }
    }

    /// A main run loop turn's Core Animation commit is done: the frame
    /// submitted for each report before it, in an app Core Animation draws.
    private func committed() {
        guard !pending.isEmpty, !FrameClock.shared.drawsWithMetal else { return }
        let now = CACurrentMediaTime()
        for (id, waiting) in pending where waiting.presented == nil && waiting.report <= now {
            pending[id]?.presented = vsync(after: now)
        }
    }

    /// The first vsync at or after `time` on the display link's grid.
    private func vsync(after time: CFTimeInterval) -> CFTimeInterval {
        guard lastVsync > 0, period > 0 else { return time }
        return lastVsync + (((time - lastVsync) / period).rounded(.up)) * period
    }

    // MARK: Touches

    fileprivate func touchesBegan(at point: CGPoint) {
        let now = CACurrentMediaTime()
        current = Interaction(start: now, cpu: Self.processCPU(), input: now)
        touchStart = (now, point)
        guard recordingDrags, drag == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(dragFrame(_:)))
        drag = Drag(link: link, mainCPU: Self.threadCPU(), processCPU: Self.processCPU(), counters: counters?() ?? [:])
        link.add(to: .main, forMode: .common)
    }

    fileprivate func touchesEnded(at point: CGPoint, timestamp: TimeInterval) {
        current?.input = timestamp
        if let start = touchStart, hypot(point.x - start.point.x, point.y - start.point.y) > 20, !recordingDrags {
            fling(from: start.time, liftedAt: timestamp)
        }
        touchStart = nil
        endDrag()
    }

    /// A fling's frames, once it has had time to settle: the intervals
    /// between the display link's vsyncs (in an app Core Animation draws, the
    /// main thread's frames) or between the vsyncs a Metal app presented at.
    private func fling(from start: CFTimeInterval, liftedAt lift: CFTimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.flingTail + 0.1) {
            MainActor.assumeIsolated {
                let host = BenchHost.shared
                let until = lift + Self.flingTail
                var frames: [CFTimeInterval]
                if FrameClock.shared.drawsWithMetal {
                    frames = FrameClock.shared.presents(from: start, to: until).map { host.vsync(after: $0) }
                    frames = Array(Set(frames)).sorted()
                } else {
                    frames = host.ticks.filter { $0 >= start && $0 <= until }
                }
                let intervals = zip(frames.dropFirst(), frames).map { ($0 - $1) * 1000 }.filter { $0 < 500 }
                host.results["scroll.intervals", default: []] += intervals
                host.results["refresh"] = [host.period * 1000]
                host.publish()
            }
        }
    }

    @objc private func dragFrame(_ link: CADisplayLink) {
        drag?.timestamps.append(link.timestamp)
    }

    private func endDrag() {
        guard let drag else { return }
        self.drag = nil
        drag.link.invalidate()
        let intervals = zip(drag.timestamps.dropFirst(), drag.timestamps).map { ($0 - $1) * 1000 }
        guard !intervals.isEmpty else { return }
        let frames = Double(intervals.count)
        results["dragFrame", default: []] += intervals
        results["dragFrameNominal", default: []].append(drag.link.duration * 1000)
        results["dragMainCPU", default: []].append((Self.threadCPU() - drag.mainCPU) * 1000 / frames)
        results["dragProcessCPU", default: []].append((Self.processCPU() - drag.processCPU) * 1000 / frames)
        for (name, value) in counters?() ?? [:] {
            results["drag.\(name)", default: []].append((value - (drag.counters[name] ?? 0)) / frames)
        }
        publish()
    }

    // MARK: CPU time

    /// The CPU time of the thread this runs on (the main thread, from
    /// `sendEvent`), in seconds.
    private nonisolated static func threadCPU() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        // The thread's port without a new reference to it (mach_thread_self
        // would add one).
        let thread = pthread_mach_thread_np(pthread_self())
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return 0 }
        return Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1_000_000
            + Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1_000_000
    }

    /// The CPU time of the whole process, every thread (and those that
    /// ended), in seconds, to the microsecond.
    private nonisolated static func processCPU() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
    }

    // MARK: The app's calls

    /// The app's first content is up: startup is timed from the process's
    /// start to the next display frame.
    @objc public func contentReady() {
        guard !ready else { return }
        let link = CADisplayLink(target: self, selector: #selector(firstFrame(_:)))
        links.append(link)
        link.add(to: .main, forMode: .common)
    }

    @objc private func firstFrame(_ link: CADisplayLink) {
        link.invalidate()
        links.removeAll { $0 === link }
        ready = true
        if let started = Self.processStart() {
            results["startup", default: []].append((Date().timeIntervalSince1970 - started) * 1000)
        }
        attachLabel()
        detectMetal()
        publish()
        log.info("ready")
    }

    /// Whether the app draws with Metal (Flutter's view, Compose
    /// Multiplatform's): a layer covering half the window or more that vends
    /// drawables, as its first content is up. Its frames are then the
    /// drawables it presents, not Core Animation's commits: a CAMetalLayer's
    /// drawables' presents, or, for a layer of the framework's own that
    /// presents IOSurfaces as its contents (Compose Multiplatform's
    /// CMPMetalLayer, Flutter's FlutterMetalLayer), its contents being set.
    private func detectMetal() {
        guard let window = label.window else { return }
        let area = window.bounds.width * window.bounds.height
        func drawing(_ layer: CALayer, depth: Int) -> CALayer? {
            if layer.responds(to: #selector(CAMetalLayer.nextDrawable)), layer.bounds.width * layer.bounds.height >= area / 2 {
                return layer
            }
            guard depth < 10 else { return nil }
            return (layer.sublayers ?? []).lazy.compactMap { drawing($0, depth: depth + 1) }.first
        }
        let layer = drawing(window.layer, depth: 0)
        if let layer, !(layer is CAMetalLayer) { FrameClock.wrapContents(of: type(of: layer)) }
        FrameClock.shared.drawsWithMetal = layer != nil
        results["metalClock"] = [layer == nil ? 0 : 1]
        let how = layer.map { "\(type(of: $0))'s frames presented" } ?? "Core Animation commits"
        log.info("frames: \(how, privacy: .public)")
    }

    /// When this process started, in seconds since 1970 (the kernel's record).
    private static func processStart() -> TimeInterval? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000
    }

    /// A span that starts in the app's own code (search: the query reached
    /// it): its interaction starts here too, latency and work alike, however
    /// its input came (typing comes through the keyboard, not as touches).
    @objc public func begin(_ kind: String) {
        let now = CACurrentMediaTime()
        begun[kind] = now
        current = Interaction(start: now, cpu: Self.processCPU(), input: now)
    }

    /// What the interaction asked for is ready: its latency and work are
    /// recorded once its frame is out and its windows have passed. Without
    /// an interaction, nothing is recorded (a screen appearing at launch).
    @objc public func changed(_ kind: String) {
        let report = CACurrentMediaTime()
        guard let interaction = current, report - interaction.start < Self.stale else { return }
        current = nil
        let input = begun.removeValue(forKey: kind) ?? interaction.input
        let id = nextPending
        nextPending += 1
        pending[id] = Pending(kind: kind, input: input, report: report, interaction: interaction)
        // The readings, off the main thread, at fixed times after the report.
        let queue = DispatchQueue.global(qos: .userInitiated)
        let reported = DispatchTime.now()
        queue.asyncAfter(deadline: reported + Self.settle) {
            let end = (time: CACurrentMediaTime(), cpu: BenchHost.processCPU())
            queue.asyncAfter(deadline: reported + Self.idleFrom) {
                let idleStart = (time: CACurrentMediaTime(), cpu: BenchHost.processCPU())
                queue.asyncAfter(deadline: reported + Self.idleTo) {
                    let idleEnd = (time: CACurrentMediaTime(), cpu: BenchHost.processCPU())
                    let idleRate = idleEnd.time > idleStart.time ? (idleEnd.cpu - idleStart.cpu) / (idleEnd.time - idleStart.time) : 0
                    Task { @MainActor in
                        BenchHost.shared.finish(id, end: end, idleRate: idleRate)
                    }
                }
            }
        }
    }

    private func finish(_ id: Int, end: (time: CFTimeInterval, cpu: Double), idleRate: Double) {
        guard let done = pending.removeValue(forKey: id) else { return }
        let kind = done.kind
        let window = end.time - done.interaction.start
        let work = (end.cpu - done.interaction.cpu - idleRate * window) * 1000
        results["\(kind).work", default: []].append(work)
        results["\(kind).idle", default: []].append(idleRate * 1000)
        if let presented = done.presented {
            let latency = (presented - done.input) * 1000
            results["\(kind).latency", default: []].append(latency)
            log.info("\(kind, privacy: .public) latency \(latency, privacy: .public) work \(work, privacy: .public)")
        } else {
            results["\(kind).missed", default: []].append(1)
            log.info("\(kind, privacy: .public) no frame after the report; work \(work, privacy: .public)")
        }
        counts[kind, default: 0] += 1
        results["refresh"] = [period * 1000]
        publish()
    }

    // MARK: The results label

    private func attachLabel() {
        guard label.superview == nil else { return }
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first
        window?.addSubview(label)
    }

    private func publish() {
        var object: [String: Any] = ["ready": ready]
        for (kind, values) in results { object[kind] = values }
        for (kind, count) in counts { object["count.\(kind)"] = count }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        label.accessibilityValue = String(decoding: data, as: UTF8.self)
        label.superview?.bringSubviewToFront(label)
    }

    private static var swapped = false

    private static func swapSendEvent() {
        guard !swapped,
              let original = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.sendEvent(_:))),
              let replacement = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.bench_sendEvent(_:)))
        else { return }
        method_exchangeImplementations(original, replacement)
        swapped = true
    }
}

extension UIWindow {
    @objc fileprivate func bench_sendEvent(_ event: UIEvent) {
        if event.type == .touches, let touches = event.allTouches {
            if let touch = touches.first(where: { $0.phase == .began }), touches.count == 1 {
                let point = touch.location(in: nil)
                MainActor.assumeIsolated { BenchHost.shared.touchesBegan(at: point) }
            }
            if touches.allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }), let touch = touches.first {
                let point = touch.location(in: nil)
                let timestamp = touch.timestamp
                MainActor.assumeIsolated { BenchHost.shared.touchesEnded(at: point, timestamp: timestamp) }
            }
        }
        bench_sendEvent(event)  // swapped: Apple's sendEvent
    }
}

/// Metal's frames: whether the app draws with a CAMetalLayer (BenchHost
/// decides, from its layers), and when its drawables were presented (from whichever thread presents them: Flutter's
/// raster thread, a command buffer's scheduling). CAMetalLayer's
/// nextDrawable is swapped to notice the first drawable, whose class's
/// present methods are then wrapped (a command buffer's presentDrawable:
/// calls the drawable's present once it is scheduled).
final class FrameClock: @unchecked Sendable {
    static let shared = FrameClock()

    private let lock = NSLock()
    private var metal = false
    private var presentTimes: [CFTimeInterval] = []
    private var swappedPresent = false
    private var swappedNextDrawable = false

    var drawsWithMetal: Bool {
        get { locked { metal } }
        set { locked { metal = newValue } }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func swapNextDrawable() {
        let swap = locked { () -> Bool in
            defer { swappedNextDrawable = true }
            return !swappedNextDrawable
        }
        guard swap,
              let original = class_getInstanceMethod(CAMetalLayer.self, #selector(CAMetalLayer.nextDrawable)),
              let replacement = class_getInstanceMethod(CAMetalLayer.self, #selector(CAMetalLayer.bench_nextDrawable))
        else { return }
        method_exchangeImplementations(original, replacement)
    }

    /// A drawable vended: its class's presents are wrapped (once).
    func vended(_ drawable: AnyObject) {
        let wrap = locked { () -> Bool in
            defer { swappedPresent = true }
            return !swappedPresent
        }
        if wrap { Self.wrapPresents(of: type(of: drawable)) }
    }

    func presented() {
        let now = CACurrentMediaTime()
        locked {
            presentTimes.append(now)
            if presentTimes.count > 600 { presentTimes.removeFirst(presentTimes.count - 600) }
        }
    }

    func firstPresent(after time: CFTimeInterval) -> CFTimeInterval? {
        locked { presentTimes.first { $0 > time } }
    }

    func presents(from start: CFTimeInterval, to end: CFTimeInterval) -> [CFTimeInterval] {
        locked { presentTimes.filter { $0 >= start && $0 <= end } }
    }

    /// A layer class of a framework's own that presents its frames by
    /// setting its contents (an IOSurface): each set counts as a present.
    /// The setter is wrapped on that class alone (added to it where it
    /// inherits CALayer's).
    static func wrapContents(of layerClass: AnyClass) {
        typealias SetContents = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        let selector = #selector(setter: CALayer.contents)
        guard let inherited = class_getMethodImplementation(layerClass, selector),
              let method = class_getInstanceMethod(layerClass, selector) else { return }
        let original = unsafeBitCast(inherited, to: SetContents.self)
        let block: @convention(block) (AnyObject, AnyObject?) -> Void = { layer, contents in
            FrameClock.shared.presented()
            original(layer, selector, contents)
        }
        let wrapper = imp_implementationWithBlock(block)
        if !class_addMethod(layerClass, selector, wrapper, method_getTypeEncoding(method)) {
            method_setImplementation(method, wrapper)
        }
    }

    private static func wrapPresents(of drawableClass: AnyClass) {
        typealias Present = @convention(c) (AnyObject, Selector) -> Void
        typealias PresentWith = @convention(c) (AnyObject, Selector, Double) -> Void
        let present = NSSelectorFromString("present")
        if let method = class_getInstanceMethod(drawableClass, present) {
            let original = unsafeBitCast(method_getImplementation(method), to: Present.self)
            let block: @convention(block) (AnyObject) -> Void = { drawable in
                FrameClock.shared.presented()
                original(drawable, present)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }
        for name in ["presentAtTime:", "presentAfterMinimumDuration:"] {
            let selector = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(drawableClass, selector) else { continue }
            let original = unsafeBitCast(method_getImplementation(method), to: PresentWith.self)
            let block: @convention(block) (AnyObject, Double) -> Void = { drawable, value in
                FrameClock.shared.presented()
                original(drawable, selector, value)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }
    }
}

extension CAMetalLayer {
    @objc fileprivate func bench_nextDrawable() -> CAMetalDrawable? {
        let drawable = bench_nextDrawable()  // swapped: Apple's nextDrawable
        if let drawable { FrameClock.shared.vended(drawable) }
        return drawable
    }
}
