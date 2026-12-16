import Foundation
import SwiftFFIIRLibrary

// The Kotlin backend: a facade object + interface wrapper classes calling the
// shared C ABI through the generated JNI adapter (docs/bridge_v2.md). Erased
// values (structs, Result values, generic arguments, closure arguments and
// results) cross as blob ByteArrays via the swiftffi.BridgeBlob codec;
// callback objects (closures, foreign interface dispatchers, async
// completions) cross as swiftffi.SwiftClosure, and Swift's closures cross
// out as Kotlin functions holding a swiftffi.SwiftClosureHandle.
extension Generator {
    func kotlinType(_ swift: String, generics: Set<String> = []) -> String {
        switch swift {
        case "Int": return "Long"
        case "Int32": return "Int"
        case "Double": return "Double"
        case "Bool": return "Boolean"
        case "String": return "String"
        case "[UInt8]": return "ByteArray"
        case "[String]": return "List<String>"
        case "Void", "()": return "Unit"
        default:
            if generics.contains(swift) { return swift }
            if isStruct(swift) || isEnum(swift) { return swift }
            if let success = resultSuccess(swift) {
                return "Result<\(kotlinType(success, generics: generics))>"
            }
            return module.interfaceNames.contains(swift) ? swift : "Long"
        }
    }

    /// The raw external's parameter type for one bridged value.
    func kotlinRawType(_ swift: String, generics: Set<String> = []) -> String {
        switch swift {
        case "Int": return "Long"
        case "Int32": return "Int"
        case "Double": return "Double"
        case "Bool": return "Boolean"
        case "String", "[UInt8]": return "ByteArray"
        case "Void", "()": return "Unit"
        default:
            if isBlob(swift, generics: generics) { return "ByteArray" }
            return "Long"
        }
    }

    /// The element of a list an interface method takes or returns (the lists
    /// validation allows, crossing as LIST blobs), else nil.
    func kotlinListElement(_ swift: String) -> String? {
        ["[Int]": "Int", "[Int32]": "Int32", "[Double]": "Double", "[Bool]": "Bool", "[String]": "String"][swift]
    }

    /// An interface method's parameter or return type: a list as a Kotlin
    /// `List` of its element, else as elsewhere.
    func kotlinMethodType(_ swift: String, returning: Bool = false) -> String {
        if let element = kotlinListElement(swift) { return "List<\(kotlinType(element))>" }
        return returning ? kotlinType(swift) : kotlinReturnType(swift)
    }

    /// A decoded LIST blob (`value`) as the Kotlin list of `swift`'s element:
    /// each item checked as it is taken out, so a wrong element fails there
    /// with its type, not later in the consumer's code.
    func kotlinListDecode(_ value: String, _ swift: String) -> String? {
        guard let element = kotlinListElement(swift) else { return nil }
        return "(\(value) as swiftffi.BridgeList).items.map { it as \(kotlinType(element)) }"
    }

    /// Declared return types name the concrete Swift-owned wrapper (so `close()`
    /// and `use { }` are visible); parameters accept the interface contract,
    /// which consumers may implement themselves.
    func kotlinReturnType(_ swift: String, generics: Set<String> = []) -> String {
        module.interfaceNames.contains(swift) ? "Swift\(swift)" : kotlinType(swift, generics: generics)
    }

    /// Kotlin hard keywords that cannot be used bare as identifiers.
    static let kotlinKeywords: Set<String> = [
        "as", "break", "class", "continue", "do", "else", "false", "for", "fun",
        "if", "in", "interface", "is", "null", "object", "package", "return",
        "super", "this", "throw", "true", "try", "typealias", "typeof", "val",
        "var", "when", "while",
    ]

    func kotlinParameterName(_ label: String, _ index: Int) -> String {
        if label == "_" { return "arg\(index)" }
        return Self.kotlinKeywords.contains(label) ? "`\(label)`" : label
    }

    /// The Kotlin parameter declaration for one bridged parameter.
    func kotlinParamDecl(
        _ parameter: FFIParameter, index: Int, generics: Set<String>
    ) -> String {
        let name = kotlinParameterName(parameter.label, index)
        if let closure = parameter.closure {
            let elements = closure.parameters.map { kotlinType($0, generics: generics) }
            let ret = kotlinType(closure.returnType, generics: generics)
            return "\(name): (\(elements.joined(separator: ", "))) -> \(ret)"
        }
        return "\(name): \(kotlinType(parameter.type, generics: generics))"
    }

    /// The raw argument expression(s) for one idiomatic Kotlin value.
    func kotlinRawArgs(
        _ parameter: FFIParameter, index: Int, generics: Set<String>
    ) -> [String] {
        let name = kotlinParameterName(parameter.label, index)
        if let closure = parameter.closure {
            return [kotlinClosureWrapper(name, closure, generics: generics)]
        }
        switch parameter.type {
        case "String": return ["\(name).toByteArray(Charsets.UTF_8)"]
        case "Int", "Int32", "Double", "Bool", "[UInt8]": return [name]
        default:
            if isEnum(parameter.type) {
                return ["swiftffi.BridgeBlob.encode(\(name).rawValue)"]
            }
            if isBlob(parameter.type, generics: generics) {
                return ["swiftffi.BridgeBlob.encode(\(name))"]
            }
            if module.interfaceNames.contains(parameter.type) {
                return [
                    "(\(name) as? Swift\(parameter.type))?.borrowHandle() ?: 0L",
                    "if (\(name) is Swift\(parameter.type)) null else ForeignDispatcher_\(parameter.type)(\(name))",
                ]
            }
            return [name]
        }
    }

    /// Wraps a Kotlin lambda in the SwiftClosure dispatcher shape.
    func kotlinClosureWrapper(
        _ name: String, _ closure: FFIClosureType, generics: Set<String>
    ) -> String {
        var body: [String] = []
        if !closure.parameters.isEmpty {
            body.append("val r = swiftffi.BlobReader(args)")
        }
        var callArgs: [String] = []
        for (index, element) in closure.parameters.enumerated() {
            body.append(
                "val a\(index) = \(kotlinDecodedValue(element, "swiftffi.BridgeBlob.decodeValue(r)", generics: generics))")
            callArgs.append("a\(index)")
        }
        let call = "\(name)(\(callArgs.joined(separator: ", ")))"
        if isVoid(closure.returnType) {
            body.append("\(call)")
            body.append("ByteArray(0)")
        } else if isEnum(closure.returnType) {
            body.append("swiftffi.BridgeBlob.encode(\(call).rawValue)")
        } else {
            body.append("swiftffi.BridgeBlob.encode(\(call))")
        }
        return "swiftffi.SwiftClosure { args -> \(body.joined(separator: "; ")) }"
    }

    /// The Kotlin function type of a closure.
    func kotlinFunctionType(_ closure: FFIClosureType, generics: Set<String> = []) -> String {
        let elements = closure.parameters.map { kotlinType($0, generics: generics) }
        return "(\(elements.joined(separator: ", "))) -> \(kotlinType(closure.returnType, generics: generics))"
    }

    /// The blob-encode statement for one Kotlin value into the writer `w`.
    func kotlinEncodeStatement(_ swift: String, _ expr: String) -> String {
        if isEnum(swift) { return "swiftffi.BridgeBlob.encodeValue(w, \(expr).rawValue)" }
        return "swiftffi.BridgeBlob.encodeValue(w, \(expr))"
    }

    /// A decoded blob value (`value`, `Any?`) as the Kotlin value of `swift`.
    func kotlinDecodedValue(_ swift: String, _ value: String, generics: Set<String> = []) -> String {
        if isEnum(swift) { return "\(swift).fromRaw(\(value)!!)" }
        if swift.hasPrefix("Result<") {
            return "swiftffi.BridgeBlob.asResult(\(value)) as \(kotlinType(swift, generics: generics))"
        }
        if let list = kotlinListDecode(value, swift) { return list }
        return "\(value) as \(kotlinType(swift, generics: generics))"
    }

    /// A top-level factory turning a Swift closure's +1 handle into the
    /// Kotlin function that owns it (released by `swiftffi.SwiftClosureHandle`
    /// when the function is collected). Generic closures get a reified inline
    /// factory (the facade functions calling it are inline).
    func kotlinClosureFactory(
        _ name: String, _ closure: FFIClosureType, className: String, genericParameters: [String] = []
    ) -> String {
        let generics = Set(genericParameters)
        let params = closure.parameters.enumerated()
            .map { "a\($0.offset): \(kotlinType($0.element, generics: generics))" }
            .joined(separator: ", ")
        var body: [String] = ["val w = swiftffi.BlobWriter()"]
        for (index, element) in closure.parameters.enumerated() {
            body.append(kotlinEncodeStatement(element, "a\(index)"))
        }
        if isVoid(closure.returnType) {
            body.append("owner.call(w.toByteArray())")
            body.append("Unit")
        } else {
            if isEnum(closure.returnType) || closure.returnType.hasPrefix("Result<") || kotlinListElement(closure.returnType) != nil {
                body.append("val result = owner.call(w.toByteArray())")
                body.append(kotlinDecodedValue(closure.returnType, "result", generics: generics))
            } else {
                body.append("owner.call(w.toByteArray()) as \(kotlinType(closure.returnType, generics: generics))")
            }
        }
        let arrow = params.isEmpty ? "" : "\(params) ->"
        let prefix = genericParameters.isEmpty
            ? "internal fun "
            : "@PublishedApi\ninternal inline fun <\(genericParameters.map { "reified \($0) : Any" }.joined(separator: ", "))> "
        return """

            /** Wraps a Swift closure's +1 handle as the Kotlin function owning it. */
            @Suppress("UNCHECKED_CAST")
            \(prefix)\(name)(handle: Long): \(kotlinFunctionType(closure, generics: generics)) {
              val owner = swiftffi.SwiftClosureHandle(handle, \(className)Native::\(jniClosureCallName()), \(className)Native::\(jniClosureReleaseName()))
              return { \(arrow)
            \(body.map { "    \($0)\n" }.joined())  }
            }

            """
    }

    /// The factory name for a function's returned closure.
    func kotlinReturnedClosureFactory(_ function: FFIFunction) -> String { "swiftClosure_\(function.name)" }

    /// The factory name for Swift's closure argument to a consumer's method.
    func kotlinArgumentClosureFactory(_ interface: FFIInterface, _ method: FFIMethod, _ index: Int) -> String {
        "swiftClosure_\(interface.name)_\(method.name)_\(index)"
    }

    /// An interface method's parameter declaration.
    func kotlinMethodParamDecl(_ parameter: FFIParameter, _ index: Int) -> String {
        let name = kotlinParameterName(parameter.label, index)
        if let closure = parameter.closure { return "\(name): \(kotlinFunctionType(closure))" }
        return "\(name): \(kotlinMethodType(parameter.type))"
    }

    /// Converts a raw return value to its idiomatic Kotlin form.
    func rawToKotlin(
        _ swift: String, _ expr: String, generics: Set<String> = []
    ) -> String {
        switch swift {
        case "String": return "String(\(expr), Charsets.UTF_8)"
        case "Int", "Int32", "Double", "Bool", "[UInt8]": return expr
        default:
            if isEnum(swift) {
                return "\(swift).fromRaw(swiftffi.BridgeBlob.decode(\(expr))!!)"
            }
            if isBlob(swift, generics: generics) {
                if swift.hasPrefix("Result<") {
                    return "swiftffi.BridgeBlob.asResult(swiftffi.BridgeBlob.decode(\(expr))) as \(kotlinType(swift, generics: generics))"
                }
                return "swiftffi.BridgeBlob.decode(\(expr)) as \(kotlinType(swift, generics: generics))"
            }
            if module.interfaceNames.contains(swift) { return "Swift\(swift)(\(expr))" }
            return expr
        }
    }

    func emitKotlin(
        _ module: FFIModule, package: String, className: String, libraryName: String,
        preloadLibraries: [String] = []
    ) -> String {
        let interfaces = module.interfaceNames
        let foreign = foreignInterfaces(module)
        let hasThrowing = module.functions.contains { $0.isThrowing && !$0.isAsync }
            || module.interfaces.contains { $0.methods.contains(where: \.isThrowing) }
        let hasAsync = module.functions.contains(where: \.isAsync)
        let hasAsyncMethods = module.interfaces.contains { $0.methods.contains(where: \.isAsync) }
        let hasClosureHandles = usesClosureHandles(module)
        let hasMethodClosures = module.interfaces.contains { $0.methods.contains(where: takesClosure) }

        var imports = ""
        if hasThrowing || hasAsync {
            imports += "\nimport swiftffi.SwiftError"
        }
        if hasAsync {
            imports += "\nimport kotlin.coroutines.resume"
            imports += "\nimport kotlin.coroutines.resumeWithException"
            imports += "\nimport kotlin.coroutines.suspendCoroutine"
        }
        if hasAsyncMethods {
            imports += "\nimport kotlin.coroutines.Continuation"
            imports += "\nimport kotlin.coroutines.EmptyCoroutineContext"
            imports += "\nimport kotlin.coroutines.startCoroutine"
        }

        var registrations = ""
        for structure in module.structs {
            registrations +=
                "\n    swiftffi.BridgeCodecs.register(\(structure.name)::class, \(structure.name)Codec)"
        }

        // The libraries this one links against, loaded first (a feature
        // split's loader is asked for them too, in this order).
        let preloads = preloadLibraries.map {
            "swiftffi.NativeLibraries.load(\"\($0)\")\n    "
        }.joined()
        var out = """
            // Generated by swift_ffi. Do not edit.
            //
            // Kotlin bindings for the Swift module in lib\(libraryName).so, over its
            // shared C ABI (via the generated JNI adapter). Ownership follows the
            // swift-java model: wrapper objects own a +1 handle to the Swift
            // instance. Release deterministically with `close()` (or `use { }`);
            // a finalizer backstop releases leaked wrappers when they are collected.
            package \(package)
            \(imports)
            // The raw JNI surface. The object is internal but its members are public:
            // Kotlin mangles the JVM names of `internal` members, which would break
            // the Java_* symbol match. @PublishedApi so inline (reified) facade
            // functions may reach it.
            @PublishedApi
            internal object \(className)Native {
              init {
                \(preloads)swiftffi.NativeLibraries.load("\(libraryName)")\(registrations)
              }

            """

        func rawSignature(
            _ name: String, _ parameters: [FFIParameter], _ returnType: String,
            generics: Set<String>, returnsHandle: Bool, handle: Bool, trailing: String? = nil
        ) -> String {
            var params: [String] = handle ? ["handle: Long"] : []
            for (index, parameter) in parameters.enumerated() {
                if parameter.closure != nil {
                    params.append("p\(index): swiftffi.SwiftClosure")
                } else if interfaces.contains(parameter.type) {
                    // Dual slot: exactly one of (Swift handle, foreign dispatcher).
                    params.append("p\(index): Long")
                    params.append("p\(index)f: swiftffi.SwiftClosure?")
                } else {
                    params.append("p\(index): \(kotlinRawType(parameter.type, generics: generics))")
                }
            }
            if let trailing {
                params.append(trailing)
            }
            let ret: String
            if returnsHandle || interfaces.contains(returnType) {
                ret = ": Long"
            } else if isVoid(returnType) {
                ret = ""
            } else {
                ret = ": \(kotlinRawType(returnType, generics: generics))"
            }
            return "  external fun \(name)(\(params.joined(separator: ", ")))\(ret)\n"
        }

        // Raw externals (bound to the JNI adapter symbols). Async functions take
        // a completion dispatcher; throwing ones surface a pending SwiftError.
        for function in module.functions {
            let generics = Set(function.genericParameters)
            if function.isAsync {
                out += rawSignature(
                    jniFunctionName(function.name), function.parameters, "Void",
                    generics: generics, returnsHandle: false, handle: false,
                    trailing: "completion: swiftffi.SwiftClosure")
            } else {
                out += rawSignature(
                    jniFunctionName(function.name), function.parameters, function.returnType,
                    generics: generics, returnsHandle: function.returnClosure != nil, handle: false)
            }
        }
        for interface in module.interfaces {
            out += rawSignature(
                jniReleaseName(interface.name), [], "Void",
                generics: [], returnsHandle: false, handle: true)
            // Method calls are ordinal-led blob dispatches through the
            // interface's single `_invoke` entry.
            out += "  external fun \(jniInvokeName(interface.name))(handle: Long, ordinal: Int, args: ByteArray): ByteArray\n"
        }
        if hasClosureHandles {
            // Swift closures held by Kotlin functions.
            out += "  external fun \(jniClosureCallName())(handle: Long, args: ByteArray): ByteArray\n"
            out += "  external fun \(jniClosureReleaseName())(handle: Long)\n"
        }
        if hasMethodClosures {
            // Kotlin closures lent to Swift-owned instances' methods.
            out += "  external fun \(jniClosureWrapName())(closure: swiftffi.SwiftClosure): Long\n"
            out += "  external fun \(jniClosureFreeName())(pointer: Long)\n"
        }
        if hasAsyncMethods {
            // The host's answer to an in-flight async interface call.
            out += "  external fun asyncResumeRaw(callId: Int, blob: ByteArray)\n"
        }

        out += "}\n\nobject \(className) {\n"

        // Idiomatic facade functions. `throws` / `Result` returns become
        // kotlin.Result; async becomes suspend (resumed by the completion
        // dispatcher from Swift's executor thread); returned closures become
        // Kotlin functions owning the Swift closure; generic functions are
        // inline+reified over the blob codec.
        for function in module.functions {
            let generics = Set(function.genericParameters)
            let params = function.parameters.enumerated()
                .map { kotlinParamDecl($0.element, index: $0.offset, generics: generics) }
                .joined(separator: ", ")
            let args = function.parameters.enumerated()
                .flatMap { kotlinRawArgs($0.element, index: $0.offset, generics: generics) }
                .joined(separator: ", ")
            let base = function.returnClosure.map { kotlinFunctionType($0, generics: generics) }
                ?? kotlinReturnType(function.returnType, generics: generics)
            let genericClause = function.genericParameters.isEmpty
                ? ""
                : "<\(function.genericParameters.map { "reified \($0) : Any" }.joined(separator: ", "))> "
            let funPrefix = function.genericParameters.isEmpty ? "fun" : "inline fun"

            if function.isAsync {
                let declared = function.isThrowing ? "Result<\(base)>" : base
                let valueExpr: String
                if isVoid(function.returnType) {
                    valueExpr = "Unit"
                } else if interfaces.contains(function.returnType) {
                    valueExpr = "Swift\(function.returnType)((v as swiftffi.SwiftHandle).bits)"
                } else {
                    valueExpr = "v as \(kotlinType(function.returnType))"
                }
                let resume = function.isThrowing
                    ? "cont.resume(Result.success(\(valueExpr)))"
                    : "cont.resume(\(valueExpr))"
                let fail = function.isThrowing
                    ? "cont.resume(Result.failure(SwiftError(v.message)))"
                    : "cont.resumeWithException(SwiftError(v.message))"
                let completionArgs = args.isEmpty ? "" : args + ", "
                out += """

                      suspend fun \(function.name)(\(params)): \(declared) = suspendCoroutine { cont ->
                        \(className)Native.\(jniFunctionName(function.name))(\(completionArgs)swiftffi.SwiftClosure { bytes ->
                          val v = swiftffi.BridgeBlob.decode(bytes)
                          if (v is swiftffi.SwiftErrorMessage) {
                            \(fail)
                          } else {
                            \(resume)
                          }
                          ByteArray(0)
                        })
                      }

                    """
                continue
            }

            let rawCall = "\(className)Native.\(jniFunctionName(function.name))(\(args))"
            // A returned closure: the Kotlin function owning its +1 handle.
            let value: (String) -> String = { raw in
                if function.returnClosure != nil {
                    let typeArguments = function.genericParameters.isEmpty
                        ? "" : "<\(function.genericParameters.joined(separator: ", "))>"
                    return "\(self.kotlinReturnedClosureFactory(function))\(typeArguments)(\(raw))"
                }
                return self.rawToKotlin(function.returnType, raw, generics: generics)
            }
            if function.isThrowing {
                let success = isVoid(function.returnType)
                    ? "{\n      \(rawCall)\n      Result.success(Unit)\n    }"
                    : "{\n      Result.success(\(value(rawCall)))\n    }"
                out += """

                      \(funPrefix) \(genericClause)\(function.name)(\(params)): Result<\(base)> =
                        try \(success) catch (e: SwiftError) {
                          Result.failure(e)
                        }

                    """
            } else if isVoid(function.returnType) {
                out += "\n  \(funPrefix) \(genericClause)\(function.name)(\(params)) {\n    \(rawCall)\n  }\n"
            } else {
                out += "\n  \(funPrefix) \(genericClause)\(function.name)(\(params)): \(base) =\n    \(value(rawCall))\n"
            }
        }

        out += "}\n"

        // The factories wrapping Swift's closures as Kotlin functions.
        for function in module.functions {
            if let closure = function.returnClosure {
                out += kotlinClosureFactory(
                    kotlinReturnedClosureFactory(function), closure, className: className,
                    genericParameters: function.genericParameters)
            }
        }
        for interface in module.interfaces where foreign.contains(interface.name) {
            for method in interface.methods {
                for (index, parameter) in method.parameters.enumerated() {
                    if let closure = parameter.closure {
                        out += kotlinClosureFactory(
                            kotlinArgumentClosureFactory(interface, method, index), closure, className: className)
                    }
                }
            }
        }

        // Exported enums: raw-value copies as enum classes.
        for enumeration in module.enums {
            let rawKotlin = enumeration.rawType == "String" ? "String" : "Long"
            let cases = enumeration.cases.enumerated().map { index, c -> String in
                let raw = c.rawValue.isEmpty
                    ? (enumeration.rawType == "String" ? "\"\(c.name)\"" : "\(index)L")
                    : (enumeration.rawType == "String" ? c.rawValue : c.rawValue + "L")
                return "  \(c.name)(\(raw)),"
            }.joined(separator: "\n")
            out += """

                /** A raw-value copy of the Swift `\(enumeration.name)` enum. */
                enum class \(enumeration.name)(val rawValue: \(rawKotlin)) {
                \(cases)
                  ;

                  companion object {
                    fun fromRaw(raw: Any): \(enumeration.name) =
                      entries.first { it.rawValue == raw }
                  }
                }

                """
        }

        // Exported structs: flat value copies as data classes, with their blob
        // codecs (registered by the Native object's init).
        for structure in module.structs {
            let fields = structure.fields
                .map { "val \($0.name): \(kotlinType($0.type))" }
                .joined(separator: ", ")
            let encodes = structure.fields
                .map { "    swiftffi.BridgeBlob.encodeValue(writer, value.\($0.name))" }
                .joined(separator: "\n")
            let decodes = structure.fields
                .map { "      \($0.name) = swiftffi.BridgeBlob.decodeValue(reader) as \(kotlinType($0.type))," }
                .joined(separator: "\n")
            out += """

                /** A field-wise copy of the Swift `\(structure.name)` value. */
                data class \(structure.name)(\(fields))

                internal object \(structure.name)Codec : swiftffi.StructCodec<\(structure.name)> {
                  override val name = "\(structure.name)"

                  override fun encode(writer: swiftffi.BlobWriter, value: \(structure.name)) {
                    writer.typeHeader(swiftffi.BridgeTags.STRUCT, name)
                    writer.i64(\(structure.fields.count))
                \(encodes)
                  }

                  override fun decodeFields(reader: swiftffi.BlobReader): \(structure.name) =
                    \(structure.name)(
                \(decodes)
                    )
                }

                """
        }

        // Interface contracts + Swift-owned wrapper classes + foreign
        // dispatchers. Consumers may implement the interface themselves and
        // pass it into Swift; Swift calls back through the dispatcher (method
        // ordinal leads the arguments).
        for interface in module.interfaces {
            out += "\ninterface \(interface.name) {\n"
            for method in interface.methods {
                let params = method.parameters.enumerated()
                    .map { kotlinMethodParamDecl($0.element, $0.offset) }
                    .joined(separator: ", ")
                let ret = isVoid(method.returnType) ? "" : ": \(kotlinMethodType(method.returnType, returning: true))"
                // async → suspend (a consumer implementation completes when its
                // coroutine returns; throwing methods throw).
                out += "  \(method.isAsync ? "suspend " : "")fun \(method.name)(\(params))\(ret)\n"
            }
            out += "}\n"

            out += """

                /** Wraps a Swift `\(interface.name)` instance. Owns a +1 handle. */
                class Swift\(interface.name) internal constructor(private var handle: Long) : \(interface.name), AutoCloseable {

                  internal fun borrowHandle(): Long {
                    check(handle != 0L) { "\(interface.name) used after close()" }
                    return handle
                  }

                  /** Releases the underlying Swift instance. Idempotent. */
                  override fun close() {
                    if (handle != 0L) {
                      \(className)Native.\(jniReleaseName(interface.name))(handle)
                      handle = 0L
                    }
                  }

                  @Suppress("removal", "deprecation")
                  protected fun finalize() {
                    close()
                  }

                """
            for (ordinal, method) in interface.methods.enumerated() {
                let params = method.parameters.enumerated()
                    .map { kotlinMethodParamDecl($0.element, $0.offset) }
                    .joined(separator: ", ")
                if method.isAsync {
                    let ret = isVoid(method.returnType) ? "" : ": \(kotlinMethodType(method.returnType, returning: true))"
                    out += "\n  override suspend fun \(method.name)(\(params))\(ret) {\n    throw swiftffi.SwiftError(\"async interface methods on Swift-owned instances are not callable from Kotlin yet\")\n  }\n"
                    continue
                }
                var body: [String] = ["val w = swiftffi.BlobWriter()"]
                var lent: [String] = []
                for (index, parameter) in method.parameters.enumerated() {
                    let name = kotlinParameterName(parameter.label, index)
                    if let closure = parameter.closure {
                        // Lent for the call as a bridge_closure (Swift copies
                        // and retains it), its address in a FOREIGN value.
                        body.append(
                            "val c\(index) = \(className)Native.\(jniClosureWrapName())(\(kotlinClosureWrapper(name, closure, generics: [])))")
                        body.append("w.typeHeader(swiftffi.BridgeTags.FOREIGN, \"closure\").i64(c\(index))")
                        lent.append("c\(index)")
                        continue
                    }
                    if interfaces.contains(parameter.type) {
                        // Borrowed for the call. Consumer implementations as
                        // METHOD arguments would need a native closure wrap;
                        // pass them at function boundaries instead.
                        body.append(
                            "check(\(name) is Swift\(parameter.type)) { \"pass a Swift-owned \(parameter.type) (consumer implementations cross at function boundaries on Kotlin)\" }")
                        body.append(
                            "w.typeHeader(swiftffi.BridgeTags.HANDLE, \"\(parameter.type)\").i64(\(name).borrowHandle())")
                    } else if isEnum(parameter.type) {
                        body.append("swiftffi.BridgeBlob.encodeValue(w, \(name).rawValue)")
                    } else {
                        body.append("swiftffi.BridgeBlob.encodeValue(w, \(name))")
                    }
                }
                let invoke = "swiftffi.BridgeBlob.decode(\(className)Native.\(jniInvokeName(interface.name))(borrowHandle(), \(ordinal), w.toByteArray()))"
                if lent.isEmpty {
                    body.append("val decoded = \(invoke)")
                } else {
                    let frees = lent.map { "\(className)Native.\(jniClosureFreeName())(\($0))" }.joined(separator: "; ")
                    body.append("val decoded = try { \(invoke) } finally { \(frees) }")
                }
                body.append("if (decoded is swiftffi.SwiftErrorMessage) throw swiftffi.SwiftError(decoded.message)")
                let ret: String
                if isVoid(method.returnType) {
                    ret = ""
                } else if interfaces.contains(method.returnType) {
                    ret = ": \(kotlinReturnType(method.returnType))"
                    body.append("return Swift\(method.returnType)((decoded as swiftffi.SwiftHandle).bits)")
                } else if isEnum(method.returnType) {
                    ret = ": \(kotlinType(method.returnType))"
                    body.append("return \(method.returnType).fromRaw(decoded!!)")
                } else if method.returnType.hasPrefix("Result<") {
                    ret = ": \(kotlinType(method.returnType))"
                    body.append("@Suppress(\"UNCHECKED_CAST\")")
                    body.append("return swiftffi.BridgeBlob.asResult(decoded) as \(kotlinType(method.returnType))")
                } else if let list = kotlinListDecode("decoded", method.returnType) {
                    ret = ": \(kotlinMethodType(method.returnType, returning: true))"
                    body.append("return \(list)")
                } else {
                    ret = ": \(kotlinType(method.returnType))"
                    body.append("return decoded as \(kotlinType(method.returnType))")
                }
                out += "\n  override fun \(method.name)(\(params))\(ret) {\n"
                    + body.map { "    \($0)\n" }.joined() + "  }\n"
            }
            out += "}\n"

            if foreign.contains(interface.name) {
                var cases: [String] = []
                for (ordinal, method) in interface.methods.enumerated() {
                    var caseBody: [String] = []
                    var callArgs: [String] = []
                    if method.isAsync {
                        caseBody.append("val callId = swiftffi.BridgeBlob.decodeValue(r) as Int")
                    }
                    for (index, parameter) in method.parameters.enumerated() {
                        if parameter.closure != nil {
                            // Swift's closure: a +1 handle the function owns.
                            caseBody.append(
                                "val a\(index) = \(kotlinArgumentClosureFactory(interface, method, index))((swiftffi.BridgeBlob.decodeValue(r) as swiftffi.SwiftHandle).bits)")
                        } else if interfaces.contains(parameter.type) {
                            caseBody.append(
                                "val a\(index) = Swift\(parameter.type)((swiftffi.BridgeBlob.decodeValue(r) as swiftffi.SwiftHandle).bits)")
                        } else if let list = kotlinListDecode("swiftffi.BridgeBlob.decodeValue(r)", parameter.type) {
                            caseBody.append("val a\(index) = \(list)")
                        } else {
                            caseBody.append(
                                "val a\(index) = swiftffi.BridgeBlob.decodeValue(r) as \(kotlinType(parameter.type))")
                        }
                        callArgs.append("a\(index)")
                    }
                    let call = "impl.\(method.name)(\(callArgs.joined(separator: ", ")))"
                    if method.isAsync {
                        // Run the suspend implementation as a coroutine; its
                        // completion answers the guest through asyncResumeRaw.
                        caseBody.append("val block: suspend () -> Any? = { \(call) }")
                        caseBody.append("block.startCoroutine(object : Continuation<Any?> {")
                        caseBody.append("  override val context = EmptyCoroutineContext")
                        caseBody.append("  override fun resumeWith(result: kotlin.Result<Any?>) {")
                        caseBody.append("    val blob = result.fold({ swiftffi.BridgeBlob.encode(it) }, { swiftffi.BridgeBlob.encodeError(it.message ?: it.toString()) })")
                        caseBody.append("    \(className)Native.asyncResumeRaw(callId, blob)")
                        caseBody.append("  }")
                        caseBody.append("})")
                        caseBody.append("ByteArray(0)")
                    } else if method.isThrowing {
                        caseBody.append("try {")
                        if isVoid(method.returnType) {
                            caseBody.append("  \(call)")
                            caseBody.append("  ByteArray(0)")
                        } else {
                            caseBody.append("  swiftffi.BridgeBlob.encode(\(call))")
                        }
                        caseBody.append("} catch (error: Throwable) {")
                        caseBody.append("  swiftffi.BridgeBlob.encodeError(error.message ?: error.toString())")
                        caseBody.append("}")
                    } else if isVoid(method.returnType) {
                        caseBody.append("\(call)")
                        caseBody.append("ByteArray(0)")
                    } else {
                        caseBody.append("swiftffi.BridgeBlob.encode(\(call))")
                    }
                    cases.append(
                        "      \(ordinal) -> {\n"
                            + caseBody.map { "        \($0)\n" }.joined()
                            + "      }")
                }
                out += """

                    /** Dispatches Swift's calls into a consumer-implemented
                     * `\(interface.name)` (method ordinal leads the arguments). */
                    internal class ForeignDispatcher_\(interface.name)(private val impl: \(interface.name)) : swiftffi.SwiftClosure {
                      override fun invoke(args: ByteArray): ByteArray {
                        val r = swiftffi.BlobReader(args)
                        return when (swiftffi.BridgeBlob.decodeValue(r) as Int) {
                    \(cases.joined(separator: "\n"))
                          else -> throw swiftffi.SwiftError("unknown method ordinal")
                        }
                      }
                    }

                    """
            }
        }

        return out
    }

    // MARK: - Entry point
}
