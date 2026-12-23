// A single event-driven MetalKit surface for the tree host, maps and benchmark apps.
// The view owns the frame. A tree walk borrows the pass only during onDraw.
import Metal
#if !ISOMER_MAP_DISTRIBUTION
package import IsomerMetalDrawing
#endif
import MetalKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class MetalKitSurface: MetalRenderSurface {
    var canDraw: Bool { currentPass != nil }
    let pipelines: MetalDrawingPipelines
    let queue: any MTLCommandQueue
    var currentPass: MetalDrawingPass?
    var displayScale: Double = 1
    // Replacing the device requires rebuilding the pipelines and advancing this generation.
    private(set) var deviceGeneration = 0

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let pipelines = MetalDrawingPipelines(device: device) else { return nil }
        self.queue = queue
        self.pipelines = pipelines
    }

    func openPass(width: Double, height: Double) -> MetalDrawingPass? { currentPass }
    func finishDrawing() {}
    func endFrame() {}

    func upload(width: Int, height: Int, rgba: [UInt8]) -> (any MTLTexture)? {
        pipelines.makeRGBA8Texture(width: width, height: height, rgba: rgba)
    }

    // Metal releases a texture with its last reference.
    func discard(_ texture: any MTLTexture) {}
}

final class MetalKitSurfaceView: MTKView {
    private let surface: MetalKitSurface
    private let filters = MetalFilterPool()
    var onDraw: (() -> Void)?
    #if !os(macOS)
    private var redrawPending = false
    #endif

    init(surface: MetalKitSurface) {
        self.surface = surface
        super.init(frame: .zero, device: surface.pipelines.device)
        #if !os(macOS)
        surface.displayScale = Double(traitCollection.displayScale)
        #endif
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0.98, green: 0.98, blue: 0.98, alpha: 1)
        isPaused = true
        enableSetNeedsDisplay = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func requestDraw() {
        #if os(macOS)
        needsDisplay = true
        #else
        // A draw can itself request another frame. Invalidating synchronously
        // during UIKit's first commit can keep that transaction drawing until
        // the launch watchdog fires. Let it commit before asking for more.
        guard !redrawPending else { return }
        redrawPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.redrawPending = false
            self.setNeedsDisplay()
        }
        #endif
    }

    override func draw(_ rect: CoreGraphics.CGRect) {
        #if os(macOS)
        // A SwiftUI sheet can leave the CAMetalLayer at scale zero even
        // with a full-size drawable. Keep it visible at the window scale.
        if let scale = window?.backingScaleFactor, scale > 0, layer?.contentsScale != scale {
            layer?.contentsScale = scale
        }
        #endif
        guard let onDraw, bounds.width > 0, bounds.height > 0,
              let descriptor = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = surface.queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        let target = drawable.texture
        surface.displayScale = Double(target.width) / Double(bounds.width)
        let pass = MetalDrawingPass(
            pipelines: surface.pipelines, encoder: encoder,
            targetWidth: target.width, targetHeight: target.height)
        pass.allowFilters(in: buffer, on: target, pool: filters)
        surface.currentPass = pass
        onDraw()
        surface.currentPass = nil
        pass.finishEncoding()
        buffer.present(drawable)
        buffer.commit()
        // First material on this surface. Change the next drawable, never
        // the one we have just submitted or the transaction drawing it.
        if pass.needsReadableTarget && framebufferOnly {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.framebufferOnly else { return }
                self.framebufferOnly = false
                self.requestDraw()
            }
        }
    }
}
