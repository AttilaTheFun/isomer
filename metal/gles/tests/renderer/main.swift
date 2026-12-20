package import IsomerMetalDrawing
// The renderer's pixel checks (shared/metal_renderer/tests/MetalBackendTests.swift, on
// Apple's Metal) on Isomer's Metal over OpenGL ES 3.1, in a headless
// context; exits non-zero if one fails. The same scenes and the same
// expected pixels.

import IsomerMetal
import IsomerMetalGLES
import Metal

#if canImport(Glibc)
import Glibc
#endif

if let problem = makeHeadlessContext() {
    print("FAIL \(problem)")
    exit(1)
}
currentMetalBackend = GLESMetalBackend()
guard let metal = MTLCreateSystemDefaultDevice(), let device = MetalDrawingPipelines(device: metal) else {
    print("FAIL no Metal device")
    exit(1)
}

RendererPixels.check(device)

var failed = false
func expect(_ check: String, _ ok: Bool, _ detail: @autoclosure () -> String) {
    if ok {
        print("PASS \(check)")
    } else {
        print("FAIL \(check): \(detail())")
        failed = true
    }
}

/// Pixel space to clip space, y down, for a `size`-square target.
func pixelTransform(_ size: Double) -> [Double] {
    [2.0 / size, 0, 0, 0, 0, -2.0 / size, 0, 0, 0, 0, 0, 0, -1, 1, 0, 1]
}

func pixel(_ pixels: [UInt8], _ width: Int, _ x: Int, _ y: Int) -> [UInt8] {
    guard pixels.count == width * width * 4 else {
        print("FAIL incomplete Metal readback for \(width)×\(width)")
        exit(1)
    }
    let base = (y * width + x) * 4
    return Array(pixels[base..<base + 4])
}

// A clear and a color triangle: 64x64 cleared blue, an opaque red triangle
// over the top-left corner.
do {
    let pixels = device.renderOffscreen(width: 64, height: 64, clear: MTLClearColor(red: 0, green: 0, blue: 1, alpha: 1)) { pass in
        pass.setTransform(pixelTransform(64))
        pass.drawColor(vertices: [
            0, 0, 1, 0, 0, 1,
            64, 0, 1, 0, 0, 1,
            0, 64, 1, 0, 0, 1,
        ])
    }
    expect("clear and color triangle: size", pixels.count == 64 * 64 * 4, "\(pixels.count) bytes")
    if pixels.count == 64 * 64 * 4 {
        expect("clear and color triangle: inside", pixel(pixels, 64, 4, 4) == [255, 0, 0, 255], "\(pixel(pixels, 64, 4, 4))")
        expect("clear and color triangle: cleared", pixel(pixels, 64, 60, 60) == [0, 0, 255, 255], "\(pixel(pixels, 64, 60, 60))")
    }
}

// A textured quad: a 2x2 texture, green left and white right, over 32x32.
do {
    guard let texture = device.makeRGBA8Texture(width: 2, height: 2, rgba: [
        0, 255, 0, 255, 255, 255, 255, 255,
        0, 255, 0, 255, 255, 255, 255, 255,
    ]) else {
        print("FAIL texture allocation")
        exit(1)
    }
    let pixels = device.renderOffscreen(width: 32, height: 32, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)) { pass in
        pass.setTransform(pixelTransform(32))
        pass.drawTextured(vertices: [
            0, 0, 0, 0, 32, 0, 1, 0, 0, 32, 0, 1,
            32, 0, 1, 0, 32, 32, 1, 1, 0, 32, 0, 1,
        ], texture: texture)
    }
    expect("textured quad: left", pixel(pixels, 32, 2, 16) == [0, 255, 0, 255], "\(pixel(pixels, 32, 2, 16))")
    expect("textured quad: right", pixel(pixels, 32, 30, 16) == [255, 255, 255, 255], "\(pixel(pixels, 32, 30, 16))")
}

// A rounded rectangle, and a fill clipped by a scissor.
do {
    let pixels = device.renderOffscreen(width: 64, height: 64, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)) { pass in
        pass.setTransform(pixelTransform(64))
        pass.drawRects(instances: [8, 8, 48, 48, 20, 0, 1, 1, 1, 1, 0])
        pass.setScissor(x: 0, y: 0, width: 32, height: 64)
        pass.drawRects(instances: [0, 56, 64, 8, 0, 0, 1, 0, 0, 1, 0])
        pass.clearScissor()
    }
    expect("rounded rect: center", pixel(pixels, 64, 32, 32) == [255, 255, 255, 255], "\(pixel(pixels, 64, 32, 32))")
    expect("rounded rect: corner cut", pixel(pixels, 64, 9, 9) == [0, 0, 0, 255], "\(pixel(pixels, 64, 9, 9))")
    expect("scissor: inside", pixel(pixels, 64, 10, 60) == [255, 0, 0, 255], "\(pixel(pixels, 64, 10, 60))")
    expect("scissor: outside", pixel(pixels, 64, 50, 60) == [0, 0, 0, 255], "\(pixel(pixels, 64, 50, 60))")
}

// Blending: half-transparent white over black is mid gray.
do {
    let pixels = device.renderOffscreen(width: 8, height: 8, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)) { pass in
        pass.setTransform(pixelTransform(8))
        pass.drawColor(vertices: [
            0, 0, 1, 1, 1, 0.5,
            8, 0, 1, 1, 1, 0.5,
            0, 8, 1, 1, 1, 0.5,
        ])
    }
    let gray = pixel(pixels, 8, 2, 2)
    expect("blend: mid gray", abs(Double(gray[0]) - 127.5) <= 2 && abs(Double(gray[1]) - 127.5) <= 2, "\(gray)")
}

exit(failed ? 1 : 0)
