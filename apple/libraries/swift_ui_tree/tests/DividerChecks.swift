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

    // Such a row under a text that wraps, in the boxes of a page's modifiers,
    // greedy for it: the page in them is as wide as the system's, however many
    // they are. (A divider is a third of a point on the iPhone, and the row a
    // hair wider than offered: a box that offered its page what it took itself
    // made it a pixel wider each time.)
    let words = "A line across the stack it is in: between rows, as wide as the column; between the views of a row, as tall as the row."
    let text = { (words: String) in
        node(.text) {
            $0.growH = false
            $0.v = words
            $0.size = 17
            $0.weight = 400
        }
    }
    let fills = { (node: inout Wire_Node) in node.growW = true }
    var page = node(.box, [node(.stack, [
        text(words),
        node(.stack, [divider, node(.box, [divider], padding), node(.box, [text("Beside it")], fills)]) {
            $0.growW = true
            $0.axis = .horizontal
            $0.spacing = 0
            $0.height = 60
        },
    ]) {
        $0.growW = true
        $0.axis = .vertical
        $0.spacing = 8
    }]) {
        $0.growW = true
        $0.bg.r = 1
        $0.bg.a = 1
    }
    for _ in 0..<6 { page = node(.box, [page], fills) }
    op.node = page
    patch.ops = [op]
    let boxed = try #require(FlatPatchTree.apply(patch: [UInt8](try patch.serializedData()), to: nil))
    let pageWidth = redWidth(of: IsomerTreeView(root: boxed, send: { _, _ in }))
    let ownWidth = redWidth(of: VStack(spacing: 8) {
        Text(words).font(.system(size: 17))
        HStack(spacing: 0) {
            Divider()
            Divider().padding(8)
            Text("Beside it").font(.system(size: 17)).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 60)
    }
    .background(red))
    #expect(pageWidth == ownWidth && ownWidth > 1000, "\(pageWidth) pixels wide, the system's \(ownWidth)")
}

/// How wide the red is on the middle line of the view's picture, offered an
/// iPhone's width less its margins, in a page with room for more.
@MainActor
private func redWidth(of view: some View) -> Int {
    let renderer = ImageRenderer(content: view.frame(width: 362, height: 400).padding(20).background(.white))
    renderer.scale = 3
    guard let image = renderer.cgImage else { return 0 }
    var line = [UInt8](repeating: 0, count: image.width * 4)
    let context = CGContext(data: &line, width: image.width, height: 1, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    context?.draw(image, in: CGRect(x: 0, y: -image.height / 2, width: image.width, height: image.height))
    let red = stride(from: 0, to: line.count, by: 4).filter { line[$0] > 200 && line[$0 + 1] < 80 }
    return red.isEmpty ? 0 : (red[red.count - 1] - red[0]) / 4 + 1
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
