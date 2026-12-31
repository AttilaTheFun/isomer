// The Storybook's app as a side module over a runtime module renders, under
// WasmKit, exactly what its self-contained reactor renders: the first frame,
// then a tap on every tap target of the first frame (each story's page), the
// render streams compared byte for byte. The time the guest reads is fixed
// and its Swift jobs aren't run (nothing drains the main queue while the
// test holds it), so both runs are deterministic.
//
// And the same feature as a host loads it: a side-module bundle over the
// runtime module given to WasmFeatureRuntime, both read from their files by
// the engine (`WasmModuleSource.file`), renders the same stream.

import Foundation
import IsomerWasmHost
import IsomerWasmKitRuntime
import IsomerWasmRuntime
import SwiftFFIWasmHost
import XCTest

@MainActor
final class SideModuleRenderTests: XCTestCase {
    func path(_ relative: String) -> String {
        let dir = ProcessInfo.processInfo.environment["TEST_SRCDIR"] ?? ""
        let workspace = ProcessInfo.processInfo.environment["TEST_WORKSPACE"] ?? "_main"
        return "\(dir)/\(workspace)/isomer/\(relative)"
    }

    func artifact(_ relative: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: URL(fileURLWithPath: path(relative))))
    }

    /// Launches `main` (and loads `side` over it), then renders, taps every
    /// first-frame tap target in turn, rendering after each; the stream.
    func drive(main: [UInt8], side: [UInt8]?) throws -> (stream: [UInt8], taps: Int) {
        var stream: [UInt8] = []
        let runtime = WasmKitRuntime()
        try runtime.launch(wasm: main, hostImports: WasmHostImports(
            onRenderTree: { stream.append(contentsOf: $0) },
            onLog: { _ in },
            epochMillis: { 1.7e12 },
            onScheduleRender: {}))
        if let side { try runtime.loadSideModule(wasm: side) }
        _ = try runtime.call("iso_hot_start", [.f64(1024), .f64(768)])
        let taps = try tapThrough(runtime, stream: { stream })
        return (stream, taps)
    }

    /// Renders a started feature, then taps every first-frame tap target in
    /// turn, rendering after each; the taps.
    func tapThrough(_ runtime: any WasmRuntime, stream: () -> [UInt8]) throws -> Int {
        _ = try runtime.call("iso_hot_render", [])
        let ids = TapTargets.ids(stream())
        XCTAssertFalse(ids.isEmpty, "no tap targets in the first frame")
        for id in ids {
            let idBytes = Array(id.utf8)
            let idPointer = try runtime.call("iso_hot_alloc", [.i32(Int32(idBytes.count))])?.u32Value ?? 0
            runtime.writeBytes(idPointer, idBytes)
            let valuePointer = try runtime.call("iso_hot_alloc", [.i32(1)])?.u32Value ?? 0
            _ = try runtime.call("iso_hot_event", [
                .i32(Int32(bitPattern: idPointer)), .i32(Int32(idBytes.count)), .i32(Int32(bitPattern: valuePointer)), .i32(0),
            ])
            _ = try runtime.call("iso_hot_render", [])
        }
        return ids.count
    }

    func testSideModuleRendersAsTheReactor() throws {
        let reactor = try drive(main: try artifact("wasm/example_full_feature/example_full.wasm"), side: nil)
        let linked = try drive(
            main: try artifact("tests/side_modules/storybook_runtime.wasm"),
            side: try artifact("tests/side_modules/storybook_side.wasm"))
        XCTAssertGreaterThan(reactor.taps, 50)
        XCTAssertEqual(linked.taps, reactor.taps)
        XCTAssertEqual(linked.stream.count, reactor.stream.count)
        XCTAssertTrue(linked.stream == reactor.stream, "the render streams differ")
    }

    /// The feature as a host loads it: WasmFeatureRuntime given the runtime
    /// module once (interpreted, read from its file by the engine) and the
    /// side module as a bundle (from its file too) renders what the reactor
    /// renders, tap for tap.
    func testFeatureOverRuntimeModuleRendersAsTheReactor() throws {
        let reactor = try drive(main: try artifact("wasm/example_full_feature/example_full.wasm"), side: nil)

        var stream: [UInt8] = []
        let feature = WasmFeatureRuntime(runtime: { _ in
            XCTFail("a side-module bundle made a reactor's engine")
            return WasmKitRuntime()
        })
        defer { feature.forceShutdown() }
        feature.epochMillis = { 1.7e12 }
        feature.onTree = { stream += $0 }
        // Started at the size the reactor was; frames come from the test's
        // calls (the frame the load schedules is never pumped: nothing runs
        // the main queue).
        feature.resize(width: 1024, height: 768)
        feature.runtimeModule = .interpreted(
            name: "storybook_runtime", source: .file(path: path("tests/side_modules/storybook_runtime.wasm")))
        feature.load(bundle: WasmServiceBundle(
            label: "storybook", module: .file(path: path("tests/side_modules/storybook_side.wasm")),
            kind: .sideModule(runtime: "storybook_runtime")))
        XCTAssertEqual(feature.status, "Loaded storybook")
        let runtime = try XCTUnwrap(feature.engineRuntime)
        XCTAssertTrue(runtime is WasmKitRuntime)
        let taps = try tapThrough(runtime, stream: { stream })

        XCTAssertGreaterThan(reactor.taps, 50)
        XCTAssertEqual(taps, reactor.taps)
        XCTAssertEqual(stream.count, reactor.stream.count)
        XCTAssertTrue(stream == reactor.stream, "the render streams differ")
    }

    /// Two features in one runtime (docs/roadmap.md, "a root per feature"):
    /// the Storybook's and the corpus' side modules over the Storybook's
    /// runtime module, each started as a root of its own. Each draws under
    /// its handle (root 0 draws nothing), a tap in one draws only it, and
    /// one stopped and started again reuses its loaded module.
    func testTwoFeaturesShareOneRuntime() throws {
        let runtime = WasmKitRuntime()
        var trees: [Int32: [UInt8]] = [:]
        var rootFrames = 0
        var imports = WasmHostImports(
            onRenderTree: { _ in rootFrames += 1 }, onLog: { _ in }, epochMillis: { 1.7e12 }, onScheduleRender: {})
        imports.onFeatureTree = { handle, bytes in trees[handle, default: []] += bytes }
        try runtime.launch(wasm: try artifact("tests/side_modules/storybook_runtime.wasm"), hostImports: imports)
        let storybookModule = try artifact("tests/side_modules/storybook_side.wasm")
        let corpusModule = try artifact("tests/side_modules/corpus_side.wasm")

        let storybook = try runtime.startFeature(sideModule: storybookModule, width: 1024, height: 768)
        let corpus = try runtime.startFeature(sideModule: corpusModule, width: 390, height: 844)
        XCTAssertNotEqual(storybook, corpus)
        XCTAssertEqual(runtime.sideModulesLoaded, 2)
        _ = try runtime.call("iso_hot_feature_render", [.i32(storybook)])
        _ = try runtime.call("iso_hot_feature_render", [.i32(corpus)])
        let storybookTree = trees[storybook, default: []]
        let corpusTree = trees[corpus, default: []]
        XCTAssertFalse(storybookTree.isEmpty, "the Storybook drew under its handle")
        XCTAssertFalse(corpusTree.isEmpty, "the corpus drew under its handle")
        XCTAssertNotEqual(storybookTree, corpusTree)
        // Every root that wants a frame asked to draw (iso_hot_render_pending,
        // root 0's too): root 0, which runs no app, draws nothing.
        _ = try runtime.call("iso_hot_render_pending", [])
        XCTAssertEqual(rootFrames, 0, "root 0 drew nothing")
        let corpusBefore = trees[corpus, default: []].count

        // A tap in the Storybook: a frame for it, none for the corpus.
        let id = try XCTUnwrap(TapTargets.unselectedRow(storybookTree), "no tap target in the Storybook's frame")
        let idBytes = Array(id.utf8)
        let idPointer = try runtime.call("iso_hot_alloc", [.i32(Int32(idBytes.count))])?.u32Value ?? 0
        runtime.writeBytes(idPointer, idBytes)
        let valuePointer = try runtime.call("iso_hot_alloc", [.i32(1)])?.u32Value ?? 0
        _ = try runtime.call("iso_hot_feature_event", [
            .i32(storybook), .i32(Int32(bitPattern: idPointer)), .i32(Int32(idBytes.count)),
            .i32(Int32(bitPattern: valuePointer)), .i32(0),
        ])
        // Every root that wants a frame drawn, as the host's frame does: the
        // Storybook's, which the tap changed, and no other.
        let storybookBefore = trees[storybook, default: []].count
        _ = try runtime.call("iso_hot_render_pending", [])
        XCTAssertGreaterThan(trees[storybook, default: []].count, storybookBefore, "the tap drew the Storybook")
        XCTAssertEqual(trees[corpus, default: []].count, corpusBefore, "and not the corpus")
        XCTAssertEqual(rootFrames, 0, "nor root 0")

        // Stopped and started again: its module reused, not loaded twice.
        runtime.stopFeature(storybook)
        let again = try runtime.startFeature(sideModule: storybookModule, width: 1024, height: 768)
        XCTAssertNotEqual(again, storybook)
        XCTAssertEqual(runtime.sideModulesLoaded, 2, "the Storybook's module was loaded again")
        _ = try runtime.call("iso_hot_feature_render", [.i32(again)])
        XCTAssertFalse(trees[again, default: []].isEmpty, "the Storybook drew again under its new handle")
    }

    /// The same feature loaded off the main thread (`loadOffMain`): the side
    /// module's load (its parse, instantiation and constructors) runs there
    /// too, and the feature takes every tap the reactor takes.
    func testFeatureOverRuntimeModuleLoadedOffTheMainThread() async throws {
        let reactor = try drive(main: try artifact("wasm/example_full_feature/example_full.wasm"), side: nil)

        var stream: [UInt8] = []
        var lines: [String] = []
        let feature = WasmFeatureRuntime(runtime: { _ in
            XCTFail("a side-module bundle made a reactor's engine")
            return WasmKitRuntime()
        }, log: { lines.append($0) })
        defer { feature.forceShutdown() }
        feature.epochMillis = { 1.7e12 }
        feature.onTree = { stream += $0 }
        feature.resize(width: 1024, height: 768)
        feature.runtimeModule = .interpreted(
            name: "storybook_runtime", source: .file(path: path("tests/side_modules/storybook_runtime.wasm")))
        await feature.loadOffMain(bundle: WasmServiceBundle(
            label: "storybook", module: .file(path: path("tests/side_modules/storybook_side.wasm")),
            kind: .sideModule(runtime: "storybook_runtime")))
        XCTAssertEqual(feature.status, "Loaded storybook")
        let runtime = try XCTUnwrap(feature.engineRuntime)
        // Its first frame, and with it the launch's timings: the side module
        // loaded off the main thread.
        for _ in 0..<300 where !lines.contains(where: { $0.hasPrefix("launch: ") }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let timings = try XCTUnwrap(lines.first { $0.hasPrefix("launch: ") }, "\(lines)")
        XCTAssertTrue(timings.contains("side module (off the main thread)"), timings)
        let taps = try tapThrough(runtime, stream: { stream })
        XCTAssertGreaterThan(reactor.taps, 50)
        XCTAssertEqual(taps, reactor.taps)
    }

    /// A side module naming another runtime build, or loaded with none
    /// given, is refused (a side module binds to its runtime's exact build).
    func testSideModuleOfAnotherRuntimeIsRefused() throws {
        let feature = WasmFeatureRuntime(runtime: { _ in WasmKitRuntime() })
        let bundle = WasmServiceBundle(
            label: "storybook", module: .file(path: path("tests/side_modules/storybook_side.wasm")),
            kind: .sideModule(runtime: "storybook_runtime"))
        feature.load(bundle: bundle)
        XCTAssertTrue(feature.status.hasPrefix("Load failed"), feature.status)
        XCTAssertNil(feature.engineRuntime)
        feature.runtimeModule = .interpreted(
            name: "another_runtime", source: .file(path: path("tests/side_modules/storybook_runtime.wasm")))
        feature.load(bundle: bundle)
        XCTAssertTrue(feature.status.contains("not of the host's (another_runtime)"), feature.status)
        XCTAssertNil(feature.engineRuntime)
    }

    /// A module read from its file is the bytes; so is a region of one (an
    /// Android asset in its APK), and a region past the file's end is an
    /// error, not a short module.
    func testModuleFromAFileIsItsBytes() throws {
        let file = path("tests/side_modules/storybook_side.wasm")
        let bytes = try artifact("tests/side_modules/storybook_side.wasm")
        XCTAssertGreaterThan(bytes.count, 4096)
        XCTAssertTrue(try WasmModuleSource.file(path: file).read() == bytes)
        XCTAssertTrue(try WasmModuleSource.bytes(bytes).read() == bytes)
        XCTAssertEqual(
            try WasmModuleSource.file(path: file, offset: 1000, length: 3000).read(), Array(bytes[1000..<4000]))
        XCTAssertEqual(try WasmModuleSource.file(path: file, offset: 1000).read(), Array(bytes[1000...]))
        XCTAssertEqual(try WasmModuleSource.file(path: file, offset: 1000, length: 0).read(), [])
        XCTAssertThrowsError(try WasmModuleSource.file(path: file, offset: bytes.count - 10, length: 20).read())
        XCTAssertThrowsError(try WasmModuleSource.file(path: file + ".missing").read())
        // The bundle's bytes, as hosts that read `wasm` see them.
        XCTAssertTrue(WasmServiceBundle(label: "side", module: .file(path: file)).wasm == bytes)
    }
}
