// A single immediate context, driven synchronously by the window's render thread.
package import IsomerMetal
import IsomerD3D11Bindings

private enum BackendError: Error {
    case native(Int32, String), resource(Int32), unsupported, range
}

private func check(_ result: Int32, _ operation: String) throws {
    if result < 0 { throw BackendError.native(result, operation) }
}

package final class D3D11MetalBackend: MetalBackend {
    package let name = "Direct3D 11"
    package var shaderLanguage: ShaderLanguage { .hlsl }
    package var performsAtOnce: Bool { true }
    package let capabilities = MetalCapabilities(
        textureSampleCounts: [1], maxBufferLength: 128 * 1024 * 1024, maxThreadgroupMemoryLength: 0,
        maxThreadgroupWidth: 0, maxThreadgroupHeight: 0, maxThreadgroupDepth: 0,
        maxTotalThreadsPerThreadgroup: 0, bufferOffsetAlignment: 256, maxVertexBuffers: 31,
        maxFragmentBuffers: 31, baseVertexAndInstance: false)
    private let device: Handle
    private let size: () -> (Int, Int)?
    private let stream = RenderStream()
    private var buffers: [Int32: [UInt8]] = [:]
    private var uploaded = Set<Int32>()
    private var textureLengths: [Int32: Int] = [:]
    private var samplers = Set<Int32>()
    package private(set) var failures = 0
    package private(set) var presentedFrames: UInt64 = 0

    package init?(window: UnsafeMutableRawPointer? = nil, forceWarp: Bool = false,
                  size: @escaping () -> (Int, Int)? = { nil }) {
        guard let d = iso_d3d_create(window, forceWarp ? 1 : 0) else { return nil }
        device = d
        self.size = size
    }

    deinit { iso_d3d_release(device) }

    package func drawableSize(surface: Int32) -> (width: Int, height: Int)? {
        guard surface == 1, let (w, h) = size(), (1...16384).contains(w), (1...16384).contains(h) else { return nil }
        return (w, h)
    }

    package func perform(_ commands: [UInt8], completion: ((MetalReadback) -> Void)?) {
        var result = MetalReadback()
        do {
            try stream.perform(commands) { try execute($0, reads: &result) }
            if completion != nil { try check(iso_d3d_finish(device), "completion") }
        } catch {
            // ClearState unbinds any partial pass. An immediate context cannot
            // undo earlier draws, so stop here without presenting this pass.
            iso_d3d_end(device)
            failures += 1
            if failures.nonzeroBitCount == 1 {
                print("IsomerMetal (Direct3D 11), submission failure #\(failures): \(error)")
            }
            result = MetalReadback()
        }
        if buffers.removeValue(forKey: -2) != nil {
            uploaded.remove(-2)
            iso_d3d_destroy(device, -2)
        }
        completion?(result)
    }

    private func execute(_ action: RenderAction, reads: inout MetalReadback) throws {
        switch action {
        case let .shader(id, stage, source):
            let count = Int32(source.utf8.count)
            try source.withCString { try check(iso_d3d_shader(device, id, stage, $0, count), "shader") }
        case let .pipeline(id, p):
            let color = p.colors[0]
            try check(iso_d3d_pipeline(device, id, p.vertex, p.fragment, color.blend ? color.srcRGB : 0), "pipeline")
        case let .bind(register, id, offset):
            try bind(register, id, offset)
        case let .command(command):
            try execute(command, reads: &reads)
        }
    }

    private func bind(_ register: D3DRegister, _ id: Int32, _ offset: Int32) throws {
        let stage = register.stage, slot = register.slot
        switch register.bank {
        case .sampler:
            guard samplers.contains(id) else { throw BackendError.resource(id) }
            try check(iso_d3d_sampler(device, stage, slot), "sampler")
        case .shaderResource where slot >= 32:
            try check(iso_d3d_sample(device, stage, slot, id), "sample")
        case .shaderResource:
            guard let bytes = buffers[id] else { throw BackendError.resource(id) }
            if !uploaded.contains(id) {
                try bytes.withUnsafeBytes {
                    try check(iso_d3d_buffer(device, id, $0.baseAddress, Int32($0.count)), "upload")
                }
                uploaded.insert(id)
            }
            try check(iso_d3d_storage(device, stage, slot, id, offset), "storage")
        case .constant:
            guard let bytes = buffers[id], Int(offset) + 64 <= bytes.count else { throw BackendError.resource(id) }
            try bytes.withUnsafeBytes {
                try check(iso_d3d_constant(device, stage, slot, $0.baseAddress! + Int(offset), 64), "matrix")
            }
        }
    }

    private func texture(_ id: Int32, _ width: Int32, _ height: Int32, _ format: Int32) throws {
        guard (1...16384).contains(width), (1...16384).contains(height) else { throw BackendError.range }
        try check(iso_d3d_texture(device, id, width, height, format), "texture")
        textureLengths[id] = Int(width) * Int(height) * 4
    }

    private func execute(_ command: MetalCommand, reads: inout MetalReadback) throws {
        switch command {
        case let .destroy(id):
            // IsomerDevice.makeID allocates one namespace for every resource.
            // A pipeline owns copies of its shader COM references.
            buffers[id] = nil
            uploaded.remove(id)
            textureLengths[id] = nil
            samplers.remove(id)
            iso_d3d_destroy(device, id)
        case let .createBuffer(id, length, _):
            guard length > 0, Int(length) <= capabilities.maxBufferLength else { throw BackendError.range }
            buffers[id] = [UInt8](repeating: 0, count: Int(length))
        case let .writeBuffer(id, offset, bytes):
            let start = Int(offset), end = start + bytes.count
            guard start >= 0, let count = buffers[id]?.count, end <= count else { throw BackendError.range }
            buffers[id]?.replaceSubrange(start..<end, with: bytes)
            uploaded.remove(id)
        case let .writeArena(bytes):
            buffers[-2] = bytes
            uploaded.remove(-2)
        case let .createTexture(id, type, format, w, h, depth, layers, levels, samples, _):
            guard type == 2, depth == 1, layers == 1, levels == 1, samples == 1 else { throw BackendError.unsupported }
            try texture(id, w, h, format)
        case let .writeTexture(id, level, slice, x, y, z, w, h, depth, pitch, _, bytes):
            guard level == 0, slice == 0, z == 0, depth == 1 else { throw BackendError.unsupported }
            try bytes.withUnsafeBytes {
                try check(iso_d3d_write(device, id, x, y, w, h, pitch, $0.baseAddress, Int32($0.count)), "write")
            }
        case let .createSampler(id, min, mag, mip, s, t, r, compare, anisotropy, low, high, normalized):
            guard min == 1, mag == 1, mip == 0, s == 0, t == 0, r == 0, compare == -1,
                  anisotropy == 1, low == 0, high >= 0, normalized else { throw BackendError.unsupported }
            samplers.insert(id)
        case let .acquireDrawable(surface, id, format):
            guard let (w, h) = drawableSize(surface: surface) else { throw BackendError.resource(surface) }
            try texture(id, Int32(w), Int32(h), format)
        case let .beginRenderPass(colors, _, _, w, h):
            let c = colors[0], v = c.clear
            try check(iso_d3d_begin(device, c.texture, w, h, c.load == 2 ? 1 : 0,
                                    v.red, v.green, v.blue, v.alpha), "begin")
        case let .setRenderPipeline(id):
            try check(iso_d3d_use(device, id), "use")
        case let .setScissor(x, y, w, h):
            guard x >= 0, y >= 0, w >= 0, h >= 0, x <= Int32.max - w, y <= Int32.max - h
            else { throw BackendError.range }
            iso_d3d_scissor(device, x, y, x + w, y + h)
        case let .setViewport(x, y, w, h, near, far):
            iso_d3d_viewport(device, x, y, w, h, near, far)
        case let .draw(_, start, count, instances, base):
            iso_d3d_draw(device, start, count, instances, base)
        case .endEncoding:
            iso_d3d_end(device)
        case let .readTexture(id, slice, level):
            guard let length = textureLengths[id], slice == 0, level == 0 else { throw BackendError.resource(id) }
            var bytes = [UInt8](repeating: 0, count: length)
            try bytes.withUnsafeMutableBytes {
                try check(iso_d3d_read(device, id, $0.baseAddress, Int32(length)), "read")
            }
            reads.items.append(.init(id: id, slice: 0, level: 0, bytes: bytes))
        case let .present(surface, id):
            guard surface == 1 else { throw BackendError.resource(surface) }
            let status = iso_d3d_present(device, id)
            try check(status, "present")
            // DXGI_STATUS_OCCLUDED succeeds without pacing the host loop.
            if status == 0 { presentedFrames &+= 1 }
        default:
            throw BackendError.unsupported
        }
    }
}
