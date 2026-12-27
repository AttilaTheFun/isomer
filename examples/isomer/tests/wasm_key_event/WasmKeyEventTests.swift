// A field's key reaches a wasm page and is answered at once
// (`iso_hot_key_event`, through WasmFeatureRuntime.sendKey, as Android's
// WasmView sends it): the page takes Return (`.onKeyPress(.return)`), says
// so, and draws the change; a key it doesn't take is answered "not taken",
// so the field types it.

import Foundation
import IsomerWasmHost
import IsomerWasmKitRuntime
import IsomerWasmRuntime
import SwiftFFIWasmHost
import XCTest

@MainActor
final class WasmKeyEventTests: XCTestCase {
    func path(_ relative: String) -> String {
        let dir = ProcessInfo.processInfo.environment["TEST_SRCDIR"] ?? ""
        let workspace = ProcessInfo.processInfo.environment["TEST_WORKSPACE"] ?? "_main"
        return "\(dir)/\(workspace)/isomer/\(relative)"
    }

    func testAFieldsKeyReachesThePage() throws {
        let wasm = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path("tests/wasm_key_event/key_press.wasm"))))
        var stream: [UInt8] = []
        let feature = WasmFeatureRuntime(runtime: { _ in WasmKitRuntime() })
        defer { feature.forceShutdown() }
        feature.epochMillis = { 1.7e12 }
        feature.onTree = { stream += $0 }
        feature.resize(width: 390, height: 680)
        feature.load(bundle: WasmBundle(label: "key_press", wasm: wasm))
        let runtime = try XCTUnwrap(feature.engineRuntime, feature.status)
        _ = try runtime.call("iso_hot_render", [])
        let keys = try XCTUnwrap(Self.keysID(in: stream), "no field takes keys in the first frame")
        XCTAssertTrue(Self.contains(stream, "Returns: 0"))

        XCTAssertFalse(feature.sendKey(id: keys, value: "d\u{1F}a\u{1F}a"), "a key the field doesn't take")
        XCTAssertTrue(feature.sendKey(id: keys, value: "d\u{1F}\r\u{1F}\r"), "Return, which the field takes")
        let drawn = stream.count
        _ = try runtime.call("iso_hot_render", [])
        XCTAssertTrue(Self.contains(Array(stream[drawn...]), "Returns: 1"), "the page didn't draw the key it took")
    }

    /// The system's Reduce Motion, changed in its Settings while the app is
    /// behind them, reaches the page as the app comes back.
    func testAChangedSettingReachesThePageAsItsAppComesBack() throws {
        let wasm = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path("tests/wasm_key_event/key_press.wasm"))))
        var stream: [UInt8] = []
        var motion = "0"
        let feature = WasmFeatureRuntime(runtime: { _ in WasmKitRuntime() })
        defer { feature.forceShutdown() }
        feature.epochMillis = { 1.7e12 }
        feature.hostValue = { $0 == "reduceMotion" ? motion : nil }
        feature.onTree = { stream += $0 }
        feature.resize(width: 390, height: 680)
        feature.load(bundle: WasmBundle(label: "key_press", wasm: wasm))
        let runtime = try XCTUnwrap(feature.engineRuntime, feature.status)
        _ = try runtime.call("iso_hot_render", [])
        XCTAssertTrue(Self.contains(stream, "Motion: full"))

        feature.setScenePhase(1)
        feature.setScenePhase(2)
        motion = "1"
        let drawn = stream.count
        feature.setScenePhase(0)
        _ = try runtime.call("iso_hot_render", [])
        XCTAssertTrue(Self.contains(Array(stream[drawn...]), "Motion: reduced"), "the page kept the old setting")
    }

    /// The page launched off the main thread (`loadOffMain`: instantiation,
    /// `_initialize` and the first build on a thread of their own) draws its
    /// first frame back on this one and takes keys as one loaded here does.
    func testAPageLaunchedOffTheMainThreadDrawsAndTakesKeys() async throws {
        let wasm = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path("tests/wasm_key_event/key_press.wasm"))))
        var stream: [UInt8] = []
        var lines: [String] = []
        let feature = WasmFeatureRuntime(runtime: { _ in WasmKitRuntime() }, log: { lines.append($0) })
        defer { feature.forceShutdown() }
        feature.epochMillis = { 1.7e12 }
        feature.onTree = { stream += $0 }
        feature.resize(width: 390, height: 680)
        await feature.loadOffMain(bundle: WasmBundle(label: "key_press", wasm: wasm))
        let runtime = try XCTUnwrap(feature.engineRuntime, feature.status)
        XCTAssertEqual(feature.status, "Loaded key_press")
        // The first build's tree, posted to this thread.
        for _ in 0..<200 where Self.keysID(in: stream) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let keys = try XCTUnwrap(Self.keysID(in: stream), "no first frame came back")
        XCTAssertTrue(Self.contains(stream, "Returns: 0"))
        XCTAssertTrue(feature.sendKey(id: keys, value: "d\u{1F}\r\u{1F}\r"), "Return, which the field takes")
        let drawn = stream.count
        _ = try runtime.call("iso_hot_render", [])
        XCTAssertTrue(Self.contains(Array(stream[drawn...]), "Returns: 1"), "the page didn't draw the key it took")
        // Its first frame's log says the launch and start ran elsewhere.
        for _ in 0..<200 where !lines.contains(where: { $0.hasPrefix("launch: ") }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let timings = try XCTUnwrap(lines.first { $0.hasPrefix("launch: ") }, "\(lines)")
        XCTAssertTrue(timings.contains("launch (off the main thread)"), timings)
        XCTAssertTrue(timings.contains("start (off the main thread)"), timings)
    }

    /// A launch records its steps only while a profile has recording on:
    /// an app's launches keep nothing.
    func testLaunchStepsAreRecordedOnlyWhenAsked() throws {
        let wasm = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path("tests/wasm_key_event/key_press.wasm"))))
        func launch() throws {
            let imports = WasmHostImports(onRenderTree: { _ in }, onLog: { _ in }, epochMillis: { 1.7e12 }, onScheduleRender: {})
            try WasmKitRuntime().launch(wasm: wasm, hostImports: imports)
        }
        _ = WasmLaunchSteps.take()
        try launch()
        XCTAssertTrue(WasmLaunchSteps.take().isEmpty, "a launch recorded steps with recording off")
        WasmLaunchSteps.isRecording = true
        defer { WasmLaunchSteps.isRecording = false }
        try launch()
        let steps = WasmLaunchSteps.take().map(\.step)
        XCTAssertTrue(steps.contains("instantiate"), "\(steps)")
        XCTAssertTrue(steps.contains("_initialize"), "\(steps)")
    }

    /// A launch off the main thread still answers the guest's host calls on
    /// the main thread: what it asks (`host_value`: the runtime's first frame
    /// reads its `env:` settings), what it logs, the frames it delivers and
    /// asks for, each checked where it runs (dispatchPrecondition traps off
    /// the main queue) and counted.
    func testALaunchOffTheMainThreadAnswersHostCallsOnTheMainThread() async throws {
        let wasm = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path("tests/wasm_key_event/key_press.wasm"))))
        final class Calls: @unchecked Sendable {
            var onMain: [String: Int] = [:]
            var offMain: [String] = []
            func note(_ name: String) {
                if Thread.isMainThread { onMain[name, default: 0] += 1 } else { offMain.append(name) }
            }
        }
        let calls = Calls()
        let feature = WasmFeatureRuntime(runtime: { _ in WasmKitRuntime() }, log: { _ in
            dispatchPrecondition(condition: .onQueue(.main))
            calls.note("log")
        })
        defer { feature.forceShutdown() }
        feature.epochMillis = { 1.7e12 }
        feature.hostValue = { _ in
            dispatchPrecondition(condition: .onQueue(.main))
            calls.note("host_value")
            return nil
        }
        feature.onTree = { _ in
            dispatchPrecondition(condition: .onQueue(.main))
            calls.note("render_tree")
        }
        feature.onScheduleRender = {
            dispatchPrecondition(condition: .onQueue(.main))
            calls.note("schedule_render")
        }
        feature.resize(width: 390, height: 680)
        await feature.loadOffMain(bundle: WasmBundle(label: "key_press", wasm: wasm))
        XCTAssertEqual(feature.status, "Loaded key_press")
        for _ in 0..<200 where calls.onMain["render_tree"] == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(calls.offMain, [], "host calls answered off the main thread")
        XCTAssertNotNil(calls.onMain["host_value"], "the first build asked no host value: \(calls.onMain)")
        XCTAssertNotNil(calls.onMain["render_tree"], "no frame came back: \(calls.onMain)")
    }

    /// A load made while a launch off the main thread runs wins: the launch
    /// gives up, its engine released, and the feature is the later load's.
    func testALoadWhileALaunchRunsElsewhereWins() async throws {
        let wasm = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path("tests/wasm_key_event/key_press.wasm"))))
        let feature = WasmFeatureRuntime(runtime: { _ in WasmKitRuntime() })
        defer { feature.forceShutdown() }
        feature.epochMillis = { 1.7e12 }
        feature.resize(width: 390, height: 680)
        let elsewhere = Task { @MainActor in
            await feature.loadOffMain(bundle: WasmBundle(label: "elsewhere", wasm: wasm))
        }
        // While it runs (the first await is its launch's thread).
        await Task.yield()
        feature.load(bundle: WasmBundle(label: "here", wasm: wasm))
        let here = try XCTUnwrap(feature.engineRuntime, feature.status)
        await elsewhere.value
        XCTAssertTrue(feature.engineRuntime === here, "the launch elsewhere replaced the later load")
        XCTAssertEqual(feature.status, "Loaded here")
    }

    /// The id a field's keys are reported under (TreeEncoder's
    /// `<handle>.keys` parameter, its handle lowercase letters and digits),
    /// as the tree's bytes carry it.
    static func keysID(in stream: [UInt8]) -> String? {
        let suffix = Array(".keys".utf8)
        var index = 0
        while index + suffix.count <= stream.count {
            if Array(stream[index..<index + suffix.count]) == suffix {
                var start = index
                while start > 0, isHandle(stream[start - 1]) { start -= 1 }
                if start < index { return String(decoding: stream[start..<index + suffix.count], as: UTF8.self) }
            }
            index += 1
        }
        return nil
    }

    static func isHandle(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
    }

    static func contains(_ stream: [UInt8], _ text: String) -> Bool {
        let needle = Array(text.utf8)
        guard needle.count <= stream.count else { return false }
        return (0...(stream.count - needle.count)).contains { Array(stream[$0..<$0 + needle.count]) == needle }
    }
}
