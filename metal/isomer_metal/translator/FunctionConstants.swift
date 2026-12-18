// Metal's function constants: `constant bool hasFog [[function_constant(0)]];`,
// given values when a function is made (`makeFunction(name:constantValues:)`).
// The translator specializes the parsed source for a set of values before
// translating it, as Metal compiles a specialized function:
//
// - a function constant with a value becomes a constant global with that
//   value;
// - `is_function_constant_defined(c)` becomes `true` or `false`;
// - an `if` or `?:` whose condition is then known keeps only the branch
//   taken, so code guarded by an undefined constant goes;
// - a struct field or parameter marked `[[function_constant(c)]]` is kept
//   when `c` is true and removed when it is false.
//
// Function constants may be bool, int, uint, float and half, and vectors of
// two to four of them (bool2, int3, uint4, float2, half4…). A constant of
// another type (short, a matrix, an array) may be declared, as on Apple's:
// it fails only where code that is translated uses it, naming it
// (`MSLTranslationError.unsupportedFunctionConstant`). So does a constant
// used with no value (`MSLTranslationError.missingFunctionConstant`). A value
// of the wrong type, and a float or half that isn't finite, fail when the
// function is specialized. Nothing gets a default.
//
// The values are substituted into the source as constants, not passed as
// WGSL `override`s: GLSL ES has none, a field or parameter that goes with
// its constant changes the shader's interface, which an override can't, and
// WGSL's overrides are scalars only. Isomer's Metal translates a function
// once for each set of values instead, and keeps it (`IsomerLibrary` in
// metal/metal/Device.swift).

/// A function constant's value.
public indirect enum MSLConstantValue: Sendable, Equatable, CustomStringConvertible {
    case bool(Bool)
    case int(Int32)
    case uint(UInt32)
    case float(Float)
    /// A half's value. Every half is a float, and the translator's halves
    /// are floats (f32 in WGSL, float in GLSL ES).
    case half(Float)
    /// Two to four components of one scalar type: a `float3`, a `bool2`, a
    /// `half4`.
    case vector([MSLConstantValue])

    /// The MSL type it is a value of.
    public var typeName: String {
        switch self {
        case .bool: return "bool"
        case .int: return "int"
        case .uint: return "uint"
        case .float: return "float"
        case .half: return "half"
        case .vector(let components): return (components.first?.typeName ?? "float") + "\(components.count)"
        }
    }

    public var description: String {
        switch self {
        case .bool(let value): return "\(value)"
        case .int(let value): return "\(value)"
        case .uint(let value): return "\(value)u"
        case .float(let value): return "\(value)"
        case .half(let value): return "\(value)h"
        case .vector(let components): return "\(typeName)(\(components.map(\.description).joined(separator: ", ")))"
        }
    }

    /// Whether it is a scalar, or a vector of two to four scalars of one type.
    var isWellFormed: Bool {
        guard case .vector(let components) = self else { return true }
        guard (2...4).contains(components.count), let first = components.first else { return false }
        return components.allSatisfy { component in
            if case .vector = component { return false }
            return component.typeName == first.typeName
        }
    }

    /// A float or half in it that isn't finite.
    var nonFinite: Float? {
        switch self {
        case .float(let value), .half(let value): return value.isFinite ? nil : value
        case .vector(let components): return components.lazy.compactMap(\.nonFinite).first
        default: return nil
        }
    }

    func literal(at location: MSLSourceLocation) -> MSLExprKind {
        switch self {
        case .bool(let value): return .bool(value)
        case .int(let value):
            // As MSL would write it: a negative literal is a unary minus.
            // Int32.min's magnitude is no int, in GLSL as in MSL: written as
            // `-2147483647 - 1`.
            if value == .min {
                let largest = MSLExpr(kind: .unary("-", MSLExpr(kind: .integer("2147483647"), location: location)), location: location)
                return .binary("-", largest, MSLExpr(kind: .integer("1"), location: location))
            }
            if value < 0 { return .unary("-", MSLExpr(kind: .integer(String(value.magnitude)), location: location)) }
            return .integer(String(value))
        case .uint(let value): return .integer("\(value)u")
        case .float(let value), .half(let value):
            var text = "\(value.magnitude)"
            if !text.contains(".") && !text.contains("e") { text += ".0" }
            if value.sign == .minus { return .unary("-", MSLExpr(kind: .float(text), location: location)) }
            return .float(text)
        case .vector(let components):
            // `float3(1.0, -2.0, 0.5)`, as MSL constructs it.
            return .construct(
                MSLTypeSpec(name: typeName),
                components.map { MSLExpr(kind: $0.literal(at: location), location: location) },
                braces: false)
        }
    }
}

/// A function constant the source declares.
public struct MSLFunctionConstant: Sendable, Equatable {
    public var name: String
    /// Its type: `bool`, `int`, `uint`, `float`, `half` or a vector of one
    /// (`float3`), with aliases (`int32_t`, a `typedef`) resolved; for a type
    /// the translator doesn't take, as written.
    public var typeName: String
    public var index: Int
    /// Whether the translator takes its type. One it doesn't is an error only
    /// where a function that is translated uses it.
    public var isSupported: Bool
}

extension MSLTranslator {
    /// The types a function constant may have, by the names MSL spells them.
    static let functionConstantTypes: [String: String] = {
        var types: [String: String] = [
            "bool": "bool", "int": "int", "int32_t": "int", "uint": "uint", "uint32_t": "uint",
            "unsigned": "uint", "float": "float", "half": "half",
        ]
        for scalar in ["bool", "int", "uint", "float", "half"] {
            for count in 2...4 { types["\(scalar)\(count)"] = "\(scalar)\(count)" }
        }
        return types
    }()

    /// What the error for a function constant of a type the translator
    /// doesn't take says it takes.
    public static let functionConstantTypesTaken =
        "bool, int, uint, float and half function constants and their vectors (bool2…bool4, int2…, uint2…, float2…, half2…half4)"

    /// The type of a function constant declared as `global`, canonical, or
    /// nil where the translator doesn't take it.
    static func functionConstantType(of global: MSLVarDecl, in unit: MSLTranslationUnit) -> String? {
        guard global.type.templateArguments.isEmpty, global.arraySize == nil, !global.arrayUnsized else { return nil }
        let written = unit.typeAliases[global.type.name]?.name ?? global.type.name
        if let alias = unit.typeAliases[global.type.name], !alias.templateArguments.isEmpty { return nil }
        return functionConstantTypes[written]
    }

    /// The function constants the source declares, in its order, those of a
    /// type the translator doesn't take among them (`isSupported` false).
    /// Throws for a declaration Metal wouldn't take either: no index, a value
    /// in the source, two constants with one index.
    public func functionConstants() throws -> [MSLFunctionConstant] {
        var constants: [MSLFunctionConstant] = []
        var indices: [Int: String] = [:]
        for global in unit.globals {
            guard let attribute = global.attributes.first(where: { $0.name == "function_constant" }) else { continue }
            guard let index = attribute.integerArgument, attribute.arguments.count == 1 else {
                throw MSLTranslationError("function_constant(…) on '\(global.name)' needs an index (a number)", at: global.location)
            }
            if global.initializer != nil || global.constructorArguments != nil {
                throw MSLTranslationError("function constant '\(global.name)' can't have a value in the source: it is given one when the function is made", at: global.location)
            }
            if let other = indices[index] {
                throw MSLTranslationError("function constants '\(other)' and '\(global.name)' both have index \(index)", at: global.location)
            }
            indices[index] = global.name
            let typeName = MSLTranslator.functionConstantType(of: global, in: unit)
            let written = "\(global.type)" + (global.arraySize != nil || global.arrayUnsized ? "[]" : "")
            constants.append(MSLFunctionConstant(
                name: global.name, typeName: typeName ?? written, index: index, isSupported: typeName != nil))
        }
        return constants
    }

    /// The source specialized for function constants' values: by name
    /// first, then by index, as Metal looks them up. A constant with no
    /// value stays undefined: `is_function_constant_defined` is false for
    /// it, and translating code that uses it fails.
    ///
    /// `unrepresentable` names constants given a value of a type the
    /// translator doesn't take (a `short`, say): defined, so
    /// `is_function_constant_defined` is true, but failing where they're used,
    /// as does any value given to a constant of a type it doesn't take.
    public func specialized(
        byName: [String: MSLConstantValue] = [:], byIndex: [Int: MSLConstantValue] = [:],
        unrepresentable: Set<String> = []
    ) throws -> MSLTranslator {
        var values: [String: MSLConstantValue] = [:]
        var declared: Set<String> = []
        var definedUnsupported: Set<String> = []
        for constant in try functionConstants() {
            declared.insert(constant.name)
            let value = byName[constant.name] ?? byIndex[constant.index]
            guard constant.isSupported else {
                if value != nil || unrepresentable.contains(constant.name) { definedUnsupported.insert(constant.name) }
                continue
            }
            guard let value else { continue }
            guard value.isWellFormed else {
                throw MSLTranslationError(
                    "function constant '\(constant.name)' (index \(constant.index)) was given \(value): a vector has two to four components of one scalar type")
            }
            guard value.typeName == constant.typeName else {
                throw MSLTranslationError(
                    "function constant '\(constant.name)' (index \(constant.index)) is a \(constant.typeName) but was given a \(value.typeName) (\(value))")
            }
            if let f = value.nonFinite {
                throw MSLTranslationError(
                    "function constant '\(constant.name)' (index \(constant.index)) was given \(f): a shader's float constant has to be finite (WGSL and GLSL have no literal for it)")
            }
            values[constant.name] = value
        }
        var specializer = FunctionConstantSpecializer(
            unit: unit, declared: declared, values: values, definedUnsupported: definedUnsupported)
        return MSLTranslator(unit: try specializer.specialize())
    }
}

/// Rewrites a translation unit for function constants' values
/// (`MSLTranslator.specialized`).
struct FunctionConstantSpecializer {
    var unit: MSLTranslationUnit
    /// Every function constant the source declares.
    let declared: Set<String>
    /// Those given a value.
    let values: [String: MSLConstantValue]
    /// Those of a type the translator doesn't take that were given a value:
    /// defined, but an error where they're used.
    let definedUnsupported: Set<String>
    /// Constant globals whose value is a known bool (function constants and
    /// the constants made from them), for folding conditions.
    var knownBools: [String: Bool] = [:]

    init(
        unit: MSLTranslationUnit, declared: Set<String>, values: [String: MSLConstantValue],
        definedUnsupported: Set<String> = []
    ) {
        self.unit = unit
        self.declared = declared
        self.values = values
        self.definedUnsupported = definedUnsupported
    }

    mutating func specialize() throws -> MSLTranslationUnit {
        var globals: [MSLVarDecl] = []
        for var global in unit.globals {
            if declared.contains(global.name) {
                if let value = values[global.name] {
                    global.attributes.removeAll { $0.name == "function_constant" }
                    global.initializer = MSLExpr(kind: value.literal(at: global.location), location: global.location)
                    if case .bool(let b) = value { knownBools[global.name] = b }
                }
                // Undefined: kept as it is, an error where it is used.
                globals.append(global)
                continue
            }
            if let initializer = global.initializer {
                global.initializer = try rewrite(initializer, shadowed: [])
                if global.type.name == "bool", global.arraySize == nil, !global.arrayUnsized,
                   case .bool(let b)? = global.initializer?.kind {
                    knownBools[global.name] = b
                }
            }
            globals.append(global)
        }
        unit.globals = globals

        var structs: [MSLStruct] = []
        for var s in unit.structs {
            var fields: [MSLStructField] = []
            for var field in s.fields {
                guard try keep(&field.attributes, s.name + "." + field.name, at: field.location) else { continue }
                fields.append(field)
            }
            s.fields = fields
            structs.append(s)
        }
        unit.structs = structs

        var functions: [MSLFunction] = []
        for var function in unit.functions {
            var parameters: [MSLParameter] = []
            for var parameter in function.parameters {
                guard try keep(&parameter.attributes, parameter.name, at: parameter.location) else { continue }
                parameters.append(parameter)
            }
            function.parameters = parameters
            let shadowed = Set(parameters.map(\.name)).union(declaredNames(in: function.body))
            function.body = try function.body.map { try rewrite($0, shadowed: shadowed) }
            functions.append(function)
        }
        unit.functions = functions
        return unit
    }

    /// Whether a field or parameter marked `[[function_constant(c)]]` stays:
    /// removes the attribute when `c` is known, leaves it (an error where
    /// it's used) when `c` is undefined.
    func keep(_ attributes: inout [MSLAttribute], _ name: String, at location: MSLSourceLocation) throws -> Bool {
        guard let attribute = attributes.first(where: { $0.name == "function_constant" }) else { return true }
        guard attribute.arguments.count == 1, let constant = attribute.arguments.first, isIdentifier(constant) else {
            throw MSLTranslationError("function_constant(…) on '\(name)' needs a bool constant's name", at: location)
        }
        guard declared.contains(constant) || unit.globals.contains(where: { $0.name == constant }) else {
            throw MSLTranslationError("function_constant(\(constant)) on '\(name)': '\(constant)' is not a constant", at: location)
        }
        if declared.contains(constant), let value = values[constant], value.typeName != "bool" {
            throw MSLTranslationError("function_constant(\(constant)) on '\(name)': '\(constant)' is a \(value.typeName), not a bool", at: location)
        }
        guard let present = knownBools[constant] else { return true }
        attributes.removeAll { $0.name == "function_constant" }
        return present
    }

    func isIdentifier(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first, first == "_" || (first.properties.isAlphabetic) else { return false }
        return text.unicodeScalars.allSatisfy { $0 == "_" || $0.properties.isAlphabetic || ("0"..."9").contains($0) }
    }

    // MARK: Conditions

    /// The value of a bool expression made of known constants, or nil.
    func boolValue(_ expression: MSLExpr, shadowed: Set<String>) -> Bool? {
        switch expression.kind {
        case .bool(let b):
            return b
        case .identifier(let name):
            return shadowed.contains(name) ? nil : knownBools[name]
        case .call(let callee, let arguments):
            if case .identifier("is_function_constant_defined") = callee.kind, arguments.count == 1,
               case .identifier(let name) = arguments[0].kind, declared.contains(name) {
                return values[name] != nil || definedUnsupported.contains(name)
            }
            return nil
        case .unary("!", let operand):
            return boolValue(operand, shadowed: shadowed).map { !$0 }
        case .binary("&&", let a, let b):
            let x = boolValue(a, shadowed: shadowed)
            if x == false { return false }  // `b` isn't evaluated
            let y = boolValue(b, shadowed: shadowed)
            if let x, let y { return x && y }
            // `a && false`: false, but `a` still runs; folded only where it does nothing.
            if y == false, isPure(a) { return false }
            return nil
        case .binary("||", let a, let b):
            let x = boolValue(a, shadowed: shadowed)
            if x == true { return true }  // `b` isn't evaluated
            let y = boolValue(b, shadowed: shadowed)
            if let x, let y { return x || y }
            // `a || true`: true, but `a` still runs; folded only where it does nothing.
            if y == true, isPure(a) { return true }
            return nil
        case .binary(let op, let a, let b) where op == "==" || op == "!=":
            guard let x = boolValue(a, shadowed: shadowed), let y = boolValue(b, shadowed: shadowed) else { return nil }
            return op == "==" ? x == y : x != y
        case .ternary(let condition, let a, let b):
            guard let c = boolValue(condition, shadowed: shadowed) else { return nil }
            return boolValue(c ? a : b, shadowed: shadowed)
        default:
            return nil
        }
    }

    /// Whether evaluating `expression` does nothing but answer its value: no
    /// call (a helper may write memory, an atomic does), assignment,
    /// increment or texture write. Conservative: a call is never pure, but
    /// `is_function_constant_defined` and conversions are.
    func isPure(_ expression: MSLExpr) -> Bool {
        switch expression.kind {
        case .integer, .float, .bool, .identifier, .qualified:
            return true
        case .member(let base, _):
            return isPure(base)
        case .index(let base, let index):
            return isPure(base) && isPure(index)
        case .call(let callee, let arguments):
            if case .identifier("is_function_constant_defined") = callee.kind { return true }
            return false
        case .construct(_, let arguments, _), .initializerList(let arguments):
            return arguments.allSatisfy(isPure)
        case .unary(let op, let operand):
            return op != "++" && op != "--" && isPure(operand)
        case .postfix:
            return false
        case .binary(_, let a, let b):
            return isPure(a) && isPure(b)
        case .assign:
            return false
        case .ternary(let condition, let a, let b):
            return isPure(condition) && isPure(a) && isPure(b)
        case .templateCall(let name, _, let arguments):
            return ["as_type", "static_cast", "reinterpret_cast"].contains(name) && arguments.allSatisfy(isPure)
        }
    }

    /// Whether folding `expression` to its value is wanted: a condition on
    /// constants, not a plain literal.
    func isFoldable(_ expression: MSLExpr) -> Bool {
        switch expression.kind {
        case .identifier, .call, .unary("!", _), .binary("&&", _, _), .binary("||", _, _),
             .binary("==", _, _), .binary("!=", _, _), .ternary:
            return true
        default:
            return false
        }
    }

    // MARK: Rewriting

    func rewrite(_ expression: MSLExpr, shadowed: Set<String>) throws -> MSLExpr {
        if isFoldable(expression), let value = boolValue(expression, shadowed: shadowed) {
            return MSLExpr(kind: .bool(value), location: expression.location)
        }
        func r(_ e: MSLExpr) throws -> MSLExpr { try rewrite(e, shadowed: shadowed) }
        var result = expression
        switch expression.kind {
        case .integer, .float, .bool, .identifier, .qualified:
            break
        case .member(let base, let name):
            result.kind = .member(try r(base), name)
        case .index(let base, let index):
            result.kind = .index(try r(base), try r(index))
        case .call(let callee, let arguments):
            if case .identifier("is_function_constant_defined") = callee.kind {
                guard arguments.count == 1, case .identifier(let name) = arguments[0].kind, declared.contains(name) else {
                    throw MSLTranslationError("is_function_constant_defined(…) takes a function constant's name", at: expression.location)
                }
            }
            result.kind = .call(try r(callee), try arguments.map(r))
        case .construct(let type, let arguments, let braces):
            result.kind = .construct(type, try arguments.map(r), braces: braces)
        case .initializerList(let elements):
            result.kind = .initializerList(try elements.map(r))
        case .unary(let op, let operand):
            result.kind = .unary(op, try r(operand))
        case .postfix(let op, let operand):
            result.kind = .postfix(op, try r(operand))
        case .binary(let op, let a, let b):
            // `defined(c) && c`: the side not taken is never translated.
            if op == "&&", boolValue(a, shadowed: shadowed) == false { return MSLExpr(kind: .bool(false), location: expression.location) }
            if op == "||", boolValue(a, shadowed: shadowed) == true { return MSLExpr(kind: .bool(true), location: expression.location) }
            result.kind = .binary(op, try r(a), try r(b))
        case .assign(let op, let target, let value):
            result.kind = .assign(op, try r(target), try r(value))
        case .ternary(let condition, let a, let b):
            if let c = boolValue(condition, shadowed: shadowed) { return try r(c ? a : b) }
            result.kind = .ternary(try r(condition), try r(a), try r(b))
        case .templateCall(let name, let types, let arguments):
            result.kind = .templateCall(name, types, try arguments.map(r))
        }
        return result
    }

    func rewrite(_ statement: MSLStmt, shadowed: Set<String>) throws -> MSLStmt {
        func e(_ x: MSLExpr) throws -> MSLExpr { try rewrite(x, shadowed: shadowed) }
        func s(_ x: MSLStmt) throws -> MSLStmt { try rewrite(x, shadowed: shadowed) }
        switch statement {
        case .block(let statements):
            return .block(try statements.map(s))
        case .declaration(let declarations):
            return .declaration(try declarations.map { declaration in
                var d = declaration
                if let initializer = d.initializer { d.initializer = try e(initializer) }
                if let size = d.arraySize { d.arraySize = try e(size) }
                if let arguments = d.constructorArguments { d.constructorArguments = try arguments.map(e) }
                return d
            })
        case .expression(let x):
            return .expression(try e(x))
        case .ifStmt(let condition, let then, let otherwise):
            if let c = boolValue(condition, shadowed: shadowed) {
                if c { return try s(then) }
                return try otherwise.map(s) ?? .empty
            }
            return .ifStmt(try e(condition), try s(then), try otherwise.map(s))
        case .forStmt(let initial, let condition, let step, let body):
            return .forStmt(try initial.map(s), try condition.map(e), try step.map(e), try s(body))
        case .whileStmt(let condition, let body):
            return .whileStmt(try e(condition), try s(body))
        case .doWhile(let body, let condition):
            return .doWhile(try s(body), try e(condition))
        case .switchStmt(let value, let cases):
            return .switchStmt(try e(value), try cases.map { c in
                MSLSwitchCase(values: try c.values?.map(e), body: try c.body.map(s))
            })
        case .returnStmt(let value, let location):
            return .returnStmt(try value.map(e), location)
        case .breakStmt, .continueStmt, .discard, .empty:
            return statement
        }
    }

    /// The names a function's body declares: a local of a constant's name
    /// hides it, so conditions on that name aren't folded.
    func declaredNames(in statements: [MSLStmt]) -> Set<String> {
        var names: Set<String> = []
        func visit(_ statement: MSLStmt) {
            switch statement {
            case .block(let statements): statements.forEach(visit)
            case .declaration(let declarations): declarations.forEach { names.insert($0.name) }
            case .ifStmt(_, let then, let otherwise): visit(then); otherwise.map(visit)
            case .forStmt(let initial, _, _, let body): initial.map(visit); visit(body)
            case .whileStmt(_, let body), .doWhile(let body, _): visit(body)
            case .switchStmt(_, let cases): cases.forEach { $0.body.forEach(visit) }
            default: break
            }
        }
        statements.forEach(visit)
        return names
    }
}
