// The cross-framework benchmark's runner (benchmarks/README.md).
//
//   bazel run //tools/bench -- --platform android --app all --framework all [--serial <adb serial>]
//   bazel run //tools/bench -- --platform ios --app contacts --framework flutter --udid <udid>
//   bazel run //tools/bench -- --report     # the README's table from results/

import ArgumentParser
import Foundation

@main
struct BenchCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bench",
        abstract: "Builds each framework's apps, measures them on a phone, and writes the results.")

    @Option(help: "android or ios.") var platform: String = "android"
    @Option(help: "tap_counter, contacts or all.") var app: String = "all"
    @Option(help: "isomer, react_native, valdi, flutter or all.") var framework: String = "all"
    @Option(help: "The Android phone's adb serial (the one attached when omitted).") var serial: String?
    @Option(help: "The iPhone's UDID.") var udid: String?
    @Flag(help: "Only build and measure the apps' sizes.") var sizeOnly = false
    @Flag(help: "Only write the README's table from results/.") var report = false

    func run() throws {
        let root = ProcessInfo.processInfo.environment["BUILD_WORKSPACE_DIRECTORY"] ?? FileManager.default.currentDirectoryPath
        if report {
            try Report(root: root).write()
            return
        }
        guard let platform = Platform(rawValue: platform) else { throw ValidationError("--platform: android or ios") }
        let apps = app == "all" ? AppName.allCases : [try parse(AppName.self, app, "--app")]
        let frameworks = framework == "all" ? Framework.allCases : [try parse(Framework.self, framework, "--framework")]
        let builder = Builder(root: root)
        var results = (try? Report(root: root).load(platform)) ?? Results(platform: platform, device: "", date: "", measurements: [:])
        results.date = ISO8601DateFormatter().string(from: Date())

        for app in apps {
            for framework in frameworks {
                let subject = Subject(app: app, framework: framework)
                var measurement = Measurement()
                do {
                    let artifact = try builder.build(subject, for: platform)
                    measurement.sizeBytes = fileSize(artifact)
                    log("\(subject.label): \(measurement.sizeBytes ?? 0) bytes")
                    if !sizeOnly {
                        switch platform {
                        case .android:
                            let bench = AndroidBench(adb: Adb(serial: serial), subject: subject)
                            results.device = bench.adb.model
                            try bench.install(artifact)
                            measurement.startupMs = try bench.startups(10)
                            switch app {
                            case .tapCounter:
                                measurement.tapMs = try bench.taps()
                            case .contacts:
                                let navigation = try bench.navigation()
                                measurement.openMs = navigation.open
                                measurement.backMs = navigation.back
                                measurement.searchMs = try bench.searches()
                                let scroll = try bench.scrolling()
                                measurement.scrollJank = scroll.jank
                                measurement.scrollFrames = scroll.frames
                            }
                        case .ios:
                            guard let udid else { throw ValidationError("--udid: the iPhone's") }
                            let bench = IOSBench(root: root, udid: udid, subject: subject)
                            results.device = "iPhone \(udid.prefix(8))"
                            try bench.install(artifact)
                            try bench.measure(&measurement)
                        }
                    }
                } catch {
                    log("\(subject.label) on \(platform.rawValue) failed: \(error)")
                }
                results.measurements[subject.label] = measurement
                try Report(root: root).save(results)
            }
        }
        try Report(root: root).write()
    }

    private func parse<T: RawRepresentable>(_ type: T.Type, _ value: String, _ option: String) throws -> T where T.RawValue == String {
        guard let parsed = T(rawValue: value) else { throw ValidationError("\(option): \(value) is not one") }
        return parsed
    }
}
