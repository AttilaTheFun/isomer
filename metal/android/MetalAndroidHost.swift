// Isomer's Metal on Android's views outside SwiftUI: the host of QuartzCore's
// layers on IsomerMetalSurfaceViews (android/libraries/metal_surface), each a
// window surface of the process's one EGL context (Kotlin's IsomerEGL). It
// gives the layers their drawables (one a frame, sized as the window until
// the app sets drawableSize), Choreographer's frames for CAMetalDisplayLink,
// and the views' MotionEvents for IsomerSurfaceInput (docs/metal_surfaces.md).
//
// Metal itself is the process's one backend on the context
// (GLESContextBackend), which an IsomerView's renderer shares: a frame is
// drawn into a drawable texture and, when presented, copied into the view's
// window and swapped, with whatever was current put back after.

import Foundation
import IsomerFFI
import IsomerMetal
import IsomerMetalEGL
import IsomerMetalGLES
import IsomerSurfaceInput
import Metal
import QuartzCore

/// The Kotlin side (IsomerMetalSurfaceView's companion): asks for frames and
/// listens for input.
@ExportedInterface(namespace: "metal_android")
public protocol IsomerAndroidSurfaceHost {
    /// One Choreographer frame for the surface (while its view is attached
    /// and shown): `isomerAndroidSurfaceFrame` when it comes.
    func requestFrame(surface: Int32)
    /// Takes the view's touches, mouse and scroll for its handler (or stops).
    func watchInput(surface: Int32, watch: Bool)
}

/// Installs the Kotlin side as QuartzCore's display host for Android's views.
@ExportedFunction(namespace: "metal_android")
public func isomerAndroidSurfaceConnect(host: any IsomerAndroidSurfaceHost) {
    let displayHost = AndroidDisplayHost(host: host)
    AndroidDisplayHost.current = displayHost
    CADisplayRegistry.install(displayHost)
    IsomerSurfaceInput.hostWatch = { surface, watch in host.watchInput(surface: surface, watch: watch) }
}

/// A view's window surface, made on the context (`contextGeneration`,
/// IsomerEGL's number for it), which is current: `display` and `window` are
/// its EGLDisplay and EGLSurface (EGLObjectHandle.getNativeHandle(), in
/// decimal: a handle's every bit kept).
@ExportedFunction(namespace: "metal_android")
public func isomerAndroidSurfaceAttached(surface: Int32, display: String, window: String, contextGeneration: Int32) {
    guard let host = AndroidDisplayHost.current,
          let displayHandle = Int64(display), let windowHandle = Int64(window),
          let displayPointer = UnsafeMutableRawPointer(bitPattern: Int(truncatingIfNeeded: displayHandle)),
          let windowPointer = UnsafeMutableRawPointer(bitPattern: Int(truncatingIfNeeded: windowHandle)) else { return }
    // The process's backend for this context: made when it is new (the
    // first view, or a context made again), shared otherwise.
    _ = GLESContextBackend.current(generation: Int(contextGeneration))
    let state = host.state(surface)
    GLESSurfaceRegistry.shared.set(surface, .eglWindow(
        display: displayPointer, surface: windowPointer,
        size: { [weak state] in state?.drawableSize },
        windowSize: { [weak state] in state?.windowSize }))
    CADisplayRegistry.surfaceChanged(surface)
}

/// The view's window surface is gone (its holder's surface destroyed, or
/// the context lost): no drawables until it is attached again.
@ExportedFunction(namespace: "metal_android")
public func isomerAndroidSurfaceDetached(surface: Int32) {
    GLESSurfaceRegistry.shared.remove(surface)
}

/// The window's size in pixels and the display's density (pixels a point).
@ExportedFunction(namespace: "metal_android")
public func isomerAndroidSurfaceChanged(surface: Int32, widthPx: Int32, heightPx: Int32, density: Double) {
    guard let host = AndroidDisplayHost.current else { return }
    let state = host.state(surface)
    state.widthPx = Int(widthPx)
    state.heightPx = Int(heightPx)
    state.density = density > 0 ? density : 1
    CADisplayRegistry.surfaceChanged(surface)
}

/// Choreographer's frame for a surface: `age` how long ago its vsync was,
/// in seconds (System.nanoTime() now less its frameTimeNanos), which places
/// the frame on CACurrentMediaTime's clock whatever clock that is.
@ExportedFunction(namespace: "metal_android")
public func isomerAndroidSurfaceFrame(surface: Int32, age: Double) {
    AndroidDisplayHost.current?.state(surface).taken = false
    CADisplayRegistry.frame(surface: surface, timestamp: CACurrentMediaTime() - max(age, 0))
}

/// The EGL error a present to a view's window got since the last call (0:
/// none): Kotlin takes it after each frame, so that a context lost while
/// presenting is made again (IsomerEGL).
@ExportedFunction(namespace: "metal_android")
public func isomerAndroidSurfaceTakeError() -> Int32 {
    takeEGLPresentError()
}

/// A pointer on a view (points from its top left).
@ExportedFunction(namespace: "metal_android")
public func isomerAndroidSurfacePointer(
    surface: Int32, phase: Int32, id: Int32, x: Double, y: Double, kind: Int32,
    buttons: Int32, pressure: Double, modifiers: Int32, coalesced: Int32
) {
    IsomerSurfaceInput.deliver(.pointer(
        phase: IsomerPointerPhase(rawValue: phase) ?? .moved, id: id, x: x, y: y,
        kind: IsomerPointerKind(rawValue: kind) ?? .touch, buttons: buttons, pressure: pressure,
        modifiers: IsomerInputModifiers(rawValue: modifiers), coalesced: coalesced), surface: surface)
}

/// A scroll on a view (a mouse wheel's, a trackpad's), in points.
@ExportedFunction(namespace: "metal_android")
public func isomerAndroidSurfaceWheel(surface: Int32, deltaX: Double, deltaY: Double, x: Double, y: Double, modifiers: Int32) {
    IsomerSurfaceInput.deliver(
        .wheel(deltaX: deltaX, deltaY: deltaY, x: x, y: y, modifiers: IsomerInputModifiers(rawValue: modifiers)),
        surface: surface)
}

/// The view is gone from its window: its input handler goes, and its state.
@ExportedFunction(namespace: "metal_android")
public func isomerAndroidSurfaceRemoved(surface: Int32) {
    IsomerSurfaceInput.setHandler(surface: surface, nil)
    GLESSurfaceRegistry.shared.remove(surface)
    AndroidDisplayHost.current?.remove(surface)
}

/// One view's surface as the host knows it.
final class AndroidSurfaceState {
    var widthPx = 0
    var heightPx = 0
    var density: Double = 1
    /// The app's drawableSize, once it sets one; until then the window's.
    var appSize: (width: Int, height: Int)?
    /// A drawable is out this frame.
    var taken = false

    var windowSize: (width: Int, height: Int)? {
        widthPx > 0 && heightPx > 0 ? (widthPx, heightPx) : nil
    }

    var drawableSize: (width: Int, height: Int)? {
        windowSize == nil ? nil : appSize ?? windowSize
    }
}

/// Android's views as QuartzCore's display host.
final class AndroidDisplayHost: CADisplayHost {
    nonisolated(unsafe) static var current: AndroidDisplayHost?

    let host: any IsomerAndroidSurfaceHost
    private var states: [Int32: AndroidSurfaceState] = [:]

    init(host: any IsomerAndroidSurfaceHost) {
        self.host = host
    }

    func state(_ surface: Int32) -> AndroidSurfaceState {
        if let state = states[surface] { return state }
        let made = AndroidSurfaceState()
        states[surface] = made
        return made
    }

    func remove(_ surface: Int32) {
        states[surface] = nil
    }

    func drawableSize(surface: Int32) -> (width: Int, height: Int)? {
        states[surface]?.drawableSize
    }

    /// From the next drawable on: one out keeps its texture's size.
    func setDrawableSize(surface: Int32, width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        state(surface).appSize = (width, height)
    }

    func metrics(surface: Int32) -> (width: Double, height: Double, scale: Double)? {
        guard let state = states[surface], state.widthPx > 0 else { return nil }
        return (Double(state.widthPx) / state.density, Double(state.heightPx) / state.density, state.density)
    }

    /// One a frame: free again at the next Choreographer frame.
    func takeDrawable(surface: Int32) -> Bool {
        guard let state = states[surface], !state.taken, state.drawableSize != nil,
              GLESSurfaceRegistry.shared.size(surface) != nil else { return false }
        state.taken = true
        return true
    }

    func requestFrame(surface: Int32) {
        host.requestFrame(surface: surface)
    }
}
