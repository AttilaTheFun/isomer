// CALayer and CAMetalLayer: the part of Apple's API a Metal surface outside
// SwiftUI uses. A layer is bound to a host's surface (a canvas, an Android
// view) by the host's own API; one that isn't gives no drawables.

import Foundation
import Metal

/// A layer's size and scale, as its host's surface has them. Apple's has the
/// whole of Core Animation's layer tree; this has what a Metal surface reads.
open class CALayer: NSObject {
    /// The layer's size in points, as its surface is shown.
    open var bounds: CGRect = .zero
    /// Pixels per point (a browser's devicePixelRatio, a display's density).
    open var contentsScale: CGFloat = 1

    public override init() {
        super.init()
    }
}

/// A layer whose frames are Metal drawables, as Apple's: `nextDrawable()`
/// hands out the next one, a command buffer presents it.
///
/// How it differs from Apple's:
/// - `nextDrawable()` never waits. Apple's waits up to a second for a
///   drawable to come free; here, where the thread that would wait is the one
///   that frees them (a browser's, Android's main thread), it answers nil at
///   once, and the frame is skipped. `allowsNextDrawableTimeout` changes
///   nothing. Debug builds log it once a layer, the first time.
/// - `drawableSize` is the surface's backing size in pixels; setting it sets
///   that (a canvas's backing store). Nothing changes it behind the app's back
///   when the surface is resized: the app reads `bounds` and `contentsScale`
///   (as a CAMetalDisplayLink's update comes) and sets it.
open class CAMetalLayer: CALayer {
    open var device: (any MTLDevice)?
    open var pixelFormat: MTLPixelFormat = .bgra8Unorm
    open var framebufferOnly = true
    /// 2 or 3, as Apple's.
    open var maximumDrawableCount = 3 {
        didSet { maximumDrawableCount = min(max(maximumDrawableCount, 2), 3) }
    }
    open var allowsNextDrawableTimeout = true
    open var presentsWithTransaction = false

    /// The surface this layer draws to (0: none), set by a host's API.
    package var _surface: Int32 = 0 {
        didSet { generation = CADisplayRegistry.generation }
    }
    private var generation = CADisplayRegistry.generation
    var hasCurrentSurface: Bool { _surface != 0 && generation == CADisplayRegistry.generation }
    private var surfaceHost: (any CADisplayHost)? { hasCurrentSurface ? CADisplayRegistry.host : nil }
    private var warnedNoDrawable = false

    public override init() {
        super.init()
        // Drawables' presentedTime, on this module's clock.
        _isomerMediaTime = CACurrentMediaTime
    }

    open var drawableSize: CGSize {
        get {
            guard let size = surfaceHost?.drawableSize(surface: _surface) else { return .zero }
            return CGSize(width: size.width, height: size.height)
        }
        set {
            surfaceHost?.setDrawableSize(
                surface: _surface, width: Int(newValue.width.rounded()), height: Int(newValue.height.rounded()))
        }
    }

    /// The surface's next frame, or nil at once when none is free (one is out
    /// this frame already), the layer has no surface or no device.
    open func nextDrawable() -> (any CAMetalDrawable)? {
        guard let host = surfaceHost,
              let device = device ?? MTLCreateSystemDefaultDevice() else { return nil }
        guard host.takeDrawable(surface: _surface),
              let drawable = _isomerNextDrawable(device: device, surface: _surface, pixelFormat: pixelFormat) else {
            #if DEBUG
            if !warnedNoDrawable {
                warnedNoDrawable = true
                print("[QuartzCore] CAMetalLayer.nextDrawable() returned nil: none is free this frame. "
                    + "Off Apple's platforms it never waits for one (a frame is skipped instead); "
                    + "acquire one drawable a frame, as CAMetalDisplayLink's update hands it out.")
            }
            #endif
            return nil
        }
        return _CAMetalDrawable(drawable, layer: self)
    }

    /// The bounds and scale the host reports for the surface now.
    package func _refreshMetrics() {
        guard let metrics = surfaceHost?.metrics(surface: _surface) else { return }
        bounds = CGRect(x: 0, y: 0, width: metrics.width, height: metrics.height)
        contentsScale = metrics.scale
    }
}

/// A frame of a Metal layer: its texture, to render into and present.
public protocol CAMetalDrawable: MTLDrawable {
    var texture: any MTLTexture { get }
    var layer: CAMetalLayer { get }
}

/// A surface's drawable as Apple's protocol has it: Isomer's, with its layer.
final class _CAMetalDrawable: CAMetalDrawable, _IsomerSurfaceDrawableWrapper {
    let _surfaceDrawable: _IsomerSurfaceDrawable
    let layer: CAMetalLayer

    init(_ drawable: _IsomerSurfaceDrawable, layer: CAMetalLayer) {
        _surfaceDrawable = drawable
        self.layer = layer
    }

    var texture: any MTLTexture { _surfaceDrawable.texture }
    var drawableID: Int { _surfaceDrawable.drawableID }
    var presentedTime: CFTimeInterval { _surfaceDrawable.presentedTime }
    func present() { _surfaceDrawable.present() }
    func present(at presentationTime: CFTimeInterval) { _surfaceDrawable.present(at: presentationTime) }
    func present(afterMinimumDuration duration: CFTimeInterval) {
        _surfaceDrawable.present(afterMinimumDuration: duration)
    }
    func addPresentedHandler(_ block: @escaping MTLDrawablePresentedHandler) {
        _surfaceDrawable.addPresentedHandler(block)
    }
}

/// The time on the clock CAMetalDisplayLink's timestamps are on, in seconds.
public func CACurrentMediaTime() -> CFTimeInterval {
    ProcessInfo.processInfo.systemUptime
}
