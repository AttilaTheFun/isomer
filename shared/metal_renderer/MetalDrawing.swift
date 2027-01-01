// Drawing shared by UI and map surfaces. The caller owns the command buffer,
// opens the encoder and decides when to present. All resources use its device.
package import Metal
#if !ISOMER_MAP_DISTRIBUTION
import IsomerRectangleGeometry
#endif

package final class MetalDrawingPipelines {
    package let device: any MTLDevice
    let texturedPipeline: any MTLRenderPipelineState
    #if os(iOS) || os(macOS)
    let coveragePipeline: any MTLRenderPipelineState
    #endif
    let colorPipeline: any MTLRenderPipelineState
    let rectPipeline: any MTLRenderPipelineState
    let sampler: any MTLSamplerState
    #if os(Android)
    let pixelSampler: any MTLSamplerState
    #endif

    package init?(device metalDevice: any MTLDevice) {
        var source = metalDrawingShaders
        #if os(iOS) || os(macOS)
        source += """

        fragment float4 coverage_fs(TexVSOut in [[stage_in]], texture2d<float> mask [[texture(0)]],
                                     sampler s [[sampler(0)]], constant float4 &ink [[buffer(0)]]) {
            return ink * mask.sample(s, in.uv).a;
        }
        """
        #endif
        guard let library = try? metalDevice.makeLibrary(source: source, options: nil) else {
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
        #if os(iOS) || os(macOS)
        textured.fragmentFunction = library.makeFunction(name: "coverage_fs")
        guard let coverage = try? metalDevice.makeRenderPipelineState(descriptor: textured) else { return nil }
        coveragePipeline = coverage
        #endif
        colorPipeline = colorState
        rectPipeline = rectState
        sampler = samplerState
        #if os(Android)
        // In a 1:1 texture copy, UV interpolation can introduce a faint
        // fringe on Adreno even when the vertices are pixel aligned.
        samplerDescriptor.minFilter = .nearest
        samplerDescriptor.magFilter = .nearest
        guard let exact = metalDevice.makeSamplerState(descriptor: samplerDescriptor) else { return nil }
        pixelSampler = exact
        #endif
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
    let pipelines: MetalDrawingPipelines
    var encoder: (any MTLRenderCommandEncoder)?
    let targetWidth: Int
    let targetHeight: Int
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

    var commands: (any MTLCommandBuffer)?
    var target: (any MTLTexture)?
    var scissor: MTLScissorRect?
    var filters: MetalFilterPool?
    package internal(set) var needsReadableTarget = false


    package func setTransform(_ matrix: [Double]) {
        transform = matrix.map { Float($0) }
    }

    package func drawTextured(vertices: [Float], texture: any MTLTexture) {
        drawTextured(vertices: vertices, texture: texture, pixelAligned: false)
    }

    package func drawTextured(vertices: [Float], texture: any MTLTexture, pixelAligned: Bool) {
        guard vertices.count >= 12 else { return }
        encoder?.setRenderPipelineState(pipelines.texturedPipeline)
        setVertexData(vertices)
        #if os(Android)
        encoder?.setFragmentSamplerState(pixelAligned ? pipelines.pixelSampler : pipelines.sampler, index: 0)
        #else
        encoder?.setFragmentSamplerState(pipelines.sampler, index: 0)
        #endif
        encoder?.setFragmentTexture(texture, index: 0)
        encoder?.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count / 4)
    }

    #if os(iOS) || os(macOS)
    /// Keep mask coverage separate from ink until the destination blend.
    /// Pre-tinting an 8-bit alpha mask rounds both RGB and alpha too early.
    package func drawCoverage(vertices: [Float], mask: any MTLTexture, ink: SIMD4<Float>) {
        guard vertices.count >= 12, let encoder else { return }
        encoder.setRenderPipelineState(pipelines.coveragePipeline)
        setVertexData(vertices)
        encoder.setFragmentSamplerState(pipelines.sampler, index: 0)
        encoder.setFragmentTexture(mask, index: 0)
        var color = ink
        encoder.setFragmentBytes(&color, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count / 4)
    }
    #endif

    package func drawColor(vertices: [Float]) {
        guard vertices.count >= 18 else { return }
        encoder?.setRenderPipelineState(pipelines.colorPipeline)
        setVertexData(vertices)
        encoder?.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count / 6)
    }

    package func drawRects(instances: [Float], clipped: ((SIMD4<Float>) -> [Float]?)? = nil) {
        let vertices = expandRectInstances(instances, clipped: clipped)
        guard !vertices.isEmpty else { return }
        encoder?.setRenderPipelineState(pipelines.rectPipeline)
        setVertexData(vertices)
        encoder?.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count / 12)
    }

    package func setScissor(x: Int, y: Int, width: Int, height: Int) {
        // Metal validates the scissor against the attachment bounds.
        let clampedX = max(0, min(x, targetWidth))
        let clampedY = max(0, min(y, targetHeight))
        let clampedW = max(0, min(x + width, targetWidth) - clampedX)
        let clampedH = max(0, min(y + height, targetHeight) - clampedY)
        let region = MTLScissorRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
        scissor = region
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
