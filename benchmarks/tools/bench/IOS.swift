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
    /// iPhone: harness/ios_bench/project.yml made into an Xcode project
    /// (XcodeGen), built for testing and signed for the phone, and its
    /// products with their one .xctestrun zipped (no links out of the zip).
    /// Answers the zip's path.
    static func testsArchive(root: String, team: String) throws -> String {
        let work = "\(root)/harness/ios_bench/build"
        try? FileManager.default.removeItem(atPath: work)
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        try run(["xcodegen", "generate", "--spec", "\(root)/harness/ios_bench/project.yml",
                 "--project", work, "--project-root", "\(root)/harness/ios_bench"], quiet: false)
        try run(["xcodebuild", "build-for-testing", "-project", "\(work)/BenchUITests.xcodeproj",
                 "-scheme", "BenchUITests", "-destination", "generic/platform=iOS",
                 "-derivedDataPath", "\(work)/DD", "-allowProvisioningUpdates",
                 "DEVELOPMENT_TEAM=\(team)", "CODE_SIGN_STYLE=Automatic"], quiet: false)
        let zip = "\(work)/tests.zip"
        // -y keeps a bundle's own links (a framework's Versions) as links.
        try run(["zip", "-qry", zip, "."], in: "\(work)/DD/Build/Products", quiet: false)
        return zip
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
