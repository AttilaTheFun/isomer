// The backend's surface registry with two EGL surfaces of one context (two
// pbuffers here, as two views' windows on Android): a frame presented to
// the one that isn't current lands there, and what was current is current
// again after, so the other's next frame draws into its own. Manual, on
// Linux with Mesa's surfaceless EGL (EGL_PLATFORM=surfaceless), as
// //metal/gles/tests:gles_metal_check.

import IsomerMetal
import IsomerMetalEGL
import IsomerMetalGLES
import Metal

#if canImport(Glibc)
import Glibc
#endif

@_extern(c) func eglGetDisplay(_ native: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
@_extern(c) func eglInitialize(_ display: UnsafeMutableRawPointer, _ major: UnsafeMutablePointer<Int32>?, _ minor: UnsafeMutablePointer<Int32>?) -> UInt32
@_extern(c) func eglBindAPI(_ api: UInt32) -> UInt32
@_extern(c) func eglChooseConfig(
    _ display: UnsafeMutableRawPointer, _ attributes: UnsafePointer<Int32>, _ configs: UnsafeMutablePointer<UnsafeMutableRawPointer?>,
    _ size: Int32, _ count: UnsafeMutablePointer<Int32>) -> UInt32
@_extern(c) func eglCreateContext(
    _ display: UnsafeMutableRawPointer, _ config: UnsafeMutableRawPointer?, _ share: UnsafeMutableRawPointer?,
    _ attributes: UnsafePointer<Int32>) -> UnsafeMutableRawPointer?
@_extern(c) func eglCreatePbufferSurface(
    _ display: UnsafeMutableRawPointer, _ config: UnsafeMutableRawPointer?, _ attributes: UnsafePointer<Int32>) -> UnsafeMutableRawPointer?
@_extern(c) func eglMakeCurrent(
    _ display: UnsafeMutableRawPointer?, _ draw: UnsafeMutableRawPointer?, _ read: UnsafeMutableRawPointer?,
    _ context: UnsafeMutableRawPointer?) -> UInt32
@_extern(c) func eglGetCurrentSurface(_ readDraw: Int32) -> UnsafeMutableRawPointer?
@_extern(c) func eglGetError() -> Int32
@_extern(c) func glClearColor(_ r: Float, _ g: Float, _ b: Float, _ a: Float)
@_extern(c) func glClear(_ mask: UInt32)
@_extern(c) func glBindFramebuffer(_ target: UInt32, _ framebuffer: UInt32)
@_extern(c) func glReadPixels(
    _ x: Int32, _ y: Int32, _ width: Int32, _ height: Int32, _ format: UInt32, _ type: UInt32, _ pixels: UnsafeMutableRawPointer)
@_extern(c) func glFinish()

var failed = false
func expect(_ ok: Bool, _ what: String) {
    print("\(ok ? "ok" : "FAIL") \(what)")
    if !ok { failed = true }
}

let side: Int32 = 8
guard let display = eglGetDisplay(nil), eglInitialize(display, nil, nil) != 0, eglBindAPI(0x30A0) != 0 else {
    print("FAIL no EGL display: 0x\(String(eglGetError(), radix: 16))")
    exit(1)
}
// ES 3 renderable, pbuffers, RGBA8.
let attributes: [Int32] = [0x3040, 0x40, 0x3033, 0x1, 0x3024, 8, 0x3023, 8, 0x3022, 8, 0x3021, 8, 0x3038]
var config: UnsafeMutableRawPointer?
var count: Int32 = 0
guard eglChooseConfig(display, attributes, &config, 1, &count) != 0, count > 0,
      let context = eglCreateContext(display, config, nil, [0x3098, 3, 0x30FB, 1, 0x3038]) else {
    print("FAIL no ES 3.1 context: 0x\(String(eglGetError(), radix: 16))")
    exit(1)
}
let pbuffer: [Int32] = [0x3057, side, 0x3056, side, 0x3038]
guard let first = eglCreatePbufferSurface(display, config, pbuffer),
      let second = eglCreatePbufferSurface(display, config, pbuffer) else {
    print("FAIL no pbuffers: 0x\(String(eglGetError(), radix: 16))")
    exit(1)
}

/// The center pixel of the current surface's default framebuffer.
func centerPixel() -> [UInt8] {
    var pixel = [UInt8](repeating: 0, count: 4)
    glBindFramebuffer(0x8D40, 0)
    glReadPixels(side / 2, side / 2, 1, 1, 0x1908, 0x1401, &pixel)
    return pixel
}

// The first surface current, as an IsomerView's window is while it draws;
// blue in both.
_ = eglMakeCurrent(display, second, second, context)
glClearColor(0, 0, 1, 1)
glClear(0x4000)
_ = eglMakeCurrent(display, first, first, context)
glClearColor(0, 0, 1, 1)
glClear(0x4000)

let registry = GLESSurfaceRegistry()
registry.set(1, .window(size: { (Int(side), Int(side)) }))
var warnings: [String] = []
registry.set(2, .eglWindow(display: display, surface: second, size: { (Int(side), Int(side)) }, warn: { warnings.append($0) }))
currentMetalBackend = GLESMetalBackend(surfaces: .registry(registry))
guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
    print("FAIL no Metal device")
    exit(1)
}

/// A frame cleared to `color`, presented to `surface`.
func frame(surface: Int32, red: Double, green: Double) {
    guard let drawable = _isomerNextDrawable(device: device, surface: surface, pixelFormat: .rgba8Unorm) else {
        expect(false, "a drawable for surface \(surface)")
        return
    }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColor(red: red, green: green, blue: 0, alpha: 1)
    guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
    encoder.endEncoding()
    buffer.present(drawable)
    buffer.commit()
}

// Both drawing every frame, as an IsomerView and a Metal view beside it do.
for index in 0..<4 {
    frame(surface: 2, red: 1, green: 0)  // red, to the other surface
    expect(eglGetCurrentSurface(0x3059) == first && eglGetCurrentSurface(0x305A) == first,
        "frame \(index): after presenting to surface 2, surface 1 is current again")
    frame(surface: 1, red: 0, green: 1)  // green, to the current one
    expect(eglGetCurrentSurface(0x3059) == first, "frame \(index): surface 1 still current after its own frame")
}
glFinish()
expect(centerPixel() == [0, 255, 0, 255], "surface 1 shows its own frames (green): \(centerPixel())")
_ = eglMakeCurrent(display, second, second, context)
expect(centerPixel() == [255, 0, 0, 255], "surface 2 shows its frames (red): \(centerPixel())")
_ = eglMakeCurrent(display, first, first, context)
expect(warnings.isEmpty, "no warnings: \(warnings)")
exit(failed ? 1 : 0)
