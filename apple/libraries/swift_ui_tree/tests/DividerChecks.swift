import IsomerTree
import IsomerWire
import SwiftUI
import Testing

/// Dividers in a row stand upright as SwiftUI's own do, in modifiers too: the
/// row's picture is the system's. For the Mac (FieldHostTests) and the iPhone
/// (the examples' hosted tests).
@MainActor
func checkDividersInARow() throws {
    // As the encoder sends it: each modifier a box around what it is on, and
    // a divider grows along itself.
    func node(_ kind: Wire_Kind, _ children: [Wire_Node] = [], _ change: (inout Wire_Node) -> Void = { _ in }) -> Wire_Node {
        var node = Wire_Node()
        node.kind = kind
        node.growH = true
        node.ch = children
        change(&node)
        return node
    }
    func layer(_ role: String) -> Wire_Node {
        node(.shape) {
            $0.shape = .rect
            $0.growW = true
            $0.fill.r = 1
            $0.fill.a = 1
            $0.params = [("layer", role), ("layerAlign", "center,center")].map { key, value in
                var pair = Wire_KV()
                pair.key = key
                pair.value = value
                return pair
            }
        }
    }
    let divider = node(.divider)
    let padding = { (node: inout Wire_Node) in node.padding = [8, 8, 8, 8] }
    let row = node(.stack, [
        divider,
        node(.box, [divider], padding),
        node(.box, [divider, layer("overlay")]),
        node(.box, [node(.box, [layer("background"), divider])], padding),
    ]) {
        $0.axis = .horizontal
        $0.spacing = 12
    }
    var op = Wire_PatchOp()
    op.path = ""
    op.node = row
    var patch = Wire_Patch()
    patch.ops = [op]
    let tree = try #require(FlatPatchTree.apply(patch: [UInt8](try patch.serializedData()), to: nil))

    let red = Color(.sRGB, red: 1, green: 0, blue: 0)
    let drawn = picture(of: IsomerTreeView(root: tree, send: { _, _ in }))
    let own = picture(of: HStack(spacing: 12) {
        Divider()
        Divider().padding(8)
        Divider().overlay(red)
        Divider().background(red).padding(8)
    })
    #expect(drawn.size == own.size, "as wide and as tall as the system's")
    #expect(drawn.pixels.count == own.pixels.count && !own.pixels.isEmpty)
    #expect(zip(drawn.pixels, own.pixels).allSatisfy { abs(Int($0) - Int($1)) <= 3 }, "the same picture")
}

/// As wide as it likes to be, 60 points tall.
@MainActor
private func picture(of view: some View) -> (size: CGSize, pixels: [UInt8]) {
    let renderer = ImageRenderer(content: view.frame(height: 60).fixedSize(horizontal: true, vertical: false).background(.white))
    renderer.scale = 2
    guard let image = renderer.cgImage else { return (.zero, []) }
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return (CGSize(width: image.width, height: image.height), pixels)
}
