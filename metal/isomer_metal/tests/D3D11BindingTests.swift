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
