// One canvas, one drawable at a time. The browser connects its Metal executor
// before creating either the full-page renderer or a DOM map surface.
import IsomerMetalWeb
import Metal
import QuartzCore

final class WebCanvasSurface: MetalRenderSurface {
    var canDraw: Bool { true }
    let pipelines: MetalDrawingPipelines
    private let queue: any MTLCommandQueue
    private let layer: CAMetalLayer
    private var frame: (any CAMetalDrawable, any MTLCommandBuffer, any MTLRenderCommandEncoder)?
    private let scale: () -> Double
    var displayScale: Double { scale() }
    let deviceGeneration = 0

    init?(surface: Int32 = 1, scale: @escaping () -> Double = { 1 }) {
        self.scale = scale
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let pipelines = MetalDrawingPipelines(device: device) else { return nil }
        self.pipelines = pipelines
        self.queue = queue
        layer = CAMetalLayer(surface: surface)
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
    }

    func openPass(width: Double, height: Double) -> MetalDrawingPass? {
        beginFrame(clear: MTLClearColor(red: 0.98, green: 0.98, blue: 0.98, alpha: 1))
    }

    func beginFrame(clear: MTLClearColor) -> MetalDrawingPass? {
        precondition(frame == nil, "Unfinished canvas frame")
        guard let buffer = queue.makeCommandBuffer(),
              let drawable = layer.nextDrawable() else { return nil }
        let target = drawable.texture
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = clear
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return nil }
        frame = (drawable, buffer, encoder)
        return MetalDrawingPass(pipelines: pipelines, encoder: encoder,
                                targetWidth: target.width, targetHeight: target.height)
    }

    func finishDrawing() {}

    func endFrame() {
        guard let (drawable, buffer, encoder) = frame else { return }
        frame = nil
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    func upload(width: Int, height: Int, rgba: [UInt8]) -> (any MTLTexture)? {
        pipelines.makeRGBA8Texture(width: width, height: height, rgba: rgba)
    }

    func discard(_ texture: any MTLTexture) {}
}
