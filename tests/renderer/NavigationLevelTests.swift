// A navigation stack's levels under the top kept alive (NavigationLevels.swift),
// on a host that says it keeps them (`TreeRenderer.keepsNavigationLevels`):
// a pop takes the level back as it was kept (the same nodes, no row built,
// a patch that only moves it), a hidden level's chrome never reaches the
// bar, its appearances and tasks end on the push and start again on the
// pop, a change under or around it while pushed reaches it, the stack keeps
// only the nearest levels, and a host that doesn't say so gets the tree it
// always had. Every level taken as kept is checked against a fresh build
// (`verifyNavigationLevels`, on for the whole suite).

import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import Observation
import IsomerSwiftUI

/// The patches a renderer sends, by frame.
final class SentPatches: @unchecked Sendable {
    var all: [[UInt8]] = []
}

/// A web host's renderer (it fires the appearances itself), keeping
/// navigation levels or not, its patches collected.
@MainActor
func levelsRenderer(keeps: Bool, _ sent: SentPatches) -> DOMRenderer {
    let renderer = DOMRenderer(send: { sent.all.append($0) })
    renderer.keepsNavigationLevels = keeps
    return renderer
}

/// Frames until none is asked for (no whole frame asked for: a push or a
/// pop builds as a host's event does).
@MainActor
func settleLevels() {
    var n = 0
    while Runtime.shared.wantsFrame && n < 40 {
        Runtime.shared.renderFrame()
        n += 1
    }
}

/// The tree as a host shows it: a stack's hidden levels left out.
func shownDescribe(_ tree: RenderNode) -> String {
    let encoder = FlatTreeEncoder()
    encoder.showsHiddenNavigationLevels = false
    var buffer = ByteBuffer(bytes: encoder.encode(root: tree))
    func describe(_ n: IsoFlat_Node) -> String { "[" + spanDescribe(n) + n.ch.map(describe).joined() + "]" }
    return describe(getRoot(byteBuffer: &buffer) as IsoFlat_Node)
}

func shownBytes(_ tree: RenderNode) -> [UInt8] {
    let encoder = FlatTreeEncoder()
    encoder.showsHiddenNavigationLevels = false
    return encoder.encode(root: tree)
}

/// Whether any node a patch sends names hidden levels.
func patchNamesHiddenLevels(_ bytes: [UInt8]) -> Bool {
    var buffer = ByteBuffer(bytes: bytes)
    let patch = getRoot(byteBuffer: &buffer) as IsoFlat_Patch
    func names(_ n: IsoFlat_Node) -> Bool {
        if n.params.contains(where: { $0.key == "hiddenLevels" || $0.key == "hiddenKeys" }) { return true }
        for i in 0..<n.ch.count where names(n.ch[i]) { return true }
        return false
    }
    for index in 0..<patch.ops.count {
        let op = patch.ops[index]
        if let node = op.node, names(node) { return true }
        for i in 0..<op.inserts.count where names(op.inserts[i]) { return true }
    }
    return false
}

/// Whether any node a patch sends has the text.
func patchSendsText(_ bytes: [UInt8], _ text: String) -> Bool {
    var buffer = ByteBuffer(bytes: bytes)
    let patch = getRoot(byteBuffer: &buffer) as IsoFlat_Patch
    for index in 0..<patch.ops.count {
        let op = patch.ops[index]
        if let node = op.node, findText(node, text) { return true }
        for i in 0..<op.inserts.count where findText(op.inserts[i], text) { return true }
    }
    return false
}

/// Whether a patch only moves and re-describes nodes: no node sent whole.
func patchOnlyMoves(_ bytes: [UInt8]) -> Bool {
    var buffer = ByteBuffer(bytes: bytes)
    let patch = getRoot(byteBuffer: &buffer) as IsoFlat_Patch
    for index in 0..<patch.ops.count {
        let op = patch.ops[index]
        if op.inserts.count > 0 { return false }
        if op.order.count == 0 && !op.attrsOnly { return false }
    }
    return true
}

// MARK: - Screens

nonisolated(unsafe) var levelRowBuilds = 0
nonisolated(unsafe) var levelsPath: Binding<[Int]>?

/// A row that counts its builds (not the verify mode's fresh ones).
struct LevelRow: View {
    let index: Int
    var body: some View {
        let _ = Runtime.shared.verifyingNavigationLevel ? () : (levelRowBuilds += 1)
        Text("Contact \(index)")
    }
}

/// A long list at the root whose rows push a detail.
struct LevelsListScreen: View {
    @State private var path: [Int] = []
    var body: some View {
        let _ = (levelsPath = $path)
        NavigationStack(path: $path) {
            List(0..<1000, id: \.self) { index in
                NavigationLink(value: index) { LevelRow(index: index) }
            }
            .navigationTitle("Contacts")
            .navigationDestination(for: Int.self) { LevelDetail(index: $0) }
        }
    }
}

struct LevelDetail: View {
    let index: Int
    var body: some View {
        Text("Detail \(index)").navigationTitle("Detail \(index)")
    }
}

// MARK: - Checks

@MainActor
func checkNavigationLevels(_ mock: MockRenderer) {
    checkValueInsertedUnderEditor()
    checkValueReplacedAtSameDepth()
    checkExplicitOwnerIdentity()
    checkStandaloneLinks(mock)
    checkDestinationAfterPop()
    checkActivePathReplacement()
    checkDestinationPrecedence()
    checkTypedDestinations()
    checkRemovedDestinations()
    checkInlineValueLink()
    checkBoundInlineReplacement()
    checkInlineEditor()
    checkAdoptedPath()
    checkConditionalPathReads()
    checkShiftedHeading()
    checkLevelKeptAcrossPop()
    checkLevelChromeHidden()
    checkLevelAppearances()
    checkLevelModelChanges()
    checkLevelDeepStack()
    checkLevelDeepStackOnCompose()
    checkLevelsUndeclaredHost()
    checkRegistrationsFollowState()
    Renderer.bind(mock)
}

/// A 1000-row list at the root, its host showing rows 300–310; a row
/// pushed and popped: the level is kept hidden under the pushed screen, and
/// the pop takes it back as it was: the same node, no row built, the rows
/// built as before, a patch that only moves it, and the patches applied
/// equal to a whole encode; the host's report of the same rows then builds
/// nothing.
@MainActor
func checkLevelKeptAcrossPop() {
    let sent = SentPatches()
    Renderer.bind(levelsRenderer(keeps: true, sent))
    levelsPath = nil
    Runtime.shared.installRootView { LevelsListScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    settleLevels()
    var root: PatchNode?
    for bytes in sent.all { _ = applySpanPatch(bytes, into: &root) }
    guard let tree = Runtime.shared.retainedTree else { return expect(false, "levels: a tree") }
    let encoder = FlatTreeEncoder()
    var buffer = ByteBuffer(bytes: encoder.encode(root: tree))
    guard let window = findParam(getRoot(byteBuffer: &buffer) as IsoFlat_Node, key: "window") else {
        return expect(false, "levels: the list names its window")
    }
    Runtime.shared.installTreeHandlers(encoder.handlers)
    Runtime.shared.hostViewEvent(id: window, value: "300,310,1000")
    settleLevels()
    root = nil
    for bytes in sent.all { _ = applySpanPatch(bytes, into: &root) }
    guard let before = _navigationStackLevels(in: Runtime.shared.retainedTree!),
          let rowsBefore = spanListColumn(Runtime.shared.retainedTree!).map(drawnRows) else {
        return expect(false, "levels: the stack and its list")
    }
    let level0 = before.top
    expect(rowsBefore.count == 1000 && !rowsBefore[305].placeholder, "levels: the rows the host shows are built")
    expect(before.hidden.isEmpty && before.params["hiddenLevels"] == nil, "levels: at the root, nothing is hidden")

    // The push: the root kept hidden under the detail, as it was.
    guard let path = levelsPath else { return expect(false, "levels: the stack's path") }
    var count = sent.all.count
    path.wrappedValue = [305]
    settleLevels()
    for bytes in sent.all[count...] { _ = applySpanPatch(bytes, into: &root) }
    let pushBytes = sent.all[count...].reduce(0) { $0 + $1.count }
    expect(!sent.all[count...].contains { patchSendsText($0, "Contact 305") }, "levels: the push sends nothing of the root again")
    guard let pushed = _navigationStackLevels(in: Runtime.shared.retainedTree!) else { return expect(false, "levels: pushed stack") }
    expect(pushed.hidden.count == 1 && pushed.hidden[0] === level0, "levels: the root is kept hidden under the pushed screen, the same node")
    expect(pushed.params["hiddenLevels"] == "1" && pushed.params["hiddenKeys"] == "root",
           "levels: the stack names its hidden level (\(pushed.params["hiddenLevels"] ?? "-"), \(pushed.params["hiddenKeys"] ?? "-"))")
    expect(findTextInTree(pushed.top, "Detail 305"), "levels: the detail is the top")
    let shownPushed = shownDescribe(Runtime.shared.retainedTree!)
    expect(shownPushed.contains("Detail 305") && !shownPushed.contains("Contact 300"), "levels: as a host shows it, the root is gone")
    expect(spanDescribeTree(root!) == spanFullDescribe(Runtime.shared.retainedTree!), "levels: the push's patches applied == whole encode")

    // The pop: the same node back on top, nothing of it built or sent again.
    levelRowBuilds = 0
    let reused = Runtime.shared.navigationLevelsReused
    count = sent.all.count
    path.wrappedValue = []
    settleLevels()
    let popPatches = Array(sent.all[count...])
    expect(!popPatches.contains { patchSendsText($0, "Contact 305") }, "levels: the pop sends nothing of the root again")
    for bytes in popPatches { _ = applySpanPatch(bytes, into: &root) }
    guard let popped = _navigationStackLevels(in: Runtime.shared.retainedTree!),
          let rowsAfter = spanListColumn(Runtime.shared.retainedTree!).map(drawnRows) else {
        return expect(false, "levels: popped stack")
    }
    expect(popped.top === level0, "levels: the pop takes the root back as it was kept, the same node")
    expect(popped.hidden.isEmpty && popped.params["hiddenLevels"] == nil, "levels: after the pop nothing is hidden")
    expect(levelRowBuilds == 0, "levels: no row is built in the pop (\(levelRowBuilds))")
    expect(Runtime.shared.navigationLevelsReused > reused, "levels: the pop took the level as kept")
    expect(rowsAfter == rowsBefore, "levels: the rows built are those built before the push")
    expect(!popPatches.isEmpty && popPatches.allSatisfy(patchOnlyMoves), "levels: the pop's patch only moves the level back")
    let popBytes = popPatches.reduce(0) { $0 + $1.count }
    let whole = FlatTreeEncoder().encode(root: Runtime.shared.retainedTree!).count
    expect(popBytes * 10 < whole, "levels: the pop's patch is small (\(popBytes) bytes, the tree \(whole))")
    expect(spanDescribeTree(root!) == spanFullDescribe(Runtime.shared.retainedTree!), "levels: the pop's patches applied == whole encode")
    print("[navlevels] push: \(pushBytes) bytes; pop: \(popBytes) bytes (the tree \(whole))")

    // The host reporting the rows it showed before: nothing to build.
    count = sent.all.count
    Runtime.shared.hostViewEvent(id: window, value: "300,310,1000")
    settleLevels()
    expect(levelRowBuilds == 0 && sent.all.count == count, "levels: the host's report of the same rows after the pop builds nothing")
}

nonisolated(unsafe) var chromeLevelsPath: Binding<[Int]>?
nonisolated(unsafe) var chromeNested = false

/// A root declaring every piece of chrome a screen can, under a tab view;
/// the screen it pushes declares none.
struct ChromeLevelsScreen: View {
    @State private var path: [Int] = []
    @State private var query = ""
    var body: some View {
        let _ = (chromeLevelsPath = $path)
        TabView {
            NavigationStack(path: $path) {
                VStack {
                    Text("Root")
                    NavigationLink("Open", value: 1)
                    if chromeNested {
                        NavigationStack { Text("Inner") }
                    }
                }
                .navigationTitle("Zero")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("Lead") {} }
                    ToolbarItem(placement: .topBarTrailing) { Button("Trail") {} }
                    ToolbarItem(placement: .principal) { Text("Middle") }
                    ToolbarItem(placement: .bottomBar) { Button("Bottom") {} }
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button("G1") {}
                        Button("G2") {}
                    }
                }
                .searchable(text: $query, prompt: "Find")
                .navigationBarBackButtonHidden(true)
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbarTitleDisplayMode(.inline)
                .toolbar(.hidden, for: .tabBar)
                .toolbarVisibility(.visible, for: .navigationBar)
                .toolbarVisibility(.hidden, for: .bottomBar)
                .navigationDestination(for: Int.self) { value in
                    Text("Pushed \(value)").navigationTitle("One")
                }
            }
            .tabItem { Text("Tab") }
        }
    }
}

/// The root's chrome never reaches the bar while a screen with none is
/// pushed over it, the tab bar shows, and the system Back pops the pushed
/// screen; after the pop the root's chrome is all back. As a host shows
/// it, the tree is the same as on a host that keeps no levels, pushed and
/// popped. A root holding a navigation stack of its own isn't kept.
@MainActor
func checkLevelChromeHidden() {
    for nested in [false, true] {
        chromeNested = nested
        var shown: [Bool: [String]] = [:]
        var hiddenSeen = false
        for keeps in [false, true] {
            let sent = SentPatches()
            Renderer.bind(levelsRenderer(keeps: keeps, sent))
            chromeLevelsPath = nil
            Runtime.shared.installRootView { ChromeLevelsScreen() }
            Runtime.shared.start(host: StubHost(), width: 390, height: 760)
            settleLevels()
            var frames = [shownDescribe(Runtime.shared.retainedTree!)]
            guard let path = chromeLevelsPath else { return expect(false, "chrome: the stack's path") }
            path.wrappedValue = [1]
            settleLevels()
            frames.append(shownDescribe(Runtime.shared.retainedTree!))
            if keeps, let pushed = _navigationStackLevels(in: Runtime.shared.retainedTree!) {
                hiddenSeen = !pushed.hidden.isEmpty
                for key in ["leading", "trailingItems", "principal", "principalContent", "searchPrompt", "backHidden",
                            "barBackground", "displayMode", "barVisibility"] {
                    let value = pushed.params[key] ?? ""
                    expect(value.isEmpty || value == "0", "chrome\(nested ? " (nested)" : ""): the hidden root's \(key) stays off the bar (\(value))")
                }
            }
            // The system Back pops the pushed screen.
            expect(Runtime.shared.handleBackButton(), "chrome: the system Back is taken")
            settleLevels()
            expect(path.wrappedValue.isEmpty, "chrome\(nested ? " (nested)" : "")\(keeps ? " kept" : ""): the system Back pops the pushed screen (\(path.wrappedValue))")
            frames.append(shownDescribe(Runtime.shared.retainedTree!))
            shown[keeps] = frames
        }
        expect(hiddenSeen == !nested, nested ? "chrome: a root holding a stack of its own isn't kept" : "chrome: the root is kept hidden")
        let off = shown[false] ?? [], on = shown[true] ?? []
        expect(off.count == 3 && off == on,
               "chrome\(nested ? " (nested)" : ""): as a host shows it, the same tree as a host keeping no levels at the root, pushed and popped (\(zip(off, on).map { $0 == $1 }))")
        if off.count == 3, off == on {
            expect(off[0].contains("Lead") && off[0].contains("Find") && off[1].contains("Pushed 1") && !off[1].contains("Lead"),
                   "chrome: the root's bar items show at the root and not over it")
        }
    }
    chromeNested = false
}

nonisolated(unsafe) var appearLevelsPath: Binding<[Int]>?
nonisolated(unsafe) var levelAppearances: [String] = []
let levelTaskLog = TaskLog()

/// A root with appearances and a task.
struct AppearLevelsScreen: View {
    @State private var path: [Int] = []
    var body: some View {
        let _ = (appearLevelsPath = $path)
        NavigationStack(path: $path) {
            VStack {
                Text("Root")
                NavigationLink("Open", value: 1)
            }
            .onAppear { levelAppearances.append("appear") }
            .onDisappear { levelAppearances.append("disappear") }
            .task {
                levelTaskLog.start()
                while !Task.isCancelled { try? await Task.sleep(nanoseconds: 5_000_000) }
                levelTaskLog.cancel()
            }
            .navigationDestination(for: Int.self) { Text("Pushed \($0)") }
        }
    }
}

/// A kept root's `onDisappear` runs on the push and its task ends; its
/// `onAppear` runs on the pop, in the pop's own render, once, and its task
/// starts again.
@MainActor
func checkLevelAppearances() {
    func turn() { RunLoop.main.run(until: Date().addingTimeInterval(0.15)) }
    let sent = SentPatches()
    Renderer.bind(levelsRenderer(keeps: true, sent))
    appearLevelsPath = nil
    levelAppearances = []
    Runtime.shared.installRootView { AppearLevelsScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    settleLevels()
    turn()
    expect(levelAppearances == ["appear"] && levelTaskLog.started == 1, "appearances: the root appears and its task starts (\(levelAppearances), \(levelTaskLog.started))")
    guard let path = appearLevelsPath else { return expect(false, "appearances: the stack's path") }
    path.wrappedValue = [1]
    settleLevels()
    turn()
    expect(_navigationStackLevels(in: Runtime.shared.retainedTree!)?.hidden.count == 1, "appearances: the root is kept hidden")
    expect(levelAppearances == ["appear", "disappear"], "appearances: the push makes the hidden root disappear (\(levelAppearances))")
    expect(levelTaskLog.cancelled == 1, "appearances: the hidden root's task ends (\(levelTaskLog.cancelled))")
    path.wrappedValue = []
    Runtime.shared.renderFrame()
    expect(levelAppearances == ["appear", "disappear", "appear"], "appearances: the pop's render makes the root appear, once (\(levelAppearances))")
    settleLevels()
    turn()
    expect(levelAppearances == ["appear", "disappear", "appear"], "appearances: and only once (\(levelAppearances))")
    expect(levelTaskLog.started == 2 && levelTaskLog.cancelled == 1, "appearances: the root's task starts again (\(levelTaskLog.started), \(levelTaskLog.cancelled))")
    // Gone for good.
    Runtime.shared.installRootView { Text("Elsewhere") }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    settleLevels()
    turn()
}

@Observable final class LevelModel {
    var name = "Ada"
}

nonisolated(unsafe) var modelLevelsPath: Binding<[Int]>?
nonisolated(unsafe) var modelLevelsOuter: Binding<Int>?
nonisolated(unsafe) var modelLevelsTop: Binding<Int>?

struct ModelLevelsScreen: View {
    let model: LevelModel
    @State private var path: [Int] = []
    @State private var outer = 0
    var body: some View {
        let _ = (modelLevelsPath = $path, modelLevelsOuter = $outer)
        NavigationStack(path: $path) {
            VStack {
                LevelNameRow(model: model)
                Text("Outer \(outer)")
                NavigationLink("Open", value: 1)
            }
            .navigationDestination(for: Int.self) { LevelTopScreen(value: $0) }
        }
    }
}

struct LevelNameRow: View {
    let model: LevelModel
    var body: some View { Text("Name \(model.name)") }
}

struct LevelTopScreen: View {
    let value: Int
    @State private var taps = 0
    var body: some View {
        let _ = (modelLevelsTop = $taps)
        Text("Top \(value) taps \(taps)")
    }
}

/// While a screen is pushed: a model a root's row reads changes, and the
/// state of the view holding the stack changes; the hidden root follows
/// both, and shows them after the pop. A change to the top alone builds
/// nothing hidden.
@MainActor
func checkLevelModelChanges() {
    let model = LevelModel()
    let sent = SentPatches()
    Renderer.bind(levelsRenderer(keeps: true, sent))
    modelLevelsPath = nil
    Runtime.shared.installRootView { ModelLevelsScreen(model: model) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    settleLevels()
    guard let path = modelLevelsPath, let outer = modelLevelsOuter else { return expect(false, "model: the screen's state") }
    path.wrappedValue = [1]
    settleLevels()
    func hidden() -> RenderNode? { _navigationStackLevels(in: Runtime.shared.retainedTree!)?.hidden.first }
    guard hidden() != nil else { return expect(false, "model: the root is kept hidden") }

    model.name = "Grace"
    settleLevels()
    expect(hidden().map { findTextInTree($0, "Name Grace") } == true, "model: a model's change reaches the hidden root's row")
    let builtHidden = Runtime.shared.navigationLevelsBuiltHidden
    outer.wrappedValue = 1
    settleLevels()
    expect(hidden().map { findTextInTree($0, "Outer 1") } == true, "model: a change to the view holding the stack reaches the hidden root")
    expect(Runtime.shared.navigationLevelsBuiltHidden > builtHidden, "model: the hidden root is built again for it")

    let quiet = Runtime.shared.navigationLevelsBuiltHidden
    modelLevelsTop?.wrappedValue = 3
    settleLevels()
    expect(findTextInTree(Runtime.shared.retainedTree!, "Top 1 taps 3"), "model: the top follows its own state")
    expect(Runtime.shared.navigationLevelsBuiltHidden == quiet, "model: a change to the top alone builds nothing hidden")

    path.wrappedValue = []
    settleLevels()
    let shown = shownDescribe(Runtime.shared.retainedTree!)
    expect(shown.contains("Name Grace") && shown.contains("Outer 1"), "model: after the pop the root shows both changes")
}

nonisolated(unsafe) var deepLevelsPath: Binding<[Int]>?

struct DeepLevelsScreen: View {
    @State private var path: [Int] = []
    var body: some View {
        let _ = (deepLevelsPath = $path)
        NavigationStack(path: $path) {
            Text("Level 0")
                .navigationDestination(for: Int.self) { Text("Level \($0)") }
        }
    }
}

/// Six screens pushed one by one: the three nearest under the top are kept
/// (the cap), not the deeper ones; popping back, each level within the cap
/// comes back as kept, and those beyond it are built.
@MainActor
func checkLevelDeepStack() {
    let sent = SentPatches()
    Renderer.bind(levelsRenderer(keeps: true, sent))
    deepLevelsPath = nil
    Runtime.shared.installRootView { DeepLevelsScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    settleLevels()
    guard let path = deepLevelsPath else { return expect(false, "deep: the stack's path") }
    for depth in 1...6 {
        path.wrappedValue = Array(1...depth)
        settleLevels()
    }
    guard let top = _navigationStackLevels(in: Runtime.shared.retainedTree!) else { return expect(false, "deep: the stack") }
    expect(top.hidden.count == Runtime.keptNavigationLevels, "deep: the nearest \(Runtime.keptNavigationLevels) levels are kept (\(top.hidden.count))")
    expect(top.hidden.enumerated().allSatisfy { findTextInTree($0.element, "Level \($0.offset + 3)") },
           "deep: they are levels 3–5, in depth order")
    var keptBack: [Bool] = []
    for depth in stride(from: 5, through: 0, by: -1) {
        let hidden = _navigationStackLevels(in: Runtime.shared.retainedTree!)?.hidden ?? []
        path.wrappedValue = depth == 0 ? [] : Array(1...depth)
        settleLevels()
        guard let now = _navigationStackLevels(in: Runtime.shared.retainedTree!) else { return expect(false, "deep: the stack") }
        keptBack.append(hidden.contains { $0 === now.top })
        expect(findTextInTree(now.top, "Level \(depth)"), "deep: level \(depth) shows")
    }
    expect(keptBack == [true, true, true, false, false, false],
           "deep: popping back, levels 5–3 come back as kept, 2–0 are built (\(keptBack))")
}

/// A host that doesn't say it keeps levels (the renderers' default, and a
/// remote head that doesn't declare it): no patch it is sent names a hidden
/// level, the stack has its top alone, and what it is sent is, frame by
/// frame, byte for byte what a host keeping levels shows.
@MainActor
func checkLevelsUndeclaredHost() {
    expect(!DOMRenderer(send: { _ in }).keepsNavigationLevels && !JetpackComposeRenderer(send: { _ in }).keepsNavigationLevels
           && !SwiftUIRenderer(send: { _ in }).keepsNavigationLevels,
           "undeclared: no renderer keeps levels unless its host says so")
    var frames: [Bool: [[UInt8]]] = [:]
    for keeps in [false, true] {
        let sent = SentPatches()
        Renderer.bind(levelsRenderer(keeps: keeps, sent))
        levelsPath = nil
        Runtime.shared.installRootView { LevelsListScreen() }
        Runtime.shared.start(host: StubHost(), width: 320, height: 480)
        settleLevels()
        var shown = [shownBytes(Runtime.shared.retainedTree!)]
        guard let path = levelsPath else { return expect(false, "undeclared: the stack's path") }
        path.wrappedValue = [7]
        settleLevels()
        shown.append(shownBytes(Runtime.shared.retainedTree!))
        if !keeps {
            expect(_navigationStackLevels(in: Runtime.shared.retainedTree!)?.hidden.isEmpty == true,
                   "undeclared: the pushed stack has its top alone")
        }
        path.wrappedValue = [7, 8]
        settleLevels()
        shown.append(shownBytes(Runtime.shared.retainedTree!))
        path.wrappedValue = []
        settleLevels()
        shown.append(shownBytes(Runtime.shared.retainedTree!))
        if !keeps {
            expect(!sent.all.contains(where: patchNamesHiddenLevels), "undeclared: no patch names a hidden level")
            expect(shown.allSatisfy { bytes in
                var buffer = ByteBuffer(bytes: bytes)
                return findParam(getRoot(byteBuffer: &buffer) as IsoFlat_Node, key: "hiddenLevels") == nil
            }, "undeclared: no frame names a hidden level")
        } else {
            expect(sent.all.contains(where: patchNamesHiddenLevels), "declared: the patches name the hidden levels")
        }
        frames[keeps] = shown
    }
    let off = frames[false] ?? [], on = frames[true] ?? []
    expect(off.count == 4 && off == on, "undeclared: each frame, byte for byte, what a host keeping levels shows (\(zip(off, on).map { $0 == $1 }))")
}

// MARK: - Registrations that follow the screen's own state

nonisolated(unsafe) var chromeStatePath: Binding<[Int]>?
nonisolated(unsafe) var chromeStateBar: Binding<Visibility>?
nonisolated(unsafe) var chromeStateBackground: Binding<Visibility>?
nonisolated(unsafe) var chromeStateAlternate: Binding<Bool>?
nonisolated(unsafe) var chromeStateTitle: Binding<String>?

struct ChromeStateScreen: View {
    @State private var path: [Int] = []
    var body: some View {
        let _ = (chromeStatePath = $path)
        NavigationStack(path: $path) {
            ChromeStateRoot()
        }
    }
}

/// A screen whose back button, bars, toolbar item and destination all
/// follow its own state.
struct ChromeStateRoot: View {
    @State private var backHidden = false
    @State private var bar: Visibility = .visible
    @State private var background: Visibility = .automatic
    @State private var alternate = false
    @State private var actionTitle = "Edit"
    var body: some View {
        let _ = (chromeStateBar = $bar, chromeStateBackground = $background,
                 chromeStateAlternate = $alternate, chromeStateTitle = $actionTitle)
        VStack {
            Text("Chrome state")
            Button(backHidden ? "Show back" : "Hide back") { backHidden.toggle() }
        }
        .navigationTitle("Root")
        .navigationBarBackButtonHidden(backHidden)
        .toolbarVisibility(bar, for: .navigationBar)
        .toolbarBackground(background, for: .navigationBar)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(actionTitle) {} } }
        .navigationDestination(for: Int.self) { value in
            if alternate { Text("Alternate \(value)") } else { Text("Plain \(value)") }
        }
    }
}

/// What the views that register for their stack (`navigationBarBackButtonHidden`,
/// `toolbarVisibility`, `toolbarBackground`, `navigationDestination(for:)`, a
/// toolbar item) register follows the screen's own state: a change with no
/// push or pop reaches the host in the next frame, and a push after a
/// change of destination shows the new one. Built purely now, these views
/// rely on their registrations made again, where every frame built them
/// before. On a host keeping levels and one that doesn't.
@MainActor
func checkRegistrationsFollowState() {
    for keeps in [false, true] {
        let label = keeps ? " (keeping levels)" : ""
        let sent = SentPatches()
        Renderer.bind(levelsRenderer(keeps: keeps, sent))
        chromeStatePath = nil
        Runtime.shared.installRootView { ChromeStateScreen() }
        Runtime.shared.start(host: StubHost(), width: 390, height: 760)
        settleLevels()
        var root: PatchNode?
        var applied = 0
        func applySent() {
            for bytes in sent.all[applied...] { _ = applySpanPatch(bytes, into: &root) }
            applied = sent.all.count
        }
        applySent()
        /// The stack's param as the host has it, after one frame.
        func hostParam(_ key: String) -> String? {
            applySent()
            guard let root else { return nil }
            func find(_ n: PatchNode) -> String? {
                if n.desc.contains("params=") && n.desc.contains("levelKeys=") {
                    let params = n.desc[n.desc.range(of: "params=")!.upperBound...].split(separator: ",")
                    return params.first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) } ?? ""
                }
                for child in n.children { if let found = find(child) { return found } }
                return nil
            }
            return find(root)
        }
        func oneFrame() {
            if Runtime.shared.wantsFrame { Runtime.shared.renderFrame() }
        }
        expect(hostParam("backHidden") == "0" && hostParam("barVisibility") == "visible" && hostParam("trailingItems") == "Edit",
               "state chrome\(label): as declared at first (\(hostParam("backHidden") ?? "-"), \(hostParam("barVisibility") ?? "-"), \(hostParam("trailingItems") ?? "-"))")

        // The back button hidden by a button on the screen.
        let frame = HostFrame(Runtime.shared.retainedTree!)
        expect(frame.send(frame.tapTarget("Hide back")), "state chrome\(label): the button is a tap target")
        expect(hostParam("backHidden") == "1", "state chrome\(label): the back button hidden by the screen's state, in the next frame (\(hostParam("backHidden") ?? "-"))")
        settleLevels()
        let shown = HostFrame(Runtime.shared.retainedTree!)
        shown.send(shown.tapTarget("Show back"))
        expect(hostParam("backHidden") == "0", "state chrome\(label): and shown again (\(hostParam("backHidden") ?? "-"))")
        settleLevels()

        // The navigation bar hidden and shown.
        chromeStateBar?.wrappedValue = .hidden
        oneFrame()
        expect(hostParam("barVisibility") == "hidden", "state chrome\(label): the bar hidden by state, in the next frame (\(hostParam("barVisibility") ?? "-"))")
        settleLevels()
        chromeStateBar?.wrappedValue = .visible
        oneFrame()
        expect(hostParam("barVisibility") == "visible", "state chrome\(label): the bar shown again (\(hostParam("barVisibility") ?? "-"))")
        settleLevels()

        // The bar's background switched.
        chromeStateBackground?.wrappedValue = .hidden
        oneFrame()
        expect(hostParam("barBackground") == "hidden", "state chrome\(label): the bar's background switched by state (\(hostParam("barBackground") ?? "-"))")
        settleLevels()
        chromeStateBackground?.wrappedValue = .automatic
        oneFrame()
        expect(hostParam("barBackground") == "", "state chrome\(label): and back (\(hostParam("barBackground") ?? "-"))")
        settleLevels()

        // A toolbar item's title.
        chromeStateTitle?.wrappedValue = "Done"
        oneFrame()
        expect(hostParam("trailingItems") == "Done", "state chrome\(label): a toolbar item's title follows state (\(hostParam("trailingItems") ?? "-"))")
        settleLevels()

        // The destination for a value, changed by state, then a push.
        guard let path = chromeStatePath else { return expect(false, "state chrome: the stack's path") }
        chromeStateAlternate?.wrappedValue = true
        oneFrame()
        settleLevels()
        path.wrappedValue = [3]
        settleLevels()
        applySent()
        expect(shownDescribe(Runtime.shared.retainedTree!).contains("Alternate 3") && spanDescribeTree(root!).contains("Alternate 3"),
               "state chrome\(label): a push after the destination changed shows the new one")
        path.wrappedValue = []
        settleLevels()
        chromeStateAlternate?.wrappedValue = false
        oneFrame()
        settleLevels()
        path.wrappedValue = [4]
        settleLevels()
        applySent()
        expect(shownDescribe(Runtime.shared.retainedTree!).contains("Plain 4") && spanDescribeTree(root!).contains("Plain 4"),
               "state chrome\(label): and the old one again after it changed back")
        if keeps {
            expect(_navigationStackLevels(in: Runtime.shared.retainedTree!)?.hidden.count == 1, "state chrome: the root is kept under the pushed screen")
        }
        path.wrappedValue = []
        settleLevels()
        applySent()
        expect(spanDescribeTree(root!) == spanFullDescribe(Runtime.shared.retainedTree!), "state chrome\(label): the patches applied == whole encode")
        // (As it was, for the next host: the state outlives the root view.)
        chromeStateTitle?.wrappedValue = "Edit"
        settleLevels()
    }
}

/// On Compose, which keeps the level under the top alone
/// (`JetpackComposeRenderer.keptNavigationLevels`): six screens pushed, one
/// level is kept; popping back, the first pop takes it as kept, and every
/// pop beyond it builds its level, as before.
@MainActor
func checkLevelDeepStackOnCompose() {
    let compose = JetpackComposeRenderer(keepsNavigationLevels: true, send: { _ in })
    expect(compose.keptNavigationLevels == 1, "compose: keeps one level")
    Renderer.bind(compose)
    deepLevelsPath = nil
    Runtime.shared.installRootView { DeepLevelsScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    settleLevels()
    guard let path = deepLevelsPath else { return expect(false, "compose: the stack's path") }
    for depth in 1...6 {
        path.wrappedValue = Array(1...depth)
        settleLevels()
    }
    guard let top = _navigationStackLevels(in: Runtime.shared.retainedTree!) else { return expect(false, "compose: the stack") }
    expect(top.hidden.count == 1 && findTextInTree(top.hidden[0], "Level 5"), "compose: the level under the top alone is kept (\(top.hidden.count))")
    var keptBack: [Bool] = []
    for depth in stride(from: 5, through: 0, by: -1) {
        let hidden = _navigationStackLevels(in: Runtime.shared.retainedTree!)?.hidden ?? []
        path.wrappedValue = depth == 0 ? [] : Array(1...depth)
        settleLevels()
        guard let now = _navigationStackLevels(in: Runtime.shared.retainedTree!) else { return expect(false, "compose: the stack") }
        keptBack.append(hidden.contains { $0 === now.top })
        expect(findTextInTree(now.top, "Level \(depth)"), "compose: level \(depth) shows")
    }
    expect(keptBack == [true, false, false, false, false, false],
           "compose: popping back, level 5 comes back as kept, 4–0 are built (\(keptBack))")
}


// A fresh stack for each rendering policy. Check the same path with and
// without hidden levels. After every step the wire patches must give the
// host the same screen as encoding the current tree from scratch.
@MainActor
private final class RouteHost {
    let runtime = Runtime()
    let keeps: Bool
    private let packets = SentPatches()
    private var retained: PatchNode?

    init(keeps: Bool) { self.keeps = keeps }

    func run(_ root: @escaping () -> any View, _ body: () -> Void) {
        Runtime.run(in: runtime) {
            defer { runtime.shutdown() }
            Renderer.bind(SwiftUIRenderer(keepsNavigationLevels: keeps) { [packets] in packets.all.append($0) })
            runtime.installRootView(root)
            runtime.start(host: StubHost(), width: 390, height: 844)
            body()
        }
    }

    @discardableResult
    func screen(_ label: String, _ depth: Int?) -> HostFrame {
        settleLevels()
        for packet in packets.all { _ = applySpanPatch(packet, into: &retained) }
        packets.all.removeAll()
        let tree = runtime.retainedTree!, stack = _navigationStackLevels(in: tree)
        let step = "route \(label), keeping hidden levels \(keeps)"
        expect(retained.map(spanDescribeTree) == spanFullDescribe(tree), "\(step) patch agrees with full tree")
        expect(stack?.params["depth"] == depth.map { String($0) }, "\(step) has depth \(String(describing: depth))")
        expect(findTextInTree(stack?.top ?? tree, label), "\(step) is visible, got \(shownDescribe(tree))")
        return HostFrame(tree)
    }

    func tap(_ name: String) {
        guard let id = HostFrame(runtime.retainedTree!).tapTarget(name) else {
            return expect(false, "missing link or action \(name)")
        }
        runtime.hostViewEvent(id: id, value: "")
    }

    func back() {
        guard let id = HostFrame(runtime.retainedTree!).hostViews("navstack").first?.edit else {
            return expect(false, "missing navigation Back action")
        }
        runtime.hostViewEvent(id: id, value: "back")
    }
}

/// A moon's route is relative to the planet that declares its destination.
/// Opening it directly must be independent of earlier, now popped planets.
private struct PlanetRoutes: View {
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            VStack {
                NavigationLink("Earth", value: "Earth")
                NavigationLink("Mars", value: "Mars")
                Button("Open first moon of Mars") { show("Mars", 1) }
            }
            .navigationDestination(for: String.self) { planet in
                VStack {
                    Text("Planet \(planet)")
                    NavigationLink("First moon", value: 1)
                }
                .navigationDestination(for: Int.self) { moon in
                    VStack {
                        Text("\(planet) moon \(moon)")
                        Button("Replace with Earth") { show("Earth", 1) }
                        Button("Replace with Mars") { show("Mars", 1) }
                        Button("Next moon") { show(planet, moon + 1) }
                        NavigationLink("Inline") { Text("Inline details") }
                    }
                }
            }
        }
    }

    private func show(_ planet: String, _ moon: Int) {
        var next = NavigationPath()
        next.append(planet)
        next.append(moon)
        path = next
    }
}

@MainActor
private func checkDestinationAfterPop() {
    for keeps in [false, true] {
        for visited in [false, true] {
            let host = RouteHost(keeps: keeps)
            host.run({ PlanetRoutes() }) {
                host.screen("Earth", 0)
                if visited {
                    host.tap("Earth")
                    host.screen("Planet Earth", 1)
                    host.tap("First moon")
                    host.screen("Earth moon 1", 2)
                    host.back()
                    host.screen("Planet Earth", 1)
                    host.back()
                    host.screen("Earth", 0)
                }
                host.tap("Open first moon of Mars")
                let moon = host.screen("Mars moon 1", 2)
                expect(!moon.shows("Earth moon 1"), "a popped planet no longer owns the moon")
                // Change the parent, keeping the same leaf at the same depth.
                host.tap("Replace with Earth")
                host.screen("Earth moon 1", 2)
                host.tap("Replace with Mars")
                host.screen("Mars moon 1", 2)
                host.tap("Next moon")
                host.screen("Mars moon 2", 2)
                host.tap("Inline")
                host.screen("Inline details", 3)
                host.back()
                host.screen("Mars moon 2", 2)
                host.back()
                host.screen("Planet Mars", 1)
                host.tap("First moon")
                host.screen("Mars moon 1", 2)
                host.back()
                host.screen("Planet Mars", 1)
                host.back()
                host.screen("Earth", 0)
            }
        }
    }
}

/// Two bindings supply paths with different parents and an equal leaf.
/// Changing the source is not a Back action on either binding.
@MainActor
private func checkActivePathReplacement() {
    final class Source {
        var path = NavigationPath()
        var writes = 0
        init(_ planet: String) {
            path.append(planet)
            path.append(1)
        }
        var binding: Binding<NavigationPath> {
            Binding(get: { self.path }, set: { self.writes += 1; self.path = $0 })
        }
    }
    struct Planets: View {
        let source: Binding<NavigationPath>
        var body: some View {
            NavigationStack(path: source) {
                Text("Root")
                    .navigationDestination(for: String.self) { planet in
                        Text("Planet \(planet)")
                            .navigationDestination(for: Int.self) { Text("\(planet) moon \($0)") }
                    }
            }
        }
    }

    for keeps in [false, true] {
        let host = RouteHost(keeps: keeps)
        let earth = Source("Earth"), mars = Source("Mars")
        let original = earth.path, replacement = mars.path
        var active: Source? = earth
        host.run({
            guard let active else { return Text("Unmounted") }
            return Planets(source: active.binding)
        }) {
            @MainActor func select(_ source: Source?, _ text: String) {
                active = source
                host.runtime.setNeedsRender()
                host.screen(text, source == nil ? nil : 2)
            }
            host.screen("Earth moon 1", 2)
            select(mars, "Mars moon 1")
            select(earth, "Earth moon 1")
            select(nil, "Unmounted")
            select(earth, "Earth moon 1")
            select(mars, "Mars moon 1")
            expect(earth.path == original && mars.path == replacement && earth.writes == 0 && mars.writes == 0,
                   "switch, cancel and remount preserve both paths")
            expect(host.runtime.handleBackButton(), "Back on the replacement Mars route")
            host.screen("Planet Mars", 1)
            select(earth, "Earth moon 1")
            expect(earth.path == original && earth.writes == 0 && mars.path == NavigationPath(["Mars"]) && mars.writes == 1,
                   "only the active binding loses its leaf, exactly once")
        }
    }
}

private struct CompetingRoutes: View {
    var body: some View {
        NavigationStack {
            NavigationLink("Open planet", value: "Mars")
                .navigationDestination(for: Int.self) { moon in
                    Text("Root moon \(moon)")
                }
                .navigationDestination(for: String.self) { planet in
                    NavigationLink("Open moon", value: 1)
                        .navigationDestination(for: Int.self) { moon in
                            Text("\(planet) moon \(moon)")
                        }
                }
        }
    }
}

@MainActor
private func checkDestinationPrecedence() {
    for keeps in [false, true] {
        let host = RouteHost(keeps: keeps)
        host.run({ CompetingRoutes() }) {
            host.screen("Open planet", 0)
            host.tap("Open planet")
            host.screen("Open moon", 1)
            host.tap("Open moon")
            host.screen("Root moon 1", 2)
            host.back()
            host.screen("Open moon", 1)
        }
    }
}

private struct TypedRoutes: View {
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            NavigationLink("Open integer", value: 1)
                .navigationDestination(for: Int.self) { number in
                    VStack {
                        Text("Integer \(number)")
                        Button("Show decimal") {
                            var replacement = NavigationPath()
                            replacement.append(1.0)
                            path = replacement
                        }
                    }
                }
                .navigationDestination(for: Double.self) { number in
                    VStack {
                        Text("Decimal value")
                        Button("Show integer") {
                            var replacement = NavigationPath()
                            replacement.append(1)
                            path = replacement
                        }
                    }
                }
        }
    }
}


@MainActor
private func checkTypedDestinations() {
    let whole = NavigationPath([Int(1)])
    expect(whole == NavigationPath([Int(1)]), "same integer path")
    expect(whole != NavigationPath([Double(1)]), "different types with equal numeric values")
    for keeps in [false, true] {
        let host = RouteHost(keeps: keeps)
        host.run({ TypedRoutes() }) {
            @MainActor func open(_ action: String, _ title: String) -> String? {
                host.tap(action)
                let stack = host.screen(title, 1).hostViews("navstack").first
                return stack.flatMap { flatParam($0, "levelKeys") }
            }
            host.screen("Open integer", 0)
            let keys = open("Open integer", "Integer 1")
            expect(keys != nil, "an integer route has level keys")
            expect(open("Show decimal", "Decimal value") != keys, "typed replacement gets its own keys")
            expect(open("Show integer", "Integer 1") == keys, "restoring a route restores its keys")
            host.back()
            host.screen("Open integer", 0)
        }
    }
}

/// The nearest declaration wins only while it is still there. Removing a
/// destination at the root or a pushed level lets the next screen supply it.
private struct ChoosingDestination: View {
    @State private var local = false
    var body: some View {
        VStack {
            Button(local ? "Restore" : "Remove") { local.toggle() }
            if local {
                NavigationLink("Planet", value: "Mars")
            } else {
                NavigationLink("Planet", value: "Mars")
                    .navigationDestination(for: Int.self) { Text("Outer \($0)") }
            }
        }
        .navigationDestination(for: String.self) { name in
            NavigationLink("Moon", value: 1)
                .navigationDestination(for: Int.self) { Text("\(name) \($0)") }
        }
    }
}

/// Only the declaration changes. The label, spacing and outer screen are
/// constant. A cached ancestor must not replay the removed destination.
private struct ChangeRegistration: View {
    @State private var local = false
    var body: some View {
        VStack {
            Button("Change") { local.toggle() }
            if local {
                Text("Planets")
            } else {
                Text("Planets").navigationDestination(for: Int.self) { Text("Outer \($0)") }
            }
        }
    }
}

private struct StableDestination: View {
    var body: some View {
        VStack {
            ChangeRegistration()
            NavigationLink("Planet", value: "Mars")
        }
        .navigationDestination(for: String.self) { name in
            NavigationLink("Moon", value: 1)
                .navigationDestination(for: Int.self) { Text("\(name) \($0)") }
        }
    }
}

private struct RegistrationScreen: View {
    let root: Bool
    let stable: Bool
    @ViewBuilder private var declarations: some View {
        if stable { StableDestination() }
        else { ChoosingDestination() }
    }
    var body: some View {
        NavigationStack {
            if root { declarations }
            else {
                NavigationLink("Start", value: true)
                    .navigationDestination(for: Bool.self) { _ in declarations }
            }
        }
    }
}

@MainActor
private func checkRemovedDestinations() {
    for keeps in [false, true] {
        for root in [false, true] {
            for stable in [false, true] {
                let host = RouteHost(keeps: keeps)
                let depth = root ? 0 : 1
                host.run({ RegistrationScreen(root: root, stable: stable) }) {
                    if !root {
                        host.screen("Start", 0)
                        host.tap("Start")
                    }
                    for (action, title) in [("", "Outer 1"), ("Remove", "Mars 1"), ("Restore", "Outer 1")] {
                        host.screen("Planet", depth)
                        if !action.isEmpty {
                            host.tap(stable ? "Change" : action)
                            host.screen("Planet", depth)
                        }
                        host.tap("Planet")
                        host.screen("Moon", depth + 1)
                        host.tap("Moon")
                        host.screen(title, depth + 2)
                        host.back()
                        host.screen("Moon", depth + 1)
                        host.back()
                        host.screen("Planet", depth)
                    }
                }
            }
        }
    }
}

private struct InlineValueRoutes: View {
    let mode: String
    @State private var path = NavigationPath()
    private var bound: Bool { mode != "free" }
    private var hasRoot: Bool { mode == "root" || mode == "action" }
    var body: some View {
        VStack {
            Text("Path \(path.count)")
            if bound {
                NavigationStack(path: $path) {
                    if hasRoot {
                        start.navigationDestination(for: Int.self) { n in
                            Text("Root \(n)")
                        }
                    } else { start }
                }
            } else {
                NavigationStack { start }
            }
        }
    }
    private var start: some View {
        NavigationLink("Mars", value: "Mars")
            .navigationDestination(for: String.self) { planet in
                VStack(spacing: 24) {
                    NavigationLink("Find moons") {
                        if hasRoot { links } else {
                            links.navigationDestination(for: Int.self) { n in
                                Text("\(planet) \(n)")
                            }
                        }
                    }
                }
            }
    }
    private var links: some View {
        VStack(spacing: 32) {
            NavigationLink("Visit moon", value: 1)
            NavigationLink("Open detail") { Text("Other detail") }
            if bound { Button("Append") { path.append(1) } }
        }
    }
}
@MainActor
private func checkInlineValueLink() {
    for keeps in [false, true] {
        for mode in ["root", "nested", "free", "action"] {
            let host = RouteHost(keeps: keeps)
            host.run({ InlineValueRoutes(mode: mode) }) {
                host.screen("Mars", 0)
                host.tap("Mars")
                host.screen("Find moons", 1)
                host.tap("Find moons")
                host.screen("Visit moon", 2)
                if mode == "action" {
                    // A programmatic append replaces the inline view immediately.
                    host.tap("Append")
                } else {
                    // Following a link inserts the value underneath this view.
                    host.tap("Visit moon")
                    let shown = host.screen("Visit moon", 3)
                    expect(shown.shows(mode == "free" ? "Path 0" : "Path 2"), "the path accepts the link")
                    host.tap("Open detail")
                    host.screen("Other detail", 4)
                    host.back()
                    host.screen("Visit moon", 3)
                    host.back()
                }
                host.screen(mode == "root" || mode == "action" ? "Root 1" : "Mars 1", 2)
                host.back()
                host.screen("Find moons", 1)
            }
        }
    }
}

/// Passing to a new path source of equal length must not inherit a screen
/// the other binding inserted under an inline destination.
@MainActor
private func checkBoundInlineReplacement() {
    struct Screen: View {
        let useBackup: Bool
        let refusesLink: Bool
        let custom: Bool
        @State var main = NavigationPath(["Mars"])
        @State var backup = NavigationPath([AnyHashable("Mars"), AnyHashable(1)])

        var active: Binding<NavigationPath> {
            if custom {
                if useBackup { return Binding(get: { backup }, set: { backup = $0 }) }
                return Binding(get: { main }, set: { main = $0 })
            }
            if useBackup { return $backup }
            if refusesLink { return Binding(get: { main }, set: { _ in }) }
            return $main
        }
        var body: some View {
            VStack {
                Text("Paths \(main.count) \(backup.count)")
                NavigationStack(path: active) {
                    Text("Root")
                        .navigationDestination(for: Int.self) { Text("Root moon \($0)") }
                        .navigationDestination(for: String.self) { planet in
                            NavigationLink("Pick on \(planet)") {
                                VStack {
                                    NavigationLink("Visit", value: 1)
                                    Button("Append") { main.append(1) }
                                    Button("Cancel") { main.removeLast() }
                                }
                                .navigationDestination(for: Int.self) { Text("Inline moon \($0)") }
                            }
                        }
                }
            }
        }
    }

    enum Drive { case link, custom, replace, interrupt, cancel, append, reject }
    for keeps in [false, true] {
        for drive in [Drive.link, .custom, .replace, .interrupt, .cancel, .append, .reject] {
            let host = RouteHost(keeps: keeps)
            var useBackup = false
            host.run({ Screen(useBackup: useBackup, refusesLink: drive == .reject, custom: drive == .custom) }) {
                @MainActor func check(_ text: String, _ depth: Int, _ counts: String) {
                    let frame = host.screen(text, depth)
                    expect(frame.shows("Paths \(counts)"), "path lengths \(counts) after \(drive)")
                }
                check("Pick on Mars", 1, "1 2")
                host.tap("Pick on Mars")
                check("Visit", 2, "1 2")
                if drive == .link || drive == .custom || drive == .interrupt || drive == .cancel || drive == .reject { host.tap("Visit") }
                if drive == .link || drive == .custom {
                    check("Visit", 3, "2 2")
                } else if drive == .reject {
                    check("Visit", 2, "1 2")
                } else if drive == .cancel {
                    host.tap("Cancel")
                    check("Visit", 2, "1 2")
                }
                if drive == .append || drive == .cancel {
                    host.tap("Append")
                } else {
                    // Before the tap's frame, after it, or without a tap.
                    useBackup = true
                    host.runtime.setNeedsRender()
                }
                let unchanged = drive == .replace || drive == .reject
                check("Root moon 1", 2, unchanged ? "1 2" : "2 2")
                expect(host.runtime.handleBackButton(), "Back after \(drive)")
                check("Pick on Mars", 1, !useBackup ? "1 2" : unchanged ? "1 1" : "2 1")
            }
        }
    }
}

/// A link outside a row takes a button style. The guest remains the
/// stack's owner, for a destination written here and for a pushed value.
@MainActor
private func checkStandaloneLinks(_ mock: MockRenderer) {
    struct Status: ButtonStyle {
        @Environment(\.isEnabled) private var enabled
        func makeBody(configuration: Configuration) -> some View {
            VStack {
                configuration.label
                Text(enabled ? (configuration.isPressed ? "Pressed" : "Released") : "Unavailable")
            }
        }
    }
    let runtime = Runtime.shared
    runtime.installRootView {
        NavigationStack {
            VStack {
                NavigationLink("Live", value: 1).buttonStyle(Status())
                NavigationLink("Disabled", value: 2).buttonStyle(Status()).disabled(true)
                NavigationLink("Absent", value: Optional<Int>.none).buttonStyle(Status())
                NavigationLink("Plain", value: 3).buttonStyle(.plain)
                NavigationLink("Default", value: 4)
                NavigationLink("In place") { Text("Inline") }.buttonStyle(Status())
            }
            .navigationDestination(for: Int.self) { Text("Detail \($0)") }
        }
    }
    runtime.start(host: StubHost(), width: 390, height: 844)
    var frame = HostFrame(mock.lastTree!)
    func control(_ title: String) -> IsoFlat_Node? {
        flatNodes(frame.root) { ($0.tap != nil || param($0, "pressable") == "1") && findText($0, title) }.last
    }
    func rebuild() {
        settleLevels()
        frame = HostFrame(mock.lastTree!)
    }
    func down(_ title: String, _ value: String) {
        let press = control(title).flatMap { param($0, "press") }
        expect(frame.send(press, value), "press is routed for \(title)")
        rebuild()
    }
    expect(control("Default").flatMap { param($0, "button") } == "automatic", "a standalone link is a control")
    expect(control("Plain").flatMap { param($0, "button") } == "plain", "a plain link keeps its style")
    expect(countFlatTexts(frame.root, "Released") == 2, "two available links use the app's style")
    expect(countFlatTexts(frame.root, "Unavailable") == 2, "disabled and missing values reach the style")
    for label in ["Disabled", "Absent"] {
        let node = control(label)
        expect(node.flatMap { param($0, "disabled") } == "1", "the host disables \(label)")
        _ = frame.send(node?.tap)
        rebuild()
        expect(frame.shows("Live") && !frame.shows("Detail 2"), "no navigation for \(label)")
    }
    for (title, destination) in [("Live", "Detail 1"), ("In place", "Inline")] {
        down(title, "1")
        expect(control(title).map { findText($0, "Pressed") } == true, "a press reaches \(title)")
        expect(countFlatTexts(frame.root, "Pressed") == 1 && !frame.shows(destination), "a press alone never pushes")
        down(title, "0")
        expect(countFlatTexts(frame.root, "Pressed") == 0 && frame.shows("Live"), "cancelling keeps the current page")
        expect(frame.tap(title), "tap \(title)")
        rebuild()
        expect(frame.shows(destination), "the stack opens \(destination)")
        expect(frame.send(frame.hostViews("navstack").first?.edit, "back"), "the stack can pop")
        rebuild()
        expect(frame.shows(title) && !frame.shows(destination), "the link returns")
    }
}

private struct OwnerChecks: View {
    @State private var path = NavigationPath()
    @State private var outer = 0

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Text("Path \(path.count)")
                Text("Shell \(outer)")
                Button("Touch shell") { outer += 1 }
            }
            NavigationStack(path: $path) {
                VStack {
                    NavigationLink("Draft link") { CountingEditor(value: 0) }
                    NavigationLink("Value link", value: 1)
                }
                .navigationDestination(for: Int.self) { value in
                    VStack(spacing: 20) {
                        Text("Moon \(value)")
                        CountingEditor(value: value)
                        Button("Replace path") {
                            var other = NavigationPath()
                            other.append(2)
                            path = other
                        }
                    }
                }
            }
        }
    }
}

private struct CountingEditor: View {
    let value: Int
    @State private var revision = 0
    @State private var identity = 0

    var body: some View {
        VStack(spacing: 16) {
            Text("Value \(value)")
            HStack(spacing: 16) {
                Button("Revise") { revision += 1 }
                Button("Reidentify") { identity += 1 }
            }
            Text("Identity \(identity)")
            CounterOwner(revision: revision).id(identity)
        }
    }
}

private struct CounterOwner: View {
    let revision: Int
    @State private var owned = 0

    var body: some View {
        VStack(spacing: 16) {
            Text("Revision \(revision)")
            Text("Owner \(owned)")
            Button("Touch owner") { owned += 1 }
            CountingDraft()
        }
    }
}

private struct CountingDraft: View {
    @State private var edits = 0
    var body: some View {
        VStack(spacing: 16) {
            Text("Draft state")
            Text("Entries \(edits)")
            Button("Enter") { edits += 1 }
            NavigationLink("Insert value", value: 1)
            NavigationLink("Push detail") { Text("More information") }
        }
    }
}

@MainActor
private extension RouteHost {
    func checkEditor(depth: Int, value: Int, revision: Int, id: Int, owner: Int, entries: Int) {
        let frame = screen("Draft state", depth)
        expect(frame.shows("Shell 1"), "the shell survives the navigation change")
        guard let top = _navigationStackLevels(in: runtime.retainedTree!)?.top else {
            return expect(false, "missing stack around the editor")
        }
        for text in ["Value \(value)", "Revision \(revision)", "Identity \(id)",
                     "Owner \(owner)", "Entries \(entries)"] {
            expect(findTextInTree(top, text), "expected \(text) at depth \(depth), keeping levels \(keeps)")
        }
    }
}

@MainActor
private func withEditedDraft(atValue: Bool, _ change: (RouteHost) -> Void) {
    for keeps in [false, true] {
        let host = RouteHost(keeps: keeps)
        host.run({ OwnerChecks() }) {
            host.screen("Draft link", 0)
            host.tap("Touch shell")
            expect(host.screen("Draft link", 0).shows("Shell 1"), "the shell recorded the touch")
            host.tap(atValue ? "Value link" : "Draft link")
            let value = atValue ? 1 : 0
            host.checkEditor(depth: 1, value: value, revision: 0, id: 0, owner: 0, entries: 0)
            host.tap("Touch owner")
            host.checkEditor(depth: 1, value: value, revision: 0, id: 0, owner: 1, entries: 0)
            host.tap("Enter")
            host.checkEditor(depth: 1, value: value, revision: 0, id: 0, owner: 1, entries: 1)
            host.tap("Revise")
            host.checkEditor(depth: 1, value: value, revision: 1, id: 0, owner: 1, entries: 1)
            change(host)
        }
    }
}

/// On iOS 27.2, putting a value under an inline destination reset both
/// its owner and editor. Covering that destination and going Back kept both.
@MainActor
private func checkValueInsertedUnderEditor() {
    withEditedDraft(atValue: false) { host in
        host.tap("Push detail")
        host.screen("More information", 2)
        host.back()
        host.checkEditor(depth: 1, value: 0, revision: 1, id: 0, owner: 1, entries: 1)
        host.tap("Insert value")
        host.checkEditor(depth: 2, value: 0, revision: 0, id: 0, owner: 0, entries: 0)
        host.back()
        host.checkEditor(depth: 1, value: 1, revision: 0, id: 0, owner: 0, entries: 0)
    }
}

/// On iOS 27.2, replacing [1] with [2] at the same depth kept both
/// counters when the same destination declaration handled both values.
@MainActor
private func checkValueReplacedAtSameDepth() {
    withEditedDraft(atValue: true) { host in
        host.tap("Replace path")
        host.checkEditor(depth: 1, value: 2, revision: 1, id: 0, owner: 1, entries: 1)
    }
}

/// On iOS 27.2, changing only the owner's explicit id reset both its
/// counter and the child's. The revision above the owner stayed the same.
@MainActor
private func checkExplicitOwnerIdentity() {
    withEditedDraft(atValue: false) { host in
        host.tap("Reidentify")
        host.checkEditor(depth: 1, value: 0, revision: 1, id: 1, owner: 0, entries: 0)
    }
}

/// Both the inline screen and the value screen are the same view type.
/// A new value goes under the link, so the places these screens occupy
/// change. The inline editor remains on top with fresh state.
@MainActor
private func checkInlineEditor() {
    struct Editor: View {
        let name: String
        @State var edits = 0

        var body: some View {
            VStack(spacing: 24) {
                Text(name)
                Button("Mark") { edits += 1 }
                Text("Edits \(edits)")
                NavigationLink("Visit moon", value: 1)
                NavigationLink("Details") { Text("Detail") }
            }
        }
    }
    struct Root: View {
        @State private var path = NavigationPath()
        var body: some View {
            VStack {
                Text("Path \(path.count)")
                NavigationStack(path: $path) {
                    NavigationLink("Start") { Editor(name: "Draft") }
                        .navigationDestination(for: Int.self) { n in Editor(name: "Moon \(n)") }
                }
            }
        }
    }
    for keeps in [false, true] {
        let host = RouteHost(keeps: keeps)
        host.run({ Root() }) {
            @MainActor func check(_ name: String, _ edits: Int, _ depth: Int, _ path: Int) -> String? {
                let frame = host.screen(name, depth)
                expect(frame.shows("Path \(path)"), "bound path at \(name) depth \(depth) is \(path)")
                guard let stack = _navigationStackLevels(in: host.runtime.retainedTree!) else {
                    expect(false, "missing stack at \(name)")
                    return nil
                }
                expect(findTextInTree(stack.top, "Edits \(edits)"),
                       "\(name) at depth \(depth) has \(edits) edits, keeping levels \(keeps)")
                return stack.params["levelKeys"]?.split(separator: "\u{1E}").last.map(String.init)
            }
            host.screen("Start", 0)
            host.tap("Start")
            _ = check("Draft", 0, 1, 0)
            host.tap("Mark")
            let draft = check("Draft", 1, 1, 0)
            host.tap("Visit moon")
            let moved = check("Draft", 0, 2, 1)
            expect(draft != nil && moved != nil && draft != moved, "the inline screen gets a fresh host key at its new place")
            host.tap("Details")
            host.screen("Detail", 3)
            host.back()
            _ = check("Draft", 0, 2, 1)
            host.back()
            let moon = check("Moon 1", 0, 1, 1)
            expect(moon != nil && moon != draft && moon != moved, "the new value owns a different host key")
            host.back()
            host.screen("Start", 0)
            host.tap("Start")
            let fresh = check("Draft", 0, 1, 0)
            expect(fresh != nil && fresh != draft && fresh != moved, "reopening a popped editor starts afresh")
        }
    }
}

/// Switching from an unbound stack to a custom binding with the same value
/// path is still a change of source. It is not another render of the link.
@MainActor
private func checkAdoptedPath() {
    struct Screen: View {
        let bound: Bool
        @State var saved = NavigationPath([1])
        var body: some View {
            let root = NavigationLink("Editor") { NavigationLink("Insert", value: 1) }
                .navigationDestination(for: Int.self) { Text("Item \($0)") }
            let binding = Binding(get: { saved }, set: { saved = $0 })
            return bound ? NavigationStack(path: binding) { root } : NavigationStack { root }
        }
    }
    for keeps in [false, true] {
        var bound = false
        let host = RouteHost(keeps: keeps)
        host.run({ Screen(bound: bound) }) {
            host.screen("Editor", 0)
            host.tap("Editor")
            host.screen("Insert", 1)
            host.tap("Insert")
            host.screen("Insert", 2)
            bound = true
            host.runtime.setNeedsRender()
            host.screen("Item 1", 1)
            host.back()
            host.screen("Editor", 0)
        }
    }
}

/// A hidden screen's modifier also moves to a different depth. Replaying
/// its old title registration would put that title on the new value.
@MainActor
private func checkShiftedHeading() {
    for keeps in [false, true] {
        let host = RouteHost(keeps: keeps)
        host.run({
            NavigationStack {
                NavigationLink("Edit") {
                    NavigationLink("Details") { NavigationLink("Add", value: 1) }
                        .navigationTitle("Draft")
                }
                .navigationDestination(for: Int.self) { Text("Moon \($0)") }
            }
        }) {
            @MainActor func verify(_ label: String, _ depth: Int, _ title: String) {
                host.screen(label, depth)
                let stack = _navigationStackLevels(in: host.runtime.retainedTree!)
                expect(stack?.params["title"] == title, "title on \(label) at depth \(depth), keeping levels \(keeps): \(stack?.params["title"] ?? "missing")")
            }
            verify("Edit", 0, "")
            host.tap("Edit")
            verify("Details", 1, "Draft")
            host.tap("Details")
            verify("Add", 2, "")
            host.tap("Add")
            verify("Add", 3, "")
            host.back()
            verify("Details", 2, "Draft")
            host.back()
            verify("Moon 1", 1, "")
        }
    }
}

/// The getter may read the path after the body did, or consult an extra
/// state while producing the same path. Neither replaces the binding.
@MainActor
private func checkConditionalPathReads() {
    enum Change { case readEarlier, includeSuffix, replace }
    struct Screen: View {
        let change: Change
        @State var path: [Int] = []
        @State var suffix: [Int] = []
        @State var backup = [1]
        @State var flipped = false

        var body: some View {
            let binding = Binding(get: {
                switch change {
                case .readEarlier: return path
                case .includeSuffix: return flipped ? path + suffix : path
                case .replace: return flipped ? backup : path
                }
            }, set: { values in
                if change == .replace && flipped { backup = values } else { path = values }
            })
            VStack {
                Button("Flip") { flipped.toggle() }
                Text(change == .readEarlier && flipped ? "Count \(path.count)" : "Path")
                NavigationStack(path: binding) {
                    NavigationLink("Edit") { NavigationLink("Insert", value: 1) }
                        .navigationDestination(for: Int.self) { Text("Value \($0)") }
                }
            }
        }
    }
    for keeps in [false, true] {
        for change in [Change.readEarlier, .includeSuffix, .replace] {
            let host = RouteHost(keeps: keeps)
            host.run({ Screen(change: change) }) {
                host.screen("Edit", 0)
                host.tap("Edit")
                host.screen("Insert", 1)
                host.tap("Insert")
                host.screen("Insert", 2)
                host.tap("Flip")
                if change != .replace {
                    let shown = host.screen("Insert", 2)
                    if change == .readEarlier {
                        expect(shown.shows("Count 1"), "the view read the path before building the stack")
                    }
                    host.tap("Flip")
                    host.screen("Insert", 2)
                    host.back()
                }
                host.screen("Value 1", 1)
                host.back()
                host.screen("Edit", 0)
            }
        }
    }
}
