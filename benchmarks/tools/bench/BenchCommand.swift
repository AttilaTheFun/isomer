// The cross-framework benchmark's runner (benchmarks/README.md).
//
//   bazel run //tools/bench -- --platform android --app all --framework all [--serial <adb serial>]
//   bazel run //tools/bench -- --platform ios --app contacts --framework flutter --iphone <name> --team <team id>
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
    @Option(help: "isomer, react_native, valdi, flutter, kotlin_multiplatform or all.") var framework: String = "all"
    @Option(help: "The Android phone's adb serial (the one attached when omitted).") var serial: String?
    @Option(help: "The iPhone Nimbus lends, by its name in Device Utility (`nimbus status` lists device/<name>).") var iphone: String?
    @Option(help: "The team that signs the iPhone's test bundle.") var team: String?
    @Option(help: "Where the iPhone's results are (<stem>-results.xcresult.zip), when another drove the phone.") var iosResults: String?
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
        // The iPhone, leased once for every app (through `sw`, where one is
        // configured; otherwise each app's steps are printed).
        let phone = platform == .ios && !sizeOnly ? iphone.flatMap { LeasedIPhone(name: $0) } : nil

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
                            let bench = AndroidBench(adb: Adb(serial: serial), subject: subject, harness: try harnessAPK(builder))
                            results.device = bench.adb.model
                            try bench.install(artifact)
                            try bench.measure(&measurement)
                        case .ios:
                            guard let team else { throw ValidationError("--team: the team that signs the tests for the iPhone") }
                            let bench = IOSBench(root: root, subject: subject, team: team)
                            results.device = iphone.map { "iPhone (\($0))" } ?? "iPhone"
                            try bench.measure(ipa: artifact, on: phone, resultsDirectory: iosResults, &measurement)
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

    /// The Android harness, built once. Not desugared: it runs on Android 9
    /// and later (its minSdk), which run Java 8's bytecode themselves, and
    /// rules_android's desugaring asks for an 8 GB heap.
    private func harnessAPK(_ builder: Builder) throws -> String {
        try builder.bazelOutput("//harness/android_bench:android_bench", flags: ["--nodesugar_for_android"], suffix: ".apk")
    }

    private func parse<T: RawRepresentable>(_ type: T.Type, _ value: String, _ option: String) throws -> T where T.RawValue == String {
        guard let parsed = T(rawValue: value) else { throw ValidationError("\(option): \(value) is not one") }
        return parsed
    }
}
