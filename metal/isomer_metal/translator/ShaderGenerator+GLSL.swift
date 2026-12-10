// What the generator writes for GLSL ES 3.10 alone: the shader's frame
// (`#version 310 es`, precisions), the entry point as `main` with its inputs
// and outputs as globals, Metal's buffers as storage blocks, textures as
// samplers combined with the sampler each is sampled with, written textures
// as images, and a kernel's workgroup size.
//
// Where a resource goes is left to the backend, which links a vertex and a
// fragment shader into one program and so chooses its binding points: each
// `binding` is a macro (ISOMER_BUFFER_V0, ISOMER_UNIT_F_albedo_smp, …) that
// the backend defines on the line after `#version`, and the reflection names
// them with Metal's indices. A kernel's workgroup size is ISOMER_WG_X, _Y,
// _Z, defined per dispatch (GLSL ES has no specialization constants).
//
// Clip space is Metal's turned upside down, with its depth from 0…1 to
// GL's -1…1: rendered so, an image lies in GL's memory as in Metal's (row 0
// on top), `gl_FragCoord` counts from the top as Metal's position does, and
// a texture uploaded as Metal's is sampled the same. The backend reverses
// its front-face winding to match.

extension ShaderGenerator {
    // MARK: Names and types

    /// GLSL ES's words and the names of its built-in functions and variables
    /// an identifier must not take.
    static let glslReserved: Set<String> = [
        "attribute", "const", "uniform", "varying", "buffer", "shared", "coherent", "volatile", "restrict",
        "readonly", "writeonly", "atomic_uint", "layout", "centroid", "flat", "smooth", "noperspective", "patch",
        "sample", "break", "continue", "do", "for", "while", "switch", "case", "default", "if", "else",
        "subroutine", "in", "out", "inout", "float", "int", "void", "bool", "true", "false", "invariant",
        "precise", "discard", "return", "mat2", "mat3", "mat4", "mat2x2", "mat2x3", "mat2x4", "mat3x2",
        "mat3x3", "mat3x4", "mat4x2", "mat4x3", "mat4x4", "vec2", "vec3", "vec4", "ivec2", "ivec3", "ivec4",
        "bvec2", "bvec3", "bvec4", "uint", "uvec2", "uvec3", "uvec4", "lowp", "mediump", "highp", "precision",
        "sampler2D", "sampler3D", "samplerCube", "sampler2DShadow", "samplerCubeShadow", "sampler2DArray",
        "sampler2DArrayShadow", "isampler2D", "isampler3D", "isamplerCube", "isampler2DArray", "usampler2D",
        "usampler3D", "usamplerCube", "usampler2DArray", "sampler2DMS", "isampler2DMS", "usampler2DMS",
        "image2D", "iimage2D", "uimage2D", "image3D", "image2DArray", "imageCube", "struct", "common",
        "partition", "active", "asm", "class", "union", "enum", "typedef", "template", "this", "resource",
        "goto", "inline", "noinline", "public", "static", "extern", "external", "interface", "long", "short",
        "double", "half", "fixed", "unsigned", "superp", "input", "output", "hvec2", "hvec3", "hvec4", "dvec2",
        "dvec3", "dvec4", "fvec2", "fvec3", "fvec4", "sampler3DRect", "filter", "sizeof", "cast", "namespace",
        "using", "main", "texture", "textureSize", "texelFetch", "textureLod", "textureGrad", "imageLoad",
        "imageStore", "imageSize", "radians", "degrees", "sin", "cos", "tan", "asin", "acos", "atan", "sinh",
        "cosh", "tanh", "asinh", "acosh", "atanh", "pow", "exp", "log", "exp2", "log2", "sqrt", "inversesqrt",
        "abs", "sign", "floor", "trunc", "round", "roundEven", "ceil", "fract", "mod", "modf", "min", "max",
        "clamp", "mix", "step", "smoothstep", "isnan", "isinf", "length", "distance", "dot", "cross",
        "normalize", "faceforward", "reflect", "refract", "matrixCompMult", "outerProduct", "transpose",
        "determinant", "inverse", "lessThan", "lessThanEqual", "greaterThan", "greaterThanEqual", "equal",
        "notEqual", "any", "all", "not", "dFdx", "dFdy", "fwidth", "barrier", "bitCount", "findLSB", "findMSB",
        "bitfieldExtract", "bitfieldInsert", "bitfieldReverse",
    ]

    func glslIdentifier(_ name: String) -> String {
        if ShaderGenerator.glslReserved.contains(name) || name.hasPrefix("gl_") || name.contains("__") {
            return "m_" + name
        }
        return name
    }

    /// The type as the language spells it.
    func spell(_ type: ShaderType) -> String {
        language == .wgsl ? type.wgsl : type.glsl
    }

    /// A vector type: `vec3<f32>` or `vec3`, `vec2<u32>` or `uvec2`.
    func spellVector(_ scalar: ShaderScalar, _ count: Int) -> String {
        language == .wgsl ? "vec\(count)<\(scalar.concrete.wgsl)>" : "\(scalar.concrete.glslVectorPrefix)\(count)"
    }

    /// A zero of the type, written out (GLSL has no `T()`).
    func glslZero(_ type: ShaderType) -> String {
        switch type {
        case .scalar(let s):
            switch s.concrete {
            case .bool: return "false"
            case .float: return "0.0"
            case .uint: return "0u"
            default: return "0"
            }
        case .vector(let s, let n):
            return "\(spellVector(s, n))(\(glslZero(.scalar(s))))"
        case .matrix:
            return "\(type.glsl)(0.0)"
        case .structure(let name):
            let fields = glslStructFields(name).map { glslZero($0.type) }
            return "\(name)(\(fields.joined(separator: ", ")))"
        case .array(let element, let count):
            let zeros = Array(repeating: glslZero(element), count: count ?? 0)
            return "\(element.glsl)[\(count ?? 0)](\(zeros.joined(separator: ", ")))"
        default:
            return "0"
        }
    }

    /// A literal of the code's abstract value written as `target` wants it
    /// (`1` → `1.0`, `1u`); nil when the code is not a plain literal.
    func glslLiteral(_ code: String, to target: ShaderScalar) -> String? {
        var digits = code
        var negative = false
        if digits.hasPrefix("-") {
            negative = true
            digits.removeFirst()
        }
        guard !digits.isEmpty, digits.allSatisfy({ $0.isNumber || $0 == "." || $0 == "e" || $0 == "E" || $0 == "+" || $0 == "-" }),
              digits.first?.isNumber == true else { return nil }
        let isFloatLiteral = digits.contains(".") || digits.contains("e") || digits.contains("E")
        let sign = negative ? "-" : ""
        switch target.concrete {
        case .float:
            return isFloatLiteral ? code : "\(sign)\(digits).0"
        case .int:
            return isFloatLiteral ? nil : code
        case .uint:
            return isFloatLiteral || negative ? nil : "\(digits)u"
        default:
            return nil
        }
    }

    /// A struct's fields as GLSL declares them: a buffer struct's 3-component
    /// vectors followed by a pad, as MSL gives them 16 bytes where std430
    /// would put the next scalar in their last 4.
    func glslStructFields(_ name: String) -> [(name: String, type: ShaderType, isPad: Bool)] {
        var fields: [(name: String, type: ShaderType, isPad: Bool)] = []
        for (i, field) in (structFields[name] ?? []).enumerated() {
            fields.append((field.name, field.type, false))
            if bufferStructs.contains(name), case .vector(let s, 3) = field.type {
                fields.append(("_isomer_pad\(i)", .scalar(s == .bool ? .uint : s.concrete), true))
            }
        }
        return fields
    }

    func glslStructDeclaration(_ name: String) -> String {
        var lines = ["struct \(name) {"]
        for field in glslStructFields(name) {
            let fieldName = field.isPad ? field.name : glslIdentifier(field.name)
            lines.append("    \(field.type.glsl) \(fieldName);")
        }
        lines.append("};")
        return lines.joined(separator: "\n")
    }

    // MARK: The shader

    func generateGLSL() throws -> TranslatedEntryPoint {
        let entryCode = try emitEntryGLSL()
        var lines: [String] = []
        lines.append("#version 310 es")
        lines.append("// Translated by Isomer from the Metal shading language: '\(entry.name)'.")
        lines.append("precision highp float;")
        lines.append("precision highp int;")
        if stage == .kernel {
            lines.append("layout(local_size_x = ISOMER_WG_X, local_size_y = ISOMER_WG_Y, local_size_z = ISOMER_WG_Z) in;")
        }
        if stage == .vertex {
            lines.append("""
            vec4 _isomer_clip(vec4 p) {
                return vec4(p.x, -p.y, p.z * 2.0 - p.w, p.w);
            }
            """)
        }
        for name in emittedStructs {
            lines.append(glslStructDeclaration(name))
        }
        lines.append(contentsOf: globalLines)
        lines.append(contentsOf: workgroupLines)
        lines.append(contentsOf: bindingLines)
        for name in functionOrder {
            if let code = functionCode[name] { lines.append(code) }
        }
        lines.append(entryCode)
        return TranslatedEntryPoint(
            stage: stage, name: entry.name, entryName: "main", language: .glsl,
            source: lines.joined(separator: "\n") + "\n", bindings: bindings, vertexInputs: vertexInputs,
            fragmentOutputs: fragmentOutputs, usesWorkgroupOverrides: stage == .kernel)
    }

    /// The macro a stage's resource is bound by: V(ertex), F(ragment) or
    /// K(ernel), then its kind and Metal's index or names.
    func glslBindingMacro(_ kind: String, _ suffix: String) -> String {
        let stageLetter = stage == .vertex ? "V" : stage == .fragment ? "F" : "K"
        return "ISOMER_\(kind)_\(stageLetter)\(suffix)"
    }

    // MARK: The entry point

    func emitEntryGLSL() throws -> String {
        currentIsEntry = true
        var prologue: [String] = []
        let group = stage == .fragment ? 1 : 0
        scopes = [[:]]

        for parameter in entry.parameters {
            try checkFunctionConstant(parameter.attributes, at: parameter.location)
            let attributes = Dictionary(parameter.attributes.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            let type = try resolve(parameter.type, at: parameter.location)
            if let attribute = attributes["buffer"] {
                guard let index = attribute.integerArgument else {
                    throw MSLTranslationError("buffer(…) needs a number", at: parameter.location)
                }
                try bindBufferGLSL(parameter, type: type, index: index, group: group)
                continue
            }
            if let attribute = attributes["texture"] {
                guard let index = attribute.integerArgument, case .texture(let kind, let scalar, let access) = type else {
                    throw MSLTranslationError("texture(…) on a parameter that is not a texture", at: parameter.location)
                }
                let name = glslIdentifier(parameter.name)
                switch access {
                case .sample, .read:
                    // Declared when used, combined with its sampler.
                    scopes[scopes.count - 1][parameter.name] = Variable(name: name, type: type)
                    glslTextures[name] = (index, kind, scalar)
                case .write, .readWrite:
                    let macro = glslBindingMacro("IMAGE", "\(index)")
                    let qualifier = access == .write ? "writeonly " : ""
                    bindingLines.append("layout(\(scalar.glslImageFormat), binding = \(macro)) \(qualifier)uniform highp \(type.glsl) \(name);")
                    let format = scalar.concrete == .uint ? "rgba32uint" : scalar.concrete == .int ? "rgba32sint" : "rgba8unorm"
                    bindings.append(ShaderBinding(
                        group: group, binding: -1,
                        kind: .storageTexture(kind, format: format, access: access == .write ? "write-only" : "read-write"),
                        metalIndex: index, name: macro))
                    scopes[scopes.count - 1][parameter.name] = Variable(name: name, type: type)
                }
                continue
            }
            if let attribute = attributes["sampler"] {
                guard let index = attribute.integerArgument else {
                    throw MSLTranslationError("sampler(…) needs a number", at: parameter.location)
                }
                let name = glslIdentifier(parameter.name)
                glslSamplers[name] = .index(index)
                scopes[scopes.count - 1][parameter.name] = Variable(name: name, type: .sampler)
                continue
            }
            if attributes["stage_in"] != nil {
                guard case .structure(let structName) = type else {
                    throw MSLTranslationError("[[stage_in]] on a parameter that is not a struct", at: parameter.location)
                }
                useType(type)
                let name = declareLocal(parameter.name, type: type)
                if stage == .vertex {
                    prologue.append("\(structName) \(name) = \(try glslVertexInput(structName));")
                } else {
                    prologue.append("\(structName) \(name) = \(glslVaryingIn(structName));")
                }
                continue
            }
            if let builtin = try glslBuiltin(attributes, type: type, at: parameter.location) {
                let name = declareLocal(parameter.name, type: type)
                prologue.append("\(type.glsl) \(name) = \(builtin);")
                continue
            }
            if stage == .kernel, parameter.type.addressSpace == "threadgroup" {
                throw MSLTranslationError("threadgroup memory set by the encoder is not supported; declare it in the kernel with a size", at: parameter.location)
            }
            throw MSLTranslationError("parameter '\(parameter.name)' has no attribute saying where it comes from", at: parameter.location)
        }

        if stage == .kernel && usesGrid {
            bindingLines.append("uniform highp uvec3 _isomer_grid;")
            bindings.append(ShaderBinding(group: 1, binding: 0, kind: .gridSize, metalIndex: -1, name: "_isomer_grid"))
            prologue.insert("if (any(greaterThanEqual(gl_GlobalInvocationID, _isomer_grid))) { return; }", at: 0)
        }

        let returnType = try resolve(entry.returnType, at: entry.location)
        currentReturnType = returnType
        switch stage {
        case .vertex:
            if case .structure(let name) = returnType {
                useType(returnType)
                glslDeclareVaryings(name, output: true)
            } else if returnType != .vector(.float, 4) && returnType != .void {
                throw MSLTranslationError("a vertex function returns a position or a struct", at: entry.location)
            }
        case .fragment:
            if case .structure(let name) = returnType {
                useType(returnType)
                try glslDeclareFragmentOutputs(name)
            } else if returnType != .void {
                fragmentOutputs = [0]
                bindingLines.append("layout(location = 0) out \(returnType.concrete.glsl) _isomer_color0;")
            }
        case .kernel:
            if returnType != .void {
                throw MSLTranslationError("a kernel returns void", at: entry.location)
            }
        }

        let body = try emitBlockBody(entry.body, indent: "    ")
        var code = "void main() {\n"
        for line in prologue { code += "    \(line)\n" }
        code += body
        code += "}"
        return code
    }

    /// `return value;` in the entry point: the value written to the stage's
    /// outputs, then `return`.
    func glslEntryReturn(_ code: String, indent: String) -> String {
        let inner = indent + "    "
        var lines = ["\(indent){"]
        switch (stage, currentReturnType) {
        case (.vertex, .structure(let name)):
            lines.append("\(inner)\(name) _isomer_r = \(code);")
            for field in structFields[name] ?? [] {
                let value = "_isomer_r.\(glslIdentifier(field.name))"
                if field.field.attributes.contains(where: { $0.name == "position" }) {
                    lines.append("\(inner)gl_Position = \(glslClipPosition(value));")
                } else if let location = glslVaryingLocations[field.name] {
                    lines.append("\(inner)_isomer_v\(location) = \(value);")
                }
            }
        case (.vertex, _):
            lines.append("\(inner)gl_Position = \(glslClipPosition("(\(code))"));")
        case (.fragment, .structure(let name)):
            lines.append("\(inner)\(name) _isomer_r = \(code);")
            for field in structFields[name] ?? [] {
                let value = "_isomer_r.\(glslIdentifier(field.name))"
                if let color = field.field.attributes.first(where: { $0.name == "color" }), let index = color.integerArgument {
                    lines.append("\(inner)_isomer_color\(index) = \(value);")
                } else if field.field.attributes.contains(where: { $0.name == "depth" }) {
                    lines.append("\(inner)gl_FragDepth = \(value);")
                }
            }
        case (.fragment, _):
            lines.append("\(inner)_isomer_color0 = \(code);")
        default:
            break
        }
        lines.append("\(inner)return;")
        lines.append("\(indent)}")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Metal's clip position as GL's: upside down, depth from 0…1 to -1…1.
    func glslClipPosition(_ value: String) -> String {
        "_isomer_clip(\(value))"
    }

    /// The vertex function's inputs: each [[attribute(n)]] field an input at
    /// location n, the struct built from them.
    func glslVertexInput(_ structName: String) throws -> String {
        var parts: [String] = []
        for field in glslStructFields(structName) {
            if field.isPad {
                parts.append(glslZero(field.type))
                continue
            }
            guard let original = structFields[structName]?.first(where: { $0.name == field.name }),
                  let attribute = original.field.attributes.first(where: { $0.name == "attribute" }),
                  let location = attribute.integerArgument else {
                throw MSLTranslationError("a [[stage_in]] field needs [[attribute(n)]] ('\(field.name)')", at: entry.location)
            }
            bindingLines.append("layout(location = \(location)) in \(field.type.glsl) _isomer_a\(location);")
            vertexInputs.append(ShaderVertexInput(location: location, type: field.type))
            parts.append("_isomer_a\(location)")
        }
        return "\(structName)(\(parts.joined(separator: ", ")))"
    }

    /// The vertex function's output struct as varyings: the position is
    /// gl_Position, the rest take locations in field order (as WGSL's do).
    func glslDeclareVaryings(_ structName: String, output: Bool) {
        var location = 0
        for field in structFields[structName] ?? [] {
            let names = Set(field.field.attributes.map(\.name))
            if names.contains("position") {
                // [[position, invariant]]: gl_Position computed the same way
                // in every program that computes it (preserveInvariance).
                if output, names.contains("invariant") { bindingLines.append("invariant gl_Position;") }
                continue
            }
            let flat = names.contains("flat") || field.type.scalar?.isInteger == true || field.type.scalar == .bool
            bindingLines.append("layout(location = \(location)) \(flat ? "flat " : "")\(output ? "out" : "in") \(field.type.glsl) _isomer_v\(location);")
            glslVaryingLocations[field.name] = location
            location += 1
        }
    }

    /// The fragment function's input struct, built from the varyings (and
    /// gl_FragCoord for its position).
    func glslVaryingIn(_ structName: String) -> String {
        var parts: [String] = []
        var location = 0
        var declared: [String] = []
        for field in glslStructFields(structName) {
            if field.isPad {
                parts.append(glslZero(field.type))
                continue
            }
            let original = structFields[structName]?.first(where: { $0.name == field.name })
            let names = Set(original?.field.attributes.map(\.name) ?? [])
            if names.contains("position") {
                parts.append("gl_FragCoord")
                continue
            }
            let flat = names.contains("flat") || field.type.scalar?.isInteger == true || field.type.scalar == .bool
            declared.append("layout(location = \(location)) \(flat ? "flat " : "")in \(field.type.glsl) _isomer_v\(location);")
            parts.append("_isomer_v\(location)")
            location += 1
        }
        bindingLines.append(contentsOf: declared)
        return "\(structName)(\(parts.joined(separator: ", ")))"
    }

    func glslDeclareFragmentOutputs(_ structName: String) throws {
        for field in structFields[structName] ?? [] {
            if let color = field.field.attributes.first(where: { $0.name == "color" }), let index = color.integerArgument {
                bindingLines.append("layout(location = \(index)) out \(field.type.concrete.glsl) _isomer_color\(index);")
                fragmentOutputs.append(index)
            } else if !field.field.attributes.contains(where: { $0.name == "depth" }) {
                throw MSLTranslationError("a fragment function's output field needs [[color(n)]] or [[depth(…)]] ('\(field.name)')", at: field.field.location)
            }
        }
    }

    /// What a builtin parameter reads, as an expression of the parameter's
    /// type; nil when the parameter is not a builtin.
    func glslBuiltin(_ attributes: [String: MSLAttribute], type: ShaderType, at location: MSLSourceLocation) throws -> String? {
        func vector(_ name: String) -> String {
            switch type.componentCount {
            case 1: return convert("\(name).x", from: .scalar(.uint), to: type)
            case 2: return convert("\(name).xy", from: .vector(.uint, 2), to: type)
            default: return convert(name, from: .vector(.uint, 3), to: type)
            }
        }
        if attributes["vertex_id"] != nil { return convert("uint(gl_VertexID)", from: .scalar(.uint), to: type) }
        if attributes["instance_id"] != nil { return convert("uint(gl_InstanceID)", from: .scalar(.uint), to: type) }
        if attributes["position"] != nil, stage == .fragment { return "gl_FragCoord" }
        if attributes["front_facing"] != nil { return "gl_FrontFacing" }
        if attributes["thread_position_in_grid"] != nil {
            // Metal runs the grid's threads alone; GL whole workgroups.
            usesGrid = true
            return vector("gl_GlobalInvocationID")
        }
        if attributes["thread_position_in_threadgroup"] != nil { return vector("gl_LocalInvocationID") }
        if attributes["threadgroup_position_in_grid"] != nil { return vector("gl_WorkGroupID") }
        if attributes["threadgroups_per_grid"] != nil { return vector("gl_NumWorkGroups") }
        if attributes["threads_per_threadgroup"] != nil { return vector("gl_WorkGroupSize") }
        if attributes["thread_index_in_threadgroup"] != nil {
            return convert("gl_LocalInvocationIndex", from: .scalar(.uint), to: type)
        }
        if attributes["threads_per_grid"] != nil {
            usesGrid = true
            return vector("_isomer_grid")
        }
        if let attribute = attributes.keys.first {
            if ["sample_id", "base_vertex", "base_instance", "amplification_id", "point_coord", "primitive_id",
                "barycentric_coord", "thread_index_in_simdgroup", "simdgroup_index_in_threadgroup",
                "threads_per_simdgroup"].contains(attribute) {
                throw MSLTranslationError("[[\(attribute)]] is not supported on OpenGL ES 3.1", at: location)
            }
        }
        return nil
    }

    /// A buffer as a storage block: `{ T data[]; }` for a pointer, `{ T
    /// value; }` for a reference, read through `name.data` / `name.value`.
    func bindBufferGLSL(_ parameter: MSLParameter, type: ShaderType, index: Int, group: Int) throws {
        let space = parameter.type.addressSpace ?? (parameter.type.isConst ? "constant" : "device")
        let writable = space == "device" && !parameter.type.isConst
        markBufferStruct(type)
        useType(type)
        let instance = glslIdentifier(parameter.name)
        let macro = glslBindingMacro("BUFFER", "\(index)")
        let qualifier = writable ? "" : "readonly "
        let block = "_Isomer\(stage == .vertex ? "V" : stage == .fragment ? "F" : "K")Buffer\(index)"
        if parameter.isPointer {
            bindingLines.append("layout(std430, binding = \(macro)) \(qualifier)buffer \(block) { \(type.glsl) data[]; } \(instance);")
            scopes[scopes.count - 1][parameter.name] = Variable(name: "\(instance).data", type: .array(type, nil), isBufferArray: true)
        } else {
            bindingLines.append("layout(std430, binding = \(macro)) \(qualifier)buffer \(block) { \(type.glsl) value; } \(instance);")
            scopes[scopes.count - 1][parameter.name] = Variable(name: "\(instance).value", type: type)
        }
        bindings.append(ShaderBinding(
            group: group, binding: -1, kind: writable ? .storageReadWrite : .storageRead, metalIndex: index, name: macro))
    }

    // MARK: Textures and samplers

    /// The combined sampler `texture` is read through with `sampler` (nil:
    /// none, for texelFetch and textureSize), declared the first time.
    func glslCombined(_ texture: String, sampler: String?) throws -> String {
        guard let (index, kind, scalar) = glslTextures[texture] else {
            throw MSLTranslationError("a texture passed to a helper function is not supported on OpenGL ES 3.1")
        }
        let combined = "_isomer_\(texture)\(sampler.map { "_\($0)" } ?? "")"
        if glslDeclaredCombined.insert(combined).inserted {
            let macro = glslBindingMacro("UNIT", "_\(texture)\(sampler.map { "_\($0)" } ?? "")")
            let source = sampler.flatMap { glslSamplers[$0] }
            let shadow: Bool
            if case .inline(let inline)? = source { shadow = inline.compare != nil } else { shadow = false }
            bindingLines.append("layout(binding = \(macro)) uniform highp \(kind.glslSampler(scalar, shadow: shadow)) \(combined);")
            let samplerIndex: Int
            var inline: ShaderInlineSampler?
            switch source {
            case .index(let i)?: samplerIndex = i
            case .inline(let s)?:
                samplerIndex = -1
                inline = s
            case nil: samplerIndex = -1
            }
            bindings.append(ShaderBinding(
                group: stage == .fragment ? 1 : 0, binding: -1,
                kind: .sampledTexture(kind, scalar, sampler: samplerIndex, inline: inline), metalIndex: index, name: macro))
        }
        return combined
    }

    func emitTextureMethodGLSL(
        _ texture: String, kind: ShaderTextureKind, scalar: ShaderScalar, access: ShaderTextureAccess, method: String,
        _ arguments: [MSLExpr], at location: MSLSourceLocation
    ) throws -> (String, ShaderType) {
        let result: ShaderType = kind.isDepth ? .scalar(.float) : .vector(scalar.concrete, 4)
        let coordinateCount = kind == .texture1d || kind == .texture1dArray ? 1 : kind.coordinateCount
        let coordinateType: ShaderType = coordinateCount == 1 ? .scalar(.float) : .vector(.float, coordinateCount)
        let isImage = access == .write || access == .readWrite
        func integerCoordinate(_ code: String, _ type: ShaderType) -> String {
            // GLSL's texelFetch and images take signed coordinates.
            let n = type.componentCount
            var coordinate = convert(code, from: type, to: n > 1 ? .vector(.int, n) : .scalar(.int))
            if kind == .texture1d || kind == .texture1dArray {
                coordinate = "ivec2(\(coordinate), 0)"
            }
            return coordinate
        }
        switch method {
        case "sample", "sample_compare":
            guard arguments.count >= 2 else { throw MSLTranslationError("\(method)(sampler, coordinate, …)", at: location) }
            guard case .identifier(let samplerName) = arguments[0].kind, let samplerVariable = try lookup(samplerName) ?? ensureGlobal(samplerName, at: location) else {
                throw MSLTranslationError("sample(…)'s sampler must be a sampler parameter or a constexpr sampler", at: location)
            }
            let combined = try glslCombined(texture, sampler: samplerVariable.name)
            let (coordinateCode, coordinateValueType) = try emitExpression(arguments[1], expected: coordinateType)
            var coordinate = convert(coordinateCode, from: coordinateValueType, to: coordinateType)
            if kind == .texture1d || kind == .texture1dArray { coordinate = "vec2(\(coordinate), 0.5)" }
            var rest = Array(arguments.dropFirst(2))
            if kind.isArray, let layer = rest.first {
                let (code, type) = try emitExpression(layer, expected: .scalar(.float))
                let n = kind == .texture1dArray ? 2 : coordinateCount
                coordinate = "vec\(n + 1)(\(coordinate), \(convert(code, from: type, to: .scalar(.float))))"
                rest.removeFirst()
            }
            if method == "sample_compare", let reference = rest.first {
                let (code, type) = try emitExpression(reference, expected: .scalar(.float))
                let n = (kind.isArray ? coordinateCount + 1 : coordinateCount) + 1
                return ("texture(\(combined), vec\(n)(\(coordinate), \(convert(code, from: type, to: .scalar(.float)))))", .scalar(.float))
            }
            var call = stage == .fragment ? "texture(\(combined), \(coordinate)" : "textureLod(\(combined), \(coordinate), 0.0"
            for option in rest {
                guard case .call(let callee, let optionArguments) = option.kind, case .identifier(let optionName) = callee.kind else {
                    throw MSLTranslationError("a sample option (level(…), bias(…), gradient2d(…))", at: option.location)
                }
                switch optionName {
                case "level":
                    let (code, type) = try emitExpression(optionArguments[0], expected: .scalar(.float))
                    call = "textureLod(\(combined), \(coordinate), \(convert(code, from: type, to: .scalar(.float)))"
                case "bias":
                    if stage == .fragment {
                        let (code, type) = try emitExpression(optionArguments[0], expected: .scalar(.float))
                        call = "texture(\(combined), \(coordinate), \(convert(code, from: type, to: .scalar(.float)))"
                    }
                case "gradient2d", "gradient3d", "gradientcube":
                    var gradients: [String] = []
                    for value in optionArguments {
                        let (code, type) = try emitExpression(value, expected: coordinateType)
                        gradients.append(convert(code, from: type, to: coordinateType))
                    }
                    call = "textureGrad(\(combined), \(coordinate), \(gradients.joined(separator: ", "))"
                default:
                    throw MSLTranslationError("sample option '\(optionName)' is not supported", at: option.location)
                }
            }
            let sampled = call + ")"
            return (kind.isDepth ? "\(sampled).x" : sampled, result)
        case "read":
            guard let coordinate = arguments.first else { throw MSLTranslationError("read(coordinate, …)", at: location) }
            let (code, type) = try emitExpression(coordinate)
            var position = integerCoordinate(code, type)
            var rest = Array(arguments.dropFirst())
            if kind.isArray, let layer = rest.first {
                let (layerCode, layerType) = try emitExpression(layer)
                position = "ivec3(\(position), \(convert(layerCode, from: layerType, to: .scalar(.int))))"
                rest.removeFirst()
            }
            if isImage {
                return ("imageLoad(\(texture), \(position))", result)
            }
            let combined = try glslCombined(texture, sampler: nil)
            var level = "0"
            if let levelExpression = rest.first {
                let (levelCode, levelType) = try emitExpression(levelExpression)
                level = convert(levelCode, from: levelType, to: .scalar(.int))
            }
            let fetched = "texelFetch(\(combined), \(position), \(level))"
            return (kind.isDepth ? "\(fetched).x" : fetched, result)
        case "write":
            guard arguments.count >= 2 else { throw MSLTranslationError("write(value, coordinate)", at: location) }
            let (value, valueType) = try emitExpression(arguments[0], expected: result)
            let (code, type) = try emitExpression(arguments[1])
            var position = integerCoordinate(code, type)
            if kind.isArray, arguments.count > 2 {
                let (layerCode, layerType) = try emitExpression(arguments[2])
                position = "ivec3(\(position), \(convert(layerCode, from: layerType, to: .scalar(.int))))"
            }
            return ("imageStore(\(texture), \(position), \(convert(value, from: valueType, to: .vector(scalar.concrete, 4))))", .void)
        case "get_width", "get_height", "get_depth":
            let component = ["get_width": "x", "get_height": "y", "get_depth": "z"][method]!
            let size: String
            if isImage {
                size = "imageSize(\(texture))"
            } else {
                var level = "0"
                if let lod = arguments.first {
                    let (code, type) = try emitExpression(lod)
                    level = convert(code, from: type, to: .scalar(.int))
                }
                size = "textureSize(\(try glslCombined(texture, sampler: nil)), \(level))"
            }
            return ("uint(\(size).\(component))", .scalar(.uint))
        default:
            throw MSLTranslationError("texture method '\(method)' is not supported on OpenGL ES 3.1", at: location)
        }
    }

    // MARK: Conversions

    /// `convert` in GLSL, which converts nothing implicitly and has no
    /// abstract literals: a literal is written in its target type, anything
    /// else through the type's constructor (GLSL's conversions, bools
    /// among them).
    func convertGLSL(_ code: String, from: ShaderType, to: ShaderType) -> String {
        let target = to.concrete
        switch (from, target) {
        case (.scalar(let s), .scalar(let t)):
            if s.isAbstract, let literal = glslLiteral(code, to: t) { return literal }
            if s.concrete == t { return code }
            return "\(t.glsl)(\(code))"
        case (.scalar(let s), .vector(let t, let n)):
            let scalar = convertGLSL(code, from: .scalar(s), to: .scalar(t))
            return "\(spellVector(t, n))(\(scalar))"
        case (.vector(let s, let m), .vector(let t, let n)) where m == n:
            if s.concrete == t { return code }
            return "\(spellVector(t, n))(\(code))"
        case (.vector(let s, let m), .vector(let t, let n)) where m > n:
            let swizzle = String("xyzw".prefix(n))
            return convertGLSL("(\(code)).\(swizzle)", from: .vector(s, n), to: .vector(t, n))
        default:
            return code
        }
    }

    /// `as_type<T>(x)`: the bits of x as T.
    func glslBitcast(_ code: String, from: ShaderType, to: ShaderType) -> String {
        guard let source = from.scalar?.concrete, let target = to.scalar?.concrete, source != target else { return code }
        switch (source, target) {
        case (.float, .int): return "floatBitsToInt(\(code))"
        case (.float, .uint): return "floatBitsToUint(\(code))"
        case (.int, .float): return "intBitsToFloat(\(code))"
        case (.uint, .float): return "uintBitsToFloat(\(code))"
        default: return "\(to.glsl)(\(code))"
        }
    }

    // MARK: Built-in functions

    /// The built-ins GLSL writes otherwise than by a rename; nil for the rest.
    func glslSpecialBuiltin(
        _ name: String, _ typed: [(String, ShaderType)], _ floatArguments: () -> ([String], ShaderType)
    ) throws -> (String, ShaderType)? {
        switch name {
        case "saturate":
            let (parts, common) = floatArguments()
            return ("clamp(\(parts[0]), 0.0, 1.0)", common)
        case "fma":
            let (parts, common) = floatArguments()
            guard parts.count == 3 else { return nil }
            return ("(\(parts[0]) * \(parts[1]) + \(parts[2]))", common)
        case "clz":
            guard let (code, type) = typed.first else { return nil }
            return ("\(type.concrete.glsl)(31 - findMSB(\(code)))", type.concrete)
        case "ctz":
            guard let (code, type) = typed.first else { return nil }
            let zero = glslZero(type.concrete)
            let bits = convertGLSL("32", from: .scalar(.abstractInt), to: type.concrete)
            return ("(\(code) == \(zero) ? \(bits) : \(type.concrete.glsl)(findLSB(\(code))))", type.concrete)
        case "extract_bits":
            guard typed.count == 3 else { return nil }
            let offset = convertGLSL(typed[1].0, from: typed[1].1, to: .scalar(.int))
            let bits = convertGLSL(typed[2].0, from: typed[2].1, to: .scalar(.int))
            return ("bitfieldExtract(\(typed[0].0), \(offset), \(bits))", typed[0].1.concrete)
        case "insert_bits":
            guard typed.count == 4 else { return nil }
            let offset = convertGLSL(typed[2].0, from: typed[2].1, to: .scalar(.int))
            let bits = convertGLSL(typed[3].0, from: typed[3].1, to: .scalar(.int))
            let insert = convertGLSL(typed[1].0, from: typed[1].1, to: typed[0].1.concrete)
            return ("bitfieldInsert(\(typed[0].0), \(insert), \(offset), \(bits))", typed[0].1.concrete)
        default:
            return nil
        }
    }

    static let glslRenamedBuiltins: [String: String] = [
        "fabs": "abs", "fmin": "min", "fmax": "max", "rsqrt": "inversesqrt", "powr": "pow", "rint": "roundEven",
        "dfdx": "dFdx", "dfdy": "dFdy", "atan2": "atan", "faceforward": "faceforward",
        "popcount": "bitCount", "reverse_bits": "bitfieldReverse", "extract_bits": "bitfieldExtract",
        "insert_bits": "bitfieldInsert",
        "pack_float_to_unorm4x8": "packUnorm4x8", "pack_float_to_snorm4x8": "packSnorm4x8",
        "unpack_unorm4x8_to_float": "unpackUnorm4x8", "unpack_snorm4x8_to_float": "unpackSnorm4x8",
        "pack_float_to_unorm2x16": "packUnorm2x16", "unpack_unorm2x16_to_float": "unpackUnorm2x16",
        "pack_half_to_unorm2x16": "packHalf2x16",
    ]

    /// A built-in function's GLSL name, from its WGSL one.
    func glslBuiltinName(_ name: String, wgsl: String) -> String {
        if let renamed = ShaderGenerator.glslRenamedBuiltins[name] { return renamed }
        switch wgsl {
        case "dpdx": return "dFdx"
        case "dpdy": return "dFdy"
        case "inverseSqrt": return "inversesqrt"
        case "faceForward": return "faceforward"
        default: return wgsl
        }
    }
}

/// Where a GLSL shader's sampler comes from: Metal's sampler(n), or a
/// constexpr sampler the shader declares.
enum GLSLSamplerSource {
    case index(Int)
    case inline(ShaderInlineSampler)
}
