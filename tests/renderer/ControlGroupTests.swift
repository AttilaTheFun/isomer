// `ControlGroup`: a segmented control on a page, buttons side by side in a
// menu, bar items in a toolbar.
import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

@MainActor
func checkControlGroups(_ mock: MockRenderer) {
    checkMenuTints(mock)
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

    // Each menu takes one place in the system's group. Its choices
    // belong to the menu, even when they come before another button.
    var chosen: [String] = []
    var marked = true
    func mixed(_ disabled: Bool) -> some View {
        ControlGroup {
            Menu("Open") {
                Button("Here") { chosen.append("Here") }
                Menu("Other") { Button("There") { chosen.append("There") } }
            }
            Button("Close") { chosen.append("Close") }
            Toggle("Mark", isOn: Binding(get: { marked }, set: { marked = $0 }))
            Menu("More") { Button("Share") { chosen.append("Share") } }
            Button("Done") { chosen.append("Done") }
        }
        .disabled(disabled)
    }
    for disabled in [false, true] {
        let mixedFrame = show(mixed(disabled))
        let nodes = flatNodes(mixedFrame.root) { param($0, "native") == "controlgroupmenu" }
        expect(nodes.count == 1, "group with menus supplies one native group")
        guard let node = nodes.first else { continue }
        let labels = (param(node, "cgItems") ?? "").split(separator: "\u{1F}").map {
            $0.split(separator: "\u{1E}", omittingEmptySubsequences: false).dropFirst().first.map(String.init) ?? ""
        }
        expect(labels == ["Open", "Close", "Mark", "More", "Done"], "one face per segment: \(labels)")
        expect(param(node, "cgOn") == "\n\n1\n\n", "the third segment is selected")
        expect(param(node, "cgOff") == (disabled ? "1" : ""), "the group keeps its enabled state")
        let buttons = segments(node)
        let choices = mixedFrame.hostViews("menu")
        expect(buttons.count == 3 && choices.count == 2, "three actions and two menu hosts")
        guard buttons.count == 3 && choices.count == 2 else { continue }
        chosen.removeAll()
        mixedFrame.send(choices[0].edit, "2")
        mixedFrame.send(taps(buttons[0]).first)
        mixedFrame.send(taps(buttons[1]).first)
        mixedFrame.send(choices[1].edit, "1")
        mixedFrame.send(taps(buttons[2]).first)
        expect(chosen == (disabled ? [] : ["There", "Close", "Share", "Done"]), "the menu and segment actions stay distinct: \(chosen)")
        expect(marked == disabled, "the segment binds the toggle")
        marked = true
    }

    // A menu can be disabled without disabling its group. The same label
    // on two menus must not mix their tints, enabled states or actions.
    for disabled in [true, false] {
        let frame = show(ControlGroup {
            Menu("More") { Button("First") { chosen.append("First") } }.tint(.green).disabled(disabled)
            Button("Delete", role: .destructive) { chosen.append("Delete") }
            Menu("More") { Button("Last") { chosen.append("Last") }.tint(.purple) }.tint(.orange)
        })
        let menus = frame.hostViews("menu")
        let buttons = segments(frame.root)
        guard menus.count == 2, buttons.count == 1 else { return expect(false, "two menus and one button") }
        let row = findParam(frame.root, key: "cgItems") ?? ""
        let fields = row.split(separator: "\u{1F}").map { $0.split(separator: "\u{1E}", omittingEmptySubsequences: false) }
        expect(fields.count == 3 && fields[0].dropFirst(4) == ["#34c759ff", disabled ? "1" : "", "", "green"]
               && fields[1].dropFirst(3) == ["d", ""] && fields[2].dropFirst(4) == ["#ff8d28ff", "", "", "orange"],
               "a menu keeps its own state and tint beside a destructive button: \(row.debugDescription)")
        expect(param(menus[0], "disabledItems") == (disabled ? "1" : nil), "a disabled menu disables its choice")
        expect(param(menus[1], "tints") == "#cb30e0ff", "the row's own tint takes precedence over its menu")
        chosen.removeAll()
        frame.send(menus[0].edit, "1")
        frame.send(taps(buttons[0]).first)
        frame.send(menus[1].edit, "1")
        expect(chosen == (disabled ? ["Delete", "Last"] : ["First", "Delete", "Last"]), "only the disabled action is off")
    }

    // In a menu.
    func layout(_ content: some View) -> String {
        let menu = show(Menu("Menu") { content }).hostViews("menu").first
        return (menu.flatMap { param($0, "layout") } ?? "none").replacingOccurrences(of: "\u{1E}", with: " ").replacingOccurrences(of: "\u{1F}", with: ", ")
    }
    func check(_ name: String, _ found: String, _ expected: String) { expect(found == expected, "\(name): \(found), not \(expected)") }
    check("only an explicit switch asks the host for that style", layout(Group {
        Toggle("Plain", isOn: .constant(true))
        Toggle("Switch", isOn: .constant(false)).toggleStyle(.switch).disabled(true)
        Button("Done") {}
    }), "i 0 1, i 1 0 switch, i 2")
    check("the innermost style wins and ends at the group", layout(Group {
        Group {
            Toggle("Enabled", isOn: .constant(true))
            Toggle("Default", isOn: .constant(false)).toggleStyle(.automatic)
            Menu("More") { Toggle("Inherited", isOn: .constant(false)) }
        }.toggleStyle(.switch)
        Toggle("After", isOn: .constant(false))
    }), "i 0 1 switch, i 1 0, m More , i 2 0 switch, e, i 3 0")
    let context = show(Text("Edit").contextMenu {
        Toggle("Snap", isOn: .constant(true)).toggleStyle(.switch)
        Toggle("Grid", isOn: .constant(false))
    })
    check("a context menu keeps its switch",
          findParam(context.root, key: "ctxlayout") ?? "none",
          "i\u{1E}0\u{1E}1\u{1E}switch\u{1F}i\u{1E}1\u{1E}0")
    var menuOn = false
    let choices = show(Menu("Choose") {
        Toggle("Active", isOn: Binding(get: { menuOn }, set: { menuOn = $0 }))
        Toggle("Frozen", isOn: Binding(get: { menuOn }, set: { menuOn = $0 })).disabled(true)
    }.toggleStyle(.switch))
    let choose = choices.hostViews("menu").first
    check("a menu can inherit the switch",
          choose.flatMap { param($0, "layout") } ?? "none",
          "i\u{1E}0\u{1E}0\u{1E}switch\u{1F}i\u{1E}1\u{1E}0\u{1E}switch")
    choices.send(choose?.edit, "1")
    expect(menuOn, "a switch chooses the same action as a toggle")
    choices.send(choose?.edit, "2")
    expect(menuOn, "a disabled switch still refuses a choice")
    let reassembled = show(ControlGroup {
        Button("Other") {}
        Menu("Format") { Toggle("Bold", isOn: .constant(true)).toggleStyle(.switch) }
    })
    check("a group reconstructs the toggle style in its inner menu",
          reassembled.hostViews("menu").first.flatMap { param($0, "layout") } ?? "none",
          "i\u{1E}0\u{1E}1\u{1E}switch")
    // A drawn host decodes the feature's tree. Read it again through
    // the host interface, for both a complete tree and retained updates.
    let encoder = FlatTreeEncoder()
    let decoder = FlatTreeDecoder { _, _ in }
    var retained: RenderNode?
    for explicit in [false, true, false] {
        _ = show(Menu("Options") {
            Toggle("Grid", isOn: .constant(true))
            if explicit {
                Toggle("Snap", isOn: .constant(false)).toggleStyle(.switch)
            } else {
                Toggle("Snap", isOn: .constant(false))
            }
        })
        let bytes = FlatTreeEncoder().encode(root: mock.lastTree!)
        let full = decoder.decode(bytes: bytes)
        let patched = decoder.applyPatch(bytes: encoder.encodePatch(root: mock.lastTree!), to: retained)
        retained = patched
        for tree in [full, patched] {
            let host = HostFrame(tree)
            let layout = host.hostViews("menu").first.flatMap { param($0, "layout") } ?? "none"
            let previous = "i\u{1E}0\u{1E}1\u{1F}i\u{1E}1\u{1E}0"
            check("the menu layout survives decoding", layout, previous + (explicit ? "\u{1E}switch" : ""))
        }
    }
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

    var toolbarValue = false
    let insideBar = show(NavigationStack {
        Text("Notebook").toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Options") {
                    Toggle("Grid", isOn: .constant(true))
                    Toggle("Snap", isOn: Binding(get: { toolbarValue }, set: { toolbarValue = $0 }))
                        .toggleStyle(.switch)
                }
            }
        }
    })
    let trailing = flatNodes(insideBar.root) { param($0, "trailingMenuItems") != nil }.first
    let settings = trailing.flatMap { param($0, "trailingMenuItems") } ?? ""
    expect(settings.hasSuffix("\u{1D}i\u{1E}0\u{1E}1\u{1F}i\u{1E}1\u{1E}0\u{1E}switch"),
           "a toolbar keeps both the automatic toggle and the switch: \(settings.debugDescription)")
    insideBar.send(trailing?.edit, "trailingMenu:0:1")
    expect(toolbarValue, "the toolbar still routes the switch to its own binding")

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

/// A system colour and a literal colour can have exactly the same components
/// in the guest. Only the former should follow the host's appearance.
@MainActor
private func checkMenuTints(_ mock: MockRenderer) {
    let literal = Color(red: 52.0 / 255, green: 199.0 / 255, blue: 89.0 / 255)
    let encoder = FlatTreeEncoder()
    let decoder = FlatTreeDecoder { _, _ in }
    var retained: RenderNode?
    var components: PatchNode?
    for named in [true, false, true] {
        let tint = named ? Color.green : literal
        Runtime.shared.installRootView {
            VStack {
                ControlGroup {
                    Button("Dynamic") {}.tint(tint)
                    Button("Literal") {}.tint(literal)
                }
                Text("Row").contextMenu {
                    Button("Grow", systemImage: "leaf") {}.tint(tint)
                    Button {} label: { Text("Prune"); Text("Later") }
                        .tint(.purple.opacity(0.5)).disabled(true)
                    Button("Leave") {}
                }
                Menu("More") {
                    Button("Unchanged") {}.tint(literal)
                    Button("Grow", systemImage: "leaf") {}.tint(tint)
                    Button("Leave") {}
                }
            }
        }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        let tree = mock.lastTree!
        let frame = HostFrame(tree)
        let rows = (findParam(frame.root, key: "ctxitems") ?? "").split(separator: "\u{1F}").map {
            $0.split(separator: "\u{1E}", omittingEmptySubsequences: false).map(String.init)
        }
        guard rows.count == 3 else { return expect(false, "three context actions") }
        expect(rows[0] == ["0", "Grow", "leaf", "", "#34c759ff"] + (named ? ["", "", "green"] : []),
               "only a named tint adds a name after the original fields")
        expect(rows[1].suffix(3) == ["1", "Later", "purple@0.50"], "a translucent tint keeps disabled and subtitle")
        expect(rows[2] == ["2", "Leave", "", "", ""], "an untinted action is unchanged")

        // A component host uses the segment hints. A drawing host reads
        // the group's children instead. Give both hosts the same packet.
        let group = (findParam(frame.root, key: "cgItems") ?? "").split(separator: "\u{1F}").map {
            $0.split(separator: "\u{1E}", omittingEmptySubsequences: false).map(String.init)
        }
        let dynamic = ["0", "Dynamic", "", "", "#34c759ff"] + (named ? ["", "", "green"] : [])
        expect(group == [dynamic, ["1", "Literal", "", "", "#34c759ff"]],
               "keep a system tint distinct from the same literal color: \(group)")
        let packet = encoder.encodePatch(root: tree)
        _ = applySpanPatch(packet, into: &components)
        expect(components.map(spanDescribeTree) == spanFullDescribe(tree),
               "the retained component tree matches the full tree including its tint hints")
        let patched = decoder.applyPatch(bytes: packet, to: retained)
        retained = patched
        for host in [frame, HostFrame(patched)] {
            let menu = host.hostViews("menu").first
            expect(menu.flatMap { param($0, "tints") } == "#34c759ff\n#34c759ff\n", "keep resolved tints for older hosts")
            expect(menu.flatMap { param($0, "tintNames") } == (named ? "\ngreen\n" : nil),
                   "menu names follow their items and clear when a literal replaces a system colour")
        }
    }
    Runtime.shared.installRootView {
        NavigationStack {
            Text("Page").toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Edit") { Button("Grow", systemImage: "leaf") {}.tint(.green) }
                }
            }
        }
    }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let actions = findParam(HostFrame(mock.lastTree!).root, key: "trailingMenuItems")
    expect(actions?.hasSuffix("\u{1E}green") == true, "a toolbar menu keeps the same system tint")
}
