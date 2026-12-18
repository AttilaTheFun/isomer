// What Isomer's Metal device says it can do, per backend: the GPU families
// it claims, its sample counts, limits and tiers. WebGPU's are its default
// limits; OpenGL ES 3.1's come from the GPU's (here, the least the
// specification allows, and a desktop-class GPU's). Backends of the test's
// own stand for the GPUs, so it runs in CI's container
// (docs/parity/Metal.md, "Capabilities").

import IsomerMetal
import Metal
import Testing

/// Performs nothing; answers with the capabilities it is given.
final class CapabilitiesBackend: MetalBackend {
    let capabilities: MetalCapabilities
    let shaderLanguage: ShaderLanguage

    init(_ capabilities: MetalCapabilities, shaderLanguage: ShaderLanguage) {
        self.capabilities = capabilities
        self.shaderLanguage = shaderLanguage
    }

    var name: String { "capabilities" }
    var performsAtOnce: Bool { true }
    func perform(_ commands: [UInt8], completion: ((MetalReadback) -> Void)?) { completion?(MetalReadback()) }
    func drawableSize(surface: Int32) -> (width: Int, height: Int)? { nil }
}

/// A backend that leaves its capabilities to the protocol's default, as the
/// web's does.
final class DefaultCapabilitiesBackend: MetalBackend {
    var name: String { "WebGPU" }
    func perform(_ commands: [UInt8], completion: ((MetalReadback) -> Void)?) { completion?(MetalReadback()) }
    func drawableSize(surface: Int32) -> (width: Int, height: Int)? { nil }
}

/// OpenGL ES 3.1's minimums: no multisampled textures, 128 MB storage
/// blocks, 16 KB of shared memory, work groups of 128 by 128 by 64 and 128
/// invocations, offsets of 256 bytes, and no storage blocks in vertex or
/// fragment shaders.
private let leastGLES = MetalCapabilities.openGLES31(
    maxColorTextureSamples: 1, maxDepthTextureSamples: 1, maxShaderStorageBlockSize: 1 << 27,
    maxComputeSharedMemorySize: 16 << 10, maxComputeWorkGroupSize: (128, 128, 64),
    maxComputeWorkGroupInvocations: 128, shaderStorageBufferOffsetAlignment: 256,
    maxVertexShaderStorageBlocks: 0, maxFragmentShaderStorageBlocks: 0)

/// A desktop-class GPU's (Mesa's, say): 8 samples, 16 storage blocks a
/// stage, 32 KB of shared memory, 1024 invocations.
private let roomyGLES = MetalCapabilities.openGLES31(
    maxColorTextureSamples: 8, maxDepthTextureSamples: 8, maxShaderStorageBlockSize: 1 << 30,
    maxComputeSharedMemorySize: 32 << 10, maxComputeWorkGroupSize: (1024, 1024, 64),
    maxComputeWorkGroupInvocations: 1024, shaderStorageBufferOffsetAlignment: 4,
    maxVertexShaderStorageBlocks: 16, maxFragmentShaderStorageBlocks: 16)

private func makeDevice(_ backend: any MetalBackend) throws -> any MTLDevice {
    currentMetalBackend = backend
    return try #require(MTLCreateSystemDefaultDevice())
}

private let kernelSource = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void double_it(device float *values [[buffer(0)]], uint id [[thread_position_in_grid]]) {
        values[id] = values[id] * 2.0;
    }
    """

private func computePipeline(_ device: any MTLDevice) throws -> any MTLComputePipelineState {
    let library = try device.makeLibrary(source: kernelSource, options: nil)
    let function = try #require(library.makeFunction(name: "double_it"))
    return try device.makeComputePipelineState(function: function)
}

/// Every family Metal names, but common 1.
private let otherFamilies: [MTLGPUFamily] = [
    .apple1, .apple2, .apple3, .apple4, .apple5, .apple6, .apple7, .apple8, .apple9, .apple10, .apple11,
    .mac2, .common2, .common3, .metal3, .metal4,
]

@Suite(.serialized) struct CapabilitiesTests {
    // MARK: WebGPU

    @Test func webGPUIsCommon1Only() throws {
        let device = try makeDevice(DefaultCapabilitiesBackend())
        #expect(device.supportsFamily(.common1))
        for family in otherFamilies {
            #expect(!device.supportsFamily(family), "\(family)")
        }
    }

    @Test func webGPUHasOneOrFourSamples() throws {
        let device = try makeDevice(DefaultCapabilitiesBackend())
        #expect([1, 2, 4, 8].map(device.supportsTextureSampleCount) == [true, false, true, false])
    }

    @Test func webGPUHasItsDefaultLimits() throws {
        let device = try makeDevice(DefaultCapabilitiesBackend())
        #expect(device.maxBufferLength == 256 << 20)
        #expect(device.maxThreadgroupMemoryLength == 16 << 10)
        let threads = device.maxThreadsPerThreadgroup
        #expect([threads.width, threads.height, threads.depth] == [256, 256, 64])
        #expect(device.readWriteTextureSupport == .tierNone)
        #expect(device.argumentBuffersSupport == .tier1)
        #expect(try computePipeline(device).maxTotalThreadsPerThreadgroup == 256)
    }

    // MARK: OpenGL ES 3.1

    @Test func theLeastOpenGLESIsNoFamily() throws {
        // No storage blocks in vertex or fragment shaders: a vertex or
        // fragment function can't read a buffer, which common 1 can.
        let device = try makeDevice(CapabilitiesBackend(leastGLES, shaderLanguage: .glsl))
        #expect(!device.supportsFamily(.common1))
        for family in otherFamilies {
            #expect(!device.supportsFamily(family), "\(family)")
        }
    }

    @Test func aRoomyOpenGLESIsCommon1Only() throws {
        let device = try makeDevice(CapabilitiesBackend(roomyGLES, shaderLanguage: .glsl))
        #expect(device.supportsFamily(.common1))
        for family in otherFamilies {
            #expect(!device.supportsFamily(family), "\(family)")
        }
    }

    @Test func openGLESHasTheSamplesItsTexturesMayHave() throws {
        let least = try makeDevice(CapabilitiesBackend(leastGLES, shaderLanguage: .glsl))
        #expect([1, 2, 4, 8].map(least.supportsTextureSampleCount) == [true, false, false, false])
        let roomy = try makeDevice(CapabilitiesBackend(roomyGLES, shaderLanguage: .glsl))
        #expect([1, 2, 4, 8].map(roomy.supportsTextureSampleCount) == [true, true, true, true])
        // The fewer of color's and depth's.
        let mixed = MetalCapabilities.openGLES31(
            maxColorTextureSamples: 8, maxDepthTextureSamples: 4, maxShaderStorageBlockSize: 1 << 27,
            maxComputeSharedMemorySize: 16 << 10, maxComputeWorkGroupSize: (128, 128, 64),
            maxComputeWorkGroupInvocations: 128, shaderStorageBufferOffsetAlignment: 256,
            maxVertexShaderStorageBlocks: 8, maxFragmentShaderStorageBlocks: 8)
        #expect(mixed.textureSampleCounts == [1, 2, 4])
    }

    @Test func openGLESHasItsGPUsLimits() throws {
        let device = try makeDevice(CapabilitiesBackend(leastGLES, shaderLanguage: .glsl))
        #expect(device.maxBufferLength == 1 << 27)
        #expect(device.makeBuffer(length: (1 << 27) + 4, options: []) == nil)
        #expect(device.makeBuffer(length: 1 << 20, options: []) != nil)
        #expect(device.maxThreadgroupMemoryLength == 16 << 10)
        let threads = device.maxThreadsPerThreadgroup
        #expect([threads.width, threads.height, threads.depth] == [128, 128, 64])
        #expect(device.readWriteTextureSupport == .tierNone)
        #expect(device.argumentBuffersSupport == .tier1)
        #expect(try computePipeline(device).maxTotalThreadsPerThreadgroup == 128)

        let roomy = try makeDevice(CapabilitiesBackend(roomyGLES, shaderLanguage: .glsl))
        #expect(roomy.maxBufferLength == 1 << 30)
        #expect(roomy.maxThreadgroupMemoryLength == 32 << 10)
        #expect(try computePipeline(roomy).maxTotalThreadsPerThreadgroup == 1024)
    }

    @Test func openGLESHasNoBaseVertexOrInstance() {
        #expect(!leastGLES.baseVertexAndInstance)
        #expect(!roomyGLES.baseVertexAndInstance)
        #expect(MetalCapabilities.webGPU.baseVertexAndInstance)
    }

    @Test func aGPUThatReportsNoBlockSizeGetsTheMinimum() {
        let capabilities = MetalCapabilities.openGLES31(
            maxColorTextureSamples: 4, maxDepthTextureSamples: 4, maxShaderStorageBlockSize: 0,
            maxComputeSharedMemorySize: 16 << 10, maxComputeWorkGroupSize: (128, 128, 64),
            maxComputeWorkGroupInvocations: 128, shaderStorageBufferOffsetAlignment: 0,
            maxVertexShaderStorageBlocks: 8, maxFragmentShaderStorageBlocks: 8)
        #expect(capabilities.maxBufferLength == 1 << 27)
        #expect(capabilities.bufferOffsetAlignment == 1)
    }
}
