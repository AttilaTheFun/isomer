// Reads the command stream MetalCommands.swift describes, for a backend
// written in Swift (OpenGL ES's): each command decoded with its operands,
// in the order the stream has them. The JavaScript executor reads the same
// format; the writer is MetalCommandWriter.

/// A render pass's color attachment, as `beginRenderPass` carries it.
public struct MetalColorAttachmentCommand: Sendable, Equatable {
    public var texture: Int32
    public var level: Int32
    public var slice: Int32
    public var depthPlane: Int32
    /// MTLLoadAction's and MTLStoreAction's raw values.
    public var load: Int32
    public var store: Int32
    public var clear: (red: Float, green: Float, blue: Float, alpha: Float)
    public var resolveTexture: Int32
    public var resolveLevel: Int32
    public var resolveSlice: Int32

    public init(
        texture: Int32, level: Int32, slice: Int32, depthPlane: Int32, load: Int32, store: Int32,
        clear: (red: Float, green: Float, blue: Float, alpha: Float), resolveTexture: Int32, resolveLevel: Int32,
        resolveSlice: Int32
    ) {
        self.texture = texture
        self.level = level
        self.slice = slice
        self.depthPlane = depthPlane
        self.load = load
        self.store = store
        self.clear = clear
        self.resolveTexture = resolveTexture
        self.resolveLevel = resolveLevel
        self.resolveSlice = resolveSlice
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.texture == b.texture && a.level == b.level && a.slice == b.slice && a.depthPlane == b.depthPlane
            && a.load == b.load && a.store == b.store && a.clear == b.clear && a.resolveTexture == b.resolveTexture
            && a.resolveLevel == b.resolveLevel && a.resolveSlice == b.resolveSlice
    }
}

/// A render pass's depth or stencil attachment (`texture` -1: none).
public struct MetalDepthStencilAttachmentCommand: Sendable, Equatable {
    public var texture: Int32
    public var level: Int32
    public var slice: Int32
    public var load: Int32
    public var store: Int32
    /// The clear depth (as its float) or stencil value.
    public var clear: Float

    public init(texture: Int32, level: Int32, slice: Int32, load: Int32, store: Int32, clear: Float) {
        self.texture = texture
        self.level = level
        self.slice = slice
        self.load = load
        self.store = store
        self.clear = clear
    }
}

/// Depth and stencil state as `setDepthStencil` carries it: Metal's raw
/// compare functions and stencil operations.
public struct MetalDepthStencilCommand: Sendable, Equatable {
    public struct Face: Sendable, Equatable {
        public var compare: Int32
        public var stencilFailure: Int32
        public var depthFailure: Int32
        public var pass: Int32
        public var readMask: UInt32
        public var writeMask: UInt32

        public init(compare: Int32, stencilFailure: Int32, depthFailure: Int32, pass: Int32, readMask: UInt32, writeMask: UInt32) {
            self.compare = compare
            self.stencilFailure = stencilFailure
            self.depthFailure = depthFailure
            self.pass = pass
            self.readMask = readMask
            self.writeMask = writeMask
        }
    }

    public var depthCompare: Int32
    public var depthWrite: Bool
    public var front: Face
    public var back: Face

    public init(depthCompare: Int32, depthWrite: Bool, front: Face, back: Face) {
        self.depthCompare = depthCompare
        self.depthWrite = depthWrite
        self.front = front
        self.back = back
    }
}

/// One command of the stream.
public enum MetalCommand: Sendable, Equatable {
    case createBuffer(id: Int32, length: Int32, storageMode: Int32)
    case writeBuffer(id: Int32, offset: Int32, bytes: [UInt8])
    case createTexture(
        id: Int32, type: Int32, pixelFormat: Int32, width: Int32, height: Int32, depth: Int32, arrayLength: Int32,
        mipmapLevels: Int32, sampleCount: Int32, usage: Int32)
    case writeTexture(
        id: Int32, level: Int32, slice: Int32, x: Int32, y: Int32, z: Int32, width: Int32, height: Int32, depth: Int32,
        bytesPerRow: Int32, bytesPerImage: Int32, bytes: [UInt8])
    case createSampler(
        id: Int32, minFilter: Int32, magFilter: Int32, mipFilter: Int32, sAddress: Int32, tAddress: Int32,
        rAddress: Int32, compare: Int32, maxAnisotropy: Int32, lodMinClamp: Float, lodMaxClamp: Float,
        normalizedCoordinates: Bool)
    /// The source is in the backend's shader language.
    case createShader(id: Int32, source: String, reflectionJSON: String)
    case createRenderPipeline(id: Int32, descriptorJSON: String)
    case createComputePipeline(id: Int32, shader: Int32)
    case destroy(id: Int32)
    case createTextureView(
        id: Int32, source: Int32, pixelFormat: Int32, textureType: Int32, firstLevel: Int32, levelCount: Int32,
        firstSlice: Int32, sliceCount: Int32)
    case writeArena(bytes: [UInt8])

    case beginRenderPass(
        colors: [MetalColorAttachmentCommand], depth: MetalDepthStencilAttachmentCommand,
        stencil: MetalDepthStencilAttachmentCommand, width: Int32, height: Int32)
    case endEncoding
    case setRenderPipeline(id: Int32)
    /// stage 0 vertex, 1 fragment, 2 compute; buffer -2 is the arena.
    case setBuffer(stage: Int32, index: Int32, buffer: Int32, offset: Int32)
    case setTexture(stage: Int32, index: Int32, texture: Int32)
    case setSampler(stage: Int32, index: Int32, sampler: Int32)
    case setViewport(x: Float, y: Float, width: Float, height: Float, znear: Float, zfar: Float)
    case setScissor(x: Int32, y: Int32, width: Int32, height: Int32)
    case setCullMode(Int32)
    case setFrontFacing(Int32)
    case setDepthStencil(MetalDepthStencilCommand)
    case setBlendColor(red: Float, green: Float, blue: Float, alpha: Float)
    case setStencilReference(front: Int32, back: Int32)
    case draw(primitive: Int32, vertexStart: Int32, vertexCount: Int32, instanceCount: Int32, baseInstance: Int32)
    case drawIndexed(
        primitive: Int32, indexCount: Int32, indexType: Int32, indexBuffer: Int32, indexOffset: Int32,
        instanceCount: Int32, baseVertex: Int32, baseInstance: Int32)
    case setDepthBias(bias: Float, slopeScale: Float, clamp: Float)
    case setTriangleFillMode(Int32)

    case beginComputePass
    case setComputePipeline(id: Int32)
    case dispatch(threadgroups: (Int32, Int32, Int32), threadsPerThreadgroup: (Int32, Int32, Int32), grid: (Int32, Int32, Int32))

    case beginBlitPass
    case copyBufferToBuffer(source: Int32, sourceOffset: Int32, destination: Int32, destinationOffset: Int32, size: Int32)
    case copyBufferToTexture(
        buffer: Int32, offset: Int32, bytesPerRow: Int32, bytesPerImage: Int32, width: Int32, height: Int32,
        depth: Int32, texture: Int32, slice: Int32, level: Int32, x: Int32, y: Int32, z: Int32)
    case copyTextureToBuffer(
        texture: Int32, slice: Int32, level: Int32, x: Int32, y: Int32, z: Int32, width: Int32, height: Int32,
        depth: Int32, buffer: Int32, offset: Int32, bytesPerRow: Int32, bytesPerImage: Int32)
    case copyTextureToTexture(
        source: Int32, sourceSlice: Int32, sourceLevel: Int32, x: Int32, y: Int32, z: Int32, width: Int32,
        height: Int32, depth: Int32, destination: Int32, destinationSlice: Int32, destinationLevel: Int32,
        destinationX: Int32, destinationY: Int32, destinationZ: Int32)
    case fillBuffer(buffer: Int32, offset: Int32, length: Int32, value: Int32)
    case generateMipmaps(texture: Int32)

    case readBuffer(id: Int32)
    case readTexture(id: Int32, slice: Int32, level: Int32)

    case acquireDrawable(surface: Int32, texture: Int32, pixelFormat: Int32)
    case present(surface: Int32, texture: Int32)

    public static func == (a: MetalCommand, b: MetalCommand) -> Bool {
        // Tuples aren't Equatable: compare what the commands write.
        var left = MetalCommandWriter()
        left.write(a)
        var right = MetalCommandWriter()
        right.write(b)
        return left.bytes == right.bytes
    }
}

/// An error in a stream: a command cut short, or an opcode it doesn't know.
public struct MetalCommandError: Error, Sendable, CustomStringConvertible {
    public var description: String
}

/// Reads a stream's commands one at a time.
public struct MetalCommandReader: Sendable {
    private let bytes: [UInt8]
    private var offset = 0

    public init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    public var isAtEnd: Bool { offset >= bytes.count }

    public mutating func next() throws -> MetalCommand? {
        guard !isAtEnd else { return nil }
        let raw = try word()
        guard let opcode = MetalOpcode(rawValue: raw) else {
            throw MetalCommandError(description: "unknown opcode \(raw) at byte \(offset - 4)")
        }
        switch opcode {
        case .createBuffer:
            return .createBuffer(id: try int(), length: try int(), storageMode: try int())
        case .writeBuffer:
            return .writeBuffer(id: try int(), offset: try int(), bytes: try data())
        case .createTexture:
            return .createTexture(
                id: try int(), type: try int(), pixelFormat: try int(), width: try int(), height: try int(),
                depth: try int(), arrayLength: try int(), mipmapLevels: try int(), sampleCount: try int(),
                usage: try int())
        case .writeTexture:
            return .writeTexture(
                id: try int(), level: try int(), slice: try int(), x: try int(), y: try int(), z: try int(),
                width: try int(), height: try int(), depth: try int(), bytesPerRow: try int(),
                bytesPerImage: try int(), bytes: try data())
        case .createSampler:
            return .createSampler(
                id: try int(), minFilter: try int(), magFilter: try int(), mipFilter: try int(), sAddress: try int(),
                tAddress: try int(), rAddress: try int(), compare: try int(), maxAnisotropy: try int(),
                lodMinClamp: try float(), lodMaxClamp: try float(), normalizedCoordinates: try int() != 0)
        case .createShader:
            return .createShader(id: try int(), source: try string(), reflectionJSON: try string())
        case .createRenderPipeline:
            return .createRenderPipeline(id: try int(), descriptorJSON: try string())
        case .createComputePipeline:
            return .createComputePipeline(id: try int(), shader: try int())
        case .destroy:
            return .destroy(id: try int())
        case .createTextureView:
            return .createTextureView(
                id: try int(), source: try int(), pixelFormat: try int(), textureType: try int(),
                firstLevel: try int(), levelCount: try int(), firstSlice: try int(), sliceCount: try int())
        case .writeArena:
            return .writeArena(bytes: try data())
        case .beginRenderPass:
            let count = try int()
            guard count >= 0, count <= 8 else { throw MetalCommandError(description: "\(count) color attachments") }
            var colors: [MetalColorAttachmentCommand] = []
            for _ in 0..<count {
                colors.append(MetalColorAttachmentCommand(
                    texture: try int(), level: try int(), slice: try int(), depthPlane: try int(), load: try int(),
                    store: try int(), clear: (try float(), try float(), try float(), try float()),
                    resolveTexture: try int(), resolveLevel: try int(), resolveSlice: try int()))
            }
            let depth = MetalDepthStencilAttachmentCommand(
                texture: try int(), level: try int(), slice: try int(), load: try int(), store: try int(),
                clear: try float())
            let stencilTexture = try int(), stencilLevel = try int(), stencilSlice = try int()
            let stencilLoad = try int(), stencilStore = try int(), stencilClear = try int()
            let stencil = MetalDepthStencilAttachmentCommand(
                texture: stencilTexture, level: stencilLevel, slice: stencilSlice, load: stencilLoad,
                store: stencilStore, clear: Float(stencilClear))
            return .beginRenderPass(colors: colors, depth: depth, stencil: stencil, width: try int(), height: try int())
        case .endEncoding:
            return .endEncoding
        case .setRenderPipeline:
            return .setRenderPipeline(id: try int())
        case .setBuffer:
            return .setBuffer(stage: try int(), index: try int(), buffer: try int(), offset: try int())
        case .setTexture:
            return .setTexture(stage: try int(), index: try int(), texture: try int())
        case .setSampler:
            return .setSampler(stage: try int(), index: try int(), sampler: try int())
        case .setViewport:
            return .setViewport(
                x: try float(), y: try float(), width: try float(), height: try float(), znear: try float(),
                zfar: try float())
        case .setScissor:
            return .setScissor(x: try int(), y: try int(), width: try int(), height: try int())
        case .setCullMode:
            return .setCullMode(try int())
        case .setFrontFacing:
            return .setFrontFacing(try int())
        case .setDepthStencil:
            let compare = try int(), write = try int() != 0
            func face() throws -> MetalDepthStencilCommand.Face {
                MetalDepthStencilCommand.Face(
                    compare: try int(), stencilFailure: try int(), depthFailure: try int(), pass: try int(),
                    readMask: try word(), writeMask: try word())
            }
            return .setDepthStencil(MetalDepthStencilCommand(depthCompare: compare, depthWrite: write, front: try face(), back: try face()))
        case .setBlendColor:
            return .setBlendColor(red: try float(), green: try float(), blue: try float(), alpha: try float())
        case .setStencilReference:
            return .setStencilReference(front: try int(), back: try int())
        case .draw:
            return .draw(
                primitive: try int(), vertexStart: try int(), vertexCount: try int(), instanceCount: try int(),
                baseInstance: try int())
        case .drawIndexed:
            return .drawIndexed(
                primitive: try int(), indexCount: try int(), indexType: try int(), indexBuffer: try int(),
                indexOffset: try int(), instanceCount: try int(), baseVertex: try int(), baseInstance: try int())
        case .setDepthBias:
            return .setDepthBias(bias: try float(), slopeScale: try float(), clamp: try float())
        case .setTriangleFillMode:
            return .setTriangleFillMode(try int())
        case .beginComputePass:
            return .beginComputePass
        case .setComputePipeline:
            return .setComputePipeline(id: try int())
        case .dispatch:
            return .dispatch(
                threadgroups: (try int(), try int(), try int()),
                threadsPerThreadgroup: (try int(), try int(), try int()),
                grid: (try int(), try int(), try int()))
        case .beginBlitPass:
            return .beginBlitPass
        case .copyBufferToBuffer:
            return .copyBufferToBuffer(
                source: try int(), sourceOffset: try int(), destination: try int(), destinationOffset: try int(),
                size: try int())
        case .copyBufferToTexture:
            return .copyBufferToTexture(
                buffer: try int(), offset: try int(), bytesPerRow: try int(), bytesPerImage: try int(),
                width: try int(), height: try int(), depth: try int(), texture: try int(), slice: try int(),
                level: try int(), x: try int(), y: try int(), z: try int())
        case .copyTextureToBuffer:
            return .copyTextureToBuffer(
                texture: try int(), slice: try int(), level: try int(), x: try int(), y: try int(), z: try int(),
                width: try int(), height: try int(), depth: try int(), buffer: try int(), offset: try int(),
                bytesPerRow: try int(), bytesPerImage: try int())
        case .copyTextureToTexture:
            return .copyTextureToTexture(
                source: try int(), sourceSlice: try int(), sourceLevel: try int(), x: try int(), y: try int(),
                z: try int(), width: try int(), height: try int(), depth: try int(), destination: try int(),
                destinationSlice: try int(), destinationLevel: try int(), destinationX: try int(),
                destinationY: try int(), destinationZ: try int())
        case .fillBuffer:
            return .fillBuffer(buffer: try int(), offset: try int(), length: try int(), value: try int())
        case .generateMipmaps:
            return .generateMipmaps(texture: try int())
        case .readBuffer:
            return .readBuffer(id: try int())
        case .readTexture:
            return .readTexture(id: try int(), slice: try int(), level: try int())
        case .acquireDrawable:
            return .acquireDrawable(surface: try int(), texture: try int(), pixelFormat: try int())
        case .present:
            return .present(surface: try int(), texture: try int())
        }
    }

    /// Every command of the stream.
    public mutating func readAll() throws -> [MetalCommand] {
        var commands: [MetalCommand] = []
        while let command = try next() { commands.append(command) }
        return commands
    }

    // MARK: Words

    private mutating func word() throws -> UInt32 {
        guard offset + 4 <= bytes.count else {
            throw MetalCommandError(description: "the stream ends inside a command (byte \(offset))")
        }
        defer { offset += 4 }
        return UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16
            | UInt32(bytes[offset + 3]) << 24
    }

    private mutating func int() throws -> Int32 {
        Int32(bitPattern: try word())
    }

    private mutating func float() throws -> Float {
        Float(bitPattern: try word())
    }

    private mutating func data() throws -> [UInt8] {
        let count = Int(try int())
        // The bytes and their padding to four: a stream cut inside either is cut.
        let padded = (count + 3) & ~3
        guard count >= 0, offset <= bytes.count - padded else {
            throw MetalCommandError(description: "a \(count)-byte operand past the stream's end (byte \(offset))")
        }
        let value = Array(bytes[offset..<offset + count])
        offset += padded
        return value
    }

    private mutating func string() throws -> String {
        String(decoding: try data(), as: UTF8.self)
    }
}

extension MetalCommandWriter {
    /// Writes a command as the device writes it (what the reader reads).
    public mutating func write(_ command: MetalCommand) {
        func ints(_ values: Int32...) { for value in values { int(value) } }
        switch command {
        case .createBuffer(let id, let length, let mode):
            op(.createBuffer); ints(id, length, mode)
        case .writeBuffer(let id, let offset, let bytes):
            op(.writeBuffer); ints(id, offset); data(bytes)
        case .createTexture(let id, let type, let format, let width, let height, let depth, let layers, let levels, let samples, let usage):
            op(.createTexture); ints(id, type, format, width, height, depth, layers, levels, samples, usage)
        case .writeTexture(let id, let level, let slice, let x, let y, let z, let width, let height, let depth, let row, let image, let bytes):
            op(.writeTexture); ints(id, level, slice, x, y, z, width, height, depth, row, image); data(bytes)
        case .createSampler(let id, let minF, let magF, let mipF, let s, let t, let r, let compare, let aniso, let lodMin, let lodMax, let normalized):
            op(.createSampler); ints(id, minF, magF, mipF, s, t, r, compare, aniso)
            float(lodMin); float(lodMax); bool(normalized)
        case .createShader(let id, let source, let reflection):
            op(.createShader); ints(id); string(source); string(reflection)
        case .createRenderPipeline(let id, let json):
            op(.createRenderPipeline); ints(id); string(json)
        case .createComputePipeline(let id, let shader):
            op(.createComputePipeline); ints(id, shader)
        case .destroy(let id):
            op(.destroy); ints(id)
        case .createTextureView(let id, let source, let format, let type, let firstLevel, let levels, let firstSlice, let slices):
            op(.createTextureView); ints(id, source, format, type, firstLevel, levels, firstSlice, slices)
        case .writeArena(let bytes):
            op(.writeArena); data(bytes)
        case .beginRenderPass(let colors, let depth, let stencil, let width, let height):
            op(.beginRenderPass); ints(Int32(colors.count))
            for color in colors {
                ints(color.texture, color.level, color.slice, color.depthPlane, color.load, color.store)
                float(color.clear.red); float(color.clear.green); float(color.clear.blue); float(color.clear.alpha)
                ints(color.resolveTexture, color.resolveLevel, color.resolveSlice)
            }
            ints(depth.texture, depth.level, depth.slice, depth.load, depth.store); float(depth.clear)
            ints(stencil.texture, stencil.level, stencil.slice, stencil.load, stencil.store, Int32(stencil.clear))
            ints(width, height)
        case .endEncoding:
            op(.endEncoding)
        case .setRenderPipeline(let id):
            op(.setRenderPipeline); ints(id)
        case .setBuffer(let stage, let index, let buffer, let offset):
            op(.setBuffer); ints(stage, index, buffer, offset)
        case .setTexture(let stage, let index, let texture):
            op(.setTexture); ints(stage, index, texture)
        case .setSampler(let stage, let index, let sampler):
            op(.setSampler); ints(stage, index, sampler)
        case .setViewport(let x, let y, let width, let height, let znear, let zfar):
            op(.setViewport); for value in [x, y, width, height, znear, zfar] { float(value) }
        case .setScissor(let x, let y, let width, let height):
            op(.setScissor); ints(x, y, width, height)
        case .setCullMode(let mode):
            op(.setCullMode); ints(mode)
        case .setFrontFacing(let winding):
            op(.setFrontFacing); ints(winding)
        case .setDepthStencil(let state):
            op(.setDepthStencil); ints(state.depthCompare); bool(state.depthWrite)
            for face in [state.front, state.back] {
                ints(face.compare, face.stencilFailure, face.depthFailure, face.pass)
                word(face.readMask); word(face.writeMask)
            }
        case .setBlendColor(let red, let green, let blue, let alpha):
            op(.setBlendColor); for value in [red, green, blue, alpha] { float(value) }
        case .setStencilReference(let front, let back):
            op(.setStencilReference); ints(front, back)
        case .draw(let primitive, let start, let count, let instances, let baseInstance):
            op(.draw); ints(primitive, start, count, instances, baseInstance)
        case .drawIndexed(let primitive, let count, let type, let buffer, let offset, let instances, let baseVertex, let baseInstance):
            op(.drawIndexed); ints(primitive, count, type, buffer, offset, instances, baseVertex, baseInstance)
        case .setDepthBias(let bias, let slope, let clamp):
            op(.setDepthBias); float(bias); float(slope); float(clamp)
        case .setTriangleFillMode(let mode):
            op(.setTriangleFillMode); ints(mode)
        case .beginComputePass:
            op(.beginComputePass)
        case .setComputePipeline(let id):
            op(.setComputePipeline); ints(id)
        case .dispatch(let groups, let threads, let grid):
            op(.dispatch)
            ints(groups.0, groups.1, groups.2, threads.0, threads.1, threads.2, grid.0, grid.1, grid.2)
        case .beginBlitPass:
            op(.beginBlitPass)
        case .copyBufferToBuffer(let source, let sourceOffset, let destination, let destinationOffset, let size):
            op(.copyBufferToBuffer); ints(source, sourceOffset, destination, destinationOffset, size)
        case .copyBufferToTexture(let buffer, let offset, let row, let image, let width, let height, let depth, let texture, let slice, let level, let x, let y, let z):
            op(.copyBufferToTexture); ints(buffer, offset, row, image, width, height, depth, texture, slice, level, x, y, z)
        case .copyTextureToBuffer(let texture, let slice, let level, let x, let y, let z, let width, let height, let depth, let buffer, let offset, let row, let image):
            op(.copyTextureToBuffer); ints(texture, slice, level, x, y, z, width, height, depth, buffer, offset, row, image)
        case .copyTextureToTexture(let source, let sourceSlice, let sourceLevel, let x, let y, let z, let width, let height, let depth, let destination, let destinationSlice, let destinationLevel, let dx, let dy, let dz):
            op(.copyTextureToTexture)
            ints(source, sourceSlice, sourceLevel, x, y, z, width, height, depth, destination, destinationSlice, destinationLevel, dx, dy, dz)
        case .fillBuffer(let buffer, let offset, let length, let value):
            op(.fillBuffer); ints(buffer, offset, length, value)
        case .generateMipmaps(let texture):
            op(.generateMipmaps); ints(texture)
        case .readBuffer(let id):
            op(.readBuffer); ints(id)
        case .readTexture(let id, let slice, let level):
            op(.readTexture); ints(id, slice, level)
        case .acquireDrawable(let surface, let texture, let format):
            op(.acquireDrawable); ints(surface, texture, format)
        case .present(let surface, let texture):
            op(.present); ints(surface, texture)
        }
    }
}
