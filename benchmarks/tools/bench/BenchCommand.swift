// The cross-framework benchmark's runner (benchmarks/README.md).
//
//   bazel run //tools/bench -- --platform android --app all --framework all [--serial <adb serial>]
//   bazel run //tools/bench -- --platform ios --ios-unsigned-out <dir>          # (a Mac) the iPhone's builds, for CI to sign
//   bazel run //tools/bench -- --platform ios --ios-signed <dir> --iphone <name>  # CI's signed builds measured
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
    @Option(help: "Build the iPhone's apps and the tests' bundle unsigned into this folder, for CI's bench-sign job to sign (on a Mac), and stop.") var iosUnsignedOut: String?
    @Option(help: "CI's signed iPhone builds (bench-sign's artifact): measured on the iPhone in place of building.") var iosSigned: String?
    @Option(help: "Where the iPhone's results are (<stem>-results.xcresult.zip), when another drove the phone.") var iosResults: String?
    @Flag(help: "Only build and measure the apps' sizes.") var sizeOnly = false
    @Flag(help: "Only write the README's table from results/.") var report = false

    func run() throws {
        useBazeliskForBazel()
        let root = ProcessInfo.processInfo.environment["BUILD_WORKSPACE_DIRECTORY"] ?? FileManager.default.currentDirectoryPath
        if report {
            try Report(root: root).write()
            return
        }
        guard let platform = Platform(rawValue: platform) else { throw ValidationError("--platform: android or ios") }
        let apps = app == "all" ? AppName.allCases : [try parse(AppName.self, app, "--app")]
        let frameworks = framework == "all" ? Framework.allCases : [try parse(Framework.self, framework, "--framework")]
        let builder = Builder(root: root)
        if platform == .ios, let out = iosUnsignedOut {
            try unsignedIPhoneBuilds(apps: apps, frameworks: frameworks, builder: builder, root: root, out: out)
            return
        }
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
                    // The iPhone's builds are CI's, signed (bench-sign).
                    let artifact = platform == .ios
                        ? try IOSBench.signedBuild(in: try signedFolder(), bundleID: subject.identifier)
                        : try builder.build(subject, for: platform)
                    measurement.sizeBytes = fileSize(artifact)
                    measurement.downloadBytes = compressedSize(artifact)
                    log("\(subject.label): \(measurement.sizeBytes ?? 0) bytes, \(measurement.downloadBytes ?? 0) gzipped")
                    if !sizeOnly {
                        switch platform {
                        case .android:
                            let bench = AndroidBench(adb: Adb(serial: serial), subject: subject, harness: try harnessAPK(builder))
                            results.device = bench.adb.model
                            try bench.install(artifact)
                            try bench.measure(&measurement)
                        case .ios:
                            let bench = IOSBench(root: root, subject: subject, signed: try signedFolder())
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

    private func signedFolder() throws -> String {
        guard let iosSigned else { throw ValidationError("--ios-signed: CI's signed iPhone builds (its bench-sign job's artifact)") }
        return iosSigned
    }

    /// Every app's unsigned .ipa (<stem>.ipa) and the tests' bundle into `out`.
    private func unsignedIPhoneBuilds(apps: [AppName], frameworks: [Framework], builder: Builder, root: String, out: String) throws {
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        try Builder.prepareMac()
        for app in apps {
            for framework in frameworks {
                let subject = Subject(app: app, framework: framework)
                let built = try builder.build(subject, for: .ios)
                let destination = "\(out)/bench-\(framework.idPart)-\(app.idPart).ipa"
                try? FileManager.default.removeItem(atPath: destination)
                try FileManager.default.copyItem(atPath: built, toPath: destination)
                // Bazel's outputs are read-only; the copy is the job's to sign and clean up.
                try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination)
                log("\(subject.label): \(destination)")
            }
        }
        try IOSBench.unsignedTests(root: root, out: out)
    }

    /// The Android harness, built once.
    private func harnessAPK(_ builder: Builder) throws -> String {
        try builder.bazelOutput("//harness/android_bench:android_bench", flags: [], suffix: ".apk")
    }

    private func parse<T: RawRepresentable>(_ type: T.Type, _ value: String, _ option: String) throws -> T where T.RawValue == String {
        guard let parsed = T(rawValue: value) else { throw ValidationError("\(option): \(value) is not one") }
        return parsed
    }
}
