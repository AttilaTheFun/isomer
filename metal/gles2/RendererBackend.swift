// Renderer-only fallback for contexts without ES 3.1 storage buffers.
// No app installs this as its default device. The renderer's six translated
// programs select the three fixed ES 2 attribute layouts. The EGL host
// makes the window current and swaps after the render callback.
import Foundation
import IsomerGLES2Drawing
import IsomerMetal
package import Metal

private enum Failure: Error { case unsupported, resource, pass, range }

private struct Pipeline: Decodable {
    let vertex, fragment: Int32
}

private struct Entry: Decodable {
    let entry: String
}

private enum Program: String {
    case tex, color, rect
    var stride: Int {
        switch self {
        case .tex: return 4
        case .color: return 6
        case .rect: return 12
        }
    }
}

private struct Pass {
    var program: Program?
    var vertices: (Int32, Int32)?
    var matrix: (Int32, Int32)?
    var texture: Int32?
    var sampler: Int32?
}

private final class RendererBackend: MetalBackend {
    let name = "OpenGL ES 2 renderer fallback"
    let capabilities = MetalCapabilities(
        textureSampleCounts: [1], maxBufferLength: 128 * 1024 * 1024, maxThreadgroupMemoryLength: 0,
        maxThreadgroupWidth: 0, maxThreadgroupHeight: 0, maxThreadgroupDepth: 0,
        maxTotalThreadsPerThreadgroup: 0, bufferOffsetAlignment: 256, maxVertexBuffers: 2,
        maxFragmentBuffers: 0, baseVertexAndInstance: false)
    let size: (Int32) -> (Int, Int)?
    private let gl = GLES2Drawing()
    private var shaders: [Int32: String] = [:]
    private var pipelines: [Int32: Program] = [:]
    private var buffers: [Int32: [UInt8]] = [:]
    private var images: [Int32: (Int32, Int32)] = [:]
    private var textures: [Int32: UInt32] = [:]
    private var samplers = Set<Int32>()
    private var drawables: [Int32: Int32] = [:]
    private var failures = 0

    init(size: @escaping (Int32) -> (Int, Int)?) { self.size = size }

    func drawableSize(surface: Int32) -> (width: Int, height: Int)? { size(surface) }

    func perform(_ commands: [UInt8], completion: ((MetalReadback) -> Void)?) {
        var reader = MetalCommandReader(commands)
        var pass: Pass?
        do {
            while let command = try reader.next() {
                if var active = pass {
                    if case .endEncoding = command {
                        gl.clearScissor()
                        pass = nil
                    } else {
                        try encode(command, into: &active)
                        pass = active
                    }
                } else if case let .beginRenderPass(colors, depth, stencil, w, h) = command {
                    // MetalFrameSurface clears once and stores for EGL presentation.
                    // Reject load passes until the fallback supports compositing.
                    guard colors.count == 1, let c = colors.first, drawables[c.texture] != nil,
                          c.load == 2, c.store == 1, c.resolveTexture == -1, depth.texture == -1,
                          stencil.texture == -1, w > 0, h > 0 else { throw Failure.pass }
                    gl.beginFrame(width: w, height: h, red: c.clear.red, green: c.clear.green,
                                  blue: c.clear.blue, alpha: c.clear.alpha)
                    pass = Pass()
                } else {
                    try resource(command)
                }
            }
            if pass != nil { throw Failure.pass }
        } catch {
            gl.clearScissor()
            failures += 1
            if failures.nonzeroBitCount == 1 { print("ES 2 renderer submission #\(failures) failed: \(error)") }
        }
        buffers[-2] = nil
        completion?(MetalReadback())
    }

    private func resource(_ command: MetalCommand) throws {
        switch command {
        case let .createShader(id, _, json):
            // WGSL reflection preserves these entry names. No generated
            // shader text is compiled on an ES 2 device.
            shaders[id] = try JSONDecoder().decode(Entry.self, from: Data(json.utf8)).entry
        case let .createRenderPipeline(id, json):
            let p = try JSONDecoder().decode(Pipeline.self, from: Data(json.utf8))
            guard let vs = shaders[p.vertex], vs.hasSuffix("_vs"),
                  let program = Program(rawValue: String(vs.dropLast(3))),
                  shaders[p.fragment] == program.rawValue + "_fs" else { throw Failure.unsupported }
            pipelines[id] = program
        case let .createSampler(id, min, mag, mip, s, t, r, compare, anisotropy, _, _, normalized):
            guard min == 1, mag == 1, mip == 0, s == 0, t == 0, r == 0, compare == -1,
                  anisotropy == 1, normalized else { throw Failure.unsupported }
            samplers.insert(id)
        case let .createTexture(id, type, format, w, h, depth, layers, levels, samples, _):
            guard type == 2, format == 70, w > 0, h > 0, w <= 16384, h <= 16384,
                  depth == 1, layers == 1, levels == 1, samples == 1 else { throw Failure.unsupported }
            images[id] = (w, h)
        // MetalDrawingPipelines uploads a new, tightly packed RGBA8 image
        // in full. Partial atlas updates will require glTexSubImage2D.
        case let .writeTexture(id, level, slice, x, y, z, w, h, depth, pitch, _, bytes):
            guard let image = images[id], image == (w, h), x == 0, y == 0, z == 0, depth == 1,
                  level == 0, slice == 0, pitch == w * 4 else { throw Failure.range }
            let handle = gl.makeTexture(width: Int(w), height: Int(h), rgba: bytes)
            guard handle != 0 else { throw Failure.resource }
            if let old = textures.updateValue(handle, forKey: id) { gl.destroyTexture(old) }
        case let .createBuffer(id, length, _):
            guard length > 0, Int(length) <= capabilities.maxBufferLength else { throw Failure.range }
            buffers[id] = [UInt8](repeating: 0, count: Int(length))
        case let .writeBuffer(id, offset, bytes):
            let start = Int(offset), end = start + bytes.count
            guard start >= 0, let length = buffers[id]?.count, end <= length else { throw Failure.range }
            buffers[id]?.replaceSubrange(start..<end, with: bytes)
        case let .writeArena(bytes):
            buffers[-2] = bytes
        case let .acquireDrawable(surface, texture, format):
            guard format == 80 else { throw Failure.unsupported }
            drawables[texture] = surface
        case let .present(surface, texture):
            guard drawables[texture] == surface else { throw Failure.resource }
        case let .destroy(id):
            if let old = textures.removeValue(forKey: id) { gl.destroyTexture(old) }
            shaders[id] = nil
            pipelines[id] = nil
            images[id] = nil
            buffers[id] = nil
            drawables[id] = nil
            samplers.remove(id)
        default: throw Failure.unsupported
        }
    }

    private func floats(_ binding: (Int32, Int32)?, count: Int) throws -> [Float] {
        guard let (id, offset) = binding, let bytes = buffers[id], offset >= 0,
              offset % 4 == 0, Int(offset) + 4 * count <= bytes.count else { throw Failure.range }
        return bytes.withUnsafeBytes { raw in
            Array(unsafeUninitializedCapacity: count) { output, initialized in
                UnsafeMutableRawBufferPointer(output).copyMemory(from:
                    UnsafeRawBufferPointer(rebasing: raw[Int(offset)..<(Int(offset) + count * 4)]))
                initialized = count
            }
        }
    }

    private func encode(_ command: MetalCommand, into pass: inout Pass) throws {
        switch command {
        case let .setRenderPipeline(id):
            guard let p = pipelines[id] else { throw Failure.resource }
            pass.program = p
        case let .setBuffer(0, 0, id, offset): pass.vertices = (id, offset)
        case let .setBuffer(0, 1, id, offset): pass.matrix = (id, offset)
        case let .setTexture(1, 0, id): pass.texture = id
        case let .setSampler(1, 0, id): pass.sampler = id
        case let .setScissor(x, y, w, h):
            guard x >= 0, y >= 0, w >= 0, h >= 0, y <= Int32.max - h else { throw Failure.range }
            gl.setScissor(x: x, y: y, width: w, height: h)
        // MetalDrawingPass expands instances into triangle lists starting
        // at vertex zero. Reject ranges into shared buffers for now.
        case let .draw(3, 0, count, 1, 0):
            guard let p = pass.program, count > 0 else { throw Failure.pass }
            let matrix = try floats(pass.matrix, count: 16)
            let vertices = try floats(pass.vertices, count: Int(count) * p.stride)
            switch p {
            case .tex:
                guard let id = pass.texture, let texture = textures[id],
                      let sampler = pass.sampler, samplers.contains(sampler) else { throw Failure.resource }
                gl.drawTextured(vertices: vertices, texture: texture, transform: matrix)
            case .color: gl.drawColor(vertices: vertices, transform: matrix)
            case .rect: gl.drawRects(vertices: vertices, transform: matrix)
            }
        default: throw Failure.unsupported
        }
    }
}

// This restricted device is never the process default.
package func makeGLES2RendererDevice(size: @escaping (Int32) -> (Int, Int)?) -> any MTLDevice {
    _isomerPrivateDevice(backend: RendererBackend(size: size))
}
