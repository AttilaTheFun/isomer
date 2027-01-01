// The SF Symbols a host draws from outlines (shared/symbol_outlines).
import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI
import IsomerSymbolOutlines

@MainActor
func checkSymbolOutlines() {
    checkSymbolTable()
    checkSymbolRaster()
    checkOutlinedPage()
}

/// Every drawing is read whole and stays on its square.
@MainActor
private func checkSymbolTable() {
    let names = SymbolOutlines.names
    expect(names.count > 400, "the whole table: \(names.count)")
    for name in names {
        guard let outline = SymbolOutlines.named(name) else { expect(false, "no outline: \(name)"); continue }
        let points = (outline.lines + outline.cut).flatMap(\.points)
        expect(!outline.lines.isEmpty && outline.lines.allSatisfy { !$0.points.isEmpty }, "drawn: \(name)")
        expect(points.allSatisfy { (0 ... 24).contains($0.x) && (0 ... 24).contains($0.y) }, "on the square: \(name)")
        expect(outline.raster(side: 24, bold: false, color: HostColor(red: 0, green: 0, blue: 0, opacity: 1))
            .contains { $0 > 128 }, "ink: \(name)")
    }
    // A `.fill` the table lacks is the open drawing; an unknown name none.
    let open = names.first { !$0.hasSuffix(".fill") && !names.contains($0 + ".fill") }!
    expect(SymbolOutlines.named(open + ".fill")?.lines == SymbolOutlines.named(open)?.lines, "\(open).fill")
    expect(SymbolOutlines.named("no.such.symbol") == nil, "no outline for an unknown name")
}

/// The commands of a path, against points worked out by hand; colours.
@MainActor
private func checkSymbolRaster() {
    func ends(_ path: String) -> [[Double]] {
        SVGPath.lines(path[...]).map { [$0.points.first!.x, $0.points.first!.y, $0.points.last!.x, $0.points.last!.y] }
    }
    func near(_ got: [[Double]], _ want: [[Double]], _ what: String) {
        let same = got.count == want.count && zip(got, want).allSatisfy { zip($0, $1).allSatisfy { abs($0 - $1) < 0.001 } }
        expect(same, "\(what): \(got)")
    }
    near(ends("M2 3h4v5H1V2"), [[2, 3, 1, 2]], "horizontal and vertical")
    near(ends("m2 3 4 1l-1-1"), [[2, 3, 5, 3]], "a move's further points are lines")
    near(ends("M2 2 4 4zm5 5l1 1"), [[2, 2, 4, 4], [7, 7, 8, 8]], "a move after a close starts from its beginning")
    near(ends("M1 1a2 2 0 0 14 0"), [[1, 1, 5, 1]], "flags without spaces")
    near(ends("M1 1c0 1 1 2 2 2s2 1 2 2"), [[1, 1, 5, 5]], "smooth curves")
    near(ends("M1 1q1 0 1 1t1 1"), [[1, 1, 3, 3]], "quadratic curves")
    let half = SVGPath.lines("M4 12a8 8 0 0 1 16 0")[0].points
    expect(abs(half.map(\.y).min()! - 4) < 0.01, "a half circle over the middle: \(half.map(\.y).min()!)")

    // A square filled in half-clear red, with a line cut out of it.
    typealias Line = SymbolOutline.Line
    func line(_ points: [(Double, Double)], closed: Bool) -> Line {
        Line(points: points.map { .init(x: $0.0, y: $0.1) }, closed: closed)
    }
    let cut = SymbolOutline(lines: [line([(4, 4), (20, 4), (20, 20), (4, 20)], closed: true)], filled: true,
                            cut: [line([(4, 12), (20, 12)], closed: false)])
    let rgba = cut.raster(side: 48, bold: false, color: HostColor(red: 1, green: 0, blue: 0, opacity: 0.5))
    func pixel(_ x: Int, _ y: Int) -> [UInt8] { Array(rgba[(y * 48 + x) * 4 ..< (y * 48 + x) * 4 + 4]) }
    expect(pixel(24, 14) == [128, 0, 0, 128], "filled, premultiplied: \(pixel(24, 14))")
    expect(pixel(24, 24) == [0, 0, 0, 0], "cut out: \(pixel(24, 24))")
    expect(pixel(2, 2) == [0, 0, 0, 0], "nothing outside: \(pixel(2, 2))")
}

/// Which symbols of a page go to the host, and how big.
@MainActor
private func checkOutlinedPage() {
    final class Drawing: TreeRenderer {
        let semanticNavigation = false
        @MainActor func render(tree: RenderNode) { Runtime.shared.drawTree(root: tree) }
    }
    final class Host: HostBridge, ControlRasterDrawing, SymbolOutlining {
        var outlines: [String: CGRect] = [:], bold: Set<String> = [], colors: [String: HostColor] = [:]
        var words: [String] = []
        func symbolOutline(_ name: String) -> SymbolOutline? { SymbolOutlines.named(name) }
        func drawSymbolOutline(_ name: String, in rect: CGRect, bold: Bool, color: HostColor) -> Bool {
            guard symbolOutline(name) != nil else { return false }
            outlines[name] = rect
            colors[name] = color
            if bold { self.bold.insert(name) }
            return true
        }
        func drawSymbol(_ name: String, in rect: CGRect, fontSize: Double, color: HostColor, opacity: Double) -> Bool { false }
        func drawCapsules(in rect: CGRect, layers: [CapsuleLayer], opacity: Double) -> Bool { false }
        func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize {
            CGSize(width: fontSize / 2 * Double(text.count), height: fontSize + 5)
        }
        func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, color: HostColor) { words.append(text) }
        func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus { .failed }
        func syncHostViews(_ viewsJSON: String) {}
        func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double) {}
        func endTextInput() {}
        func scheduleRender() {}
        func log(_ message: String) {}
    }
    func show(_ view: some View) -> Host {
        let root = Runtime(), host = Host()
        Runtime.run(in: root) {
            Renderer.bind(Drawing())
            root.installRootView { view }
            root.start(host: host, width: 390, height: 600)
        }
        return host
    }
    let page = show(VStack {
        Image(systemName: "play.fill").font(.system(size: 20))
        Image(systemName: "doc.text").font(.system(size: 20, weight: .bold)).foregroundColor(Color(red: 1, green: 0, blue: 0))
        Image(systemName: "tag").font(.system(size: 20)).imageScale(.large)
        Image(systemName: "magnifyingglass")
        Image(systemName: "no.such.symbol")
    })
    expect(page.outlines["play.fill"]?.size == CGSize(width: 23, height: 23), "1.15 times the font: \(page.outlines)")
    expect(page.outlines["tag"]?.size == CGSize(width: 30, height: 30), "a large one: \(page.outlines)")
    expect(page.bold == ["doc.text"], "bold: \(page.bold)")
    expect(page.colors["doc.text"]?.red == 1 && page.colors["doc.text"]?.green == 0, "in its colour")
    expect(page.outlines["magnifyingglass"] == nil, "the core draws its own")
    expect(page.words == ["\u{FFFD}"], "a stand-in for the unknown one alone: \(page.words)")

    // A tab bar's and a toolbar's symbols, which were words or nothing.
    let bars = show(TabView {
        Tab("Files", systemImage: "folder.fill") {
            NavigationStack {
                Text("Page").navigationTitle("Page")
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) { Button("Undo", systemImage: "arrow.uturn.backward") {} }
                    }
            }
        }
        Tab("Tags", systemImage: "tag") { Text("Tags") }
    })
    expect(bars.outlines["folder.fill"] != nil && bars.outlines["tag"] != nil, "the tabs': \(bars.outlines.keys.sorted())")
    expect(bars.outlines["arrow.uturn.backward"] != nil, "the toolbar's: \(bars.outlines.keys.sorted())")
    expect(!bars.words.contains("Undo"), "and not its words: \(bars.words)")
}
