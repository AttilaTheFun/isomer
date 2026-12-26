import IsomerSwiftUI
@testable import IsomerGPUTreeView
import XCTest

final class TreeFontTests: XCTestCase {
    func testGlyphInkPrecedesGroupOpacity() {
        let coverage: [UInt8] = [0, 1, 3, 4, 128, 255]
        let pixels = coverage.flatMap { Array(repeating: $0, count: 4) }
        XCTAssertEqual(ControlGlyph.mask(pixels, alpha: 255), pixels)
        XCTAssertEqual(ControlGlyph.mask(pixels, alpha: 0), Array(repeating: 0, count: pixels.count))
        let tinted: [UInt8] = [0, 1, 1, 2, 39, 76]
        XCTAssertEqual(ControlGlyph.mask(pixels, alpha: 76),
                       tinted.flatMap { Array(repeating: $0, count: 4) })
    }

    #if arch(arm64)
    func testBackdropRequiresByteExactChannels() {
        XCTAssertTrue(ControlGlyph.exactBackdrop([0, 38.0 / 255, 1]))
        XCTAssertFalse(ControlGlyph.exactBackdrop([0, 0.5, 1]))
        XCTAssertFalse(ControlGlyph.exactBackdrop([0.39, 0, 1]))
        XCTAssertFalse(ControlGlyph.exactBackdrop([0, 1, .nan]))
        XCTAssertFalse(ControlGlyph.exactBackdrop([0, 0, 2]))
    }

    func testTransparentTitleLeavesPlateUntouched() {
        let mask: [UInt8] = [255, 255, 255, 255]
        for (alpha, opacity) in [(UInt8(0), 1.0), (255, 0.001)] {
            XCTAssertEqual(ControlGlyph.composite(mask, ink: .zero, alpha: alpha,
                                                 opacity: opacity, plate: [233, 201, 9]), [0, 0, 0, 0])
        }
    }

    func testGlyphCompositeUsesOnlyCoverageAndLeavesHolesClear() {
        let mask: [UInt8] = [0, 0, 0, 0, 0, 1, 0, 1, 127, 127, 127, 127, 0, 0, 0, 255]
        let result = ControlGlyph.composite(mask, ink: SIMD3<Double>(17, 113, 219) / 255,
                                            alpha: 255, opacity: 1, plate: [233, 201, 9])
        XCTAssertEqual(result, [0, 0, 0, 0, 232, 201, 10, 255, 125, 157, 114, 255, 17, 113, 219, 255])
    }

    func testGlyphCompositeFadesAfterTinting() {
        let coverage: [UInt8] = [1, 170, 255, 0, 170]
        let mask = coverage.flatMap { Array(repeating: $0, count: 4) }
        let result = ControlGlyph.composite(mask, ink: SIMD3<Double>(235, 40, 161) / 255,
                                            alpha: 76, opacity: 0.75, plate: [38, 108, 4])
        XCTAssertEqual(result, [39, 108, 4, 255, 67, 98, 28, 255, 82, 93, 39, 255,
                                0, 0, 0, 0, 67, 98, 28, 255])
    }
    #endif

    func testUnroundedAdvances() {
        let host: any HostBridge = GPUTreeServicesHost()
        let words = ["alpha", " ", "beta", " ", "gamma"]
        func width(_ word: String) -> Double {
            host.textAdvance(word, fontSize: 13, weight: 400, family: nil, design: nil)
        }
        let separate = words.reduce(0.0) { $0 + width($1) }
        XCTAssertEqual(separate, width(words.joined()), accuracy: 0.5)
        XCTAssertLessThan(separate, words.reduce(0.0) { $0 + ceil(width($1)) })
    }

    func testCaretPositions() throws {
        let host: any HostBridge = GPUTreeServicesHost()
        let shape = try XCTUnwrap(host.caretPositions)
        let word = try XCTUnwrap(shape("AV🌐e\u{301}", 32, 400, nil, "serif"))
        XCTAssertEqual(word.count, 5)
        XCTAssertEqual(word.first, 0)
        XCTAssertTrue(zip(word, word.dropFirst()).allSatisfy { $0 < $1 })
        let rtl = try XCTUnwrap(shape("אבג", 32, 400, nil, nil))
        XCTAssertTrue(zip(rtl, rtl.dropFirst()).allSatisfy { $0 > $1 })
    }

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

    func testLineSpacingMatchesRaster() {
        let host = GPUTreeServicesHost()
        for design in [nil, "monospaced", "serif"] as [String?] {
            func height(_ count: Int) -> Double {
                let text = Array(repeating: "Ag", count: count).joined(separator: "\n")
                return host.measureText(text, fontSize: 13, weight: 400, family: nil,
                                        design: design, wrapWidth: nil).height
            }
            let spacing = host.textLineHeight(fontSize: 13, weight: 400, family: nil, design: design)
            // Texture extents are rounded out to whole points.
            XCTAssertEqual(height(6) - height(5), spacing, accuracy: 1)
            XCTAssertEqual(height(1), height(1).rounded(.up))
            XCTAssertEqual(height(1), height(6) - 5 * spacing, accuracy: 1)
        }
    }

    func testListingHeightMatchesTextTexture() throws {
        let host = GPUTreeServicesHost()
        let text = Array(repeating: "let value = 1", count: 40).joined(separator: "\n")
        let size = host.measureText(text, fontSize: 13, weight: 400, family: nil,
                                    design: "monospaced", wrapWidth: nil)
        let spec: [String: Any] = [
            "kind": "text", "text": text, "size": 13, "weight": 400, "design": "monospaced",
        ]
        let bytes = host.rasterize(String(decoding: try JSONSerialization.data(withJSONObject: spec), as: UTF8.self))
        let height = bytes.dropFirst(4).prefix(4).reversed().reduce(0) { $0 * 256 + Int($1) }
        XCTAssertGreaterThan(height, 0)
        XCTAssertEqual(size.height, CGFloat(height))
        let empty = host.measureText("", fontSize: 13, weight: 400, wrapWidth: nil)
        XCTAssertGreaterThanOrEqual(empty.height, 13 * 1.3)
    }

    func testTokenColorsShareOneTextLayout() throws {
        let host = GPUTreeServicesHost()
        var spec: [String: Any] = [
            "kind": "text", "text": "let value = 123\nlet name = 456", "size": 28,
            "design": "monospaced", "wrap": 160, "weight": 400,
        ]
        func pixels() throws -> [UInt8] {
            host.rasterize(String(decoding: try JSONSerialization.data(withJSONObject: spec), as: UTF8.self))
        }
        let plain = try pixels()
        spec["colors"] = [[0, 3, 1, 0, 0, 1], [12, 3, 0, 0, 1, 1], [999, 2, 0, 1, 0, 1]]
        let styled = try pixels()
        XCTAssertEqual(styled.prefix(8), plain.prefix(8))
        XCTAssertEqual(styled.count, plain.count)
        guard styled.count == plain.count, styled.count > 8 else { return XCTFail("missing text raster") }
        let indices = stride(from: 8, to: styled.count, by: 4)
        XCTAssertTrue(indices.contains { styled[$0] > 180 && styled[$0 + 2] < 40 })
        XCTAssertTrue(indices.contains { styled[$0 + 2] > 180 && styled[$0] < 40 })
        XCTAssertFalse(indices.contains { styled[$0 + 1] > 180 })
        // Colour-dependent antialiasing shifts a few edge pixels across
        // half coverage. A wrapped or displaced word changes many more.
        let solid = indices.filter { plain[$0 + 3] > 128 }.count
        let changed = indices.filter { (styled[$0 + 3] > 128) != (plain[$0 + 3] > 128) }.count
        XCTAssertLessThan(changed * 50, solid)
    }
}
