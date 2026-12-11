// A surface of the registry (GLESSurfaceRegistry) that is an EGL window
// surface of the process's one context, but not the one current when the
// frame is drawn: an Android view's own window beside an IsomerView's.
// Presenting makes it current, copies the drawable into its default
// framebuffer, swaps it, and puts back exactly what was current before, so
// the next frame drawn for another surface (an IsomerView's, which draws and
// swaps its own) finds its own window current.

import IsomerMetalGLES

typealias EGLDisplay = UnsafeMutableRawPointer
typealias EGLSurface = UnsafeMutableRawPointer
typealias EGLContext = UnsafeMutableRawPointer

@_extern(c) func eglGetCurrentDisplay() -> EGLDisplay?
@_extern(c) func eglGetCurrentContext() -> EGLContext?
@_extern(c) func eglGetCurrentSurface(_ readDraw: Int32) -> EGLSurface?
@_extern(c) func eglMakeCurrent(_ display: EGLDisplay?, _ draw: EGLSurface?, _ read: EGLSurface?, _ context: EGLContext?) -> UInt32
@_extern(c) func eglSwapBuffers(_ display: EGLDisplay?, _ surface: EGLSurface?) -> UInt32
@_extern(c) func eglGetError() -> Int32

private let EGL_DRAW: Int32 = 0x3059
private let EGL_READ: Int32 = 0x305A

/// What was current on this thread: restored after a present elsewhere.
struct EGLCurrent: Equatable {
    var display: EGLDisplay?
    var draw: EGLSurface?
    var read: EGLSurface?
    var context: EGLContext?

    static var now: EGLCurrent {
        EGLCurrent(
            display: eglGetCurrentDisplay(), draw: eglGetCurrentSurface(EGL_DRAW),
            read: eglGetCurrentSurface(EGL_READ), context: eglGetCurrentContext())
    }
}

extension GLESSurfaceRegistry.Surface {
    /// An EGL window surface (`surface`, on `display`) of the current
    /// context, its drawables `size()` pixels, copied (scaled where they
    /// differ) into the window's `windowSize()` (the drawables' size when
    /// nil). `warn` hears of a present that failed.
    public static func eglWindow(
        display: UnsafeMutableRawPointer, surface: UnsafeMutableRawPointer,
        size: @escaping () -> (width: Int, height: Int)?,
        windowSize: (() -> (width: Int, height: Int)?)? = nil,
        warn: @escaping (String) -> Void = { print("IsomerMetal (EGL): \($0)") }
    ) -> Self {
        let window = Self.window(size: windowSize ?? size)
        return Self(size: size) { texture, width, height in
            presentToEGLWindow(display: display, surface: surface, warn: warn) {
                window.present(texture, width, height)
            }
        }
    }
}

/// The EGL error the last present to a window that failed got (0: none
/// since it was last taken): a host's to take after a frame, as a lost
/// context shows itself there first (EGL_CONTEXT_LOST from the swap).
nonisolated(unsafe) private var lastPresentError: Int32 = 0

/// The error a present got since the last call (0: none), and clears it.
public func takeEGLPresentError() -> Int32 {
    defer { lastPresentError = 0 }
    return lastPresentError
}

/// Makes `surface` current on the current context, runs `copy`, swaps, and
/// restores what was current. When that can't be restored, nothing (no
/// surface) is left current with the context rather than `surface`: the
/// caller's next frame then fails to make its own current and says so,
/// rather than drawing into this window.
@discardableResult
func presentToEGLWindow(
    display: EGLDisplay, surface: EGLSurface, warn: (String) -> Void, copy: () -> Void
) -> Bool {
    let before = EGLCurrent.now
    guard let context = before.context else {
        warn("no context is current: a frame for surface \(surface) not presented")
        return false
    }
    let switched = before.draw != surface || before.read != surface
    if switched, eglMakeCurrent(display, surface, surface, context) == 0 {
        lastPresentError = eglGetError()
        warn("eglMakeCurrent failed (0x\(String(lastPresentError, radix: 16))): a frame not presented")
        return false
    }
    copy()
    let swapped = eglSwapBuffers(display, surface) != 0
    if !swapped {
        lastPresentError = eglGetError()
        warn("eglSwapBuffers failed (0x\(String(lastPresentError, radix: 16)))")
    }
    guard switched else { return swapped }
    if eglMakeCurrent(before.display ?? display, before.draw, before.read, context) == 0 {
        warn("restoring the current surface failed (0x\(String(eglGetError(), radix: 16))): none left current")
        _ = eglMakeCurrent(display, nil, nil, context)
        return false
    }
    return swapped
}
