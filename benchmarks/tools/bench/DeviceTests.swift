// Apps on Nimbus' lab iPhone, pictured (harness/ios_device: the Playground's
// shell, its templates and the live site), packaged as the benchmark's own
// XCUITest bundle is (IOS.swift), in two steps around CI's bench-sign:
//
//   bazel run //tools/bench -- --device-tests-unsigned-out <dir>
//       (a Mac) the bundle built for testing on an iPhone, unsigned:
//       <dir>/device-tests-products, and its runner app wrapped as
//       <dir>/device-tests-runner.ipa, which bench-sign signs with the
//       benchmark's apps.
//   bazel run //tools/bench -- --ios-signed <dir> --device-tests-zip <zip>
//       (anywhere) bench-sign's folder's device-tests-products with the
//       signed runner put back, zipped with their .xctestrun: what
//       nimbus__xctest runs on the phone.

import Foundation

enum DeviceTests {
    /// The runner app's bundle id (XcodeGen's UI-testing target's, with
    /// Xcode's .xctrunner), under the benchmark's development profile.
    static let runnerBundleID = "com.LoganShire.Isomer.Benchmarks.devicetests.xctrunner"

    static func unsigned(root: String, out: String) throws {
        let harness = "\(root)/harness/ios_device"
        let work = "\(harness)/build"
        try? FileManager.default.removeItem(atPath: work)
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        try run(["xcodegen", "generate", "--spec", "project.yml"], in: harness, quiet: false)
        try run(["xcodebuild", "build-for-testing", "-project", "\(harness)/DeviceTests.xcodeproj",
                 "-scheme", "PlaygroundPhoneTests", "-destination", "generic/platform=iOS", "-derivedDataPath", "\(work)/DD",
                 "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "CODE_SIGN_IDENTITY=",
                 "DEBUG_INFORMATION_FORMAT=dwarf"], quiet: false)
        let products = "\(out)/device-tests-products"
        try? FileManager.default.removeItem(atPath: products)
        try run(["cp", "-R", "\(work)/DD/Build/Products", products])
        // The .xctestrun made ready here, on the Mac: no environment of its
        // own, and Xcode's performance checker taken out (it inserts a
        // library of the phone's that no zip holds). Linux's Foundation
        // can't write the property list back.
        try IOSBench.setEnvironment([:], in: try xctestrun(in: products))
        let wrap = "\(work)/runner"
        try FileManager.default.createDirectory(atPath: "\(wrap)/Payload", withIntermediateDirectories: true)
        try run(["cp", "-R", try IOSBench.runnerApp(in: products), "\(wrap)/Payload/"])
        try IOSBench.removeDebugSymbols(in: "\(wrap)/Payload")
        try? FileManager.default.removeItem(atPath: "\(out)/device-tests-runner.ipa")
        try run(["zip", "-qry", "\(out)/device-tests-runner.ipa", "Payload"], in: wrap)
        try? FileManager.default.removeItem(atPath: work)
        log("device tests: \(products) and \(out)/device-tests-runner.ipa")
    }

    /// The products' one .xctestrun.
    static func xctestrun(in products: String) throws -> String {
        let runs = try FileManager.default.contentsOfDirectory(atPath: products).filter { $0.hasSuffix(".xctestrun") }
        guard runs.count == 1, let xctestrun = runs.first else {
            throw CommandFailed(command: "find the .xctestrun in \(products)", status: 1, output: runs.joined(separator: "\n"))
        }
        return "\(products)/\(xctestrun)"
    }

    static func zip(signed: String, out: String) throws {
        let work = NSTemporaryDirectory() + "device-tests-\(UUID().uuidString.prefix(8))"
        defer { try? FileManager.default.removeItem(atPath: work) }
        let products = "\(work)/products"
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        try run(["cp", "-R", "\(signed)/device-tests-products", products])
        let runner = try IOSBench.runnerApp(in: products)
        try run(["unzip", "-q", try IOSBench.signedBuild(in: signed, bundleID: runnerBundleID), "-d", "\(work)/signed"])
        guard let app = try FileManager.default.contentsOfDirectory(atPath: "\(work)/signed/Payload")
            .first(where: { $0.hasSuffix(".app") }) else {
            throw CommandFailed(command: "unpack the signed device-tests runner", status: 1, output: "")
        }
        try FileManager.default.removeItem(atPath: runner)
        try run(["cp", "-R", "\(work)/signed/Payload/\(app)", runner])
        _ = try xctestrun(in: products)
        try? FileManager.default.removeItem(atPath: out)
        // -y keeps a bundle's own links (a framework's Versions) as links.
        try run(["zip", "-qry", out, "."], in: products, quiet: false)
        log("device tests: \(out)")
    }
}
