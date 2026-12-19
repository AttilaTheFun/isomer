// The binding supplies a drawable and its texture. A window may need to
// composite native overlays after submission and before swapping buffers.
package import Metal

package final class MetalFrameSurface: MetalRenderSurface {
    package var canDraw: Bool { true }
    package let pipelines: MetalDrawingPipelines
    private let queue: any MTLCommandQueue
    private let next: () -> (any MTLDrawable, any MTLTexture)?
    private let scale: (() -> Double)?
    private let swap: (() -> Void)?
    private var frame: (any MTLDrawable, any MTLCommandBuffer, any MTLRenderCommandEncoder)?
    package var displayScale: Double { scale?() ?? 1 }
    // Device loss requires recreating this surface and its renderer.
    package let deviceGeneration = 0

    package init?(device: any MTLDevice, scale: (() -> Double)? = nil, swap: (() -> Void)? = nil,
          next: @escaping () -> (any MTLDrawable, any MTLTexture)?) {
        guard let queue = device.makeCommandQueue(),
              let pipelines = MetalDrawingPipelines(device: device) else { return nil }
        self.pipelines = pipelines
        self.queue = queue
        self.scale = scale
        self.swap = swap
        self.next = next
    }

    package func openPass(width: Double, height: Double) -> MetalDrawingPass? {
        beginFrame(clear: MTLClearColor(red: 0.98, green: 0.98, blue: 0.98, alpha: 1))
    }

    package func beginFrame(clear: MTLClearColor) -> MetalDrawingPass? {
        precondition(frame == nil, "Unfinished Metal frame")
        guard let buffer = queue.makeCommandBuffer(),
              let (drawable, target) = next() else { return nil }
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

    package func finishDrawing() {
        if swap != nil { submit() }
    }

    package func endFrame() {
        submit()
        swap?()
    }

    private func submit() {
        guard let (drawable, buffer, encoder) = frame else { return }
        frame = nil
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    package func upload(width: Int, height: Int, rgba: [UInt8]) -> (any MTLTexture)? {
        pipelines.makeRGBA8Texture(width: width, height: height, rgba: rgba)
    }

    package func discard(_ texture: any MTLTexture) {}
}
