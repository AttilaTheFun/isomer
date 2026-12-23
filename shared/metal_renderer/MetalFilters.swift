// A surface owns one pool on one command queue. Return tracked textures
// only after encoding their last read. Later encoders on the same queue
// can reuse them without waiting for the GPU or reading pixels back.
package import Metal

#if canImport(MetalPerformanceShaders) && (os(iOS) || os(macOS))
import MetalPerformanceShaders

package final class MetalFilterPool {
    package init() {}
    private var idle: [any MTLTexture] = []
    private var pixels = 0
    private var filters: [Float: MPSImageGaussianBlur] = [:]

    fileprivate func take(_ width: Int, _ height: Int) -> (any MTLTexture)? {
        guard let i = idle.lastIndex(where: { $0.width == width && $0.height == height }) else { return nil }
        pixels -= width * height
        return idle.remove(at: i)
    }

    fileprivate func put(_ texture: any MTLTexture) {
        // Keep at most two 4K surfaces, and bound the count if rows are tiny.
        let limit = 2 * 3840 * 2160
        let area = texture.width * texture.height
        guard area <= limit else { return }
        while idle.count >= 8 || pixels + area > limit {
            let dropped = idle.removeFirst()
            pixels -= dropped.width * dropped.height
        }
        idle.append(texture)
        pixels += area
    }

    fileprivate func filter(device: any MTLDevice, sigma: Float, edge: MPSImageEdgeMode) -> MPSImageGaussianBlur {
        // Foreground uses transparent edges. Backdrops extend their edges.
        let key = edge == .zero ? -sigma : sigma
        if let existing = filters[key] { return existing }
        if filters.count >= 16 { filters.removeAll(keepingCapacity: true) }
        let filter = MPSImageGaussianBlur(device: device, sigma: sigma)
        filter.edgeMode = edge
        filters[key] = filter
        return filter
    }
}

extension MetalDrawingPass {
    package func allowFilters(in buffer: any MTLCommandBuffer, on texture: any MTLTexture,
                              pool: MetalFilterPool? = nil) {
        commands = buffer
        target = texture
        filters = pool ?? MetalFilterPool()
    }

    package func recycle(_ texture: any MTLTexture) { filters?.put(texture) }

    private func start(_ texture: any MTLTexture, clearing: Bool) -> (any MTLRenderCommandEncoder)? {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = texture
        descriptor.colorAttachments[0].loadAction = clearing ? .clear : .load
        descriptor.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        descriptor.colorAttachments[0].storeAction = .store
        return commands?.makeRenderCommandEncoder(descriptor: descriptor)
    }

    private func resume() {
        guard let target else { return }
        encoder = start(target, clearing: false)
        if let scissor { encoder?.setScissorRect(scissor) }
    }

    private func scratch(width: Int, height: Int) -> (any MTLTexture)? {
        guard width > 0, height > 0, width <= targetWidth, height <= targetHeight,
              MPSSupportsMTLDevice(pipelines.device) else { return nil }
        if let saved = filters?.take(width, height) { return saved }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        return pipelines.device.makeTexture(descriptor: descriptor)
    }

    // End and resume on the same command buffer. Ordering is implicit, so a
    // filter neither reads back pixels nor waits for a frame on the CPU.
    package func beginLayer(width: Int, height: Int) -> MetalDrawingPass? {
        guard let commands, target != nil, let source = scratch(width: width, height: height) else { return nil }
        finishEncoding()
        guard let next = start(source, clearing: true) else { resume(); return nil }
        let layer = MetalDrawingPass(pipelines: pipelines, encoder: next, targetWidth: width, targetHeight: height)
        layer.allowFilters(in: commands, on: source, pool: filters)
        return layer
    }

    package func endLayer(_ layer: MetalDrawingPass, sigma: Float) -> (any MTLTexture)? {
        layer.finishEncoding()
        defer { resume() }
        guard let source = layer.target else { return nil }
        return filtered(source, sigma: sigma, edge: .zero) ?? source
    }

    package func backdrop(x: Int, y: Int, width: Int, height: Int, sigma: Float) -> (any MTLTexture)? {
        guard let commands, let target else { return nil }
        if target.isFramebufferOnly {
            needsReadableTarget = true
            return nil
        }
        guard x >= 0, y >= 0, width <= target.width - x, height <= target.height - y,
              let source = scratch(width: width, height: height) else { return nil }
        finishEncoding()
        defer { resume() }
        guard let copy = commands.makeBlitCommandEncoder() else { return nil }
        copy.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOriginMake(x, y, 0),
                  sourceSize: MTLSizeMake(width, height, 1), to: source, destinationSlice: 0,
                  destinationLevel: 0, destinationOrigin: MTLOriginMake(0, 0, 0))
        copy.endEncoding()
        return filtered(source, sigma: sigma, edge: .clamp)
    }

    private func filtered(_ source: any MTLTexture, sigma: Float, edge: MPSImageEdgeMode) -> (any MTLTexture)? {
        guard let commands, sigma.isFinite, sigma > 0,
              let result = scratch(width: source.width, height: source.height) else { return nil }
        guard let filter = filters?.filter(device: pipelines.device, sigma: sigma, edge: edge) else { return nil }
        filter.encode(commandBuffer: commands, sourceTexture: source, destinationTexture: result)
        recycle(source)
        return result
    }
}
#else
package final class MetalFilterPool {
    package init() {}
}

extension MetalDrawingPass {
    package func allowFilters(in buffer: any MTLCommandBuffer, on texture: any MTLTexture,
                              pool: MetalFilterPool? = nil) {}
    package func recycle(_ texture: any MTLTexture) {}
    package func beginLayer(width: Int, height: Int) -> MetalDrawingPass? { nil }
    package func endLayer(_ layer: MetalDrawingPass, sigma: Float) -> (any MTLTexture)? { nil }
    package func backdrop(x: Int, y: Int, width: Int, height: Int, sigma: Float) -> (any MTLTexture)? { nil }
}
#endif
