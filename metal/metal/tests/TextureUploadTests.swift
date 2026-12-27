// Force bands with a tiny budget and inspect the actual command stream.
// Each device owns its recorder, so these tests need neither a GPU nor
// the process-wide default device.
import IsomerMetal
import Metal
import Testing

private class Recorder: MetalBackend {
    let name = "recorder"
    var streams: [[UInt8]] = []
    var completions = 0

    func perform(_ commands: [UInt8], completion: ((MetalReadback) -> Void)?) {
        streams.append(commands)
        if let completion {
            completions += 1
            completion(MetalReadback())
        }
    }

    func drawableSize(surface: Int32) -> (width: Int, height: Int)? { nil }

    func commands() throws -> [MetalCommand] {
        try streams.flatMap { bytes in
            var reader = MetalCommandReader(bytes)
            return try reader.readAll()
        }
    }
}

private final class BatchingRecorder: Recorder, MetalTextureUploadBatching {
    let textureUploadBatchSize: Int
    init(_ limit: Int) { textureUploadBatchSize = limit }
}

private func makeTexture(_ device: any MTLDevice, _ type: MTLTextureType = .type2D) throws -> any MTLTexture {
    let desc = MTLTextureDescriptor()
    desc.pixelFormat = .rgba8Unorm
    desc.textureType = type
    desc.width = 31
    desc.height = 31
    desc.depth = type == .type3D ? 9 : 1
    desc.arrayLength = type == .type2DArray || type == .typeCubeArray ? 2 : 1
    desc.mipmapLevelCount = 3
    desc.usage = [.shaderRead, .renderTarget]
    return try #require(device.makeTexture(descriptor: desc))
}

private func commandBuffer(_ device: any MTLDevice) throws -> any MTLCommandBuffer {
    try #require(device.makeCommandQueue()?.makeCommandBuffer())
}

struct TextureUploadTests {
    // Level one is 15 × 15. Upload only an interior rectangle, with eight
    // bytes between successive pixel rows and two extra rows between images.
    @Test func oddMipWithRowAndImagePadding() throws {
        for (type, slice) in [(MTLTextureType.type2D, 0), (.type2DArray, 1), (.typeCube, 4),
                              (.typeCubeArray, 11), (.type3D, 0)] {
            let backend = BatchingRecorder(64)
            let device = _isomerPrivateDevice(backend: backend)
            let texture = try makeTexture(device, type)
            let z = type == .type3D ? 1 : 0
            let depth = type == .type3D ? 3 : 1
            let region = MTLRegionMake3D(3, 2, z, 7, 13, depth)
            let pitch = 36, image = 15 * pitch
            let bytes = (0..<((depth - 1) * image + 12 * pitch + 28)).map { UInt8(truncatingIfNeeded: $0) }
            bytes.withUnsafeBytes {
                texture.replace(region: region, mipmapLevel: 1, slice: slice, withBytes: $0.baseAddress!,
                                bytesPerRow: pitch, bytesPerImage: image)
            }
            try commandBuffer(device).commit()
            let commands = try backend.commands()
            guard case .createTexture(let id, _, _, _, _, _, _, _, _, _)? = commands.first else {
                Issue.record("Expected the texture before its uploads")
                return
            }
            var expected: [MetalCommand] = []
            for plane in 0..<depth {
                for y in stride(from: 0, to: 13, by: 2) {
                    let height = min(2, 13 - y)
                    let start = plane * image + y * pitch
                    let length = (height - 1) * pitch + 28
                    expected.append(.writeTexture(
                        id: id, level: 1, slice: Int32(slice), x: 3, y: Int32(2 + y), z: Int32(z + plane),
                        width: 7, height: Int32(height), depth: 1, bytesPerRow: 36,
                        bytesPerImage: Int32(height * pitch), bytes: Array(bytes[start..<(start + length)])))
                }
            }
            #expect(Array(commands.dropFirst()) == expected)
            #expect(backend.completions == 1)
        }
    }

    @Test func uploadDuringRenderPass() throws {
        let backend = BatchingRecorder(16)
        let device = _isomerPrivateDevice(backend: backend)
        let destination = try makeTexture(device)
        let texture = try makeTexture(device)
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = destination
        let command = try commandBuffer(device)
        let encoder = try #require(command.makeRenderCommandEncoder(descriptor: descriptor))
        let bytes = [UInt8](repeating: 17, count: 60)
        let buffer = try #require(bytes.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: 4) })
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setVertexTexture(texture, index: 0)
        // A single 20-byte row is wider than the budget. Keep each intact.
        bytes.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, 5, 3), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: 20)
        }
        #expect(backend.streams.count == 3)
        #expect(backend.completions == 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        command.commit()
        #expect(backend.completions == 1)
        let events = try backend.commands().compactMap { command -> String? in
            switch command {
            case .writeBuffer: return "buffer"
            case .writeTexture(_, _, _, _, let y, _, _, _, _, _, _, let bytes):
                #expect(bytes.count == 20)
                return "row \(y)"
            case .beginRenderPass: return "begin"
            case .setBuffer: return "bind buffer"
            case .setTexture: return "bind texture"
            case .draw: return "draw"
            case .endEncoding: return "end"
            default: return nil
            }
        }
        #expect(events == ["buffer", "row 0", "row 1", "row 2", "begin", "bind buffer", "bind texture", "draw", "end"])
    }

    @Test func repeatedWritesKeepTheirOrderAcrossStreams() throws {
        // No single write exceeds the limit. Enough together should
        // trigger an intermediate flush only for the opting-in backend.
        func writes(_ backend: Recorder) throws -> [MetalCommand] {
            let device = _isomerPrivateDevice(backend: backend)
            let texture = try makeTexture(device)
            for i in 0..<12 {
                let bytes = [UInt8](repeating: UInt8(i), count: 256)
                bytes.withUnsafeBytes {
                    texture.replace(region: MTLRegionMake2D(2, 3, 8, 8), mipmapLevel: 0,
                                    withBytes: $0.baseAddress!, bytesPerRow: 32)
                }
            }
            #expect(backend.completions == 0)
            try commandBuffer(device).commit()
            #expect(backend.completions == 1)
            return try backend.commands()
        }
        let normal = Recorder()
        let batched = BatchingRecorder(1024)
        let expected = try writes(normal)
        let actual = try writes(batched)
        #expect(normal.streams.count == 1)
        #expect(batched.streams.count > 1)
        #expect(expected.count == 13)
        #expect(actual == expected)
    }

    @Test func smallWritesStayWithTheirFrames() throws {
        for backend in [Recorder(), BatchingRecorder(4096)] {
            let device = _isomerPrivateDevice(backend: backend)
            let texture = try makeTexture(device)
            let bytes = [UInt8](repeating: 7, count: 16)
            for frame in 0..<100 {
                bytes.withUnsafeBytes {
                    texture.replace(region: MTLRegionMake2D(0, 0, 2, 2), mipmapLevel: 0,
                                    withBytes: $0.baseAddress!, bytesPerRow: 8)
                }
                #expect(backend.streams.count == frame)
                try commandBuffer(device).commit()
            }
            #expect(backend.streams.count == 100)
            #expect(backend.completions == 100)
        }
    }
}
