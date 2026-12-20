// What the runner measures, and which apps it measures.

import Foundation

enum Platform: String, CaseIterable, Codable {
    case android, ios
}

enum AppName: String, CaseIterable, Codable {
    case tapCounter = "tap_counter"
    case contacts

    /// The part of each app's package name and bundle id.
    var idPart: String { self == .tapCounter ? "tapcounter" : "contacts" }
}

enum Framework: String, CaseIterable, Codable {
    case isomer
    case metalRenderer = "metal_renderer"
    case directMetal = "direct_metal"
    case reactNative = "react_native"
    case valdi
    case flutter
    case kotlinMultiplatform = "kotlin_multiplatform"

    var idPart: String { rawValue.replacingOccurrences(of: "_", with: "") }

    func supports(_ app: AppName, on platform: Platform) -> Bool {
        switch self {
        case .metalRenderer: app == .tapCounter
        case .directMetal: platform == .ios && app == .tapCounter
        default: true
        }
    }

    var title: String {
        switch self {
        case .isomer: "Isomer"
        case .metalRenderer: "MetalRenderer"
        case .directMetal: "Hand-written Metal"
        case .reactNative: "React Native"
        case .valdi: "Valdi"
        case .flutter: "Flutter"
        case .kotlinMultiplatform: "Kotlin Multiplatform"
        }
    }
}

/// One app of one framework: its package name (Android) and bundle id (iOS).
struct Subject: Hashable {
    let app: AppName
    let framework: Framework

    /// Android's package name.
    var identifier: String { "dev.isomer.bench.\(app.idPart).\(framework.idPart)" }
    /// iOS's bundle id, under the team's com.LoganShire.Isomer.Benchmarks.*
    /// development profile.
    var bundleID: String { "com.LoganShire.Isomer.Benchmarks.\(app.idPart).\(framework.idPart)" }
    var label: String { "\(framework.title) \(app.rawValue)" }
}

/// The interactions timed from an input to the screen: each has a latency
/// and a work.
enum Interaction: String, CaseIterable, Codable {
    case tap, open, back, search

    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// From the input (search: the query reaching the app's code) to the
    /// first frame presented after the app reported the change, in ms.
    var latency: WritableKeyPath<Measurement, [Double]?> {
        switch self {
        case .tap: \.tapLatencyMs
        case .open: \.openLatencyMs
        case .back: \.backLatencyMs
        case .search: \.searchLatencyMs
        }
    }

    /// The process's CPU time over all threads from the input to 500 ms
    /// after the report, less the quiet rate over the same window, in ms.
    var work: WritableKeyPath<Measurement, [Double]?> {
        switch self {
        case .tap: \.tapWorkMs
        case .open: \.openWorkMs
        case .back: \.backWorkMs
        case .search: \.searchWorkMs
        }
    }

    /// The quiet window's CPU rate each work was corrected by, in ms a second.
    var idle: WritableKeyPath<Measurement, [Double]?> {
        switch self {
        case .tap: \.tapIdleMsPerS
        case .open: \.openIdleMsPerS
        case .back: \.backIdleMsPerS
        case .search: \.searchIdleMsPerS
        }
    }

    /// The frame-aligned time of results measured before latency and work
    /// (the input to the first frame callback after the report).
    var legacy: KeyPath<Measurement, [Double]?> {
        switch self {
        case .tap: \.tapMs
        case .open: \.openMs
        case .back: \.backMs
        case .search: \.searchMs
        }
    }

    /// The harness's name for it, in its results.
    var key: String { rawValue }
}

/// What one subject measured on one platform: every run's value, so that the
/// report can give medians with their confidence intervals.
struct Measurement: Codable {
    var sizeBytes: Int?
    /// The same file gzip -9'd: what a download carries, whether or not the
    /// package stores its native libraries compressed (Android's
    /// uncompressed .so files make APKs differ more on disk than on the wire).
    var downloadBytes: Int?
    var startupMs: [Double] = []
    /// Counter screenshots' width and height in points, then image scale.
    var counterViewport: [Double]?
    var tapLatencyMs: [Double]?
    var tapWorkMs: [Double]?
    var tapIdleMsPerS: [Double]?
    var openLatencyMs: [Double]?
    var openWorkMs: [Double]?
    var openIdleMsPerS: [Double]?
    var backLatencyMs: [Double]?
    var backWorkMs: [Double]?
    var backIdleMsPerS: [Double]?
    var searchLatencyMs: [Double]?
    var searchWorkMs: [Double]?
    var searchIdleMsPerS: [Double]?
    /// The phone's refresh period, in ms (a latency in frames is latency /
    /// refreshMs).
    var refreshMs: Double?
    /// Share of the frames presented during the flings that took longer
    /// than 1.5 refresh intervals (Android: SurfaceFlinger's; iOS: the bench
    /// host's display frames).
    var scrollJank: Double?
    var scrollFrames: Int?
    /// Older results' frame-aligned times (the input to the first frame
    /// callback after the report), read but no longer measured.
    var tapMs: [Double]?
    var openMs: [Double]?
    var backMs: [Double]?
    var searchMs: [Double]?
    /// Text the report shows in place of a column's value (its header:
    /// "Size", "Tap", "Scroll"…), for what a run couldn't measure.
    var notes: [String: String]?

    /// Whether any interaction has a latency or work (else, older results).
    var hasInteractions: Bool {
        Interaction.allCases.contains { !(self[keyPath: $0.latency] ?? []).isEmpty || !(self[keyPath: $0.work] ?? []).isEmpty }
    }

    /// Another run's values appended to this one's (rounds of a comparison).
    mutating func append(_ other: Measurement) {
        startupMs += other.startupMs
        counterViewport = counterViewport ?? other.counterViewport
        for interaction in Interaction.allCases {
            for path in [interaction.latency, interaction.work, interaction.idle] {
                if let values = other[keyPath: path] { self[keyPath: path] = (self[keyPath: path] ?? []) + values }
            }
        }
        refreshMs = refreshMs ?? other.refreshMs
    }
}

/// One subject against another, measured in alternating rounds (A B A B …)
/// so that whatever drifts over the run (the phone's temperature, what else
/// it does) falls on both alike. A against itself (A/A) gives each metric's
/// noise floor: the smallest difference the method can tell from none.
struct Comparison: Codable {
    var app: AppName
    var a: Framework
    var b: Framework
    var date: String
    var rounds: Int
    /// Each side's runs, pooled over the rounds.
    var aRuns: Measurement
    var bRuns: Measurement

    var isNoiseFloor: Bool { a == b }
}

struct Results: Codable {
    var platform: Platform
    var device: String
    var date: String
    var measurements: [String: Measurement]
    var comparisons: [Comparison]?
    /// Lines the report prints below the platform's tables.
    var notes: [String]?
}

// MARK: Statistics

func median(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    let middle = sorted.count / 2
    return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
}

func percentile(_ values: [Double], _ p: Double) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
}

/// The interquartile range (the 75th percentile less the 25th, linearly
/// interpolated): how widely single runs spread, as against how well the
/// median is known.
func interquartileRange(_ values: [Double]) -> Double? {
    guard values.count >= 2 else { return nil }
    let sorted = values.sorted()
    func quantile(_ p: Double) -> Double {
        let position = Double(sorted.count - 1) * p
        let lower = Int(position.rounded(.down)), upper = Int(position.rounded(.up))
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
    }
    return quantile(0.75) - quantile(0.25)
}

/// A fixed-seed generator (SplitMix64), so the same runs give the same
/// intervals every time the report is written.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A median with its percentile-bootstrap confidence interval: the runs
/// resampled with replacement `resamples` times, the interval the middle
/// `confidence` of the resamples' medians span.
struct Estimate {
    var median: Double
    var low: Double
    var high: Double
    var interquartileRange: Double?
    var count: Int
}

func bootstrapMedian(_ values: [Double], confidence: Double = 0.95, resamples: Int = 10_000, seed: UInt64 = 0x15_0AE5) -> Estimate? {
    guard let middle = median(values) else { return nil }
    guard values.count >= 2 else { return Estimate(median: middle, low: middle, high: middle, interquartileRange: nil, count: values.count) }
    var generator = SeededGenerator(seed: seed)
    let medians = (0..<resamples).map { _ in median(resample(values, &generator))! }
    let tail = (1 - confidence) / 2
    return Estimate(median: middle, low: quantileOf(medians, tail), high: quantileOf(medians, 1 - tail),
                    interquartileRange: interquartileRange(values), count: values.count)
}

/// B's median less A's, with the percentile-bootstrap confidence interval
/// of that difference (each side resampled on its own). An interval that
/// doesn't contain 0 is a difference the runs show at that confidence.
func bootstrapDifference(_ a: [Double], _ b: [Double], confidence: Double = 0.95, resamples: Int = 10_000, seed: UInt64 = 0xD1FF) -> Estimate? {
    guard let medianA = median(a), let medianB = median(b), a.count >= 2, b.count >= 2 else { return nil }
    var generator = SeededGenerator(seed: seed)
    let differences = (0..<resamples).map { _ in median(resample(b, &generator))! - median(resample(a, &generator))! }
    let tail = (1 - confidence) / 2
    return Estimate(median: medianB - medianA, low: quantileOf(differences, tail), high: quantileOf(differences, 1 - tail),
                    interquartileRange: nil, count: min(a.count, b.count))
}

private func resample(_ values: [Double], _ generator: inout SeededGenerator) -> [Double] {
    (0..<values.count).map { _ in values[Int(generator.next() % UInt64(values.count))] }
}

/// The `p` quantile, linearly interpolated.
private func quantileOf(_ values: [Double], _ p: Double) -> Double {
    let sorted = values.sorted()
    let position = Double(sorted.count - 1) * p
    let lower = Int(position.rounded(.down)), upper = Int(position.rounded(.up))
    return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
}
