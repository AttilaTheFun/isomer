// Disclosure groups and outlines in a List or a Form: the group's own row, then
// its content's, each a row of the list a level further in.
import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI
import Combine

private struct Leaf: Identifiable {
    let id: String
    var under: [Leaf]?
}

/// What the lists here write: observed, as an app's model is, so a change is
/// seen by the frame after it.
@MainActor
private final class Chosen: ObservableObject {
    @Published var row: String?
    @Published var open = true
}

@MainActor
func checkOutlineRows(_ mock: MockRenderer) {
    /// A row the list sees through the app's own view, open by its own state.
    struct Folder: View {
        let name: String
        @State private var open = false
        var body: some View {
            DisclosureGroup(isExpanded: $open) { Text("in \(name)") } label: { Text(name) }
        }
    }
    /// Each a view of its own: nothing the one before had open stays so.
    var round = 0
    func show(_ view: some View) -> HostFrame {
        round += 1
        Runtime.shared.installRootView { view.id("outline \(round)") }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        return HostFrame(mock.lastTree!)
    }
    /// The frames a change asked for, no more: a change that asks for none
    /// (or builds the row alone) shows here.
    func settled() -> HostFrame {
        var n = 0
        while Runtime.shared.wantsFrame && n < 40 { Runtime.shared.renderFrame(); n += 1 }
        return HostFrame(mock.lastTree!)
    }
    func cells(_ frame: HostFrame, _ role: String = "cell") -> [IsoFlat_Node] { flatNodes(frame.root) { param($0, role) == "row" } }
    func words(_ node: IsoFlat_Node) -> String {
        flatNodes(node) { $0.kind == .text && param($0, "symbol") == nil && param($0, "part") != "chevron" }.compactMap(\.v).filter { $0.count > 1 }.joined(separator: " ")
    }
    /// A row a line: how deep, open or shut where it opens, its words.
    func rows(_ frame: HostFrame, _ role: String = "cell") -> [String] {
        cells(frame, role).map { cell in
            String(repeating: ">", count: Int(param(cell, "level") ?? "0")!)
                + (param(cell, "outline").map { $0 == "1" ? "-" : "+" } ?? "") + words(cell)
        }
    }
    func press(_ frame: HostFrame, _ name: String, chevron: Bool = false, _ role: String = "cell") -> HostFrame {
        guard let cell = cells(frame, role).first(where: { words($0) == name }) else { expect(false, "a row \(name)"); return frame }
        let target = chevron ? flatNodes(cell) { param($0, "part") == "chevron" }.first?.tap : cell.tap
        guard let target else { expect(false, "\(name)'s \(chevron ? "chevron" : "row") takes a tap"); return frame }
        frame.send(target)
        return settled()
    }

    /// The view that owns what the list writes.
    struct Owner<Content: View>: View {
        @ObservedObject var chosen: Chosen
        @ViewBuilder let content: (ObservedObject<Chosen>.Wrapper) -> Content
        var body: some View { content($chosen) }
    }
    let chosen = Chosen()

    // Groups in a list, nested, with the state their own.
    var frame = show(Owner(chosen: chosen) { model in List {
        Text("Above")
        DisclosureGroup("Group") {
            Text("One")
            DisclosureGroup("Inner") { Text("Deep") }
            ForEach(0 ..< 2) { Text("Each \($0)") }
        }
        DisclosureGroup("Bound", isExpanded: model.open) { Text("Held") }
        Text("Below")
    } })
    expect(rows(frame) == ["Above", "+Group", "-Bound", ">Held", "Below"], "a group is a row, and its content's while it is open: \(rows(frame))")
    frame = press(frame, "Group")
    expect(rows(frame) == ["Above", "-Group", ">One", ">+Inner", ">Each 0", ">Each 1", "-Bound", ">Held", "Below"], "it opens to rows of the list's: \(rows(frame))")
    frame = press(frame, "Inner")
    expect(rows(frame).contains(">>Deep"), "a group in it is a level further in: \(rows(frame))")
    frame = press(frame, "Group")
    expect(rows(frame) == ["Above", "+Group", "-Bound", ">Held", "Below"], "and closes: \(rows(frame))")
    frame = press(frame, "Group")
    expect(rows(frame).contains(">>Deep"), "what was open in it is open again: \(rows(frame))")
    frame = press(frame, "Bound")
    expect(!chosen.open && !rows(frame).contains(">Held"), "a group with a binding writes it")

    // Rows found through a ForEach and the app's own views.
    frame = show(List { ForEach(["a1", "b2", "c3"], id: \.self) { Folder(name: $0) } })
    expect(rows(frame) == ["+a1", "+b2", "+c3"], "a ForEach of groups: \(rows(frame))")
    frame = press(frame, "b2")
    expect(rows(frame) == ["+a1", "-b2", ">in b2", "+c3"], "one of them opens: \(rows(frame))")
    let list = flatNodes(frame.root) { param($0, "window") != nil }.first
    expect(list.flatMap { param($0, "rows") } == nil || param(list!, "rows") == "4", "its rows are counted: \(list.flatMap { param($0, "rows") } ?? "-")")

    // Trees: by their ids, chosen by a tap, opened by the chevron.
    let tree = [Leaf(id: "Docs", under: [Leaf(id: "Guide"), Leaf(id: "Parts", under: [Leaf(id: "Bolt")])]), Leaf(id: "Readme"), Leaf(id: "Empty", under: [])]
    frame = show(List(tree, children: \.under) { Text($0.id) })
    expect(rows(frame) == ["+Docs", "Readme", "+Empty"], "a tree starts closed: \(rows(frame))")
    frame = press(press(frame, "Docs"), "Parts")
    expect(rows(frame) == ["-Docs", ">Guide", ">-Parts", ">>Bolt", "Readme", "+Empty"], "and opens: \(rows(frame))")
    expect(cells(frame).filter { $0.tap == nil }.map(words) == ["Guide", "Bolt", "Readme"], "a row without children takes no tap")

    frame = show(Owner(chosen: chosen) { model in List(tree, children: \.under, selection: model.row) { Text($0.id) } })
    frame = press(frame, "Docs")
    expect(chosen.row == "Docs" && rows(frame).first == "+Docs", "with a selection a tap chooses the row: \(chosen.row ?? "nil"), \(rows(frame))")
    frame = press(frame, "Docs", chevron: true)
    expect(chosen.row == "Docs" && rows(frame).prefix(2) == ["-Docs", ">Guide"], "and the chevron opens it: \(rows(frame))")
    frame = press(frame, "Guide")
    expect(chosen.row == "Guide", "a row in it is chosen: \(chosen.row ?? "nil")")

    // A group's tag is its own row's; one on its label is no row's.
    frame = show(Owner(chosen: chosen) { model in List(selection: model.row) {
        DisclosureGroup("Outer") { Text("Three").tag("three") }.tag("outer")
        DisclosureGroup { Text("Four").tag("four") } label: { Text("Label").tag("label") }
    } })
    frame = press(frame, "Outer")
    expect(chosen.row == "outer" && rows(frame) == ["+Outer", "+Label"], "a tagged group is chosen: \(chosen.row ?? "nil"), \(rows(frame))")
    frame = press(frame, "Label")
    expect(chosen.row == "outer" && rows(frame) == ["+Outer", "-Label", ">Four"], "one without a tag opens: \(chosen.row ?? "nil"), \(rows(frame))")

    // Disabled, it stays as it is.
    frame = show(List { DisclosureGroup("Off") { Text("Hidden") }.disabled(true) })
    expect(cells(frame).first?.tap == nil, "a disabled group takes no tap")

    // In a Form's section, the same rows.
    frame = show(Form { Section { Text("First"); DisclosureGroup("Advanced") { Text("Fast"); DisclosureGroup("More") { Text("Last") } } } })
    expect(rows(frame, "form") == ["First", "+Advanced"], "a group in a form: \(rows(frame, "form"))")
    frame = press(press(frame, "Advanced", "form"), "More", "form")
    expect(rows(frame, "form") == ["First", "-Advanced", ">Fast", ">-More", ">>Last"], "opens to rows of its section: \(rows(frame, "form"))")
    frame = press(frame, "Advanced", "form")
    expect(rows(frame, "form") == ["First", "+Advanced"], "and closes: \(rows(frame, "form"))")
}
