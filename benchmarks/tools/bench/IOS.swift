// Measuring on the iPhone Nimbus lends (benchmarks/README.md). Each app's
// .ipa and its own zip of the XCUITest bundle (testsArchive) go to the
// leased phone, the app is installed, its tests run there in one xcodebuild
// run, and the run's .xcresult comes back: each test prints
// `BENCH <name> <json>`, and scrolling is the hitch metric's ratio.
//
// Through `sw`, Nimbus' CLI, where one is configured for the lab's Nimbus server (a key
// or a terminal session). Elsewhere (an agent's container) the runner
// prints the same steps for whoever drives the phone (an agent, through
// Nimbus' MCP tools), and a second run with --ios-results reads the
// .xcresult zips they downloaded.

import Foundation

/// The iPhone leased through `sw` for the whole run, released at its end.
final class LeasedIPhone {
    let id: String

    /// Leases the phone Device Utility names `name`; nil when no `sw` is
    /// configured here.
    init?(name: String) {
        guard (try? run(["sw", "status"])) != nil else { return nil }
        guard let output = try? run(["sw", "machine", "lease", "device", "--config=\(name)", "--kind=agent",
                                     "--label=bench ios", "--minutes=120", "--json"], quiet: false),
              let object = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
              let id = object["id"] as? String else { return nil }
        self.id = id
        log("leased the iPhone \(name) (\(id))")
    }

    deinit {
        _ = try? run(["sw", "machine", "release", id])
    }

    func sw(_ arguments: [String]) throws {
        try run(["sw", "machine"] + arguments, quiet: false)
    }
}

struct IOSBench {
    let root: String
    let subject: Subject
    /// CI's signed builds (`bench-sign`'s artifact): the apps' .ipa files,
    /// the tests' runner, its builds.json and tests-products/.
    let signed: String

    /// One subject's files on the phone and back: its name without suffix.
    private var stem: String { "bench-\(subject.framework.idPart)-\(subject.app.idPart)" }
    private var work: String { "\(root)/harness/ios_bench/build" }

    private var tests: [String] {
        let names = subject.app == .tapCounter
            ? ["testStartup", "testTap"]
            : ["testStartup", "testNavigation", "testSearch", "testScroll"]
        return names.map { "BenchUITests/BenchUITests/\($0)" }
    }

    /// The tests' runner app's bundle id (XcodeGen's UI test target's, with
    /// Xcode's .xctrunner).
    static let runnerBundleID = "com.LoganShire.Isomer.Benchmarks.uitests.xctrunner"

    /// The XCUITest bundle for a phone, not signed (CI signs it): XcodeGen
    /// makes harness/ios_bench/project.yml a project, built for testing for
    /// an iPhone into `out`/tests-products, its runner app also wrapped as
    /// `out`/bench-uitests-runner.ipa for `sign apple`.
    static func unsignedTests(root: String, out: String) throws {
        // XcodeGen writes the project beside project.yml (gitignored): its
        // sources' paths are relative to the project's own folder.
        let harness = "\(root)/harness/ios_bench"
        let work = "\(harness)/build"
        try? FileManager.default.removeItem(atPath: work)
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        try run(["xcodegen", "generate", "--spec", "project.yml"], in: harness, quiet: false)
        try run(["xcodebuild", "build-for-testing", "-project", "\(harness)/BenchUITests.xcodeproj",
                 "-scheme", "BenchUITests", "-destination", "generic/platform=iOS", "-derivedDataPath", "\(work)/DD",
                 "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "CODE_SIGN_IDENTITY=",
                 // No dSYMs: Xcode puts the test bundle's beside it in the
                 // runner's PlugIns, where it isn't code to sign.
                 "DEBUG_INFORMATION_FORMAT=dwarf"], quiet: false)
        let products = "\(out)/tests-products"
        try? FileManager.default.removeItem(atPath: products)
        try run(["cp", "-R", "\(work)/DD/Build/Products", products])
        let runner = try runnerApp(in: products)
        let wrap = "\(work)/runner"
        try FileManager.default.createDirectory(atPath: "\(wrap)/Payload", withIntermediateDirectories: true)
        try run(["cp", "-R", runner, "\(wrap)/Payload/"])
        try removeDebugSymbols(in: "\(wrap)/Payload")
        try run(["zip", "-qry", "\(out)/bench-uitests-runner.ipa", "Payload"], in: wrap)
    }

    /// Every .dSYM under `folder`, removed: debug symbols are no part of an
    /// app to install, and `sign apple` can't sign their DWARF files (an
    /// rcodesign "__LINKEDIT isn't final Mach-O segment").
    private static func removeDebugSymbols(in folder: String) throws {
        guard let walk = FileManager.default.enumerator(atPath: folder) else { return }
        var found: [String] = []
        while let relative = walk.nextObject() as? String {
            if relative.hasSuffix(".dSYM") {
                found.append(relative)
                walk.skipDescendants()
            }
        }
        for relative in found { try FileManager.default.removeItem(atPath: "\(folder)/\(relative)") }
    }

    /// The runner app among the products (Debug-iphoneos/*-Runner.app).
    private static func runnerApp(in products: String) throws -> String {
        let folders = try FileManager.default.contentsOfDirectory(atPath: products).filter { $0.hasSuffix("-iphoneos") }
        for folder in folders {
            if let app = try FileManager.default.contentsOfDirectory(atPath: "\(products)/\(folder)").first(where: { $0.hasSuffix("-Runner.app") }) {
                return "\(products)/\(folder)/\(app)"
            }
        }
        throw CommandFailed(command: "find the tests' runner app in \(products)", status: 1, output: folders.joined(separator: "\n"))
    }

    /// A signed build by its bundle id, from the builds.json `sign apple`
    /// wrote beside them.
    static func signedBuild(in signed: String, bundleID: String) throws -> String {
        let data = try Data(contentsOf: URL(fileURLWithPath: "\(signed)/builds.json"))
        let lines = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        guard let file = lines.first(where: { $0["bundleID"] as? String == bundleID })?["file"] as? String else {
            throw CommandFailed(command: "find \(bundleID) in \(signed)/builds.json", status: 1, output: "")
        }
        return "\(signed)/\(file)"
    }

    /// This app's zip of the XCUITest bundle, as Nimbus runs it on its leased
    /// iPhone (its products and their one .xctestrun, no links out of the
    /// zip): CI's products with its signed runner, and this app's bundle id
    /// in the .xctestrun's environment, where xcodebuild gives it to the
    /// tests (a run takes no environment of its own).
    func testsArchive() throws -> String {
        let products = "\(work)/products-\(stem)"
        try? FileManager.default.removeItem(atPath: products)
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        try run(["cp", "-R", "\(signed)/tests-products", products])
        let runner = try Self.runnerApp(in: products)
        let unpacked = "\(work)/runner-\(stem)"
        try? FileManager.default.removeItem(atPath: unpacked)
        try run(["unzip", "-q", try Self.signedBuild(in: signed, bundleID: Self.runnerBundleID), "-d", unpacked])
        let signedRunner = try FileManager.default.contentsOfDirectory(atPath: "\(unpacked)/Payload").first { $0.hasSuffix(".app") }
        guard let signedRunner else { throw CommandFailed(command: "unpack the signed runner", status: 1, output: "") }
        try FileManager.default.removeItem(atPath: runner)
        try run(["cp", "-R", "\(unpacked)/Payload/\(signedRunner)", runner])
        let names = try FileManager.default.contentsOfDirectory(atPath: products).filter { $0.hasSuffix(".xctestrun") }
        guard names.count == 1, let name = names.first else {
            throw CommandFailed(command: "find the .xctestrun in \(products)", status: 1, output: names.joined(separator: "\n"))
        }
        try Self.setEnvironment(["BENCH_BUNDLE_ID": subject.bundleID], in: "\(products)/\(name)")
        let zip = "\(work)/\(stem).zip"
        try? FileManager.default.removeItem(atPath: zip)
        // -y keeps a bundle's own links (a framework's Versions) as links.
        try run(["zip", "-qry", zip, "."], in: products, quiet: false)
        return zip
    }

    /// `variables` added to every test target's EnvironmentVariables and
    /// TestingEnvironmentVariables in an .xctestrun (format 1's targets at
    /// the top level, format 2's under TestConfigurations), and Xcode's
    /// performance antipattern checker turned off: it inserts a library of
    /// the phone's (/usr/lib/libRPAC.dylib, by a path no zip holds) into the
    /// tests' runner, no part of what's measured, and Nimbus runs only what
    /// the zip itself holds.
    private static func setEnvironment(_ variables: [String: String], in path: String) throws {
        let url = URL(fileURLWithPath: path)
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard var plist = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: url), options: [], format: &format) as? [String: Any] else {
            throw CommandFailed(command: "read \(path)", status: 1, output: "not a dictionary")
        }
        func stamped(_ target: [String: Any]) -> [String: Any] {
            var target = target
            for key in ["EnvironmentVariables", "TestingEnvironmentVariables"] {
                var environment = target[key] as? [String: String] ?? [:]
                environment.merge(variables) { _, new in new }
                if environment["DYLD_INSERT_LIBRARIES"]?.contains("libRPAC") == true {
                    environment["DYLD_INSERT_LIBRARIES"] = nil
                }
                environment = environment.filter { !$0.key.hasPrefix("PERFC_") }
                target[key] = environment
            }
            target["UITargetAppPerformanceAntipatternCheckerEnabled"] = false
            return target
        }
        if var configurations = plist["TestConfigurations"] as? [[String: Any]] {
            for index in configurations.indices {
                let targets = configurations[index]["TestTargets"] as? [[String: Any]] ?? []
                configurations[index]["TestTargets"] = targets.map(stamped)
            }
            plist["TestConfigurations"] = configurations
        } else {
            for (key, value) in plist where key != "__xctestrun_metadata__" {
                if let target = value as? [String: Any] { plist[key] = stamped(target) }
            }
        }
        try PropertyListSerialization.data(fromPropertyList: plist, format: format, options: 0).write(to: url)
    }

    /// Installs the app and runs its tests on `phone`, then reads the
    /// results; without a phone, prints the steps and reads the results
    /// from `resultsDirectory` when they are there.
    func measure(ipa: String, on phone: LeasedIPhone?, resultsDirectory: String?, _ measurement: inout Measurement) throws {
        let zip = try testsArchive()
        let results = "\(stem)-results.xcresult.zip"
        if let phone {
            try phone.sw(["upload", phone.id, ipa, "\(stem).ipa"])
            try phone.sw(["devicectl", phone.id, "device", "install", "app", "@\(stem).ipa"])
            try phone.sw(["upload", phone.id, zip, "\(stem).zip"])
            // A failed test still leaves its results: read what there is.
            do {
                try phone.sw(["xctest", phone.id, "@\(stem).zip", "--only-testing=" + tests.joined(separator: ",")])
            } catch {
                log("\(subject.label): a test failed: \(error)")
            }
            try phone.sw(["download", phone.id, "@\(results)", "\(work)/\(results)"])
            try read("\(work)/\(results)", into: &measurement)
        } else if let resultsDirectory, FileManager.default.fileExists(atPath: "\(resultsDirectory)/\(results)") {
            try read("\(resultsDirectory)/\(results)", into: &measurement)
        } else {
            log("""
                \(subject.label): no `sw` here. On the leased iPhone (Nimbus' MCP tools):
                  upload \(ipa) as \(stem).ipa, then devicectl device install app @\(stem).ipa
                  upload \(zip) as \(stem).zip, then xctest @\(stem).zip only_testing \(tests.joined(separator: ","))
                  download \(results) into a directory, and run again with --ios-results <that directory>
                """)
        }
    }

    /// The BENCH lines of the run's console, and the hitch metric's ratio.
    private func read(_ zip: String, into measurement: inout Measurement) throws {
        let directory = "\(work)/\(stem)-results"
        try? FileManager.default.removeItem(atPath: directory)
        try run(["unzip", "-q", "-o", zip, "-d", directory])
        guard let bundle = FileManager.default.enumerator(atPath: directory)?
            .compactMap({ $0 as? String }).first(where: { $0.hasSuffix(".xcresult") }) else {
            throw CommandFailed(command: "find the .xcresult in \(zip)", status: 1, output: "")
        }
        let path = "\(directory)/\(bundle)"
        // The tests' output: the console log where the run kept one, else
        // the test action's log (a run on Nimbus' phone keeps no console
        // log; the action log has the same lines, as JSON strings).
        let console = (try? run(["xcrun", "xcresulttool", "get", "log", "--type", "console", "--path", path])) ?? ""
        let log = console.contains("BENCH ") ? console
            : try run(["xcrun", "xcresulttool", "get", "log", "--type", "action", "--path", path])
        measurement.startupMs = Self.benchValues(log, "startup")
        measurement.tapMs = Self.benchValues(log, "tap")
        measurement.openMs = Self.benchValues(log, "open")
        measurement.backMs = Self.benchValues(log, "back")
        measurement.searchMs = Self.benchValues(log, "search")
        if subject.app == .contacts,
           let metrics = try? run(["xcrun", "xcresulttool", "get", "test-results", "metrics", "--path", path]),
           let object = try? JSONSerialization.jsonObject(with: Data(metrics.utf8)) {
            // Before iOS 26 the ratio is the scrolling signposts': a run
            // whose frames they didn't count (every Frame Count 0) has a
            // ratio of 0 that measured nothing, so none is kept.
            let frames = Self.measurements(in: object, named: "Frame Count")
            if frames.map({ $0.contains { $0 > 0 } }) ?? true {
                measurement.scrollJank = Self.hitchRatio(in: object)
            }
        }
    }

    /// The array after `BENCH <name> `, up to its closing bracket (in the
    /// action log a line goes on, escaped, inside its JSON string).
    private static func benchValues(_ log: String, _ name: String) -> [Double] {
        var rest = log[...]
        while let range = rest.range(of: "BENCH \(name) [") {
            rest = rest[range.upperBound...]
            guard let end = rest.firstIndex(of: "]") else { break }
            let json = Data(("[" + rest[..<end] + "]").utf8)
            if let values = try? JSONSerialization.jsonObject(with: json) as? [Double] { return values }
        }
        return []
    }

    /// The mean of the hitch time ratio's measurements (ms per s), wherever
    /// the metrics' JSON has it.
    private static func hitchRatio(in object: Any) -> Double? {
        guard let values = measurements(in: object, named: "Hitch Time Ratio"), !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    /// The measurements of the first metric whose display name contains
    /// `name`, wherever the metrics' JSON has it.
    private static func measurements(in object: Any, named name: String) -> [Double]? {
        if let dictionary = object as? [String: Any] {
            if let display = dictionary["displayName"] as? String, display.contains(name),
               let values = dictionary["measurements"] as? [Double] {
                return values
            }
            for value in dictionary.values { if let found = measurements(in: value, named: name) { return found } }
        } else if let array = object as? [Any] {
            for value in array { if let found = measurements(in: value, named: name) { return found } }
        }
        return nil
    }
}
