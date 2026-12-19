// Offscreen render-to-bytes for SwiftGPU's Metal device: one frame drawn
// into a texture and read back, for tests and snapshots. Portable Metal, so
// the same on Apple's Metal and on Isomer's where a read waits for the GPU
// (the OpenGL ES backend; not the browser's, whose reads come back later).

import Metal

extension MetalGPUDevice {
    /// Render one frame into an offscreen target and read it back as
    /// tightly packed RGBA bytes (top-left origin).
    public func renderOffscreen(
        width: Int,
        height: Int,
        clear: GPUColor,
        _ body: (GPURenderPass) -> Void
    ) -> [UInt8] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .shared
        let target = device.makeTexture(descriptor: descriptor)!

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(
            red: clear.red, green: clear.green, blue: clear.blue, alpha: clear.alpha)

        let commandBuffer = queue.makeCommandBuffer()!
        let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)!
        body(MetalDrawingPass(pipelines: pipelines, encoder: encoder, targetWidth: width, targetHeight: height))
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        var bgra = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(
            &bgra,
            bytesPerRow: width * 4,
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )
        // BGRA -> RGBA so callers see the API's canonical byte order.
        for i in stride(from: 0, to: bgra.count, by: 4) {
            bgra.swapAt(i, i + 2)
        }
        return bgra
    }
}
