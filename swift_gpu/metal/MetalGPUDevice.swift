// Transitional SwiftGPU adapter. The shared drawing code takes only Metal types.
import Metal
package import IsomerMetalDrawing

final class MetalTexture: GPUTexture {
    let native: any MTLTexture

    init(id: Int, native: any MTLTexture) {
        self.native = native
        super.init(id: id, width: native.width, height: native.height)
    }
}

public final class MetalGPUDevice: GPUDevice {
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let pipelines: MetalDrawingPipelines
    private let emptyTexture: any MTLTexture
    var nextTextureID = 1
    /// The frame `beginFrame` opened.
    private var frameCommandBuffer: (any MTLCommandBuffer)?
    private var frameEncoder: (any MTLRenderCommandEncoder)?

    public init?() {
        guard let metalDevice = MTLCreateSystemDefaultDevice(),
              let commandQueue = metalDevice.makeCommandQueue(),
              let drawing = MetalDrawingPipelines(device: metalDevice),
              let empty = drawing.makeRGBA8Texture(width: 1, height: 1, rgba: [0, 0, 0, 0]) else {
            return nil
        }
        emptyTexture = empty
        pipelines = drawing
        device = metalDevice
        queue = commandQueue
    }

    // MARK: - GPUDevice

    public func makeTexture(width: Int, height: Int, rgba: [UInt8]) -> GPUTexture {
        // The legacy device protocol requires a texture even for an empty raster.
        let native = pipelines.makeRGBA8Texture(width: width, height: height, rgba: rgba) ?? emptyTexture
        nextTextureID += 1
        return MetalTexture(id: nextTextureID, native: native)
    }

    /// A texture this device's pipelines can draw, over a Metal texture
    /// made elsewhere on the same device (a view's offscreen frame).
    public func makeTexture(wrapping texture: any MTLTexture) -> GPUTexture {
        nextTextureID += 1
        return MetalTexture(id: nextTextureID, native: texture)
    }

    public func destroyTexture(_ texture: GPUTexture) {
        // MTLTextures free with their last reference; dropping the handle
        // is enough.
    }

    // MARK: - Frames

    /// Open a frame drawing into `texture`, cleared to `clear`; draw into
    /// the returned pass until `endFrame` (for renderers whose draw calls
    /// arrive across a call tree rather than in one closure).
    public func beginFrame(texture: any MTLTexture, clear: GPUColor) -> GPURenderPass? {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = texture
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColor(
            red: clear.red, green: clear.green, blue: clear.blue, alpha: clear.alpha)
        return beginFrame(renderPassDescriptor: descriptor)
    }

    /// Open a frame on a render pass descriptor (its first color
    /// attachment is the target).
    public func beginFrame(renderPassDescriptor: MTLRenderPassDescriptor) -> GPURenderPass? {
        guard let target = renderPassDescriptor.colorAttachments[0].texture,
              let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
            return nil
        }
        frameCommandBuffer = commandBuffer
        frameEncoder = encoder
        return MetalDrawingPass(pipelines: pipelines, encoder: encoder, targetWidth: target.width, targetHeight: target.height)
    }

    /// Close the frame `beginFrame` opened and commit it, presenting
    /// `drawable` when there is one.
    public func endFrame(present drawable: (any MTLDrawable)? = nil) {
        guard let commandBuffer = frameCommandBuffer, let encoder = frameEncoder else { return }
        encoder.endEncoding()
        if let drawable {
            commandBuffer.present(drawable)
        }
        commandBuffer.commit()
        frameCommandBuffer = nil
        frameEncoder = nil
    }

    /// Encode one frame into a drawable's render pass and present it.
    func render(
        drawable: any MTLDrawable,
        renderPassDescriptor: MTLRenderPassDescriptor,
        _ body: (GPURenderPass) -> Void
    ) {
        guard let pass = beginFrame(renderPassDescriptor: renderPassDescriptor) else { return }
        body(pass)
        endFrame(present: drawable)
    }
}

extension MetalDrawingPass: GPURenderPass {
    package func drawTextured(vertices: [Float], texture: GPUTexture) {
        guard let texture = texture as? MetalTexture else { return }
        drawTextured(vertices: vertices, texture: texture.native)
    }
}
