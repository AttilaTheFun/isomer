// A launch's cost, step by step (WasmLaunchSteps), for the three ways a
// feature runs: the shipped reactor interpreted (example_full.wasm), the
// Storybook as a side module over its runtime module interpreted, and the
// same in mixed mode. Each runs `runs` times, its parse included (the
// parsed-module cache forgotten first); the steps are printed, with each
// one's median. And a function profile of the runtime module's
// `_initialize` alone (`<index> <calls> <self ns>`, as corpus_profile's), to
// the test's outputs: which of its functions the native set covers.
//
//   bazel test -c opt //isomer/tests/side_modules:launch_profile --test_output=all

import Foundation
import IsomerMixedRuntime
import IsomerWasmHost
import IsomerWasmKitRuntime
import IsomerWasmRuntime
import SwiftFFIWasmHost
import XCTest

@MainActor
final class LaunchProfile: XCTestCase {
    let runs = 5

    func path(_ relative: String) -> String {
        let dir = ProcessInfo.processInfo.environment["TEST_SRCDIR"] ?? ""
        let workspace = ProcessInfo.processInfo.environment["TEST_WORKSPACE"] ?? "_main"
        return "\(dir)/\(workspace)/isomer/\(relative)"
    }

    func artifact(_ relative: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: URL(fileURLWithPath: path(relative))))
    }

    func text(_ relative: String) throws -> String { String(decoding: try artifact(relative), as: UTF8.self) }

    func imports() -> WasmHostImports {
        WasmHostImports(onRenderTree: { _ in }, onLog: { _ in }, epochMillis: { 1.7e12 }, onScheduleRender: {})
    }

    func now() -> ContinuousClock.Instant { .now }

    func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let (seconds, attoseconds) = (ContinuousClock.now - start).components
        return Double(seconds) * 1000 + Double(attoseconds) / 1e15
    }

    /// Runs `launch` `runs` times and prints each run's steps and the
    /// medians, as "<label>: <step> <median> ms".
    func profile(_ label: String, _ launch: () throws -> [(step: String, milliseconds: Double)]) throws {
        var byStep: [String: [Double]] = [:]
        var order: [String] = []
        WasmLaunchSteps.isRecording = true
        defer { WasmLaunchSteps.isRecording = false }
        for run in 1...runs {
            WasmKitModules.forget()
            _ = WasmLaunchSteps.take()
            let steps = try launch()
            print("\(label) run \(run): " + steps.map { "\($0.step) \(String(format: "%.1f", $0.milliseconds))" }.joined(separator: ", "))
            for (step, ms) in steps {
                if byStep[step] == nil { order.append(step) }
                byStep[step, default: []].append(ms)
            }
        }
        for step in order {
            let sorted = byStep[step]!.sorted()
            print("\(label): \(step) \(String(format: "%.1f", sorted[sorted.count / 2])) ms (median of \(sorted.count))")
        }
    }

    func testTheShippedReactorInterpreted() throws {
        let wasm = try artifact("wasm/example_full_feature/example_full.wasm")
        try profile("reactor, interpreted") {
            let runtime = WasmKitRuntime()
            try runtime.launch(wasm: wasm, hostImports: imports())
            var steps = WasmLaunchSteps.take()
            let start = now()
            _ = try runtime.call("iso_hot_start", [.f64(1024), .f64(768)])
            steps.append(("iso_hot_start", milliseconds(since: start)))
            return steps
        }
    }

    /// The release reactor (only the iso_hot ABI exported, dead code
    /// stripped, names stripped: what an app ships, and what Android's
    /// example packages), against the development one above (every symbol
    /// exported, nothing stripped: what the Apple examples bundle).
    func testTheReleaseReactorInterpreted() throws {
        let wasm = try artifact("wasm/example_full_feature/example_full_release.wasm")
        print("release reactor: \(wasm.count) bytes; development: \((try? artifact("wasm/example_full_feature/example_full.wasm").count) ?? 0) bytes")
        try profile("release reactor, interpreted") {
            let runtime = WasmKitRuntime()
            try runtime.launch(wasm: wasm, hostImports: imports())
            var steps = WasmLaunchSteps.take()
            let start = now()
            _ = try runtime.call("iso_hot_start", [.f64(1024), .f64(768)])
            steps.append(("iso_hot_start", milliseconds(since: start)))
            return steps
        }
    }

    func testASideModuleInterpreted() throws {
        let runtimeModule = try artifact("tests/side_modules/storybook_runtime.wasm")
        let side = try artifact("tests/side_modules/storybook_side.wasm")
        print("runtime module: \(runtimeModule.count) bytes; side module: \(side.count) bytes")
        try profile("side module, interpreted") {
            let runtime = WasmKitRuntime()
            try runtime.launch(wasm: runtimeModule, hostImports: imports())
            try runtime.loadSideModule(wasm: side)
            var steps = WasmLaunchSteps.take()
            let start = now()
            _ = try runtime.call("iso_hot_start", [.f64(1024), .f64(768)])
            steps.append(("iso_hot_start", milliseconds(since: start)))
            return steps
        }
    }

    func testASideModuleMixed() throws {
        let runtimeModule = try artifact("tests/side_modules/storybook_runtime.wasm")
        let side = try artifact("tests/side_modules/storybook_side.wasm")
        let native = MixedNativePart(
            shim: try artifact("tests/side_modules/storybook_native_generated/shim.wasm"),
            slots: try text("tests/side_modules/storybook_native_generated/slots.txt"),
            routed: Set(try text("tests/side_modules/storybook_routed.txt").split(separator: "\n").map(String.init)))
        try profile("side module, mixed") {
            let mixed = MixedWasmKitRuntime(native: native)
            defer { mixed.release() }
            try mixed.launch(wasm: runtimeModule, hostImports: imports())
            try mixed.loadSideModule(wasm: side)
            var steps = WasmLaunchSteps.take()
            let start = now()
            _ = try mixed.call("iso_hot_start", [.f64(1024), .f64(768)])
            // The call runs on the guest's thread: until it's idle again
            // (the main thread answering what it asks meanwhile).
            let deadline = Date(timeIntervalSinceNow: 60)
            repeat {
                RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.0005))
            } while !mixed.isIdle && Date() < deadline
            steps.append(("iso_hot_start (to the guest idle)", milliseconds(since: start)))
            XCTAssertTrue(mixed.isNative)
            return steps
        }
    }

    /// The runtime module's functions the first build calls (`iso_hot_start`
    /// of the Storybook as a side module, interpreted), profiled: the
    /// profile after the launch and after the first build, to the test's
    /// outputs (`<index> <calls> <self ns>`), for `wasm_mixed profile-set` and
    /// a diff against the native set (corpus_native_set.txt).
    func testTheFirstBuildsRuntimeFunctionsProfiled() throws {
        let runtimeModule = try artifact("tests/side_modules/storybook_runtime.wasm")
        let side = try artifact("tests/side_modules/storybook_side.wasm")
        let runtime = WasmKitRuntime()
        let profile = WasmKitFunctionProfile()
        runtime.profile = profile
        try runtime.launch(wasm: runtimeModule, hostImports: imports())
        try runtime.loadSideModule(wasm: side)
        let outputs = ProcessInfo.processInfo.environment["TEST_UNDECLARED_OUTPUTS_DIR"] ?? NSTemporaryDirectory()
        try profile.report().write(toFile: outputs + "/launched_profile.txt", atomically: true, encoding: .utf8)
        _ = try runtime.call("iso_hot_start", [.f64(1024), .f64(768)])
        try profile.report().write(toFile: outputs + "/first_build_profile.txt", atomically: true, encoding: .utf8)
    }

    /// The runtime module's functions mixed mode's first build runs
    /// interpreted (the native part bypasses the interpreter, so the profile
    /// is what the native set misses), to the test's outputs.
    func testTheFirstBuildsInterpretedFunctionsInMixedMode() throws {
        let runtimeModule = try artifact("tests/side_modules/storybook_runtime.wasm")
        let side = try artifact("tests/side_modules/storybook_side.wasm")
        let native = MixedNativePart(
            shim: try artifact("tests/side_modules/storybook_native_generated/shim.wasm"),
            slots: try text("tests/side_modules/storybook_native_generated/slots.txt"),
            routed: Set(try text("tests/side_modules/storybook_routed.txt").split(separator: "\n").map(String.init)))
        let mixed = MixedWasmKitRuntime(native: native)
        defer { mixed.release() }
        let profile = WasmKitFunctionProfile()
        mixed.profile = profile
        try mixed.launch(wasm: runtimeModule, hostImports: imports())
        try mixed.loadSideModule(wasm: side)
        _ = try mixed.call("iso_hot_start", [.f64(1024), .f64(768)])
        let deadline = Date(timeIntervalSinceNow: 60)
        repeat {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.0005))
        } while !mixed.isIdle && Date() < deadline
        XCTAssertTrue(mixed.isNative)
        let outputs = ProcessInfo.processInfo.environment["TEST_UNDECLARED_OUTPUTS_DIR"] ?? NSTemporaryDirectory()
        try profile.report().write(toFile: outputs + "/mixed_first_build_interpreted.txt", atomically: true, encoding: .utf8)
    }

    /// The runtime module's `_initialize` (and its dependencies' registers),
    /// profiled function by function: what runs at a launch before the
    /// feature does.
    func testTheRuntimeModulesInitializeProfiled() throws {
        let runtimeModule = try artifact("tests/side_modules/storybook_runtime.wasm")
        let runtime = WasmKitRuntime()
        let profile = WasmKitFunctionProfile()
        runtime.profile = profile
        try runtime.launch(wasm: runtimeModule, hostImports: imports())
        let report = profile.report()
        let outputs = ProcessInfo.processInfo.environment["TEST_UNDECLARED_OUTPUTS_DIR"] ?? NSTemporaryDirectory()
        try report.write(toFile: outputs + "/initialize_profile.txt", atomically: true, encoding: .utf8)
        let lines = report.split(separator: "\n")
        var totalNanos: UInt64 = 0
        var functions = 0
        for line in lines {
            let parts = line.split(separator: " ")
            guard parts.count == 3, let nanos = UInt64(parts[2]), let calls = Int(parts[1]), calls > 0 else { continue }
            totalNanos += nanos
            functions += 1
        }
        print("_initialize profiled: \(functions) functions ran, \(totalNanos / 1_000_000) ms of interpreted time (profiled, slower)")
    }
}
