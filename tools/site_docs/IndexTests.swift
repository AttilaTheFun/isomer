import XCTest

final class IndexTests: XCTestCase {
    typealias Symbol = Graph.Symbol

    func symbol(_ id: String, _ path: [String], _ text: String, target: String? = nil, spi: Bool = false) -> Symbol {
        Symbol(identifier: .init(precise: id), kind: .init(displayName: "Declaration"), pathComponents: path,
               declarationFragments: [.init(spelling: text, preciseIdentifier: target)],
               accessLevel: "public", spi: spi, docComment: nil)
    }

    func testNestedMembersKeepTheirOwner() throws {
        let graph = Graph(module: .init(name: "UI"), symbols: [
            symbol("text", ["Text"], "struct Text"),
            symbol("case", ["Text", "Case"], "enum Case"),
            symbol("mode", ["Text", "TruncationMode"], "enum TruncationMode"),
            symbol("style", ["Text", "LineStyle"], "struct LineStyle"),
            symbol("lower", ["Text", "Case", "lowercase"], "case lowercase"),
            symbol("tail", ["Text", "TruncationMode", "tail"], "case tail"),
            symbol("first", ["Text", "init()"], "init()"),
            symbol("second", ["Text", "LineStyle", "init()"], "init()"),
        ], relationships: [
            .init(source: "case", target: "text", kind: "memberOf"),
            .init(source: "mode", target: "text", kind: "memberOf"),
            .init(source: "style", target: "text", kind: "memberOf"),
            .init(source: "lower", target: "case", kind: "memberOf"),
            .init(source: "tail", target: "mode", kind: "memberOf"),
            .init(source: "first", target: "text", kind: "memberOf"),
            .init(source: "second", target: "style", kind: "memberOf"),
        ])
        let pages = Index(name: "UI", exports: [], support: []).build([graph])
        let sections = try XCTUnwrap(pages.first).sections
        XCTAssertEqual(sections.map(\.name), ["", "Case", "LineStyle", "TruncationMode"])
        XCTAssertEqual(sections[0].members.count, 4)
        XCTAssertEqual(sections[1].members.first?.name, "Case.lowercase")
        XCTAssertEqual(sections[2].members.first?.name, "LineStyle.init()")
        XCTAssertEqual(sections[3].members.first?.name, "TruncationMode.tail")
    }

    func testPropertiesAcrossUnlistedSupportBases() throws {
        func property(_ id: String, _ path: [String], _ text: String) -> Symbol {
            Symbol(identifier: .init(precise: id), kind: .init(displayName: "Instance Property"),
                   pathComponents: path, declarationFragments: [.init(spelling: text, preciseIdentifier: nil)],
                   accessLevel: "public", spi: nil, docComment: nil)
        }
        let api = Graph(module: .init(name: "Library"), symbols: [
            symbol("leafAlias", ["Leaf"], "Leaf", target: "leaf"),
            symbol("nodeAlias", ["Node"], "Node", target: "node"),
        ], relationships: [])
        let core = Graph(module: .init(name: "Core"), symbols: [
            symbol("leaf", ["Leaf"], "class Leaf"),
            symbol("base", ["Base"], "class Base"),
            symbol("other", ["Other"], "class Other"),
            symbol("node", ["Node"], "class Node"),
            property("leafColor", ["Leaf", "color"], "override var color: Int"),
            property("color", ["Base", "color"], "var color: Int"),
            property("power", ["Base", "power"], "override var power: Float"),
            property("otherPower", ["Other", "power"], "var power: Float"),
            property("version", ["Other", "version"], "let version: Int"),
            property("position", ["Node", "position"], "var position: Float"),
            symbol("init", ["Base", "init(_:)"], "init(_ n: Int)"),
            symbol("nested", ["Base", "Nested"], "struct Nested"),
            property("hidden", ["Base", "Nested", "hidden"], "var hidden: Bool"),
        ], relationships: [
            .init(source: "leaf", target: "base", kind: "inheritsFrom"),
            .init(source: "base", target: "other", kind: "inheritsFrom"),
            .init(source: "other", target: "node", kind: "inheritsFrom"),
            .init(source: "leafColor", target: "leaf", kind: "memberOf"),
            .init(source: "color", target: "base", kind: "memberOf"),
            .init(source: "power", target: "base", kind: "memberOf"),
            .init(source: "otherPower", target: "other", kind: "memberOf"),
            .init(source: "version", target: "other", kind: "memberOf"),
            .init(source: "position", target: "node", kind: "memberOf"),
            .init(source: "init", target: "base", kind: "memberOf"),
            .init(source: "nested", target: "base", kind: "memberOf"),
            .init(source: "hidden", target: "nested", kind: "memberOf"),
        ])
        let index = Index(name: "Library", exports: [], support: ["Core"])
        let pages = index.build([api, core])
        XCTAssertEqual(pages.map(\.name), ["Leaf", "Node"])
        let leaf = try XCTUnwrap(pages.first)
        XCTAssertEqual(leaf.parent, "Base")
        XCTAssertEqual(leaf.members.map(\.signature),
                       ["override var color: Int", "override var power: Float", "let version: Int"])
        XCTAssertEqual(leaf.members.map(\.inheritedFrom), [nil, "Base", "Other"])
        XCTAssertEqual(pages.last?.members.map(\.name), ["position"])
        let reexport = Index(name: "Library", exports: ["Core"], support: [])
        XCTAssertEqual(reexport.build([core, api]).first { $0.name == "Leaf" }?.members.map(\.name), ["color"])
    }

    func testPublicSurface() throws {
        let api = Graph(module: .init(name: "Library"), symbols: [
            symbol("alias", ["Box"], "Box", target: "box"),
            symbol("internal", ["_Implementation"], "class _Implementation"),
            symbol("testing", ["Testing"], "class Testing", spi: true),
        ], relationships: [])
        let core = Graph(module: .init(name: "Core"), symbols: [
            symbol("box", ["Box"], "class Box"),
            symbol("base", ["Base"], "class Base"),
            symbol("a", ["Box", "put(_:)"], "func put(_ text: String)"),
            symbol("b", ["Box", "put(_:)"], "func put(_ number: Int)"),
            symbol("c", ["Box", "_read()"], "func _read()"),
            symbol("d::SYNTHESIZED::", ["Box", "copy()"], "func copy()"),
        ], relationships: [
            .init(source: "box", target: "base", kind: "inheritsFrom"),
            .init(source: "a", target: "box", kind: "memberOf"),
            .init(source: "b", target: "box", kind: "memberOf"),
            .init(source: "c", target: "box", kind: "memberOf"),
            .init(source: "d::SYNTHESIZED::", target: "box", kind: "memberOf"),
        ])
        let adapter = Graph(module: .init(name: "Adapter"), symbols: [
            symbol("init", ["Box", "init(frame:)"], "init(frame: Frame)"),
            symbol("other", ["Box", "hidden()"], "func hidden()"),
        ], relationships: [
            .init(source: "init", target: "box", kind: "memberOf"),
            .init(source: "other", target: "unrelated", kind: "memberOf"),
        ])
        let index = Index(name: "Library", exports: [], support: ["Core"])
        let result = index.build([adapter, core, api])
        XCTAssertEqual(result.map(\.name), ["Box"])
        let box = try XCTUnwrap(result.first)
        XCTAssertEqual(box.definition.signature, "class Box")
        XCTAssertEqual(box.parent, "Base")
        XCTAssertEqual(box.members.map(\.module), ["Adapter", "Library", "Library"])
        XCTAssertEqual(box.members.map(\.baseName), ["init", "put", "put"])
        let facade = Index(name: "Library", exports: ["Core"], support: [])
        XCTAssertEqual(facade.build([core, api]).map(\.name), ["Base", "Box"])
        let extensions = Index(name: "Adapter", exports: [], support: [])
        XCTAssertEqual(extensions.build([adapter]).first?.definition.signature, "extension Box")
    }
}
