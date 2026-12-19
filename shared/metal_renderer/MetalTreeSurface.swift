// A single event-driven MetalKit surface for the tree host, maps and benchmark apps.
// The view owns the frame. A tree walk borrows the pass only during onDraw.
import Metal
import MetalKit
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

package final class MetalRenderSurface {
    let pipelines: MetalDrawingPipelines
    let queue: any MTLCommandQueue
    var currentPass: MetalDrawingPass?
    var displayScale: Double = 1
    let deviceGeneration = 0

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

final class MetalTreeSurfaceView: MTKView {
    private let surface: MetalRenderSurface
    var onDraw: (() -> Void)?

    init(surface: MetalRenderSurface) {
        self.surface = surface
        super.init(frame: .zero, device: surface.pipelines.device)
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0.98, green: 0.98, blue: 0.98, alpha: 1)
        isPaused = true
        enableSetNeedsDisplay = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func requestDraw() {
        #if canImport(AppKit)
        needsDisplay = true
        #else
        setNeedsDisplay()
        #endif
    }

    override func draw(_ rect: CoreGraphics.CGRect) {
        guard let onDraw, bounds.width > 0, bounds.height > 0,
              let descriptor = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = surface.queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        let target = drawable.texture
        surface.displayScale = Double(target.width) / Double(bounds.width)
        surface.currentPass = MetalDrawingPass(
            pipelines: surface.pipelines, encoder: encoder,
            targetWidth: target.width, targetHeight: target.height)
        onDraw()
        surface.currentPass = nil
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}
