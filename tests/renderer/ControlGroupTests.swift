// `ControlGroup`: a segmented control on a page, buttons side by side in a
// menu, bar items in a toolbar.
import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

@MainActor
func checkControlGroups(_ mock: MockRenderer) {
    /// The group between two words, its style's own.
    struct Bracketed: ControlGroupStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack { configuration.label; ControlGroup(configuration); Text("end") }
        }
    }
    /// The platform's group and a button of its own after it.
    struct WithMore: ControlGroupStyle {
        func makeBody(configuration: Configuration) -> some View {
            ControlGroup(configuration)
            Button("Added") {}
        }
    }
    /// The same, from a style with a property of its own.
    struct WithMoreWhenEnabled: ControlGroupStyle {
        @Environment(\.isEnabled) var enabled
        func makeBody(configuration: Configuration) -> some View {
            ControlGroup(configuration)
            if enabled { Button("Added") {} }
        }
    }
    /// The platform's group, from a style with a property of its own.
    struct Reads: ControlGroupStyle {
        @Environment(\.isEnabled) var enabled
        func makeBody(configuration: Configuration) -> some View { if enabled { ControlGroup(configuration) } }
    }
    var pressed: [String] = []
    @ViewBuilder func three() -> some View {
        Button("Cut", systemImage: "scissors") { pressed.append("Cut") }
        Button("Copy", systemImage: "doc.on.doc") { pressed.append("Copy") }.disabled(true)
        Button("Words") { pressed.append("Words") }
    }
    func show(_ view: some View) -> HostFrame {
        Runtime.shared.installRootView { view }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        return HostFrame(mock.lastTree!)
    }
    func groups(_ frame: HostFrame) -> [IsoFlat_Node] { flatNodes(frame.root) { param($0, "native") == "controlgroup" } }
    func segments(_ node: IsoFlat_Node) -> [IsoFlat_Node] { flatNodes(node) { param($0, "part") == "segment" } }
    func taps(_ node: IsoFlat_Node) -> [String] { flatNodes(node) { $0.tap != nil }.compactMap(\.tap) }

    // On a page: a segment a button, by its symbol or its words.
    var on = true
    var frame = show(VStack {
        ControlGroup { three() }
        ControlGroup("Named") { Toggle("Bold", isOn: Binding(get: { on }, set: { on = $0 })); Button("Plain") {} }
        ControlGroup { three() }.disabled(true)
    })
    let all = groups(frame)
    expect(all.count == 3, "three groups: \(all.count)")
    guard all.count == 3 else { return }
    expect(all.map { segments($0).count } == [3, 2, 3], "a segment a button: \(all.map { segments($0).count })")
    expect(findText(all[0], "Words") && !findText(all[0], "Cut"), "a button with a symbol shows it alone")
    expect(!frame.shows("Named"), "a page's group doesn't show its label")
    expect(param(all[0], "cgItems") == "0\u{1E}Cut\u{1E}scissors\u{1E}\u{1E}\u{1F}1\u{1E}Copy\u{1E}doc.on.doc\u{1E}\u{1E}\u{1E}1\u{1F}2\u{1E}Words\u{1E}\u{1E}\u{1E}",
           "the system's group knows its buttons: \((param(all[0], "cgItems") ?? "none").debugDescription)")
    expect(param(all[1], "cgOn") == "1\n", "and which toggle is on: \((param(all[1], "cgOn") ?? "none").debugDescription)")
    expect(all.map { param($0, "cgOff") ?? "" } == ["", "", "1"], "and whether it is disabled whole")
    expect(all.map { segments($0).map { flatNodes($0) { param($0, "disabled") == "1" }.count } } == [[0, 1, 0], [0, 0], [1, 1, 1]], "a disabled one says so")
    func strength(_ node: IsoFlat_Node) -> Double { flatNodes(node) { ($0.opacity ?? 1) < 1 }.reduce(1) { $0 * Double($1.opacity ?? 1) } }
    expect(strength(all[0]) == 1 && strength(all[2]) == 0.5, "a disabled group is drawn at half its strength, once: \(strength(all[0])), \(strength(all[2]))")
    for tap in taps(segments(all[0])[0]) + taps(segments(all[0])[2]) { frame.send(tap) }
    expect(pressed == ["Cut", "Words"], "a segment does what its button does: \(pressed)")
    for tap in taps(segments(all[0])[1]) + segments(all[2]).flatMap(taps) { frame.send(tap) }
    expect(pressed == ["Cut", "Words"], "a disabled one does nothing: \(pressed)")
    for tap in taps(segments(all[1])[0]) { frame.send(tap) }
    expect(!on, "a toggle in a group turns")

    // A menu in it is a segment that opens; the styles that are a menu, and
    // the one that is only its buttons.
    frame = show(VStack {
        ControlGroup { Button("One") {}; Menu("More") { Button("Two") { pressed.append("Two") } } }
        ControlGroup("Edit") { three() }.controlGroupStyle(.menu)
        ControlGroup("Tight") { three() }.controlGroupStyle(.compactMenu)
        ControlGroup { three() }.controlGroupStyle(.navigation)
        ControlGroup("Mine") { Button("One") {} }.controlGroupStyle(Bracketed())
    })
    let menus = frame.hostViews("menu")
    expect(menus.map { param($0, "label") ?? "" } == ["More", "Edit", "Tight"], "the menus are named: \(menus.map { param($0, "label") ?? "" })")
    if menus.count == 3 {
        frame.send(menus[0].edit, "1")
        expect(pressed.last == "Two", "a menu in a group chooses: \(pressed)")
        expect(param(menus[1], "layout") == "t\u{1E}3\u{1E}0\u{1F}i\u{1E}0\u{1F}i\u{1E}1\u{1F}i\u{1E}2", "its buttons side by side: \((param(menus[1], "layout") ?? "none").debugDescription)")
        frame.send(menus[1].edit, "3")
        expect(pressed.last == "Words", "and each does what it does")
        expect(param(menus[2], "layout")?.hasPrefix("t\u{1E}3\u{1E}1\u{1F}") == true, "symbols alone: \((param(menus[2], "layout") ?? "none").debugDescription)")
    }
    expect(groups(frame).count == 1 && frame.shows("Mine") && frame.shows("end"), "an app's style draws round the platform's group: \(groups(frame).count)")
    expect(frame.shows("Cut"), "side by side, a button is as it is alone")

    // In a menu.
    func layout(_ content: some View) -> String {
        let menu = show(Menu("Menu") { content }).hostViews("menu").first
        return (menu.flatMap { param($0, "layout") } ?? "none").replacingOccurrences(of: "\u{1E}", with: " ").replacingOccurrences(of: "\u{1F}", with: ", ")
    }
    func check(_ name: String, _ found: String, _ expected: String) { expect(found == expected, "\(name): \(found), not \(expected)") }
    check("between two lines, under its label", layout(Group { Button("Before") {}; ControlGroup("Edit") { three() }; Button("After") {} }),
          "i 0, l, h Edit, t 3 0, i 1, i 2, i 3, l, i 4")
    check("a palette stands with what follows", layout(Group { ControlGroup { three() }.controlGroupStyle(.palette); Button("After") {} }),
          "t 3 2, i 0, i 1, i 2, i 3")
    check("a compact one apart from it", layout(Group { ControlGroup { three() }.controlGroupStyle(.compactMenu); Button("After") {} }),
          "t 3 1, i 0, i 1, i 2, l, i 3")
    check("one with a label has a line before it", layout(Group { Button("Before") {}; ControlGroup("Edit") { three() }.controlGroupStyle(.palette); Button("After") {} }),
          "i 0, l, h Edit, t 3 2, i 1, i 2, i 3, i 4")
    check("a menu stands beside a button", layout(Group { ControlGroup { Button("One") {}; Menu("In") { Button("Two") {} } }; Button("After") {} }),
          "t 2 0, i 0, m In , i 1, e, l, i 2")
    check("a group with a picker in it is rows", layout(ControlGroup { Button("One") {}; Picker("P", selection: .constant(1)) { Text("A").tag(1) } }),
          "i 0, l, i 1 1")
    check("in a submenu", layout(Menu("In") { ControlGroup { Toggle("Bold", isOn: .constant(true)) }; Button("After") {} }),
          "m In , t 1 0, i 0 1, l, i 1, e")
    check("by an app's style", layout(Group { ControlGroup("Mine") { Button("One") {} }.controlGroupStyle(WithMore()); Button("After") {} }),
          "h Mine, t 1 0, i 0, l, i 1, i 2")
    check("by an app's style that reads the environment",
          layout(Group { ControlGroup("Mine") { Button("One") {} }.controlGroupStyle(WithMoreWhenEnabled()); Button("After") {} }),
          "h Mine, t 1 0, i 0, l, i 1, i 2")

    // In a toolbar each button is an item.
    let styled = show(NavigationStack {
        Text("Page").toolbar {
            ToolbarItem(placement: .topBarLeading) { ControlGroup { Button("One") {}; Button("Two") {} }.controlGroupStyle(Reads()) }
        }
    })
    let items = flatNodes(styled.root) { param($0, "leading") != nil }.first.flatMap { param($0, "leading") } ?? "none"
    expect(items == "One\nTwo", "also from an app's style: \(items.debugDescription)")
    frame = show(NavigationStack {
        Text("Page").navigationTitle("Title").toolbar {
            ToolbarItem(placement: .topBarLeading) { ControlGroup("Edit") { three() } }
            ToolbarItem(placement: .topBarTrailing) { Button("Alone") {} }
        }
    })
    let bar = flatNodes(frame.root) { param($0, "leadingSymbols")?.hasPrefix("scissors") == true }.first
    expect(bar.flatMap { param($0, "leadingSymbols") } == "scissors\ndoc.on.doc\n" && bar.flatMap { param($0, "leading") }?.hasSuffix("\nWords") == true,
           "three items: \((bar.flatMap { param($0, "leadingSymbols") } ?? "none").debugDescription)")
    expect(bar.flatMap { param($0, "trailingItems") } == "Alone", "and the other as before")
    pressed = []
    frame.send(bar?.edit, "leading:0")
    frame.send(bar?.edit, "leading:2")
    expect(pressed == ["Cut", "Words"], "each does what its button does: \(pressed)")
}
