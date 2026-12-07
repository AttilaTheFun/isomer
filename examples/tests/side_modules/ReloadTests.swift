// A hot reload's old and new versions of one side module loaded into one
// runtime (reload/ReloadPage.swift): what each version's lookups of its own
// type give while the other is loaded too. Printed for the record and
// checked against what the Swift runtime's design implies: lookups by
// descriptor (casts, conformances) keep to each version; a lookup by
// mangled name finds the version registered first.

import Foundation
import IsomerWasmHost
import IsomerWasmKitRuntime
import IsomerWasmRuntime
import SwiftFFIWasmHost
import XCTest

@MainActor
final class ReloadTests: XCTestCase {
    func path(_ relative: String) -> String {
        let dir = ProcessInfo.processInfo.environment["TEST_SRCDIR"] ?? ""
        let workspace = ProcessInfo.processInfo.environment["TEST_WORKSPACE"] ?? "_main"
        return "\(dir)/\(workspace)/\(relative)"
    }

    func artifact(_ relative: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: URL(fileURLWithPath: path(relative))))
    }

    /// The report line in a feature's frames.
    func report(_ stream: [UInt8]) -> String? {
        let text = String(decoding: stream, as: UTF8.self)
        guard let start = text.range(of: "report "), let end = text.range(of: " end", range: start.upperBound..<text.endIndex)
        else { return nil }
        return String(text[start.lowerBound..<end.lowerBound])
    }

    func testTwoVersionsOfOneSideModuleInOneRuntime() throws {
        let runtime = WasmKitRuntime()
        var trees: [Int32: [UInt8]] = [:]
        var imports = WasmHostImports(onRenderTree: { _ in }, onLog: { print("guest: \($0)") },
                                      epochMillis: { 1.7e12 }, onScheduleRender: {})
        imports.onFeatureTree = { handle, bytes in trees[handle, default: []] += bytes }
        try runtime.launch(wasm: try artifact("tests/side_modules/reload_runtime.wasm"), hostImports: imports)

        let v1 = try runtime.startFeature(sideModule: try artifact("tests/side_modules/reload_v1.wasm"), width: 390, height: 844)
        _ = try runtime.call("iso_hot_feature_render", [.i32(v1)])
        let v2 = try runtime.startFeature(sideModule: try artifact("tests/side_modules/reload_v2.wasm"), width: 390, height: 844)
        _ = try runtime.call("iso_hot_feature_render", [.i32(v2)])
        // v1 again, once v2 is loaded: its build runs anew.
        _ = try runtime.call("iso_hot_feature_stop", [.i32(v1)])
        let v1Again = try runtime.startFeature(sideModule: try artifact("tests/side_modules/reload_v1.wasm"), width: 390, height: 844)
        _ = try runtime.call("iso_hot_feature_render", [.i32(v1Again)])

        let first = try XCTUnwrap(report(trees[v1, default: []]), "v1 drew no report")
        let second = try XCTUnwrap(report(trees[v2, default: []]), "v2 drew no report")
        let firstAgain = try XCTUnwrap(report(trees[v1Again, default: []]), "v1, started again, drew no report")
        print("RELOAD v1 alone:      \(first)")
        print("RELOAD v2 beside v1:  \(second)")
        print("RELOAD v1 beside v2:  \(firstAgain)")
        XCTAssertEqual(runtime.sideModulesLoaded, 2)
        // Each version runs its own code, casts to its own protocol, and is a View.
        XCTAssertTrue(first.hasPrefix("report v1 ") && first.contains("cast:v1") && first.contains("view:true"), first)
        XCTAssertTrue(second.hasPrefix("report v2 ") && second.contains("cast:v2") && second.contains("view:true"), second)
    }
}
