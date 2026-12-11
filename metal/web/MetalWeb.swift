// Isomer's Metal in a browser: the backend that hands the `Metal` module's
// command streams to the page's WebGPU executor
// (metal/runtime/isomer_metal_webgpu.js, the only code that touches
// navigator.gpu), and the host of QuartzCore's layers on the page's
// canvases: their drawables, sizes and scales, requestAnimationFrame's
// frames for CAMetalDisplayLink, and the canvases' pointer input for
// IsomerSurfaceInput (docs/metal_surfaces.md).
//
// The page connects the executor before the app makes its device:
//   const metalHost = await createIsomerMetalHost(canvas);
//   metalHost.connect(bridge);   // calls metalConnect(host:)

import Foundation
import IsomerFFI
import IsomerMetal
import IsomerSurfaceInput
import Metal
import QuartzCore

/// The page's WebGPU executor, implemented by createIsomerMetalHost in
/// metal/runtime/isomer_metal_webgpu.js.
@ExportedInterface
public protocol MetalWebHost {
    /// Performs a command stream (IsomerMetal's MetalCommands format). A
    /// token other than 0 asks for `metalCompleted(token:readback:)` once
    /// the GPU has finished the stream's work.
    func metalPerform(commands: [UInt8], token: Int32)
    /// A surface's (canvas's) size in pixels; 0 when there is none.
    func metalSurfaceWidth(surface: Int32) -> Int32
    func metalSurfaceHeight(surface: Int32) -> Int32
    /// The adapter's description, for `MTLDevice.name`.
    func metalAdapterName() -> String
    /// A surface's size in CSS pixels (points) and its devicePixelRatio.
    func metalSurfacePointWidth(surface: Int32) -> Double
    func metalSurfacePointHeight(surface: Int32) -> Double
    func metalSurfaceScale(surface: Int32) -> Double
    /// Sets a surface's backing store (canvas.width and height).
    func metalSetSurfaceSize(surface: Int32, width: Int32, height: Int32)
    /// Whether a drawable may be taken now (one a task), and takes it.
    func metalTakeDrawable(surface: Int32) -> Bool
    /// One requestAnimationFrame for the surface: `isomerSurfaceFrame` when it
    /// comes.
    func metalRequestFrame(surface: Int32)
    /// Listens for the surface's pointer and wheel input (or stops).
    func metalWatchInput(surface: Int32, watch: Bool)
}

/// Installs the page's executor as the platform's Metal backend, and the page
/// as the host of QuartzCore's layers.
@ExportedFunction
public func metalConnect(host: any MetalWebHost) {
    currentMetalBackend = WebMetalBackend(host: host)
    CADisplayRegistry.install(WebDisplayHost(host: host))
    IsomerSurfaceInput.hostWatch = { surface, watch in host.metalWatchInput(surface: surface, watch: watch) }
}

/// requestAnimationFrame's frame for a surface, at `timestamp` milliseconds
/// (performance.now's clock, which CACurrentMediaTime is on here).
@ExportedFunction
public func isomerSurfaceFrame(surface: Int32, timestamp: Double) {
    CADisplayRegistry.frame(surface: surface, timestamp: timestamp / 1000)
}

/// A surface's size or scale changed (its ResizeObserver).
@ExportedFunction
public func isomerSurfaceChanged(surface: Int32) {
    CADisplayRegistry.surfaceChanged(surface)
}

/// A pointer event on a surface's canvas (points from its top left).
@ExportedFunction
public func isomerSurfacePointer(
    surface: Int32, phase: Int32, id: Int32, x: Double, y: Double, kind: Int32,
    buttons: Int32, pressure: Double, modifiers: Int32, coalesced: Int32
) {
    IsomerSurfaceInput.deliver(.pointer(
        phase: IsomerPointerPhase(rawValue: phase) ?? .moved, id: id, x: x, y: y,
        kind: IsomerPointerKind(rawValue: kind) ?? .mouse, buttons: buttons, pressure: pressure,
        modifiers: IsomerInputModifiers(rawValue: modifiers), coalesced: coalesced), surface: surface)
}

/// A surface the page no longer draws to (removeSurface): its input handler
/// goes with it.
@ExportedFunction
public func isomerSurfaceRemoved(surface: Int32) {
    IsomerSurfaceInput.setHandler(surface: surface, nil)
}

/// A wheel event on a surface's canvas.
@ExportedFunction
public func isomerSurfaceWheel(surface: Int32, deltaX: Double, deltaY: Double, x: Double, y: Double, modifiers: Int32) {
    IsomerSurfaceInput.deliver(
        .wheel(deltaX: deltaX, deltaY: deltaY, x: x, y: y, modifiers: IsomerInputModifiers(rawValue: modifiers)),
        surface: surface)
}

/// The page as QuartzCore's display host.
final class WebDisplayHost: CADisplayHost {
    let host: any MetalWebHost

    init(host: any MetalWebHost) {
        self.host = host
    }

    func drawableSize(surface: Int32) -> (width: Int, height: Int)? {
        currentMetalBackend?.drawableSize(surface: surface)
    }

    func setDrawableSize(surface: Int32, width: Int, height: Int) {
        host.metalSetSurfaceSize(surface: surface, width: Int32(clamping: width), height: Int32(clamping: height))
    }

    func metrics(surface: Int32) -> (width: Double, height: Double, scale: Double)? {
        let scale = host.metalSurfaceScale(surface: surface)
        guard scale > 0 else { return nil }
        return (host.metalSurfacePointWidth(surface: surface), host.metalSurfacePointHeight(surface: surface), scale)
    }

    func takeDrawable(surface: Int32) -> Bool {
        host.metalTakeDrawable(surface: surface)
    }

    func requestFrame(surface: Int32) {
        host.metalRequestFrame(surface: surface)
    }
}

/// The executor's answer to a stream performed with a token: the GPU has
/// finished it, and `readback` holds what it read back (MetalReadback's
/// format).
@ExportedFunction
public func metalCompleted(token: Int32, readback: [UInt8]) {
    guard let backend = currentMetalBackend as? WebMetalBackend,
          let completion = backend.completions.removeValue(forKey: token) else { return }
    completion(MetalReadback(decoding: readback))
}

final class WebMetalBackend: MetalBackend {
    let host: any MetalWebHost
    var completions: [Int32: (MetalReadback) -> Void] = [:]
    private var nextToken: Int32 = 0

    init(host: any MetalWebHost) {
        self.host = host
    }

    lazy var name: String = host.metalAdapterName()

    func perform(_ commands: [UInt8], completion: ((MetalReadback) -> Void)?) {
        var token: Int32 = 0
        if let completion {
            nextToken = nextToken == Int32.max ? 1 : nextToken + 1
            token = nextToken
            completions[token] = completion
        }
        host.metalPerform(commands: commands, token: token)
    }

    func drawableSize(surface: Int32) -> (width: Int, height: Int)? {
        let width = Int(host.metalSurfaceWidth(surface: surface))
        let height = Int(host.metalSurfaceHeight(surface: surface))
        guard width > 0, height > 0 else { return nil }
        return (width, height)
    }
}

/// A frame of a layer: its texture, to render into and present.
public protocol IsomerMetalDrawable: MTLDrawable {
    var texture: any MTLTexture { get }
}

/// QuartzCore's CAMetalLayer, which this was before it (a layer on a canvas).
public typealias IsomerMetalLayer = CAMetalLayer

extension CAMetalLayer {
    /// A layer on the page's canvas `surface`: 1 is the canvas the page gave
    /// createIsomerMetalHost, and `metalHost.addSurface` numbers others.
    public convenience init(surface: Int32) {
        self.init()
        _surface = surface
        _refreshMetrics()
    }

    /// The canvas it draws to.
    public var surface: Int32 { _surface }
}

extension _IsomerSurfaceDrawable: IsomerMetalDrawable {}
