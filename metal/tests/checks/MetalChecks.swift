import IsomerMetalDrawing
// Isomer's Metal end to end, on whichever backend the platform connected:
// a compute kernel whose results come back to the CPU, an offscreen render
// read back pixel by pixel, a texture written with replace(region:) and
// sampled, the renderer's drawing pipelines. Each check reports "ok …"
// or "FAIL …"; "done" ends the run, once every command buffer's completion
// has reported. The web's check (metal/tests/web) runs them on WebGPU and
// adds its canvas; OpenGL ES's (metal/gles/tests) runs them headless.

import Metal

nonisolated(unsafe) private var reportLine: (String) -> Void = { print($0) }
nonisolated(unsafe) private var pending = 0

/// Reports a line of the run.
public func metalCheckReport(_ line: String) {
    reportLine(line)
}

private func report(_ line: String) {
    reportLine(line)
}

/// Reports "ok name" when the condition holds, else "FAIL name detail".
public func metalCheckExpect(_ condition: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    report(condition ? "ok \(name)" : "FAIL \(name) \(detail())")
}

private func expect(_ condition: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    metalCheckExpect(condition, name, detail())
}

private func begin() {
    pending += 1
}

private func end() {
    pending -= 1
    if pending == 0 { report("done") }
}

/// Runs the checks on the default device, reporting each line to `report`;
/// `also` runs the platform's own checks after them (synchronous ones).
public func runMetalChecks(
    report newReport: @escaping (String) -> Void,
    also: (any MTLDevice, any MTLCommandQueue) throws -> Void = { _, _ in }
) {
    reportLine = newReport
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
        report("FAIL no Metal device")
        report("done")
        return
    }
    report("device \(device.name)")
    begin()
    do {
        try checkCompute(device, queue)
        try checkRender(device, queue)
        try checkInstanceStepping(device, queue)
        try checkTexture(device, queue)
        checkRenderer(device, queue)
        try also(device, queue)
    } catch {
        report("FAIL \(error)")
    }
    end()
}

private func checkCompute(_ device: any MTLDevice, _ queue: any MTLCommandQueue) throws {
    let library = try device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;

        kernel void add_arrays(device const float* a [[buffer(0)]],
                               device const float* b [[buffer(1)]],
                               device float* result [[buffer(2)]],
                               constant float &scale [[buffer(3)]],
                               uint index [[thread_position_in_grid]]) {
            result[index] = (a[index] + b[index]) * scale;
        }
        """, options: nil)
    guard let function = library.makeFunction(name: "add_arrays") else {
        report("FAIL compute: no function")
        return
    }
    let pipeline = try device.makeComputePipelineState(function: function)
    let count = 1000
    let a = (0..<count).map { Float($0) }
    let b = (0..<count).map { Float($0 * 2) }
    let bufferA = a.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)! }
    let bufferB = b.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)! }
    let result = device.makeBuffer(length: count * 4, options: .storageModeShared)!
    let commandBuffer = queue.makeCommandBuffer()!
    let encoder = commandBuffer.makeComputeCommandEncoder()!
    encoder.setComputePipelineState(pipeline)
    encoder.setBuffer(bufferA, offset: 0, index: 0)
    encoder.setBuffer(bufferB, offset: 0, index: 1)
    encoder.setBuffer(result, offset: 0, index: 2)
    var scale: Float = 0.5
    encoder.setBytes(&scale, length: 4, index: 3)
    encoder.dispatchThreads(MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
    encoder.endEncoding()
    begin()
    commandBuffer.addCompletedHandler { buffer in
        let values = result.contents().bindMemory(to: Float.self, capacity: count)
        var wrong = 0
        for i in 0..<count where values[i] != Float(i) * 1.5 { wrong += 1 }
        expect(wrong == 0, "compute: 1000 sums come back", "\(wrong) wrong, [999] = \(values[999])")
        expect(buffer.status == .completed, "compute: status completed")
        end()
    }
    commandBuffer.commit()
}

private func readPixels(_ texture: any MTLTexture) -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
    pixels.withUnsafeMutableBytes {
        texture.getBytes($0.baseAddress!, bytesPerRow: texture.width * 4,
                         from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
    }
    return pixels
}

private func pixel(_ pixels: [UInt8], _ width: Int, _ x: Int, _ y: Int) -> [UInt8] {
    let i = (y * width + x) * 4
    return Array(pixels[i..<i + 4])
}

private func checkRender(_ device: any MTLDevice, _ queue: any MTLCommandQueue) throws {
    let library = try device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;

        struct VertexIn {
            float2 position [[attribute(0)]];
            float4 color [[attribute(1)]];
        };

        struct VertexOut {
            float4 position [[position]];
            float4 color;
        };

        vertex VertexOut vertex_main(VertexIn in [[stage_in]], constant float2 &offset [[buffer(1)]]) {
            VertexOut out;
            out.position = float4(in.position + offset, 0, 1);
            out.color = in.color;
            return out;
        }

        fragment float4 fragment_main(VertexOut in [[stage_in]]) {
            return in.color;
        }
        """, options: nil)
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = library.makeFunction(name: "vertex_main")
    descriptor.fragmentFunction = library.makeFunction(name: "fragment_main")
    descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
    let vertexDescriptor = MTLVertexDescriptor()
    vertexDescriptor.attributes[0].format = .float2
    vertexDescriptor.attributes[0].offset = 0
    vertexDescriptor.attributes[0].bufferIndex = 0
    vertexDescriptor.attributes[1].format = .float4
    vertexDescriptor.attributes[1].offset = 8
    vertexDescriptor.attributes[1].bufferIndex = 0
    vertexDescriptor.layouts[0].stride = 24
    descriptor.vertexDescriptor = vertexDescriptor
    let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)

    // The left half red, over a blue clear.
    let vertices: [Float] = [
        -1, -1, 1, 0, 0, 1,
        0, -1, 1, 0, 0, 1,
        -1, 1, 1, 0, 0, 1,
        0, -1, 1, 0, 0, 1,
        0, 1, 1, 0, 0, 1,
        -1, 1, 1, 0, 0, 1,
    ]
    let vertexBuffer = vertices.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: [])! }
    let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 64, height: 64, mipmapped: false)
    textureDescriptor.usage = [.renderTarget, .shaderRead]
    let target = device.makeTexture(descriptor: textureDescriptor)!

    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 1, alpha: 1)
    let commandBuffer = queue.makeCommandBuffer()!
    let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)!
    encoder.setRenderPipelineState(pipeline)
    encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
    var offset: (Float, Float) = (0, 0)
    encoder.setVertexBytes(&offset, length: 8, index: 1)
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
    encoder.endEncoding()
    let blit = commandBuffer.makeBlitCommandEncoder()!
    blit.synchronize(resource: target)
    blit.endEncoding()
    begin()
    commandBuffer.addCompletedHandler { _ in
        let pixels = readPixels(target)
        expect(pixel(pixels, 64, 16, 32) == [255, 0, 0, 255], "render: left half red", "\(pixel(pixels, 64, 16, 32))")
        expect(pixel(pixels, 64, 48, 32) == [0, 0, 255, 255], "render: right half the clear color", "\(pixel(pixels, 64, 48, 32))")
        end()
    }
    commandBuffer.commit()
}

/// Four vertices and four instances keep both streams in range even
/// if a backend accidentally applies the wrong stepping mode.
private func checkInstanceStepping(_ device: any MTLDevice, _ queue: any MTLCommandQueue) throws {
    let library = try device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;

        struct VertexIn {
            float2 position [[attribute(0)]];
            float2 offset [[attribute(1)]];
            float4 color [[attribute(2)]];
        };
        struct VertexOut {
            float4 position [[position]];
            float4 color;
        };
        vertex VertexOut bands(VertexIn in [[stage_in]]) {
            VertexOut out;
            out.position = float4(in.position + in.offset, 0, 1);
            out.color = in.color;
            return out;
        }
        fragment float4 solid(VertexOut in [[stage_in]]) {
            return in.color;
        }
        """, options: nil)
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = library.makeFunction(name: "bands")
    descriptor.fragmentFunction = library.makeFunction(name: "solid")
    descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
    let layout = MTLVertexDescriptor()
    layout.attributes[0].format = .float2
    layout.attributes[0].bufferIndex = 0
    layout.layouts[0].stride = 8
    layout.layouts[0].stepFunction = .perVertex
    layout.layouts[0].stepRate = 1
    layout.attributes[1].format = .float2
    layout.attributes[1].bufferIndex = 1
    layout.attributes[2].format = .float4
    layout.attributes[2].offset = 8
    layout.attributes[2].bufferIndex = 1
    layout.layouts[1].stride = 24
    layout.layouts[1].stepFunction = .perInstance
    layout.layouts[1].stepRate = 1
    descriptor.vertexDescriptor = layout
    let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)

    // Only the rate changes. Check both pipeline creation paths.
    layout.layouts[0].stepRate = 2
    begin()
    device.makeRenderPipelineState(descriptor: descriptor) { state, error in
        defer { end() }
        let message = error.map { String(describing: $0) } ?? ""
        expect(state == nil && message.contains("buffer 0") && message.contains("stepRate") && message.contains("got 2"),
               "per-vertex stepRate 2 reports buffer 0 to completion", message)
    }
    layout.layouts[0].stepRate = 1
    #if os(WASI)
    layout.layouts[1].stepRate = 2
    do {
        _ = try device.makeRenderPipelineState(descriptor: descriptor)
        expect(false, "WebGPU rejects per-instance stepRate 2")
    } catch {
        let message = String(describing: error)
        expect(message.contains("buffer 1") && message.contains("stepRate") && message.contains("got 2"),
               "WebGPU rejects per-instance stepRate 2", message)
    }
    layout.layouts[1].stepRate = 1
    #endif

    let positions: [Float] = [-0.25, -0.5, 0.25, -0.5, -0.25, 0.5, 0.25, 0.5]
    let instances: [Float] = [
        -0.75, 0, 1, 0, 0, 1,
        -0.25, 0, 0, 1, 0, 1,
         0.25, 0, 0, 0, 1, 1,
         0.75, 0, 1, 1, 1, 1,
    ]
    let vertices = positions.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: [])! }
    let bands = instances.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: [])! }
    let texture = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 8, height: 4, mipmapped: false)
    texture.usage = .renderTarget
    let target = device.makeTexture(descriptor: texture)!
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 0, blue: 1, alpha: 1)
    let commandBuffer = queue.makeCommandBuffer()!
    let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)!
    encoder.setRenderPipelineState(pipeline)
    encoder.setVertexBuffer(vertices, offset: 0, index: 0)
    encoder.setVertexBuffer(bands, offset: 0, index: 1)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 4)
    encoder.endEncoding()
    let blit = commandBuffer.makeBlitCommandEncoder()!
    blit.synchronize(resource: target)
    blit.endEncoding()
    begin()
    commandBuffer.addCompletedHandler { buffer in
        defer { end() }
        let check = "per-vertex positions and per-instance offsets and colors"
        guard buffer.status == .completed else {
            expect(false, check, "command buffer status \(buffer.status)")
            return
        }
        let pixels = readPixels(target)
        let clear: [UInt8] = [255, 0, 255, 255]
        let colors: [[UInt8]] = [[255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255], [255, 255, 255, 255]]
        for y in 0..<4 {
            for x in 0..<8 {
                let expected = y == 0 || y == 3 ? clear : colors[x / 2]
                let actual = pixel(pixels, 8, x, y)
                if actual != expected {
                    expect(false, check, "at (\(x), \(y)) expected \(expected), got \(actual)")
                    return
                }
            }
        }
        expect(true, check)
    }
    commandBuffer.commit()
}

private func checkTexture(_ device: any MTLDevice, _ queue: any MTLCommandQueue) throws {
    let library = try device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;

        struct QuadOut {
            float4 position [[position]];
            float2 uv;
        };

        vertex QuadOut quad_vs(uint vid [[vertex_id]]) {
            float2 p = float2((vid << 1) & 2, vid & 2);
            QuadOut out;
            out.position = float4(p * 2.0 - 1.0, 0, 1);
            out.uv = float2(p.x, 1.0 - p.y);
            return out;
        }

        fragment float4 quad_fs(QuadOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
            constexpr sampler s(filter::nearest, address::clamp_to_edge);
            return tex.sample(s, in.uv);
        }
        """, options: nil)
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = library.makeFunction(name: "quad_vs")
    descriptor.fragmentFunction = library.makeFunction(name: "quad_fs")
    descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
    let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)

    let source = device.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 2, height: 2, mipmapped: false))!
    let texels: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255]
    texels.withUnsafeBytes { source.replace(region: MTLRegionMake2D(0, 0, 2, 2), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 8) }
    let targetDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 4, height: 4, mipmapped: false)
    targetDescriptor.usage = .renderTarget
    let target = device.makeTexture(descriptor: targetDescriptor)!

    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    let commandBuffer = queue.makeCommandBuffer()!
    let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)!
    encoder.setRenderPipelineState(pipeline)
    encoder.setFragmentTexture(source, index: 0)
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    encoder.endEncoding()
    let blit = commandBuffer.makeBlitCommandEncoder()!
    blit.synchronize(resource: target)
    blit.endEncoding()
    begin()
    commandBuffer.addCompletedHandler { _ in
        let pixels = readPixels(target)
        expect(pixel(pixels, 4, 0, 0) == [255, 0, 0, 255], "texture: top left red", "\(pixel(pixels, 4, 0, 0))")
        expect(pixel(pixels, 4, 3, 0) == [0, 255, 0, 255], "texture: top right green", "\(pixel(pixels, 4, 3, 0))")
        expect(pixel(pixels, 4, 0, 3) == [0, 0, 255, 255], "texture: bottom left blue", "\(pixel(pixels, 4, 0, 3))")
        expect(pixel(pixels, 4, 3, 3) == [255, 255, 255, 255], "texture: bottom right white", "\(pixel(pixels, 4, 3, 3))")
        end()
    }
    commandBuffer.commit()
}

/// Use the same pipelines, vertex layout and draw call as the renderer.
private func checkRenderer(_ device: any MTLDevice, _ queue: any MTLCommandQueue) {
    guard let pipelines = MetalDrawingPipelines(device: device) else {
        expect(false, "renderer pipeline creation")
        return
    }
    expect(pipelines.makeRGBA8Texture(width: 2, height: 1, rgba: [0, 0, 0, 0]) == nil,
           "renderer rejects short texture uploads")
    guard let texture = pipelines.makeRGBA8Texture(width: 2, height: 2, rgba: [
        0, 0, 255, 255, 0, 0, 255, 255,
        0, 0, 255, 255, 0, 0, 255, 255,
    ]) else {
        expect(false, "renderer texture allocation")
        return
    }
    let targetDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 32, height: 32, mipmapped: false)
    targetDescriptor.usage = .renderTarget
    let target = device.makeTexture(descriptor: targetDescriptor)!
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)
    let commandBuffer = queue.makeCommandBuffer()!
    let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)!
    let drawing = MetalDrawingPass(pipelines: pipelines, encoder: encoder, targetWidth: 32, targetHeight: 32)
    drawing.setTransform([2.0 / 32, 0, 0, 0, 0, -2.0 / 32, 0, 0, 0, 0, 1, 0, -1, 1, 0, 1])
    drawing.clearScissor()
    drawing.drawColor(vertices: [
        24, 0, 1, 0, 0, 1, 32, 0, 1, 0, 0, 1, 32, 8, 1, 0, 0, 1,
    ])
    drawing.drawTextured(vertices: [
        0, 24, 0, 0, 8, 24, 1, 0, 0, 32, 0, 1,
        8, 24, 1, 0, 8, 32, 1, 1, 0, 32, 0, 1,
    ], texture: texture)
    drawing.drawRects(instances: [8, 8, 16, 16, 2, 0, 0, 1, 0, 1, 0])
    encoder.endEncoding()
    let blit = commandBuffer.makeBlitCommandEncoder()!
    blit.synchronize(resource: target)
    blit.endEncoding()
    begin()
    commandBuffer.addCompletedHandler { _ in
        let pixels = readPixels(target)
        // The target returns BGRA bytes.
        expect(pixel(pixels, 32, 30, 2) == [0, 0, 255, 255], "renderer triangle: red")
        expect(pixel(pixels, 32, 3, 28) == [255, 0, 0, 255], "renderer texture: blue")
        expect(pixel(pixels, 32, 16, 16) == [0, 255, 0, 255], "renderer rect: inside green", "\(pixel(pixels, 32, 16, 16))")
        expect(pixel(pixels, 32, 2, 2) == [255, 255, 255, 255], "renderer rect: outside white", "\(pixel(pixels, 32, 2, 2))")
        end()
    }
    commandBuffer.commit()
}
