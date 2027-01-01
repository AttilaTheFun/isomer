// A modifier over several views (AroundViews.swift): the views stay the views
// of the stack or the rows of the list they are in, and what the modifier
// does it does for each, or once for them all, as on iOS.
import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI
import Combine

@MainActor
private final class Around: ObservableObject {
    /// How many views the group has, and a value watched beside it.
    @Published var count = 0
    @Published var key = 0
    @Published var shown = false
    var log: [String] = []
}

@MainActor
func checkAroundViews(_ mock: MockRenderer) {
    var round = 0
    func show(_ view: some View) -> HostFrame {
        round += 1
        Runtime.shared.installRootView { view.id("around \(round)") }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        return HostFrame(Runtime.shared.retainedTree ?? mock.lastTree!)
    }
    /// The frames a change asks for, and what its tasks do.
    func settled() -> HostFrame {
        for _ in 0 ..< 2 {
            var n = 0
            while Runtime.shared.wantsFrame && n < 40 { Runtime.shared.renderFrame(); n += 1 }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return HostFrame(Runtime.shared.retainedTree ?? mock.lastTree!)
    }
    func rows(_ frame: HostFrame) -> Int { flatNodes(frame.root) { param($0, "cell") == "row" }.count }

    // Two views in a stack and a list, with every kind of modifier around
    // them: three with the one above, never one of the two on each other.
    let two = Group { Text("One"); Text("Two") }
    func several<V: View>(_ name: String, _ view: V) {
        let stack = flatNodes(show(VStack { Text("Top"); view }).root) { $0.ch.count > 1 }.first?.ch.count ?? 0
        let list = rows(show(List { Text("Top"); view }))
        expect(stack == 3 && list == 3, "\(name) around two views leaves them two: \(stack) in a stack, \(list) in a list")
    }
    struct Padded: ViewModifier { func body(content: Content) -> some View { content.padding(3) } }
    several("nothing", two)
    several("padding", two.padding(3))
    several("a font", two.font(.title))
    several("opacity", two.opacity(0.5))
    several("offset", two.offset(x: 1))
    several("scaleEffect", two.scaleEffect(0.5))
    several("animation", two.animation(.default, value: 1))
    several("transition", two.transition(.opacity))
    several("alignmentGuide", two.alignmentGuide(.leading) { _ in 3 })
    several("gesture", two.gesture(DragGesture()))
    several("onTapGesture", two.onTapGesture {})
    several("buttonStyle", two.buttonStyle(.bordered))
    several("labelStyle", two.labelStyle(.iconOnly))
    several("toggleStyle", two.toggleStyle(.button))
    several("pickerStyle", two.pickerStyle(.segmented))
    several("controlGroupStyle", two.controlGroupStyle(.navigation))
    several("controlSize", two.controlSize(.small))
    several("listRowInsets", two.listRowInsets(EdgeInsets()))
    several("disabled", two.disabled(true))
    several("id", two.id(1))
    several("tag", two.tag(1))
    several("onAppear", two.onAppear {})
    several("onDisappear", two.onDisappear {})
    several("task", two.task {})
    several("onChange", two.onChange(of: 1) {})
    several("sheet", two.sheet(isPresented: .constant(false)) { Text("S") })
    several("alert", two.alert("A", isPresented: .constant(false)) { Button("B") {} })
    several("navigationTitle", two.navigationTitle("T"))
    several("navigationDestination", two.navigationDestination(for: Int.self) { Text("\($0)") })
    several("toolbar", two.toolbar { Button("B") {} })
    several("AnyView", AnyView(two))
    several("a modifier of the app's", two.modifier(Padded()))
    struct Pair: View { var body: some View { Text("One"); Text("Two") } }
    struct Outer: View { var body: some View { Group { Pair() } } }
    several("a view of several's padding", Pair().padding(3))
    several("one's in a view of its own", Outer().task {}.opacity(0.5))
    several("one on another", two.task {}.padding(3).buttonStyle(.bordered).onChange(of: 1) {}.opacity(0.5))

    // An app's view of several under a modifier keeps its state, and reads
    // the environment set around it.
    struct Counting: View {
        @State private var count = 0
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            Text("count \(count) \(enabled ? "on" : "off")")
            Text("More").onTapGesture { count += 1 }
        }
    }
    struct Holding: View {
        @ObservedObject var model: Around
        var body: some View { HStack { Text("key \(model.key)"); Counting().disabled(model.shown).padding(3) } }
    }
    let holding = Around()
    var frame = show(Holding(model: holding))
    for change in [{ flatNodes(frame.root) { $0.tap != nil && findText($0, "More") }.last.map { frame.send($0.tap!) } }, { holding.key += 1 }, { holding.shown = true }] as [() -> Void] {
        change()
        frame = settled()
    }
    expect(frame.shows("count 1 off") && frame.shows("key 1"), "a view of several under a modifier keeps its state")

    // What each does as the group has no view, one, two, one, none and one
    // again, and as a value beside it changes: as measured on iOS 27.2.
    struct Screen<Content: View>: View {
        @ObservedObject var model: Around
        let list: Bool
        let around: (AnyView, Around) -> Content
        var body: some View {
            let group = AnyView(Group { if model.count >= 1 { Text("A") }; if model.count >= 2 { Text("B") } })
            NavigationStack {
                if list {
                    List { Text("First"); around(group, model); Text("Last") }
                } else {
                    VStack { Text("First"); around(group, model); Text("Last") }
                }
            }
        }
    }
    func steps(_ list: Bool, seen: @escaping @MainActor (HostFrame, Around) -> String = { _, model in model.log.joined(separator: " ") },
               _ around: @escaping (AnyView, Around) -> some View) -> [String] {
        let model = Around()
        _ = show(Screen(model: model, list: list, around: around))
        var out = [seen(settled(), model)]
        let changes: [() -> Void] = [
            { model.key += 1 }, { model.count += 1 }, { model.count += 1 }, { model.key += 1 },
            { model.count -= 1 }, { model.count -= 1 }, { model.key += 1 }, { model.count += 1 },
        ]
        for change in changes {
            change()
            out.append(seen(settled(), model))
        }
        return out
    }
    // (On the web's renderer, which says what appears.)
    Renderer.bind(levelsRenderer(keeps: true, SentPatches()))
    defer { Renderer.bind(mock) }
    for list in [true, false] {
        let place = list ? "in a list" : "in a stack"
        var saw = steps(list) { view, model in view.onAppear { model.log.append("on") }.onDisappear { model.log.append("off") } }
        expect(saw == ["", "", "on", "on", "on", "on", "on off", "on off", "on off on"], "they appear together \(place): \(saw)")
        saw = steps(list) { view, model in
            view.task { model.log.append("t"); try? await Task.sleep(nanoseconds: 60_000_000_000); model.log.append("x") }
        }
        expect(saw == ["", "", "t", "t", "t", "t", "t x", "t x", "t x t"], "one task \(place): \(saw)")
        saw = steps(list) { view, model in view.task(id: model.key) { model.log.append("t\(model.key)") } }
        expect(saw == ["", "", "t1", "t1", "t1 t2", "t1 t2", "t1 t2", "t1 t2", "t1 t2 t3"], "one of an id \(place): \(saw)")
        saw = steps(list) { view, model in view.onChange(of: model.key, initial: true) { model.log.append("c\(model.key)") } }
        expect(saw == ["", "c1", "c1 c1", "c1 c1", "c1 c1 c2", "c1 c1 c2", "c1 c1 c2", "c1 c1 c2 c3", "c1 c1 c2 c3 c3"],
               "a change once, with no view too \(place): \(saw)")
        saw = steps(list, seen: { frame, _ in
            flatNodes(frame.root) { param($0, "title") == "Title" }.isEmpty ? "-" : "Title"
        }) { view, _ in view.navigationTitle("Title") }
        expect(saw == ["-", "-", "Title", "Title", "Title", "Title", "-", "-", "Title"], "a title while there is a view \(place): \(saw)")

        // Away and back with another value, it has nothing to report.
        struct Away<Content: View>: View {
            @ObservedObject var model: Around
            let content: Content
            var body: some View { VStack { Text("Here"); if model.shown { content } } }
        }
        let away = Around()
        away.shown = true
        _ = show(Away(model: away, content: Screen(model: away, list: list) { view, model in
            view.onChange(of: model.key) { model.log.append("c\(model.key)") }
        }))
        for change in [{ away.key = 1 }, { away.shown = false }, { away.key = 2 }, { away.shown = true }, { away.key = 3 }] {
            change()
            _ = settled()
        }
        expect(away.log == ["c1", "c3"], "a value is forgotten with its screen \(place): \(away.log)")

        // A sheet: shown once, with the styles around it, and it stays as a
        // view more comes.
        let model = Around()
        _ = show(Screen(model: model, list: list) { view, model in
            view.sheet(isPresented: Binding(get: { model.shown }, set: { model.shown = $0 })) {
                Text("Shown").onAppear { model.log.append("shown") }.onDisappear { model.log.append("gone") }
            }.buttonStyle(.bordered)
        })
        model.shown = true
        expect(!settled().shows("Shown"), "no sheet without a view \(place)")
        model.count = 1
        _ = settled()
        model.count = 2
        let frame = settled()
        expect(flatNodes(frame.root) { $0.v == "Shown" }.count == 1 && model.log == ["shown"], "one sheet \(place): \(model.log)")
        model.shown = false
        _ = settled()
        expect(model.log == ["shown", "gone"], "which goes \(place): \(model.log)")
    }
}

/// What is around all a container shows, as its views come and go (none, one,
/// two, one, none, two): a scroll view's and a sheet's is there from the
/// start, a window's and a stack's goes by the views. As measured on iOS 27.2.
private struct Comings: View {
    @ObservedObject var model: Around
    let sent: PassthroughSubject<Int, Never>
    var body: some View {
        Group { if model.count > 0 { Text("A") }; if model.count > 1 { Text("B") } }
            .onAppear { model.log.append("on") }
            .onDisappear { model.log.append("off") }
            .task { model.log.append("task"); try? await Task.sleep(nanoseconds: 60_000_000_000); model.log.append("ended") }
            .onOpenURL { _ in model.log.append("url") }
            .onReceive(sent) { model.log.append("received \($0)") }
            .onChange(of: 1, initial: true) { model.log.append("change") }
    }
}

private struct Shower<Content: View>: View {
    let content: Content
    var covers = false
    @State private var shown = true
    var body: some View {
        if covers {
            Text("Under").fullScreenCover(isPresented: $shown) { content }
        } else {
            Text("Under").sheet(isPresented: $shown) { content }
        }
    }
}

@MainActor
func checkAroundWholeContent(_ mock: MockRenderer) {
    Renderer.bind(levelsRenderer(keeps: true, SentPatches()))
    defer { Renderer.bind(mock) }
    func settle() {
        for _ in 0 ..< 2 {
            var n = 0
            while Runtime.shared.wantsFrame && n < 40 { Runtime.shared.renderFrame(); n += 1 }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }
    func seen(_ name: String, _ make: (Comings) -> AnyView) -> [String] {
        let model = Around(), sent = PassthroughSubject<Int, Never>()
        let view = make(Comings(model: model, sent: sent))
        // (Its own `.id` would be around it as one view.)
        Runtime.shared.installRootView { name == "a window" ? AnyView(view) : AnyView(view.id("whole \(name)")) }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        settle()
        var out: [String] = []
        func note() { out.append(model.log.sorted().joined(separator: " ")); model.log = [] }
        note()
        sent.send(7)
        Runtime.shared.openURL(external: "isomer-tests://whole")
        settle()
        note()
        for count in [1, 2, 1, 0, 2] { model.count = count; settle(); note() }
        return out
    }
    let begins = "change on task", ends = "ended off", heard = "received 7 url"
    let byViews = ["", heard, begins, "", "", ends, begins], whole = [begins, heard, "", "", "", "", ""]
    let places: [(String, [String], (Comings) -> AnyView)] = [
        ("a window", byViews, { view in AnyView(view) }),
        ("a navigation stack", byViews, { view in AnyView(NavigationStack { view }) }),
        ("a stack", byViews, { view in AnyView(VStack { view }) }),
        ("a list", byViews, { view in AnyView(List { Text("x"); view }) }),
        ("a scroll view beside another", byViews, { view in AnyView(ScrollView { Text("x"); view }) }),
        ("a scroll view", whole, { view in AnyView(ScrollView { view }) }),
        ("a sideways scroll view", whole, { view in AnyView(ScrollView(.horizontal) { view }) }),
        ("a styled one in a scroll view", whole, { view in AnyView(ScrollView { view.font(.title).buttonStyle(.bordered) }) }),
        ("a sheet", whole, { view in AnyView(Shower(content: view)) }),
        ("an overlay", whole, { view in AnyView(Color.clear.overlay { view }) }),
        ("a styled one in an overlay", whole, { view in AnyView(Color.clear.overlay(alignment: .top) { view.font(.title) }) }),
        ("a background", whole, { view in AnyView(Color.clear.background { view }) }),
        ("a mask", whole, { view in AnyView(Color.red.mask { view }) }),
        ("a tab", byViews, { view in AnyView(TabView { Tab("One", systemImage: "star") { view } }) }),
        ("an overlay beside another", byViews, { view in AnyView(Color.clear.overlay { Text("x"); view }) }),
        ("a cover", whole, { view in AnyView(Shower(content: view, covers: true)) }),
    ]
    for (name, wanted, make) in places {
        let got = seen(name, make)
        expect(got == wanted, "what is around all of \(name) (got \(got))")
    }
}

/// A view that comes to no view, to one or to two, by a model of its own.
@MainActor
private struct Several: View {
    @ObservedObject var model: Around
    var body: some View {
        if model.count > 0 { Text("First \(model.key)") }
        if model.count > 1 { Text("Second") }
    }
}

private struct SeveralRows: View {
    @ObservedObject var rows: SeveralModels
    var body: some View {
        VStack {
            Text("Top")
            ForEach(rows.shown, id: \.self) { row in HStack { Text("Row"); Several(model: rows.models[row]) } }
        }
    }
}

@MainActor
private final class SeveralModels: ObservableObject {
    let models = (0 ..< 1000).map { _ in Around() }
    @Published var shown: [Int] = []
}

/// The views kept in mind as several go with them: a thousand rows come and
/// go, and what a gone one observed asks for nothing, a living one's still
/// does, in a row that was reused meanwhile too.
@MainActor
func checkViewsOfSeveralGone(_ mock: MockRenderer) {
    Renderer.bind(levelsRenderer(keeps: true, SentPatches()))
    defer { Renderer.bind(mock) }
    let runtime = Runtime.shared
    func settle() { var n = 0; while runtime.wantsFrame && n < 40 { runtime.renderFrame(); n += 1 } }
    func shows(_ text: String) -> Bool { findTextInTree(runtime.retainedTree!, text) }
    let rows = SeveralModels()
    runtime.installRootView { SeveralRows(rows: rows).id("several gone") }
    runtime.start(host: StubHost(), width: 390, height: 844)
    settle()
    let before = runtime.severalViewPaths.count
    for start in stride(from: 1, to: 1000, by: 111) {
        rows.shown = [0] + Array(start ..< min(start + 111, 1000))
        settle()
        expect(runtime.severalViewPaths.count == before + rows.shown.count, "the rows there are kept in mind (\(runtime.severalViewPaths.count - before) of \(rows.shown.count))")
    }
    rows.shown = [0]
    settle()
    expect(runtime.severalViewPaths.count == before + 1, "and no row that went (\(runtime.severalViewPaths.count - before) of 1)")
    rows.models[500].count = 2
    expect(!runtime.wantsFrame, "a gone row's model asks for no frame")
    rows.models[0].count = 2
    settle()
    expect(shows("First 0") && shows("Second"), "a living row's does, reused as the others went")
    rows.models[0].count = 1
    settle()
    expect(shows("First 0") && !shows("Second") && runtime.severalViewPaths.count == before, "one view again, it has a place of its own")
    rows.models[0].key = 7
    settle()
    expect(shows("First 7"), "and follows its model there")
    rows.models[0].count = 0
    settle()
    rows.shown = []
    settle()
    expect(!shows("First 7") && runtime.severalViewPaths.count == before, "none, and then gone")
    rows.models[0].count = 1
    expect(!runtime.wantsFrame, "what it observed asks for nothing now")
}
