import IsomerD3D11Bindings
import IsomerMetal
import Testing

@Suite struct D3D11BindingTests {
    @Test func rendererProgramsBindFromTheWire() throws {
        let programs = try MSLTranslator(source: metalDrawingShaders).translateAll(to: .hlsl)
        var writer = MetalCommandWriter()
        for (id, program) in programs.enumerated() {
            writer.write(.createShader(id: Int32(id), source: program.source, reflectionJSON: program.reflectionJSON))
        }
        writer.write(.setBuffer(stage: 0, index: 0, buffer: 7, offset: 12))
        writer.write(.setBuffer(stage: 0, index: 1, buffer: -2, offset: 256))
        writer.write(.setTexture(stage: 1, index: 0, texture: 8))
        writer.write(.setSampler(stage: 1, index: 0, sampler: 9))
        // Must not overwrite the vertex buffer or fragment texture at index 0.
        writer.write(.setBuffer(stage: 1, index: 0, buffer: 10, offset: 0))

        var reader = MetalCommandReader(writer.bytes)
        var shaders: [String: ShaderBindings] = [:]
        var encoder = RenderBindings()
        while let command = try reader.next() {
            if case let .createShader(id, _, reflection) = command {
                shaders[programs[Int(id)].name] = try ShaderBindings(reflectionJSON: reflection)
            } else {
                let handled = try encoder.consume(command)
                #expect(handled)
            }
        }
        #expect(shaders.count == 6)
        for name in ["tex", "color", "rect"] {
            let vertex = try #require(shaders[name + "_vs"])
            let fragment = try #require(shaders[name + "_fs"])
            var actual: [String] = []
            for shader in [vertex, fragment] {
                try encoder.bind(shader) { slot, id, offset in
                    actual.append("\(slot.stage).\(slot.bank).\(slot.slot)=\(id)+\(offset)")
                }
            }
            var expected = ["0.shaderResource.0=7+12", "0.constant.1=-2+256"]
            if name == "tex" { expected += ["1.shaderResource.32=8+0", "1.sampler.0=9+0"] }
            #expect(actual == expected)
        }
    }

    @Test func unbindingCannotReuseAPreviousDrawsTexture() throws {
        let programs = try MSLTranslator(source: metalDrawingShaders).translateAll(to: .hlsl)
        let fragment = try #require(programs.first { $0.name == "tex_fs" })
        let shader = try ShaderBindings(reflectionJSON: fragment.reflectionJSON)
        var encoder = RenderBindings()
        try encoder.consume(.setTexture(stage: 1, index: 0, texture: 3))
        try encoder.consume(.setSampler(stage: 1, index: 0, sampler: 4))
        try encoder.bind(shader) { _, _, _ in }
        try encoder.consume(.setTexture(stage: 1, index: 0, texture: -1))
        #expect(throws: BindingError.missingArgument(stage: 1, index: 0, kind: .texture)) {
            try encoder.bind(shader) { _, _, _ in }
        }
    }

    @Test func bufferAlignmentDependsOnTheActiveShader() throws {
        let programs = try MSLTranslator(source: metalDrawingShaders).translateAll(to: .hlsl)
        let vertex = try #require(programs.first { $0.name == "color_vs" })
        let shader = try ShaderBindings(reflectionJSON: vertex.reflectionJSON)
        var encoder = RenderBindings()
        try encoder.consume(.setBuffer(stage: 0, index: 0, buffer: 7, offset: 12))
        try encoder.consume(.setBuffer(stage: 0, index: 1, buffer: 8, offset: 16))
        #expect(throws: BindingError.misalignedBuffer(stage: 0, index: 1, offset: 16, alignment: 256)) {
            try encoder.bind(shader) { _, _, _ in }
        }
        try encoder.consume(.setBuffer(stage: 0, index: 1, buffer: -2, offset: 256))
        try encoder.bind(shader) { _, _, _ in }
        try encoder.consume(.setBuffer(stage: 0, index: 0, buffer: 7, offset: 13))
        #expect(throws: BindingError.misalignedBuffer(stage: 0, index: 0, offset: 13, alignment: 4)) {
            try encoder.bind(shader) { _, _, _ in }
        }
    }

    @Test func invalidRegistersAndOffsetsFail() throws {
        let reflection = #"{"language":"hlsl","stage":"vertex","entry":"main","bindings":[{"group":0,"index":0,"binding":32,"kind":"read-only-storage"}]}"#
        #expect(throws: BindingError.invalidRegister(stage: 0, slot: 32)) {
            _ = try ShaderBindings(reflectionJSON: reflection)
        }
        var encoder = RenderBindings()
        #expect(throws: BindingError.self) {
            _ = try encoder.consume(.setBuffer(stage: 0, index: 0, buffer: -2, offset: -1))
        }
    }
}

extension D3D11BindingTests {
    @Test func lostDrawableKeepsOnlyPendingResources() {
        let stream = RenderStream()
        let upload = MetalCommand.createBuffer(id: 4, length: 16, storageMode: 0)
        for present in [false, true] {
            var writer = MetalCommandWriter()
            writer.write(.acquireDrawable(surface: 1, texture: 3, pixelFormat: 80))
            writer.write(upload)
            if present { writer.write(.present(surface: 1, texture: 3)) }
            var emitted: [MetalCommand] = []
            #expect(throws: StreamError.invalidPass) {
                try stream.perform(writer.bytes) { action in
                    if case let .command(command) = action {
                        if case .acquireDrawable = command { throw StreamError.invalidPass }
                        emitted.append(command)
                    }
                }
            }
            #expect(emitted == [upload])
        }
    }

    @Test func renderStreamScopesResourcesAndArguments() throws {
        let programs = try MSLTranslator(source: metalDrawingShaders).translateAll(to: .hlsl)
        let stream = RenderStream()
        var setup = MetalCommandWriter()
        for (index, name) in ["color_vs", "color_fs", "tex_vs", "tex_fs"].enumerated() {
            let program = try #require(programs.first { $0.name == name })
            setup.write(.createShader(id: Int32(index), source: program.source, reflectionJSON: program.reflectionJSON))
        }
        for i in 0...1 {
            let descriptor = """
            {"vertex":\(2*i),"fragment":\(2*i+1),"colors":[{"format":80,"blend":true,
            "srcRGB":\(i == 0 ? 4 : 1),"dstRGB":5,"opRGB":0,"srcAlpha":1,"dstAlpha":5,
            "opAlpha":0,"writeMask":15}],"depthFormat":0,"stencilFormat":0,"sampleCount":1,
            "alphaToCoverage":false,"vertexBuffers":[]}
            """
            setup.write(.createRenderPipeline(id: Int32(10 + i), descriptorJSON: descriptor))
        }
        for id in 0...3 { setup.write(.destroy(id: Int32(id))) }
        var factors: [Int32] = []
        try stream.perform(setup.bytes) { action in
            if case let .pipeline(_, descriptor) = action { factors.append(descriptor.colors[0].srcRGB) }
        }
        #expect(factors == [4, 1])

        let color = MetalColorAttachmentCommand(texture: 20, level: 0, slice: 0, depthPlane: 0,
            load: 2, store: 1, clear: (0, 0, 0, 0), resolveTexture: -1, resolveLevel: 0, resolveSlice: 0)
        let none = MetalDepthStencilAttachmentCommand(texture: -1, level: 0, slice: 0, load: 0, store: 0, clear: 0)
        let begin = MetalCommand.beginRenderPass(colors: [color], depth: none, stencil: none, width: 32, height: 32)
        let draw = MetalCommand.draw(primitive: 3, vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
        var frame = MetalCommandWriter()
        frame.write(begin)
        frame.write(.setRenderPipeline(id: 10))
        frame.write(.setBuffer(stage: 0, index: 0, buffer: 30, offset: 12))
        frame.write(.setBuffer(stage: 0, index: 1, buffer: -2, offset: 256))
        frame.write(draw)
        frame.write(.setRenderPipeline(id: 11))
        frame.write(.setTexture(stage: 1, index: 0, texture: 31))
        frame.write(.setSampler(stage: 1, index: 0, sampler: 32))
        frame.write(draw)
        frame.write(.endEncoding)
        frame.write(.present(surface: 1, texture: 20))
        var events: [Int32] = []
        try stream.perform(frame.bytes) { action in
            switch action {
            case let .bind(_, id, _): events.append(id)
            case .command(.draw): events.append(-3)
            case .command(.present): events.append(-4)
            default: break
            }
        }
        #expect(events == [30, -2, -3, 30, -2, 31, 32, -3, -4])

        var next = MetalCommandWriter()
        next.write(begin)
        next.write(.setRenderPipeline(id: 10))
        next.write(draw)
        next.write(.endEncoding)
        #expect(throws: BindingError.missingArgument(stage: 0, index: 0, kind: .buffer)) {
            try stream.perform(next.bytes) { _ in }
        }
        var broken = MetalCommandWriter()
        broken.write(begin)
        #expect(throws: StreamError.invalidPass) { try stream.perform(broken.bytes) { _ in } }
        // Submission-local state must also unwind if the native sink fails.
        #expect(throws: StreamError.invalidDraw) {
            try stream.perform(frame.bytes) { action in
                if case .command(.draw) = action { throw StreamError.invalidDraw }
            }
        }
        var recoveredDraws = 0
        try stream.perform(frame.bytes) { action in
            if case .command(.draw) = action { recoveredDraws += 1 }
        }
        #expect(recoveredDraws == 2)
        var unsupported = MetalCommandWriter()
        unsupported.write(.beginComputePass)
        #expect(throws: StreamError.unsupportedCommand) { try stream.perform(unsupported.bytes) { _ in } }
    }
}
