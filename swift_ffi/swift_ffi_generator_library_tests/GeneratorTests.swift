import SwiftFFIGeneratorLibrary
import SwiftFFIIRLibrary
import XCTest

/// Exercises every backend against one small module: a function over each
/// bridgeable value type, an interface (crossing both directions), a struct,
/// and an async + throwing function — asserting the load-bearing lines of
/// each artifact rather than full golden text (the examples are the goldens;
/// these pin the contract). The Swift-side C ABI is macro-expanded into the
/// annotated module itself (see the plugin tests); the backends here generate
/// only CONSUMER-side artifacts against the same symbol scheme.
final class GeneratorTests: XCTestCase {
    private let module = FFIModule(
        functions: [
            FFIFunction(
                name: "greet",
                parameters: [
                    FFIParameter(label: "name", type: "String"),
                    FFIParameter(label: "count", type: "Int"),
                ],
                returnType: "String"
            ),
            FFIFunction(
                name: "describe",
                parameters: [FFIParameter(label: "counter", type: "Counter")],
                returnType: "String"
            ),
            FFIFunction(
                name: "fetch",
                parameters: [FFIParameter(label: "url", type: "String")],
                returnType: "String",
                isAsync: true,
                isThrowing: true
            ),
            FFIFunction(
                name: "tagged",
                parameters: [FFIParameter(label: "value", type: "Int")],
                returnType: "Int",
                namespace: "greeter"
            ),
        ],
        interfaces: [
            FFIInterface(
                name: "Counter",
                methods: [
                    FFIMethod(
                        name: "increment",
                        parameters: [FFIParameter(label: "by", type: "Int")],
                        returnType: "Int"
                    )
                ]
            )
        ],
        structs: [
            FFIStruct(
                name: "Stats",
                fields: [
                    FFIField(name: "count", type: "Int"),
                    FFIField(name: "label", type: "String"),
                ]
            )
        ],
        sourceModules: ["Greeter"]
    )

    private func artifact(_ kind: GeneratorKind) throws -> String {
        try Generator(module: module).artifact(kind: kind, moduleName: "Greeter")
    }

    func testMergeSkipsDeclarationsAlreadyPresent() throws {
        // The same source analyzed under two Bazel configurations (a module
        // reached through two dependency paths) must contribute its exports once.
        var merged = FFIModule()
        merged.merge(module)
        merged.merge(module)
        XCTAssertEqual(merged, module)
        XCTAssertEqual(merged.functions.count, 4)
        XCTAssertEqual(merged.interfaces.count, 1)
        XCTAssertEqual(merged.structs.count, 1)

        // A genuinely different declaration with a colliding name is kept so
        // validation can still report it.
        var variant = module
        variant.structs[0].fields.removeLast()
        merged.merge(variant)
        XCTAssertEqual(merged.structs.count, 2)
    }

    func testValidatePassesForBridgeableModule() throws {
        try Generator(module: module).validate()
    }

    func testValidateRejectsUnknownHandleType() {
        var bad = module
        bad.functions.append(
            FFIFunction(
                name: "mystery",
                parameters: [FFIParameter(label: "value", type: "Mystery")],
                returnType: "Void"
            ))
        XCTAssertThrowsError(try Generator(module: bad).validate()) { error in
            XCTAssertTrue("\(error)".contains("Mystery"))
        }
    }

    func testCHeaderDeclaresSymbols() throws {
        let header = try artifact(.cHeader)
        // Bare exports carry no module segment; `namespace:` adds one.
        XCTAssertTrue(header.contains("swift_ffi_greet"))
        XCTAssertTrue(header.contains("swift_ffi_greeter_tagged"))
        // Interfaces are ordinal-dispatch entries, not per-method symbols.
        XCTAssertTrue(header.contains("void *swift_ffi_Counter_invoke(void *handle, int32_t ordinal, const void *args, int32_t args_len);"))
        XCTAssertTrue(header.contains("void swift_ffi_Counter_release(void *handle);"))
        XCTAssertFalse(header.contains("Counter_increment"))
        // The fixed runtime entry points live in swift_abi.h, not per module.
        XCTAssertFalse(header.contains("greeter_alloc"))
        XCTAssertTrue(header.contains("#ifndef"))
    }

    func testJavaScriptWrapsExports() throws {
        let js = try artifact(.js)
        XCTAssertTrue(js.contains("export"))
        XCTAssertTrue(js.contains("greet"))
        XCTAssertTrue(js.contains("Counter"))
        // Wrapper methods dispatch through the interface's invoke entry.
        XCTAssertTrue(js.contains("swift_ffi_Counter_invoke"))
        // The fixed five-entry import table is always bound.
        XCTAssertTrue(js.contains("closure_invoke"))
        XCTAssertTrue(js.contains("dependency_get"))
        XCTAssertTrue(js.contains("task_enqueue"))
        XCTAssertTrue(js.contains("async_complete"))
        // The loader registers the dependency-proxy factories.
        XCTAssertTrue(js.contains("swift_ffi_register_Counter"))
        // Runtime staging uses the fixed allocator names.
        XCTAssertTrue(js.contains("swift_ffi_alloc"))
        // JavaScript, nothing of TypeScript's: no type imports, annotations
        // or casts for a compiler to take out.
        XCTAssertFalse(js.contains("import type"))
        XCTAssertFalse(js.contains("type WasmValue"))
        XCTAssertFalse(js.contains(" as number"))
        XCTAssertFalse(js.contains("export interface"))
        XCTAssertFalse(js.contains("implements"))
        XCTAssertFalse(js.contains("): void {"))
    }

    func testDeclarationsTypeTheModule() throws {
        let dts = try artifact(.dts)
        XCTAssertTrue(dts.contains("import type {"))
        XCTAssertTrue(dts.contains("export interface Counter {"))
        XCTAssertTrue(dts.contains("export declare class SwiftCounter implements Counter {"))
        XCTAssertTrue(dts.contains("export interface Stats {"))
        XCTAssertTrue(dts.contains("export declare const StatsType: BridgeType<Stats>;"))
        XCTAssertTrue(dts.contains("export declare class Greeter {"))
        XCTAssertTrue(dts.contains("export declare function load("))
        XCTAssertTrue(dts.contains("): Promise<Greeter>;"))
        // Declarations only: no bodies.
        XCTAssertFalse(dts.contains("this.runtime"))
        XCTAssertFalse(dts.contains("swift_ffi_Counter_invoke"))
    }

    func testJavaScriptWrapperReleasesBesideAnInterfaceClose() throws {
        // A connection-like interface with a `close` of its own: the
        // wrapper's release takes another name, since a class cannot
        // overload `close()` with it.
        var connection = module
        connection.interfaces.append(
            FFIInterface(
                name: "Connection",
                methods: [
                    FFIMethod(
                        name: "close",
                        parameters: [FFIParameter(label: "code", type: "Int32")],
                        returnType: "Void"
                    )
                ]
            ))
        let js = try Generator(module: connection).artifact(kind: .js, moduleName: "Greeter")
        XCTAssertTrue(js.contains("  close(code) {"))
        XCTAssertTrue(js.contains("  release() {"))
        XCTAssertTrue(js.contains("Connection used after release()"))
        // Other wrappers keep `close()`.
        XCTAssertTrue(js.contains("Counter used after close()"))
        let dts = try Generator(module: connection).artifact(kind: .dts, moduleName: "Greeter")
        XCTAssertTrue(dts.contains("  close(code: number): void;"))
        XCTAssertTrue(dts.contains("  release(): void;"))
    }

    func testKotlinEmitsFacadeAndWrapper() throws {
        let kotlin = try Generator(module: module).artifact(
            kind: .kotlin, moduleName: "Greeter",
            javaPackage: "dev.example.greeter", javaClass: "Greeter", libraryName: "greeter")
        XCTAssertTrue(kotlin.contains("package dev.example.greeter"))
        XCTAssertTrue(kotlin.contains("swiftffi.NativeLibraries.load(\"greeter\")"))
        // A library linked against a shared platform loads it first.
        let shared = try Generator(module: module).artifact(
            kind: .kotlin, moduleName: "Greeter", javaPackage: "dev.example.greeter",
            javaClass: "Greeter", libraryName: "greeter", preloadLibraries: ["platform"])
        XCTAssertTrue(shared.contains(
            "swiftffi.NativeLibraries.load(\"platform\")\n    swiftffi.NativeLibraries.load(\"greeter\")"))
        XCTAssertTrue(kotlin.contains("Counter"))
        // One ordinal-dispatch external per interface.
        XCTAssertTrue(kotlin.contains("external fun counterInvokeRaw(handle: Long, ordinal: Int, args: ByteArray): ByteArray"))
    }

    /// Every list type an interface a consumer implements may take or return
    /// ([Int], [Int32], [Double], [Bool], [String]): a Kotlin List of its
    /// element in the contract, and each item checked as it is decoded (the
    /// blob's Int is a Long, its Int32 an Int), so no list arrives as a Long.
    func testKotlinInterfaceListsOfEveryElementType() throws {
        let lists: [(swift: String, kotlin: String)] = [
            ("[Int]", "Long"), ("[Int32]", "Int"), ("[Double]", "Double"), ("[Bool]", "Boolean"), ("[String]", "String"),
        ]
        let source = FFIInterface(
            name: "Source",
            methods: lists.enumerated().map { index, list in
                FFIMethod(
                    name: "echo\(index)",
                    parameters: [FFIParameter(label: "values", type: list.swift)],
                    returnType: list.swift)
            })
        // Passed into Swift as a parameter: consumers implement it.
        let module = FFIModule(
            functions: [
                FFIFunction(name: "use", parameters: [FFIParameter(label: "source", type: "Source")], returnType: "Int")
            ],
            interfaces: [source],
            sourceModules: ["Lists"])
        let generator = Generator(module: module)
        try generator.validate()
        let kotlin = try generator.artifact(
            kind: .kotlin, moduleName: "Lists", javaPackage: "dev.example.lists", javaClass: "Lists", libraryName: "lists")
        for (index, list) in lists.enumerated() {
            // The contract.
            XCTAssertTrue(
                kotlin.contains("fun echo\(index)(values: List<\(list.kotlin)>): List<\(list.kotlin)>"),
                "\(list.swift) in the contract")
            // Swift's call into a consumer's implementation: the argument.
            XCTAssertTrue(
                kotlin.contains(
                    "val a0 = (swiftffi.BridgeBlob.decodeValue(r) as swiftffi.BridgeList).items.map { it as \(list.kotlin) }"),
                "\(list.swift) as a consumer's argument")
        }
        // A Swift-owned instance's answer, decoded the same way.
        XCTAssertTrue(kotlin.contains("return (decoded as swiftffi.BridgeList).items.map { it as Long }"))
        XCTAssertFalse(kotlin.contains("values: Long"), "no list typed as a Long")
    }

    /// A list of a type the bridge doesn't carry is refused by the generator,
    /// not emitted as something that fails at run time.
    func testValidateRejectsAListOfAnUnsupportedElement() {
        let module = FFIModule(
            functions: [
                FFIFunction(name: "use", parameters: [FFIParameter(label: "source", type: "Source")], returnType: "Int")
            ],
            interfaces: [
                FFIInterface(name: "Source", methods: [
                    FFIMethod(name: "nested", parameters: [FFIParameter(label: "values", type: "[[Int]]")], returnType: "Int")
                ])
            ],
            sourceModules: ["Lists"])
        XCTAssertThrowsError(try Generator(module: module).validate())
    }

    func testJNIAdapterExportsJavaSymbols() throws {
        let adapter = try Generator(module: module).artifact(
            kind: .jniAdapter, moduleName: "Greeter",
            javaPackage: "dev.example.greeter", javaClass: "Greeter")
        XCTAssertTrue(adapter.contains("Java_dev_example_greeter_GreeterNative_greetRaw"))
        // The adapter calls the macro-expanded C ABI, never bespoke glue.
        XCTAssertTrue(adapter.contains("swift_ffi_greet"))
        XCTAssertTrue(adapter.contains("swift_ffi_greeter_tagged"))
        XCTAssertTrue(adapter.contains("Java_dev_example_greeter_GreeterNative_counterInvokeRaw"))
        XCTAssertTrue(adapter.contains("swift_ffi_Counter_invoke"))
        // Byte boxes drain through the fixed runtime entry points.
        XCTAssertTrue(adapter.contains("swift_ffi_string_len"))
        XCTAssertTrue(adapter.contains("#include \"greeter.h\""))
    }

    func testSwiftHostEmitsFacadeAndEngineLoad() throws {
        let host = try artifact(.swiftHostWasm)
        XCTAssertTrue(host.contains("public static func load("))
        XCTAssertTrue(host.contains("engine: any SwiftFFIWasmEngine, wasm: [UInt8]"))
        XCTAssertTrue(host.contains("Stats"))
        // Method calls go through the invoke entry; register exports run at load.
        XCTAssertTrue(host.contains("swift_ffi_Counter_invoke"))
        XCTAssertTrue(host.contains("swift_ffi_register_Counter"))
        XCTAssertTrue(host.contains("runtime.standardImports()"))
    }

    func testCHostEmitsDispatchTable() throws {
        let cHost = try artifact(.cHostWasm)
        XCTAssertTrue(cHost.contains("swift_ffi_greet"))
        XCTAssertTrue(cHost.contains("swift_ffi_host_standard_imports"))
        XCTAssertTrue(cHost.contains("swift_ffi_register_Counter"))
        // The interface registry key backs dependency injection.
        XCTAssertTrue(cHost.contains("GREETER_KEY_Counter \"swift_ffi_Counter\""))
    }

    // MARK: - Erased shapes across the consumer backends

    private var v2Module: FFIModule {
        var extended = module
        extended.functions.append(
            FFIFunction(
                name: "echo",
                parameters: [
                    FFIParameter(label: "_", type: "T"),
                    FFIParameter(label: "fallback", type: "T"),
                ],
                returnType: "T",
                genericParameters: ["T"]
            ))
        extended.functions.append(
            FFIFunction(
                name: "transform",
                parameters: [
                    FFIParameter(label: "_", type: "Int"),
                    FFIParameter(
                        label: "using", type: "(Int) -> Int",
                        closure: FFIClosureType(parameters: ["Int"], returnType: "Int")),
                ],
                returnType: "Int"
            ))
        extended.functions.append(
            FFIFunction(
                name: "makeGreeter",
                parameters: [FFIParameter(label: "prefix", type: "String")],
                returnType: "(String, Int) throws -> String",
                isThrowing: true,
                returnClosure: FFIClosureType(
                    parameters: ["String", "Int"], returnType: "String", isThrowing: true)
            ))
        extended.functions.append(
            FFIFunction(
                name: "run",
                parameters: [FFIParameter(label: "ticker", type: "Ticker")],
                returnType: "Void"
            ))
        extended.interfaces.append(
            FFIInterface(
                name: "Ticker",
                methods: [
                    FFIMethod(
                        name: "subscribe",
                        parameters: [
                            FFIParameter(
                                label: "_", type: "@escaping (Int) -> Void",
                                closure: FFIClosureType(parameters: ["Int"], returnType: "Void"))
                        ],
                        returnType: "Void")
                ]))
        extended.functions.append(
            FFIFunction(
                name: "describeResult",
                parameters: [
                    FFIParameter(
                        label: "_", type: "Result<Int, Error>", resultSuccess: "Int")
                ],
                returnType: "String"
            ))
        return extended
    }

    func testValidatePassesForV2Module() throws {
        try Generator(module: v2Module).validate()
    }

    func testCppEmitsIdiomaticBindings() throws {
        let cpp = try Generator(module: v2Module).artifact(kind: .cpp, moduleName: "Greeter")
        XCTAssertTrue(cpp.contains("namespace greeter"))
        XCTAssertTrue(cpp.contains("template <typename T>"))
        XCTAssertTrue(cpp.contains("std::function<int64_t(int64_t)>"))
        // A returned closure: a std::function owning the handle.
        XCTAssertTrue(cpp.contains("inline swiftffi::Result<std::function<std::string(std::string, int64_t)>> makeGreeter("), cpp)
        XCTAssertTrue(cpp.contains("swiftffi::make_function<std::string, std::string, int64_t>(raw, swift_ffi_closure_call, swift_ffi_closure_release, detail::box_ops())"), cpp)
        // Interface closure parameters: lent as FOREIGN, received as a function.
        XCTAssertTrue(cpp.contains("virtual void subscribe(std::function<void(int64_t)> arg0) = 0;"), cpp)
        XCTAssertTrue(cpp.contains("w.type_header(swiftffi::blob::kForeign, \"closure\");"), cpp)
        XCTAssertTrue(cpp.contains("auto a0 = swiftffi::make_function<void, int64_t>((void *)(intptr_t)reader.i64()"), cpp)
        XCTAssertTrue(cpp.contains("struct traits<greeter::Stats>"))
        // Structs are identified on the wire by NAME.
        XCTAssertTrue(cpp.contains("w.type_header(blob::kStruct, \"Stats\")"))
        XCTAssertTrue(cpp.contains("class SwiftCounter final : public Counter"))
        // Wrapper methods dispatch through the invoke entry.
        XCTAssertTrue(cpp.contains("swift_ffi_Counter_invoke"))
        // The fixed runtime entry points replace per-module boxes.
        XCTAssertTrue(cpp.contains("swift_ffi_string_len"))
        XCTAssertFalse(cpp.contains("Lazy"))
    }

    func testKotlinEmitsV2Shapes() throws {
        let kotlin = try Generator(module: v2Module).artifact(
            kind: .kotlin, moduleName: "Greeter",
            javaPackage: "dev.example.greeter", javaClass: "Greeter", libraryName: "greeter")
        XCTAssertTrue(kotlin.contains("inline fun <reified T : Any> echo"))
        // A returned closure: a Kotlin function owning the handle.
        XCTAssertTrue(kotlin.contains("fun makeGreeter(prefix: String): Result<(String, Long) -> String> ="), kotlin)
        XCTAssertTrue(kotlin.contains("Result.success(swiftClosure_makeGreeter(GreeterNative.makeGreeterRaw("), kotlin)
        XCTAssertTrue(kotlin.contains("internal fun swiftClosure_makeGreeter(handle: Long): (String, Long) -> String {"), kotlin)
        XCTAssertTrue(kotlin.contains("swiftffi.SwiftClosureHandle(handle, GreeterNative::closureCallRaw, GreeterNative::closureReleaseRaw)"), kotlin)
        XCTAssertTrue(kotlin.contains("external fun closureCallRaw(handle: Long, args: ByteArray): ByteArray"), kotlin)
        // Interface closure parameters both ways.
        XCTAssertTrue(kotlin.contains("fun subscribe(arg0: (Long) -> Unit)"), kotlin)
        XCTAssertTrue(kotlin.contains("val c0 = GreeterNative.closureWrapRaw(swiftffi.SwiftClosure {"), kotlin)
        XCTAssertTrue(kotlin.contains("finally { GreeterNative.closureFreeRaw(c0) }"), kotlin)
        XCTAssertTrue(kotlin.contains("val a0 = swiftClosure_Ticker_subscribe_0((swiftffi.BridgeBlob.decodeValue(r) as swiftffi.SwiftHandle).bits)"), kotlin)
        XCTAssertFalse(kotlin.contains("Lazy"))
        XCTAssertTrue(kotlin.contains("swiftffi.SwiftClosure"))
        XCTAssertTrue(kotlin.contains("data class Stats"))
        XCTAssertTrue(kotlin.contains("StatsCodec"))
        // Struct codecs key on the wire NAME, not an ordinal.
        XCTAssertTrue(kotlin.contains("override val name = \"Stats\""))
    }

    func testJavaScriptPrimitiveArrayMethods() throws {
        let generator = Generator(module: FFIModule(interfaces: [
            FFIInterface(name: "Layout", methods: [
                FFIMethod(name: "positions", parameters: [
                    FFIParameter(label: "offsets", type: "[Int32]"),
                    FFIParameter(label: "indices", type: "[Int]"),
                    FFIParameter(label: "flags", type: "[Bool]"),
                ], returnType: "[Double]")
            ])
        ]))
        let js = try generator.artifact(kind: .js, moduleName: "LayoutKit")
        XCTAssertTrue(js.contains("Types.array(Types.int32).decode(r)"))
        XCTAssertTrue(js.contains("Types.array(Types.int).decode(r)"))
        XCTAssertTrue(js.contains("Types.array(Types.bool).decode(r)"))
        XCTAssertTrue(js.contains("encodeWith(Types.array(Types.double), impl.positions("))
        let dts = try generator.artifact(kind: .dts, moduleName: "LayoutKit")
        XCTAssertTrue(dts.contains("positions(offsets: number[], indices: number[], flags: boolean[]): number[]"), dts)
    }

    func testJavaScriptEmitsV2Shapes() throws {
        let js = try Generator(module: v2Module).artifact(kind: .js, moduleName: "Greeter")
        XCTAssertTrue(js.contains("echo(T_type, "))
        XCTAssertTrue(js.contains("StatsType"))
        XCTAssertTrue(js.contains("typeHeader(Tags.struct, \"Stats\")"))
        XCTAssertTrue(js.contains("closure_invoke"))
        // A returned closure: a function over the handle (swiftFunction, in
        // the shared runtime file).
        XCTAssertTrue(js.contains("return { ok: true, value: swiftFunction(this.runtime, r, [Types.string, Types.int], Types.string) };"), js)
        XCTAssertTrue(js.contains("  swiftFunction,"), js)
        // Interface closure parameters both ways.
        XCTAssertTrue(js.contains("writeForeign(w, \"closure\", registerForeign((args) =>"), js)
        XCTAssertTrue(js.contains("const a0 = swiftFunction(runtime(), readHandleBits(r, \"closure\"), [Types.int], null);"), js)
        XCTAssertTrue(js.contains("(provide, factory = true) =>"), js)
        XCTAssertFalse(js.contains("Lazy"))
        let dts = try Generator(module: v2Module).artifact(kind: .dts, moduleName: "Greeter")
        XCTAssertTrue(dts.contains("echo<T>(T_type: BridgeType<T>"))
        XCTAssertTrue(dts.contains("makeGreeter(prefix: string): Result<((a0: string, a1: number) => string)>;"), dts)
        XCTAssertTrue(dts.contains("subscribe(arg0: (a0: number) => void): void;"), dts)
        XCTAssertTrue(dts.contains("factory: boolean;"), dts)
        XCTAssertFalse(dts.contains("Lazy"))
    }

    func testClosureHandlesInTheAdapterHeaderAndHosts() throws {
        let generator = Generator(module: v2Module)
        let adapter = try generator.artifact(
            kind: .jniAdapter, moduleName: "Greeter", javaPackage: "dev.example.greeter", javaClass: "Greeter")
        XCTAssertTrue(adapter.contains("Java_dev_example_greeter_GreeterNative_closureCallRaw"), adapter)
        XCTAssertTrue(adapter.contains("swift_ffi_closure_call((void *)(intptr_t)handle, args_bytes, (int32_t)args_len)"), adapter)
        XCTAssertTrue(adapter.contains("swift_ffi_closure_release((void *)(intptr_t)handle)"), adapter)
        XCTAssertTrue(adapter.contains("Java_dev_example_greeter_GreeterNative_closureWrapRaw"), adapter)
        XCTAssertTrue(adapter.contains("Java_dev_example_greeter_GreeterNative_closureFreeRaw"), adapter)
        // The returned closure handle crosses JNI as a jlong.
        XCTAssertTrue(adapter.contains("JNIEXPORT jlong JNICALL Java_dev_example_greeter_GreeterNative_makeGreeterRaw"), adapter)
        let header = try generator.artifact(kind: .cHeader, moduleName: "Greeter")
        XCTAssertTrue(header.contains("/* Returns a closure handle: (String, Int) -> String (throws: an ERROR blob). */"), header)
        XCTAssertTrue(header.contains("void * swift_ffi_makeGreeter(const void *p0, int32_t p0_len, void **error_out);"), header)
        // The wasm hosts leave closures out, saying so.
        let swiftHost = try generator.artifact(kind: .swiftHostWasm, moduleName: "Greeter")
        XCTAssertTrue(swiftHost.contains("// subscribe: takes a closure; not bridged to the Swift host yet."), swiftHost)
        XCTAssertTrue(swiftHost.contains("factory: Bool = true, _ provide:"), swiftHost)
        let cHost = try generator.artifact(kind: .cHostWasm, moduleName: "Greeter")
        XCTAssertTrue(cHost.contains("makeGreeter(): returns a closure"), cHost)
        XCTAssertTrue(cHost.contains("int factory;"), cHost)
    }

    func testValidateRejectsInterfaceClosureOfInterface() {
        var module = v2Module
        module.interfaces.append(
            FFIInterface(name: "Bad", methods: [
                FFIMethod(
                    name: "take",
                    parameters: [
                        FFIParameter(
                            label: "_", type: "@escaping (Counter) -> Void",
                            closure: FFIClosureType(parameters: ["Counter"], returnType: "Void"))
                    ],
                    returnType: "Void")
            ]))
        XCTAssertThrowsError(try Generator(module: module).validate())
    }

    /// `Data` crosses as `[UInt8]` does: every backend sees the same types.
    func testDataIsBytesInEveryBackend() throws {
        let module = FFIModule(
            functions: [
                FFIFunction(
                    name: "reversed", parameters: [FFIParameter(label: "_", type: "Data")], returnType: "Data"),
                FFIFunction(
                    name: "load", parameters: [], returnType: "Data", isThrowing: true, wrapsResult: true),
                FFIFunction(
                    name: "makeEcho", parameters: [], returnType: "(Data) -> Data",
                    returnClosure: FFIClosureType(parameters: ["Data"], returnType: "Data")),
                FFIFunction(
                    name: "use", parameters: [FFIParameter(label: "store", type: "Store")], returnType: "Void"),
            ],
            interfaces: [
                FFIInterface(name: "Store", methods: [
                    FFIMethod(name: "put", parameters: [FFIParameter(label: "blob", type: "Foundation.Data")], returnType: "Data")
                ])
            ],
            structs: [FFIStruct(name: "Packet", fields: [FFIField(name: "payload", type: "Data")])],
            sourceModules: ["Bytes"])
        let generator = Generator(module: module)
        try generator.validate()
        let kotlin = try generator.artifact(kind: .kotlin, moduleName: "Bytes", javaPackage: "dev.example", javaClass: "Bytes")
        XCTAssertTrue(kotlin.contains("fun reversed(arg0: ByteArray): ByteArray"), kotlin)
        XCTAssertTrue(kotlin.contains("fun put(blob: ByteArray): ByteArray"), kotlin)
        XCTAssertTrue(kotlin.contains("data class Packet(val payload: ByteArray)"), kotlin)
        XCTAssertTrue(kotlin.contains("fun makeEcho(): (ByteArray) -> ByteArray"), kotlin)
        let dts = try generator.artifact(kind: .dts, moduleName: "Bytes")
        XCTAssertTrue(dts.contains("reversed(arg0: Uint8Array): Uint8Array;"), dts)
        XCTAssertTrue(dts.contains("payload: Uint8Array;"), dts)
        let cpp = try generator.artifact(kind: .cpp, moduleName: "Bytes")
        XCTAssertTrue(cpp.contains("inline std::vector<uint8_t> reversed(const std::vector<uint8_t> &arg0)"), cpp)
        let header = try generator.artifact(kind: .cHeader, moduleName: "Bytes")
        XCTAssertTrue(header.contains("swift_ffi_reversed(const void *p0, int32_t p0_len);"), header)
        let rust = try generator.artifact(kind: .rust, moduleName: "Bytes")
        XCTAssertTrue(rust.contains("Vec<u8>"), rust)
    }

    func testRustEmitsConsumerBindings() throws {
        let rust = try Generator(module: v2Module).artifact(kind: .rust, moduleName: "Greeter")
        XCTAssertTrue(rust.contains("fn swift_ffi_greet("))
        XCTAssertTrue(rust.contains("fn swift_ffi_string_len(b: *mut c_void) -> i32;"))
        XCTAssertTrue(rust.contains("w.type_header(7, \"Stats\");"))
    }
}
