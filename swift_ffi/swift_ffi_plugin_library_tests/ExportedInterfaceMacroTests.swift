import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import SwiftSyntaxMacrosTestSupport
import XCTest

final class ExportedInterfaceMacroTests: XCTestCase {
    private let macros: [String: any Macro.Type] = [
        "ExportedInterface": ExportedInterfaceMacro.self
    ]

    func testBridgeableProtocolExpands() throws {
        let source = Parser.parse(source: """
            @ExportedInterface
            public protocol Counter {
                func increment(by amount: Int) -> Int
                func label() -> String
            }
            """)
        let proto = try XCTUnwrap(source.statements.first?.item.as(ProtocolDeclSyntax.self))
        let attribute = try XCTUnwrap(proto.attributes.compactMap { $0.as(AttributeSyntax.self) }
            .first { $0.attributeName.trimmedDescription == "ExportedInterface" })
        let peers = try ExportedInterfaceMacro.expansion(
            of: attribute, providingPeersOf: proto, in: BasicMacroExpansionContext())
            .map(\.description).joined(separator: "\n")
        // A box for Swift-owned instances, a proxy for foreign ones, and the
        // entry points that call, release and register them.
        XCTAssertTrue(peers.contains("public final class SwiftFFIBox_Counter"), peers)
        XCTAssertTrue(peers.contains("final class SwiftFFIForeign_Counter: Counter"), peers)
        XCTAssertTrue(peers.contains("@c(swift_ffi_Counter_invoke)"), peers)
        XCTAssertTrue(peers.contains("@c(swift_ffi_Counter_release)"), peers)
        XCTAssertTrue(peers.contains("@c(swift_ffi_register_Counter)"), peers)
    }

    private func interfacePeers(_ text: String) throws -> String {
        let source = Parser.parse(source: text)
        let proto = try XCTUnwrap(source.statements.first?.item.as(ProtocolDeclSyntax.self))
        let attribute = try XCTUnwrap(proto.attributes.compactMap { $0.as(AttributeSyntax.self) }
            .first { $0.attributeName.trimmedDescription == "ExportedInterface" })
        return try ExportedInterfaceMacro.expansion(
            of: attribute, providingPeersOf: proto, in: BasicMacroExpansionContext())
            .map(\.description).joined(separator: "\n")
    }

    /// A closure parameter crosses both ways: a consumer's into a Swift-owned
    /// instance as a FOREIGN dispatcher, Swift's into a consumer's
    /// implementation as a +1 closure handle.
    func testClosureParameterExpandsBothWays() throws {
        let peers = try interfacePeers("""
            @ExportedInterface
            public protocol Ticker {
                func subscribe(every interval: Int, _ onTick: @escaping (Int) throws -> String)
            }
            """)
        // Swift-owned: the consumer's closure, wrapped as the typed closure.
        XCTAssertTrue(peers.contains("let dispatcher1 = try IsomerFFI.swiftFFIForeignDispatcher(arguments[1])"), peers)
        XCTAssertTrue(peers.contains("let closure1: (Int) throws -> String = { a0 in"), peers)
        XCTAssertTrue(peers.contains("value.subscribe(every: a0, closure1)"), peers)
        // Consumer-implemented: Swift's closure, as a handle the consumer owns.
        XCTAssertTrue(peers.contains("func subscribe(every arg0: Int, _ arg1: @escaping (Int) throws -> String)"), peers)
        XCTAssertTrue(peers.contains("let closureHandle1 = IsomerFFI.SwiftFFIClosureHandle { argumentBytes in"), peers)
        XCTAssertTrue(peers.contains("let result = try arg1(a0)"), peers)
        XCTAssertTrue(peers.contains("args += IsomerFFI.SwiftFFIBlob.encode(closureHandle1.retainedValue())"), peers)
    }

    func testNonEscapingClosureParameterDiagnoses() {
        XCTAssertThrowsError(try interfacePeers("""
            @ExportedInterface
            public protocol Ticker {
                func subscribe(_ onTick: (Int) -> Void)
            }
            """)) { error in
            XCTAssertTrue("\(error)".contains("must be @escaping"), "\(error)")
        }
    }

    func testClosureReturnFromMethodDiagnoses() {
        XCTAssertThrowsError(try interfacePeers("""
            @ExportedInterface
            public protocol Factory {
                func make() -> () -> Int
            }
            """)) { error in
            XCTAssertTrue("\(error)".contains("may not return closures"), "\(error)")
        }
    }

    func testAsyncMethodWithClosureDiagnoses() {
        XCTAssertThrowsError(try interfacePeers("""
            @ExportedInterface
            public protocol Ticker {
                func subscribe(_ onTick: @escaping (Int) -> Void) async
            }
            """))
    }

    /// The dependency factory answers both injected shapes: the proxy, and a
    /// factory closure of it.
    func testRegisterOffersInstanceAndFactory() throws {
        let peers = try interfacePeers("""
            @ExportedInterface
            public protocol Counter {
                func increment() -> Int
            }
            """)
        XCTAssertTrue(peers.contains("instance: { dispatcher in"), peers)
        XCTAssertTrue(peers.contains("let make: () -> any Counter = { proxy }"), peers)
        XCTAssertFalse(peers.contains("Lazy"), peers)
    }

    /// A Swift-owned instance's invoke entry checks (debug builds) that no
    /// async call it was handed to still runs; a main-actor protocol's calls
    /// are serialised on the main actor, so its entry doesn't.
    func testInvokeChecksNoAsyncCallHoldsTheInstance() throws {
        func peers(_ text: String) throws -> String {
            let source = Parser.parse(source: text)
            let proto = try XCTUnwrap(source.statements.first?.item.as(ProtocolDeclSyntax.self))
            let attribute = try XCTUnwrap(proto.attributes.compactMap { $0.as(AttributeSyntax.self) }
                .first { $0.attributeName.trimmedDescription == "ExportedInterface" })
            return try ExportedInterfaceMacro.expansion(
                of: attribute, providingPeersOf: proto, in: BasicMacroExpansionContext())
                .map(\.description).joined(separator: "\n")
        }
        let plain = try peers("""
            @ExportedInterface
            public protocol Counter {
                func increment(by amount: Int) -> Int
            }
            """)
        XCTAssertTrue(plain.contains("IsomerFFI.swiftFFICheckNotInFlight(value, \"Counter.increment\")"), plain)
        let isolated = try peers("""
            @ExportedInterface
            @MainActor
            public protocol Screen {
                func title() -> String
            }
            """)
        XCTAssertFalse(isolated.contains("swiftFFICheckNotInFlight"), isolated)
    }

    func testNonProtocolDiagnoses() {
        assertMacroExpansion(
            """
            @ExportedInterface
            public struct NotAProtocol {}
            """,
            expandedSource: """
                public struct NotAProtocol {}
                """,
            diagnostics: [
                DiagnosticSpec(
                    message: "@ExportedInterface can only be applied to a protocol.",
                    line: 1,
                    column: 1
                )
            ],
            macros: macros
        )
    }

    /// An SPI protocol's public peers are declared with its SPI too (a public
    /// declaration cannot name an SPI protocol).
    func testSPIProtocolPeersCarryTheSPI() throws {
        let source = Parser.parse(source: """
            @_spi(Isomer) @ExportedInterface
            public protocol Counter {
                func increment(by amount: Int) -> Int
            }
            """)
        let proto = try XCTUnwrap(source.statements.first?.item.as(ProtocolDeclSyntax.self))
        let attribute = try XCTUnwrap(proto.attributes.compactMap { $0.as(AttributeSyntax.self) }
            .first { $0.attributeName.trimmedDescription == "ExportedInterface" })
        let peers = try ExportedInterfaceMacro.expansion(
            of: attribute, providingPeersOf: proto, in: BasicMacroExpansionContext())
            .map(\.description).joined(separator: "\n")
        XCTAssertTrue(peers.contains("@_spi(Isomer) public final class SwiftFFIBox_Counter"), peers)
        XCTAssertTrue(peers.contains("@_spi(Isomer) public func swiftFFIRelease_Counter"), peers)
        XCTAssertFalse(peers.contains("@_spi(Isomer) final class"), peers)
        XCTAssertFalse(peers.contains("@_spi(Isomer)     public"), peers)
    }

    /// A `@MainActor` protocol's foreign proxy is made anywhere and its
    /// Swift-owned instances are called on the main actor.
    func testMainActorProtocol() throws {
        let source = Parser.parse(source: """
            @MainActor @ExportedInterface
            public protocol Counter {
                func increment(by amount: Int) -> Int
                func reset() async throws
            }
            """)
        let proto = try XCTUnwrap(source.statements.first?.item.as(ProtocolDeclSyntax.self))
        let attribute = try XCTUnwrap(proto.attributes.compactMap { $0.as(AttributeSyntax.self) }
            .first { $0.attributeName.trimmedDescription == "ExportedInterface" })
        let peers = try ExportedInterfaceMacro.expansion(
            of: attribute, providingPeersOf: proto, in: BasicMacroExpansionContext())
            .map(\.description).joined(separator: "\n")
        XCTAssertTrue(peers.contains("nonisolated final class SwiftFFIForeign_Counter"), peers)
        XCTAssertTrue(peers.contains("private func swiftFFIInvokeIsolated_Counter("), peers)
        XCTAssertTrue(peers.contains("MainActor.assumeIsolated {"), peers)
        XCTAssertTrue(peers.contains("Task { @MainActor in"), peers)
    }

    /// An async method's value is decoded where the host's answer arrives
    /// (a decode closure handed to the wait); a void one only waits.
    func testAsyncValuesAreDecodedWhereTheAnswerArrives() throws {
        let source = Parser.parse(source: """
            @ExportedInterface
            public protocol Tiles {
                func tile(at index: Int) async throws -> String
                func flush() async
            }
            """)
        let proto = try XCTUnwrap(source.statements.first?.item.as(ProtocolDeclSyntax.self))
        let attribute = try XCTUnwrap(proto.attributes.compactMap { $0.as(AttributeSyntax.self) }
            .first { $0.attributeName.trimmedDescription == "ExportedInterface" })
        let peers = try ExportedInterfaceMacro.expansion(
            of: attribute, providingPeersOf: proto, in: BasicMacroExpansionContext())
            .map(\.description).joined(separator: "\n")
        XCTAssertTrue(peers.contains("return try await IsomerFFI.SwiftFFIAsyncCalls.wait(callId, immediate: immediate) { resultBytes in"), peers)
        XCTAssertTrue(peers.contains("_ = try! await IsomerFFI.SwiftFFIAsyncCalls.wait(callId, immediate: immediate)"), peers)
    }

    /// A `package` protocol's peers are `package` (a public declaration
    /// cannot name a package protocol).
    func testPackageProtocolPeersArePackage() throws {
        let source = Parser.parse(source: """
            @ExportedInterface
            package protocol Counter {
                func increment(by amount: Int) -> Int
            }
            """)
        let proto = try XCTUnwrap(source.statements.first?.item.as(ProtocolDeclSyntax.self))
        let attribute = try XCTUnwrap(proto.attributes.compactMap { $0.as(AttributeSyntax.self) }
            .first { $0.attributeName.trimmedDescription == "ExportedInterface" })
        let peers = try ExportedInterfaceMacro.expansion(
            of: attribute, providingPeersOf: proto, in: BasicMacroExpansionContext())
            .map(\.description).joined(separator: "\n")
        XCTAssertTrue(peers.contains("package final class SwiftFFIBox_Counter"), peers)
        XCTAssertTrue(peers.contains("package func swiftFFIRelease_Counter"), peers)
        XCTAssertFalse(peers.contains("public final class SwiftFFIBox_Counter"), peers)
    }
}
