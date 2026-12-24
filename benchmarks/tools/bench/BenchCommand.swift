// The cross-framework benchmark's runner (benchmarks/README.md).
//
//   bazel run //tools/bench -- --platform android --app all --framework all [--serial <adb serial>]
//   bazel run //tools/bench -- --platform ios --ios-unsigned-out <dir>          # (a Mac) the iPhone's builds, for CI to sign
//   bazel run //tools/bench -- --platform ios --ios-signed <dir> --iphone <name>  # CI's signed builds measured
//   bazel run //tools/bench -- --platform android --app contacts --compare isomer,kotlin_multiplatform --rounds 4
//                                                # one against another, interleaved (isomer,isomer: the noise floor;
//                                                # the iPhone's with --ios-signed, then --ios-results)
//   bazel run //tools/bench -- --report     # the README's table from results/
//   bazel run //tools/bench -- --device-tests-unsigned-out <dir>               # (a Mac) the lab iPhone's picture tests, for CI to sign
//   bazel run //tools/bench -- --ios-signed <dir> --device-tests-zip <zip>      # them zipped for nimbus__xctest (DeviceTests.swift)

import ArgumentParser
import Foundation

@main
struct BenchCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bench",
        abstract: "Builds each framework's apps, measures them on a phone, and writes the results.")

    @Option(help: "android or ios.") var platform: String = "android"
    @Option(help: "tap_counter, contacts or all.") var app: String = "all"
    @Option(help: "isomer, react_native, valdi, flutter, kotlin_multiplatform, metal_renderer, direct_metal or all. MetalRenderer supports the tap counter on either platform. Direct Metal requires iOS.") var framework: String = "all"
    @Option(help: "The Android phone's adb serial (the one attached when omitted).") var serial: String?
    @Option(help: "The iPhone Nimbus lends, by its name in Device Utility (`nimbus status` lists device/<name>).") var iphone: String?
    @Option(help: "Build the iPhone's apps and the tests' bundle unsigned into this folder, for CI's bench-sign job to sign (on a Mac), and stop.") var iosUnsignedOut: String?
    @Option(help: "CI's signed iPhone builds (bench-sign's artifact): measured on the iPhone in place of building.") var iosSigned: String?
    @Option(help: "Where the iPhone's results are (<stem>-results.xcresult.zip), when another drove the phone.") var iosResults: String?
    @Option(help: "Where the Android harness's results are (<package>[.<tag>].json), when another drove the phone: read in place of building and measuring (sizes are kept from the last results).") var androidResults: String?
    @Option(help: "Measured interactions of each kind a run (after the warm-ups).") var runs: Int = 30
    @Option(help: "Interactions of each kind run first and discarded.") var warmups: Int = 3
    @Option(help: "Cold starts a run.") var startups: Int = 10
    @Option(help: "Two frameworks, A,B (the same twice for A/A): measured against each other in alternating rounds, and B − A reported with its confidence interval.") var compare: String?
    @Option(help: "--compare's rounds (each A then B); each round's run has --runs interactions of each kind.") var rounds: Int = 4
    @Option(help: "Build the lab iPhone's picture tests (harness/ios_device) unsigned into this folder, for bench-sign to sign with the benchmark's apps (on a Mac), and stop.") var deviceTestsUnsignedOut: String?
    @Option(help: "With --ios-signed: zip its device-tests-products with the signed runner into this file, for nimbus__xctest, and stop.") var deviceTestsZip: String?
    @Flag(help: "Only build and measure the apps' sizes.") var sizeOnly = false
    @Flag(help: "Only write the README's table from results/.") var report = false

    func run() throws {
        useBazeliskForBazel()
        let root = ProcessInfo.processInfo.environment["BUILD_WORKSPACE_DIRECTORY"] ?? FileManager.default.currentDirectoryPath
        if report {
            try Report(root: root).write()
            return
        }
        if let out = deviceTestsUnsignedOut {
            try DeviceTests.unsigned(root: root, out: absolute(out, root))
            return
        }
        if let zip = deviceTestsZip {
            try DeviceTests.zip(signed: absolute(try signedFolder(), root), out: absolute(zip, root))
            return
        }
        guard let platform = Platform(rawValue: platform) else { throw ValidationError("--platform: android or ios") }
        let apps = app == "all" ? AppName.allCases : [try parse(AppName.self, app, "--app")]
        let frameworks = framework == "all" ? Framework.allCases : [try parse(Framework.self, framework, "--framework")]
        if framework != "all", let selected = frameworks.first,
           apps.contains(where: { !selected.supports($0, on: platform) }) {
            throw ValidationError("Use --app tap_counter for Metal cells and --platform ios for direct_metal")
        }
        let builder = Builder(root: root)
        if platform == .ios, let out = iosUnsignedOut {
            try unsignedIPhoneBuilds(apps: apps, frameworks: frameworks, builder: builder, root: root, out: out)
            return
        }
        var results = (try? Report(root: root).load(platform)) ?? Results(platform: platform, device: "", date: "", measurements: [:])
        let now = ISO8601DateFormatter().string(from: Date())
        if let compare {
            try comparisons(compare, apps: apps, platform: platform, builder: builder, date: now, into: &results)
            try Report(root: root).save(results)
            try Report(root: root).write()
            return
        }
        results.date = now
        // The iPhone, leased once for every app (through `sw`, where one is
        // configured; otherwise each app's steps are printed).
        let phone = platform == .ios && !sizeOnly ? iphone.flatMap { LeasedIPhone(name: $0) } : nil

        for app in apps {
            for framework in frameworks where framework.supports(app, on: platform) {
                let subject = Subject(app: app, framework: framework)
                var measurement = Measurement()
                do {
                    if platform == .android, let androidResults {
                        // Measured by another: the sizes are the last build's.
                        let previous = results.measurements[subject.label]
                        measurement = try AndroidBench(adb: Adb(serial: serial), subject: subject, harness: "")
                            .read(from: androidResults, tag: nil)
                        measurement.sizeBytes = previous?.sizeBytes
                        measurement.downloadBytes = previous?.downloadBytes
                        measurement.notes = previous?.notes
                        results.measurements[subject.label] = measurement
                        try Report(root: root).save(results)
                        continue
                    }
                    // The iPhone's builds are CI's, signed (bench-sign).
                    let artifact = platform == .ios
                        ? try IOSBench.signedBuild(in: try signedFolder(), bundleID: subject.bundleID)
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
                            var measured = try bench.measure(runs: runs, warmups: warmups, startups: startups, scenarios: nil, tag: nil)
                            measured.sizeBytes = measurement.sizeBytes
                            measured.downloadBytes = measurement.downloadBytes
                            measurement = measured
                        case .ios:
                            let bench = IOSBench(root: root, subject: subject, signed: try signedFolder())
                            results.device = iphone.map { "iPhone (\($0))" } ?? (results.device.isEmpty ? "iPhone" : results.device)
                            // What a run couldn't measure, or a size the table explains, is kept.
                            measurement.notes = results.measurements[subject.label]?.notes
                            try bench.measure(ipa: artifact, on: phone, resultsDirectory: iosResults,
                                              environment: iosEnvironment, &measurement)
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

    /// The iPhone tests' counts (their .xctestrun's environment).
    private var iosEnvironment: [String: String] {
        ["BENCH_RUNS": "\(runs)", "BENCH_WARMUPS": "\(warmups)", "BENCH_STARTUPS": "\(startups)"]
    }

    /// `--compare A,B`: for each app, A's run and B's in turn, `rounds`
    /// times (A B A B …); their runs pooled, the comparison kept in the
    /// results (replacing an earlier one of the same pair).
    private func comparisons(_ pair: String, apps: [AppName], platform: Platform, builder: Builder, date: String, into results: inout Results) throws {
        let names = pair.split(separator: ",").map(String.init)
        guard names.count == 2 else { throw ValidationError("--compare: two frameworks, A,B") }
        let a = try parse(Framework.self, names[0], "--compare"), b = try parse(Framework.self, names[1], "--compare")
        if apps.contains(where: { !a.supports($0, on: platform) || !b.supports($0, on: platform) }) {
            throw ValidationError("Use --app tap_counter for Metal cells and --platform ios for direct_metal")
        }
        if platform == .ios {
            try iPhoneComparisons(a: a, b: b, apps: apps, root: builder.root, date: date, into: &results)
            return
        }
        for app in apps {
            let sides = [Subject(app: app, framework: a), Subject(app: app, framework: b)]
            // Keep both frame histories so we can see whether either app
            // continues drawing after the counter updates.
            let traceFrames = (a == .isomer && b == .metalRenderer) || (a == .metalRenderer && b == .isomer)
            let harness = try androidResults == nil ? harnessAPK(builder) : ""
            let benches = sides.map { AndroidBench(adb: Adb(serial: serial), subject: $0, harness: harness) }
            if androidResults == nil {
                for (index, bench) in benches.enumerated() where index == 0 || a != b {
                    try bench.install(try builder.build(bench.subject, for: .android))
                }
                results.device = benches[0].adb.model
            }
            var pooled = [Measurement(), Measurement()]
            for round in 1...rounds {
                for (index, bench) in benches.enumerated() {
                    let tag = "\(index == 0 ? "a" : "b")\(round)"
                    log("\(bench.subject.label): round \(round), \(tag)")
                    let measured = if let androidResults {
                        try bench.read(from: androidResults, tag: tag)
                    } else {
                        try bench.measure(runs: runs, warmups: warmups, startups: startups, scenarios: nil,
                                          tag: tag, keepFrames: traceFrames)
                    }
                    pooled[index].append(measured)
                }
            }
            let comparison = Comparison(app: app, a: a, b: b, date: date, rounds: rounds, aRuns: pooled[0], bRuns: pooled[1])
            var kept = (results.comparisons ?? []).filter { !($0.app == app && $0.a == a && $0.b == b) }
            kept.append(comparison)
            results.comparisons = kept
        }
    }

    /// The iPhone's comparisons, its phone driven by another (Nimbus' MCP
    /// tools): without --ios-results, each side's tests zip
    /// (<stem>-compare.zip, with --runs, --warmups and --startups, no
    /// scrolling) and the steps; with it, the rounds' results read from
    /// <stem>.<a|b><round>-results.xcresult.zip.
    private func iPhoneComparisons(a: Framework, b: Framework, apps: [AppName], root: String, date: String, into results: inout Results) throws {
        let signed = try signedFolder()
        for app in apps {
            let benches = [a, b].map { IOSBench(root: root, subject: Subject(app: app, framework: $0), signed: signed) }
            guard let iosResults else {
                for bench in a == b ? [benches[0]] : benches {
                    let ipa = try IOSBench.signedBuild(in: signed, bundleID: bench.subject.bundleID)
                    guard FileManager.default.fileExists(atPath: ipa) else {
                        throw ValidationError("Missing signed app for \(bench.subject.label) at \(ipa)")
                    }
                    let zip = try bench.testsArchive(environment: iosEnvironment, name: "\(bench.stem)-compare")
                    log("""
                        \(bench.subject.label): upload \(ipa) as \(bench.stem).ipa, then devicectl device install app @\(bench.stem).ipa
                        upload \(zip) as \(bench.stem)-compare.zip; for each round, xctest it \
                        (only_testing \(bench.comparedTests.joined(separator: ","))) and keep its results as \
                        \(bench.stem).<a|b><round>-results.xcresult.zip in one directory, then run again with --ios-results <it>
                        """)
                }
                continue
            }
            var pooled = [Measurement(), Measurement()]
            for round in 1...rounds {
                for (index, bench) in benches.enumerated() {
                    let tag = "\(index == 0 ? "a" : "b")\(round)"
                    let zip = "\(iosResults)/\(bench.stem).\(tag)-results.xcresult.zip"
                    let sample = try bench.results(zip)
                    // An interrupted XCUITest still produces a readable archive.
                    // Validate each side before pooling can hide a short round.
                    if app == .tapCounter && [a, b].contains(where: { $0 == .metalRenderer || $0 == .directMetal }) {
                        guard let viewport = sample.counterViewport, viewport.count == 3,
                              viewport.allSatisfy({ $0.isFinite && $0 > 0 }) else {
                            throw ValidationError("\(zip) lacks matching initial and final captures for \(bench.subject.bundleID)")
                        }
                        if let first = pooled[0].counterViewport, first != viewport {
                            throw ValidationError("\(zip) changed the counter viewport from \(first) to \(viewport)")
                        }
                        let counts = [sample.tapLatencyMs, sample.tapWorkMs, sample.tapIdleMsPerS].map { $0?.count ?? 0 }
                        guard sample.startupMs.count == startups, counts.allSatisfy({ $0 == runs }) else {
                            throw ValidationError("\(zip) has \(sample.startupMs.count) launches and \(counts) " +
                                                  "latency/work/idle samples. Expected \(startups) launches and \(runs) of each.")
                        }
                    }
                    pooled[index].append(sample)
                }
            }
            let comparison = Comparison(app: app, a: a, b: b, date: date, rounds: rounds, aRuns: pooled[0], bRuns: pooled[1])
            var kept = (results.comparisons ?? []).filter { !($0.app == app && $0.a == a && $0.b == b) }
            kept.append(comparison)
            results.comparisons = kept
        }
    }

    /// `path` against the workspace when relative (bazel run starts elsewhere).
    private func absolute(_ path: String, _ root: String) -> String {
        path.hasPrefix("/") ? path : "\(root)/\(path)"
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
            for framework in frameworks where framework.supports(app, on: .ios) {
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
        // The UI test bundle drives a separate Metal process on the lab phone.
        if apps.contains(.tapCounter), frameworks.contains(.metalRenderer) {
            let probe = try builder.bazelOutput("//harness/ios_device:text_packing",
                                                flags: ["-c", "opt", "--config=ci_device"], suffix: ".ipa")
            let path = "\(out)/bench-text-packing.ipa"
            try? FileManager.default.removeItem(atPath: path)
            try FileManager.default.copyItem(atPath: probe, toPath: path)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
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
