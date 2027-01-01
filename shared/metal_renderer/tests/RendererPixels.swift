// Same renderer inputs and RGBA expectations on WARP and headless GLES.
package import IsomerMetalDrawing
import Foundation
import Metal

enum RendererPixels {
    static func expect(
        _ pixels: [UInt8], _ x: Int, _ y: Int, _ expected: [UInt8],
        tolerance: Int = 0, _ label: String
    ) {
        guard pixels.count == 64 * 64 * 4 else { fatalError("Incomplete renderer readback") }
        let base = (y * 64 + x) * 4
        let actual = Array(pixels[base..<base + 4])
        for (a, e) in zip(actual, expected) where abs(Int(a) - Int(e)) > tolerance {
            fatalError("FAIL \(label): pixel(\(x),\(y)) = \(actual), expected \(expected)")
        }
        print("ok   \(label)")
    }

    /// Pixel space -> clip space for the 64x64 target (top-left origin).
    static let pixelTransform: [Double] = [
        2.0 / 64, 0, 0, 0,
        0, -2.0 / 64, 0, 0,
        0, 0, 0, 0,
        -1, 1, 0, 1,
    ]

    static func check(_ device: MetalDrawingPipelines) {
        // 1. Clear + opaque color triangle.
        var pixels = device.renderOffscreen(width: 64, height: 64, clear: MTLClearColor(red: 0, green: 0, blue: 1, alpha: 1)) { pass in
            pass.setTransform(pixelTransform)
            pass.drawColor(vertices: [
                0, 0, 1, 0, 0, 1,
                64, 0, 1, 0, 0, 1,
                0, 64, 1, 0, 0, 1,
            ])
        }
        expect(pixels, 4, 4, [255, 0, 0, 255], "triangle interior")
        expect(pixels, 60, 60, [0, 0, 255, 255], "cleared background")

        // 2. 2x2 texture (green left column, white right) magnified over a
        //    32px quad: linear clamp-to-edge sampling.
        guard let texture = device.makeRGBA8Texture(width: 2, height: 2, rgba: [
            0, 255, 0, 255, 255, 255, 255, 255,
            0, 255, 0, 255, 255, 255, 255, 255,
        ]) else { fatalError("Texture upload failed") }
        pixels = device.renderOffscreen(width: 64, height: 64, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)) { pass in
            pass.setTransform(pixelTransform)
            pass.drawTextured(vertices: [
                0, 0, 0, 0, 32, 0, 1, 0, 0, 32, 0, 1,
                32, 0, 1, 0, 32, 32, 1, 1, 0, 32, 0, 1,
            ], texture: texture)
        }
        expect(pixels, 2, 16, [0, 255, 0, 255], "texture left = green")
        expect(pixels, 30, 16, [255, 255, 255, 255], "texture right = white")

        // 3. SDF rounded rect + scissor halves.
        pixels = device.renderOffscreen(width: 64, height: 64, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)) { pass in
            pass.setTransform(pixelTransform)
            pass.drawRects(instances: [
                8, 8, 48, 48, 20, 0, 1, 1, 1, 1, 0,
            ])
            pass.setScissor(x: 0, y: 0, width: 32, height: 64)
            pass.drawRects(instances: [
                0, 56, 64, 8, 0, 0, 1, 0, 0, 1, 0,
            ])
            pass.clearScissor()
        }
        expect(pixels, 32, 32, [255, 255, 255, 255], "rect center")
        expect(pixels, 9, 9, [0, 0, 0, 255], "rounded corner cut")
        expect(pixels, 10, 60, [255, 0, 0, 255], "inside scissor")
        expect(pixels, 50, 60, [0, 0, 0, 255], "outside scissor")

        // 4. Straight-alpha blend: 50% white over black -> mid gray.
        pixels = device.renderOffscreen(width: 64, height: 64, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)) { pass in
            pass.setTransform(pixelTransform)
            pass.drawColor(vertices: [
                0, 0, 1, 1, 1, 0.5,
                8, 0, 1, 1, 1, 0.5,
                0, 8, 1, 1, 1, 0.5,
            ])
        }
        expect(pixels, 2, 2, [127, 127, 127, 255], tolerance: 3, "straight-alpha blend")

        // 5. Premultiplied blend (the drawTextured contract): a premultiplied
        //    50%-white texel over black must also land mid gray — without
        //    ONE/INV_SRC_ALPHA it lands at ~64 (double-multiplied).
        guard let translucent = device.makeRGBA8Texture(width: 1, height: 1, rgba: [128, 128, 128, 128]) else { fatalError("Texture upload failed") }
        pixels = device.renderOffscreen(width: 64, height: 64, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)) { pass in
            pass.setTransform(pixelTransform)
            pass.drawTextured(vertices: [
                0, 0, 0, 0, 16, 0, 1, 0, 0, 16, 0, 1,
                16, 0, 1, 0, 16, 16, 1, 1, 0, 16, 0, 1,
            ], texture: translucent)
        }
        expect(pixels, 4, 4, [128, 128, 128, 255], tolerance: 3, "premultiplied blend")

        // A wide view with two adjacent fills cut by its inscribed
        // circle. Neither the square scissor nor a capsule cuts the
        // two tested corners. Coordinates are local to the view.
        let circle = RoundedImageClip(CGRect(x: 10, y: 10, width: 40, height: 40), radius: 9999)
        let clip = RoundedImageClip.circleClipper([circle], scale: 1, transform: .identity)
        pixels = device.renderOffscreen(width: 64, height: 64, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)) { pass in
            pass.setTransform(pixelTransform)
            pass.setScissor(x: 10, y: 10, width: 40, height: 40)
            pass.drawRects(instances: [
                0, 10, 30, 40, 0, 0, 1, 0, 0, 1, 0,
                30, 10, 30, 40, 0, 0, 0, 0, 1, 1, 0,
            ], clipped: clip)
            pass.clearScissor()
            pass.drawRects(instances: [51, 51, 10, 10, 0, 0, 0, 1, 0, 1, 0])
        }
        expect(pixels, 13, 17, [0, 0, 0, 255], "left corner outside circle")
        expect(pixels, 46, 42, [0, 0, 0, 255], "right corner outside circle")
        expect(pixels, 13, 30, [255, 0, 0, 255], "left fill inside circle")
        expect(pixels, 46, 30, [0, 0, 255, 255], "right fill inside circle")
        expect(pixels, 56, 56, [0, 255, 0, 255], "the next batch has no circle")
    }
}
