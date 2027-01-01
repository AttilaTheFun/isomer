// How much a frame does over again, counted: what was built, looked into and
// asked about, which is the same on every machine however busy (a time isn't).
import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

@MainActor private var ticks = 0
/// What row 3 of a list is given, by what gives it.
@MainActor private var given: [String: String] = [:]
/// The states of the rows, to write from outside them.
@MainActor private var counts: [Int: Binding<Int>] = [:]

private struct MarkKey: EnvironmentKey { static let defaultValue = "" }
extension EnvironmentValues {
    fileprivate var mark: String {
        get { self[MarkKey.self] }
        set { self[MarkKey.self] = newValue }
    }
}

@MainActor
func checkFrameWork(_ mock: MockRenderer) {
    let runtime = Runtime.shared
    let verified = runtime.verifyPartialFrames
    runtime.verifyPartialFrames = false
    defer { runtime.verifyPartialFrames = verified }
    func show(_ view: some View, width: Double = 390) {
        runtime.installRootView { view }
        runtime.start(host: StubHost(), width: width, height: 844)
        settle()
    }
    func settle() { var n = 0; while runtime.wantsFrame && n < 40 { runtime.renderFrame(); n += 1 } }
    /// And what slides has slid.
    func slid() { for _ in 0 ..< 10 { stubHostNow += 0.2; settle() } }
    var tree = { mock.lastTree! }
    func shows(_ text: String) -> Bool { countFlatTexts(HostFrame(tree()).root, text) == 1 }
    /// A whole frame, with something else in it changed.
    func wholeFrame() {
        ticks += 1
        runtime.setNeedsRender()
        runtime.renderFrame()
    }

    // No other app view surrounds this view. The split contents have no
    // rebuild site of their own, but a write must still refresh both labels.
    struct Loose: View {
        @State var number = 1
        var body: some View {
            let _ = { counts[-4] = $number }()
            Text("Left \(number)")
            Text("Right \(number)")
        }
    }
    do {
        let saved = runtime.partialFramesEnabled
        defer {
            runtime.partialFramesEnabled = saved
            counts[-4] = nil
        }
        for partial in [true, false] {
            runtime.partialFramesEnabled = partial
            show(VStack { Loose().frame(width: 114) })
            expect(shows("Left 1") && shows("Right 1"), "the two views start together")
            for k in [2, 8, 1] {
                counts[-4]?.wrappedValue = k
                settle()
                expect(shows("Left \(k)") && shows("Right \(k)"),
                       "state in a split body without a parent, value \(k), partial \(partial)")
            }
        }
    }

    // Compare with and without an enclosing app view. The binding's
    // state lives on a sibling which only passes it through, never reads it.
    do {
        struct CountSource: View {
            @State var count = 1
            var body: some View {
                counts[-5] = $count
                return Text("Source")
            }
        }
        struct BoundPair: View {
            @Binding var count: Int
            var body: some View {
                Text("Binding A \(count)")
                Text("Binding B \(count)")
            }
        }
        struct NestedPair: View {
            var body: some View {
                Loose().frame(height: 40)
                Text("Outer second")
            }
        }
        struct WrappedPair: View {
            var body: some View {
                VStack { NestedPair().frame(width: 114) }
            }
        }
        @available(macOS 14.0, iOS 17.0, *)
        struct ObservedPair: View {
            let model: ReuseModel
            var body: some View {
                Text("A \(model.label)")
                Text("B \(model.label)")
            }
        }
        let saved = runtime.partialFramesEnabled
        let reuseAtStart = runtime.subtreeReuseEnabled
        defer {
            runtime.partialFramesEnabled = saved
            runtime.subtreeReuseEnabled = reuseAtStart
            counts[-4] = nil
            counts[-5] = nil
        }
        func check(_ sample: String, _ value: String, _ valid: Bool) {
            expect(valid, "\(sample) \(value), partial \(runtime.partialFramesEnabled), reuse \(runtime.subtreeReuseEnabled)")
        }
        for reuse in [true, false] {
            runtime.subtreeReuseEnabled = reuse
            for partial in [true, false] {
                runtime.partialFramesEnabled = partial
                let relay = Binding<Int>(get: { counts[-5]?.wrappedValue ?? -9 },
                                         set: { counts[-5]?.wrappedValue = $0 })
                for framed in [true, false] {
                    counts[-5] = nil
                    if framed {
                        show(VStack {
                            CountSource()
                            BoundPair(count: relay).frame(width: 98)
                        })
                    } else {
                        show(VStack {
                            CountSource()
                            BoundPair(count: relay)
                        })
                    }
                    expect(shows("Source") && shows("Binding A 1") && shows("Binding B 1"), "bound split initial")
                    for n in [3, 5, 1] {
                        relay.wrappedValue = n
                        settle()
                        check(framed ? "binding" : "unframed binding", String(n),
                              shows("Binding A \(n)") && shows("Binding B \(n)"))
                    }
                }
                for wrapped in [false, true] {
                    counts[-4] = nil
                    if wrapped { show(WrappedPair()) }
                    else { show(VStack { NestedPair().frame(width: 114) }) }
                    expect(shows("Left 1") && shows("Right 1") && shows("Outer second"), "nested initial")
                    for n in [3, 5, 1] {
                        counts[-4]?.wrappedValue = n
                        settle()
                        check(wrapped ? "parent" : "nested", String(n),
                               shows("Left \(n)") && shows("Right \(n)") && shows("Outer second"))
                    }
                }
                if #available(macOS 14.0, iOS 17.0, *) {
                    let m = ReuseModel()
                    show(VStack { ObservedPair(model: m).frame(width: 105) })
                    expect(shows("A a") && shows("B a"), "observable initial")
                    for s in ["b", "c", "a"] {
                        m.label = s
                        settle()
                        check("observable", s, shows("A \(s)") && shows("B \(s)"))
                    }
                    show(Text("Independent"))
                    m.label = "detached"
                    if partial && reuse { expect(!runtime.wantsFrame, "removed split reader has no active site") }
                    settle()
                    expect(shows("Independent") && !shows("A detached"), "the reader stays removed")
                }
            }
        }
    }

    // What an app's own modifier is around is last frame's, though the
    // modifier itself holds a closure and is built again.
    struct Marked: ViewModifier {
        let action: () -> Void
        func body(content: Content) -> some View { content.onTapGesture { action() } }
    }
    struct Modified: View {
        var body: some View {
            VStack {
                Text("Tick \(ticks)")
                ForEach(0 ..< 20) { row in Text("Modified \(row)").modifier(Marked(action: {})) }
            }
        }
    }
    show(Modified())
    let reused = runtime.reusedSubtrees
    wholeFrame()
    let modified = HostFrame(tree()).root
    expect(countFlatTexts(modified, "Tick \(ticks)") == 1 && countFlatTexts(modified, "Modified 19") == 1,
           "the frame shows what changed, and the modified views beside it")
    expect(runtime.reusedSubtrees - reused >= 20,
           "what an app's modifier is around is kept from the frame before (\(runtime.reusedSubtrees - reused) of 20)")

    // A row that sets an accessibility attribute to a value is the same row
    // the next frame; one that sets another is not.
    struct Row: View {
        let row: Int
        var body: some View { Text("Row \(row)") }
    }
    struct Rows: View {
        var identifier = "row"
        var body: some View {
            List {
                Text("Tick \(ticks)")
                ForEach(0 ..< 20) { row in
                    Row(row: row).accessibilityIdentifier("\(identifier)-\(row)").accessibilityLabel(row == 3 ? "Tick \(ticks)" : "Row")
                }
            }
        }
    }
    show(Rows())
    let builds = runtime.frameStats.built
    wholeFrame()
    expect(builds > 40 && runtime.frameStats.built < 8,
           "rows with an identifier and a label aren't built again (\(runtime.frameStats.built) views, \(builds) at first)")
    let labels = flatNodes(HostFrame(tree()).root) { param($0, "a11yLabel") != nil }.map { param($0, "a11yLabel")! }
    expect(labels.filter { $0 == "Tick \(ticks)" }.count == 1 && labels.filter { $0 == "Row" }.count == 19,
           "but one whose label changed is: \(labels)")

    // A row kept shows each thing that changes about it, alone: an attribute
    // of its accessibility, what it reads of its environment, its state, and
    // what it is made with. The other rows are kept.
    struct Changing: View {
        let row: Int
        var words = ""
        @Environment(\.mark) private var mark
        @State private var count = 0
        var body: some View {
            counts[row] = $count
            return Text("Row \(row) \(words)\(mark)\(count)")
        }
    }
    struct ChangingRows: View {
        var body: some View {
            List {
                Text("Tick \(ticks)")
                ForEach(0 ..< 20) { row in
                    let given = row == 3 ? given : [:]
                    Changing(row: row, words: given["words"] ?? "")
                        .accessibilityIdentifier(given["a11yId"] ?? "id")
                        .accessibilityLabel(given["a11yLabel"] ?? "label")
                        .accessibilityHint(given["a11yHint"] ?? "hint")
                        .accessibilityValue(given["a11yValue"] ?? "value")
                        .accessibilityHidden(given["a11yHidden"] != nil)
                        .environment(\.mark, given["mark"] ?? "")
                }
            }
        }
    }
    show(ChangingRows())
    for key in ["a11yId", "a11yLabel", "a11yHint", "a11yValue", "a11yHidden"] {
        for value in key == "a11yHidden" ? ["1", nil] : ["new", "newer", nil] {
            given[key] = value
            wholeFrame()
            let found = allParams(HostFrame(tree()).root, key: key)
            expect(found.filter { $0 == value }.count == (value == nil ? 0 : 1) && !found.contains("new") == (value != "new")
                       && found.count == (key == "a11yHidden" ? (value == nil ? 0 : 1) : 20),
                   "a kept row's \(key) alone changes to \(value ?? "what it was"): \(found)")
            expect(runtime.frameStats.built < 16, "and its neighbours are kept (\(runtime.frameStats.built) built)")
        }
    }
    given["mark"] = "marked "
    wholeFrame()
    expect(shows("Row 3 marked 0") && shows("Row 4 0") && runtime.frameStats.built < 16, "a kept row shows its environment's change")
    given["words"] = "said "
    wholeFrame()
    expect(shows("Row 3 said marked 0") && runtime.frameStats.built < 16, "and what it is made with")
    counts[3]?.wrappedValue = 7
    wholeFrame()
    expect(shows("Row 3 said marked 7") && shows("Row 4 0") && runtime.frameStats.built < 16, "and its state, in a whole frame")
    counts[3]?.wrappedValue = 8
    settle()
    expect(shows("Row 3 said marked 8") && shows("Row 4 0"), "and in a frame of its own")
    given = [:]

    // The rows of a list have one environment: it is compared with the last
    // frame's once, whether it is another or not.
    struct InOne: View {
        var body: some View {
            List { ForEach(0 ..< 20) { Changing(row: $0).accessibilityIdentifier("id") } }
                .environment(\.mark, given["mark"] ?? "")
        }
    }
    show(InOne())
    for mark in ["marked ", nil] {
        given["mark"] = mark
        let compared = runtime.environmentsCompared
        wholeFrame()
        expect(shows("Row 3 \(mark ?? "")0") && shows("Row 19 \(mark ?? "")0"), "every row has its list's environment")
        expect(runtime.environmentsCompared - compared < 8, "which is compared once (\(runtime.environmentsCompared - compared) times)")
    }

    // Whether something in a view stretches is found once a pass, however
    // many stacks the view is in.
    struct Nested: View {
        let depth: Int
        var body: some View {
            if depth == 0 {
                HStack { Text("Deep"); Text("er") }
            } else {
                VStack { HStack { AnyView(Nested(depth: depth - 1)) } }
            }
        }
    }
    func lookedInto(_ depth: Int) -> Int {
        let drawing = LayingOutMockRenderer()
        Renderer.bind(drawing)
        defer { Renderer.bind(mock) }
        let start = _layoutCounts.lookedInto
        show(Nested(depth: depth).id("nested \(depth)"))
        return _layoutCounts.lookedInto - start
    }
    let shallow = lookedInto(5), deep = lookedInto(20)
    expect(deep <= shallow * 5, "four times as deep is four times the work: \(shallow) looked into, \(deep)")

    // The views of a hidden sidebar, or of a tab not shown, keep their
    // state and cost a frame one look for them all; what changes about them
    // meanwhile is there when they are shown.
    struct Kept: View {
        let row: Int
        var words = ""
        @State private var count = 0
        var body: some View {
            counts[row] = $count
            return Text("Kept \(row) \(words)\(count)")
        }
    }
    struct Split: View {
        @State private var column = NavigationSplitViewColumn.sidebar
        var body: some View {
            NavigationSplitView(preferredCompactColumn: $column) {
                List {
                    Button("Hide") { column = .detail }
                    ForEach(0 ..< 100) { Kept(row: $0, words: $0 == 3 ? given["words"] ?? "" : "").accessibilityIdentifier("kept") }
                }
            } detail: {
                VStack { Text("Tick \(ticks)"); Button("Show") { column = .sidebar } }
            }
        }
    }
    struct Tabs: View {
        @State private var tab = 0
        var body: some View {
            TabView(selection: $tab) {
                VStack {
                    Button("Hide") { tab = 1 }
                    ForEach(0 ..< 100) { Kept(row: $0, words: $0 == 3 ? given["words"] ?? "" : "").accessibilityIdentifier("kept") }
                }
                .tabItem { Text("Rows") }.tag(0)
                VStack { Text("Tick \(ticks)"); Button("Show") { tab = 0 } }
                    .tabItem { Text("Other") }.tag(1)
            }
        }
    }
    func hides(_ what: String, _ view: some View) {
        show(Text("Nothing"))
        let others = runtime.stateOwnerCount
        given = [:]
        show(view)
        counts[2]?.wrappedValue = 5
        settle()
        expect(shows("Kept 2 5") && shows("Kept 3 0"), "\(what)'s rows")
        expect(HostFrame(tree()).tap("Hide"), "a button hides \(what)")
        slid()
        wholeFrame()
        wholeFrame()
        expect(!shows("Kept 4 0") && runtime.stateOwnerCount - others > 20 && runtime.ownersAsked < 12,
               "\(what)'s views are asked about at once: \(runtime.ownersAsked) asked about, of \(runtime.stateOwnerCount) that keep state")
        counts[4]?.wrappedValue = 6
        settle()
        given["words"] = "said "
        wholeFrame()
        expect(HostFrame(tree()).tap("Show"), "a button shows \(what)")
        slid()
        expect(shows("Kept 2 5") && shows("Kept 3 said 0") && shows("Kept 4 6") && shows("Kept 5 0"),
               "\(what) is shown with its state, and what changed while it was hidden")
        show(Text("Something else"))
        expect(runtime.stateOwnerCount <= others, "their state goes with \(what): \(runtime.stateOwnerCount) left, \(others) before")
        given = [:]
    }
    // (Where Isomer draws the navigation: a host with split views of its own
    // has every column built, hidden or not.)
    let drawing = LayingOutMockRenderer()
    Renderer.bind(drawing)
    tree = { drawing.lastTree! }
    hides("a hidden sidebar", Split())
    Renderer.bind(mock)
    tree = { mock.lastTree! }
    hides("a hidden tab", Tabs())
}
