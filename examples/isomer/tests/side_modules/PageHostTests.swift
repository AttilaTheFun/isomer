// WasmPageHost (shared/wasm_host): pages over one shared runtime, as an app
// whose screens are native and wasm pages opens and closes them. The
// Storybook's and the corpus' side modules over the Storybook's runtime
// module: both open at once, each drawing to its own view; a tap reaching
// only its page; two pages of one module; a page not shown kept running and
// going only with its owner; calls after a close; the first frames handed
// over as the page opens; a page closed and opened again reusing its module;
// the runtime let go, once no page is open, when its modules are past
// budget; two modules opened together, loaded one at a time; and a page's
// event while another module loads, held until it has.

import Foundation
import IsomerWasmHost
import IsomerWasmKitRuntime
import IsomerWasmRuntime
import SwiftFFIWasmHost
import XCTest

/// A page's frames, kept where a test's child tasks may add to them.
@MainActor
final class FrameLog {
    var bytes: [UInt8] = []
}

@MainActor
final class PageHostTests: XCTestCase {
    func path(_ relative: String) -> String {
        let dir = ProcessInfo.processInfo.environment["TEST_SRCDIR"] ?? ""
        let workspace = ProcessInfo.processInfo.environment["TEST_WORKSPACE"] ?? "_main"
        return "\(dir)/\(workspace)/isomer/\(relative)"
    }

    func artifact(_ relative: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: URL(fileURLWithPath: path(relative))))
    }

    func host() throws -> WasmPageHost {
        WasmPageHost(runtimeModule: try artifact("tests/side_modules/storybook_runtime.wasm"), engine: { WasmKitRuntime() })
    }

    /// Lets the main queue run (the host's scheduled renders) until `done`.
    func settle(_ done: () -> Bool) async throws {
        for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// Lets the main queue run until `count` stops changing (no frame in a
    /// while): what a page draws on its own has been drawn.
    func quiet(_ count: () -> Int) async throws {
        var last = -1
        var still = 0
        for _ in 0..<300 {
            let now = count()
            still = now == last ? still + 1 : 0
            if still >= 10 { return }
            last = now
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testPagesOverOneRuntime() async throws {
        let host = try host()
        let storybook = try artifact("tests/side_modules/storybook_side.wasm")
        let corpus = try artifact("tests/side_modules/corpus_side.wasm")
        var storybookFrames: [UInt8] = []
        var corpusFrames: [UInt8] = []
        var asked: Set<String> = []
        host.hostValue = { asked.insert($0); return $0 == "reduceMotion" ? "1" : nil }

        var first: WasmPage? = try await host.open(page: storybook, width: 1024, height: 768) { storybookFrames += $0 }
        let second = try await host.open(page: corpus, width: 390, height: 844) { corpusFrames += $0 }
        // Its first frames come with the open, buffered while it started.
        XCTAssertFalse(storybookFrames.isEmpty, "the Storybook page's first frame came with its open")
        XCTAssertFalse(corpusFrames.isEmpty, "the corpus page's first frame came with its open")
        XCTAssertEqual(host.earlyFrames, 0, "no frame left waiting for a page")
        XCTAssertEqual(host.openPages, 2)
        XCTAssertEqual(host.modulesLoaded, 2)
        XCTAssertEqual(host.launches, 1, "one runtime for both pages")
        XCTAssertTrue(asked.contains("reduceMotion"), "a page asks its host for the system's settings: \(asked)")

        // A tap on the Storybook page draws it (done drawing on its own
        // first).
        try await quiet { storybookFrames.count }
        let id = try XCTUnwrap(TapTargets.unselectedRow(storybookFrames), "no tap target on the Storybook page")
        let before = storybookFrames.count
        first?.send(id: id, value: "")
        try await settle { storybookFrames.count > before }
        try await quiet { storybookFrames.count }
        XCTAssertGreaterThan(storybookFrames.count, before, "the tap drew the Storybook page")

        // And one on the corpus page not the Storybook page, which draws
        // nothing on its own (the corpus page does: a task of its own taps
        // its parts for as long as it is open).
        let corpusID = try XCTUnwrap(TapTargets.ids(corpusFrames).first, "no tap target on the corpus page")
        let drawn = (storybookFrames.count, corpusFrames.count)
        second.send(id: corpusID, value: "")
        try await settle { corpusFrames.count > drawn.1 }
        try await quiet { storybookFrames.count }
        XCTAssertGreaterThan(corpusFrames.count, drawn.1, "the corpus page draws")
        XCTAssertEqual(storybookFrames.count, drawn.0, "and not the Storybook page")

        // Let go and opened again: its module reused.
        first = nil
        XCTAssertEqual(host.openPages, 1, "the page went with its owner")
        var again: [UInt8] = []
        var reopened: WasmPage? = try await host.open(page: storybook, width: 1024, height: 768) { again += $0 }
        XCTAssertFalse(again.isEmpty, "the Storybook page drew again")
        XCTAssertEqual(host.modulesLoaded, 2, "its module was reused, not loaded again")

        // Past budget with no page open: the runtime goes; the next page
        // launches it anew.
        host.moduleBudget = 1
        reopened = nil
        XCTAssertEqual(host.modulesLoaded, 2, "a page still open keeps the runtime")
        second.close()
        XCTAssertEqual(host.modulesLoaded, 0, "no page open and past budget: the runtime was let go")
        var fresh: [UInt8] = []
        let next = try await host.open(page: corpus, width: 390, height: 844) { fresh += $0 }
        XCTAssertFalse(fresh.isEmpty, "a page drew in the new runtime")
        XCTAssertEqual(host.launches, 2)
        XCTAssertEqual(host.modulesLoaded, 1)
        _ = (reopened, next)
    }

    /// Two different modules opened together: their loads take turns on the
    /// one linker (never two at once), and both pages open and draw.
    func testTwoModulesOpenedTogether() async throws {
        let host = try host()
        let storybook = try artifact("tests/side_modules/storybook_side.wasm")
        let corpus = try artifact("tests/side_modules/corpus_side.wasm")
        let a = FrameLog(), b = FrameLog()
        let first = Task { try await host.open(page: storybook, width: 1024, height: 768) { a.bytes += $0 } }
        let second = Task { try await host.open(page: corpus, width: 390, height: 844) { b.bytes += $0 } }
        let (pageA, pageB) = try await (first.value, second.value)
        XCTAssertNotEqual(pageA.handle, pageB.handle)
        XCTAssertEqual(host.modulesLoaded, 2, "both modules loaded, each once")
        XCTAssertEqual(host.launches, 1)
        XCTAssertFalse(host.isLoading)
        try await quiet { a.bytes.count + b.bytes.count }
        XCTAssertFalse(a.bytes.isEmpty, "the Storybook page drew")
        XCTAssertFalse(b.bytes.isEmpty, "the corpus page drew")
        XCTAssertEqual(host.earlyFrames, 0)
    }

    /// A page's event, sent while another page's module loads off the main
    /// thread, waits for the load (no guest code beside the constructors)
    /// and then reaches its page.
    func testAnEventWhileAnotherModuleLoads() async throws {
        let host = try host()
        let storybook = try artifact("tests/side_modules/storybook_side.wasm")
        let corpus = try artifact("tests/side_modules/corpus_side.wasm")
        let a = FrameLog(), b = FrameLog()
        let pageA = try await host.open(page: storybook, width: 1024, height: 768) { a.bytes += $0 }
        try await quiet { a.bytes.count }
        let id = try XCTUnwrap(TapTargets.unselectedRow(a.bytes), "no tap target")
        let before = a.bytes.count

        let opening = Task { try await host.open(page: corpus, width: 390, height: 844) { b.bytes += $0 } }
        try await settle { host.isLoading }
        XCTAssertTrue(host.isLoading, "the corpus module is loading")
        pageA.send(id: id, value: "")
        pageA.resize(width: 1000, height: 700)
        XCTAssertFalse(pageA.sendKey(id: id, value: "x"), "a key isn't taken while a module loads")
        XCTAssertEqual(a.bytes.count, before, "nothing ran into the guest during the load")

        let pageB = try await opening.value
        try await settle { a.bytes.count > before }
        try await quiet { a.bytes.count + b.bytes.count }
        XCTAssertGreaterThan(a.bytes.count, before, "the tap reached its page once the load was done")
        XCTAssertFalse(b.bytes.isEmpty, "and the page loading meanwhile opened")
        _ = pageB
    }

    /// A page not shown (pushed over, a tab away) keeps running, in the
    /// background, and takes taps again when shown; only its owner going
    /// closes it.
    func testAPageNotShownKeepsRunning() async throws {
        let host = try host()
        let storybook = try artifact("tests/side_modules/storybook_side.wasm")
        var frames: [UInt8] = []
        var page: WasmPage? = try await host.open(page: storybook, width: 1024, height: 768) { frames += $0 }
        try await quiet { frames.count }
        let handle = page?.handle

        page?.isShown = false
        XCTAssertEqual(page?.phase, 2, "not shown: in the background")
        try await quiet { frames.count }
        XCTAssertEqual(host.openPages, 1, "not shown, the page still runs")
        page?.isShown = true
        XCTAssertEqual(page?.phase, 0, "shown again: active")
        XCTAssertEqual(page?.handle, handle, "the same feature, not a new one")

        let id = try XCTUnwrap(TapTargets.unselectedRow(frames), "no tap target")
        let before = frames.count
        page?.send(id: id, value: "")
        try await settle { frames.count > before }
        XCTAssertGreaterThan(frames.count, before, "shown again, it takes a tap")
        XCTAssertEqual(host.launches, 1)

        page = nil
        XCTAssertEqual(host.openPages, 0, "the page went with its owner")
    }

    /// Two pages of one module: one module loaded, two features, a tap on
    /// one drawing only it.
    func testTwoPagesOfOneModule() async throws {
        let host = try host()
        let storybook = try artifact("tests/side_modules/storybook_side.wasm")
        let a = FrameLog(), b = FrameLog()
        // Opened together: the second waits for the first's load of the
        // module rather than loading it again.
        let first = Task { try await host.open(page: storybook, width: 1024, height: 768) { a.bytes += $0 } }
        let second = Task { try await host.open(page: storybook, width: 390, height: 844) { b.bytes += $0 } }
        let (pageA, pageB) = try await (first.value, second.value)
        XCTAssertNotEqual(pageA.handle, pageB.handle)
        XCTAssertEqual(host.modulesLoaded, 1, "one module for both pages")
        try await quiet { a.bytes.count + b.bytes.count }
        let id = try XCTUnwrap(TapTargets.unselectedRow(a.bytes), "no tap target")
        let before = (a.bytes.count, b.bytes.count)
        pageA.send(id: id, value: "")
        try await settle { a.bytes.count > before.0 }
        try await quiet { a.bytes.count + b.bytes.count }
        XCTAssertGreaterThan(a.bytes.count, before.0, "the tap drew its page")
        XCTAssertEqual(b.bytes.count, before.1, "and not the other page of the module")
    }

    /// Calls on a closed page do nothing: no frame, no trap.
    func testCallsAfterClose() async throws {
        let host = try host()
        let corpus = try artifact("tests/side_modules/corpus_side.wasm")
        var frames: [UInt8] = []
        let page = try await host.open(page: corpus, width: 390, height: 844) { frames += $0 }
        try await quiet { frames.count }
        page.close()
        let count = frames.count
        page.send(id: "anything", value: "")
        _ = page.sendKey(id: "anything", value: "a")
        page.resize(width: 400, height: 800)
        page.setColorScheme(dark: true)
        page.setSizeClasses(horizontal: 1, vertical: 2)
        page.isShown = false
        page.appScenePhase = 2
        page.close()
        try await quiet { frames.count }
        XCTAssertEqual(frames.count, count, "no frame after the close")
        XCTAssertEqual(host.openPages, 0)
    }
}
