// The benchmark's native bench host on iOS, the same file in every
// framework's app (benchmarks/README.md, "What is measured, and how"). It
// notes when a touch ends (UIWindow.sendEvent, swapped once for every
// window, before any framework sees the event), and, when the app reports
// the change that touch asked for, times it to the next display frame
// (a one-shot CADisplayLink). The framework only calls `changed(_:)` (and
// `begin(_:)` where the span starts in its own code, as search's does), and
// `contentReady()` once its first content is up.
//
// Drags (`installForDrags`, the drag repro's apps): each touch from down to
// up is a drag, recorded as its display frames' intervals (a CADisplayLink
// on the main run loop, which a busy main thread delays) and the CPU time
// the main thread and the whole process spent over it, per frame.
//
// Results are kept per kind, in milliseconds, in an invisible label on the
// key window (accessibility identifier "bench-results", its value JSON:
// `{"ready":true,"tap":[12.1,…],…}`), which the XCUITest harness reads, and
// logged (subsystem "dev.isomer.bench").

import ObjectiveC
import QuartzCore
import UIKit
import os

@objc(BenchHost)
@MainActor
public final class BenchHost: NSObject {
    @objc public static let shared = BenchHost()

    fileprivate static var lastInput: CFTimeInterval = 0
    private var begun: [String: CFTimeInterval] = [:]
    private var results: [String: [Double]] = [:]
    private var ready = false
    private let label = UILabel(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    private let log = Logger(subsystem: "dev.isomer.bench", category: "bench")
    private var links: [CADisplayLink: (CFTimeInterval, String)] = [:]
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

    /// Watches every window's touches; call once, as the app starts.
    @objc public func install() {
        Self.swapSendEvent()
        label.accessibilityIdentifier = "bench-results"
        label.isAccessibilityElement = true
        label.alpha = 0.011
        publish()
    }

    /// The drag repro's apps: installed, recording drags, and the results
    /// label up at the first frame (no call from the app's own code needed).
    @objc public func installForDrags() {
        install()
        recordingDrags = true
        contentReady()
    }

    fileprivate func touchesBegan() {
        guard recordingDrags, drag == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(dragFrame(_:)))
        drag = Drag(link: link, mainCPU: Self.threadCPU(), processCPU: Self.processCPU(), counters: counters?() ?? [:])
        link.add(to: .main, forMode: .common)
    }

    @objc private func dragFrame(_ link: CADisplayLink) {
        drag?.timestamps.append(link.timestamp)
    }

    fileprivate func touchesEnded() {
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

    /// The CPU time of the thread this runs on (the main thread, from
    /// `sendEvent`), in seconds.
    private static func threadCPU() -> Double {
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

    /// The CPU time of the whole process, every thread, in seconds.
    private static func processCPU() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
    }

    /// The app's first content is up: startup is timed from the process's
    /// start to the next display frame.
    @objc public func contentReady() {
        guard !ready else { return }
        let link = CADisplayLink(target: self, selector: #selector(firstFrame(_:)))
        link.add(to: .main, forMode: .common)
    }

    @objc private func firstFrame(_ link: CADisplayLink) {
        link.invalidate()
        ready = true
        if let started = Self.processStart() {
            results["startup", default: []].append((Date().timeIntervalSince1970 - started) * 1000)
        }
        attachLabel()
        publish()
        log.info("ready")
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

    /// A span that starts in the app's own code (search: the query reached it).
    @objc public func begin(_ kind: String) {
        begun[kind] = CACurrentMediaTime()
    }

    /// What the last touch (or `begin`) asked for is ready: timed to the next
    /// display frame. Without either, nothing is recorded.
    @objc public func changed(_ kind: String) {
        let start: CFTimeInterval
        if let begun = begun.removeValue(forKey: kind) {
            start = begun
        } else if Self.lastInput != 0 {
            start = Self.lastInput
            Self.lastInput = 0
        } else {
            return
        }
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        links[link] = (start, kind)
        link.add(to: .main, forMode: .common)
    }

    @objc private func frame(_ link: CADisplayLink) {
        link.invalidate()
        guard let (start, kind) = links.removeValue(forKey: link) else { return }
        let milliseconds = (CACurrentMediaTime() - start) * 1000
        results[kind, default: []].append(milliseconds)
        log.info("\(kind, privacy: .public) \(milliseconds, privacy: .public)")
        publish()
    }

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
            if touches.contains(where: { $0.phase == .ended }) {
                MainActor.assumeIsolated { BenchHost.lastInput = CACurrentMediaTime() }
            }
            if touches.contains(where: { $0.phase == .began }) {
                MainActor.assumeIsolated { BenchHost.shared.touchesBegan() }
            }
            if touches.allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) {
                MainActor.assumeIsolated { BenchHost.shared.touchesEnded() }
            }
        }
        bench_sendEvent(event)  // swapped: Apple's sendEvent
    }
}
