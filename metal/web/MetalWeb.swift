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
    /// token other than 0 asks for `metalFinished` once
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
    let previous = currentMetalBackend as? WebMetalBackend
    let backend = WebMetalBackend(host: host)
    currentMetalBackend = backend
    previous?.close(.replaced)
    guard currentMetalBackend === backend else { return }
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

/// The connection that will own callbacks for this executor. A late
/// response for a retired device must never finish another device's work.
@ExportedFunction
public func metalConnectionID() -> Int32 {
    (currentMetalBackend as? WebMetalBackend)?.connection ?? 0
}

@ExportedFunction
public func metalConnectionClosed(connection: Int32, lost: Bool, reason: String, message: String) {
    guard let backend = currentMetalBackend as? WebMetalBackend, backend.connection == connection else { return }
    currentMetalBackend = nil
    backend.close(lost ? .deviceLost(reason: reason, message: message) : .replaced)
}

/// A failed command has a message. A successful one has the executor's
/// MetalReadback bytes, which can be empty.
@ExportedFunction
public func metalFinished(connection: Int32, token: Int32, readback: [UInt8], failure: String) {
    guard let backend = currentMetalBackend as? WebMetalBackend, backend.connection == connection,
          let completion = backend.completions.removeValue(forKey: token) else { return }
    if failure.isEmpty {
        completion(MetalReadback(decoding: readback))
    } else {
        completion(MetalReadback(error: MTLCommandBufferError(.internal, userInfo: ["NSLocalizedDescription": failure])))
    }
}

/// Older executors supply only a token. Tokens keep advancing across connections.
@ExportedFunction
public func metalCompleted(token: Int32, readback: [UInt8]) {
    metalFinished(connection: metalConnectionID(), token: token, readback: readback, failure: "")
}

/// Observes the end of one web device even when it has no work in flight.
/// Keep the observation for as long as you want the callback. Drop it or
/// call cancel() to stop observing. The observation does not keep the device.
@MainActor
public final class WebMetalDeviceObservation {
    public enum Event: Equatable, Sendable {
        /// The browser reported GPUDevice.lost.
        case deviceLost(reason: String, message: String)
        /// The page disconnected this executor or connected a different one.
        case replaced

        fileprivate var commandError: MTLCommandBufferError {
            let description: String
            switch self {
            case let .deviceLost(reason, message): description = "WebGPU device lost (\(reason)): \(message)"
            case .replaced: description = "WebGPU device disconnected"
            }
            return MTLCommandBufferError(.deviceRemoved, userInfo: ["NSLocalizedDescription": description])
        }
    }

    private var callback: (@MainActor (Event) -> Void)?

    /// Returns nil for a device outside IsomerMetalWeb. For a device
    /// already lost or replaced, calls onLoss before this initializer returns.
    public init?(device: any MTLDevice, onLoss: @escaping @MainActor (Event) -> Void) {
        guard let backend = _isomerBackend(of: device) as? WebMetalBackend else { return nil }
        callback = onLoss
        backend.observe(self)
    }

    public func cancel() { callback = nil }

    fileprivate func deliver(_ event: Event) {
        let action = callback
        callback = nil
        action?(event)
    }
}

final class WebMetalBackend: MetalTextureUploadBatching {
    // The bridge encodes a whole stream at once. Bound its scratch space
    // even when one texture is much larger than a typical frame's uploads.
    let textureUploadBatchSize = 4 * 1024 * 1024

    private struct Observer {
        weak var observation: WebMetalDeviceObservation?
    }

    // The page delivers all commands and callbacks on its event loop.
    nonisolated(unsafe) private static var lastConnection: Int32 = 0
    nonisolated(unsafe) private static var lastToken: Int32 = 0
    let connection: Int32
    private var host: (any MetalWebHost)?
    private var observers: [Observer] = []
    private var terminal: WebMetalDeviceObservation.Event?
    var completions: [Int32: (MetalReadback) -> Void] = [:]

    init(host: any MetalWebHost) {
        self.host = host
        Self.lastConnection = Self.lastConnection == Int32.max ? 1 : Self.lastConnection + 1
        connection = Self.lastConnection
    }

    lazy var name: String = host?.metalAdapterName() ?? "WebGPU"

    @MainActor
    func observe(_ observation: WebMetalDeviceObservation) {
        if let terminal {
            observation.deliver(terminal)
            return
        }
        observers.removeAll { $0.observation == nil }
        observers.append(Observer(observation: observation))
    }

    func close(_ event: WebMetalDeviceObservation.Event) {
        guard terminal == nil else { return }
        terminal = event
        // Detach before invoking user code. A handler can submit more
        // work, release another observation or even connect a new host.
        let pending = completions
        completions = [:]
        let listeners = observers
        observers = []
        _isomerReleaseDefault(for: self)
        CADisplayRegistry.uninstall()
        IsomerSurfaceInput.uninstall()
        host = nil
        let result = MetalReadback(error: event.commandError)
        for token in pending.keys.sorted() { pending[token]?(result) }
        if !listeners.isEmpty {
            MainActor.assumeIsolated {
                for listener in listeners { listener.observation?.deliver(event) }
            }
        }
    }

    func perform(_ commands: [UInt8], completion: ((MetalReadback) -> Void)?) {
        if let terminal {
            completion?(MetalReadback(error: terminal.commandError))
            return
        }
        var token: Int32 = 0
        if let completion {
            repeat {
                Self.lastToken = Self.lastToken == Int32.max ? 1 : Self.lastToken + 1
                token = Self.lastToken
            } while completions[token] != nil
            completions[token] = completion
        }
        host?.metalPerform(commands: commands, token: token)
    }

    func drawableSize(surface: Int32) -> (width: Int, height: Int)? {
        guard let host else { return nil }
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
