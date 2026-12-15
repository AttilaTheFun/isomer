// Measuring on the iPhone Nimbus lends (benchmarks/README.md). Each app's
// .ipa and its own zip of the XCUITest bundle (testsArchive) go to the
// leased phone, the app is installed, its tests run there in one xcodebuild
// run, and the run's .xcresult comes back: each test prints
// `BENCH <name> <json>`, and scrolling is the hitch metric's ratio.
//
// Through `sw`, Nimbus' CLI, where one is configured for the Studio (a key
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
    /// The team that signs the tests' bundle for the phone.
    let team: String

    /// One subject's files on the phone and back: its name without suffix.
    private var stem: String { "bench-\(subject.framework.idPart)-\(subject.app.idPart)" }
    private var work: String { "\(root)/harness/ios_bench/build" }

    private var tests: [String] {
        let names = subject.app == .tapCounter
            ? ["testStartup", "testTap"]
            : ["testStartup", "testNavigation", "testSearch", "testScroll"]
        return names.map { "BenchUITests/BenchUITests/\($0)" }
    }

    /// The XCUITest bundle for a phone, as Nimbus runs it on its leased
    /// iPhone (one zip an app: its products and their one .xctestrun, no
    /// links out of the zip). harness/ios_bench/project.yml is made into an
    /// Xcode project (XcodeGen) and built for testing, signed for the phone,
    /// once; each app's zip then has the app's bundle id in the
    /// .xctestrun's environment, where xcodebuild gives it to the tests (a
    /// run takes no environment of its own). Answers the zip's path.
    static func testsArchive(root: String, team: String, for subject: Subject) throws -> String {
        let work = "\(root)/harness/ios_bench/build"
        let products = "\(work)/DD/Build/Products"
        if !FileManager.default.fileExists(atPath: products) {
            try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
            try run(["xcodegen", "generate", "--spec", "\(root)/harness/ios_bench/project.yml",
                     "--project", work, "--project-root", "\(root)/harness/ios_bench"], quiet: false)
            try run(["xcodebuild", "build-for-testing", "-project", "\(work)/BenchUITests.xcodeproj",
                     "-scheme", "BenchUITests", "-destination", "generic/platform=iOS",
                     "-derivedDataPath", "\(work)/DD", "-allowProvisioningUpdates",
                     "DEVELOPMENT_TEAM=\(team)", "CODE_SIGN_STYLE=Automatic"], quiet: false)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: products).filter { $0.hasSuffix(".xctestrun") }
        guard names.count == 1, let name = names.first else {
            throw CommandFailed(command: "find the .xctestrun in \(products)", status: 1, output: names.joined(separator: "\n"))
        }
        try setEnvironment(["BENCH_BUNDLE_ID": subject.identifier], in: "\(products)/\(name)")
        let zip = "\(work)/bench-\(subject.framework.idPart)-\(subject.app.idPart).zip"
        try? FileManager.default.removeItem(atPath: zip)
        // -y keeps a bundle's own links (a framework's Versions) as links.
        try run(["zip", "-qry", zip, "."], in: products, quiet: false)
        return zip
    }

    /// `variables` added to every test target's EnvironmentVariables and
    /// TestingEnvironmentVariables in an .xctestrun (format 1's targets at
    /// the top level, format 2's under TestConfigurations).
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
                target[key] = environment
            }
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
        let zip = try Self.testsArchive(root: root, team: team, for: subject)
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
        let console = try run(["xcrun", "xcresulttool", "get", "log", "--type", "console", "--path", path])
        measurement.startupMs = Self.benchValues(console, "startup")
        measurement.tapMs = Self.benchValues(console, "tap")
        measurement.openMs = Self.benchValues(console, "open")
        measurement.backMs = Self.benchValues(console, "back")
        measurement.searchMs = Self.benchValues(console, "search")
        if subject.app == .contacts,
           let metrics = try? run(["xcrun", "xcresulttool", "get", "test-results", "metrics", "--path", path]),
           let object = try? JSONSerialization.jsonObject(with: Data(metrics.utf8)) {
            measurement.scrollJank = Self.hitchRatio(in: object)
        }
    }

    private static func benchValues(_ log: String, _ name: String) -> [Double] {
        for line in log.split(separator: "\n") {
            guard let range = line.range(of: "BENCH \(name) ") else { continue }
            let json = Data(line[range.upperBound...].utf8)
            if let values = try? JSONSerialization.jsonObject(with: json) as? [Double] { return values }
        }
        return []
    }

    /// The mean of the hitch time ratio's measurements (ms per s), wherever
    /// the metrics' JSON has it.
    private static func hitchRatio(in object: Any) -> Double? {
        if let dictionary = object as? [String: Any] {
            if let name = dictionary["displayName"] as? String, name.contains("Hitch Time Ratio"),
               let values = dictionary["measurements"] as? [Double], !values.isEmpty {
                return values.reduce(0, +) / Double(values.count)
            }
            for value in dictionary.values { if let found = hitchRatio(in: value) { return found } }
        } else if let array = object as? [Any] {
            for value in array { if let found = hitchRatio(in: value) { return found } }
        }
        return nil
    }
}
