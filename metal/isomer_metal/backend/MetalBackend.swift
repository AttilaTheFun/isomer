// What Isomer's `Metal` runs on. A `Metal` device records everything it is
// asked to do (resources made, written and destroyed; command buffers'
// passes, draws, dispatches and copies) as a stream of commands in the
// format of MetalCommands.swift, and hands each stream to a backend, which
// performs it on the GPU API it has. In a browser that is WebGPU
// (IsomerMetalWeb, over swift_ffi to its JavaScript executor); on Android
// and Linux, OpenGL ES 3.1 (IsomerMetalGLES). DirectX for Windows is the
// plan (docs/metal_gpu_plan.md).
//
// The stream carries Metal's own values (pixel formats, blend factors,
// load actions by their raw values), so a backend translates from Metal and
// the device needs to know nothing of it.

public protocol MetalBackend: AnyObject {
    /// The GPU's name, for `MTLDevice.name`.
    var name: String { get }

    /// Performs a stream of commands, in order after the streams before
    /// it. `completion` is called once the GPU has finished the stream's
    /// work, with what the stream asked to read back or the error that
    /// stopped it. A stream that only makes resources passes nil.
    func perform(_ commands: [UInt8], completion: ((MetalReadback) -> Void)?)

    /// The size in pixels of a surface's next drawable (the canvas it
    /// draws to), or nil when the surface is gone.
    func drawableSize(surface: Int32) -> (width: Int, height: Int)?

    /// The language the backend's shaders are in: what `makeLibrary`
    /// translates MSL to, and `createShader` carries. WGSL unless it says.
    var shaderLanguage: ShaderLanguage { get }

    /// Whether `perform` has done a stream's work, and called its
    /// completion, by the time it returns (OpenGL ES; not WebGPU, whose
    /// work finishes later). Such a backend reads a texture's bytes when
    /// they are asked for, as Apple's Metal does.
    var performsAtOnce: Bool { get }

    /// What the GPU can do: what `MTLDevice` answers for its families,
    /// sample counts and limits. WebGPU's defaults unless it says.
    var capabilities: MetalCapabilities { get }
}

extension MetalBackend {
    public var shaderLanguage: ShaderLanguage { .wgsl }
    public var performsAtOnce: Bool { false }
    public var capabilities: MetalCapabilities { .webGPU }
}

/// A backend that wants large texture uploads in smaller device streams.
/// The device can send these while a command buffer is still being recorded.
/// Each stream must be consumed in order, without waiting for GPU completion.
package protocol MetalTextureUploadBatching: MetalBackend {
    /// Target bytes per batch. A row and a command are always indivisible.
    var textureUploadBatchSize: Int { get }
}

/// What a backend's GPU can do, in Metal's terms: what `MTLDevice` answers
/// (`supportsFamily`, `supportsTextureSampleCount`, `maxBufferLength`,
/// `maxThreadgroupMemoryLength`, `maxThreadsPerThreadgroup`). WebGPU's are
/// fixed (a page's device asks for WebGPU's default limits); OpenGL ES's are
/// read from the GPU (`openGLES31`). docs/parity/Metal.md, "Capabilities".
public struct MetalCapabilities: Sendable, Equatable {
    /// The sample counts a texture may have (1 always).
    public var textureSampleCounts: [Int]
    /// The longest buffer: the most a shader can bind.
    public var maxBufferLength: Int
    /// The threadgroup memory a kernel may declare.
    public var maxThreadgroupMemoryLength: Int
    /// The largest threadgroup in each dimension.
    public var maxThreadgroupWidth: Int
    public var maxThreadgroupHeight: Int
    public var maxThreadgroupDepth: Int
    /// The most threads in one threadgroup.
    public var maxTotalThreadsPerThreadgroup: Int
    /// What a buffer's offset is a multiple of where a function reads it.
    public var bufferOffsetAlignment: Int
    /// The buffers a vertex or a fragment function may read (each a WebGPU
    /// storage binding or an OpenGL ES storage block).
    public var maxVertexBuffers: Int
    public var maxFragmentBuffers: Int
    /// Draws from a base vertex and a base instance.
    public var baseVertexAndInstance: Bool

    public init(
        textureSampleCounts: [Int], maxBufferLength: Int, maxThreadgroupMemoryLength: Int,
        maxThreadgroupWidth: Int, maxThreadgroupHeight: Int, maxThreadgroupDepth: Int,
        maxTotalThreadsPerThreadgroup: Int, bufferOffsetAlignment: Int, maxVertexBuffers: Int,
        maxFragmentBuffers: Int, baseVertexAndInstance: Bool
    ) {
        self.textureSampleCounts = textureSampleCounts
        self.maxBufferLength = maxBufferLength
        self.maxThreadgroupMemoryLength = maxThreadgroupMemoryLength
        self.maxThreadgroupWidth = maxThreadgroupWidth
        self.maxThreadgroupHeight = maxThreadgroupHeight
        self.maxThreadgroupDepth = maxThreadgroupDepth
        self.maxTotalThreadsPerThreadgroup = maxTotalThreadsPerThreadgroup
        self.bufferOffsetAlignment = bufferOffsetAlignment
        self.maxVertexBuffers = maxVertexBuffers
        self.maxFragmentBuffers = maxFragmentBuffers
        self.baseVertexAndInstance = baseVertexAndInstance
    }

    /// WebGPU's default limits, which the page's device has (its executor
    /// asks for no more): 1 or 4 samples, 256 MB buffers, 16 KB of
    /// threadgroup memory, threadgroups of 256 by 256 by 64 and 256 threads,
    /// offsets of 256 bytes, 8 storage buffers a stage.
    public static let webGPU = MetalCapabilities(
        textureSampleCounts: [1, 4], maxBufferLength: 256 << 20, maxThreadgroupMemoryLength: 16 << 10,
        maxThreadgroupWidth: 256, maxThreadgroupHeight: 256, maxThreadgroupDepth: 64,
        maxTotalThreadsPerThreadgroup: 256, bufferOffsetAlignment: 256, maxVertexBuffers: 8,
        maxFragmentBuffers: 8, baseVertexAndInstance: true)

    /// An OpenGL ES 3.1 GPU's, from its limits (glGetIntegerv's): sample
    /// counts of Metal's (2, 4, 8) up to the fewest a color and a depth
    /// texture may have; the largest storage block as the longest buffer;
    /// compute's shared memory and work group sizes; the storage buffers'
    /// offset alignment and the storage blocks a vertex and a fragment
    /// shader may have (OpenGL ES 3.1 allows none). No base vertex or
    /// instance: those are OpenGL ES 3.2's.
    public static func openGLES31(
        maxColorTextureSamples: Int, maxDepthTextureSamples: Int, maxShaderStorageBlockSize: Int,
        maxComputeSharedMemorySize: Int, maxComputeWorkGroupSize: (Int, Int, Int),
        maxComputeWorkGroupInvocations: Int, shaderStorageBufferOffsetAlignment: Int,
        maxVertexShaderStorageBlocks: Int, maxFragmentShaderStorageBlocks: Int
    ) -> MetalCapabilities {
        let samples = min(maxColorTextureSamples, maxDepthTextureSamples)
        return MetalCapabilities(
            textureSampleCounts: [1] + [2, 4, 8].filter { $0 <= samples },
            maxBufferLength: maxShaderStorageBlockSize > 0 ? maxShaderStorageBlockSize : 1 << 27,
            maxThreadgroupMemoryLength: maxComputeSharedMemorySize,
            maxThreadgroupWidth: maxComputeWorkGroupSize.0, maxThreadgroupHeight: maxComputeWorkGroupSize.1,
            maxThreadgroupDepth: maxComputeWorkGroupSize.2,
            maxTotalThreadsPerThreadgroup: maxComputeWorkGroupInvocations,
            bufferOffsetAlignment: max(shaderStorageBufferOffsetAlignment, 1),
            maxVertexBuffers: maxVertexShaderStorageBlocks, maxFragmentBuffers: maxFragmentShaderStorageBlocks,
            baseVertexAndInstance: false)
    }
}

/// The backend `MTLCreateSystemDefaultDevice()` uses: set by the platform
/// when its GPU is ready (the web's `metalConnect`), nil before.
nonisolated(unsafe) public var currentMetalBackend: (any MetalBackend)?

/// What a stream read back: buffers' and textures' bytes after its work.
public struct MetalReadback: Sendable {
    public struct Item: Sendable {
        public var id: Int32
        /// For a texture: the slice and mipmap level read; 0 for a buffer.
        public var slice: Int32
        public var level: Int32
        public var bytes: [UInt8]

        public init(id: Int32, slice: Int32, level: Int32, bytes: [UInt8]) {
            self.id = id
            self.slice = slice
            self.level = level
            self.bytes = bytes
        }
    }

    public var items: [Item]
    package private(set) var error: (any Error)?

    package init(error: any Error) {
        items = []
        self.error = error
    }

    public init(items: [Item] = []) {
        self.items = items
    }

    /// The readback's wire format (the executor's): per item, kind (1
    /// buffer, 2 texture), id, slice, level, byte count, the bytes padded
    /// to four; all little-endian 32-bit.
    public init(decoding bytes: [UInt8]) {
        var items: [Item] = []
        var offset = 0
        func word() -> Int32 {
            guard offset + 4 <= bytes.count else { offset = bytes.count; return 0 }
            let value = UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
                | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
            offset += 4
            return Int32(bitPattern: value)
        }
        while offset + 20 <= bytes.count {
            _ = word()
            let id = word(), slice = word(), level = word(), count = Int(word())
            let end = min(offset + count, bytes.count)
            items.append(Item(id: id, slice: slice, level: level, bytes: Array(bytes[offset..<end])))
            offset += (count + 3) & ~3
        }
        self.items = items
    }
}
