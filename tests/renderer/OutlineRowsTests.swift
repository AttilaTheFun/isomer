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

    // A modifier around several rows is each row's, a group's own row, its
    // chevron and a section's header and footer among them (iOS 27.2).
    struct Pair: View { var body: some View { Text("One"); Text("Two") } }
    struct Inset: ViewModifier { func body(content: Content) -> some View { content.padding(.leading, 40) } }
    struct Beside: ViewModifier { func body(content: Content) -> some View { HStack { content; Text("Star") } } }
    /// A row a line, with an asterisk for each box 40 points in, in it.
    func inset(_ frame: HostFrame) -> [String] {
        cells(frame).map { cell in
            (param(cell, "outline") != nil ? "-" : "") + words(cell)
                + String(repeating: "*", count: flatNodes(cell) { $0.padding.count == 4 && $0.padding[1] == 40 }.count)
        }
    }
    let each = ForEach(["One", "Two"], id: \.self) { Text($0) }
    for (name, view) in [
        ("a ForEach", AnyView(List { Text("Top"); each.padding(.leading, 40) })),
        ("a Group", AnyView(List { Text("Top"); Group { Text("One"); Text("Two") }.padding(.leading, 40) })),
        ("a view of several", AnyView(List { Text("Top"); Pair().padding(.leading, 40) })),
        ("a modifier of the app's", AnyView(List { Text("Top"); each.modifier(Inset()) })),
        ("rows of one font", AnyView(List { Text("Top"); each.font(.title).padding(.leading, 40) })),
    ] {
        frame = show(view)
        expect(inset(frame) == ["Top", "One*", "Two*"], "each row of \(name) takes the modifier: \(inset(frame))")
    }
    frame = show(List { each.padding(.leading, 40).background(Color.red).padding(.leading, 40) })
    expect(inset(frame) == ["One**", "Two**"], "several modifiers, too: \(inset(frame))")
    frame = show(List { Text("Top"); each.modifier(Beside()) })
    expect(inset(frame) == ["Top", "One Two Star"], "a modifier that puts them in a stack makes one row: \(inset(frame))")
    frame = show(List { DisclosureGroup("Group", isExpanded: .constant(true)) { Text("One"); Text("Two") }.padding(.leading, 40) })
    expect(inset(frame) == ["-Group*", "One*", "Two*"], "a group's own row and its content's: \(inset(frame))")
    let padded = flatNodes(cells(frame)[0]) { $0.padding.count == 4 && $0.padding[1] == 40 }.first
    expect(padded.map { !flatNodes($0) { param($0, "part") == "chevron" }.isEmpty } == true, "the chevron is in the modifier")
    expect(cells(frame)[0].tap != nil, "and the row still opens and closes")
    frame = show(List { Section { Text("One") } header: { Text("Head") } footer: { Text("Foot") }.padding(.leading, 40) })
    let parts = ["header", "row", "footer"].map { role in
        flatNodes(frame.root) { param($0, "cell") == role }.map { flatNodes($0) { $0.padding.count == 4 && $0.padding[1] == 40 }.count }
    }
    expect(parts == [[1], [1], [1]], "a section's header, rows and footer: \(parts)")
    frame = show(List { DisclosureGroup("Group", isExpanded: .constant(true)) { Text("One") }.contextMenu { Button("Act") {} } })
    expect(cells(frame).map { flatNodes($0) { param($0, "ctxmenu") != nil }.count } == [1, 1], "a context menu")

    // In a Form's section, the same rows.
    frame = show(Form { Section { Text("First"); DisclosureGroup("Advanced") { Text("Fast"); DisclosureGroup("More") { Text("Last") } } } })
    expect(rows(frame, "form") == ["First", "+Advanced"], "a group in a form: \(rows(frame, "form"))")
    frame = press(press(frame, "Advanced", "form"), "More", "form")
    expect(rows(frame, "form") == ["First", "-Advanced", ">Fast", ">-More", ">>Last"], "opens to rows of its section: \(rows(frame, "form"))")
    frame = press(frame, "Advanced", "form")
    expect(rows(frame, "form") == ["First", "+Advanced"], "and closes: \(rows(frame, "form"))")

    // Rows outside any section are in one of their own.
    struct Changing: View {
        @ObservedObject var model: Chosen
        var body: some View {
            if model.open { VStack { Text("Loose"); Text("Too") } } else { Section { Text("In one") } }
        }
    }
    let model = Chosen()
    /// The rows of each section, and what is outside any.
    func sections(_ frame: HostFrame) -> [String] {
        flatNodes(frame.root) { param($0, "form") == "section" }.map { section in
            flatNodes(section) { param($0, "form") == "row" }.map(words).joined(separator: ", ")
        }
    }
    frame = show(Form {
        Text("First")
        DisclosureGroup("Group", isExpanded: .constant(true)) { Text("Under") }
        Section { Text("Second") } header: { Text("Head") }
        Section { Text("Third") }.padding(1)
        Text("Last")
        Changing(model: model)
    })
    expect(sections(frame) == ["First, Group, Under", "Second", "Third", "Last, Loose Too"], "rows without a section: \(sections(frame))")
    model.open = false
    frame = settled()
    expect(sections(frame) == ["First, Group, Under", "Second", "Third", "Last", "In one"], "a view that becomes a section: \(sections(frame))")

    // An inline picker outside any is one of its own on a phone, its label
    // the heading; a row among the others in a wider window, as on the Mac.
    struct Size: View {
        @State private var size = "S"
        var body: some View {
            Picker("Size", selection: $size) { Text("S").tag("S"); Text("M").tag("M") }.pickerStyle(.inline)
        }
    }
    frame = show(Form {
        Text("First")
        Size()
        Text("Last")
        Section { Size() }
        Size().labelsHidden()
    })
    func heads() -> [String] {
        flatNodes(frame.root) { param($0, "form") == "section" }.map { section in
            let picker = flatNodes(section) { $0.view == "picker" }.first
            return flatNodes(section) { param($0, "form") == "header" }.map(words).joined()
                + (picker.map { "/\(param($0, "labelsHidden") == "1" ? "" : param($0, "title") ?? "")/\($0.v ?? "")" } ?? "")
        }
    }
    expect(heads() == ["", "Size//0", "", "/Size/0", "//0"], "inline pickers' labels: \(heads())")
    frame.send(flatNodes(frame.root) { $0.view == "picker" }[0].edit, "1")
    frame = settled()
    expect(heads() == ["", "Size//1", "", "/Size/0", "//0"], "chosen, its heading stays one: \(heads())")
    Runtime.shared.resize(width: 1000, height: 800)
    frame = settled()
    expect(heads() == ["/Size/1", "/Size/0", "//0"], "a row in a wide window: \(heads())")
    let before = Runtime.shared.hostHorizontalSizeClass
    defer { Runtime.shared.hostHorizontalSizeClass = before }
    Runtime.shared.hostHorizontalSizeClass = .regular
    Runtime.shared.start(host: StubHost(), width: 1000, height: 800)
    frame = settled()
    expect(heads() == ["", "Size//1", "", "/Size/0", "//0"], "a section of its own on an iPad: \(heads())")
}

private struct Person: Identifiable, Hashable {
    let id: Int
    let name: String
}

/// What a list's selection chooses a row by without a `.tag`: its element's
/// id in a ForEach, the value of the link it is. (Measured on iOS 27.2.)
@MainActor
func checkRowsChosenByID(_ mock: MockRenderer) {
    struct PersonRow: View {
        let person: Person
        var body: some View { Text(person.name) }
    }
    @MainActor final class Chosen: ObservableObject {
        @Published var id: Int?
        @Published var word: String?
        @Published var person: Person?
        @Published var path: [Person] = []
    }
    struct Owner<Content: View>: View {
        @ObservedObject var chosen: Chosen
        @ViewBuilder let content: (ObservedObject<Chosen>.Wrapper) -> Content
        var body: some View { content($chosen) }
    }
    let people = [Person(id: 1, name: "Ann"), Person(id: 2, name: "Bob"), Person(id: 3, name: "Cat")]
    var round = 0
    var chosen = Chosen()
    /// A tap on the row that says `name`, in a list of its own; the names of
    /// the rows drawn selected after it.
    func tapping(_ name: String, _ content: @escaping (ObservedObject<Chosen>.Wrapper) -> some View) -> [String] {
        round += 1
        chosen = Chosen()
        let model = chosen
        Runtime.shared.installRootView { Owner(chosen: model, content: content).id("ids \(round)") }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        let frame = HostFrame(mock.lastTree!)
        func cells(_ frame: HostFrame) -> [IsoFlat_Node] { flatNodes(frame.root) { param($0, "cell") == "row" } }
        expect(cells(frame).allSatisfy { param($0, "selected") == nil }, "nothing is selected before a tap on \(name)")
        guard let row = cells(frame).first(where: { findText($0, name) }) else { expect(false, "a row \(name)"); return [] }
        if let tap = row.tap { frame.send(tap) }
        var n = 0
        while Runtime.shared.wantsFrame && n < 40 { Runtime.shared.renderFrame(); n += 1 }
        return cells(HostFrame(mock.lastTree!)).filter { param($0, "selected") == "1" }
            .map { cell in people.map(\.name).first { findText(cell, $0) } ?? "?" }
    }

    var marked = tapping("Bob") { model in List(selection: model.id) { Section { ForEach(people) { PersonRow(person: $0) } }; Text("Loose") } }
    expect(chosen.id == 2 && marked == ["Bob"], "a ForEach's row is chosen by its id: \(chosen.id ?? 0), \(marked)")
    marked = tapping("Loose") { model in List(selection: model.id) { ForEach(people) { PersonRow(person: $0) }; Text("Loose") } }
    expect(chosen.id == nil && marked.isEmpty, "a row without an id isn't")
    marked = tapping("Bob") { model in List(selection: model.word) { ForEach(people) { Text($0.name) } } }
    expect(chosen.word == nil && marked.isEmpty, "nor one whose id is of another type")
    _ = tapping("Bob") { model in List(selection: model.word) { ForEach(people) { Text($0.name).tag($0.name) } } }
    expect(chosen.word == "Bob", "a tag of the type is taken")
    _ = tapping("Bob") { model in List(selection: model.id) { ForEach(people) { Text($0.name).tag($0.id * 10) } } }
    expect(chosen.id == 20, "and before the id: \(chosen.id ?? 0)")
    _ = tapping("Row 1") { model in List(selection: model.id) { ForEach(0 ..< 3) { Text("Row \($0)") } } }
    expect(chosen.id == 1, "a range's row is chosen by its number")
    _ = tapping("Cat") { model in List(selection: model.id) { ForEach(people) { Text($0.name) }.onDelete { _ in }.onMove { _, _ in } } }
    expect(chosen.id == 3, "rows that can be deleted and moved, too")
    _ = tapping("Bob") { model in List(selection: model.id) { ForEach(people) { person in DisclosureGroup(person.name) { Text("in \(person.name)") } } } }
    expect(chosen.id == 2 && !findTextInTree(mock.lastTree!, "in Bob"), "a group in a ForEach is chosen by its id, not opened")
    _ = tapping("Docs") { model in List(selection: model.word) { OutlineGroup([Leaf(id: "Docs", under: [Leaf(id: "Guide")])], children: \.under) { Text($0.id) } } }
    expect(chosen.word == "Docs" && !findTextInTree(mock.lastTree!, "Guide"), "an outline's row by its element's")

    // Links: the value chosen where it is of the selection's type; else the
    // row's id chosen and the link opened.
    func links(_ model: ObservedObject<Chosen>.Wrapper, _ list: some View) -> some View {
        NavigationStack(path: model.path) { list.navigationDestination(for: Person.self) { Text("Detail \($0.name)") } }
    }
    _ = tapping("Bob") { model in links(model, List(selection: model.person) { ForEach(people) { NavigationLink($0.name, value: $0) } }) }
    expect(chosen.person?.name == "Bob" && chosen.path.isEmpty, "a link's value is chosen, and the link not opened: \(chosen.person?.name ?? "-"), \(chosen.path.count)")
    _ = tapping("Cat") { model in links(model, List(people, selection: model.person) { NavigationLink($0.name, value: $0) }) }
    expect(chosen.person?.name == "Cat" && chosen.path.isEmpty, "in a list of the elements, too")
    _ = tapping("Bob") { model in links(model, List(selection: model.id) { ForEach(people) { NavigationLink($0.name, value: $0) } }) }
    expect(chosen.id == 2 && chosen.path.map(\.name) == ["Bob"], "a link whose value is of another type opens, its row chosen by its id")

    // A Picker's choices.
    round += 1
    Runtime.shared.installRootView {
        VStack {
            Picker("Who", selection: .constant(2)) { ForEach(people) { Text($0.name) } }
            Picker("Whom", selection: .constant(Optional(people[2]))) { Text("None").tag(Person?.none); ForEach(people) { Text($0.name).tag(Optional($0)) } }
        }.id("ids \(round)")
    }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let pickers = flatNodes(HostFrame(mock.lastTree!).root) { $0.view == "picker" }
    let choices = pickers.map { picker in (0 ..< picker.options.count).compactMap { picker.options[$0] } }
    expect(choices == [["Ann", "Bob", "Cat"], ["None", "Ann", "Bob", "Cat"]] && pickers.map { $0.v ?? "" } == ["1", "3"],
           "a picker's choices in a ForEach are chosen by their ids: \(choices), \(pickers.map { $0.v ?? "-" })")
}
