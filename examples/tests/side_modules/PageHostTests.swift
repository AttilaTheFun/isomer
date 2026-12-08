// WasmPageHost (shared/wasm_host): pages over one shared runtime, as an app
// whose screens are native and wasm pages opens and closes them. The
// Storybook's and the corpus' side modules over the Storybook's runtime
// module: both open at once, each drawing to its own view; a tap reaching
// only its page; a page closed and opened again reusing its module; and the
// runtime let go, once no page is open, when its modules are past budget.

import Foundation
import IsomerWasmHost
import IsomerWasmKitRuntime
import IsomerWasmRuntime
import SwiftFFIWasmHost
import XCTest

@MainActor
final class PageHostTests: XCTestCase {
    func path(_ relative: String) -> String {
        let dir = ProcessInfo.processInfo.environment["TEST_SRCDIR"] ?? ""
        let workspace = ProcessInfo.processInfo.environment["TEST_WORKSPACE"] ?? "_main"
        return "\(dir)/\(workspace)/\(relative)"
    }

    func artifact(_ relative: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: URL(fileURLWithPath: path(relative))))
    }

    /// Lets the main queue run (the host's scheduled renders) until `done`.
    func settle(_ done: () -> Bool) async throws {
        for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(10)) }
    }

    func testPagesOverOneRuntime() async throws {
        let host = WasmPageHost(
            runtimeModule: try artifact("tests/side_modules/storybook_runtime.wasm"), engine: { WasmKitRuntime() })
        let storybook = try artifact("tests/side_modules/storybook_side.wasm")
        let corpus = try artifact("tests/side_modules/corpus_side.wasm")
        var storybookFrames: [UInt8] = []
        var corpusFrames: [UInt8] = []

        let first = try host.open(page: storybook, width: 1024, height: 768) { storybookFrames += $0 }
        let second = try host.open(page: corpus, width: 390, height: 844) { corpusFrames += $0 }
        try await settle { !storybookFrames.isEmpty && !corpusFrames.isEmpty }
        XCTAssertFalse(storybookFrames.isEmpty, "the Storybook page drew")
        XCTAssertFalse(corpusFrames.isEmpty, "the corpus page drew")
        XCTAssertEqual(host.openPages, 2)
        XCTAssertEqual(host.modulesLoaded, 2)
        XCTAssertEqual(host.launches, 1, "one runtime for both pages")

        // A tap on the Storybook page draws it, not the corpus page.
        let id = try XCTUnwrap(TapTargets.ids(storybookFrames).first, "no tap target on the Storybook page")
        let before = (storybookFrames.count, corpusFrames.count)
        host.send(first, id: id, value: "")
        try await settle { storybookFrames.count > before.0 }
        XCTAssertGreaterThan(storybookFrames.count, before.0, "the tap drew the Storybook page")
        XCTAssertEqual(corpusFrames.count, before.1, "and not the corpus page")

        // Closed and opened again: its module reused.
        host.close(first)
        var again: [UInt8] = []
        let reopened = try host.open(page: storybook, width: 1024, height: 768) { again += $0 }
        try await settle { !again.isEmpty }
        XCTAssertFalse(again.isEmpty, "the Storybook page drew again")
        XCTAssertEqual(host.modulesLoaded, 2, "its module was reused, not loaded again")

        // Past budget with no page open: the runtime goes; the next page
        // launches it anew.
        host.moduleBudget = 1
        host.close(reopened)
        XCTAssertEqual(host.modulesLoaded, 2, "a page still open keeps the runtime")
        host.close(second)
        XCTAssertEqual(host.modulesLoaded, 0, "no page open and past budget: the runtime was let go")
        var fresh: [UInt8] = []
        _ = try host.open(page: corpus, width: 390, height: 844) { fresh += $0 }
        try await settle { !fresh.isEmpty }
        XCTAssertFalse(fresh.isEmpty, "a page drew in the new runtime")
        XCTAssertEqual(host.launches, 2)
        XCTAssertEqual(host.modulesLoaded, 1)
    }
}
