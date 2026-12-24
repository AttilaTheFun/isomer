// WasmKit gives each run its own private /tmp on disk, so one run's temp
// files never outlive it or reach the next. This matters most on Linux,
// whose guest gets no home directory and so writes only to /tmp; a single
// shared folder used to be preopened for every run. The directory is made
// while the run launches and removed when the runtime goes.

import Foundation
import IsomerWasmKitRuntime
import IsomerWasmRuntime
import XCTest

final class WasmKitGuestTempDirTests: XCTestCase {
    private static func guestTempRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("isomer-guest", isDirectory: true)
    }

    /// The names of the per-run directories that exist right now.
    private static func runDirectories() -> Set<String> {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: guestTempRoot(), includingPropertiesForKeys: nil)) ?? []
        return Set(items.map { $0.lastPathComponent })
    }

    private static func imports() -> WasmHostImports {
        WasmHostImports(
            onRenderTree: { _ in }, onLog: { _ in },
            epochMillis: { Date().timeIntervalSince1970 * 1000 }, onScheduleRender: {})
    }

    private static func artifactBytes(_ relative: String) throws -> [UInt8] {
        let dir = ProcessInfo.processInfo.environment["TEST_SRCDIR"] ?? ""
        let workspace = ProcessInfo.processInfo.environment["TEST_WORKSPACE"] ?? "_main"
        return [UInt8](try Data(contentsOf: URL(fileURLWithPath: "\(dir)/\(workspace)/isomer/\(relative)")))
    }

    @MainActor
    func testEachRunGetsAPrivateTempDirectoryRemovedOnTeardown() throws {
        let wasm = try Self.artifactBytes("wasm/tap_counter_feature/tap_counter_release.wasm")
        let fileManager = FileManager.default
        let before = Self.runDirectories()

        // Two runs, each launched (which preopens its /tmp) and kept alive.
        var first: WasmKitRuntime? = WasmKitRuntime()
        try first!.launch(wasm: wasm, hostImports: Self.imports())
        let afterFirst = Self.runDirectories().subtracting(before)
        XCTAssertEqual(afterFirst.count, 1, "a run should make exactly one private /tmp")
        let firstDir = Self.guestTempRoot().appendingPathComponent(afterFirst.first!)

        var second: WasmKitRuntime? = WasmKitRuntime()
        try second!.launch(wasm: wasm, hostImports: Self.imports())
        let afterSecond = Self.runDirectories().subtracting(before)
        XCTAssertEqual(afterSecond.count, 2, "a second run should make its own, distinct private /tmp")
        let secondDir = Self.guestTempRoot().appendingPathComponent(afterSecond.subtracting(afterFirst).first!)

        XCTAssertTrue(fileManager.fileExists(atPath: firstDir.path), "the first run's /tmp exists while it lives")
        XCTAssertTrue(fileManager.fileExists(atPath: secondDir.path), "the second run's /tmp exists while it lives")

        // Releasing a runtime removes only its own directory.
        first = nil
        XCTAssertFalse(fileManager.fileExists(atPath: firstDir.path), "the first run's /tmp goes with it")
        XCTAssertTrue(fileManager.fileExists(atPath: secondDir.path), "the second run's /tmp is untouched")

        second = nil
        XCTAssertFalse(fileManager.fileExists(atPath: secondDir.path), "the second run's /tmp goes with it")
    }
}
