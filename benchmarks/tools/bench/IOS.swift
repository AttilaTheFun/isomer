// Measuring on the iPhone: the app installed with devicectl, then
// //harness/ios_bench's XCUITest bundle run against it through Bazel (each
// test prints `BENCH <name> <json>`; scrolling is XCTHitchMetric's measured
// line).

import Foundation

struct IOSBench {
    let root: String
    /// The phone's UDID.
    let udid: String
    let subject: Subject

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

    func install(_ ipa: String) throws {
        _ = try? run(["xcrun", "devicectl", "device", "uninstall", "app", "--device", udid, subject.identifier])
        try run(["xcrun", "devicectl", "device", "install", "app", "--device", udid, ipa], quiet: false)
    }

    /// Runs one of the bundle's tests and answers its test log.
    private func test(_ name: String) throws -> String {
        let output = try run([
            "bazel", "test", "//harness/ios_bench:bench_ui_tests",
            "--test_env=BENCH_BUNDLE_ID=\(subject.identifier)",
            "--test_arg=--destination=platform=iOS,id=\(udid)",
            "--test_filter=BenchUITests/\(name)",
            "--test_output=all", "--nocache_test_results",
        ], in: root)
        return output
    }

    private func benchValues(_ log: String, _ name: String) -> [Double] {
        for line in log.split(separator: "\n") {
            guard let range = line.range(of: "BENCH \(name) ") else { continue }
            let json = Data(line[range.upperBound...].utf8)
            if let values = try? JSONSerialization.jsonObject(with: json) as? [Double] { return values }
        }
        return []
    }

    func measure(_ measurement: inout Measurement) throws {
        measurement.startupMs = benchValues(try test("testStartup"), "startup")
        switch subject.app {
        case .tapCounter:
            measurement.tapMs = benchValues(try test("testTap"), "tap")
        case .contacts:
            let navigation = try test("testNavigation")
            measurement.openMs = benchValues(navigation, "open")
            measurement.backMs = benchValues(navigation, "back")
            measurement.searchMs = benchValues(try test("testSearch"), "search")
            // "measured [Hitch Time Ratio, ms per s] average: 1.234, …"
            let scroll = try test("testScroll")
            if let line = scroll.split(separator: "\n").first(where: { $0.contains("Hitch Time Ratio") && $0.contains("average:") }),
               let average = line.range(of: "average: ") {
                let number = line[average.upperBound...].prefix { $0.isNumber || $0 == "." }
                measurement.scrollJank = Double(number)
            }
        }
    }
}
