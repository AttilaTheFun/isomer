// A headless OpenGL ES 3.1 context through EGL with no surface (Mesa's
// surfaceless platform, EGL_PLATFORM=surfaceless): what the backend's check
// draws in off-screen on Linux.

typealias EGLDisplay = UnsafeMutableRawPointer
typealias EGLConfig = UnsafeMutableRawPointer
typealias EGLContext = UnsafeMutableRawPointer

@_extern(c) func eglGetDisplay(_ native: UnsafeMutableRawPointer?) -> EGLDisplay?
@_extern(c) func eglInitialize(_ display: EGLDisplay, _ major: UnsafeMutablePointer<Int32>?, _ minor: UnsafeMutablePointer<Int32>?) -> UInt32
@_extern(c) func eglBindAPI(_ api: UInt32) -> UInt32
@_extern(c) func eglChooseConfig(
    _ display: EGLDisplay, _ attributes: UnsafePointer<Int32>, _ configs: UnsafeMutablePointer<EGLConfig?>,
    _ size: Int32, _ count: UnsafeMutablePointer<Int32>) -> UInt32
@_extern(c) func eglCreateContext(
    _ display: EGLDisplay, _ config: EGLConfig?, _ share: EGLContext?, _ attributes: UnsafePointer<Int32>) -> EGLContext?
@_extern(c) func eglMakeCurrent(_ display: EGLDisplay, _ draw: UnsafeMutableRawPointer?, _ read: UnsafeMutableRawPointer?, _ context: EGLContext?) -> UInt32
@_extern(c) func eglGetError() -> Int32

/// Makes an OpenGL ES 3.1 context current on this thread, or says why not.
func makeHeadlessContext() -> String? {
    guard let display = eglGetDisplay(nil) else { return "no EGL display" }
    var major: Int32 = 0, minor: Int32 = 0
    guard eglInitialize(display, &major, &minor) != 0 else { return "eglInitialize failed: \(eglGetError())" }
    guard eglBindAPI(0x30A0) != 0 else { return "no OpenGL ES API" }
    // EGL_RENDERABLE_TYPE: EGL_OPENGL_ES3_BIT; EGL_SURFACE_TYPE: EGL_PBUFFER_BIT
    // (its default, windows, the surfaceless platform has none of).
    let attributes: [Int32] = [0x3040, 0x40, 0x3033, 0x1, 0x3038]
    var config: EGLConfig?
    var count: Int32 = 0
    guard eglChooseConfig(display, attributes, &config, 1, &count) != 0, count > 0 else { return "no ES 3 config" }
    let contextAttributes: [Int32] = [0x3098, 3, 0x30FB, 1, 0x3038]  // ES 3.1
    guard let context = eglCreateContext(display, config, nil, contextAttributes) else {
        return "no ES 3.1 context: \(eglGetError())"
    }
    guard eglMakeCurrent(display, nil, nil, context) != 0 else { return "eglMakeCurrent failed: \(eglGetError())" }
    return nil
}
