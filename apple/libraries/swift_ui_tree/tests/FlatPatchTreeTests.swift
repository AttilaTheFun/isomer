@testable import IsomerTree
import IsomerSwiftUI
import IsomerWire
import Observation
import SwiftUI
import XCTest

/// The tree head's applier (FlatPatchTree): an op changes the node it names
/// in place and nothing above it, a change of only the drawn transforms and
/// opacity reaches the node's layer alone, and kept nodes keep their objects.
final class FlatPatchTreeTests: XCTestCase {
    /// A shadow borrows the bounds of the surface that casts it. That
    /// radius describes the shadow on drawing hosts. Only an actual
    /// panel should clip the surface before SwiftUI draws the shadow.
    @MainActor
    func testBorrowedShadowRadiusLeavesTheContentsAlone() throws {
        func card(radius: Double, borrowed: Bool) -> Wire_Node {
            node("card") {
                if radius > 0 { $0.radius = radius }
                $0.shadow.color.a = 0.6
                $0.shadow.radius = 3
                $0.shadow.x = 2
                $0.shadow.y = 2
                if borrowed { $0.params.append(kv("radiusOf", "shadow")) }
            }
        }

        func image(_ root: PatchedNode) throws -> Data {
            let view = SwiftUI.HStack(spacing: 8) {
                SwiftUI.Color.red.frame(width: 24, height: 36)
                SwiftUI.Color.red.frame(width: 24, height: 36)
            }
            .modifier(OwnDecorations(node: root.flat, send: { _, _ in }))
            .modifier(TapDecorations(node: root.flat, send: { _, _ in }))
            .frame(width: 96, height: 64)
            .background(SwiftUI.Color.white)
            let renderer = SwiftUI.ImageRenderer(content: view)
            renderer.scale = 2
            let cg = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(cg.width, 192)
            XCTAssertEqual(cg.height, 128)
            return try XCTUnwrap(cg.dataProvider?.data) as Data
        }

        let first = card(radius: 0, borrowed: false)
        let root = try XCTUnwrap(FlatPatchTree.apply(patch: patch([op("n", first)]), to: nil))
        let uncut = try image(root)
        for borrowed in [true, false, true] {
            let next = card(radius: 16, borrowed: borrowed)
            let bytes = try patch([op("n", next, attrsOnly: true)])
            let retained = FlatPatchTree.apply(patch: bytes, to: root)
            XCTAssertTrue(retained === root)
            let same = try image(root) == uncut
            XCTAssertEqual(same, borrowed)
        }
    }

    /// NativeGroupBox supplies its own fill. The guest keeps a rounded
    /// background on that node for drawing hosts. Painting it again on
    /// Apple changes even the antialiased pixels of the system's corners.
    @MainActor
    func testGroupBoxUsesOnlyTheSystemBackground() throws {
        // A transparent child exposes the second fill independently of
        // the GroupBox style or corner radius on the test machine.
        func image(_ value: PatchedNode?) throws -> Data {
            let tile = SwiftUI.Color.clear.frame(width: 48, height: 36)
            let view = SwiftUI.ZStack {
                SwiftUI.Color.white
                if let value {
                    tile.modifier(OwnDecorations(node: value.flat, send: { _, _ in }))
                } else {
                    tile
                }
            }.frame(width: 48, height: 36)
            let renderer = SwiftUI.ImageRenderer(content: view)
            renderer.scale = 2
            let cg = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(cg.width, 96)
            XCTAssertEqual(cg.height, 72)
            return try XCTUnwrap(cg.dataProvider?.data) as Data
        }

        func surface(_ name: String, system: Bool) -> Wire_Node {
            node("card") {
                $0.bg.r = 1
                $0.bg.a = 1
                $0.radius = 8
                $0.params = [kv("radiusOf", "bg"), kv("bgName", name)]
                if system { $0.params.append(kv("native", "groupbox")) }
            }
        }

        let blank = try image(nil)
        let root = try XCTUnwrap(FlatPatchTree.apply(
            patch: patch([op("n", surface("groupBoxBackground", system: true))]), to: nil))
        XCTAssertTrue(try image(root) == blank)
        for name in ["groupBoxInner", "groupBoxInnermost"] {
            let next = surface(name, system: true)
            let kept = FlatPatchTree.apply(patch: try patch([op("n", next, attrsOnly: true)]), to: root)
            XCTAssertTrue(kept === root)
            XCTAssertTrue(try image(root) == blank, name)
        }
        // An app's outer background lives on a separate ordinary box.
        // Even the same paint must remain visible on that box.
        let outer = surface("groupBoxBackground", system: false)
        let kept = FlatPatchTree.apply(patch: try patch([op("n", outer, attrsOnly: true)]), to: root)
        XCTAssertTrue(kept === root)
        XCTAssertTrue(try image(root) != blank)
    }

    @MainActor
    func testGuestDragSpace() {
        let gesture = OuterDecorations.guestDrag(space: "global")
        guard case .global = gesture.coordinateSpace else { return XCTFail("Lost global translation") }
        XCTAssertEqual(gesture.minimumDistance, 6)
        guard case .local = OuterDecorations.guestDrag(space: nil).coordinateSpace else {
            return XCTFail("The default must stay local when the guest omits dragSpace")
        }
    }

    private func node(_ key: String, kind: Wire_Kind = .box, text: String? = nil, children: [Wire_Node] = [],
                      _ configure: (inout Wire_Node) -> Void = { _ in }) -> Wire_Node {
        var node = Wire_Node()
        node.kind = kind
        node.key = key
        if let text { node.v = text }
        node.ch = children
        configure(&node)
        return node
    }

    private func patch(_ ops: [Wire_PatchOp]) throws -> [UInt8] {
        var patch = Wire_Patch()
        patch.ops = ops
        return [UInt8](try patch.serializedData())
    }

    private func op(_ path: String, _ node: Wire_Node, attrsOnly: Bool = false) -> Wire_PatchOp {
        var op = Wire_PatchOp()
        op.path = path
        op.node = node
        op.attrsOnly = attrsOnly
        return op
    }

    /// Row > [card a > [title], card b]; card a moved by its offset and faded.
    private func cards(offset: Double = 0, opacity: Double = 1, title: String = "A") -> Wire_Node {
        node("row", children: [
            node("a", children: [node("title", kind: .text, text: title)]) {
                $0.offsetX = offset
                $0.opacity = opacity
                $0.params = [kv("fx", "o")]
            },
            node("b"),
        ])
    }

    private func kv(_ key: String, _ value: String) -> Wire_KV {
        var kv = Wire_KV()
        kv.key = key
        kv.value = value
        return kv
    }

    /// Whether reading `read` observes a change made by `change`.
    private func observes(_ read: () -> Void, _ change: () throws -> Void) rethrows -> Bool {
        var changed = false
        withObservationTracking(read) { changed = true }
        try change()
        return changed
    }

    func testALayerChangeWritesTheLayerAlone() throws {
        let root = try XCTUnwrap(FlatPatchTree.apply(patch: try patch([op("n", cards())]), to: nil))
        let card = root.children[0]
        let title = card.children[0]
        var attributesSeen = false
        var parentSeen = false
        withObservationTracking({ _ = card.flat; _ = card.children }) { attributesSeen = true }
        withObservationTracking({ _ = root.flat; _ = root.children }) { parentSeen = true }
        let offsetSeen = try observes({ _ = card.layer.offsetX }) {
            let next = FlatPatchTree.apply(patch: try patch([op("n.0", cards(offset: -40, opacity: 0.5).ch[0], attrsOnly: true)]), to: root)
            XCTAssertTrue(next === root)
        }
        XCTAssertEqual(FlatPatchTree.lastStats.layer, 1)
        XCTAssertTrue(offsetSeen)
        XCTAssertFalse(attributesSeen, "the node's body does not run for a move")
        XCTAssertFalse(parentSeen)
        XCTAssertEqual(card.layer.offsetX, -40)
        XCTAssertEqual(card.layer.opacity, 0.5)
        XCTAssertTrue(root.children[0] === card)
        XCTAssertTrue(card.children[0] === title)
    }

    func testAnAttributeChangeReachesItsNodeAlone() throws {
        let root = try XCTUnwrap(FlatPatchTree.apply(patch: try patch([op("n", cards())]), to: nil))
        let card = root.children[0]
        let title = card.children[0]
        var cardSeen = false
        var rowSeen = false
        withObservationTracking({ _ = card.flat; _ = card.children }) { cardSeen = true }
        withObservationTracking({ _ = root.flat; _ = root.children }) { rowSeen = true }
        let titleSeen = try observes({ _ = title.flat }) {
            _ = FlatPatchTree.apply(patch: try patch([op("n.0.0", node("title", kind: .text, text: "B"), attrsOnly: true)]), to: root)
        }
        XCTAssertEqual(FlatPatchTree.lastStats.attributes, 1)
        XCTAssertTrue(titleSeen)
        XCTAssertFalse(cardSeen)
        XCTAssertFalse(rowSeen)
        XCTAssertEqual(title.flat.v, "B")
        XCTAssertTrue(card.children[0] === title)
    }

    func testAnEqualOpChangesNothing() throws {
        let root = try XCTUnwrap(FlatPatchTree.apply(patch: try patch([op("n", cards())]), to: nil))
        let card = root.children[0]
        let seen = try observes({ _ = card.flat; _ = card.layer.offsetX; _ = card.layer.opacity }) {
            _ = FlatPatchTree.apply(patch: try patch([op("n.0", cards().ch[0], attrsOnly: true)]), to: root)
        }
        XCTAssertFalse(seen)
        XCTAssertEqual(FlatPatchTree.lastStats.unchanged, 1)
    }

    func testATransformComingInIsAnAttributeChange() throws {
        // A scale the node did not have (and its app code does not name in
        // `fx`) changes what wraps the view: the node's body runs.
        let root = try XCTUnwrap(FlatPatchTree.apply(patch: try patch([op("n", cards())]), to: nil))
        let card = root.children[0]
        var scaled = cards()
        scaled.ch[0].scale = 0.9
        let seen = try observes({ _ = card.flat }) {
            _ = FlatPatchTree.apply(patch: try patch([op("n.0", scaled.ch[0], attrsOnly: true)]), to: root)
        }
        XCTAssertTrue(seen)
        XCTAssertEqual(FlatPatchTree.lastStats.attributes, 1)
        XCTAssertEqual(card.layer.scale, 0.9)
    }

    func testAReplacedSubtreeKeepsItsNodeWhenItsKeyHolds() throws {
        let root = try XCTUnwrap(FlatPatchTree.apply(patch: try patch([op("n", cards())]), to: nil))
        let card = root.children[0]
        let oldTitle = card.children[0]
        var rowSeen = false
        withObservationTracking({ _ = root.children }) { rowSeen = true }
        _ = FlatPatchTree.apply(patch: try patch([op("n.0", node("a", children: [node("subtitle", kind: .text, text: "x")]))]), to: root)
        XCTAssertTrue(root.children[0] === card)
        XCTAssertFalse(card.children[0] === oldTitle)
        XCTAssertEqual(card.children[0].key, "subtitle")
        XCTAssertFalse(rowSeen, "the row's children are the same objects")
        // Another key in its place: a new object in the parent.
        _ = FlatPatchTree.apply(patch: try patch([op("n.0", node("c"))]), to: root)
        XCTAssertFalse(root.children[0] === card)
        XCTAssertEqual(root.children[0].key, "c")
    }

    func testAReorderKeepsTheKeptChildren() throws {
        let root = try XCTUnwrap(FlatPatchTree.apply(patch: try patch([op("n", cards())]), to: nil))
        let a = root.children[0], b = root.children[1]
        var reorder = Wire_PatchOp()
        reorder.path = "n"
        reorder.order = [1, -1, 0]
        reorder.inserts = [node("new")]
        reorder.reorder = true
        _ = FlatPatchTree.apply(patch: try patch([reorder]), to: root)
        XCTAssertEqual(root.children.map(\.key), ["b", "new", "a"])
        XCTAssertTrue(root.children[0] === b)
        XCTAssertTrue(root.children[2] === a)
        // An empty reorder removes every child.
        var clear = Wire_PatchOp()
        clear.path = "n"
        clear.reorder = true
        _ = FlatPatchTree.apply(patch: try patch([clear]), to: root)
        XCTAssertTrue(root.children.isEmpty)
    }

    @MainActor
    func testShapeWhileResizing() {
        let frame = CGRect(x: 5, y: 10, width: 120, height: 80)
        var shape = NodeShape(kind: nil, radius: 0, exact: "M 0 0 L 1 0 L 1 1 Z", pathFor: "")
        XCTAssertTrue(shape.path(in: frame).isEmpty)
        shape.pathFor = "100.0x80.0"
        XCTAssertEqual(shape.path(in: frame).boundingRect, frame)
        shape.exact = "M 0 0 L 0.5 0 L 0.5 1 Z"
        shape.pathFor = NodeShape.pathSizeKey(frame.size)
        XCTAssertEqual(shape.path(in: frame).boundingRect, CGRect(x: 5, y: 10, width: 60, height: 80))
        shape.pathFor = nil
        XCTAssertFalse(shape.path(in: frame).isEmpty)
        shape.exact = "M 0 0 L 1 0"
        let line = CGRect(x: 0, y: 0, width: 100, height: 0)
        XCTAssertFalse(shape.path(in: line).isEmpty, "a zero-height frame can still contain a stroke")
    }

    func testPaths() {
        var segments: [Int] = []
        XCTAssertTrue(FlatPatchTree.parse("n", into: &segments))
        XCTAssertEqual(segments, [])
        XCTAssertTrue(FlatPatchTree.parse("n.0.12.3", into: &segments))
        XCTAssertEqual(segments, [0, 12, 3])
        XCTAssertFalse(FlatPatchTree.parse("n.x", into: &segments))
        XCTAssertFalse(FlatPatchTree.parse("m.0", into: &segments))
    }
}
