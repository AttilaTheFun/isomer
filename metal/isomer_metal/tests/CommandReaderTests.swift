import IsomerMetal
import Testing

/// Every command written by MetalCommandWriter reads back as it was written.
@Suite struct CommandReaderTests {
    static let commands: [MetalCommand] = [
        .createBuffer(id: 1, length: 256, storageMode: 0),
        .writeBuffer(id: 1, offset: 16, bytes: [1, 2, 3]),
        .createTexture(id: 2, type: 2, pixelFormat: 70, width: 64, height: 32, depth: 1, arrayLength: 1,
                       mipmapLevels: 1, sampleCount: 1, usage: 5),
        .writeTexture(id: 2, level: 0, slice: 0, x: 0, y: 0, z: 0, width: 2, height: 1, depth: 1,
                      bytesPerRow: 8, bytesPerImage: 8, bytes: [9, 8, 7, 6, 5, 4, 3, 2]),
        .createSampler(id: 3, minFilter: 1, magFilter: 1, mipFilter: 0, sAddress: 0, tAddress: 2, rAddress: 0,
                       compare: -1, maxAnisotropy: 1, lodMinClamp: 0, lodMaxClamp: 32, normalizedCoordinates: true),
        .createShader(id: 4, source: "#version 310 es\nvoid main() {}\n", reflectionJSON: #"{"stage":"vertex"}"#),
        .createRenderPipeline(id: 5, descriptorJSON: #"{"vertex":4}"#),
        .createComputePipeline(id: 6, shader: 4, threadgroupWidth: 8, threadgroupHeight: 8, threadgroupDepth: 1),
        .createTextureView(id: 7, source: 2, pixelFormat: 70, textureType: 2, firstLevel: 0, levelCount: 1,
                           firstSlice: 0, sliceCount: 1),
        .writeArena(bytes: [0, 0, 128, 63]),
        .beginRenderPass(
            colors: [MetalColorAttachmentCommand(
                texture: 2, level: 0, slice: 0, depthPlane: 0, load: 2, store: 1, clear: (0.25, 0.5, 0.75, 1),
                resolveTexture: -1, resolveLevel: 0, resolveSlice: 0)],
            depth: MetalDepthStencilAttachmentCommand(texture: -1, level: 0, slice: 0, load: 0, store: 0, clear: 1),
            stencil: MetalDepthStencilAttachmentCommand(texture: -1, level: 0, slice: 0, load: 0, store: 0, clear: 0),
            width: 64, height: 32),
        .setRenderPipeline(id: 5),
        .setBuffer(stage: 0, index: 1, buffer: -2, offset: 0),
        .setTexture(stage: 1, index: 0, texture: 2),
        .setSampler(stage: 1, index: 0, sampler: 3),
        .setViewport(x: 0, y: 0, width: 64, height: 32, znear: 0, zfar: 1),
        .setScissor(x: 1, y: 2, width: 3, height: 4),
        .setCullMode(1),
        .setFrontFacing(0),
        .setDepthStencil(MetalDepthStencilCommand(
            depthCompare: 1, depthWrite: true,
            front: .init(compare: 7, stencilFailure: 0, depthFailure: 0, pass: 0, readMask: 0xFF, writeMask: 0xFF),
            back: .init(compare: 7, stencilFailure: 0, depthFailure: 0, pass: 2, readMask: 0xFFFF_FFFF, writeMask: 0))),
        .setBlendColor(red: 1, green: 0, blue: 0, alpha: 1),
        .setStencilReference(front: 1, back: 2),
        .draw(primitive: 3, vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0),
        .drawIndexed(primitive: 3, indexCount: 6, indexType: 0, indexBuffer: 1, indexOffset: 0, instanceCount: 1,
                     baseVertex: 0, baseInstance: 0),
        .setDepthBias(bias: 0.5, slopeScale: 1, clamp: 0),
        .setTriangleFillMode(1),
        .endEncoding,
        .beginComputePass,
        .setComputePipeline(id: 6),
        .dispatch(threadgroups: (4, 1, 1), threadsPerThreadgroup: (64, 1, 1), grid: (256, 1, 1)),
        .endEncoding,
        .beginBlitPass,
        .copyBufferToBuffer(source: 1, sourceOffset: 0, destination: 8, destinationOffset: 4, size: 16),
        .copyBufferToTexture(buffer: 1, offset: 0, bytesPerRow: 256, bytesPerImage: 0, width: 64, height: 1, depth: 1,
                             texture: 2, slice: 0, level: 0, x: 0, y: 0, z: 0),
        .copyTextureToBuffer(texture: 2, slice: 0, level: 0, x: 0, y: 0, z: 0, width: 64, height: 32, depth: 1,
                             buffer: 1, offset: 0, bytesPerRow: 256, bytesPerImage: 8192),
        .copyTextureToTexture(source: 2, sourceSlice: 0, sourceLevel: 0, x: 0, y: 0, z: 0, width: 8, height: 8,
                              depth: 1, destination: 7, destinationSlice: 0, destinationLevel: 0,
                              destinationX: 1, destinationY: 1, destinationZ: 0),
        .fillBuffer(buffer: 1, offset: 0, length: 64, value: 255),
        .generateMipmaps(texture: 2),
        .endEncoding,
        .readBuffer(id: 1),
        .readTexture(id: 2, slice: 0, level: 0),
        .acquireDrawable(surface: 1, texture: 9, pixelFormat: 80),
        .present(surface: 1, texture: 9),
        .destroy(id: 7),
    ]

    @Test func everyCommandRoundTrips() throws {
        var writer = MetalCommandWriter()
        for command in Self.commands { writer.write(command) }
        var reader = MetalCommandReader(writer.bytes)
        let read = try reader.readAll()
        #expect(read.count == Self.commands.count)
        for (written, back) in zip(Self.commands, read) {
            #expect(written == back, "\(written)")
        }
    }

    @Test func truncatedStreamsThrow() {
        var writer = MetalCommandWriter()
        writer.write(.createShader(id: 4, source: "void main() {}", reflectionJSON: "{}"))
        for length in 1..<writer.bytes.count {
            var reader = MetalCommandReader(Array(writer.bytes[..<length]))
            #expect(throws: MetalCommandError.self) { _ = try reader.readAll() }
        }
    }

    @Test func unknownOpcodesThrow() {
        var reader = MetalCommandReader([0xFF, 0xFF, 0, 0])
        #expect(throws: MetalCommandError.self) { _ = try reader.next() }
    }
}
