import IsomerTree
import IsomerWire
import SwiftUI
import Testing

/// A joined text in the tree has its parts' sizes, and a part with no font of
/// its own the platform's body: 13 points on the Mac, 17 on the iPhone. For
/// the Mac (FieldHostTests) and the iPhone (the examples' hosted tests).
@MainActor
func checkJoinedTextSizes() throws {
    #if os(macOS)
    let body: CGFloat = 13
    #else
    let body: CGFloat = 17
    #endif
    // As the encoder sends it (the renderer tests' checkFillsAndJoinedFonts).
    var node = Wire_Node()
    node.kind = .text
    node.v = "72 km/h on average"
    node.size = 36
    node.weight = 300
    node.params = [("runs", "2:;5:bw700z17;11:w400z17"), ("runStyles", ";;body")].map { key, value in
        var pair = Wire_KV()
        pair.key = key
        pair.value = value
        return pair
    }
    var op = Wire_PatchOp()
    op.path = ""
    op.node = node
    var patch = Wire_Patch()
    patch.ops = [op]
    let tree = try #require(FlatPatchTree.apply(patch: [UInt8](try patch.serializedData()), to: nil))

    func width(_ view: some View) -> CGFloat {
        var width: CGFloat = 0
        ImageRenderer(content: view.fixedSize()).render { size, _ in width = size.width }
        return width
    }
    func expected(_ last: CGFloat) -> CGFloat {
        width(Text("72").font(.system(size: 36, weight: .light)) + Text(" km/h").font(.system(size: 17, weight: .bold))
            + Text(" on average").font(.system(size: last)))
    }
    let drawn = width(IsomerTreeView(root: tree, send: { _, _ in }))
    #expect(abs(drawn - expected(body)) < 1, "\(drawn) wide; \(expected(13)) with a body of 13, \(expected(17)) with one of 17")
    #expect(abs(expected(13) - expected(17)) > 5, "the two are told apart")
}
