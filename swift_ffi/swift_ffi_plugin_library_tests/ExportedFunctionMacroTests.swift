import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import SwiftSyntaxMacrosTestSupport
import XCTest

final class ExportedFunctionMacroTests: XCTestCase {
    private let macros: [String: any Macro.Type] = [
        "ExportedFunction": ExportedFunctionMacro.self
    ]

    /// The peers `@ExportedFunction` adds to the function in `source` (its
    /// C entry points), as text; throws the macro's diagnostic.
    private func peers(_ source: String) throws -> String {
        let parsed = Parser.parse(source: source)
        let function = try XCTUnwrap(parsed.statements.first?.item.as(FunctionDeclSyntax.self))
        let attribute = try XCTUnwrap(function.attributes.compactMap { $0.as(AttributeSyntax.self) }
            .first { $0.attributeName.trimmedDescription == "ExportedFunction" })
        return try ExportedFunctionMacro.expansion(
            of: attribute, providingPeersOf: function, in: BasicMacroExpansionContext())
            .map(\.description).joined(separator: "\n")
    }

    func testBridgeableFunctionExpands() throws {
        let peers = try peers("""
            @ExportedFunction
            public func greet(name: String, count: Int) -> String { name }
            """)
        XCTAssertTrue(peers.contains("@c(swift_ffi_greet)"), peers)
        XCTAssertTrue(peers.contains(
            "public func swift_ffi_greet(_ p0: UnsafeRawPointer?, _ p0_len: Int32, _ p1: Int) -> UnsafeMutableRawPointer"), peers)
        XCTAssertTrue(peers.contains(
            "greet(name: IsomerFFI.SwiftFFIBridge.string(p0, p0_len), count: p1)"), peers)
    }

    func testInterfaceExistentialParameterExpands() throws {
        // `any Counter` canonicalizes to the bare protocol name, which is a
        // possible interface — permitted here, validated by the analyzer.
        let peers = try peers("""
            @ExportedFunction
            public func describe(counter: any Counter) -> String { "" }
            """)
        // A Swift box or a foreign object: an id on the web, a pointer natively.
        XCTAssertTrue(peers.contains("_ p0: UnsafeMutableRawPointer?, _ p0_foreign: Int32"), peers)
        XCTAssertTrue(peers.contains("_ p0: UnsafeMutableRawPointer?, _ p0_foreign: UnsafeRawPointer?"), peers)
        XCTAssertTrue(peers.contains("describe(counter: swiftFFIResolve_Counter(p0, p0_foreign))"), peers)
    }

    func testResultReturnThrowsItsFailure() throws {
        let peers = try peers("""
            @ExportedFunction
            public func risky() -> Result<String, MyError> { .success("") }
            """)
        XCTAssertTrue(peers.contains(
            "public func swift_ffi_risky(_ error_out: UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> UnsafeMutableRawPointer?"), peers)
        XCTAssertTrue(peers.contains("try risky().get()"), peers)
        XCTAssertTrue(peers.contains("error_out?.pointee"), peers)
    }

    func testUnbridgeableParameterDiagnoses() {
        assertMacroExpansion(
            """
            @ExportedFunction
            public func bad(values: [Float]) {}
            """,
            expandedSource: """
                public func bad(values: [Float]) {}
                """,
            diagnostics: [
                DiagnosticSpec(
                    message: "@ExportedFunction bad parameter 'values' has unbridgeable type "
                        + "'[Float]'. Supported: Int, Int32, Double, Bool, String, [UInt8], Data, "
                        + "or an @ExportedInterface protocol.",
                    line: 1,
                    column: 1
                )
            ],
            macros: macros
        )
    }

    /// Arrays of scalars and strings cross as lists.
    func testScalarArrayParameterExpands() throws {
        let peers = try peers("""
            @ExportedFunction
            public func sum(values: [Double]) {}
            """)
        XCTAssertTrue(peers.contains(
            "sum(values: try! [Double](bridgeValue: IsomerFFI.SwiftFFIBlob.decode(p0, p0_len)))"), peers)
    }

    func testNonFunctionDiagnoses() {
        assertMacroExpansion(
            """
            @ExportedFunction
            public var count = 0
            """,
            expandedSource: """
                public var count = 0
                """,
            diagnostics: [
                DiagnosticSpec(
                    message: "@ExportedFunction can only be applied to a function.",
                    line: 1,
                    column: 1
                )
            ],
            macros: macros
        )
    }

    // MARK: - Bridge v2

    func testGenericBridgeableFunctionExpands() throws {
        let peers = try peers("""
            @ExportedFunction
            public func echo<T: Bridgeable>(_ value: T, fallback: T) -> T { value }
            """)
        // The first T is opened from its blob; the others decode as it.
        XCTAssertTrue(peers.contains(
            "private func swiftFFIThunk_echo<T: IsomerFFI.Bridgeable>(_ p0: T, _ p1: IsomerFFI.BridgeValue) throws -> [UInt8]"), peers)
        XCTAssertTrue(peers.contains("let v1 = try T(bridgeValue: p1)"), peers)
        XCTAssertTrue(peers.contains(
            "let opened0 = try IsomerFFI.SwiftFFIBlob.bindAny(IsomerFFI.SwiftFFIBlob.decode(p0, p0_len))"), peers)
    }

    func testGenericWithoutConstraintDiagnoses() {
        assertMacroExpansion(
            """
            @ExportedFunction
            public func echo<T>(_ value: T) -> T { value }
            """,
            expandedSource: """
                public func echo<T>(_ value: T) -> T { value }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message: "@ExportedFunction echo generic parameter 'T' must be constrained to "
                        + "'Bridgeable' (generic exports bridge by erasing to the Bridgeable "
                        + "vocabulary).",
                    line: 1,
                    column: 1
                )
            ],
            macros: macros
        )
    }

    func testReturnOnlyGenericDiagnoses() {
        assertMacroExpansion(
            """
            @ExportedFunction
            public func make<T: Bridgeable>(count: Int) -> T { fatalError() }
            """,
            expandedSource: """
                public func make<T: Bridgeable>(count: Int) -> T { fatalError() }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message: "@ExportedFunction make generic parameter 'T' must appear as the type "
                        + "of at least one parameter (return-only generics cannot cross the erased "
                        + "ABI).",
                    line: 1,
                    column: 1
                )
            ],
            macros: macros
        )
    }

    func testClosureParameterExpands() throws {
        let peers = try peers("""
            @ExportedFunction
            public func transform(_ x: Int, using f: (Int) -> Int) -> Int { f(x) }
            """)
        XCTAssertTrue(peers.contains("IsomerFFI.SwiftFFIWasmDispatcher(id: p1)"), peers)
        XCTAssertTrue(peers.contains("IsomerFFI.SwiftFFIClosureBox(copyingRaw: p1!)"), peers)
        XCTAssertTrue(peers.contains("return try! Int(bridgeValue: IsomerFFI.SwiftFFIBlob.decode(resultBytes))"), peers)
        XCTAssertTrue(peers.contains("return transform(p0, using: v1)"), peers)
    }

    func testEscapingClosureParameterExpands() throws {
        let peers = try peers("""
            @ExportedFunction
            public func onTick(_ callback: @escaping (Int) -> Void) {}
            """)
        XCTAssertTrue(peers.contains("let v0: (Int) -> Void = { a0 in"), peers)
        XCTAssertTrue(peers.contains("_ = try! dispatcher0.invoke(args)"), peers)
        XCTAssertTrue(peers.contains("onTick(v0)"), peers)
    }

    func testThrowingClosureParameterPropagates() throws {
        let peers = try peers("""
            @ExportedFunction
            public func apply(_ f: (Int) throws -> Int) -> Int { (try? f(1)) ?? 0 }
            """)
        XCTAssertTrue(peers.contains("let v0: (Int) throws -> Int = { a0 in"), peers)
        XCTAssertTrue(peers.contains("let resultBytes = try dispatcher0.invoke(args)"), peers)
    }

    func testClosureWithUnbridgeableElementDiagnoses() {
        assertMacroExpansion(
            """
            @ExportedFunction
            public func bad(f: ([Float]) -> Void) {}
            """,
            expandedSource: """
                public func bad(f: ([Float]) -> Void) {}
                """,
            diagnostics: [
                DiagnosticSpec(
                    message: "@ExportedFunction bad parameter 'f' closure parameter has "
                        + "unbridgeable type '[Float]'. Supported: Int, Int32, Double, "
                        + "Bool, String, [UInt8], Data, or an @ExportedInterface protocol.",
                    line: 1,
                    column: 1
                )
            ],
            macros: macros
        )
    }

    func testDataCrossesAsBytes() throws {
        let peers = try peers("""
            @ExportedFunction
            public func reversed(_ data: Data) -> Data { Data(data.reversed()) }
            """)
        // (ptr, len) in, copied once into Data; a byte box out.
        XCTAssertTrue(peers.contains(
            "public func swift_ffi_reversed(_ p0: UnsafeRawPointer?, _ p0_len: Int32) -> UnsafeMutableRawPointer"), peers)
        XCTAssertTrue(peers.contains("reversed(IsomerFFI.SwiftFFIBridge.data(p0, p0_len))"), peers)
        XCTAssertTrue(peers.contains(
            "IsomerFFI.SwiftFFIStringBox(bytes: IsomerFFI.SwiftFFIBridge.bytes(reversed("), peers)
    }

    func testDataInErasedPositions() throws {
        // Result payloads, async results and closures: Data's Bridgeable
        // conformance (.bytes).
        let result = try peers("""
            @ExportedFunction
            public func load() -> Result<Data, Error> { .success(Data()) }
            """)
        XCTAssertTrue(result.contains("IsomerFFI.SwiftFFIStringBox(bytes: IsomerFFI.SwiftFFIBridge.bytes("), result)
        let async = try peers("""
            @ExportedFunction
            public func fetch(_ data: Data) async -> Data { data }
            """)
        XCTAssertTrue(async.contains("IsomerFFI.SwiftFFIBlob.encode((result).bridgeValue)"), async)
        let closure = try peers("""
            @ExportedFunction
            public func makeEcho() -> (Data) -> Data { { $0 } }
            """)
        XCTAssertTrue(closure.contains("let a0 = try Data(bridgeValue: arguments[0])"), closure)
    }

    func testClosureReturnExpands() throws {
        let peers = try peers("""
            @ExportedFunction
            public func makeGreeter(prefix: String) -> (String, Int) -> String { { name, _ in prefix + name } }
            """)
        XCTAssertTrue(peers.contains("-> UnsafeMutableRawPointer {"), peers)
        XCTAssertTrue(peers.contains("let returnedClosure = makeGreeter(prefix: IsomerFFI.SwiftFFIBridge.string(p0, p0_len))"), peers)
        XCTAssertTrue(peers.contains("let returnedHandle = IsomerFFI.SwiftFFIClosureHandle { argumentBytes in"), peers)
        XCTAssertTrue(peers.contains("guard arguments.count == 2 else {"), peers)
        XCTAssertTrue(peers.contains("let a0 = try String(bridgeValue: arguments[0])"), peers)
        XCTAssertTrue(peers.contains("let a1 = try Int(bridgeValue: arguments[1])"), peers)
        XCTAssertTrue(peers.contains("let result = returnedClosure(a0, a1)"), peers)
        XCTAssertTrue(peers.contains("return IsomerFFI.SwiftFFIBlob.encode((result).bridgeValue)"), peers)
        XCTAssertTrue(peers.contains("return returnedHandle.retained()"), peers)
    }

    func testThrowingClosureReturnExpands() throws {
        let peers = try peers("""
            @ExportedFunction
            public func makeParser() throws -> (String) throws -> Int { { _ in 0 } }
            """)
        // The export throws (an error box), and so does the closure (an ERROR blob).
        XCTAssertTrue(peers.contains("-> UnsafeMutableRawPointer? {"), peers)
        XCTAssertTrue(peers.contains("let returnedClosure = try makeParser()"), peers)
        XCTAssertTrue(peers.contains("let result = try returnedClosure(a0)"), peers)
    }

    func testVoidClosureReturnExpands() throws {
        let peers = try peers("""
            @ExportedFunction
            public func makeTick() -> () -> Void { {} }
            """)
        XCTAssertTrue(peers.contains("guard arguments.count == 0 else {"), peers)
        XCTAssertTrue(peers.contains("    returnedClosure()"), peers)
        XCTAssertTrue(peers.contains("return IsomerFFI.SwiftFFIBlob.encode(.void)"), peers)
    }

    func testGenericClosureReturnWrapsInTheTrampoline() throws {
        let peers = try peers("""
            @ExportedFunction
            public func constant<T: Bridgeable>(_ value: T) -> () -> T { { value } }
            """)
        XCTAssertTrue(peers.contains("throws -> IsomerFFI.SwiftFFIClosureHandle {"), peers)
        XCTAssertTrue(peers.contains("return try swiftFFIThunk_constant(opened0).retained()"), peers)
    }

    func testClosureReturnWithInterfaceElementDiagnoses() {
        XCTAssertThrowsError(try peers("""
            @ExportedFunction
            public func make() -> (any Counter) -> Int { { _ in 0 } }
            """))
    }

    func testAsyncClosureReturnDiagnoses() {
        XCTAssertThrowsError(try peers("""
            @ExportedFunction
            public func make() async -> () -> Int { { 0 } }
            """))
    }

    func testNestedClosureDiagnoses() {
        XCTAssertThrowsError(try peers("""
            @ExportedFunction
            public func make() -> () -> () -> Int { { { 0 } } }
            """))
    }

    func testLazyIsNoLongerBridgeable() {
        // swift_ffi has no Lazy of its own (0.69): a `Lazy<T>` is any other
        // generic type, which doesn't cross.
        XCTAssertThrowsError(try peers("""
            @ExportedFunction
            public func expensive(for name: String) -> Lazy<String> { Lazy { name } }
            """))
    }

    func testResultParameterExpands() throws {
        let peers = try peers("""
            @ExportedFunction
            public func describe(_ r: Result<Int, Error>) -> String { "" }
            """)
        XCTAssertTrue(peers.contains(
            "describe(try! Result<Int, any Error>(bridgeValue: IsomerFFI.SwiftFFIBlob.decode(p0, p0_len)))"), peers)
    }

}
