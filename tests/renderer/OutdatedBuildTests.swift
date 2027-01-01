// A view kept for reuse is its latest build, never an older one. A frame
// that builds only the views whose state changed lets no kept view go by
// itself (Reuse.swift, `endReuseFrame`), so a build that can't be kept has to
// take the older one's place, or the view given its old inputs again shows
// what it was then.
import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

@MainActor private var step: Binding<Int>?
@MainActor private var count: Binding<Int>?
@MainActor private var shared: Binding<Int>?

/// Its state, and what makes a build of it one that isn't kept.
private struct Part: View {
    enum Kind: String, CaseIterable { case compares, closure, volatile, several }
    let kind: Kind
    var on = false
    var action: (() -> Void)?
    @State private var number = 0

    var body: some View {
        let _ = (count = $number)
        Text("Number \(number)")
        if on, kind == .several { Text("Second") }
        // (A menu reads runtime state as it builds: nothing around it is kept.)
        if on, kind == .volatile { Menu("More") { Button("Copy") {} } }
    }
}

/// A view without state of its own, around one with some.
private struct Around: View {
    var body: some View { VStack { Part(kind: .compares) } }
}

private struct Reader: View {
    @Binding var value: Int
    var body: some View { Text("Value \(value)") }
}

private struct Screen<Content: View>: View {
    @ViewBuilder let content: (Int) -> Content
    @State private var now = 0
    var body: some View {
        let _ = (step = $now)
        VStack {
            Text("Step \(now)")
            content(now)
        }
    }
}

private struct Owner<Content: View>: View {
    @ViewBuilder let content: (Binding<Int>) -> Content
    @State private var value = 0
    var body: some View {
        let _ = (shared = $value)
        VStack { content($value) }
    }
}

@MainActor
func checkOutdatedBuilds(_ mock: MockRenderer) {
    let runtime = Runtime.shared
    let verified = runtime.verifyPartialFrames, partial = runtime.partialFramesEnabled, reuse = runtime.subtreeReuseEnabled
    defer {
        runtime.verifyPartialFrames = verified
        runtime.partialFramesEnabled = partial
        runtime.subtreeReuseEnabled = reuse
        step = nil
        count = nil
        shared = nil
    }
    runtime.verifyPartialFrames = false
    runtime.subtreeReuseEnabled = true
    func settle() { var n = 0; while runtime.wantsFrame && n < 40 { runtime.renderFrame(); n += 1 } }
    /// (`name`: another view each time, with no state of the one before.)
    func show(_ name: String, _ view: some View) {
        runtime.installRootView { view.id(name) }
        runtime.start(host: StubHost(), width: 390, height: 844)
        settle()
    }
    func shows(_ text: String) -> Bool { countFlatTexts(HostFrame(mock.lastTree!).root, text) == 1 }
    /// What `change` writes, in one frame; whether it was built in place.
    func frame(_ change: () -> Void) -> Bool {
        let before = runtime.partialFrameCount
        change()
        settle()
        return runtime.partialFrameCount > before
    }

    for inPlace in [true, false] {
        runtime.partialFramesEnabled = inPlace
        for kind in Part.Kind.allCases {
            let name = "\(kind.rawValue), in place \(inPlace)"
            show(name, VStack {
                Text("Beside")
                Screen { now in Part(kind: kind, on: now == 1, action: now == 1 && kind == .closure ? {} : nil) }
            })
            expect(shows("Number 0"), "\(name): built and kept")
            // Its state changes as its inputs do, in a build that isn't kept.
            let first = frame { count?.wrappedValue = 7; step?.wrappedValue = 1 }
            expect(shows("Step 1") && shows("Number 7"), "\(name): built again")
            // The inputs it was kept with.
            let second = frame { step?.wrappedValue = 2 }
            expect(shows("Step 2") && shows("Number 7"), "\(name): given its first inputs again it shows its latest state")
            expect(first == inPlace && second == inPlace, "\(name): frames built in place \(first), \(second)")
        }
        // Gone, and back.
        show("gone \(inPlace)", VStack {
            Text("Beside")
            Screen { now in if now != 1 { Around() } }
        })
        var partials = [Bool]()
        partials.append(frame { count?.wrappedValue = 5 })
        expect(shows("Number 5"), "gone and back, in place \(inPlace): its state")
        partials.append(frame { step?.wrappedValue = 1 })
        expect(!shows("Number 5"), "gone and back, in place \(inPlace): gone")
        partials.append(frame { step?.wrappedValue = 2 })
        expect(shows("Number 0"), "gone and back, in place \(inPlace): it starts afresh")
        show("reader \(inPlace)", VStack {
            Text("Beside")
            Owner { value in Screen { now in if now != 1 { Reader(value: value) } } }
        })
        expect(shows("Value 0"), "a binding's reader, in place \(inPlace): first")
        partials.append(frame { step?.wrappedValue = 1 })
        partials.append(frame { shared?.wrappedValue = 9 })
        partials.append(frame { step?.wrappedValue = 2 })
        expect(shows("Value 9"), "a binding's reader, in place \(inPlace): what was written while it was gone")
        expect(partials == Array(repeating: inPlace, count: 6), "gone and back, in place \(inPlace): frames built in place \(partials)")
    }
}
