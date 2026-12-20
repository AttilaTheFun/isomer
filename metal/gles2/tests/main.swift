// Run with EGL_PLATFORM=surfaceless and MESA_GLES_VERSION_OVERRIDE=2.0.
import IsomerGLES2Drawing
import IsomerRectangleGeometry

@_extern(c) func eglCreatePbufferSurface(
    _ display: EGLDisplay, _ config: EGLConfig, _ attributes: UnsafePointer<Int32>
) -> UnsafeMutableRawPointer?
@_extern(c) func glReadPixels(_ x: Int32, _ y: Int32, _ w: Int32, _ h: Int32,
                             _ format: UInt32, _ type: UInt32, _ pixels: UnsafeMutableRawPointer)
@_extern(c) func glGetError() -> UInt32

func makeSurface() {
    guard let display = eglGetDisplay(nil), eglInitialize(display, nil, nil) != 0,
          eglBindAPI(0x30A0) != 0 else { fatalError("EGL initialization failed") }
    // ES2, pbuffer, RGBA8.
    let attributes: [Int32] = [0x3040, 4, 0x3033, 1, 0x3024, 8, 0x3023, 8, 0x3022, 8, 0x3021, 8, 0x3038]
    var config: EGLConfig?
    var count: Int32 = 0
    guard eglChooseConfig(display, attributes, &config, 1, &count) != 0, count == 1, let config,
          let context = eglCreateContext(display, config, nil, [0x3098, 2, 0x3038]),
          let surface = eglCreatePbufferSurface(display, config, [0x3057, 32, 0x3056, 32, 0x3038]),
          eglMakeCurrent(display, surface, surface, context) != 0 else {
        fatalError("ES2 pbuffer failed: \(eglGetError())")
    }
}

func check(_ x: Int32, _ y: Int32, _ expected: [UInt8]) {
    var rgba = [UInt8](repeating: 0, count: 4)
    glReadPixels(x, 31 - y, 1, 1, 0x1908, 0x1401, &rgba)
    let error = glGetError()
    guard error == 0, rgba == expected else {
        fatalError("ES2 (\(x),\(y)): \(rgba), expected \(expected), GL error \(error)")
    }
}

makeSurface()
let gpu = GLES2Drawing()
let matrix: [Float] = [0.0625,0,0,0, 0,-0.0625,0,0, 0,0,0,0, -1,1,0,1]
let texture = gpu.makeTexture(width: 1, height: 1, rgba: [0, 0, 255, 255])
guard texture != 0, gpu.makeTexture(width: 1, height: 1, rgba: []) == 0 else { fatalError("ES2 upload") }
gpu.beginFrame(width: 32, height: 32, red: 1, green: 1, blue: 1, alpha: 1)
gpu.drawTextured(vertices: [0,0,0,0, 16,0,1,0, 0,16,0,1], texture: texture, transform: matrix)
gpu.drawColor(vertices: [16,0,1,0,0,1, 32,0,1,0,0,1, 16,16,1,0,0,1], transform: matrix)
gpu.setScissor(x: 0, y: 16, width: 16, height: 16)
gpu.drawRects(vertices: expandRectInstances([0,16,32,16,6,0,0,1,0,1,0]), transform: matrix)
check(2, 2, [0, 0, 255, 255])
check(18, 2, [255, 0, 0, 255])
check(8, 24, [0, 255, 0, 255])
check(0, 16, [255, 255, 255, 255])
check(24, 24, [255, 255, 255, 255])
gpu.beginFrame(width: 32, height: 32, red: 0, green: 0, blue: 0, alpha: 1)
check(24, 24, [0, 0, 0, 255])
gpu.destroyTexture(texture)
print("OpenGL ES 2 fallback pixel checks passed")

// Repeat the scene through the production renderer. The fixed programs
// must be reachable through Metal without installing a general ES 2 device.
import IsomerGLES2Renderer
import IsomerMetalDrawing
import Metal

let device = makeGLES2RendererDevice { id in id == 1 ? (32, 32) : nil }
guard MTLCreateSystemDefaultDevice() == nil,
      let surface = MetalFrameSurface(device: device, next: {
          guard let drawable = _isomerNextDrawable(device: device, surface: 1, pixelFormat: .bgra8Unorm)
          else { return nil }
          return (drawable, drawable.texture)
      }),
      let blue = surface.upload(width: 1, height: 1, rgba: [0, 0, 255, 255])
else { fatalError("Private ES 2 surface failed") }
for _ in 0..<2 {
    guard let pass = surface.beginFrame(clear: MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1))
    else { fatalError("No ES 2 pass") }
    pass.setTransform(matrix.map { Double($0) })
    pass.drawTextured(vertices: [0,0,0,0, 16,0,1,0, 0,16,0,1], texture: blue)
    pass.drawColor(vertices: [16,0,1,0,0,1, 32,0,1,0,0,1, 16,16,1,0,0,1])
    pass.setScissor(x: 0, y: 16, width: 16, height: 16)
    let rect: [Float] = [0,16,32,16,6,0,0,1,0,1,0]
    pass.drawRects(instances: Array(repeating: rect, count: 16).flatMap { $0 })
    surface.endFrame()
    check(2, 2, [0, 0, 255, 255])
    check(18, 2, [255, 0, 0, 255])
    check(8, 24, [0, 255, 0, 255])
    check(0, 16, [255, 255, 255, 255])
    check(24, 24, [255, 255, 255, 255])
}
print("MetalRenderer on OpenGL ES 2 passed two frames")
