// MetalView on Apple platforms: an MTKView, drawn every frame, whose
// delegate hands the app's closure the same frame the web's MetalView does
// (device, command queue, drawable, render pass descriptor), so one view
// source draws with Apple's Metal here and Isomer's elsewhere.

import MetalKit
import SwiftUI

/// One frame of a MetalView: what an MTKView's delegate reads from the view.
public struct MetalViewFrame {
    public let device: any MTLDevice
    /// The view's queue (one per view).
    public let commandQueue: any MTLCommandQueue
    public let currentDrawable: any MTLDrawable
    /// The drawable's texture (the first color attachment).
    public let texture: any MTLTexture
    /// Clears the drawable to the view's clear color, and stores.
    public let currentRenderPassDescriptor: MTLRenderPassDescriptor
    /// In pixels.
    public let drawableSize: CGSize
}

public struct MetalView {
    private let device: (any MTLDevice)?
    private let colorPixelFormat: MTLPixelFormat
    private let clearColor: MTLClearColor
    private let maximumDisplayScale: CGFloat?
    private let draw: (MetalViewFrame) -> Void

    /// `draw` is called for every frame, as `MTKViewDelegate.draw(in:)` is.
    /// `maximumDisplayScale` bounds the drawable's pixels per point: with 2, a
    /// phone of 3 draws 4 pixels a point rather than 9, scaled up. Nil draws
    /// at the display's own scale.
    public init(
        device: (any MTLDevice)? = nil,
        colorPixelFormat: MTLPixelFormat = .bgra8Unorm,
        clearColor: MTLClearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1),
        maximumDisplayScale: CGFloat? = nil,
        draw: @escaping (MetalViewFrame) -> Void
    ) {
        self.device = device
        self.colorPixelFormat = colorPixelFormat
        self.clearColor = clearColor
        self.maximumDisplayScale = maximumDisplayScale.flatMap { $0 > 0 ? $0 : nil }
        self.draw = draw
    }

    public final class Coordinator: NSObject, MTKViewDelegate {
        var draw: (MetalViewFrame) -> Void
        private var queue: (any MTLCommandQueue)?

        init(draw: @escaping (MetalViewFrame) -> Void) {
            self.draw = draw
        }

        public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        public func draw(in view: MTKView) {
            guard let device = view.device, let drawable = view.currentDrawable,
                  let descriptor = view.currentRenderPassDescriptor else { return }
            if queue == nil { queue = device.makeCommandQueue() }
            guard let queue else { return }
            draw(MetalViewFrame(
                device: device, commandQueue: queue, currentDrawable: drawable, texture: drawable.texture,
                currentRenderPassDescriptor: descriptor, drawableSize: view.drawableSize))
        }
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(draw: draw)
    }

    private func makeMetalView(context: Context) -> MTKView {
        let view = ScaledMetalView(frame: .zero, device: device ?? MTLCreateSystemDefaultDevice())
        view.delegate = context.coordinator
        updateMetalView(view, context: context)
        return view
    }

    private func updateMetalView(_ view: MTKView, context: Context) {
        context.coordinator.draw = draw
        view.colorPixelFormat = colorPixelFormat
        view.clearColor = clearColor
        (view as? ScaledMetalView)?.maximumDisplayScale = maximumDisplayScale
    }
}

/// An MTKView whose drawable keeps to a maximum of pixels per point. Without
/// one it sizes its drawable itself, as any MTKView does.
final class ScaledMetalView: MTKView {
    var maximumDisplayScale: CGFloat? {
        didSet {
            guard maximumDisplayScale != oldValue else { return }
            autoResizeDrawable = maximumDisplayScale == nil
            sizeDrawable(to: maximumDisplayScale ?? .greatestFiniteMagnitude)
        }
    }

    private func sizeDrawable(to maximum: CGFloat) {
        #if canImport(AppKit) && !targetEnvironment(macCatalyst)
        let display = window?.backingScaleFactor
        #else
        let display = window?.screen.scale
        #endif
        guard let display, bounds.width > 0, bounds.height > 0 else { return }
        let scale = min(display, maximum)
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        if drawableSize != size { drawableSize = size }
    }

    private func sizeBoundedDrawable() {
        if let maximumDisplayScale { sizeDrawable(to: maximumDisplayScale) }
    }

    #if canImport(AppKit) && !targetEnvironment(macCatalyst)
    override func layout() {
        super.layout()
        sizeBoundedDrawable()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        sizeBoundedDrawable()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sizeBoundedDrawable()
    }
    #else
    override func layoutSubviews() {
        super.layoutSubviews()
        sizeBoundedDrawable()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        sizeBoundedDrawable()
    }
    #endif
}

#if canImport(AppKit) && !targetEnvironment(macCatalyst)
extension MetalView: NSViewRepresentable {
    public func makeNSView(context: Context) -> MTKView {
        makeMetalView(context: context)
    }

    public func updateNSView(_ view: MTKView, context: Context) {
        updateMetalView(view, context: context)
    }
}
#else
extension MetalView: UIViewRepresentable {
    public func makeUIView(context: Context) -> MTKView {
        makeMetalView(context: context)
    }

    public func updateUIView(_ view: MTKView, context: Context) {
        updateMetalView(view, context: context)
    }
}
#endif
