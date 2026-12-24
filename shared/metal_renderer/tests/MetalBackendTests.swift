import AppKit
import MetalKit
package import IsomerMetalDrawing
import Metal
import XCTest

final class MetalBackendTests: XCTestCase {
    func testTextOriginsUseDevicePixelsAfterTranslation() {
        let origin = CGPoint(x: 4.24, y: 7.27)
        XCTAssertEqual(DrawingTransform.identity.textOrigin(origin, scale: 2), CGPoint(x: 4, y: 7.5))
        // Rounding the far edge of the original frame would lose the last pixel.
        let snapped = DrawingTransform.identity.textOrigin(CGPoint(x: 0.5, y: 0.5), scale: 1)
        let clip = CGRect(origin: snapped, size: CGSize(width: 10.2, height: 5.2))
        XCTAssertEqual(DrawingTransform.pixelBounds(clip, scale: 1), CGRect(x: 1, y: 1, width: 11, height: 6))
        let translated = DrawingTransform(1, 0, 0, 1, 0.25, -0.25)
        XCTAssertEqual(translated.textOrigin(origin, scale: 2), CGPoint(x: 4.25, y: 7.25))
        XCTAssertEqual(DrawingTransform(0, 1, -1, 0, 0, 0).textOrigin(origin, scale: 2), origin)
    }

    func testTextQuadClipsTextureAndKeepsLastPartialPixel() throws {
        guard let metal = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 11, height: 8, mipmapped: false)
        let tile = GlyphTile(texture: try XCTUnwrap(metal.makeTexture(descriptor: descriptor)))
        var vertices: [Float] = []
        // The first pixel starts at x = 1 after snapping from x = 0.5.
        // A 10.2-pixel label still needs all 11 columns. Cap it at 4 rows.
        tile.appendQuad(to: &vertices, left: 1, top: 2, right: 11.2, bottom: 6, scale: 1)
        XCTAssertEqual(vertices.count, 24)
        XCTAssertEqual(Array(vertices.prefix(12)), [1, 2, 0, 0, 12, 2, 1, 0, 1, 6, 0, 0.5])
    }

    func testGlyphAtlasKeepsTilesSeparateAndRetiresOnlyIdlePages() throws {
        guard let metal = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let atlas = GlyphAtlas<String>(side: 8, capacity: 1)
        func put(_ key: String, _ red: UInt8, frame: Int = 1) -> GlyphTile? {
            atlas.insert(key, frame: frame, width: 2, height: 2,
                         rgba: Array(repeating: [red, 0, 0, 255], count: 4).flatMap { $0 }, device: metal)
        }
        let a = try XCTUnwrap(put("fi", 80))
        let b = try XCTUnwrap(put("b", 255))
        XCTAssertTrue(a.texture === b.texture)
        var clipped: [Float] = []
        b.appendQuad(to: &clipped, left: 3.5, top: 5, right: 3.95, bottom: 5.7, scale: 2)
        XCTAssertEqual(clipped.count, 24)
        XCTAssertEqual(Array(clipped.prefix(12)),
                       [3.5, 5, 0.625, 0.125, 4, 5, 0.75, 0.125, 3.5, 6, 0.625, 0.375])
        XCTAssertEqual(atlas.lookup("fi", frame: 1)?.x, a.x)
        var vertices: [Float] = [20, 30, 0, 0, 22, 32, 1, 1]
        b.remap(&vertices)
        XCTAssertEqual(vertices, [20, 30, 0.625, 0.125, 22, 32, 0.875, 0.375])
        var pixels = [UInt8](repeating: 0, count: 8 * 4 * 4)
        pixels.withUnsafeMutableBytes {
            a.texture.getBytes($0.baseAddress!, bytesPerRow: 32, from: MTLRegionMake2D(0, 0, 8, 4), mipmapLevel: 0)
        }
        for i in 0..<32 {
            XCTAssertEqual(pixels[i * 4], i % 8 < 4 ? 80 : 255, "including the gutter at pixel \(i)")
        }
        XCTAssertNotNil(put("c", 1))
        XCTAssertNotNil(put("d", 2))
        XCTAssertNil(put("e", 3))
        let e = try XCTUnwrap(put("e", 3, frame: 2))
        XCTAssertFalse(e.texture === a.texture)
        XCTAssertNil(atlas.lookup("fi", frame: 2))
    }

    @MainActor
    func testDrawingRestoresZeroLayerScaleInWindow() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let view = MetalKitSurfaceView(surface: try XCTUnwrap(MetalKitSurface()))
        window.contentView = view
        let layer = try XCTUnwrap(view.layer)
        // Reproduce the scale seen after SwiftUI had attached the project sheet.
        layer.contentsScale = 0
        XCTAssertEqual(layer.contentsScale, 0)
        view.draw(view.bounds)
        XCTAssertGreaterThan(window.backingScaleFactor, 0)
        XCTAssertEqual(layer.contentsScale, window.backingScaleFactor)
    }

    func testOffscreenClearAndColorTriangle() throws {
        guard let metal = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("no Metal device")
        }
        let device = try XCTUnwrap(MetalDrawingPipelines(device: metal))
        // 64x64, cleared blue, with an opaque red triangle covering the
        // top-left corner. The transform maps pixel space to NDC.
        let pixels = device.renderOffscreen(width: 64, height: 64, clear: MTLClearColor(red: 0, green: 0, blue: 1, alpha: 1)) { pass in
            pass.setTransform([
                2.0 / 64, 0, 0, 0,
                0, -2.0 / 64, 0, 0,
                0, 0, 0, 0,
                -1, 1, 0, 1,
            ])
            pass.drawColor(vertices: [
                0, 0, 1, 0, 0, 1,
                64, 0, 1, 0, 0, 1,
                0, 64, 1, 0, 0, 1,
            ])
        }

        guard pixels.count == 64 * 64 * 4 else { return XCTFail("Incomplete Metal readback") }
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let base = (y * 64 + x) * 4
            return Array(pixels[base..<base + 4])
        }
        XCTAssertEqual(pixel(4, 4), [255, 0, 0, 255])      // triangle interior
        XCTAssertEqual(pixel(60, 60), [0, 0, 255, 255])    // cleared background
    }

    func testTexturedQuadSamplesTexture() throws {
        guard let metal = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("no Metal device")
        }
        let device = try XCTUnwrap(MetalDrawingPipelines(device: metal))
        // A 2x2 texture: green left column, white right column, magnified
        // over a 32x32 quad.
        let texture = try XCTUnwrap(device.makeRGBA8Texture(width: 2, height: 2, rgba: [
            0, 255, 0, 255, 255, 255, 255, 255,
            0, 255, 0, 255, 255, 255, 255, 255,
        ]))
        let pixels = device.renderOffscreen(width: 32, height: 32, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)) { pass in
            pass.setTransform([
                2.0 / 32, 0, 0, 0,
                0, -2.0 / 32, 0, 0,
                0, 0, 0, 0,
                -1, 1, 0, 1,
            ])
            pass.drawTextured(vertices: [
                0, 0, 0, 0, 32, 0, 1, 0, 0, 32, 0, 1,
                32, 0, 1, 0, 32, 32, 1, 1, 0, 32, 0, 1,
            ], texture: texture)
        }

        guard pixels.count == 32 * 32 * 4 else { return XCTFail("Incomplete Metal readback") }
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let base = (y * 32 + x) * 4
            return Array(pixels[base..<base + 4])
        }
        XCTAssertEqual(pixel(2, 16), [0, 255, 0, 255])       // left = green
        XCTAssertEqual(pixel(30, 16), [255, 255, 255, 255])  // right = white
    }

    func testRoundedCardClipBounds() {
        let card = CGRect(x: 10, y: 20, width: 80, height: 40)
        let scale = DrawingTransform(1.5, 0, 0, 1.5, -25, -20)
        XCTAssertEqual(scale.bounds(of: card), CGRect(x: -10, y: 10, width: 120, height: 60))
        let r = sqrt(0.5)
        let rotate = DrawingTransform(r, r, -r, r, 0, 0)
        let bounds = rotate.bounds(of: card)
        XCTAssertEqual(bounds.minX, -50 * r, accuracy: 0.001)
        XCTAssertEqual(bounds.minY, 30 * r, accuracy: 0.001)
        XCTAssertEqual(bounds.maxX, 70 * r, accuracy: 0.001)
        XCTAssertEqual(bounds.maxY, 150 * r, accuracy: 0.001)
        let fractional = CGRect(x: -0.1, y: 1.6, width: 10.2, height: 6.6)
        XCTAssertEqual(DrawingTransform.pixelBounds(fractional, scale: 2),
                       CGRect(x: -1, y: 3, width: 22, height: 14))
    }

    func testOffCenterCircleOutsideRotatedOrMirroredImage() {
        let circle = RoundedImageClip(CGRect(x: 4, y: 8, width: 24, height: 24), radius: 12)
        let image = CGRect(x: 0, y: 0, width: 64, height: 64)
        let r = sqrt(0.5)
        for t in [DrawingTransform(r, r, -r, r, 22, -22),
                  DrawingTransform(-1, 0, 0, 1, 64, 0)] {
            let vertices = RoundedImageClip.vertices(in: image, clips: [circle], scale: 2, image: t)
            XCTAssertGreaterThan(vertices.count, 24)
            for i in stride(from: 0, to: vertices.count, by: 4) {
                let x = Double(vertices[i]), y = Double(vertices[i + 1])
                let dx = t.a * x + t.c * y + t.e - 16
                let dy = t.b * x + t.d * y + t.f - 20
                XCTAssertEqual(hypot(dx, dy), 12, accuracy: 0.01)
                XCTAssertEqual(Double(vertices[i + 2]), x / 64, accuracy: 0.001)
                XCTAssertEqual(Double(vertices[i + 3]), y / 64, accuracy: 0.001)
            }
        }
        let zero = DrawingTransform(0, 0, 0, 1, 0, 0)
        XCTAssertTrue(RoundedImageClip.vertices(in: image, clips: [circle], scale: 2, image: zero).isEmpty)
    }

    func testScissorClampsFarEdgeBeforeSubtracting() throws {
        guard let metal = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let device = try XCTUnwrap(MetalDrawingPipelines(device: metal))
        let pixels = device.renderOffscreen(
            width: 16, height: 16, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        ) { pass in
            pass.setTransform([0.125, 0, 0, 0, 0, -0.125, 0, 0, 0, 0, 0, 0, -1, 1, 0, 1])
            pass.setScissor(x: -4, y: -3, width: 12, height: 9)
            pass.drawRects(instances: [0, 0, 16, 16, 0, 0, 1, 1, 1, 1, 0])
        }
        guard pixels.count == 16 * 16 * 4 else { return XCTFail("Incomplete Metal readback") }
        XCTAssertEqual(pixels[(5 * 16 + 7) * 4], 255)
        XCTAssertEqual(pixels[(5 * 16 + 8) * 4], 0)
        XCTAssertEqual(pixels[(6 * 16 + 7) * 4], 0)
    }

    func testPaddedImageClipsAtOuterCircle() throws {
        guard let metal = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let device = try XCTUnwrap(MetalDrawingPipelines(device: metal))
        let texture = try XCTUnwrap(device.makeRGBA8Texture(width: 2, height: 2, rgba: [
            0, 255, 0, 255, 255, 255, 255, 255,
            0, 255, 0, 255, 255, 255, 255, 255,
        ]))
        let outer = CGRect(x: 0, y: 0, width: 88, height: 88)
        let image = outer.insetBy(dx: 8, dy: 8)
        let circle = RoundedImageClip(outer, radius: 9999)
        XCTAssertTrue(circle.needsClipping(image))
        let codeBox = RoundedImageClip(outer, radius: 12)
        XCTAssertFalse(codeBox.needsClipping(outer.insetBy(dx: 16, dy: 0)))
        XCTAssertFalse(codeBox.needsClipping(outer.insetBy(dx: 0, dy: 16)))
        XCTAssertTrue(codeBox.needsClipping(outer))
        let vertices = RoundedImageClip.vertices(in: image, clips: [circle], scale: 1)
        let pixels = device.renderOffscreen(
            width: 88, height: 88, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        ) { pass in
            pass.setTransform([
                2.0 / 88, 0, 0, 0,
                0, -2.0 / 88, 0, 0,
                0, 0, 0, 0,
                -1, 1, 0, 1,
            ])
            pass.drawTextured(vertices: vertices, texture: texture)
        }
        guard pixels.count == 88 * 88 * 4 else { return XCTFail("Incomplete Metal readback") }
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let base = (y * 88 + x) * 4
            return Array(pixels[base..<base + 4])
        }
        XCTAssertEqual(pixel(9, 9), [0, 0, 0, 255])       // outside the circle
        XCTAssertEqual(pixel(14, 14), [0, 255, 0, 255])  // inside it but outside an inscribed 72pt circle
        XCTAssertEqual(pixel(72, 14), [255, 255, 255, 255])
        XCTAssertEqual(pixel(44, 6), [0, 0, 0, 255])      // padding does not stretch the image
        XCTAssertEqual(pixel(78, 78), [0, 0, 0, 255])
    }

    func testRoundedRectAndScissor() throws {
        guard let metal = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("no Metal device")
        }
        let device = try XCTUnwrap(MetalDrawingPipelines(device: metal))
        let pixels = device.renderOffscreen(width: 64, height: 64, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)) { pass in
            pass.setTransform([
                2.0 / 64, 0, 0, 0,
                0, -2.0 / 64, 0, 0,
                0, 0, 0, 0,
                -1, 1, 0, 1,
            ])
            // A heavily rounded white rect: corners cut, center filled.
            pass.drawRects(instances: [
                8, 8, 48, 48, 20, 0, 1, 1, 1, 1, 0,
            ])
            // Scissored red fill: only the left half survives.
            pass.setScissor(x: 0, y: 0, width: 32, height: 64)
            pass.drawRects(instances: [
                0, 56, 64, 8, 0, 0, 1, 0, 0, 1, 0,
            ])
            pass.clearScissor()
        }
        guard pixels.count == 64 * 64 * 4 else { return XCTFail("Incomplete Metal readback") }
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let base = (y * 64 + x) * 4
            return Array(pixels[base..<base + 4])
        }
        XCTAssertEqual(pixel(32, 32), [255, 255, 255, 255])  // rect center
        XCTAssertEqual(pixel(9, 9), [0, 0, 0, 255])          // rounded corner cut
        XCTAssertEqual(pixel(10, 60), [255, 0, 0, 255])      // inside scissor
        XCTAssertEqual(pixel(50, 60), [0, 0, 0, 255])        // outside scissor
    }

    func testReusingBackdropTextures() throws {
        guard let metal = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let device = try XCTUnwrap(MetalDrawingPipelines(device: metal))
        _ = device.renderOffscreen(width: 64, height: 64, clear: MTLClearColorMake(0, 0, 1, 1)) { pass in
            var outputs = Set<ObjectIdentifier>()
            for _ in 0..<10 {
                guard let row = pass.backdrop(x: 2, y: 2, width: 60, height: 24, sigma: 4) else {
                    return XCTFail("missing material")
                }
                outputs.insert(ObjectIdentifier(row))
                pass.recycle(row)
            }
            XCTAssertLessThanOrEqual(outputs.count, 2)
        }
    }

    func testLayerAndBackdropSpreadOnlyTheIntendedPixels() throws {
        guard let metal = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let device = try XCTUnwrap(MetalDrawingPipelines(device: metal))
        let matrix: [Double] = [2.0/64, 0, 0, 0, 0, -2.0/64, 0, 0, 0, 0, 0, 0, -1, 1, 0, 1]
        let band: [Float] = [0, 0, 32, 64, 0, 0, 1, 0, 0, 1, 0]
        let quad: [Float] = [0, 0, 0, 0, 64, 0, 1, 0, 0, 64, 0, 1,
                             64, 0, 1, 0, 64, 64, 1, 1, 0, 64, 0, 1]
        for background in [false, true] {
            let pixels = device.renderOffscreen(width: 64, height: 64, clear: MTLClearColorMake(0, 0, 1, 1)) { pass in
                pass.setTransform(matrix)
                if background { pass.drawRects(instances: band) }
                pass.setScissor(x: 0, y: 0, width: 64, height: 32)
                if background {
                    guard let backdrop = pass.backdrop(x: 0, y: 0, width: 64, height: 64, sigma: 3)
                    else { return XCTFail("missing backdrop") }
                    pass.drawTextured(vertices: quad, texture: backdrop)
                } else {
                    guard let layer = pass.beginLayer(width: 64, height: 64) else { return XCTFail("missing layer") }
                    layer.setTransform(matrix)
                    layer.drawRects(instances: band)
                    guard let output = pass.endLayer(layer, sigma: 3) else { return XCTFail("missing blur") }
                    pass.drawTextured(vertices: quad, texture: output)
                }
            }
            guard pixels.count == 64 * 64 * 4 else { return XCTFail("missing readback") }
            func red(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * 64 + x) * 4] }
            XCTAssertGreaterThan(red(12, 16), 245)
            XCTAssertLessThan(red(31, 16), 210)
            XCTAssertGreaterThan(red(32, 16), 45)
            XCTAssertLessThan(red(52, 16), 10)
            XCTAssertEqual(red(28, 48), background ? 255 : 0)
            XCTAssertEqual(red(34, 48), 0)
        }
    }

    func testBlendedColorOverClear() throws {
        guard let metal = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("no Metal device")
        }
        let device = try XCTUnwrap(MetalDrawingPipelines(device: metal))
        // 50%-alpha white over black must blend to mid gray.
        let pixels = device.renderOffscreen(width: 8, height: 8, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)) { pass in
            pass.setTransform([
                2.0 / 8, 0, 0, 0,
                0, -2.0 / 8, 0, 0,
                0, 0, 0, 0,
                -1, 1, 0, 1,
            ])
            pass.drawColor(vertices: [
                0, 0, 1, 1, 1, 0.5,
                8, 0, 1, 1, 1, 0.5,
                0, 8, 1, 1, 1, 0.5,
            ])
        }
        guard pixels.count == 8 * 8 * 4 else { return XCTFail("Incomplete Metal readback") }
        let base = (2 * 8 + 2) * 4
        XCTAssertEqual(Double(pixels[base]), 127.5, accuracy: 2)
        XCTAssertEqual(Double(pixels[base + 1]), 127.5, accuracy: 2)
    }
}
