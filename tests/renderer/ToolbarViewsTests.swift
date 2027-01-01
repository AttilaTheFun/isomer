// A toolbar's views without a `ToolbarItem` around them, and a number a
// format writes in a text.
import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

@MainActor private var edited: [String] = []

@MainActor
func checkToolbarViews(_ mock: MockRenderer) {
    /// The bar's items, as the navigation stack sends them.
    func bar(_ view: some View) -> [String: [String]] {
        Runtime.shared.installRootView { NavigationStack { view } }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        guard let stack = flatNodes(HostFrame(mock.lastTree!).root, where: { param($0, "trailingItems") != nil }).first else { return [:] }
        var found: [String: [String]] = [:]
        for key in ["leading", "trailingItems", "trailingLabels", "trailingSymbols"] {
            found[key] = (param(stack, key) ?? "").isEmpty ? [] : param(stack, key)!.components(separatedBy: "\n")
        }
        return found
    }

    // Each view is an item of its own, a button with a symbol its symbol.
    struct Two: View {
        var body: some View { Button("Third") {}; Button("Fourth") {} }
    }
    let bare = bar(Text("Page").toolbar {
        Button("Undo", systemImage: "arrow.uturn.backward") { edited.append("undo") }
        Button("Redo", systemImage: "arrow.uturn.forward") { edited.append("redo") }
        if edited.isEmpty { Button("Done") { edited.append("done") } }
        if !edited.isEmpty { Button("Never") {} }
        Two()
        Menu("More") { Button("Copy") {} }
    })
    let items = bar(Text("Page").toolbar {
        ToolbarItem { Button("Undo", systemImage: "arrow.uturn.backward") {} }
        ToolbarItem { Button("Redo", systemImage: "arrow.uturn.forward") {} }
        ToolbarItem { Button("Done") {} }
        ToolbarItem { Button("Third") {} }
        ToolbarItem { Button("Fourth") {} }
        ToolbarItem { Menu("More") { Button("Copy") {} } }
    })
    expect(bare == items && bare["trailingItems"]?.count == 6 && bare["leading"] == [],
           "a toolbar's views are an item each, as ToolbarItems of theirs are: \(bare), \(items)")
    expect(bare["trailingSymbols"]?.prefix(2) == ["arrow.uturn.backward", "arrow.uturn.forward"] && bare["trailingLabels"]?.prefix(2) == ["Undo", "Redo"],
           "a button with a symbol shows it, named by its title")

    // A ForEach's views are an item each, and nothing is no item.
    let marks = ["Bold", "Italic", "Underline"]
    let each = bar(Text("Page").toolbar { ForEach(marks, id: \.self) { mark in Button(mark) {} } })
    expect(each["trailingItems"] == marks, "an item for each of a ForEach's: \(each)")
    let none: [String] = [], shown = !edited.isEmpty
    for (name, empty) in [("an if that is false", bar(Text("Page").toolbar { if shown { Button("Never") {} } })),
                          ("an empty ForEach", bar(Text("Page").toolbar { ForEach(none, id: \.self) { Text($0) } }))] {
        expect(empty.values.allSatisfy { $0.isEmpty }, "\(name) adds no item: \(empty)")
    }

    // Their taps are theirs.
    _ = bar(Text("Page").toolbar {
        Button("Undo") { edited.append("undo") }
        Button("Redo") { edited.append("redo") }
    })
    let frame = HostFrame(mock.lastTree!)
    if let edit = flatNodes(frame.root, where: { param($0, "trailingItems") != nil }).first?.edit {
        Runtime.shared.installTreeHandlers(frame.encoder.handlers)
        Runtime.shared.hostViewEvent(id: edit, value: "trailingItem:1")
        Runtime.shared.hostViewEvent(id: edit, value: "trailingItem:0")
    }
    expect(edited == ["redo", "undo"], "each does what it says: \(edited)")

    // `specifier:` writes a number as the format says; what is around it is
    // the literal's, and no markup is read in it.
    let seconds = 3.14159, half: Float = 0.5, count = 7
    Runtime.shared.installRootView {
        VStack {
            Text("\(seconds, specifier: "%.2f") s")
            Text("*\(half, specifier: "%.1f")* of \(count, specifier: "%03lld")")
            Text("\(CGFloat(2), specifier: "%g") by \(UInt8(255), specifier: "%x")")
        }
    }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let page = HostFrame(mock.lastTree!).root
    expect(countFlatTexts(page, "3.14 s") == 1, "two decimals")
    expect(countFlatTexts(page, "0.5 of 007") == 1, "a Float, and an Int with zeros")
    expect(countFlatTexts(page, "2 by ff") == 1, "a CGFloat, and a byte in hexadecimal")
}
