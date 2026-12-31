// The wasm tier's dependency injection end to end on WasmKit, wherever it
// runs natively (the Mac and Linux: CI's container, on every pull request):
// the host installs the app's dependency table (the native platform
// services, and an HTTP host over shared/isomer_network_host's), the guest's
// runtime installs the HTTP host as Foundation's transport at start, the
// app's `URLSession` sends through it, and the host's `async` implementation
// answers through the runtime's `resumeAsync` to the guest's fixed
// `swift_ffi_async_resume`: no app-specific export anywhere. On the single-
// threaded probe and on the threaded one (wasm32-unknown-wasip1-threads),
// whose tasks off the main actor must run too (swift_ffi's executor factory:
// the threads runtime's default executor is a cooperative one nothing
// drains in a reactor). These ran in wasm_engine_tests, the Mac's alone,
// which no CI job ran: the threaded case failed from 0.63 to 0.67 unseen.

import Foundation
import IsomerNativePlatformServices
import IsomerNetworkWasmHost
import IsomerWasmKitRuntime
import IsomerWasmRuntime
import XCTest

final class WasmKitNetworkingTests: XCTestCase {
    func testNetworkingDependencyInjection() async throws {
        try await Self.exerciseNetworkingDI(
            name: "WasmKit", wasm: Self.artifactBytes("wasm/network_probe_feature/network_probe.wasm"))
    }

    /// The threaded probe: the dependencies' calls and the main actor on the
    /// host's thread, and the app's other tasks run as well.
    func testThreadedNetworkingDependencyInjection() async throws {
        guard WasmKitRuntime.canRunThreads else { throw XCTSkip("WasmKit can make no shared memory here") }
        try await Self.exerciseNetworkingDI(
            name: "WasmKit-threads",
            wasm: Self.artifactBytes("wasm/network_probe_feature/network_probe_threads.wasm"))
    }

    /// A host that grants the guest nothing: its tasks run all the same, and
    /// its sleeps end. (The executor was installed only as a service was
    /// registered, so a guest with none never ran them.)
    @MainActor
    func testTasksRunWithoutDependencies() async throws {
        try await Self.exerciseNoDependencies(
            name: "a .task that sleeps", wasm: Self.artifactBytes("wasm/ticker_feature/ticker.wasm"),
            lines: ["Count 0", "Count 1", "Count 2", "Count 3"])
    }

    /// The same of a threaded guest: its task gets no answer from a network
    /// it hasn't, and says so.
    @MainActor
    func testThreadedTasksRunWithoutDependencies() async throws {
        guard WasmKitRuntime.canRunThreads else { throw XCTSkip("WasmKit can make no shared memory here") }
        setenv("ISO_NETWORK_SERVER", "http://probe.test:8080", 1)
        defer { unsetenv("ISO_NETWORK_SERVER") }
        try await Self.exerciseNoDependencies(
            name: "the threaded network probe", wasm: Self.artifactBytes("wasm/network_probe_feature/network_probe_threads.wasm"),
            lines: ["Checks", "GET with a header field", "done: "])
    }

    /// The lines come one after another, all but the first from tasks.
    @MainActor
    private static func exerciseNoDependencies(name: String, wasm: [UInt8], lines: [String]) async throws {
        let runtime = WasmKitRuntime()
        var stream: [UInt8] = []
        try runtime.launch(wasm: wasm, hostImports: WasmHostImports(
            onRenderTree: { stream.append(contentsOf: $0) },
            onLog: { print("[\(name)] \($0)") },
            epochMillis: { Date().timeIntervalSince1970 * 1000 },
            onScheduleRender: {}
        ))
        _ = try runtime.call("iso_hot_start", [.f64(390), .f64(680)])
        _ = try runtime.call("iso_hot_render", [])
        XCTAssertTrue(contains(stream, lines[0]), "\(name): \(lines[0]) at first")
        for line in lines.dropFirst() {
            for _ in 0..<2000 where !contains(stream, line) {
                runtime.pumpGuestJobs()
                try? await Task.sleep(nanoseconds: 5_000_000)
                _ = try runtime.call("iso_hot_render", [])
            }
            guard contains(stream, line) else { return XCTFail("\(name): no \(line): its tasks don't run") }
        }
        // Stopped as a host stops it, its last job run: one that came due as
        // the process ends would run off the main thread, and trap.
        _ = try runtime.call("iso_hot_shutdown", [])
        for _ in 0..<200 {
            guard let left = try runtime.call("iso_hot_pending_tasks", [])?.u32Value, left > 0 else { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
            runtime.pumpGuestJobs()
        }
        XCTAssertEqual(try runtime.call("iso_hot_pending_tasks", [])?.u32Value, 0, "\(name): its tasks end with it")
        keptRuntimes.append((runtime, RecordingHTTP()))
    }

    /// An HTTP host whose `send` records the URL and answers as the probe's
    /// server (tools/testing/network_server.js) answers its first check, a
    /// GET of /echo with a header field: an `async throws` host
    /// implementation, like WasmView's URLSession one.
    private final class RecordingHTTP: IsomerNetworkWasmHost.HTTPHost, @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [String] = []
        var requests: [String] { lock.withLock { recorded } }

        func send(method: String, url: String, headers: String, body: [UInt8], timeout: Double) async throws
            -> HTTPHostResponse
        {
            lock.withLock { recorded.append(url) }
            return HTTPHostResponse(
                status: 200, headers: #"[["Content-Type","application/json"],["X-Echo","yes"]]"#,
                body: Array(#"{"method":"\#(method)","url":"/echo","headers":{"x-probe":"probe value"},"body":""}"#.utf8),
                url: "")
        }
    }

    @MainActor
    private static func exerciseNetworkingDI(name: String, wasm: [UInt8]) async throws {
        // The probe (examples' network probe) starts its checks on appear,
        // against the server WasmKit hands it in the host's environment.
        setenv("ISO_NETWORK_SERVER", "http://probe.test:8080", 1)
        defer { unsetenv("ISO_NETWORK_SERVER") }

        let runtime = WasmKitRuntime()
        var stream: [UInt8] = []
        let imports = WasmHostImports(
            onRenderTree: { stream.append(contentsOf: $0) },
            onLog: { print("[\(name) log] \($0)") },
            epochMillis: { Date().timeIntervalSince1970 * 1000 },
            onScheduleRender: {}
        )

        let service = RecordingHTTP()
        var deps = nativePlatformDependencies(namespace: "wasmkit_networking_tests")
        deps[IsomerNetworkWasmHost.NetworkHostKey.isomerHTTP.rawValue] = IsomerNetworkWasmHost.Dependencies.hTTPHost { service }
        runtime.installDependencies(prefix: nativePlatformServicesPrefix, deps)
        try runtime.launch(wasm: wasm, hostImports: imports)

        _ = try runtime.call("iso_hot_start", [.f64(390), .f64(680)])
        _ = try runtime.call("iso_hot_render", [])
        // The probe's onAppear starts a Task that awaits URLSession: let the
        // guest's queued jobs run (a real host drains them on the main
        // queue), then let the host-side async answer land and the resumed
        // task run.
        for _ in 0..<400 where service.requests.isEmpty {
            runtime.pumpGuestJobs()
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertFalse(service.requests.isEmpty, "\(name): the probe's onAppear should request through the injected HTTP host")
        guard let first = service.requests.first else { return }
        XCTAssertEqual(first, "http://probe.test:8080/echo", "\(name): unexpected URL")

        // The patch stream is cumulative: a host that renders as part of its
        // job pump may have emitted the line already.
        let line = "ok GET with a header field"
        for _ in 0..<40 where !contains(stream, line) {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
            runtime.pumpGuestJobs()
            _ = try runtime.call("iso_hot_render", [])
        }
        XCTAssertTrue(contains(stream, line), "\(name): the awaited answer should render the probe's first check as passed")
        // The probe goes on to its other checks, to its last line: work that
        // came due as the process ends would run off the main thread, and
        // trap. Its runtime and host stay for the life of the process (as a
        // threaded instance's do anyway).
        for _ in 0..<2000 where !contains(stream, "done: ") {
            try? await Task.sleep(nanoseconds: 5_000_000)
            runtime.pumpGuestJobs()
            _ = try runtime.call("iso_hot_render", [])
        }
        XCTAssertTrue(contains(stream, "done: "), "\(name): the probe comes to its end")
        keptRuntimes.append((runtime, service))
    }

    @MainActor private static var keptRuntimes: [(any WasmRuntime, RecordingHTTP)] = []

    private static func artifactBytes(_ relative: String) throws -> [UInt8] {
        let dir = ProcessInfo.processInfo.environment["TEST_SRCDIR"] ?? ""
        let workspace = ProcessInfo.processInfo.environment["TEST_WORKSPACE"] ?? "_main"
        return [UInt8](try Data(contentsOf: URL(fileURLWithPath: "\(dir)/\(workspace)/isomer/\(relative)")))
    }

    private static func contains(_ haystack: [UInt8], _ needle: String) -> Bool {
        let n = Array(needle.utf8)
        guard !n.isEmpty, haystack.count >= n.count else { return false }
        return Data(haystack).range(of: Data(n)) != nil
    }
}
