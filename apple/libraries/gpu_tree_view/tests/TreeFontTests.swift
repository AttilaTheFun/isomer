import IsomerSwiftUI
@testable import IsomerGPUTreeView
import XCTest

final class TreeFontTests: XCTestCase {
    func testMeasuredWidthMatchesTextTexture() throws {
        let host: any HostBridge = GPUTreeServicesHost()
        let text = "Living Typography WWW iii"
        func width(family: String? = nil, design: String? = nil) throws -> Int {
            let measured = host.measureText(text, fontSize: 32, weight: 400,
                                            family: family, design: design, wrapWidth: nil)
            var spec: [String: Any] = ["kind": "text", "text": text, "size": 32, "weight": 400]
            spec["family"] = family
            spec["design"] = design
            let bytes = host.rasterize(String(decoding: try JSONSerialization.data(withJSONObject: spec), as: UTF8.self))
            XCTAssertGreaterThanOrEqual(bytes.count, 8)
            let textureWidth = bytes.prefix(4).reversed().reduce(0) { $0 * 256 + Int($1) }
            // At 1x the host adds one point to the rounded width to avoid clipping.
            XCTAssertEqual(textureWidth, Int(measured.width) + 1)
            return Int(measured.width)
        }
        let plain = try width()
        XCTAssertNotEqual(try width(design: "serif"), plain)
        XCTAssertNotEqual(try width(family: "Courier"), plain)
        XCTAssertEqual(try width(family: "IsomerMissingFont-12345"), plain)
    }
}
