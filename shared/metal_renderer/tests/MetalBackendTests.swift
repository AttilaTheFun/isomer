import AppKit
import MetalKit
package import IsomerMetalDrawing
import Metal
import XCTest

final class MetalBackendTests: XCTestCase {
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
