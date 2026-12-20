// Metal has separate argument tables per stage. D3D11 has separate register
// classes, with textures and read-only buffers sharing the t registers.
import Foundation
package import IsomerMetal

package enum BindingError: Error, Equatable {
    case unsupportedShader
    case invalidArgument(stage: Int32, index: Int32)
    case invalidRegister(stage: Int32, slot: Int32)
    case misalignedBuffer(stage: Int32, index: Int32, offset: Int32, alignment: Int32)
    case missingArgument(stage: Int32, index: Int32, kind: ArgumentKind)
}

package enum ArgumentKind: Hashable { case buffer, texture, sampler }

fileprivate struct Argument: Hashable {
    let stage: Int32
    let kind: ArgumentKind
    let index: Int32
}

package struct D3DRegister: Hashable {
    package enum Bank: Hashable { case constant, shaderResource, sampler }
    package let stage: Int32
    package let bank: Bank
    package let slot: Int32
}

// Decode once at createShader. The hot path only walks the arguments for
// the active shaders, even if other pipelines have set many more slots.
package struct ShaderBindings {
    private struct Reflection: Decodable {
        let stage: String
        let entry: String
        let language: String
        let bindings: [Binding]

        struct Binding: Decodable {
            let group, index, binding: Int32
            let kind: String
            let dimension, sampleType: String?
        }
    }

    package let stage: Int32
    fileprivate let arguments: [(Argument, D3DRegister)]

    package init(reflectionJSON: String) throws {
        let info = try JSONDecoder().decode(Reflection.self, from: Data(reflectionJSON.utf8))
        guard info.language == "hlsl", info.entry == "main" else { throw BindingError.unsupportedShader }
        switch info.stage {
        case "vertex": stage = 0
        case "fragment": stage = 1
        default: throw BindingError.unsupportedShader
        }
        var result: [(Argument, D3DRegister)] = []
        var used = Set<D3DRegister>()
        for item in info.bindings {
            let kind: ArgumentKind
            let bank: D3DRegister.Bank
            let index = item.index
            switch item.kind {
            case "uniform" where (0..<14).contains(index):
                kind = .buffer
                bank = .constant
            case "read-only-storage" where (0..<31).contains(index):
                kind = .buffer
                bank = .shaderResource
            case "texture" where (0..<96).contains(index) && item.dimension == "texture2d" && item.sampleType == "float":
                kind = .texture
                bank = .shaderResource
            case "sampler" where (0..<16).contains(index):
                kind = .sampler
                bank = .sampler
            default:
                throw BindingError.invalidArgument(stage: stage, index: index)
            }
            let register = D3DRegister(stage: stage, bank: bank, slot: item.binding)
            guard item.group == stage, item.binding == index + (kind == .texture ? 32 : 0),
                  used.insert(register).inserted else {
                throw BindingError.invalidRegister(stage: stage, slot: item.binding)
            }
            result.append((Argument(stage: stage, kind: kind, index: index), register))
        }
        arguments = result
    }
}

// One table per render encoder. Pipeline changes preserve Metal arguments.
// A nil resource (-1) explicitly unbinds its slot. Buffer -2 refers to the
// current command buffer's setBytes arena, addressed by byte offset.
package struct RenderBindings {
    private var values: [Argument: (id: Int32, offset: Int32)] = [:]

    package init() {}

    @discardableResult
    package mutating func consume(_ command: MetalCommand) throws -> Bool {
        let argument: Argument
        let id, offset: Int32
        switch command {
        case let .setBuffer(stage, index, buffer, start):
            argument = Argument(stage: stage, kind: .buffer, index: index)
            (id, offset) = (buffer, start)
        case let .setTexture(stage, index, texture):
            argument = Argument(stage: stage, kind: .texture, index: index)
            (id, offset) = (texture, 0)
        case let .setSampler(stage, index, sampler):
            argument = Argument(stage: stage, kind: .sampler, index: index)
            (id, offset) = (sampler, 0)
        default:
            return false
        }
        guard (0...1).contains(argument.stage), argument.index >= 0, offset >= 0,
              id >= -1 || (argument.kind == .buffer && id == -2) else {
            throw BindingError.invalidArgument(stage: argument.stage, index: argument.index)
        }
        values[argument] = id == -1 ? nil : (id, offset)
        return true
    }

    package func bind(_ shader: ShaderBindings, using apply: (D3DRegister, Int32, Int32) throws -> Void) throws {
        for (argument, register) in shader.arguments {
            guard let value = values[argument] else {
                throw BindingError.missingArgument(stage: argument.stage, index: argument.index, kind: argument.kind)
            }
            // The pipeline determines how a Metal buffer is interpreted.
            // Constant ranges start on a 16-constant boundary (16 bytes
            // each). The translator's StructuredBuffer<float> has stride 4.
            if argument.kind == .buffer {
                let alignment: Int32 = register.bank == .constant ? 256 : 4
                guard value.offset.isMultiple(of: alignment) else {
                    throw BindingError.misalignedBuffer(stage: argument.stage, index: argument.index,
                                                        offset: value.offset, alignment: alignment)
                }
            }
            try apply(register, value.id, value.offset)
        }
    }
}
