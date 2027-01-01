// A divider lies across the stack it is in: as wide as a column, upright and
// as tall as the row in a row, its modifiers around it or not.
import Combine
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

private final class Lines: ObservableObject {
    @Published var shown = false
    @Published var row = true
}

/// An app's own view: words, then a line in their place.
private struct OwnLine: View {
    @ObservedObject var lines: Lines
    var body: some View {
        if lines.shown { Divider().padding(.vertical, 8) } else { Text("-").padding(.vertical, 8) }
    }
}

@MainActor
func checkDividers(_ mock: MockRenderer) {
    let runtime = Runtime.shared, host = StubHost(), lines = Lines()
    var drawn: [String] = []
    host.onRect = { rect, _ in
        if rect.width == 1 || rect.height == 1 { drawn.append("\(Int(rect.width))x\(Int(rect.height))") }
    }
    func show(_ view: some View) -> [String] {
        runtime.installRootView { view }
        runtime.start(host: host, width: 300, height: 200)
        return directions()
    }
    /// Each line, as the hosts are told: which way it grows.
    func directions() -> [String] {
        runtime.renderFrame()
        return flatNodes(HostFrame(mock.lastTree!).root) { $0.kind == .divider }.map { ($0.growW ? "across" : "") + ($0.growH ? "down" : "") }
    }
    func draw() -> [String] {
        drawn = []
        runtime.drawTree(root: mock.lastTree!)
        return drawn
    }

    expect(show(VStack(spacing: 0) {
        Text("A")
        Divider()
        Divider().padding(.leading, 24)
    }) == ["across", "across"], "in a column")
    expect(draw() == ["300x1", "276x1"], "as wide as it: \(drawn)")

    expect(show(HStack(spacing: 0) {
        Text("A")
        Divider()
        Divider().padding(.vertical, 8)
        VStack(spacing: 0) { Divider() }.frame(width: 40)
    }.frame(height: 60)) == ["down", "down", "across"], "in a row, and in a column in it")
    expect(draw() == ["1x60", "1x44", "40x1"], "as tall as it: \(drawn)")

    // Coloured by a layer behind it or over it, or by both.
    expect(show(HStack(spacing: 0) {
        Divider().background(Color.red)
        Divider().overlay(Color.red)
        Divider().overlay(.red.opacity(0.5), in: Capsule())
        Divider().overlay(.red)
        Divider().background(Color.red).overlay { Color.blue }.padding(.vertical, 8)
        Divider().frame(height: 20)
        Divider().frame(width: 1)
    }.frame(height: 60)) == ["down", "down", "down", "down", "down", "down", "down"], "with its modifiers")
    expect(draw().filter { !$0.hasPrefix("1x") }.isEmpty && Set(drawn) == ["1x60", "1x44", "1x20"], "all upright: \(drawn)")
    // The lazy stacks, in a scroll or not.
    expect(show(LazyHStack(spacing: 0) { Text("A"); Divider() }.frame(height: 60)) == ["down"], "in a lazy row")
    expect(show(ScrollView(.horizontal) { LazyHStack { Text("A"); Divider() } }.frame(height: 60)) == ["down"], "in one that scrolls")
    expect(show(ScrollView { LazyVStack { Text("A"); Divider() } }) == ["across"], "in a lazy column")
    expect(show(ZStack { Text("A"); Divider() }) == ["across"] && show(Divider()) == ["across"], "in no stack of a direction")

    // A row is as tall as it may be with a line in it, and as its other
    // views where nothing bounds it.
    _ = show(HStack { Text("A"); Divider() })
    expect(draw() == ["1x200"], "fills the height: \(drawn)")
    _ = show(HStack { Color.red.frame(width: 20, height: 30); Divider() }.fixedSize())
    expect(draw() == ["1x30"], "at its own size: \(drawn)")

    // A view that becomes a line by itself, and a row that becomes a column.
    expect(show(HStack { Text("A"); OwnLine(lines: lines) }.frame(height: 60)) == [], "no line yet")
    lines.shown = true
    expect(directions() == ["down"] && draw() == ["1x44"], "a line that came later: \(drawn)")
    struct Turning: View {
        @ObservedObject var lines: Lines
        var body: some View {
            (lines.row ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout())) { Text("A"); Divider() }
        }
    }
    expect(show(Turning(lines: lines)) == ["down"], "an AnyLayout's row")
    lines.row = false
    expect(directions() == ["across"], "turned to a column")
}
