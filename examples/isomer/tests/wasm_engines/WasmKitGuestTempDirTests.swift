// WasmKit gives each run its own private /tmp on disk, so one run's temp
// files never outlive it or reach the next. This matters most on Linux, whose
// guest gets no home directory and so writes only to /tmp. The directory is
// `isomer-guest-<pid>-<uuid>` right in the temp folder, made owner-only while
// the run launches and removed when the runtime goes; what runs of dead
// processes left (a threaded reactor's, a crash's) is cleared at a later
// launch, never a running process's.

import Foundation
import IsomerWasmKitRuntime
import IsomerWasmRuntime
import XCTest

final class WasmKitGuestTempDirTests: XCTestCase {
    private var created: [URL] = []

    override func tearDownWithError() throws {
        for url in created { try? FileManager.default.removeItem(at: url) }
        created = []
    }

    private static func temp() -> URL { FileManager.default.temporaryDirectory }

    /// This process's guest run directories that exist right now: other tests
    /// and apps on the machine make theirs beside them.
    private static func runDirectories() -> Set<String> {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: temp().path)) ?? []
        return Set(items.filter { $0.hasPrefix("isomer-guest-\(ProcessInfo.processInfo.processIdentifier)-") })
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

    @discardableResult
    private func makeDirectory(_ name: String) throws -> URL {
        let url = Self.temp().appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        created.append(url)
        return url
    }

    @MainActor
    func testEachRunGetsAnOwnerOnlyPrivateTempDirectoryRemovedOnTeardown() throws {
        let wasm = try Self.artifactBytes("wasm/tap_counter_feature/tap_counter_release.wasm")
        let fileManager = FileManager.default
        let before = Self.runDirectories()

        var first: WasmKitRuntime? = WasmKitRuntime()
        try first!.launch(wasm: wasm, hostImports: Self.imports())
        let afterFirst = Self.runDirectories().subtracting(before)
        XCTAssertEqual(afterFirst.count, 1, "a run makes exactly one private /tmp")
        let firstName = afterFirst.first!
        let firstDir = Self.temp().appendingPathComponent(firstName)
        created.append(firstDir)
        XCTAssertTrue(firstName.hasPrefix("isomer-guest-\(ProcessInfo.processInfo.processIdentifier)-"),
                      "named for this process, so a later launch can tell whose it was")
        let mode = try fileManager.attributesOfItem(atPath: firstDir.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700, "the run's /tmp is owner-only")

        var second: WasmKitRuntime? = WasmKitRuntime()
        try second!.launch(wasm: wasm, hostImports: Self.imports())
        let afterSecond = Self.runDirectories().subtracting(before)
        XCTAssertEqual(afterSecond.count, 2, "a second run makes its own, distinct private /tmp")
        let secondDir = Self.temp().appendingPathComponent(afterSecond.subtracting(afterFirst).first!)
        created.append(secondDir)

        XCTAssertTrue(fileManager.fileExists(atPath: firstDir.path))
        XCTAssertTrue(fileManager.fileExists(atPath: secondDir.path))

        // Releasing a runtime removes only its own directory.
        first = nil
        XCTAssertFalse(fileManager.fileExists(atPath: firstDir.path), "the first run's /tmp goes with it")
        XCTAssertTrue(fileManager.fileExists(atPath: secondDir.path), "the second run's /tmp is untouched")
        second = nil
        XCTAssertFalse(fileManager.fileExists(atPath: secondDir.path), "the second run's /tmp goes with it")
    }

    @MainActor
    func testALaterLaunchClearsDeadRunsButNotLiveOrOwn() throws {
        let wasm = try Self.artifactBytes("wasm/tap_counter_feature/tap_counter_release.wasm")
        let fileManager = FileManager.default
        let mine = ProcessInfo.processInfo.processIdentifier

        // A process that is gone: run /bin/true and reap it; its pid is dead.
        let exited = Process()
        exited.executableURL = URL(fileURLWithPath: FileManager.default.fileExists(atPath: "/bin/true") ? "/bin/true" : "/usr/bin/true")
        try exited.run()
        exited.waitUntilExit()
        let deadPID = exited.processIdentifier

        let deadDir = try makeDirectory("isomer-guest-\(deadPID)-dead")
        let liveDir = try makeDirectory("isomer-guest-1-live")   // pid 1 is always alive
        let ownDir = try makeDirectory("isomer-guest-\(mine)-own")

        // A launch runs the cleanup.
        var runtime: WasmKitRuntime? = WasmKitRuntime()
        try runtime!.launch(wasm: wasm, hostImports: Self.imports())
        if let added = Self.runDirectories().first(where: { $0.hasPrefix("isomer-guest-\(mine)-") && $0 != "isomer-guest-\(mine)-own" }) {
            created.append(Self.temp().appendingPathComponent(added))
        }

        XCTAssertFalse(fileManager.fileExists(atPath: deadDir.path), "a dead process's folder is cleared")
        XCTAssertTrue(fileManager.fileExists(atPath: liveDir.path), "a running process's folder is left alone")
        XCTAssertTrue(fileManager.fileExists(atPath: ownDir.path), "this process's own folder is left alone")
        runtime = nil
    }
}
