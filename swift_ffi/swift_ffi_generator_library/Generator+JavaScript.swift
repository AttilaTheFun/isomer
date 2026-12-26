import Foundation
import SwiftFFIIRLibrary

// The JavaScript backend: an ES module wrapping a wasm reactor's exports
// (docs/abi.md), and beside it, for consumers who check their code with
// TypeScript, its declarations (`dts`). Nothing compiles either: the module
// is what a page loads, as Isomer's web runtime is (until 0.54 the backend
// wrote TypeScript, compiled with tsc to the JavaScript this writes).
//
// Erased values (structs, enums, Result values, generic arguments, closure
// arguments and results, interface method arguments) cross as blobs
// staged into wasm memory; JavaScript has no generics to carry a type, so
// generic bridge calls take one runtime type token per type parameter
// (`Types.int`, a generated `<Struct>Type`, `Types.result(...)`).
//
// Interface method calls dispatch through the interface's single
// `swift_ffi_[<ns>_]<P>_invoke` entry as ordinal-led blob calls; consumer
// implementations cross the other way as ordinal DISPATCHERS through the
// fixed `swift_ffi.closure_invoke` import (closures, foreign objects, and
// injected dependencies share the one channel). Swift's closures cross out as
// JavaScript functions over a closure handle (the runtime's `swiftFunction`),
// released by the FinalizationRegistry when the function is collected.
extension Generator {
    // MARK: - The declarations' types

    func tsType(_ swift: String, generics: Set<String> = []) -> String {
        switch swift {
        case "Int", "Int32", "Double": return "number"
        case "Bool": return "boolean"
        case "String": return "string"
        case "[UInt8]": return "Uint8Array"
        case "[String]": return "string[]"
        case "[Bool]": return "boolean[]"
        case "[Int]", "[Int32]", "[Double]": return "number[]"
        case "Void", "()": return "void"
        default:
            if generics.contains(swift) { return swift }
            if isStruct(swift) || isEnum(swift) { return swift }
            if let success = resultSuccess(swift) {
                return "Result<\(tsType(success, generics: generics))>"
            }
            return module.interfaceNames.contains(swift) ? swift : "number"
        }
    }

    /// Declared return types name the concrete Swift-owned wrapper (so `close()`
    /// is visible); parameters accept the interface contract, which consumers may
    /// implement themselves.
    func tsReturnType(_ swift: String, generics: Set<String> = []) -> String {
        module.interfaceNames.contains(swift) ? "Swift\(swift)" : tsType(swift, generics: generics)
    }

    /// The declaration of one closure parameter.
    func tsClosureDecl(_ closure: FFIClosureType, generics: Set<String>) -> String {
        let params = closure.parameters.enumerated()
            .map { "a\($0.offset): \(tsType($0.element, generics: generics))" }
            .joined(separator: ", ")
        return "(\(params)) => \(tsType(closure.returnType, generics: generics))"
    }

    /// The type an async function's promise resolves to (`Result<T>` when
    /// failable).
    func tsFacadeResolvedType(_ function: FFIFunction) -> String {
        let base = tsReturnType(function.returnType)
        return function.isThrowing ? "Result<\(base)>" : base
    }

    /// The full declared facade return type.
    func tsFacadeReturnType(_ function: FFIFunction, generics: Set<String> = []) -> String {
        let base = function.returnClosure.map { "(\(tsClosureDecl($0, generics: generics)))" }
            ?? tsReturnType(function.returnType, generics: generics)
        let resolved = function.isThrowing ? "Result<\(base)>" : base
        return function.isAsync ? "Promise<\(resolved)>" : resolved
    }

    /// A method's or function's parameters as declared (`name: type`).
    func tsDeclaredParameters(_ parameters: [FFIParameter], generics: Set<String> = [], interfaceWrappers: Bool) -> [String] {
        parameters.enumerated().map { index, parameter in
            let name = jsParameterName(parameter.label, index)
            if let closure = parameter.closure {
                return "\(name): \(tsClosureDecl(closure, generics: generics))"
            }
            let type = interfaceWrappers
                ? tsReturnType(parameter.type) : tsType(parameter.type, generics: generics)
            return "\(name): \(type)"
        }
    }

    // MARK: - The module's code

    /// The runtime type-token expression for an erased position.
    func jsToken(_ swift: String, generics: Set<String> = []) -> String {
        switch swift {
        case "Int": return "Types.int"
        case "Int32": return "Types.int32"
        case "Double": return "Types.double"
        case "Bool": return "Types.bool"
        case "String": return "Types.string"
        case "[UInt8]": return "Types.bytes"
        case "[String]": return "Types.array(Types.string)"
        case "[Bool]": return "Types.array(Types.bool)"
        case "[Int]": return "Types.array(Types.int)"
        case "[Int32]": return "Types.array(Types.int32)"
        case "[Double]": return "Types.array(Types.double)"
        default:
            if generics.contains(swift) { return "\(swift)_type" }
            if isStruct(swift) || isEnum(swift) { return "\(swift)Type" }
            if let success = resultSuccess(swift) {
                return "Types.result(\(jsToken(success, generics: generics)))"
            }
            return "Types.int"
        }
    }

    /// JavaScript reserved words that cannot be used as parameter names.
    static let jsReservedWords: Set<String> = [
        "break", "case", "catch", "class", "const", "continue", "debugger",
        "default", "delete", "do", "else", "enum", "export", "extends", "false",
        "finally", "for", "function", "if", "import", "in", "instanceof", "new",
        "null", "return", "super", "switch", "this", "throw", "true", "try",
        "typeof", "var", "void", "while", "with", "yield",
    ]

    func jsParameterName(_ label: String, _ index: Int) -> String {
        if label == "_" { return "arg\(index)" }
        return Self.jsReservedWords.contains(label) ? label + "_" : label
    }

    /// The blob-encoded closure dispatcher wrapping a consumer's function.
    func jsClosureWrapper(
        _ name: String, _ closure: FFIClosureType, generics: Set<String>
    ) -> String {
        var body: [String] = []
        if !closure.parameters.isEmpty {
            body.append("const r = new BlobReader(args);")
        }
        var callArgs: [String] = []
        for (index, element) in closure.parameters.enumerated() {
            body.append("const a\(index) = \(jsToken(element, generics: generics)).decode(r);")
            callArgs.append("a\(index)")
        }
        let call = "\(name)(\(callArgs.joined(separator: ", ")))"
        if isVoid(closure.returnType) {
            body.append("\(call);")
            body.append("return new Uint8Array(0);")
        } else {
            body.append(
                "return encodeWith(\(jsToken(closure.returnType, generics: generics)), \(call));")
        }
        return "(args) => { \(body.joined(separator: " ")) }"
    }

    /// A Swift closure handle (`raw`, +1) as the JavaScript function owning it.
    func jsSwiftFunction(
        _ closure: FFIClosureType, _ raw: String, runtime: String, generics: Set<String> = []
    ) -> String {
        let tokens = closure.parameters.map { jsToken($0, generics: generics) }.joined(separator: ", ")
        let result = isVoid(closure.returnType) ? "null" : jsToken(closure.returnType, generics: generics)
        return "swiftFunction(\(runtime), \(raw), [\(tokens)], \(result))"
    }

    /// Stages one call's parameters: setup lines, C-ABI argument expressions, and
    /// cleanup lines to run after the call returns.
    func jsMarshalParameters(
        _ parameters: [FFIParameter], generics: Set<String> = []
    ) -> (lines: [String], args: [String], cleanup: [String]) {
        var lines: [String] = []
        var args: [String] = []
        var cleanup: [String] = []
        for (index, parameter) in parameters.enumerated() {
            let name = jsParameterName(parameter.label, index)
            if let closure = parameter.closure {
                lines.append(
                    "const c\(index) = registerForeign(\(jsClosureWrapper(name, closure, generics: generics)), this.runtime);")
                args.append("c\(index)")
                continue
            }
            switch parameter.type {
            case "String":
                lines.append("const b\(index) = stageString(this.runtime, \(name));")
                args.append("b\(index).ptr")
                args.append("b\(index).len")
                cleanup.append("b\(index).drop();")
            case "[UInt8]":
                lines.append("const b\(index) = stageBytes(this.runtime, \(name));")
                args.append("b\(index).ptr")
                args.append("b\(index).len")
                cleanup.append("b\(index).drop();")
            case "Bool":
                args.append("\(name) ? 1 : 0")
            case "Int", "Int32", "Double":
                args.append(name)
            default:
                if isBlob(parameter.type, generics: generics) {
                    lines.append(
                        "const b\(index) = stageBytes(this.runtime, encodeWith(\(jsToken(parameter.type, generics: generics)), \(name)));")
                    args.append("b\(index).ptr")
                    args.append("b\(index).len")
                    cleanup.append("b\(index).drop();")
                    continue
                }
                // Dual slot: a Swift-owned wrapper passes its handle (+0); any
                // other implementation is registered as an ordinal dispatcher
                // Swift calls back into (and releases when done with it).
                lines.append(
                    "const f\(index) = \(name) instanceof Swift\(parameter.type) "
                        + "? [\(name).borrowHandle(), 0] : [0, registerForeign(makeDispatcher_\(parameter.type)(\(name), () => this.runtime), this.runtime)];")
                args.append("f\(index)[0]")
                args.append("f\(index)[1]")
            }
        }
        return (lines, args, cleanup)
    }

    /// The expression converting a raw C-ABI return value `r` to its value.
    func jsUnmarshal(
        _ returnType: String, _ raw: String, runtime: String, generics: Set<String> = []
    ) -> String {
        switch returnType {
        case "Void", "()": return "undefined"
        case "Int", "Int32", "Double": return raw
        case "Bool": return "\(raw) !== 0"
        case "String": return "takeString(\(runtime), \(raw))"
        case "[UInt8]": return "takeBytes(\(runtime), \(raw))"
        default:
            if isBlob(returnType, generics: generics) {
                return "decodeWith(\(jsToken(returnType, generics: generics)), takeBytes(\(runtime), \(raw)))"
            }
            return "new Swift\(returnType)(\(runtime), \(raw))"
        }
    }

    /// Emits the marshalling body for one synchronous free-function call:
    /// stages parameters, invokes the export, and unmarshals the return.
    /// Throwing functions pass a 4-byte error slot; a non-zero slot after the
    /// call is a +1 string-box handle, surfaced as `{ ok: false, error }`.
    func jsCallBody(
        export: String,
        parameters: [FFIParameter],
        returnType: String,
        returnClosure: FFIClosureType? = nil,
        generics: Set<String> = [],
        isThrowing: Bool = false,
        indent: String
    ) -> String {
        var (lines, args, cleanup) = jsMarshalParameters(parameters, generics: generics)
        if isThrowing {
            lines.append("const eSlot = this.runtime.call(\"swift_ffi_alloc\", 4);")
            lines.append("new DataView(this.runtime.memory.buffer).setUint32(eSlot, 0, true);")
            args.append("eSlot")
        }

        let call = "this.runtime.call(\"\(export)\", \(args.isEmpty ? "" : args.joined(separator: ", ")))"
        if isVoid(returnType) && returnClosure == nil && !isBlob(returnType, generics: generics) {
            lines.append("\(call);")
        } else {
            lines.append("const r = \(call);")
        }
        lines.append(contentsOf: cleanup)

        let unmarshalled: String
        if let returnClosure {
            unmarshalled = jsSwiftFunction(returnClosure, "r", runtime: "this.runtime", generics: generics)
        } else {
            unmarshalled = jsUnmarshal(returnType, "r", runtime: "this.runtime", generics: generics)
        }

        if isThrowing {
            lines.append("const eHandle = new DataView(this.runtime.memory.buffer).getUint32(eSlot, true);")
            lines.append("this.runtime.call(\"swift_ffi_dealloc\", eSlot);")
            lines.append("if (eHandle !== 0) {")
            lines.append("  return { ok: false, error: new SwiftError(takeString(this.runtime, eHandle)) };")
            lines.append("}")
            lines.append("return { ok: true, value: \(unmarshalled) };")
        } else if returnClosure != nil || !isVoid(returnType) {
            lines.append("return \(unmarshalled);")
        }

        return lines.map { indent + $0 }.joined(separator: "\n")
    }

    /// The blob-encode statements for one interface-method argument into a
    /// `BlobWriter` bound as `w`.
    func jsMethodArgumentEncode(_ parameter: FFIParameter, _ name: String) -> [String] {
        if let closure = parameter.closure {
            // A consumer closure: a dispatcher id Swift releases when done.
            return [
                "writeForeign(w, \"closure\", registerForeign(\(jsClosureWrapper(name, closure, generics: [])), this.runtime));",
            ]
        }
        if module.interfaceNames.contains(parameter.type) {
            // Borrowed for the call: a Swift wrapper crosses by handle, any
            // other implementation as a dispatcher id.
            return [
                "if (\(name) instanceof Swift\(parameter.type)) { writeHandle(w, \"\(parameter.type)\", \(name).borrowHandle()); }",
                "else { writeForeign(w, \"\(parameter.type)\", registerForeign(makeDispatcher_\(parameter.type)(\(name), () => this.runtime), this.runtime)); }",
            ]
        }
        return ["\(jsToken(parameter.type)).encode(w, \(name));"]
    }

    /// The body of one Swift-owned wrapper method: ordinal-led blob dispatch
    /// through the interface's `_invoke` entry.
    func jsInvokeBody(
        _ interface: FFIInterface, _ method: FFIMethod, ordinal: Int, indent: String
    ) -> String {
        var lines: [String] = []
        lines.append("const w = new BlobWriter();")
        if method.isAsync {
            // A call id leads the arguments; the guest's Task completes the
            // pending promise through the fixed async_complete import.
            lines.append("const callId = nextCallId();")
            lines.append("Types.int32.encode(w, callId);")
        }
        for (index, parameter) in method.parameters.enumerated() {
            lines.append(contentsOf: jsMethodArgumentEncode(parameter, jsParameterName(parameter.label, index)))
        }
        if method.isAsync {
            let decodeValue: String
            if isVoid(method.returnType) {
                decodeValue = "undefined"
            } else if module.interfaceNames.contains(method.returnType) {
                decodeValue = "new Swift\(method.returnType)(this.runtime, readHandleBits(new BlobReader(blob), \"\(method.returnType)\"))"
            } else {
                decodeValue = "decodeWith(\(jsToken(method.returnType)), blob)"
            }
            lines.append("const promise = new Promise((resolve, reject) => {")
            lines.append("  pendingCalls.set(callId, {")
            lines.append("    runtime: this.runtime,")
            lines.append("    resolve: resolve,")
            lines.append("    decode: (blob) => {")
            lines.append("      const failure = errorMessageOf(blob);")
            lines.append("      if (failure !== null) { reject(new SwiftError(failure)); return undefined; }")
            lines.append("      return \(decodeValue);")
            lines.append("    },")
            lines.append("  });")
            lines.append("});")
        }
        lines.append("const staged = stageBytes(this.runtime, w.data());")
        lines.append(
            "const box = this.runtime.call(\"\(invokeSymbol(interface))\", handle, \(ordinal), staged.ptr, staged.len);")
        lines.append("staged.drop();")
        lines.append("const result = takeBytes(this.runtime, box);")
        lines.append("const failure = errorMessageOf(result);")
        lines.append("if (failure !== null) throw new SwiftError(failure);")
        if method.isAsync {
            lines.append("return promise;")
            return lines.map { indent + $0 }.joined(separator: "\n")
        }
        switch method.returnType {
        case "Void", "()":
            break
        default:
            if module.interfaceNames.contains(method.returnType) {
                lines.append(
                    "return new Swift\(method.returnType)(this.runtime, readHandleBits(new BlobReader(result), \"\(method.returnType)\"));")
            } else {
                lines.append("return decodeWith(\(jsToken(method.returnType)), result);")
            }
        }
        return lines.map { indent + $0 }.joined(separator: "\n")
    }

    /// Emits the body of an async facade method: registers a pending call
    /// (with its blob decoder), invokes the export with the call id, and
    /// returns the promise the fixed `async_complete` import resolves.
    func jsAsyncBody(
        _ function: FFIFunction, indent: String
    ) -> String {
        var lines: [String] = []

        // The completion decoder: an ERROR blob fails, anything else decodes
        // by the declared return type.
        var decode: [String] = []
        decode.append("const failure = errorMessageOf(blob);")
        if function.isThrowing {
            decode.append("if (failure !== null) return { ok: false, error: new SwiftError(failure) };")
        } else {
            decode.append("if (failure !== null) throw new SwiftError(failure);")
        }
        let value: String
        switch function.returnType {
        case "Void", "()":
            value = "undefined"
        default:
            if module.interfaceNames.contains(function.returnType) {
                value = "new Swift\(function.returnType)(this.runtime, readHandleBits(new BlobReader(blob), \"\(function.returnType)\"))"
            } else {
                value = "decodeWith(\(jsToken(function.returnType)), blob)"
            }
        }
        decode.append(function.isThrowing ? "return { ok: true, value: \(value) };" : "return \(value);")

        lines.append("const callId = nextCallId();")
        lines.append("const promise = new Promise((resolve) => {")
        lines.append("  pendingCalls.set(callId, {")
        lines.append("    runtime: this.runtime,")
        lines.append("    resolve: resolve,")
        lines.append("    decode: (blob) => {")
        lines.append(contentsOf: decode.map { "      \($0)" })
        lines.append("    },")
        lines.append("  });")
        lines.append("});")
        let (marshal, args, cleanup) = jsMarshalParameters(function.parameters)
        lines.append(contentsOf: marshal)
        lines.append("this.runtime.call(\"\(symbol(function))\", \((["callId"] + args).joined(separator: ", ")));")
        lines.append(contentsOf: cleanup)
        lines.append("return promise;")
        return lines.map { indent + $0 }.joined(separator: "\n")
    }

    /// The `dependency_get` import body: answers a guest key with a packed
    /// blob of (factory, registry key, dispatcher id) — or 0n when the host
    /// injected nothing (including modules with no interfaces at all).
    func dependencyGetBody(hasDI: Bool) -> String {
        guard hasDI else {
            return """
                      void keyPtr;
                      void keyLen;
                      return 0n;
            """
        }
        return """
                  const dep = options?.dependencies?.[foreignString(keyPtr, keyLen)];
                  if (!dep) return 0n;
                  const w = new BlobWriter();
                  w.header(Tags.list, 0);
                  w.i64(3n);
                  Types.bool.encode(w, dep.factory);
                  Types.string.encode(w, dep.key);
                  Types.int32.encode(w, registerForeign((args) => dep.dispatcher(args, () => runtime), runtime));
                  return packForeignBytes(w.data());
        """
    }

    /// The `async_complete` import body: resolves the pending call with its
    /// per-call blob decoder.
    func asyncCompleteBody(hasAsync: Bool) -> String {
        guard hasAsync else {
            return """
                      void callId;
                      void blobPtr;
                      void blobLen;
            """
        }
        return """
                  const pending = pendingCalls.get(callId);
                  pendingCalls.delete(callId);
                  pending.resolve(pending.decode(foreignBytes(blobPtr, blobLen)));
        """
    }

    /// What a module uses of the runtime: which of its pieces to import.
    struct JSModuleFeatures {
        var hasThrowing: Bool
        var hasAsync: Bool
        var hasClosureHandles: Bool
        var needsBlobs: Bool
        var hasDI: Bool
    }

    func jsFeatures(_ module: FFIModule) -> JSModuleFeatures {
        JSModuleFeatures(
            hasThrowing: module.functions.contains { $0.isThrowing && !$0.isAsync }
                || module.functions.contains { $0.isAsync && $0.isThrowing },
            hasAsync: module.functions.contains(where: \.isAsync)
                || module.interfaces.contains { $0.methods.contains(where: \.isAsync) },
            hasClosureHandles: usesClosureHandles(module),
            needsBlobs: usesBlobs(module),
            hasDI: !module.interfaces.isEmpty)
    }

    /// The header both files open with.
    func jsHeader(moduleName: String, declarations: Bool) -> String {
        let what = declarations
            ? "TypeScript declarations of the JavaScript bindings (an ES module"
            : "JavaScript bindings (an ES module"
        return """
            // Generated by swift_ffi. Do not edit.
            //
            // \(what) for the `\(moduleName)` Swift module compiled to a
            // WebAssembly reactor). Load with:
            //
            //   const bridge = await load(wasmBytesOrModule);
            //
            // Ownership follows the swift-java model: wrapper objects own a +1 handle
            // to the Swift instance. Release deterministically with `close()` (or a
            // `using` declaration); a FinalizationRegistry backstop releases leaked
            // wrappers after they are garbage collected.
            //
            // The shared runtime (swift_ffi/runtime/js) is staged next to this file
            // by the wasm library macro; bridges in one directory share the one copy.

            """
    }

    func emitJavaScript(_ module: FFIModule, moduleName: String) -> String {
        let interfaces = module.interfaceNames
        let features = jsFeatures(module)

        var runtimeImports = [
            "Runtime",
            "decoder",
            "encoder",
            "registry",
            "stageBytes",
            "stageString",
            "takeBytes",
            "takeString",
            "wasiShim",
            "wasiThreads",
            "foreignObjects",
            "registerForeign",
            "resumeAsync",
            "encodeError",
            "encodeErrorBlob",
            "errorMessageOf",
        ]
        if features.hasThrowing || features.needsBlobs {
            runtimeImports += ["SwiftError"]
        }
        if features.hasAsync {
            // An async result arrives as a blob, whatever its type.
            runtimeImports += ["nextCallId", "pendingCalls", "Types", "decodeWith", "SwiftError", "BlobReader", "readHandleBits"]
        }
        if features.needsBlobs {
            runtimeImports += ["BlobReader", "BlobWriter", "Tags", "Types", "decodeWith", "encodeWith"]
        }
        if features.hasDI {
            runtimeImports += ["readHandleBits", "writeHandle", "writeForeign"]
        }
        if features.hasClosureHandles {
            runtimeImports += ["swiftFunction"]
        }
        var reexportNames: [String] = []
        if features.hasThrowing { reexportNames += ["SwiftError"] }
        if features.needsBlobs { reexportNames += ["Types"] }
        let reexports = reexportNames.isEmpty
            ? ""
            : "\n\n// Re-exported so consumers keep importing them from this module.\nexport { \(reexportNames.joined(separator: ", ")) } from \"./swift_ffi_runtime.js\";"

        // The module after its imports, written first: it imports only what it
        // uses of the runtime, as tsc left it (an unused name imported from a
        // runtime of a consumer's own that lacks it would fail the import).
        var out = ""

        // Struct objects: plain objects (consumers build object literals) and
        // a blob type token. Structs are identified on the wire by NAME.
        for structure in module.structs {
            let encodes = structure.fields
                .map { "    \(jsToken($0.type)).encode(w, v.\($0.name));" }
                .joined(separator: "\n")
            let decodes = structure.fields
                .map { "    const \($0.name) = \(jsToken($0.type)).decode(r);" }
                .joined(separator: "\n")
            let names = structure.fields.map(\.name).joined(separator: ", ")
            out += """

                /** The runtime type token for `\(structure.name)` (generic calls). */
                export const \(structure.name)Type = {
                  encode(w, v) {
                    w.typeHeader(Tags.struct, "\(structure.name)");
                    w.i64(\(structure.fields.count)n);
                \(encodes)
                  },
                  decode(r) {
                    const tag = r.i32();
                    const aux = r.i32();
                    if (tag !== Tags.struct) throw new SwiftError("expected \(structure.name)");
                    if (aux > 0) r.bytes(aux);
                    r.i64();
                \(decodes)
                    return { \(names) };
                  },
                };

                """
        }

        // Exported enums: raw values, with a type token.
        for enumeration in module.enums {
            let rawToken = enumeration.rawType == "String" ? "Types.string" : "Types.int"
            out += """

                /** The runtime type token for the Swift `\(enumeration.name)` enum's raw values. */
                export const \(enumeration.name)Type = {
                  encode(w, v) {
                    \(rawToken).encode(w, v);
                  },
                  decode(r) {
                    return \(rawToken).decode(r);
                  },
                };

                """
        }

        // Swift-owned wrapper classes + ordinal dispatchers.
        for interface in module.interfaces {
            // The wrapper releases its instance with `close()`, unless the
            // interface has a `close` of its own (a connection's): a class
            // has one implementation per name, so the release is `release()`
            // there.
            let release = interface.methods.contains { $0.name == "close" } ? "release" : "close"
            out += """

                export class Swift\(interface.name) {
                  handle;
                  runtime;

                  /** @internal Takes ownership of a +1 handle. */
                  constructor(runtime, handle) {
                    this.runtime = runtime;
                    this.handle = handle;
                    registry.register(this, () => runtime.call("\(releaseSymbol(interface))", handle), this);
                  }

                  /** @internal */
                  borrowHandle() {
                    if (this.handle === 0) throw new Error("\(interface.name) used after \(release)()");
                    return this.handle;
                  }

                  /** Releases the underlying Swift instance. Idempotent. */
                  \(release)() {
                    if (this.handle !== 0) {
                      registry.unregister(this);
                      this.runtime.call("\(releaseSymbol(interface))", this.handle);
                      this.handle = 0;
                    }
                  }

                  [Symbol.dispose]() {
                    this.\(release)();
                  }

                """
            for (ordinal, method) in interface.methods.enumerated() {
                let params = method.parameters.enumerated()
                    .map { jsParameterName($0.element.label, $0.offset) }
                    .joined(separator: ", ")
                out += """
                      \(method.name)(\(params)) {
                        const handle = this.borrowHandle();
                    \(jsInvokeBody(interface, method, ordinal: ordinal, indent: "    "))
                      }

                    """
            }
            out += "}\n"

            // The ordinal dispatcher wrapping a consumer implementation — the
            // one shape serving foreign parameters and injected dependencies.
            var cases: [String] = []
            for (ordinal, method) in interface.methods.enumerated() {
                var body: [String] = []
                var callArgs: [String] = []
                for (index, parameter) in method.parameters.enumerated() {
                    if let closure = parameter.closure {
                        // Swift's closure: a +1 handle the function owns.
                        body.append(
                            "if (!runtime) throw new SwiftError(\"\(interface.name).\(method.name) needs a runtime-bound dispatcher\");")
                        body.append(
                            "const a\(index) = \(jsSwiftFunction(closure, "readHandleBits(r, \"closure\")", runtime: "runtime()"));")
                        callArgs.append("a\(index)")
                        continue
                    }
                    if interfaces.contains(parameter.type) {
                        // A +1 box handle; the wrapper takes ownership. Needs a
                        // runtime-bound dispatcher (facade marshaling provides
                        // one; injected dependencies never carry interface args).
                        body.append(
                            "if (!runtime) throw new SwiftError(\"\(interface.name).\(method.name) needs a runtime-bound dispatcher\");")
                        body.append(
                            "const a\(index) = new Swift\(parameter.type)(runtime(), readHandleBits(r, \"\(parameter.type)\"));")
                    } else {
                        body.append("const a\(index) = \(jsToken(parameter.type)).decode(r);")
                    }
                    callArgs.append("a\(index)")
                }
                let call = "impl.\(method.name)(\(callArgs.joined(separator: ", ")))"
                if method.isAsync {
                    // The call id leads the arguments; resolve later through
                    // the guest's fixed `swift_ffi_async_resume` export.
                    body.insert("const callId = Types.int32.decode(r);", at: 0)
                    let encodeValue = isVoid(method.returnType)
                        ? "new Uint8Array([0, 0, 0, 0, 0, 0, 0, 0])"
                        : "encodeWith(\(jsToken(method.returnType)), value)"
                    body.append("if (!runtime) throw new SwiftError(\"\(interface.name).\(method.name) is async and needs a runtime-bound dispatcher\");")
                    body.append("const rt = runtime;")
                    body.append("Promise.resolve().then(() => \(call)).then(")
                    body.append("  (value) => resumeAsync(rt(), callId, \(encodeValue)),")
                    body.append("  (error) => resumeAsync(rt(), callId, encodeError(error instanceof Error ? error.message : String(error))),")
                    body.append(");")
                    body.append("return new Uint8Array(0);")
                } else if method.isThrowing {
                    let encodeValue = isVoid(method.returnType)
                        ? "new Uint8Array(0)"
                        : "encodeWith(\(jsToken(method.returnType)), \(call))"
                    body.append("try {")
                    if isVoid(method.returnType) { body.append("  \(call);") }
                    body.append("  return \(encodeValue);")
                    body.append("} catch (error) {")
                    body.append("  return encodeError(error instanceof Error ? error.message : String(error));")
                    body.append("}")
                } else if isVoid(method.returnType) {
                    body.append("\(call);")
                    body.append("return new Uint8Array(0);")
                } else if interfaces.contains(method.returnType) {
                    body.append("const returned = \(call);")
                    body.append("const w = new BlobWriter();")
                    body.append("if (!(returned instanceof Swift\(method.returnType))) throw new SwiftError(\"\(interface.name).\(method.name) must return a Swift-owned \(method.returnType)\");")
                    body.append("writeHandle(w, \"\(method.returnType)\", returned.borrowHandle());")
                    body.append("return w.data();")
                } else {
                    body.append("return encodeWith(\(jsToken(method.returnType)), \(call));")
                }
                cases.append(
                    "    case \(ordinal): {\n"
                        + body.map { "      \($0)\n" }.joined()
                        + "    }")
            }
            out += """

                /** Wraps a consumer-implemented `\(interface.name)` as the ordinal
                 * dispatcher Swift's foreign proxy calls (method ordinal leads the
                 * arguments). */
                export function makeDispatcher_\(interface.name)(impl, runtime) {
                  return (args) => {
                    const r = new BlobReader(args);
                    switch (Types.int32.decode(r)) {
                \(cases.joined(separator: "\n"))
                    }
                    throw new SwiftError("unknown \(interface.name) method ordinal");
                  };
                }

                """
        }

        // Dependency injection (docs/wasm_di.md): builders pairing an
        // implementation's provider with the interface's registry key
        // (`factory`, the default: the guest sees a factory closure).
        if features.hasDI {
            let entries = module.interfaces.map { interface in
                """
                  \(lowerFirst(interface.name)): (provide, factory = true) => {
                    let impl;
                    return {
                      key: "\(registryKey(interface))",
                      factory,
                      dispatcher: (args, runtime) => {
                        if (!impl) impl = provide();
                        return makeDispatcher_\(interface.name)(impl, runtime)(args);
                      },
                    };
                  },
                """
            }
            out += """

                /** Builders wrapping host implementations for injection (docs/wasm_di.md):
                 * each a dependency whose `key` is the interface's registry key
                 * (matched to the guest's proxy factory). */
                export const Dependencies = {
                \(entries.joined(separator: "\n"))
                };

                """
        }

        // The module facade.
        out += """

            export class \(moduleName) {
              runtime;

              /** @internal */
              constructor(runtime) {
                this.runtime = runtime;
              }

            """
        for function in module.functions {
            let generics = Set(function.genericParameters)
            // One token parameter per type parameter leads the list.
            var params = function.genericParameters.map { "\($0)_type" }
            params += function.parameters.enumerated().map { index, parameter in
                jsParameterName(parameter.label, index)
            }
            let body: String
            if function.isAsync {
                body = jsAsyncBody(function, indent: "    ")
            } else {
                body = jsCallBody(
                    export: symbol(function),
                    parameters: function.parameters,
                    returnType: function.returnType,
                    returnClosure: function.returnClosure,
                    generics: generics,
                    isThrowing: function.isThrowing,
                    indent: "    ")
            }
            out += """
                  \(function.name)(\(params.joined(separator: ", "))) {
                \(body)
                  }

                """
        }
        out += "}\n"

        // The fixed `swift_ffi` import table: the SwiftFFI runtime references
        // all five imports unconditionally (reactors link --no-gc-sections),
        // so every host binds the full set.
        let registerCalls = module.interfaces
            .map { "  runtime.call(\"\(registerSymbol($0))\");" }
            .joined(separator: "\n")
        out += """

            /** Instantiates the reactor and returns the bridged API. `wasi`
             * merges over the built-in WASI shim, so a host can extend or
             * replace individual calls (clocks, fds, …) without forking; a
             * factory gets the memory accessor and the built-ins. A threaded
             * reactor (wasm32-unknown-wasip1-threads) runs its threads on Web
             * Workers (`wasiThreads`; `threads` its options, `threads.source`
             * the reactor's URL when `wasm` is a compiled module) on a
             * cross-origin isolated page, and fails here, saying so, on any
             * other. */
            export async function load(wasm, options) {
              let memory;
              let runtime;

              // Buffer helpers for the dispatch channel: buffers arrive as
              // (ptr, len) borrowed and return packed as (len << 32) | ptr with
              // bytes from swift_ffi_alloc, ownership transferred to the guest.
              const foreignBytes = (ptr, len) =>
                len === 0 ? new Uint8Array(0) : new Uint8Array(memory.buffer, ptr, len).slice();
              const foreignString = (ptr, len) =>
                len === 0 ? "" : decoder.decode(new Uint8Array(memory.buffer, ptr, len).slice());
              const packForeignBytes = (bytes) => {
                if (bytes.length === 0) return 0n;
                const ptr = runtime.call("swift_ffi_alloc", bytes.length);
                new Uint8Array(memory.buffer, ptr, bytes.length).set(bytes);
                return (BigInt(bytes.length) << 32n) | BigInt(ptr >>> 0);
              };

              const swiftFFIImports = {
                closure_invoke: (id, argsPtr, argsLen) => {
                  const dispatcher = foreignObjects.get(id);
                  let result;
                  try {
                    if (!dispatcher) throw new Error(`no foreign object ${id}`);
                    result = dispatcher(foreignBytes(argsPtr, argsLen));
                  } catch (error) {
                    result = encodeErrorBlob(error instanceof Error ? error.message : String(error));
                  }
                  return packForeignBytes(result);
                },
                foreign_release: (id) => {
                  foreignObjects.delete(id);
                },
                dependency_get: (keyPtr, keyLen) => {
            \(dependencyGetBody(hasDI: features.hasDI))
                },
                task_enqueue: (job) => {
                  queueMicrotask(() => {
                    runtime.call("swift_ffi_task_run", job);
                  });
                },
                // A timed job (Task.sleep): run it once the delay is up.
                task_enqueue_after: (job, delayMs) => {
                  setTimeout(() => {
                    runtime.call("swift_ffi_task_run", job);
                  }, Math.max(0, delayMs));
                },
                async_complete: (callId, blobPtr, blobLen) => {
            \(asyncCompleteBody(hasAsync: features.hasAsync))
                },
              };

              const imports = {
                wasi_snapshot_preview1: wasiShim(() => {
                  if (!memory) throw new Error("wasm memory accessed before instantiation");
                  return memory;
                }, options?.wasi),
                swift_ffi: swiftFFIImports,
              };
              const module = wasm instanceof WebAssembly.Module ? wasm : await WebAssembly.compile(wasm);
              // A threaded reactor's shared memory and thread-spawn.
              const threads = await wasiThreads(
                module, options?.threads?.source ?? (wasm instanceof WebAssembly.Module ? undefined : wasm), options?.threads);
              if (threads) Object.assign(imports, threads.imports);
              // A reactor in parts (Binaryen's wasm-split): what stands in
              // for the functions of the parts still to come.
              if (options?.parts) Object.assign(imports, options.parts.imports);
              // An import module nobody supplies (a package's own
              // `@_extern(wasm, module: …)`) fails here by name, not as a
              // bare LinkError.
              const missing = [...new Set(WebAssembly.Module.imports(module).map((entry) => entry.module))]
                .filter((name) => !(name in imports));
              if (missing.length > 0) {
                throw new Error(`the reactor imports ${missing.join(", ")}, which this host doesn't supply`);
              }
              const instance = await WebAssembly.instantiate(module, imports);
              memory = instance.exports.memory;
              threads?.attach(imports, instance);
              options?.parts?.attach(instance);
              instance.exports._initialize();
              runtime = new Runtime(instance.exports);
              runtime.threads = threads;
            \(registerCalls.isEmpty ? "" : "\n  // Register the interfaces' dependency-proxy factories (docs/wasm_di.md).\n" + registerCalls)
              return new \(moduleName)(runtime);
            }

            """

        let used = runtimeImports.filter { name in
            out.range(of: "\\b\(name)\\b", options: .regularExpression) != nil
        }
        // Each once: features ask for some of the same names.
        let importList = Set(used).sorted()
            .map { "  \($0)," }
            .joined(separator: "\n")
        return jsHeader(moduleName: moduleName, declarations: false) + """
            import {
            \(importList)
            } from "./swift_ffi_runtime.js";\(reexports)

            """ + out
    }

    // MARK: - The module's declarations

    func emitTypeDeclarations(_ module: FFIModule, moduleName: String) -> String {
        let features = jsFeatures(module)

        var typeImports = ["Runtime", "WasiOverrides", "WasiOverridesFactory", "WasiThreadsOptions"]
        if features.hasThrowing { typeImports += ["Result", "SwiftError"] }
        if features.needsBlobs { typeImports += ["BridgeType", "Types"] }
        var reexportNames: [String] = []
        if features.hasThrowing { reexportNames += ["SwiftError", "type Result"] }
        if features.needsBlobs { reexportNames += ["Types", "type BridgeType"] }
        let reexports = reexportNames.isEmpty
            ? ""
            : "\n\n// Re-exported so consumers keep importing them from this module.\nexport { \(reexportNames.joined(separator: ", ")) } from \"./swift_ffi_runtime.js\";"

        var out = jsHeader(moduleName: moduleName, declarations: true) + """
            import type {
            \(typeImports.sorted().map { "  \($0)," }.joined(separator: "\n"))
            } from "./swift_ffi_runtime.js";\(reexports)

            """

        for structure in module.structs {
            out += "\nexport interface \(structure.name) {\n"
            for field in structure.fields {
                out += "  \(field.name): \(tsType(field.type));\n"
            }
            out += """
                }

                /** The runtime type token for `\(structure.name)` (generic calls). */
                export declare const \(structure.name)Type: BridgeType<\(structure.name)>;

                """
        }

        for enumeration in module.enums {
            let literals = enumeration.cases.enumerated().map { index, c -> String in
                c.rawValue.isEmpty
                    ? (enumeration.rawType == "String" ? "\"\(c.name)\"" : "\(index)")
                    : c.rawValue
            }
            out += """

                /** A raw-value copy of the Swift `\(enumeration.name)` enum. */
                export type \(enumeration.name) = \(literals.joined(separator: " | "));

                export declare const \(enumeration.name)Type: BridgeType<\(enumeration.name)>;

                """
        }

        // Interface-typed method parameters are declared as the Swift-owned
        // wrapper type: that is what a callback implementation is handed (an
        // owned +1 wrapper), and callers of Swift-owned instances hold
        // wrappers anyway.
        for interface in module.interfaces {
            out += "\nexport interface \(interface.name) {\n"
            for method in interface.methods {
                let params = tsDeclaredParameters(method.parameters, interfaceWrappers: true).joined(separator: ", ")
                // Async methods are Promises (a host implementation may also
                // return the value directly); throwing ones throw.
                let ret = method.isAsync ? "Promise<\(tsType(method.returnType))> | \(tsType(method.returnType))" : tsType(method.returnType)
                out += "  \(method.name)(\(params)): \(ret);\n"
            }
            out += "}\n"

            let release = interface.methods.contains { $0.name == "close" } ? "release" : "close"
            out += """

                export declare class Swift\(interface.name) implements \(interface.name) {
                  private handle;
                  private readonly runtime;
                  /** @internal Takes ownership of a +1 handle. */
                  constructor(runtime: Runtime, handle: number);
                  /** @internal */
                  borrowHandle(): number;
                  /** Releases the underlying Swift instance. Idempotent. */
                  \(release)(): void;
                  [Symbol.dispose](): void;

                """
            for method in interface.methods {
                let params = tsDeclaredParameters(method.parameters, interfaceWrappers: true).joined(separator: ", ")
                let declaredReturn = method.isAsync
                    ? "Promise<\(tsReturnType(method.returnType))>" : tsReturnType(method.returnType)
                out += "  \(method.name)(\(params)): \(declaredReturn);\n"
            }
            out += """
                }

                /** Wraps a consumer-implemented `\(interface.name)` as the ordinal
                 * dispatcher Swift's foreign proxy calls (method ordinal leads the
                 * arguments). */
                export declare function makeDispatcher_\(interface.name)(impl: \(interface.name), runtime?: () => Runtime): (args: Uint8Array) => Uint8Array;

                """
        }

        if features.hasDI {
            let entries = module.interfaces.map { interface in
                "  \(lowerFirst(interface.name)): (provide: () => \(interface.name), factory?: boolean) => \(moduleName)Dependency;"
            }
            out += """

                /** A host-injected dependency (docs/wasm_di.md): `key` is the
                 * interface's registry key (matched to the guest's proxy factory);
                 * `factory` set, the guest sees a factory closure (`() -> any P`),
                 * else the instance. */
                export type \(moduleName)Dependency = {
                  key: string;
                  factory: boolean;
                  dispatcher: (args: Uint8Array, runtime: () => Runtime) => Uint8Array;
                };

                /** Builders wrapping host implementations for injection. */
                export declare const Dependencies: {
                \(entries.joined(separator: "\n"))
                };

                """
        }

        out += """

            export declare class \(moduleName) {
              private readonly runtime;
              /** @internal */
              constructor(runtime: Runtime);

            """
        for function in module.functions {
            let generics = Set(function.genericParameters)
            var params = function.genericParameters.map { "\($0)_type: BridgeType<\($0)>" }
            params += tsDeclaredParameters(function.parameters, generics: generics, interfaceWrappers: false)
            let typeClause = function.genericParameters.isEmpty
                ? "" : "<\(function.genericParameters.joined(separator: ", "))>"
            out += "  \(function.name)\(typeClause)(\(params.joined(separator: ", "))): \(tsFacadeReturnType(function, generics: generics));\n"
        }
        out += "}\n"

        out += """

            /** Instantiates the reactor and returns the bridged API. `wasi`
             * merges over the built-in WASI shim, so a host can extend or
             * replace individual calls (clocks, fds, …) without forking; a
             * factory gets the memory accessor and the built-ins. */
            export declare function load(
              wasm: BufferSource | WebAssembly.Module,
              options?: {
                dependencies?: Record<string, \(features.hasDI ? "\(moduleName)Dependency" : "never")>,
                wasi?: WasiOverrides | WasiOverridesFactory,
                threads?: WasiThreadsOptions & { source?: string | URL | BufferSource },
                /** A reactor in parts: its placeholders' imports, and what is
                 * given the instance they stand in. */
                parts?: { imports: WebAssembly.Imports, attach(instance: WebAssembly.Instance): void } | null,
              },
            ): Promise<\(moduleName)>;

            """
        return out
    }
}
