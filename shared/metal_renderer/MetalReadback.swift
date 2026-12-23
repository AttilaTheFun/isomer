package import IsomerMetalDrawing
// Apple Metal, synchronous GLES and Direct3D 11. WebGPU readback is asynchronous.
import Metal

extension MetalDrawingPipelines {
    func renderOffscreen(
        width: Int, height: Int, clear: MTLClearColor, _ body: (MetalDrawingPass) -> Void
    ) -> [UInt8] {
        guard let queue = device.makeCommandQueue() else { return [] }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget]
        #if os(macOS)
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        #else
        descriptor.storageMode = .shared
        #endif
        guard let target = device.makeTexture(descriptor: descriptor) else { return [] }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = clear

        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return [] }
        let drawing = MetalDrawingPass(pipelines: self, encoder: encoder, targetWidth: width, targetHeight: height)
        #if canImport(MetalPerformanceShaders) && (os(iOS) || os(macOS))
        drawing.allowFilters(in: commandBuffer, on: target)
        #endif
        body(drawing)
        drawing.finishEncoding()
        #if os(macOS)
        if target.storageMode == .managed {
            guard let blit = commandBuffer.makeBlitCommandEncoder() else { return [] }
            blit.synchronize(resource: target)
            blit.endEncoding()
        }
        #endif
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else { return [] }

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
