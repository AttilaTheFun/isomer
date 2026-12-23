// Drawing shared by UI and map surfaces. The caller owns the command buffer,
// opens the encoder and decides when to present. All resources use its device.
package import Metal
#if canImport(MetalPerformanceShaders) && (os(iOS) || os(macOS))
import MetalPerformanceShaders
#endif
#if !ISOMER_MAP_DISTRIBUTION
import IsomerRectangleGeometry
#endif

package final class MetalDrawingPipelines {
    package let device: any MTLDevice
    let texturedPipeline: any MTLRenderPipelineState
    let colorPipeline: any MTLRenderPipelineState
    let rectPipeline: any MTLRenderPipelineState
    let sampler: any MTLSamplerState

    package init?(device metalDevice: any MTLDevice) {
        guard let library = try? metalDevice.makeLibrary(source: metalDrawingShaders, options: nil) else {
            return nil
        }
        device = metalDevice

        // Premultiplied-alpha blending: opaque content (alpha 1) is
        // unaffected; rasterized text/shadow textures composite correctly.
        let textured = MTLRenderPipelineDescriptor()
        textured.vertexFunction = library.makeFunction(name: "tex_vs")
        textured.fragmentFunction = library.makeFunction(name: "tex_fs")
        textured.colorAttachments[0].pixelFormat = .bgra8Unorm
        textured.colorAttachments[0].isBlendingEnabled = true
        textured.colorAttachments[0].sourceRGBBlendFactor = .one
        textured.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        textured.colorAttachments[0].sourceAlphaBlendFactor = .one
        textured.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        let color = MTLRenderPipelineDescriptor()
        color.vertexFunction = library.makeFunction(name: "color_vs")
        color.fragmentFunction = library.makeFunction(name: "color_fs")
        color.colorAttachments[0].pixelFormat = .bgra8Unorm
        color.colorAttachments[0].isBlendingEnabled = true
        color.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        color.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.colorAttachments[0].sourceAlphaBlendFactor = .one
        color.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge

        let rect = MTLRenderPipelineDescriptor()
        rect.vertexFunction = library.makeFunction(name: "rect_vs")
        rect.fragmentFunction = library.makeFunction(name: "rect_fs")
        rect.colorAttachments[0].pixelFormat = .bgra8Unorm
        rect.colorAttachments[0].isBlendingEnabled = true
        rect.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        rect.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        rect.colorAttachments[0].sourceAlphaBlendFactor = .one
        rect.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        guard let texturedState = try? metalDevice.makeRenderPipelineState(descriptor: textured),
              let colorState = try? metalDevice.makeRenderPipelineState(descriptor: color),
              let rectState = try? metalDevice.makeRenderPipelineState(descriptor: rect),
              let samplerState = metalDevice.makeSamplerState(descriptor: samplerDescriptor) else {
            return nil
        }
        texturedPipeline = texturedState
        colorPipeline = colorState
        rectPipeline = rectState
        sampler = samplerState
    }

    package func makeRGBA8Texture(width: Int, height: Int, rgba: [UInt8]) -> (any MTLTexture)? {
        guard width > 0, height > 0, width <= Int.max / 4,
              height <= rgba.count / (width * 4) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        guard let native = device.makeTexture(descriptor: descriptor) else { return nil }
        rgba.withUnsafeBytes { bytes in
            native.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: bytes.baseAddress!,
                bytesPerRow: width * 4
            )
        }
        return native
    }
}

package final class MetalDrawingPass {
    private let pipelines: MetalDrawingPipelines
    private var encoder: (any MTLRenderCommandEncoder)?
    private let targetWidth: Int
    private let targetHeight: Int
    private var transform: [Float] = [
        1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1,
    ]

    package init(pipelines: MetalDrawingPipelines, encoder: any MTLRenderCommandEncoder, targetWidth: Int, targetHeight: Int) {
        self.pipelines = pipelines
        self.encoder = encoder
        self.targetWidth = targetWidth
        self.targetHeight = targetHeight
    }

    // Tree drawing owns the pass until finishEncoding. A map or other client
    // lending an encoder does not opt in and keeps full control of it.
    package func finishEncoding() { encoder?.endEncoding(); encoder = nil }

    #if canImport(MetalPerformanceShaders) && (os(iOS) || os(macOS))
    private var commands: (any MTLCommandBuffer)?
    private var target: (any MTLTexture)?
    private var scissor: MTLScissorRect?
    package func allowFilters(in buffer: any MTLCommandBuffer, on texture: any MTLTexture) {
        commands = buffer
        target = texture
    }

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
        layer.allowFilters(in: commands, on: source)
        return layer
    }

    package func endLayer(_ layer: MetalDrawingPass, sigma: Float) -> (any MTLTexture)? {
        layer.finishEncoding()
        defer { resume() }
        guard let source = layer.target else { return nil }
        return filtered(source, sigma: sigma, edge: .zero) ?? source
    }

    package func backdrop(x: Int, y: Int, width: Int, height: Int, sigma: Float) -> (any MTLTexture)? {
        guard let commands, let target, !target.isFramebufferOnly,
              x >= 0, y >= 0, width <= target.width - x, height <= target.height - y,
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
        let filter = MPSImageGaussianBlur(device: pipelines.device, sigma: sigma)
        filter.edgeMode = edge
        filter.encode(commandBuffer: commands, sourceTexture: source, destinationTexture: result)
        return result
    }
    #endif

    package func setTransform(_ matrix: [Double]) {
        transform = matrix.map { Float($0) }
    }

    package func drawTextured(vertices: [Float], texture: any MTLTexture) {
        guard vertices.count >= 12 else { return }
        encoder?.setRenderPipelineState(pipelines.texturedPipeline)
        setVertexData(vertices)
        encoder?.setFragmentSamplerState(pipelines.sampler, index: 0)
        encoder?.setFragmentTexture(texture, index: 0)
        encoder?.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count / 4)
    }

    package func drawColor(vertices: [Float]) {
        guard vertices.count >= 18 else { return }
        encoder?.setRenderPipelineState(pipelines.colorPipeline)
        setVertexData(vertices)
        encoder?.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count / 6)
    }

    package func drawRects(instances: [Float]) {
        let vertices = expandRectInstances(instances)
        guard !vertices.isEmpty else { return }
        encoder?.setRenderPipelineState(pipelines.rectPipeline)
        setVertexData(vertices)
        encoder?.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count / 12)
    }

    package func setScissor(x: Int, y: Int, width: Int, height: Int) {
        // Metal validates the scissor against the attachment bounds.
        let clampedX = max(0, min(x, targetWidth))
        let clampedY = max(0, min(y, targetHeight))
        let clampedW = max(0, min(width, targetWidth - clampedX))
        let clampedH = max(0, min(height, targetHeight - clampedY))
        let region = MTLScissorRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
        #if canImport(MetalPerformanceShaders) && (os(iOS) || os(macOS))
        scissor = region
        #endif
        encoder?.setScissorRect(region)
    }

    package func clearScissor() {
        setScissor(x: 0, y: 0, width: targetWidth, height: targetHeight)
    }

    private func setVertexData(_ vertices: [Float]) {
        let byteCount = vertices.count * MemoryLayout<Float>.size
        if byteCount <= 4096 {
            // Small batches fit setVertexBytes' 4 KB cap.
            vertices.withUnsafeBytes { bytes in
                encoder?.setVertexBytes(bytes.baseAddress!, length: byteCount, index: 0)
            }
        } else if let buffer = pipelines.device.makeBuffer(bytes: vertices, length: byteCount) {
            encoder?.setVertexBuffer(buffer, offset: 0, index: 0)
        }
        transform.withUnsafeBytes { bytes in
            encoder?.setVertexBytes(bytes.baseAddress!, length: bytes.count, index: 1)
        }
    }
}

// The binding owns presentation. MetalKit lends an already open pass,
// while canvas and window hosts acquire their drawable on demand.
package protocol MetalRenderSurface: AnyObject {
    var pipelines: MetalDrawingPipelines { get }
    var canDraw: Bool { get }
    var deviceGeneration: Int { get }
    var displayScale: Double { get }
    func openPass(width: Double, height: Double) -> MetalDrawingPass?
    func finishDrawing()
    func endFrame()
    func upload(width: Int, height: Int, rgba: [UInt8]) -> (any MTLTexture)?
    func discard(_ texture: any MTLTexture)
}
