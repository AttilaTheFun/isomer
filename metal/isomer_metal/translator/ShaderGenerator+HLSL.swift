// Direct3D 11 render shaders. Use the parsed MSL tree so unsupported
// constructs are diagnosed at the original location. A program uses
// separate register spaces for transforms, vertex arrays and textures.
extension ShaderGenerator {
    func generateHLSL() throws -> TranslatedEntryPoint {
        try HLSLRenderShader(unit: unit, entry: entry, stage: stage).generate()
    }
}

private final class HLSLRenderShader {
    let unit: MSLTranslationUnit
    let entry: MSLFunction
    let stage: MSLStage
    var matrices = Set<String>()
    var textures = Set<String>()
    var samplers = Set<String>()
    var bindings: [ShaderBinding] = []
    var resources: [String] = []
    var fields = Set<String>()

    init(unit: MSLTranslationUnit, entry: MSLFunction, stage: MSLStage) {
        self.unit = unit
        self.entry = entry
        self.stage = stage
    }

    // Prefix user names, including MSL's perfectly legal 'in' and 'out'.
    func identifier(_ name: String) -> String { "msl_" + name }

    func typeName(_ type: MSLTypeSpec, _ location: MSLSourceLocation) throws -> String {
        if unit.structs.contains(where: { $0.name == type.name }) { return identifier(type.name) }
        switch type.name {
        case "float", "float2", "float3", "float4", "uint", "int", "bool": return type.name
        default: throw MSLTranslationError("unsupported HLSL type \(type)", at: location)
        }
    }

    func generate() throws -> TranslatedEntryPoint {
        guard stage != .kernel, entry.attributes.isEmpty else {
            throw MSLTranslationError("HLSL supports plain render entry points only", at: entry.location)
        }
        if let global = unit.globals.first {
            throw MSLTranslationError("HLSL global declarations are unsupported", at: global.location)
        }
        var lines = [String]()
        // Both stages in this library share one name-to-semantic table.
        // Stage linkage also requires the same signature register order.
        var varyings = [String: Int]()
        for structure in unit.structs {
            lines.append("struct \(identifier(structure.name)) {")
            for field in structure.fields {
                guard field.arraySize == nil, field.type.name != "bool", field.attributes.allSatisfy({ $0.name == "position" }) else {
                    throw MSLTranslationError("unsupported HLSL varying", at: field.location)
                }
                let semantic: String
                if field.attributes.isEmpty {
                    let index = varyings[field.name] ?? varyings.count
                    varyings[field.name] = index
                    semantic = "TEXCOORD\(index)"
                } else {
                    semantic = "SV_Position"
                }
                // Preserve component selectors even if a field shares a swizzle name.
                let name = field.name
                let emitted = isSwizzle(name) ? name : identifier(name)
                fields.insert(name)
                let interpolation = ["int", "uint"].contains(field.type.name) ? "nointerpolation " : ""
                lines.append("    \(interpolation)\(try typeName(field.type, field.location)) \(emitted) : \(semantic);")
            }
            lines.append("};")
        }
        let parameters = try entry.parameters.compactMap { try parameter($0) }
        lines += resources
        for helper in unit.functions where helper.stage == nil {
            let args = try helper.parameters.map { arg -> String in
                guard !arg.isPointer, !arg.isReference, arg.arraySize == nil, arg.attributes.isEmpty else {
                    throw MSLTranslationError("unsupported HLSL helper parameter", at: arg.location)
                }
                return "\(try typeName(arg.type, arg.location)) \(identifier(arg.name))"
            }
            lines.append(try function(helper, name: identifier(helper.name), parameters: args, semantic: ""))
        }
        let semantic: String
        if stage == .fragment {
            guard entry.returnType.name == "float4" else {
                throw MSLTranslationError("expected a float4 fragment result", at: entry.location)
            }
            semantic = " : SV_Target0"
        } else if entry.returnType.name == "float4" {
            semantic = " : SV_Position"
        } else {
            guard unit.structs.contains(where: { s in
                s.name == entry.returnType.name && s.fields.contains { $0.attributes.contains { $0.name == "position" } }
            }) else { throw MSLTranslationError("missing vertex position", at: entry.location) }
            semantic = ""
        }
        lines.append(try function(entry, name: "main", parameters: parameters, semantic: semantic))
        return TranslatedEntryPoint(
            stage: stage, name: entry.name, entryName: "main", language: .hlsl,
            source: lines.joined(separator: "\n"), bindings: bindings, vertexInputs: [],
            fragmentOutputs: stage == .fragment ? [0] : [], usesWorkgroupOverrides: false)
    }

    func parameter(_ p: MSLParameter) throws -> String? {
        let error = MSLTranslationError("unsupported HLSL parameter '\(p.name)'", at: p.location)
        guard p.arraySize == nil, p.attributes.count == 1, let attr = p.attributes.first else { throw error }
        let name = identifier(p.name)
        switch attr.name {
        case "vertex_id" where stage == .vertex && p.type.name == "uint":
            return "uint \(name) : SV_VertexID"
        case "instance_id" where stage == .vertex && p.type.name == "uint":
            return "uint \(name) : SV_InstanceID"
        case "stage_in" where stage == .fragment && unit.structs.contains(where: { $0.name == p.type.name }):
            guard unit.functions.contains(where: { $0.stage == .vertex && $0.returnType.name == p.type.name }) else {
                throw MSLTranslationError("HLSL stage_in must match a vertex output struct in this library", at: p.location)
            }
            return "\(identifier(p.type.name)) \(name)"
        default: break
        }
        guard let index = attr.integerArgument, index >= 0 else { throw error }
        let kind: ShaderBindingKind
        let slot: Int
        switch attr.name {
        case "buffer" where p.isPointer && p.type.isConst && p.type.addressSpace == "device"
            && p.type.name == "float" && index < 31:
            slot = index
            resources.append("StructuredBuffer<float> \(name) : register(t\(slot));")
            kind = .storageRead
        case "buffer" where p.isReference && p.type.addressSpace == "constant"
            && p.type.name == "float4x4" && index < 14:
            slot = index
            resources.append("cbuffer transform\(index) : register(b\(slot)) { column_major float4x4 \(name); };")
            matrices.insert(p.name)
            kind = .uniform
        case "texture" where p.type.name == "texture2d" && p.type.templateArguments == ["float"] && index < 96:
            slot = 32 + index
            resources.append("Texture2D<float4> \(name) : register(t\(slot));")
            textures.insert(p.name)
            kind = .texture(.texture2d, .float)
        case "sampler" where p.type.name == "sampler" && index < 16:
            slot = index
            resources.append("SamplerState \(name) : register(s\(slot));")
            samplers.insert(p.name)
            kind = .sampler(comparison: false)
        default: throw error
        }
        bindings.append(ShaderBinding(group: stage == .vertex ? 0 : 1, binding: slot,
                                      kind: kind, metalIndex: index, name: name))
        return nil
    }

    func function(_ f: MSLFunction, name: String, parameters: [String], semantic: String) throws -> String {
        let result = try typeName(f.returnType, f.location)
        return "\(result) \(name)(\(parameters.joined(separator: ", ")))\(semantic) " + (try statement(.block(f.body)))
    }

    func statement(_ s: MSLStmt) throws -> String {
        switch s {
        case .block(let body):
            return "{\n" + (try body.map { try statement($0) }.joined(separator: "\n")) + "\n}"
        case .declaration(let vars):
            return try vars.map { v in
                guard v.arraySize == nil, !v.arrayUnsized, !v.isReference, v.constructorArguments == nil else {
                    throw MSLTranslationError("unsupported HLSL local", at: v.location)
                }
                let initial = try v.initializer.map { " = " + (try expression($0)) } ?? ""
                return "\(try typeName(v.type, v.location)) \(identifier(v.name))\(initial);"
            }.joined(separator: "\n")
        case .expression(let e): return try expression(e) + ";"
        case .returnStmt(let e?, _): return "return \(try expression(e));"
        case .ifStmt(let condition, let yes, let no):
            let tail = try no.map { " else " + (try statement(.block([$0]))) } ?? ""
            return "if (\(try expression(condition))) " + (try statement(.block([yes]))) + tail
        case .empty: return ";"
        case .whileStmt(let e, _), .doWhile(_, let e), .switchStmt(let e, _):
            throw MSLTranslationError("unsupported HLSL control flow", at: e.location)
        case .forStmt(let initial, let condition, let step, _):
            let location: MSLSourceLocation?
            switch initial {
            case .declaration(let vars)?: location = vars.first?.location
            case .expression(let e)?: location = e.location
            default: location = nil
            }
            throw MSLTranslationError("unsupported HLSL loop", at: location ?? condition?.location ?? step?.location ?? entry.location)
        case .returnStmt(nil, let location):
            throw MSLTranslationError("missing HLSL result", at: location)
        // The AST carries no location on these three keywords.
        case .breakStmt, .continueStmt, .discard:
            throw MSLTranslationError("unsupported HLSL statement", at: entry.location)
        }
    }

    func isSwizzle(_ name: String) -> Bool {
        (1...4).contains(name.count) && (name.allSatisfy { "xyzw".contains($0) } || name.allSatisfy { "rgba".contains($0) })
    }

    func expression(_ e: MSLExpr) throws -> String {
        let error = MSLTranslationError("unsupported HLSL expression", at: e.location)
        switch e.kind {
        case .identifier(let n): return identifier(n)
        case .integer(let x), .float(let x):
            guard x.last != "h", x.last != "H" else { throw error }
            return x
        case .bool(let b): return b ? "true" : "false"
        case .member(let base, let member):
            guard fields.contains(member) || isSwizzle(member) else { throw error }
            return "\(try expression(base)).\(isSwizzle(member) ? member : identifier(member))"
        case .index(let base, let index):
            if case .identifier(let n) = base.kind, matrices.contains(n) { throw error }
            return "\(try expression(base))[\(try expression(index))]"
        case .construct(let type, let args, _):
            guard !unit.structs.contains(where: { $0.name == type.name }) else { throw error }
            let t = try typeName(type, e.location)
            let values = try args.map { try expression($0) }
            if values.count == 1 { return "((\(t))(\(values[0])))" }
            return "\(t)(\(values.joined(separator: ", ")))"
        case .binary(let op, let a, let b):
            if case .identifier(let n) = b.kind, matrices.contains(n) { throw error }
            let lhs = try expression(a), rhs = try expression(b)
            if op == "*", case .identifier(let n) = a.kind, matrices.contains(n) {
                return "mul(\(lhs), \(rhs))"
            }
            return "(\(lhs) \(op) \(rhs))"
        case .assign(let op, let a, let b): return "\(try expression(a)) \(op) \(try expression(b))"
        case .unary(let op, let a) where ["-", "+", "!", "~"].contains(op):
            return "(\(op)\(try expression(a)))"
        case .call(let callee, let args):
            let values = try args.map { try expression($0) }.joined(separator: ", ")
            switch callee.kind {
            case .member(let base, "sample"):
                guard stage == .fragment, case .identifier(let texture) = base.kind, textures.contains(texture),
                      args.count == 2, case .identifier(let sampler) = args[0].kind, samplers.contains(sampler)
                else { throw error }
                return "\(identifier(texture)).Sample(\(values))"
            case .identifier(let n):
                let name: String
                if unit.functions.contains(where: { $0.stage == nil && $0.name == n }) { name = identifier(n) }
                else if n == "fabs" { name = "abs" }
                else if ["abs", "min", "max", "length", "smoothstep", "clamp", "dot"].contains(n) { name = n }
                else { throw error }
                return "\(name)(\(values))"
            default: throw error
            }
        default: throw error
        }
    }
}
