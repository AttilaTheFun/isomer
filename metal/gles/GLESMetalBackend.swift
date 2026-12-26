// Isomer's Metal on OpenGL ES 3.1: a MetalBackend that performs the command
// stream (IsomerMetal's MetalCommands) with GL calls, its shaders GLSL ES
// 3.10 from the translator (ShaderGenerator+GLSL.swift).
//
// The backend runs on the thread whose GL context is current, as GL does:
// the platform makes its context current and calls `perform` there. A stream
// is performed at once; its completion is called once the GPU has finished
// it (glFinish), with what it read back.
//
// How Metal maps onto GL:
// - Buffers are GL buffers, bound as storage blocks (the translator's
//   `{ T data[]; }`) or vertex and index buffers as a draw needs.
// - Textures are GL textures with immutable storage. BGRA formats are kept
//   as RGBA, their bytes swizzled in and out.
// - A render pipeline is a program linked from its vertex and fragment
//   shaders, the binding macros (ISOMER_BUFFER_V1, ISOMER_UNIT_F_…) defined
//   on the line after `#version` with the binding points this program
//   gives them, and a vertex array for its vertex descriptor.
// - Images are rendered upside down (the translator's clip space): GL's
//   row 0 is Metal's top row, so viewports, scissors, texture rows and
//   readback carry over as Metal has them, and the front face's winding is
//   reversed.
// - A compute pipeline is compiled per threadgroup size (ISOMER_WG_X/Y/Z),
//   as GLSL ES has no specialization constants.

import Foundation
import IsomerMetal

public final class GLESMetalBackend: MetalBackend {
    public let name: String
    public var shaderLanguage: ShaderLanguage { .glsl }
    public var performsAtOnce: Bool { true }

    /// What the platform's surfaces are: their drawable sizes, and what
    /// `present` does with a drawable's texture (draws it to the surface).
    public struct Surfaces {
        public var size: (Int32) -> (width: Int, height: Int)?
        /// The texture is a GL texture name.
        public var present: (_ surface: Int32, _ texture: UInt32, _ width: Int, _ height: Int) -> Void

        public init(
            size: @escaping (Int32) -> (width: Int, height: Int)?,
            present: @escaping (_ surface: Int32, _ texture: UInt32, _ width: Int, _ height: Int) -> Void
        ) {
            self.size = size
            self.present = present
        }
    }

    private let surfaces: Surfaces?
    /// Problems with what the stream asked (a format GL lacks, a shader that
    /// didn't compile): reported, not fatal.
    public var warn: (String) -> Void = { print("IsomerMetal (OpenGL ES): \($0)") }

    /// Whether the current GL context is OpenGL ES 3.1 or later, which the
    /// backend needs (storage buffers, compute): a device that offers only
    /// OpenGL ES 2 or 3.0 (Android's minimum, API 23, allows them) has none.
    public static var isSupported: Bool {
        guard let version = glGetString(GL_VERSION).map({ String(cString: $0) }) else { return false }
        // "OpenGL ES 3.1 …" (OpenGL ES's own form; a desktop context's
        // "4.6 …" offers ES 3.1 through its compatibility profile).
        let numbers = version.split(whereSeparator: { !$0.isNumber && $0 != "." })
            .first { $0.contains(".") }?.split(separator: ".").compactMap { Int($0) } ?? []
        guard numbers.count >= 2 else { return false }
        return (numbers[0], numbers[1]) >= (3, 1)
    }

    /// What this GPU can do, read from its limits when the backend is made.
    public let capabilities: MetalCapabilities

    /// Makes the backend; its GL context must be current.
    public init(surfaces: Surfaces? = nil) {
        self.surfaces = surfaces
        name = glGetString(GL_RENDERER).map { String(cString: $0) } ?? "OpenGL ES"
        capabilities = Self.readCapabilities()
    }

    /// The current context's limits, in Metal's terms.
    static func readCapabilities() -> MetalCapabilities {
        func integer(_ name: GLenum) -> Int {
            var value: GLint = 0
            glGetIntegerv(name, &value)
            return Int(value)
        }
        func workGroupSize(_ axis: GLuint) -> Int {
            var value: GLint = 0
            glGetIntegeri_v(GL_MAX_COMPUTE_WORK_GROUP_SIZE, axis, &value)
            return Int(value)
        }
        var blockSize: Int64 = 0
        glGetInteger64v(GL_MAX_SHADER_STORAGE_BLOCK_SIZE, &blockSize)
        return .openGLES31(
            maxColorTextureSamples: integer(GL_MAX_COLOR_TEXTURE_SAMPLES),
            maxDepthTextureSamples: integer(GL_MAX_DEPTH_TEXTURE_SAMPLES),
            maxShaderStorageBlockSize: Int(clamping: blockSize),
            maxComputeSharedMemorySize: integer(GL_MAX_COMPUTE_SHARED_MEMORY_SIZE),
            maxComputeWorkGroupSize: (workGroupSize(0), workGroupSize(1), workGroupSize(2)),
            maxComputeWorkGroupInvocations: integer(GL_MAX_COMPUTE_WORK_GROUP_INVOCATIONS),
            shaderStorageBufferOffsetAlignment: integer(GL_SHADER_STORAGE_BUFFER_OFFSET_ALIGNMENT),
            maxVertexShaderStorageBlocks: integer(GL_MAX_VERTEX_SHADER_STORAGE_BLOCKS),
            maxFragmentShaderStorageBlocks: integer(GL_MAX_FRAGMENT_SHADER_STORAGE_BLOCKS))
    }

    public func drawableSize(surface: Int32) -> (width: Int, height: Int)? {
        surfaces?.size(surface)
    }

    // MARK: Resources

    private struct Buffer {
        var gl: GLuint
        var length: Int
    }

    private struct Texture {
        var gl: GLuint
        var target: GLenum
        var format: GLPixelFormat
        var pixelFormat: Int32
        var width: Int
        var height: Int
        var depth: Int
        var layers: Int
        var levels: Int
    }

    private struct Shader {
        var source: String
        var stage: String
        var bindings: [[String: Any]]
    }

    /// A combined sampler's place in a program: its unit, the texture it
    /// samples (by Metal's index), and its sampler (an index, or one the
    /// program made for a constexpr sampler).
    private struct Unit {
        var stage: Int32
        var unit: GLuint
        var textureIndex: Int32
        var samplerIndex: Int32
        var inlineSampler: GLuint
    }

    private struct ProgramBindings {
        /// (stage, Metal's buffer index) → storage block binding.
        var buffers: [Int32: [Int32: GLuint]] = [:]
        var units: [Unit] = []
        /// (stage, Metal's texture index) → image unit, format.
        var images: [Int32: [Int32: (unit: GLuint, format: GLenum)]] = [:]
        var gridLocation: GLint = -1
    }

    private struct VertexBufferLayout {
        var index: Int32
        var stride: Int
        var perInstance: Bool
        var attributes: [(location: GLuint, format: GLVertexFormat, offset: Int)]
    }

    private struct RenderPipeline {
        var program: GLuint
        var vertexArray: GLuint
        var bindings: ProgramBindings
        var vertexBuffers: [VertexBufferLayout]
        var blend: [String: Any]?
        var alphaToCoverage: Bool
    }

    private struct ComputePipeline {
        var shader: Int32
        /// Programs by threadgroup size.
        var programs: [String: (GLuint, ProgramBindings)] = [:]
    }

    private var buffers: [Int32: Buffer] = [:]
    private var textures: [Int32: Texture] = [:]
    private var samplers: [Int32: GLuint] = [:]
    private var shaders: [Int32: Shader] = [:]
    private var renderPipelines: [Int32: RenderPipeline] = [:]
    private var computePipelines: [Int32: ComputePipeline] = [:]
    /// The stream's `set…Bytes` data, as buffer -2.
    private var arena: GLuint = 0
    private var arenaLength = 0
    private var framebuffer: GLuint = 0
    private var readFramebuffer: GLuint = 0

    // MARK: Encoder state

    private enum Pass { case none, render, compute, blit }

    private var pass = Pass.none
    private var renderPipeline: RenderPipeline?
    private var computeProgram: (GLuint, ProgramBindings)?
    private var computePipelineID: Int32 = -1
    /// Per stage (0 vertex, 1 fragment, 2 compute), Metal's index → bound.
    private var boundBuffers: [Int32: [Int32: (id: Int32, offset: Int32)]] = [:]
    private var boundTextures: [Int32: [Int32: Int32]] = [:]
    private var boundSamplers: [Int32: [Int32: Int32]] = [:]
    private var stencilReference: (Int32, Int32) = (0, 0)
    private var depthStencil: MetalDepthStencilCommand?
    private var resolves: [(source: Int32, level: Int32, slice: Int32, destination: Int32, destinationLevel: Int32, destinationSlice: Int32, attachment: Int)] = []
    private var targetSize: (Int32, Int32) = (0, 0)

    // MARK: Performing

    public func perform(_ commands: [UInt8], completion: ((MetalReadback) -> Void)?) {
        var reader = MetalCommandReader(commands)
        var reads: [MetalCommand] = []
        do {
            while let command = try reader.next() {
                switch command {
                case .readBuffer, .readTexture: reads.append(command)
                default: try perform(command)
                }
            }
        } catch {
            warn("\(error)")
        }
        endPass()
        guard let completion else { return }
        glFinish()
        completion(MetalReadback(items: reads.compactMap(read)))
    }

    private func perform(_ command: MetalCommand) throws {
        switch command {
        case .createBuffer(let id, let length, _):
            var gl: GLuint = 0
            glGenBuffers(1, &gl)
            glBindBuffer(GL_COPY_WRITE_BUFFER, gl)
            glBufferData(GL_COPY_WRITE_BUFFER, max(Int(length), 4), nil, GL_DYNAMIC_DRAW)
            buffers[id] = Buffer(gl: gl, length: Int(length))
        case .writeBuffer(let id, let offset, let bytes):
            guard let buffer = buffers[id], !bytes.isEmpty else { return }
            glBindBuffer(GL_COPY_WRITE_BUFFER, buffer.gl)
            bytes.withUnsafeBytes { glBufferSubData(GL_COPY_WRITE_BUFFER, Int(offset), bytes.count, $0.baseAddress!) }
        case .writeArena(let bytes):
            if arena == 0 { glGenBuffers(1, &arena) }
            glBindBuffer(GL_COPY_WRITE_BUFFER, arena)
            arenaLength = bytes.count
            bytes.withUnsafeBytes { glBufferData(GL_COPY_WRITE_BUFFER, max(bytes.count, 4), $0.baseAddress, GL_DYNAMIC_DRAW) }
        case .createTexture(let id, let type, let pixelFormat, let width, let height, let depth, let layers, let levels, let samples, _):
            makeTexture(id, type: type, pixelFormat: pixelFormat, width: Int(width), height: Int(height), depth: Int(depth),
                        layers: Int(layers), levels: Int(levels), samples: Int(samples))
        case .writeTexture(let id, let level, let slice, let x, let y, let z, let width, let height, let depth, let row, let image, let bytes):
            writeTexture(id, level: level, slice: slice, x: x, y: y, z: z, width: width, height: height, depth: depth,
                         bytesPerRow: Int(row), bytesPerImage: Int(image), bytes: bytes)
        case .createSampler(let id, let minFilter, let magFilter, let mipFilter, let s, let t, let r, let compare, _, let lodMin, let lodMax, _):
            var gl: GLuint = 0
            glGenSamplers(1, &gl)
            glSamplerParameteri(gl, GL_TEXTURE_MIN_FILTER, glMinFilter(min: minFilter, mip: mipFilter))
            glSamplerParameteri(gl, GL_TEXTURE_MAG_FILTER, magFilter == 1 ? GL_LINEAR : GL_NEAREST)
            glSamplerParameteri(gl, GL_TEXTURE_WRAP_S, glWrap(s))
            glSamplerParameteri(gl, GL_TEXTURE_WRAP_T, glWrap(t))
            glSamplerParameteri(gl, GL_TEXTURE_WRAP_R, glWrap(r))
            glSamplerParameterf(gl, GL_TEXTURE_MIN_LOD, lodMin)
            glSamplerParameterf(gl, GL_TEXTURE_MAX_LOD, lodMax)
            if compare >= 0 {
                glSamplerParameteri(gl, GL_TEXTURE_COMPARE_MODE, GL_COMPARE_REF_TO_TEXTURE)
                glSamplerParameteri(gl, GL_TEXTURE_COMPARE_FUNC, GLint(glCompare(compare)))
            }
            samplers[id] = gl
        case .createShader(let id, let source, let reflection):
            let json = (try? JSONSerialization.jsonObject(with: Data(reflection.utf8))) as? [String: Any] ?? [:]
            shaders[id] = Shader(
                source: source, stage: json["stage"] as? String ?? "",
                bindings: json["bindings"] as? [[String: Any]] ?? [])
        case .createRenderPipeline(let id, let json):
            if let pipeline = makeRenderPipeline(json) { renderPipelines[id] = pipeline }
        case .createComputePipeline(let id, let shader):
            computePipelines[id] = ComputePipeline(shader: shader)
        case .destroy(let id):
            destroy(id)
        case .createTextureView(let id, let source, _, _, _, _, _, _):
            // A view shares its source's storage (formats and ranges as the
            // source's: OpenGL ES 3.1 has no texture views).
            if let texture = textures[source] { textures[id] = texture }

        case .beginRenderPass(let colors, let depth, let stencil, let width, let height):
            endPass()
            beginRenderPass(colors: colors, depth: depth, stencil: stencil, width: width, height: height)
        case .endEncoding:
            endPass()
        case .setRenderPipeline(let id):
            renderPipeline = renderPipelines[id]
            if let renderPipeline { applyBlend(renderPipeline) }
        case .setBuffer(let stage, let index, let buffer, let offset):
            boundBuffers[stage, default: [:]][index] = (buffer, offset)
        case .setTexture(let stage, let index, let texture):
            boundTextures[stage, default: [:]][index] = texture
        case .setSampler(let stage, let index, let sampler):
            boundSamplers[stage, default: [:]][index] = sampler
        case .setViewport(let x, let y, let width, let height, let znear, let zfar):
            glViewport(GLint(x), GLint(y), GLsizei(width), GLsizei(height))
            glDepthRangef(znear, zfar)
        case .setScissor(let x, let y, let width, let height):
            glEnable(GL_SCISSOR_TEST)
            glScissor(x, y, width, height)
        case .setCullMode(let mode):
            if mode == 0 {
                glDisable(GL_CULL_FACE)
            } else {
                glEnable(GL_CULL_FACE)
                glCullFace(mode == 1 ? GL_FRONT : GL_BACK)
            }
        case .setFrontFacing(let winding):
            // Upside down, Metal's clockwise is GL's counterclockwise.
            glFrontFace(winding == 0 ? GL_CCW : GL_CW)
        case .setDepthStencil(let state):
            depthStencil = state
            applyDepthStencil()
        case .setBlendColor(let red, let green, let blue, let alpha):
            glBlendColor(red, green, blue, alpha)
        case .setStencilReference(let front, let back):
            stencilReference = (front, back)
            applyDepthStencil()
        case .draw(let primitive, let start, let count, let instances, let baseInstance):
            guard prepareDraw(baseInstance: baseInstance) else { return }
            glDrawArraysInstanced(glPrimitive(primitive), start, count, max(instances, 1))
        case .drawIndexed(let primitive, let count, let type, let indexBuffer, let offset, let instances, let baseVertex, let baseInstance):
            if baseVertex != 0 { warn("a base vertex needs OpenGL ES 3.2; drawn from vertex 0") }
            guard prepareDraw(baseInstance: baseInstance), let buffer = buffers[indexBuffer] else { return }
            glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, buffer.gl)
            glDrawElementsInstanced(
                glPrimitive(primitive), count, type == 0 ? GL_UNSIGNED_SHORT : GL_UNSIGNED_INT,
                UnsafeRawPointer(bitPattern: Int(offset)), max(instances, 1))
        case .setDepthBias(let bias, let slopeScale, _):
            if bias == 0 && slopeScale == 0 {
                glDisable(GL_POLYGON_OFFSET_FILL)
            } else {
                glEnable(GL_POLYGON_OFFSET_FILL)
                glPolygonOffset(slopeScale, bias)
            }
        case .setTriangleFillMode(let mode):
            if mode != 0 { warn("line fill needs desktop GL; filled instead") }

        case .beginComputePass:
            endPass()
            pass = .compute
        case .setComputePipeline(let id):
            computePipelineID = id
        case .dispatch(let groups, let threads, let grid):
            dispatch(groups: groups, threads: threads, grid: grid)

        case .beginBlitPass:
            endPass()
            pass = .blit
        case .copyBufferToBuffer(let source, let sourceOffset, let destination, let destinationOffset, let size):
            guard let from = buffers[source], let to = buffers[destination] else { return }
            glBindBuffer(GL_COPY_READ_BUFFER, from.gl)
            glBindBuffer(GL_COPY_WRITE_BUFFER, to.gl)
            glCopyBufferSubData(GL_COPY_READ_BUFFER, GL_COPY_WRITE_BUFFER, Int(sourceOffset), Int(destinationOffset), Int(size))
        case .copyBufferToTexture(let buffer, let offset, let row, let image, let width, let height, let depth, let texture, let slice, let level, let x, let y, let z):
            guard let source = buffers[buffer], textures[texture] != nil else { return }
            // Through memory: a BGRA texture's bytes are swizzled.
            let count = Int(row) * Int(height) * Int(max(depth, 1))
            let bytes = readBufferBytes(source.gl, offset: Int(offset), length: min(count, source.length - Int(offset)))
            writeTexture(texture, level: level, slice: slice, x: x, y: y, z: z, width: width, height: height, depth: depth,
                         bytesPerRow: Int(row), bytesPerImage: Int(image), bytes: bytes)
        case .copyTextureToBuffer(let texture, let slice, let level, let x, let y, _, let width, let height, _, let buffer, let offset, let row, _):
            guard let target = buffers[buffer],
                  let pixels = readTexture(texture, slice: slice, level: level, x: x, y: y, width: width, height: height) else { return }
            let bytesPerPixel = textures[texture]?.format.bytesPerPixel ?? 4
            var rows: [UInt8] = []
            rows.reserveCapacity(Int(row) * Int(height))
            for r in 0..<Int(height) {
                let start = r * Int(width) * bytesPerPixel
                rows.append(contentsOf: pixels[start..<start + Int(width) * bytesPerPixel])
                rows.append(contentsOf: [UInt8](repeating: 0, count: max(0, Int(row) - Int(width) * bytesPerPixel)))
            }
            glBindBuffer(GL_COPY_WRITE_BUFFER, target.gl)
            let count = min(rows.count, target.length - Int(offset))
            if count > 0 { rows.withUnsafeBytes { glBufferSubData(GL_COPY_WRITE_BUFFER, Int(offset), count, $0.baseAddress!) } }
        case .copyTextureToTexture(let source, let sourceSlice, let sourceLevel, let x, let y, _, let width, let height, _, let destination, let destinationSlice, let destinationLevel, let dx, let dy, _):
            guard let from = textures[source], let to = textures[destination] else { return }
            attach(from, level: sourceLevel, slice: sourceSlice, to: GL_READ_FRAMEBUFFER, framebuffer: readFramebufferObject())
            glBindTexture(to.target, to.gl)
            glCopyTexSubImage2D(
                to.target == GL_TEXTURE_CUBE_MAP ? GL_TEXTURE_CUBE_MAP_POSITIVE_X + GLenum(destinationSlice) : to.target,
                destinationLevel, dx, dy, x, y, width, height)
            glBindFramebuffer(GL_READ_FRAMEBUFFER, 0)
        case .fillBuffer(let buffer, let offset, let length, let value):
            guard let target = buffers[buffer], length > 0 else { return }
            let bytes = [UInt8](repeating: UInt8(truncatingIfNeeded: value), count: Int(length))
            glBindBuffer(GL_COPY_WRITE_BUFFER, target.gl)
            bytes.withUnsafeBytes { glBufferSubData(GL_COPY_WRITE_BUFFER, Int(offset), Int(length), $0.baseAddress!) }
        case .generateMipmaps(let id):
            guard let texture = textures[id] else { return }
            glBindTexture(texture.target, texture.gl)
            glGenerateMipmap(texture.target)

        case .readBuffer, .readTexture:
            break
        case .acquireDrawable(let surface, let id, let pixelFormat):
            // The drawable: a texture of the surface's size, drawn to the
            // surface when presented.
            let size = surfaces?.size(surface) ?? (1, 1)
            if let old = textures[id], old.width == size.width, old.height == size.height { return }
            destroy(id)
            makeTexture(id, type: 2, pixelFormat: pixelFormat, width: size.width, height: size.height, depth: 1, layers: 1,
                        levels: 1, samples: 1)
        case .present(let surface, let id):
            endPass()
            guard let texture = textures[id] else { return }
            surfaces?.present(surface, texture.gl, texture.width, texture.height)
        }
    }

    // MARK: Textures

    private func makeTexture(_ id: Int32, type: Int32, pixelFormat: Int32, width: Int, height: Int, depth: Int, layers: Int, levels: Int, samples: Int) {
        guard let format = glPixelFormat(pixelFormat) else {
            warn("pixel format \(pixelFormat) is not in OpenGL ES 3.1")
            return
        }
        var gl: GLuint = 0
        glGenTextures(1, &gl)
        let target: GLenum
        switch type {
        case 1, 3: target = GL_TEXTURE_2D_ARRAY
        case 4: target = samples > 1 ? GL_TEXTURE_2D_MULTISAMPLE : GL_TEXTURE_2D
        case 5: target = GL_TEXTURE_CUBE_MAP
        case 7: target = GL_TEXTURE_3D
        default: target = GL_TEXTURE_2D
        }
        glBindTexture(target, gl)
        let levelCount = GLsizei(max(levels, 1))
        switch target {
        case GL_TEXTURE_2D_ARRAY: glTexStorage3D(target, levelCount, format.internalFormat, GLsizei(width), GLsizei(height), GLsizei(max(layers, 1)))
        case GL_TEXTURE_3D: glTexStorage3D(target, levelCount, format.internalFormat, GLsizei(width), GLsizei(height), GLsizei(max(depth, 1)))
        case GL_TEXTURE_2D_MULTISAMPLE: glTexStorage2DMultisample(target, GLsizei(samples), format.internalFormat, GLsizei(width), GLsizei(height), GL_TRUE)
        default: glTexStorage2D(target, levelCount, format.internalFormat, GLsizei(width), GLsizei(height))
        }
        if target != GL_TEXTURE_2D_MULTISAMPLE {
            // Sampled without a sampler object (texelFetch, textureSize):
            // no mipmaps needed for completeness.
            glTexParameteri(target, GL_TEXTURE_MIN_FILTER, levels > 1 ? GL_NEAREST_MIPMAP_NEAREST : GL_NEAREST)
            glTexParameteri(target, GL_TEXTURE_MAG_FILTER, GL_NEAREST)
        }
        textures[id] = Texture(
            gl: gl, target: target, format: format, pixelFormat: pixelFormat, width: width, height: height,
            depth: max(depth, 1), layers: max(layers, 1), levels: max(levels, 1))
    }

    private func writeTexture(_ id: Int32, level: Int32, slice: Int32, x: Int32, y: Int32, z: Int32, width: Int32, height: Int32, depth: Int32, bytesPerRow: Int, bytesPerImage: Int, bytes: [UInt8]) {
        guard let texture = textures[id], !bytes.isEmpty else { return }
        var pixels = bytes
        if texture.format.swapsRedAndBlue { swapRedAndBlue(&pixels) }
        glBindTexture(texture.target, texture.gl)
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1)
        glPixelStorei(GL_UNPACK_ROW_LENGTH, GLint(bytesPerRow / texture.format.bytesPerPixel))
        glPixelStorei(GL_UNPACK_IMAGE_HEIGHT, bytesPerImage > 0 && bytesPerRow > 0 ? GLint(bytesPerImage / bytesPerRow) : 0)
        pixels.withUnsafeBytes { raw in
            switch texture.target {
            case GL_TEXTURE_2D_ARRAY:
                glTexSubImage3D(texture.target, level, x, y, slice, width, height, 1, texture.format.format, texture.format.type, raw.baseAddress)
            case GL_TEXTURE_3D:
                glTexSubImage3D(texture.target, level, x, y, z, width, height, max(depth, 1), texture.format.format, texture.format.type, raw.baseAddress)
            case GL_TEXTURE_CUBE_MAP:
                glTexSubImage2D(GL_TEXTURE_CUBE_MAP_POSITIVE_X + GLenum(slice), level, x, y, width, height, texture.format.format, texture.format.type, raw.baseAddress)
            default:
                glTexSubImage2D(texture.target, level, x, y, width, height, texture.format.format, texture.format.type, raw.baseAddress)
            }
        }
        glPixelStorei(GL_UNPACK_ROW_LENGTH, 0)
        glPixelStorei(GL_UNPACK_IMAGE_HEIGHT, 0)
    }

    private func swapRedAndBlue(_ bytes: inout [UInt8]) {
        var i = 0
        while i + 3 < bytes.count {
            bytes.swapAt(i, i + 2)
            i += 4
        }
    }

    private func readFramebufferObject() -> GLuint {
        if readFramebuffer == 0 { glGenFramebuffers(1, &readFramebuffer) }
        return readFramebuffer
    }

    /// Attaches a texture's level and slice to a framebuffer target.
    private func attach(_ texture: Texture, level: Int32, slice: Int32, to target: GLenum, framebuffer: GLuint, attachment: GLenum? = nil) {
        glBindFramebuffer(target, framebuffer)
        let point = attachment ?? texture.format.attachment
        switch texture.target {
        case GL_TEXTURE_2D_ARRAY, GL_TEXTURE_3D:
            glFramebufferTextureLayer(target, point, texture.gl, level, slice)
        case GL_TEXTURE_CUBE_MAP:
            glFramebufferTexture2D(target, point, GL_TEXTURE_CUBE_MAP_POSITIVE_X + GLenum(slice), texture.gl, level)
        default:
            glFramebufferTexture2D(target, point, texture.target, texture.gl, level)
        }
    }

    /// A texture's pixels, rows from the top (Metal's order, as the texture
    /// holds them), BGRA swizzled back.
    private func readTexture(_ id: Int32, slice: Int32, level: Int32, x: Int32 = 0, y: Int32 = 0, width: Int32? = nil, height: Int32? = nil) -> [UInt8]? {
        guard let texture = textures[id] else { return nil }
        let w = width ?? Int32(max(texture.width >> Int(level), 1))
        let h = height ?? Int32(max(texture.height >> Int(level), 1))
        attach(texture, level: level, slice: slice, to: GL_READ_FRAMEBUFFER, framebuffer: readFramebufferObject())
        if !texture.format.isDepth && !texture.format.isStencil { glReadBuffer(GL_COLOR_ATTACHMENT0) }
        var pixels = [UInt8](repeating: 0, count: Int(w) * Int(h) * texture.format.bytesPerPixel)
        glPixelStorei(GL_PACK_ALIGNMENT, 1)
        pixels.withUnsafeMutableBytes { glReadPixels(x, y, w, h, texture.format.format, texture.format.type, $0.baseAddress) }
        glBindFramebuffer(GL_READ_FRAMEBUFFER, 0)
        if texture.format.swapsRedAndBlue { swapRedAndBlue(&pixels) }
        return pixels
    }

    private func readBufferBytes(_ gl: GLuint, offset: Int, length: Int) -> [UInt8] {
        guard length > 0 else { return [] }
        glBindBuffer(GL_COPY_READ_BUFFER, gl)
        guard let mapped = glMapBufferRange(GL_COPY_READ_BUFFER, offset, length, GL_MAP_READ_BIT) else { return [] }
        let bytes = Array(UnsafeRawBufferPointer(start: mapped, count: length))
        _ = glUnmapBuffer(GL_COPY_READ_BUFFER)
        return bytes
    }

    private func read(_ command: MetalCommand) -> MetalReadback.Item? {
        switch command {
        case .readBuffer(let id):
            guard let buffer = buffers[id] else { return nil }
            return MetalReadback.Item(id: id, slice: 0, level: 0, bytes: readBufferBytes(buffer.gl, offset: 0, length: buffer.length))
        case .readTexture(let id, let slice, let level):
            guard let pixels = readTexture(id, slice: slice, level: level) else { return nil }
            return MetalReadback.Item(id: id, slice: slice, level: level, bytes: pixels)
        default:
            return nil
        }
    }

    private func destroy(_ id: Int32) {
        if var buffer = buffers.removeValue(forKey: id) { glDeleteBuffers(1, &buffer.gl) }
        if var texture = textures.removeValue(forKey: id), !textures.values.contains(where: { $0.gl == texture.gl }) {
            glDeleteTextures(1, &texture.gl)
        }
        if var sampler = samplers.removeValue(forKey: id) { glDeleteSamplers(1, &sampler) }
        shaders.removeValue(forKey: id)
        if let pipeline = renderPipelines.removeValue(forKey: id) { glDeleteProgram(pipeline.program) }
        if let pipeline = computePipelines.removeValue(forKey: id) {
            for (program, _) in pipeline.programs.values { glDeleteProgram(program) }
        }
    }

    // MARK: Programs

    /// Compiles and links shaders, their binding macros defined with
    /// binding points this program gives them.
    private func link(_ stages: [(shader: Shader, type: GLenum, stage: Int32)], extra: [String: String] = [:]) -> (GLuint, ProgramBindings)? {
        var bindings = ProgramBindings()
        var nextBuffer: GLuint = 0
        var nextUnit: GLuint = 0
        var nextImage: GLuint = 0
        let program = glCreateProgram()
        var compiled: [GLuint] = []
        defer { for shader in compiled { glDeleteShader(shader) } }
        for (shader, type, stage) in stages {
            var defines = extra
            for binding in shader.bindings {
                guard let macro = binding["name"] as? String, let kind = binding["kind"] as? String else { continue }
                let index = Int32(binding["index"] as? Int ?? -1)
                switch kind {
                case "storage", "read-only-storage":
                    defines[macro] = String(nextBuffer)
                    bindings.buffers[stage, default: [:]][index] = nextBuffer
                    nextBuffer += 1
                case "sampled-texture":
                    defines[macro] = String(nextUnit)
                    var inline: GLuint = 0
                    if let description = binding["sampler"] as? [String: Any] {
                        inline = makeInlineSampler(description)
                    }
                    bindings.units.append(Unit(
                        stage: stage, unit: nextUnit, textureIndex: index,
                        samplerIndex: Int32(binding["samplerIndex"] as? Int ?? -1), inlineSampler: inline))
                    nextUnit += 1
                case "storage-texture":
                    defines[macro] = String(nextImage)
                    let format = binding["format"] as? String ?? "rgba8unorm"
                    let glFormat: GLenum = format == "rgba32uint" ? 0x8D70 : format == "rgba32sint" ? 0x8D82 : 0x8058
                    bindings.images[stage, default: [:]][index] = (nextImage, glFormat)
                    nextImage += 1
                default:
                    break
                }
            }
            guard let object = compile(shader.source, type: type, defines: defines) else {
                glDeleteProgram(program)
                return nil
            }
            compiled.append(object)
            glAttachShader(program, object)
        }
        glLinkProgram(program)
        var status: GLint = 0
        glGetProgramiv(program, GL_LINK_STATUS, &status)
        guard status != 0 else {
            var log = [CChar](repeating: 0, count: 4096)
            glGetProgramInfoLog(program, GLsizei(log.count), nil, &log)
            warn("a program didn't link: \(String(cString: log))")
            glDeleteProgram(program)
            return nil
        }
        bindings.gridLocation = glGetUniformLocation(program, "_isomer_grid")
        return (program, bindings)
    }

    private func compile(_ source: String, type: GLenum, defines: [String: String]) -> GLuint? {
        // The defines go on the line after `#version`, which must be first.
        var lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let header = defines.sorted { $0.key < $1.key }.map { "#define \($0.key) \($0.value)" }
        lines.insert(contentsOf: header, at: min(1, lines.count))
        let text = lines.joined(separator: "\n")
        let shader = glCreateShader(type)
        text.withCString { pointer in
            var source: UnsafePointer<CChar>? = pointer
            glShaderSource(shader, 1, &source, nil)
        }
        glCompileShader(shader)
        var status: GLint = 0
        glGetShaderiv(shader, GL_COMPILE_STATUS, &status)
        guard status != 0 else {
            var log = [CChar](repeating: 0, count: 4096)
            glGetShaderInfoLog(shader, GLsizei(log.count), nil, &log)
            warn("a shader didn't compile: \(String(cString: log))")
            glDeleteShader(shader)
            return nil
        }
        return shader
    }

    private func makeInlineSampler(_ description: [String: Any]) -> GLuint {
        var gl: GLuint = 0
        glGenSamplers(1, &gl)
        let linear = { (key: String) in (description[key] as? String) == "linear" }
        let mip = linear("mipmapFilter") ? 2 : 0
        glSamplerParameteri(gl, GL_TEXTURE_MIN_FILTER, glMinFilter(min: linear("minFilter") ? 1 : 0, mip: Int32(mip)))
        glSamplerParameteri(gl, GL_TEXTURE_MAG_FILTER, linear("magFilter") ? GL_LINEAR : GL_NEAREST)
        glSamplerParameteri(gl, GL_TEXTURE_WRAP_S, glWrap(named: description["addressModeU"] as? String ?? ""))
        glSamplerParameteri(gl, GL_TEXTURE_WRAP_T, glWrap(named: description["addressModeV"] as? String ?? ""))
        glSamplerParameteri(gl, GL_TEXTURE_WRAP_R, glWrap(named: description["addressModeW"] as? String ?? ""))
        if let compare = description["compare"] as? String {
            glSamplerParameteri(gl, GL_TEXTURE_COMPARE_MODE, GL_COMPARE_REF_TO_TEXTURE)
            glSamplerParameteri(gl, GL_TEXTURE_COMPARE_FUNC, GLint(glCompare(named: compare)))
        }
        return gl
    }

    private func makeRenderPipeline(_ text: String) -> RenderPipeline? {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let vertexID = json["vertex"] as? Int, let vertex = shaders[Int32(vertexID)] else {
            warn("a render pipeline names no vertex shader")
            return nil
        }
        var stages: [(shader: Shader, type: GLenum, stage: Int32)] = [(vertex, GL_VERTEX_SHADER, 0)]
        if let fragmentID = json["fragment"] as? Int, let fragment = shaders[Int32(fragmentID)] {
            stages.append((fragment, GL_FRAGMENT_SHADER, 1))
        } else {
            // GL wants a fragment shader: one that writes nothing.
            stages.append((Shader(source: "#version 310 es\nprecision highp float;\nvoid main() {}\n", stage: "fragment", bindings: []), GL_FRAGMENT_SHADER, 1))
        }
        guard let (program, bindings) = link(stages) else { return nil }
        var vertexArray: GLuint = 0
        glGenVertexArrays(1, &vertexArray)
        var layouts: [VertexBufferLayout] = []
        for buffer in json["vertexBuffers"] as? [[String: Any]] ?? [] {
            var attributes: [(location: GLuint, format: GLVertexFormat, offset: Int)] = []
            for attribute in buffer["attributes"] as? [[String: Any]] ?? [] {
                guard let location = attribute["location"] as? Int, let raw = attribute["format"] as? Int,
                      let format = glVertexFormat(raw) else {
                    warn("a vertex format OpenGL ES lacks")
                    continue
                }
                attributes.append((GLuint(location), format, attribute["offset"] as? Int ?? 0))
            }
            layouts.append(VertexBufferLayout(
                index: Int32(buffer["index"] as? Int ?? 0), stride: buffer["stride"] as? Int ?? 0,
                perInstance: (buffer["step"] as? Int ?? 1) == 2, attributes: attributes))
        }
        let colors = json["colors"] as? [[String: Any]] ?? []
        return RenderPipeline(
            program: program, vertexArray: vertexArray, bindings: bindings, vertexBuffers: layouts,
            blend: colors.first, alphaToCoverage: json["alphaToCoverage"] as? Bool ?? false)
    }

    // MARK: Passes

    private func beginRenderPass(colors: [MetalColorAttachmentCommand], depth: MetalDepthStencilAttachmentCommand, stencil: MetalDepthStencilAttachmentCommand, width: Int32, height: Int32) {
        if framebuffer == 0 { glGenFramebuffers(1, &framebuffer) }
        glBindFramebuffer(GL_DRAW_FRAMEBUFFER, framebuffer)
        var drawBuffers: [GLenum] = []
        resolves = []
        for (i, color) in colors.enumerated() {
            let point = GL_COLOR_ATTACHMENT0 + GLenum(i)
            guard let texture = textures[color.texture] else {
                glFramebufferTexture2D(GL_DRAW_FRAMEBUFFER, point, GL_TEXTURE_2D, 0, 0)
                drawBuffers.append(GL_NONE)
                continue
            }
            attach(texture, level: color.level, slice: texture.target == GL_TEXTURE_3D ? color.depthPlane : color.slice, to: GL_DRAW_FRAMEBUFFER, framebuffer: framebuffer, attachment: point)
            drawBuffers.append(point)
            if color.resolveTexture >= 0 {
                resolves.append((color.texture, color.level, color.slice, color.resolveTexture, color.resolveLevel, color.resolveSlice, i))
            }
        }
        // An earlier pass's other attachments, detached.
        for i in colors.count..<8 {
            glFramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0 + GLenum(i), GL_TEXTURE_2D, 0, 0)
        }
        glFramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_TEXTURE_2D, 0, 0)
        if let texture = textures[depth.texture] {
            attach(texture, level: depth.level, slice: depth.slice, to: GL_DRAW_FRAMEBUFFER, framebuffer: framebuffer)
        }
        if stencil.texture != depth.texture, let texture = textures[stencil.texture] {
            attach(texture, level: stencil.level, slice: stencil.slice, to: GL_DRAW_FRAMEBUFFER, framebuffer: framebuffer, attachment: GL_STENCIL_ATTACHMENT)
        }
        if drawBuffers.isEmpty { drawBuffers = [GL_NONE] }
        drawBuffers.withUnsafeBufferPointer { glDrawBuffers(GLsizei($0.count), $0.baseAddress!) }
        if glCheckFramebufferStatus(GL_DRAW_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE {
            warn("a render pass's attachments don't make a complete framebuffer")
        }
        targetSize = (width, height)
        glViewport(0, 0, width, height)
        glDepthRangef(0, 1)
        glDisable(GL_SCISSOR_TEST)
        // Clears (load action 2), masks open so they reach everything.
        glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE)
        glDepthMask(GL_TRUE)
        for (i, color) in colors.enumerated() where color.load == 2 && textures[color.texture] != nil {
            let format = textures[color.texture]!.format
            if format.isInteger {
                var value = [GLuint(color.clear.red), GLuint(color.clear.green), GLuint(color.clear.blue), GLuint(color.clear.alpha)]
                glClearBufferuiv(GL_COLOR, GLint(i), &value)
            } else {
                // (A BGRA texture's channels are in their places: only its
                // bytes in memory are swizzled.)
                var value = [color.clear.red, color.clear.green, color.clear.blue, color.clear.alpha]
                glClearBufferfv(GL_COLOR, GLint(i), &value)
            }
        }
        let clearsDepth = depth.load == 2 && textures[depth.texture] != nil
        let clearsStencil = stencil.load == 2 && textures[stencil.texture] != nil
        if clearsDepth && clearsStencil && depth.texture == stencil.texture {
            glStencilMaskSeparate(GL_FRONT, 0xFF)
            glStencilMaskSeparate(GL_BACK, 0xFF)
            glClearBufferfi(GL_DEPTH_STENCIL, 0, depth.clear, GLint(stencil.clear))
        } else {
            if clearsDepth {
                var value = depth.clear
                glClearBufferfv(GL_DEPTH, 0, &value)
            }
            if clearsStencil {
                var value = GLint(stencil.clear)
                glClearBufferiv(GL_STENCIL, 0, &value)
            }
        }
        // Metal's defaults for a new pass.
        glDisable(GL_CULL_FACE)
        glFrontFace(GL_CCW)
        glDisable(GL_DEPTH_TEST)
        glDisable(GL_STENCIL_TEST)
        glDisable(GL_POLYGON_OFFSET_FILL)
        depthStencil = nil
        pass = .render
    }

    private func endPass() {
        if pass == .render {
            // MSAA resolves, as the pass's store actions asked.
            for resolve in resolves {
                guard let source = textures[resolve.source], let destination = textures[resolve.destination] else { continue }
                attach(source, level: resolve.level, slice: resolve.slice, to: GL_READ_FRAMEBUFFER, framebuffer: readFramebufferObject(), attachment: GL_COLOR_ATTACHMENT0)
                var resolveFramebuffer: GLuint = 0
                glGenFramebuffers(1, &resolveFramebuffer)
                attach(destination, level: resolve.destinationLevel, slice: resolve.destinationSlice, to: GL_DRAW_FRAMEBUFFER, framebuffer: resolveFramebuffer, attachment: GL_COLOR_ATTACHMENT0)
                let w = GLint(destination.width), h = GLint(destination.height)
                glBlitFramebuffer(0, 0, w, h, 0, 0, w, h, GL_COLOR_BUFFER_BIT, GLenum(GL_NEAREST))
                glDeleteFramebuffers(1, &resolveFramebuffer)
            }
            resolves = []
            glBindFramebuffer(GL_FRAMEBUFFER, 0)
        }
        if pass == .compute {
            glMemoryBarrier(GL_ALL_BARRIER_BITS)
        }
        pass = .none
        renderPipeline = nil
        computeProgram = nil
        computePipelineID = -1
        boundBuffers = [:]
        boundTextures = [:]
        boundSamplers = [:]
    }

    private func applyBlend(_ pipeline: RenderPipeline) {
        guard let blend = pipeline.blend else { return }
        let mask = blend["writeMask"] as? Int ?? 15
        // MTLColorWriteMask: alpha 1, blue 2, green 4, red 8.
        glColorMask(mask & 8 != 0 ? 1 : 0, mask & 4 != 0 ? 1 : 0, mask & 2 != 0 ? 1 : 0, mask & 1 != 0 ? 1 : 0)
        if blend["blend"] as? Bool == true {
            glEnable(GL_BLEND)
            glBlendFuncSeparate(
                glBlendFactor(blend["srcRGB"] as? Int ?? 1), glBlendFactor(blend["dstRGB"] as? Int ?? 0),
                glBlendFactor(blend["srcAlpha"] as? Int ?? 1), glBlendFactor(blend["dstAlpha"] as? Int ?? 0))
            glBlendEquationSeparate(glBlendOperation(blend["opRGB"] as? Int ?? 0), glBlendOperation(blend["opAlpha"] as? Int ?? 0))
        } else {
            glDisable(GL_BLEND)
        }
        if pipeline.alphaToCoverage { glEnable(GL_SAMPLE_ALPHA_TO_COVERAGE) } else { glDisable(GL_SAMPLE_ALPHA_TO_COVERAGE) }
    }

    private func applyDepthStencil() {
        guard let state = depthStencil else { return }
        if state.depthCompare == 7 && !state.depthWrite {
            glDisable(GL_DEPTH_TEST)
        } else {
            glEnable(GL_DEPTH_TEST)
            glDepthFunc(glCompare(state.depthCompare))
        }
        glDepthMask(state.depthWrite ? 1 : 0)
        func uses(_ face: MetalDepthStencilCommand.Face) -> Bool {
            face.compare != 7 || face.stencilFailure != 0 || face.depthFailure != 0 || face.pass != 0
        }
        if uses(state.front) || uses(state.back) {
            glEnable(GL_STENCIL_TEST)
            let faces: [(MetalDepthStencilCommand.Face, GLenum, Int32)] = [
                (state.front, GL_FRONT, stencilReference.0), (state.back, GL_BACK, stencilReference.1),
            ]
            for (face, glFace, reference) in faces {
                glStencilFuncSeparate(glFace, glCompare(face.compare), reference, face.readMask)
                glStencilOpSeparate(glFace, glStencilOperation(face.stencilFailure), glStencilOperation(face.depthFailure), glStencilOperation(face.pass))
                glStencilMaskSeparate(glFace, face.writeMask)
            }
        } else {
            glDisable(GL_STENCIL_TEST)
        }
    }

    /// Binds what the draw's pipeline reads: its program, storage blocks,
    /// combined samplers, images and vertex buffers.
    private func prepareDraw(baseInstance: Int32) -> Bool {
        guard let pipeline = renderPipeline else { return false }
        if baseInstance != 0 { warn("a base instance needs OpenGL ES 3.2; drawn from instance 0") }
        glUseProgram(pipeline.program)
        bindResources(pipeline.bindings)
        glBindVertexArray(pipeline.vertexArray)
        for layout in pipeline.vertexBuffers {
            guard let bound = boundBuffers[0]?[layout.index] else { continue }
            let gl = bound.id == -2 ? arena : buffers[bound.id]?.gl ?? 0
            glBindBuffer(GL_ARRAY_BUFFER, gl)
            for attribute in layout.attributes {
                glEnableVertexAttribArray(attribute.location)
                let offset = UnsafeRawPointer(bitPattern: Int(bound.offset) + attribute.offset)
                if attribute.format.integer {
                    glVertexAttribIPointer(attribute.location, attribute.format.size, attribute.format.type, GLsizei(layout.stride), offset)
                } else {
                    glVertexAttribPointer(attribute.location, attribute.format.size, attribute.format.type, attribute.format.normalized ? 1 : 0, GLsizei(layout.stride), offset)
                }
                glVertexAttribDivisor(attribute.location, layout.perInstance ? 1 : 0)
            }
        }
        return true
    }

    private func bindResources(_ bindings: ProgramBindings) {
        for (stage, byIndex) in bindings.buffers {
            for (index, binding) in byIndex {
                guard let bound = boundBuffers[stage]?[index] else { continue }
                let (gl, length) = bound.id == -2 ? (arena, arenaLength) : (buffers[bound.id]?.gl ?? 0, buffers[bound.id]?.length ?? 0)
                guard gl != 0, length > Int(bound.offset) else { continue }
                guard Int(bound.offset) % capabilities.bufferOffsetAlignment == 0 else {
                    // GL refuses the range, and the block keeps what it had.
                    warn("buffer offset \(bound.offset) is not a multiple of \(capabilities.bufferOffsetAlignment) "
                        + "(this GPU's storage buffer alignment); not bound")
                    continue
                }
                glBindBufferRange(GL_SHADER_STORAGE_BUFFER, binding, gl, Int(bound.offset), length - Int(bound.offset))
            }
        }
        for unit in bindings.units {
            glActiveTexture(GL_TEXTURE0 + unit.unit)
            if let id = boundTextures[unit.stage]?[unit.textureIndex], let texture = textures[id] {
                glBindTexture(texture.target, texture.gl)
            }
            var sampler = unit.inlineSampler
            if sampler == 0, unit.samplerIndex >= 0, let id = boundSamplers[unit.stage]?[unit.samplerIndex] {
                sampler = samplers[id] ?? 0
            }
            glBindSampler(unit.unit, sampler)
        }
        for (stage, byIndex) in bindings.images {
            for (index, image) in byIndex {
                guard let id = boundTextures[stage]?[index], let texture = textures[id] else { continue }
                glBindImageTexture(image.unit, texture.gl, 0, texture.target == GL_TEXTURE_2D ? 0 : 1, 0, GL_READ_WRITE, image.format)
            }
        }
    }

    private func dispatch(groups: (Int32, Int32, Int32), threads: (Int32, Int32, Int32), grid: (Int32, Int32, Int32)) {
        guard var pipeline = computePipelines[computePipelineID], let shader = shaders[pipeline.shader] else { return }
        let size = threads
        let key = "\(size.0)x\(size.1)x\(size.2)"
        if pipeline.programs[key] == nil {
            let defines = ["ISOMER_WG_X": String(max(size.0, 1)), "ISOMER_WG_Y": String(max(size.1, 1)), "ISOMER_WG_Z": String(max(size.2, 1))]
            guard let linked = link([(shader, GL_COMPUTE_SHADER, 2)], extra: defines) else { return }
            pipeline.programs[key] = linked
            computePipelines[computePipelineID] = pipeline
        }
        guard let (program, bindings) = pipeline.programs[key] else { return }
        glUseProgram(program)
        // (Linked as stage 2, setBuffer's compute stage.)
        bindResources(bindings)
        if bindings.gridLocation >= 0 {
            glUniform3ui(bindings.gridLocation, GLuint(grid.0), GLuint(grid.1), GLuint(grid.2))
        }
        glDispatchCompute(GLuint(max(groups.0, 1)), GLuint(max(groups.1, 1)), GLuint(max(groups.2, 1)))
        glMemoryBarrier(GL_ALL_BARRIER_BITS)
    }
}

// MARK: - A window

extension GLESMetalBackend.Surfaces {
    /// One surface (1), the GL context's own window, its default
    /// framebuffer: a drawable is `size()` (the window's pixels), and
    /// presenting copies it there, its top row at the window's top. What a
    /// host whose window owns the context (SDL's, an EGL window surface)
    /// draws Metal's frames into; the host swaps the window's buffers after.
    public static func window(size: @escaping () -> (width: Int, height: Int)?) -> Self {
        let read = _WindowReadFramebuffer()
        return Self(
            size: { surface in surface == 1 ? size() : nil },
            present: { _, texture, width, height in
                read.copy(texture: texture, width: width, height: height, to: size() ?? (width, height))
            })
    }
}

// MARK: - Several surfaces

/// The process's surfaces on its one GL context, by number: what an Android
/// process's views draw Metal's frames into (each view's window a surface of
/// the one EGL context, Kotlin's IsomerEGL), and what the backend's
/// `Surfaces` read (`GLESMetalBackend.Surfaces.registry`). The context's
/// own window (the default framebuffer of the surface current when a frame
/// is drawn: an IsomerView's) is surface 1; others are added as their views
/// come and go. Main thread only, as the GL context is.
public final class GLESSurfaceRegistry: @unchecked Sendable {
    public static let shared = GLESSurfaceRegistry()

    /// A surface: its drawable size in pixels (nil while it has none), and
    /// what presenting a drawable's texture to it does.
    public struct Surface {
        public var size: () -> (width: Int, height: Int)?
        public var present: (_ texture: UInt32, _ width: Int, _ height: Int) -> Void

        public init(
            size: @escaping () -> (width: Int, height: Int)?,
            present: @escaping (_ texture: UInt32, _ width: Int, _ height: Int) -> Void
        ) {
            self.size = size
            self.present = present
        }

        /// The current GL surface's default framebuffer, of `size()` pixels:
        /// presenting copies a drawable there, its top row at the window's
        /// top, and the window's owner swaps its buffers after (and may draw
        /// over the frame first).
        public static func window(size: @escaping () -> (width: Int, height: Int)?) -> Surface {
            let read = _WindowReadFramebuffer()
            return Surface(size: size) { texture, width, height in
                read.copy(texture: texture, width: width, height: height, to: size() ?? (width, height))
            }
        }
    }

    private var surfaces: [Int32: Surface] = [:]

    public init() {}

    public func set(_ id: Int32, _ surface: Surface) {
        surfaces[id] = surface
    }

    public func remove(_ id: Int32) {
        surfaces[id] = nil
    }

    public func size(_ id: Int32) -> (width: Int, height: Int)? {
        surfaces[id]?.size()
    }

    func present(_ id: Int32, texture: UInt32, width: Int, height: Int) {
        surfaces[id]?.present(texture, width, height)
    }
}

extension GLESMetalBackend.Surfaces {
    /// The registry's surfaces, as they are when a frame asks.
    public static func registry(_ registry: GLESSurfaceRegistry) -> Self {
        Self(
            size: { registry.size($0) },
            present: { surface, texture, width, height in
                registry.present(surface, texture: texture, width: width, height: height)
            })
    }
}

/// The process's one backend on its one GL context (Android's IsomerEGL):
/// every view that draws Metal (an IsomerView's renderer, a Metal surface
/// view) asks for it rather than making one of its own, so they share one
/// device, its resources, and the registry's surfaces. A new context (one
/// lost and made again: a new generation) gets a new backend, and so a new
/// Metal device (MTLCreateSystemDefaultDevice's is the backend's).
public enum GLESContextBackend {
    nonisolated(unsafe) private static var backend: GLESMetalBackend?
    nonisolated(unsafe) private static var generation = -1

    /// The backend for context `generation`, which must be current: made
    /// (and installed as `currentMetalBackend`) when the context is new, or
    /// another backend was installed since; nil when the context is older
    /// than OpenGL ES 3.1. `made` says it is a new one.
    public static func current(generation: Int) -> (backend: GLESMetalBackend?, made: Bool) {
        if let backend, generation == self.generation, currentMetalBackend === backend {
            return (backend, false)
        }
        self.generation = generation
        guard GLESMetalBackend.isSupported else {
            backend = nil
            return (nil, true)
        }
        let made = GLESMetalBackend(surfaces: .registry(.shared))
        backend = made
        currentMetalBackend = made
        return (made, true)
    }
}

/// The framebuffer a drawable's texture is read through when copied to the
/// window.
final class _WindowReadFramebuffer: @unchecked Sendable {
    private var framebuffer: GLuint = 0

    func copy(texture: GLuint, width: Int, height: Int, to window: (width: Int, height: Int)) {
        if framebuffer == 0 { glGenFramebuffers(1, &framebuffer) }
        glBindFramebuffer(GL_READ_FRAMEBUFFER, framebuffer)
        glFramebufferTexture2D(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture, 0)
        glBindFramebuffer(GL_DRAW_FRAMEBUFFER, 0)
        glDisable(GL_SCISSOR_TEST)
        // A texture's first row is Metal's top; the window's first is its
        // bottom.
        let same = window.width == width && window.height == height
        #if os(Android)
        // On Adreno 615 a single reversed 1:1 blit of an odd-height
        // drawable (e.g. 2011 rows) samples a neighbouring row through
        // the middle of the frame. Give the driver shorter integer spans.
        // Never split a scaled copy, which needs filtering across the joins.
        let banded = same && height > 512 && !height.isMultiple(of: 2)
        #else
        let banded = false
        #endif
        if banded {
            for y in stride(from: 0, to: height, by: 512) {
                let end = min(y + 512, height)
                glBlitFramebuffer(
                    0, GLint(y), GLint(width), GLint(end),
                    0, GLint(height - y), GLint(width), GLint(height - end),
                    GL_COLOR_BUFFER_BIT, GLenum(GL_NEAREST))
            }
        } else {
            glBlitFramebuffer(
                0, 0, GLint(width), GLint(height),
                0, GLint(window.height), GLint(window.width), 0,
                GL_COLOR_BUFFER_BIT, GLenum(same ? GL_NEAREST : GL_LINEAR))
        }
        glBindFramebuffer(GL_FRAMEBUFFER, 0)
        glViewport(0, 0, GLsizei(window.width), GLsizei(window.height))
    }
}
