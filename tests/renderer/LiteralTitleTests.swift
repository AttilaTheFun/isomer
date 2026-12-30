import Foundation
import IsomerSwiftUI
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)

// Controls' titles, a literal's and a variable's (LiteralTitles.swift). A
// literal's markdown is styling: its marks are never shown, and it is bold
// where the title is a Text. A String has its characters shown, marks and all.

/// Every control that draws its title as a Text.
private struct TextTitles: View {
    let v: (String) -> String
    var body: some View {
        VStack {
            Toggle("**lit toggle**", isOn: .constant(true))
            Toggle(v("toggle"), isOn: .constant(true))
            Button("**lit button**") {}
            Button(v("button")) {}
            Button("**lit role**", role: .cancel) {}
            Button(v("role"), role: .cancel) {}
            Button("**lit symbol**", systemImage: "gear") {}
            Button(v("symbol"), systemImage: "gear") {}
            Button("**lit both**", systemImage: "gear", role: .cancel) {}
            Button(v("both"), systemImage: "gear", role: .cancel) {}
        }
        VStack {
            Label("**lit label**", systemImage: "gear")
            Label(v("label"), systemImage: "gear")
            LabeledContent("**lit labeled**") { Text("one") }
            LabeledContent(v("labeled")) { Text("one") }
            LabeledContent("**lit value**", value: "**as it is**")
            LabeledContent(v("value"), value: "two")
            Section("**lit section**") { Text("three") }
            Section(v("section")) { Text("three") }
            DisclosureGroup("**lit group**") { Text("four") }
            DisclosureGroup(v("group")) { Text("four") }
            GroupBox("**lit box**") { Text("eight") }
            GroupBox(v("box")) { Text("eight") }
        }
        VStack {
            DisclosureGroup("**lit opened**", isExpanded: .constant(true)) { Text("five") }
            DisclosureGroup(v("opened"), isExpanded: .constant(true)) { Text("five") }
            NavigationLink("**lit link**") { Text("six") }
            NavigationLink(v("link")) { Text("six") }
            NavigationLink("**lit valued**", value: 1)
            NavigationLink(v("valued"), value: 1)
            Link("**lit address**", destination: URL(string: "https://example.com")!)
            Link(v("address"), destination: URL(string: "https://example.com")!)
            ProgressView("**lit progress**")
            ProgressView(v("progress"))
        }
        VStack {
            ProgressView("**lit bar**", value: 0.5)
            ProgressView(v("bar"), value: 0.5)
            ContentUnavailableView("**lit nothing**", systemImage: "gear")
            ContentUnavailableView(v("nothing"), systemImage: "gear")
        }
    }

    static let names = ["toggle", "button", "role", "symbol", "both", "label", "labeled", "value", "section", "group", "box", "opened",
                        "link", "valued", "address", "progress", "bar", "nothing"]
}

/// Those whose title a host has as characters.
private struct HostTitles: View {
    let v: (String) -> String
    var body: some View {
        VStack {
            Picker("**lit picker**", selection: .constant(1)) { Text("a").tag(1) }
            Picker(v("picker"), selection: .constant(1)) { Text("a").tag(1) }
            DatePicker("**lit date**", selection: .constant(Date(timeIntervalSince1970: 0)))
            DatePicker(v("date"), selection: .constant(Date(timeIntervalSince1970: 0)))
            Stepper("**lit stepper**", value: .constant(1), in: 0...2)
            Stepper(v("stepper"), value: .constant(1), in: 0...2)
            Menu("**lit menu**") { Button("c") {} }
            Menu(v("menu")) { Button("c") {} }
        }
        VStack {
            TextField("**lit field**", text: .constant(""))
            TextField(v("field"), text: .constant(""))
            TextField("**lit lines**", text: .constant(""), axis: .vertical)
            TextField(v("lines"), text: .constant(""), axis: .vertical)
            TextField("**lit prompted**", text: .constant(""), prompt: nil)
            TextField(v("prompted"), text: .constant(""), prompt: nil)
            SecureField("**lit secure**", text: .constant(""))
            SecureField(v("secure"), text: .constant(""))
            SecureField("**lit secret**", text: .constant(""), prompt: nil)
            SecureField(v("secret"), text: .constant(""), prompt: nil)
        }
        VStack {
            Text("d").help("**lit help**")
            Text("d").help(v("help"))
            ShareLink("**lit share**", item: "e")
            ShareLink(v("share"), item: "e")
        }
    }

    static let names = ["picker", "date", "stepper", "menu", "field", "lines", "prompted", "secure", "secret", "help", "share"]
}

private struct LiteralBars: View {
    var body: some View {
        NavigationStack {
            List { Text("f") }
                .navigationTitle("**lit bar title**")
                .navigationSubtitle("**lit bar subtitle**")
                .searchable(text: .constant(""), prompt: "**lit search**")
        }
    }
}

private struct VariableBars: View {
    let v: (String) -> String
    var body: some View {
        NavigationStack {
            List { Text("f") }
                .navigationTitle(v("bar title"))
                .navigationSubtitle(v("bar subtitle"))
                .searchable(text: .constant(""), prompt: v("search"))
        }
    }
}

private struct TitledTabs: View {
    let v: (String) -> String
    var body: some View {
        TabView {
            Tab("**lit tab**", systemImage: "gear") { Text("g") }
            Tab(v("tab"), systemImage: "gear") { Text("h") }
        }
    }
}

@MainActor
func checkLiteralTitles(_ mock: MockRenderer) {
    /// Each text on the screen with its runs, then every other string the
    /// hosts are given.
    func screen(_ view: @escaping () -> any View) -> (texts: [(String, String?)], strings: [String]) {
        Runtime.shared.installRootView(view)
        Runtime.shared.start(host: StubHost(), width: 390, height: 2000)
        var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
        var texts: [(String, String?)] = [], strings: [String] = []
        func collect(_ n: IsoFlat_Node) {
            if n.kind == .text { texts.append((n.v ?? "", n.params.first { $0.key == "runs" }?.value)) } else if let v = n.v { strings.append(v) }
            strings += n.params.compactMap(\.value)
            if let placeholder = n.placeholder { strings.append(placeholder) }
            for i in 0..<n.ch.count { collect(n.ch[i]) }
        }
        collect(getRoot(byteBuffer: &buffer) as IsoFlat_Node)
        return (texts, strings)
    }
    let v: (String) -> String = { "**var \($0)**" }

    let (texts, _) = screen { TextTitles(v: v) }
    for name in TextTitles.names {
        let literal = texts.first { $0.0.contains("lit \(name)") }
        expect(literal?.0 == "lit \(name)" && literal?.1?.contains(":b") == true,
               "a literal title is bold, without its marks (\(name): \(literal.map { "\($0)" } ?? "nil"))")
        let variable = texts.first { $0.0.contains("var \(name)") }
        expect(variable?.0 == "**var \(name)**" && variable?.1 == nil,
               "a title in a variable is as written (\(name): \(variable.map { "\($0)" } ?? "nil"))")
    }
    expect(texts.contains { $0.0 == "**as it is**" }, "a labeled value is no title: as written, a literal too")

    func hostTitles(_ names: [String], literal: [String], variable: [String]) {
        for name in names {
            expect(literal.contains { $0.contains("lit \(name)") } && !literal.contains { $0.contains("*lit \(name)") },
                   "a host gets a literal title without its marks (\(name): \(literal.filter { $0.contains("lit \(name)") }))")
            expect(variable.contains { $0.contains("**var \(name)**") }, "and one in a variable as written (\(name))")
        }
    }
    let hosts = screen { HostTitles(v: v) }, all = hosts.texts.map { $0.0 } + hosts.strings
    hostTitles(HostTitles.names, literal: all, variable: all)
    let tabs = screen { TitledTabs(v: v) }, tabTitles = tabs.texts.map { $0.0 } + tabs.strings
    hostTitles(["tab"], literal: tabTitles, variable: tabTitles)
    let literalBars = screen { LiteralBars() }, variableBars = screen { VariableBars(v: v) }
    hostTitles(["bar title", "bar subtitle", "search"], literal: literalBars.texts.map { $0.0 } + literalBars.strings,
               variable: variableBars.texts.map { $0.0 } + variableBars.strings)
}
