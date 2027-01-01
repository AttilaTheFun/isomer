// A picture ImageIO decoded in a wasm page: its bytes come with the first
// frame that shows it and no later one, under a source of this guest's own,
// and the host is told once it is gone ("releaseImage"), not while it shows.

import Foundation
import IsomerWasmHost
import IsomerWasmKitRuntime
import IsomerWasmRuntime
import SwiftFFIWasmHost
import XCTest

@MainActor
final class WasmPicturesTests: XCTestCase {
    private let blue = "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAGklEQVR4AWMUTHv9nwEJMDGgASYGNMDEgAYAm34CaRAkAtoAAAAASUVORK5CYII="
    private let orange = "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAGklEQVR4AWP84C76nwEJMDGgASYGNMDEgAYAl4cCU9sbUMYAAAAASUVORK5CYII="

    /// The page, and what it sent.
    @MainActor
    private final class Page {
        let feature = WasmFeatureRuntime(runtime: { _ in WasmKitRuntime() })
        var frame: [UInt8] = []
        var released: [String] = []

        init(_ wasm: [UInt8]) throws {
            feature.epochMillis = { 1.7e12 }
            feature.onTree = { [unowned self] in frame += $0 }
            feature.onPlatformCommand = { [unowned self] key, value in if key == "releaseImage" { released.append(value) } }
            feature.resize(width: 390, height: 680)
            feature.load(bundle: WasmBundle(label: "pictures", wasm: wasm))
            _ = try XCTUnwrap(feature.engineRuntime, feature.status)
            try draw()
        }

        /// The text of the frame drawn next (all of them, at the start).
        func draw() throws { _ = try feature.engineRuntime?.call("iso_hot_render", []) }

        func next(_ change: () -> Void) throws -> String {
            frame = []
            change()
            try draw()
            return text
        }

        var text: String { String(decoding: frame, as: UTF8.self) }
    }

    private func wasm() throws -> [UInt8] {
        let environment = ProcessInfo.processInfo.environment
        let root = "\(environment["TEST_SRCDIR"] ?? "")/\(environment["TEST_WORKSPACE"] ?? "_main")"
        return [UInt8](try Data(contentsOf: URL(fileURLWithPath: "\(root)/isomer/tests/wasm_pictures/pictures.wasm")))
    }

    private func sources(in text: String) -> Set<String> {
        Set(text.matches(of: /isomer-image:\/\/cg-[0-9a-z]+-[0-9]+/).map { String($0.output) })
    }

    func testAPicturesBytesComeOnceAndItsEndIsTold() throws {
        let page = try Page(wasm())
        defer { page.feature.forceShutdown() }
        XCTAssertFalse(page.text.contains("No picture"))
        XCTAssertEqual(page.text.components(separatedBy: blue).count - 1, 1, "the picture's bytes, once")
        XCTAssertFalse(page.text.contains(orange))
        let first = try XCTUnwrap(sources(in: page.text).first)
        XCTAssertEqual(page.released, [], "it shows")

        // A frame that changes nothing of it.
        let same = try page.next { page.feature.resize(width: 400, height: 680) }
        XCTAssertFalse(page.released.contains(first) && sources(in: same).isEmpty, "the picture on the page was released")
        XCTAssertFalse(same.contains(orange))

        let shown = sources(in: same).first ?? first
        let button = try XCTUnwrap(tap(in: page.frame) ?? tap(in: Page(wasm()).frame), "no button to press")
        let swapped = try page.next { page.feature.send(id: button, value: "") }
        XCTAssertEqual(swapped.components(separatedBy: orange).count - 1, 1, "the other picture's bytes, once")
        let second = try XCTUnwrap(sources(in: swapped).first { $0 != shown })
        _ = try page.next { page.feature.resize(width: 410, height: 680) }
        XCTAssertTrue(page.released.contains(first), "the first picture is gone: \(page.released)")
        XCTAssertNotEqual(first, second)
    }

    /// Two guests' pictures, which one host may keep together.
    func testGuestsNameTheirPicturesApart() throws {
        let one = try Page(wasm()), two = try Page(wasm())
        defer { one.feature.forceShutdown(); two.feature.forceShutdown() }
        XCTAssertFalse(sources(in: one.text).isEmpty)
        XCTAssertTrue(sources(in: one.text).isDisjoint(with: sources(in: two.text)))
    }

    /// The first tap's id in a frame (tree.proto's field 39, a string).
    private func tap(in frame: [UInt8]) -> String? {
        for at in frame.indices.dropLast(3) where frame[at] == 0xBA && frame[at + 1] == 0x02 {
            let length = Int(frame[at + 2])
            guard length > 0, length < 64, at + 3 + length <= frame.count else { continue }
            let id = frame[(at + 3)..<(at + 3 + length)]
            if id.allSatisfy({ $0 > 32 && $0 < 127 }) { return String(decoding: id, as: UTF8.self) }
        }
        return nil
    }
}
