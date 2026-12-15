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
    case reactNative = "react_native"
    case valdi
    case flutter
    case kotlinMultiplatform = "kotlin_multiplatform"

    var idPart: String { rawValue.replacingOccurrences(of: "_", with: "") }

    var title: String {
        switch self {
        case .isomer: "Isomer"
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

/// Medians and the spread of what one subject measured on one platform.
struct Measurement: Codable {
    var sizeBytes: Int?
    /// The same file gzip -9'd: what a download carries, whether or not the
    /// package stores its native libraries compressed (Android's
    /// uncompressed .so files make APKs differ more on disk than on the wire).
    var downloadBytes: Int?
    var startupMs: [Double] = []
    var tapMs: [Double] = []
    var openMs: [Double] = []
    var backMs: [Double] = []
    var searchMs: [Double] = []
    /// Share of presented frames during the flings that took longer than
    /// one refresh interval (Android), or the hitch time ratio (iOS, ms/s).
    var scrollJank: Double?
    var scrollFrames: Int?
}

struct Results: Codable {
    var platform: Platform
    var device: String
    var date: String
    var measurements: [String: Measurement]
}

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
