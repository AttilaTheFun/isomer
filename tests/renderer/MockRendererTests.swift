// Exercises the pluggable-renderer contract with a mock: the runtime hands
// every frame's canonical tree to whatever `Renderer.bind(_:)` installed —
// it cannot ask what kind of renderer it is. The mock records the trees; the
// checks assert the render cadence, the canonical (semantic-chrome) shape,
// and the serialized form. A plain executable (no XCTest), exits non-zero
// on failure; wrapped as a sh_test.

import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import Observation
import IsomerSwiftUI
import IsomerWire
import SwiftProtobuf

struct ToggleScreen: View {
    var body: some View {
        VStack {
            Text("Settings")
            Toggle("Enabled", isOn: Binding(get: { flag }, set: { flag = $0 }))
        }
    }
}

nonisolated(unsafe) var flag = false
nonisolated(unsafe) var picked: String? = nil

/// What a view's `.task` did, counted from the tasks themselves.
final class TaskLog: @unchecked Sendable {
    private let lock = NSLock()
    private var startedCount = 0
    private var cancelledCount = 0
    func start() { lock.lock(); startedCount += 1; lock.unlock() }
    func cancel() { lock.lock(); cancelledCount += 1; lock.unlock() }
    var started: Int { lock.lock(); defer { lock.unlock() }; return startedCount }
    var cancelled: Int { lock.lock(); defer { lock.unlock() }; return cancelledCount }
}

let taskLog = TaskLog()
nonisolated(unsafe) var taskShown = true
nonisolated(unsafe) var taskID = 1

/// A view with a task that runs until it is cancelled, as a `for await`
/// loop over a stream does.
struct TaskScreen: View {
    var body: some View {
        VStack {
            Text("Tasks")
            if taskShown {
                Text("Watching").task(id: taskID) {
                    taskLog.start()
                    while !Task.isCancelled { try? await Task.sleep(nanoseconds: 5_000_000) }
                    taskLog.cancel()
                }
            }
        }
    }
}

/// `.task(id:)` cancels its task when the id changes and when the view
/// disappears, as SwiftUI does.
@MainActor
func checkTaskCancellation(_ mock: MockRenderer) {
    // The tasks run on the main actor, as the view they belong to does: let
    // the main run loop turn so they do.
    func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.15)) }
    // What a component-system renderer does with each tree: serialize it,
    // then fire the lifecycle the encoder collected.
    @MainActor
    func frame() {
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        guard let tree = mock.lastTree else { return }
        let encoder = FlatTreeEncoder()
        _ = encoder.encode(root: tree)
        Runtime.shared.fireTreeAppearances(encoder.appearances, disappearances: encoder.disappearances)
    }
    Runtime.shared.installRootView { TaskScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    frame(); settle()
    expect(taskLog.started == 1 && taskLog.cancelled == 0, "a task starts when its view appears (started \(taskLog.started), cancelled \(taskLog.cancelled))")
    taskID = 2
    frame(); frame(); settle()
    expect(taskLog.started == 2 && taskLog.cancelled == 1, "a changed id cancels the task and starts another (started \(taskLog.started), cancelled \(taskLog.cancelled))")
    taskShown = false
    frame(); settle()
    expect(taskLog.started == 2 && taskLog.cancelled == 2, "the task is cancelled when its view disappears (started \(taskLog.started), cancelled \(taskLog.cancelled))")
    taskShown = true
    frame(); settle()
    expect(taskLog.started == 3, "the task starts again when the view comes back (started \(taskLog.started))")
    taskShown = false
    frame(); settle()
}

nonisolated(unsafe) var changeShown = true
nonisolated(unsafe) var changeValue = 0
nonisolated(unsafe) var changesSeen: [String] = []

/// A view with an `.onChange` that can leave the tree and come back, as a
/// pushed screen does.
struct ChangeScreen: View {
    var body: some View {
        VStack {
            Text("Changes")
            if changeShown {
                Text("Watching").onChange(of: changeValue) { old, new in changesSeen.append("\(old)→\(new)") }
            }
        }
    }
}

/// `.onChange` reports a change while its view is in the tree; a view that
/// left and came back starts afresh, as SwiftUI's does, and reports no
/// change against the value its predecessor last saw (Visor's chat, pushed
/// again, took its transcript for one let go of while on screen).
@MainActor
func checkOnChangeAfterReappearing(_ mock: MockRenderer) {
    @MainActor
    func frame() {
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        guard let tree = mock.lastTree else { return }
        let encoder = FlatTreeEncoder()
        _ = encoder.encode(root: tree)
        Runtime.shared.fireTreeAppearances(encoder.appearances, disappearances: encoder.disappearances)
    }
    Runtime.shared.installRootView { ChangeScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    frame()
    expect(changesSeen.isEmpty, "no change on first appearance (\(changesSeen))")
    changeValue = 1
    frame()
    expect(changesSeen == ["0→1"], "a change while shown is reported once (\(changesSeen))")
    changeShown = false
    frame()
    changeValue = 2
    frame()
    changeShown = true
    frame()
    expect(changesSeen == ["0→1"], "a view back in the tree reports no change against the value it saw before it left (\(changesSeen))")
    changeValue = 3
    frame()
    expect(changesSeen == ["0→1", "2→3"], "and reports the next change from the value it came back with (\(changesSeen))")
}

nonisolated(unsafe) var branchWide = false
nonisolated(unsafe) var branchValue = 0
nonisolated(unsafe) var branchChanges: [String] = []

/// An `.onChange` on a `Group` whose content swaps, as a page with a narrow
/// layout and a wide one does.
struct BranchScreen: View {
    var body: some View {
        Group {
            if branchWide {
                HStack { Text("Side"); Text("Wide") }
            } else {
                VStack { Text("Narrow") }
            }
        }.onChange(of: branchValue) { old, new in branchChanges.append("\(old)→\(new)") }
    }
}

/// The value an `.onChange` compares against outlives a swap of the branch
/// it is on: a change in the very next frame is reported (a page resized
/// past its breakpoint, then sent to another address at once, kept showing
/// the old one).
@MainActor
func checkOnChangeAcrossBranches(_ mock: MockRenderer) {
    @MainActor
    func frame() {
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        guard let tree = mock.lastTree else { return }
        let encoder = FlatTreeEncoder()
        _ = encoder.encode(root: tree)
        Runtime.shared.fireTreeAppearances(encoder.appearances, disappearances: encoder.disappearances)
    }
    Runtime.shared.installRootView { BranchScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    frame()
    branchWide = true
    frame()
    expect(branchChanges.isEmpty, "swapping the branch is no change (\(branchChanges))")
    branchValue = 1
    frame()
    expect(branchChanges == ["0→1"], "a change right after the branch swapped is reported (\(branchChanges))")
    branchWide = false
    branchValue = 2
    frame()
    expect(branchChanges == ["0→1", "1→2"], "and one in the same frame as the swap (\(branchChanges))")
    branchValue = 3
    frame()
    expect(branchChanges == ["0→1", "1→2", "2→3"], "and the one after it (\(branchChanges))")
}

nonisolated(unsafe) var stateMacroMade = 0
nonisolated(unsafe) var stateMacroDidSet: [Int] = []
nonisolated(unsafe) var stateMacroRebuilds = 0

func makeStateMacroValue() -> Int {
    stateMacroMade += 1
    return 7
}

/// `@State` is SwiftUI's macro (Macros.swift): a private state with an
/// initial value is a LazyState, its value made once; an observer runs
/// around the write.
struct StateMacroScreen: View {
    @State private var made = makeStateMacroValue()
    @State var count = 0 {
        didSet { stateMacroDidSet.append(count) }
    }

    var body: some View {
        Text("made \(made) count \(count)")
            .onAppear { count += 1 }
    }
}

struct StateMacroRoot: View {
    var body: some View {
        // Read, so a frame builds this body (and so a new StateMacroScreen) again.
        let _ = stateMacroRebuilds
        VStack { StateMacroScreen() }
    }
}

@MainActor
func checkStateMacro(_ mock: MockRenderer) {
    @MainActor
    func frame() {
        stateMacroRebuilds += 1
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        guard let tree = mock.lastTree else { return }
        let encoder = FlatTreeEncoder()
        _ = encoder.encode(root: tree)
        Runtime.shared.fireTreeAppearances(encoder.appearances, disappearances: encoder.disappearances)
    }
    Runtime.shared.installRootView { StateMacroRoot() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    frame()
    frame()
    frame()
    #if compiler(>=6.4)
    // (The property wrapper, before 6.4, makes it with each view value.)
    expect(stateMacroMade == 1, "a private @State's initial value is made once, however often its view is made (\(stateMacroMade))")
    #endif
    expect(stateMacroDidSet == [1], "didSet runs after the write, with the new value (\(stateMacroDidSet))")
    expect(findTextInTree(mock.lastTree!, "made 7 count 1"), "the view reads both states")
}

/// An alert with a dismissive action, as Visor's "Sign In to Claude" has.
struct RoleAlertScreen: View {
    var body: some View {
        Text("Behind").alert("Sign In", isPresented: .constant(true)) {
            Button("Open Sign-In Page") {}
            Button("Later", role: .cancel) {}
            Button("Remove", role: .destructive) {}
        } message: {
            Text("A session needs signing in.")
        }
    }
}

/// Every value of a param with the key, in tree order.
func allParams(_ node: IsoFlat_Node, key: String) -> [String] {
    var out = node.params.filter { $0.key == key }.compactMap(\.value)
    for child in node.ch { out += allParams(child, key: key) }
    return out
}

/// A button's role travels by its plain name ("cancel", "destructive"),
/// what the hosts read: Compose orders an alert's actions by it, the Apple
/// tree view gives its buttons the role, React styles a destructive one.
@MainActor
func checkButtonRoles(_ mock: MockRenderer) {
    Runtime.shared.installRootView { RoleAlertScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    guard let tree = mock.lastTree else { return expect(false, "an alert renders") }
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: tree))
    let root = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    let roles = allParams(root, key: "role")
    expect(roles == ["cancel", "destructive"], "the alert's buttons carry their roles by name (\(roles))")
}

/// A sheet's bar as Visor's question sheet has it: Skip, and Send disabled
/// until something is answered.
struct DisabledBarScreen: View {
    var answered = false

    var body: some View {
        NavigationStack {
            Text("Which way?")
                .navigationTitle("Question")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Skip") {} }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Send") {}.disabled(!answered)
                    }
                }
        }
    }
}

/// A disabled bar item says so (params "leadingDisabled"/"trailingDisabled",
/// per item), as the hosts draw the bar from its items' titles alone and
/// would show it enabled otherwise; with none disabled, nothing is added.
@MainActor
func checkDisabledBarItems(_ mock: MockRenderer) {
    func params(answered: Bool) -> (leading: [String], trailing: [String]) {
        Runtime.shared.installRootView { DisabledBarScreen(answered: answered) }
        Runtime.shared.start(host: StubHost(), width: 320, height: 480)
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        guard let tree = mock.lastTree else { return ([], []) }
        var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: tree))
        let root = getRoot(byteBuffer: &buffer) as IsoFlat_Node
        return (allParams(root, key: "leadingDisabled"), allParams(root, key: "trailingDisabled"))
    }
    let waiting = params(answered: false)
    expect(waiting.trailing == ["1"], "Send, disabled, is marked so (\(waiting.trailing))")
    expect(waiting.leading.allSatisfy { $0 != "1" }, "Skip is not (\(waiting.leading))")
    let ready = params(answered: true)
    expect(ready.trailing.allSatisfy { $0.isEmpty } && ready.leading.allSatisfy { $0.isEmpty },
           "with nothing disabled the lists are empty (\(ready.leading), \(ready.trailing))")
}

/// A disabled segmented picker keeps its appearance and has no edit action.
@MainActor
func checkDisabledPicker(_ mock: MockRenderer) {
    Runtime.shared.installRootView {
        Picker("Flavor", selection: .constant(1)) {
            Text("Vanilla").tag(0)
            Text("Chocolate").tag(1)
        }.pickerStyle(.segmented).disabled(true)
    }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    guard let tree = mock.lastTree else { return expect(false, "picker tree") }
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: tree))
    let root = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    guard let picker = flatNodes(root, where: { $0.view == "picker" }).first else {
        return expect(false, "picker encoded")
    }
    expect(picker.edit == nil && allParams(picker, key: "disabled") == ["1"], "disabled picker")
}

/// Pickers in and out of a Form's rows, as Visor's New Session has its
/// agent's: one in a section's row, one above the form, and one in a sheet
/// presented from a row.
struct FormPickerScreen: View {
    @State private var agent = 0
    @State private var mode = 0
    var body: some View {
        VStack {
            Picker("Outside", selection: $mode) { Text("One").tag(0); Text("Two").tag(1) }
                .pickerStyle(.segmented)
            Form {
                Section {
                    Picker("Agent", selection: $agent) { Text("Claude Code").tag(0); Text("Codex").tag(1) }
                        .pickerStyle(.menu)
                    Text("Row")
                        .sheet(isPresented: .constant(true)) {
                            Picker("In sheet", selection: $mode) { Text("One").tag(0); Text("Two").tag(1) }
                        }
                }
            }
        }
    }
}

/// A picker in a Form's row is marked `formRow` (the web and Compose then
/// draw its title beside its value, a segmented one across the row, as
/// SwiftUI does there); one outside a form, or in a sheet presented from a
/// row, is not.
@MainActor
func checkPickerInFormRow(_ mock: MockRenderer) {
    Runtime.shared.installRootView { FormPickerScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    guard let tree = mock.lastTree else { expect(false, "a tree"); return }
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: tree))
    let root = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    var marks: [String: String] = [:]
    func walk(_ node: IsoFlat_Node) {
        if node.view == "picker" {
            let title = node.params.first { $0.key == "title" }?.value ?? ""
            marks[title] = node.params.first { $0.key == "formRow" }?.value ?? ""
        }
        node.ch.forEach(walk)
    }
    walk(root)
    expect(marks["Agent"] == "1", "the row's picker is marked (\(marks))")
    expect(marks["Outside"] == "", "the one above the form is not (\(marks))")
    expect(marks["In sheet"] == "", "nor the one in a sheet presented from a row (\(marks))")
}

/// Value-based navigation, as Releases' tabs use it: a stack bound to a
/// path of routes, links that push a value, and the destination for the
/// routes' type.
enum ValueRoute: Hashable { case detail(Int) }

@Observable final class ValueNavModel {
    var path: [ValueRoute]
    init(path: [ValueRoute] = []) { self.path = path }
}

struct ValueNavScreen: View {
    @Bindable var model: ValueNavModel
    var body: some View {
        NavigationStack(path: $model.path) {
            VStack {
                NavigationLink("Open 7", value: ValueRoute.detail(7))
            }
            .navigationDestination(for: ValueRoute.self) { route in
                switch route {
                case .detail(let number): ValueDetail(number: number)
                }
            }
        }
    }
}

/// A pushed screen with state of its own, as Releases' build page has
/// (its Install button shows what it is doing).
struct ValueDetail: View {
    let number: Int
    @State private var pressed = false
    var body: some View {
        VStack {
            Text("Detail \(number)")
            Button(pressed ? "Pressed" : "Press") { pressed = true }
        }
    }
}

/// A link with a value pushes it onto the bound path and its destination
/// shows; Back takes it off the path; the app setting the path shows its
/// screen; and an app that starts on a path shows its screen at once (the
/// root built once, out of sight, for the destination it declares).
@MainActor
func checkValueNavigation(_ mock: MockRenderer) {
    let model = ValueNavModel()
    Runtime.shared.installRootView { ValueNavScreen(model: model) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    expect(findTextInTree(mock.lastTree!, "Open 7") && !findTextInTree(mock.lastTree!, "Detail 7"), "the root shows first")
    let encoder = FlatTreeEncoder()
    _ = encoder.encode(root: mock.lastTree!)
    guard let tap = encoder.handlers.keys.filter({ $0.hasSuffix(".tap") }).sorted().first else {
        expect(false, "the value link is a tap target")
        return
    }
    Runtime.shared.installTreeHandlers(encoder.handlers)
    Runtime.shared.hostViewEvent(id: tap, value: "")
    Runtime.shared.renderFrame()
    expect(model.path == [.detail(7)], "the link put its value on the path (\(model.path))")
    expect(findTextInTree(mock.lastTree!, "Detail 7"), "the destination for the value shows")
    // The pushed screen's own state: its button pressed, it shows so.
    let pushed = FlatTreeEncoder()
    _ = pushed.encode(root: mock.lastTree!)
    if let press = pushed.handlers.keys.filter({ $0.hasSuffix(".tap") }).sorted().first {
        Runtime.shared.installTreeHandlers(pushed.handlers)
        Runtime.shared.hostViewEvent(id: press, value: "")
        Runtime.shared.renderFrame()
        expect(findTextInTree(mock.lastTree!, "Pressed"), "a pushed screen's state changes show")
    } else {
        expect(false, "the pushed screen's button is a tap target")
    }
    expect(Runtime.shared.handleBackButton(), "Back is taken")
    Runtime.shared.renderFrame()
    expect(model.path.isEmpty, "Back took the value off the path (\(model.path))")
    expect(findTextInTree(mock.lastTree!, "Open 7"), "the root shows again")
    model.path = [.detail(3)]
    Runtime.shared.renderFrame()
    expect(findTextInTree(mock.lastTree!, "Detail 3"), "the app setting the path shows its screen")

    let started = ValueNavModel(path: [.detail(5)])
    Runtime.shared.installRootView { ValueNavScreen(model: started) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    expect(findTextInTree(mock.lastTree!, "Detail 5"), "an app started on a path shows its screen")
}

struct RowLinkScreen: View {
    @Binding var path: [Int]
    var body: some View {
        NavigationStack(path: $path) {
            List {
                NavigationLink(value: 1) {
                    VStack(alignment: .leading) {
                        Text("Row one")
                        Text("Its company")
                    }
                }
                .padding(.vertical, 4)
                NavigationLink("Row two", value: 2)
            }
            .navigationDestination(for: Int.self) { Text("Opened \($0)") }
        }
    }
}

/// A List's row that is a NavigationLink opens from anywhere in the row,
/// its insets too, as SwiftUI's does: the row's cell takes the tap (and
/// draws the press), not the link's label inside the cell's padding; under
/// a modifier's wrapper too.
@MainActor
func checkListRowLinkIsWholeRow(_ mock: MockRenderer) {
    var path: [Int] = []
    let binding = Binding(get: { path }, set: { path = $0 })
    Runtime.shared.installRootView { RowLinkScreen(path: binding) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    let frame = HostFrame(mock.lastTree!)
    guard let list = flatNodes(frame.root, where: { $0.kind == .scroll }).first, let column = list.ch.first else {
        expect(false, "the list is in the tree")
        return
    }
    for label in ["Row one", "Row two"] {
        guard let cell = column.ch.first(where: { findText($0, label) }) else {
            expect(false, "\(label)'s cell is in the list")
            continue
        }
        expect(cell.tap != nil, "\(label)'s cell takes the tap")
        expect(flatNodes(cell, where: { $0.tap != nil }).count == 1, "\(label)'s link inside its cell takes none of its own")
    }
    expect(frame.tap("Row one"), "the row is a tap target")
    expect(path == [1], "the row's tap opened its link (\(path))")
    expect(findTextInTree(mock.lastTree!, "Opened 1"), "the link's destination shows")
}

private struct PaddedLinkContent: View {
    var body: some View {
        NavigationLink { Text("Padded destination") } label: { Text("Open padded") }
    }
}

/// Padding creates a fresh box around a reusable link. The cell still owns
/// the whole-row action, including after a change to the list's appearance.
@MainActor
private func checkRewrappedRowLink() {
    let runtime = Runtime(), mock = MockRenderer()
    Runtime.run(in: runtime) {
        Renderer.bind(mock)
        var local = ColorScheme.light
        runtime.installRootView {
            NavigationStack {
                List {
                    PaddedLinkContent().environment(\.colorScheme, .light)
                        .padding(.vertical, 4).tag(1)
                }.environment(\.colorScheme, local)
            }
        }
        runtime.start(host: StubHost(), width: 320, height: 300)
        expect(HostFrame(mock.lastTree!).tapTarget("Open padded") != nil, "padded link starts enabled")
        local = .dark
        runtime.setNeedsRender()
        runtime.renderFrame()
        let frame = HostFrame(mock.lastTree!)
        guard let cell = flatNodes(frame.root, where: { param($0, "cell") == "row" }).first,
              findText(cell, "Open padded") else { return expect(false, "missing padded row") }
        expect(flatNodes(cell, where: { $0.tap != nil }).count == 1, "padded link has one tap")
        guard frame.send(cell.tap) else { return expect(false, "rebuilt cell lost its whole-row action") }
        expect(HostFrame(mock.lastTree!).shows("Padded destination"), "padded link opens its destination")
    }
}

/// Where Isomer draws the navigation itself, every frame makes the rows'
/// cells anew, round links that may be kept: the rows still open.
@MainActor
private func checkKeptRowLinkDrawn() {
    let runtime = Runtime(), host = StubHost()
    Runtime.run(in: runtime) {
        Renderer.bind(DrawnBenchRenderer())
        var tick = 0
        runtime.installRootView {
            NavigationStack {
                List {
                    Text("Tick \(tick)")
                    PaddedLinkContent()
                }
            }
        }
        var drawn: [String: (Double, Double)] = [:]
        host.onTextCenter = { drawn[$0] = ($1, $2) }
        runtime.start(host: host, width: 320, height: 600)
        for frame in 1...3 {
            tick = frame
            drawn = [:]
            runtime.setNeedsRender()
            runtime.renderFrame()
        }
        guard drawn["Tick 3"] != nil, let (x, y) = drawn["Open padded"] else {
            return expect(false, "the drawn list shows its rows, got \(drawn.keys.sorted())")
        }
        // Beside the label, which has no tap of its own.
        runtime.pointerEvent(kind: 0, x: x + 60, y: y)
        runtime.pointerEvent(kind: 1, x: x + 60, y: y)
        drawn = [:]
        runtime.renderFrame()
        expect(drawn["Padded destination"] != nil, "a drawn row whose link was kept opens, got \(drawn.keys.sorted())")
    }
}

private struct ReplaceableLink: View {
    let value: Int?
    var body: some View { NavigationLink("Replaceable", value: value) }
}

/// Keeping the same tagged row is insufficient to recover a tap. A new
/// link with no value must stay inert, and a later link owns its own route.
@MainActor
private func checkReplacedRowLink() {
    let runtime = Runtime(), mock = MockRenderer()
    Runtime.run(in: runtime) {
        Renderer.bind(mock)
        var path: [Int] = []
        let binding = Binding(get: { path }, set: { path = $0 })
        var item: Int? = 1
        var identity = 1
        runtime.installRootView {
            NavigationStack(path: binding) {
                List {
                    ReplaceableLink(value: item).id(identity).padding(.vertical, 4).tag(1)
                }.navigationDestination(for: Int.self) { Text("Replacement \($0)") }
            }
        }
        runtime.start(host: StubHost(), width: 320, height: 300)
        expect(HostFrame(mock.lastTree!).tapTarget("Replaceable") != nil, "first link is enabled")
        let steps: [(Int, Int?)] = [(1, nil), (1, 2), (2, nil), (2, 3), (2, 3)]
        for (id, value) in steps {
            identity = id
            item = value
            runtime.setNeedsRender()
            runtime.renderFrame()
            let frame = HostFrame(mock.lastTree!)
            expect(frame.shows("Replaceable") && (frame.tapTarget("Replaceable") != nil) == (value != nil),
                   "link \(id), value \(String(describing: value))")
        }
        expect(HostFrame(mock.lastTree!).tap("Replaceable") && path == [3], "only the new link handles the tap")
        expect(HostFrame(mock.lastTree!).shows("Replacement 3"), "the current destination opens")
    }
}

/// The same tagged subtree can survive a list entering and leaving selection.
/// The selection must use today's binding and tag, and its row still opens
/// its link, as SwiftUI's does; left, the row only opens it.
@MainActor
private func checkSwitchingRowLink() {
    for leaves in [false, true] { checkSwitchingRowLink(leaves: leaves) }
}

@MainActor
private func checkSwitchingRowLink(leaves: Bool) {
    let runtime = Runtime(), mock = MockRenderer()
    Runtime.run(in: runtime) {
        Renderer.bind(mock)
        var first: Int?, second: Int?
        var selection: Binding<Int?>?
        var tag = 1
        runtime.installRootView {
            NavigationStack {
                List(selection: selection) { PaddedLinkContent().tag(tag) }
            }
        }
        runtime.start(host: StubHost(), width: 320, height: 300)
        expect(HostFrame(mock.lastTree!).tapTarget("Open padded") != nil, "starts navigable")
        selection = Binding(get: { first }, set: { first = $0 })
        runtime.setNeedsRender()
        runtime.renderFrame()
        let selected = HostFrame(mock.lastTree!)
        expect(flatNodes(selected.root, where: { $0.tap != nil && findText($0, "Open padded") }).count == 1,
               "the row selects, and the link in it takes no tap of its own")
        selection = leaves ? nil : Binding(get: { second }, set: { second = $0 })
        tag = 2
        runtime.setNeedsRender()
        runtime.renderFrame()
        let selecting = HostFrame(mock.lastTree!)
        guard let cell = flatNodes(selecting.root, where: { param($0, "cell") == "row" }).first,
              flatNodes(cell, where: { $0.tap != nil }).count == 1,
              selecting.send(cell.tap) else { return expect(false, "the row has one tap") }
        expect(second == (leaves ? nil : 2) && first == nil,
               leaves ? "without a selection the row chooses nothing" : "the new binding and tag alone receive the cell tap")
        expect(HostFrame(mock.lastTree!).shows("Padded destination"), "the link opens")
    }
}

private struct ChangingRowLink: View {
    let capture: @MainActor (Binding<Int>) -> Void
    @State private var route = 1

    var body: some View {
        let _ = capture($route)
        let value = route
        NavigationLink { Text("Route \(value)") } label: { Text("Row \(value)") }
            .disabled(value == 0)
    }
}

/// Change the actual child below the padding. A retained cell cannot keep
/// opening route 1 once that child disables itself or changes destination.
@MainActor
private func checkChangingRowLink() {
    for partial in [false, true] {
        let runtime = Runtime(), mock = MockRenderer()
        Runtime.run(in: runtime) {
            Renderer.bind(mock)
            runtime.partialFramesEnabled = partial
            runtime.verifyPartialFrames = false
            var route: Binding<Int>?
            runtime.installRootView {
                NavigationStack {
                    List { ChangingRowLink(capture: { route = $0 }).padding(.vertical, 4).tag(1) }
                }
            }
            runtime.start(host: StubHost(), width: 320, height: 300)
            guard let route, HostFrame(mock.lastTree!).tapTarget("Row 1") != nil else {
                return expect(false, "missing initial stateful link")
            }
            route.wrappedValue = 0
            runtime.renderFrame()
            let disabled = HostFrame(mock.lastTree!)
            expect(disabled.shows("Row 0") && disabled.tapTarget("Row 0") == nil,
                   "disabled row has no old tap, partial enabled \(partial)")
            route.wrappedValue = 2
            runtime.renderFrame()
            let ready = HostFrame(mock.lastTree!)
            guard let cell = flatNodes(ready.root, where: { param($0, "cell") == "row" }).first,
                  findText(cell, "Row 2") else { return expect(false, "missing updated link") }
            expect(flatNodes(cell, where: { $0.tap != nil }).count == 1, "one action, partial enabled \(partial)")
            // Another destination alone: built in place where that is on.
            let before = runtime.partialFrameCount
            route.wrappedValue = 3
            runtime.renderFrame()
            expect(runtime.partialFrameCount == before + (partial ? 1 : 0), "the link alone is built again")
            let moved = HostFrame(mock.lastTree!)
            guard let row = flatNodes(moved.root, where: { param($0, "cell") == "row" }).first, findText(row, "Row 3") else {
                return expect(false, "missing the link's new label")
            }
            expect(flatNodes(row, where: { $0.tap != nil }).count == 1, "still one action, partial enabled \(partial)")
            expect(moved.send(row.tap) && HostFrame(mock.lastTree!).shows("Route 3"),
                   "the whole row opens its current destination, partial enabled \(partial)")
        }
    }
}

/// A List's sections with footers, as Releases' build page has them (the
/// footer says why an install did not go through).
struct ListFooterScreen: View {
    var body: some View {
        List {
            Section {
                Text("First row")
            } header: {
                Text("Heading")
            } footer: {
                Text("Footer words")
            }
            Section {
                Text("Second row")
            }
        }
    }
}

/// A List's section footer is built, after its rows, as a cell of its own
/// ("footer" on hosts that draw their own lists).
@MainActor
func checkListSectionFooter(_ mock: MockRenderer) {
    Runtime.shared.installRootView { ListFooterScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    guard let tree = mock.lastTree else { expect(false, "a tree"); return }
    expect(findTextInTree(tree, "Footer words"), "the section's footer is built")
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: tree))
    let root = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    var order: [String] = []
    func walk(_ node: IsoFlat_Node) {
        if let cell = node.params.first(where: { $0.key == "cell" })?.value { order.append(cell) }
        node.ch.forEach(walk)
    }
    walk(root)
    expect(order.contains("footer"), "a footer cell (\(order))")
    if let footer = order.firstIndex(of: "footer"), let firstRow = order.firstIndex(of: "row") {
        expect(firstRow < footer, "the footer after its section's row (\(order))")
    }
}

/// A menu floated above its box by its top guide, as AgentUI's composer
/// floats its suggestions: `.overlay(alignment: .topLeading) { menu
/// .alignmentGuide(.top) { $0[.bottom] + 8 } }`.
struct GuidedOverlayScreen: View {
    var body: some View {
        Color.blue.frame(width: 200, height: 50)
            .overlay(alignment: .topLeading) {
                Text("Menu").alignmentGuide(.top) { $0[.bottom] + 8 }
            }
    }
}

/// The guide moves the menu by its default top (0) less the value computed
/// (its height and 8) once its size is measured, hidden until then; a size
/// the host reports before the frame that registers the reader is kept.
@MainActor
func checkAlignmentGuideInOverlay(_ mock: MockRenderer) {
    Runtime.shared.installRootView { GuidedOverlayScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    // One encoder across frames, as a host's renderer keeps (its cache of
    // flattened subtrees with them).
    let encoder = FlatTreeEncoder()
    func flat() -> IsoFlat_Node? {
        guard let tree = mock.lastTree else { return nil }
        var buffer = ByteBuffer(bytes: encoder.encode(root: tree))
        return getRoot(byteBuffer: &buffer) as IsoFlat_Node
    }
    func find(_ node: IsoFlat_Node, _ match: (IsoFlat_Node) -> Bool) -> IsoFlat_Node? {
        if match(node) { return node }
        for index in 0..<node.ch.count { if let found = find(node.ch[index], match) { return found } }
        return nil
    }
    guard let before = flat(), let reader = find(before, { node in node.params.contains { $0.key == "geo" } }),
          let id = reader.params.first(where: { $0.key == "geo" })?.value else {
        expect(false, "the guided menu has a geometry reader")
        return
    }
    expect(find(before, { ($0.offsetY ?? 0) != 0 }) == nil, "no shift before the menu is measured")
    Runtime.shared.hostViewEvent(id: id, value: "60x20@0,0")
    // A reader's content is built as the tree is encoded (as a host's frame
    // encodes it): its state written there shows in the frame after.
    var after: IsoFlat_Node?
    for round in 0..<4 {
        Runtime.shared.renderFrame()
        after = flat()
        print("  guide round \(round): offsetY \(String(describing: after.flatMap { find($0, { $0.offsetY != nil }) }?.offsetY))")
    }
    guard let after else { expect(false, "a tree after the measurement"); return }
    let shifted = find(after, { $0.offsetY != nil })
    expect(shifted?.offsetY == -28, "the menu moved up by its height and 8 (\(String(describing: shifted?.offsetY)))")
    expect(shifted?.params.contains { $0.key == "float" && $0.value == "1" } == true,
           "moved out of its overlay, it floats above the screen's chrome")

    // In a stack a guide moves its view within the stack: it does not float.
    Runtime.shared.installRootView {
        VStack(alignment: .leading) {
            Text("One")
            Text("Two").alignmentGuide(.leading) { $0[.trailing] }
        }
    }
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    if let stack = flat() {
        expect(find(stack, { node in node.params.contains { $0.key == "float" } }) == nil, "a guided view in a stack does not float")
    }
}

/// The floating probe's screen (examples' shared/floating_probe_application),
/// in a navigation stack: builds and encodes.
struct FloatingProbeLike: View {
    @State private var picked = "none"
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.gray.opacity(0.2))
                    .frame(height: 44)
                    .overlay(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 0) {
                            Button("/compact") { picked = "/compact" }.padding(.horizontal, 12).padding(.vertical, 10)
                            Button("/goal") { picked = "/goal" }.padding(.horizontal, 12).padding(.vertical, 10)
                        }
                        .frame(width: 200, alignment: .leading)
                        .background(Color.yellow.opacity(0.9), in: RoundedRectangle(cornerRadius: 12))
                        .alignmentGuide(.top) { $0[.bottom] + 6 }
                    }
                Text("picked=\(picked)")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .navigationTitle("Floating Probe")
        }
    }
}

@MainActor
func checkFloatingProbeBuilds(_ mock: MockRenderer) {
    Runtime.shared.installRootView { FloatingProbeLike() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    expect(mock.lastTree != nil, "the floating probe builds")
    if let tree = mock.lastTree { _ = FlatTreeEncoder().encode(root: tree) }
}

/// A screen with its inspector open, as Visor's chat has the session's.
struct InspectorScreen: View {
    var body: some View {
        Text("Chat").inspector(isPresented: .constant(true)) { Text("Details") }
    }
}

/// The inspector is a column where there is room for one (wide and tall
/// enough: an iPad, a desktop window) and a sheet elsewhere, a phone in
/// landscape included (wide, but short).
@MainActor
func checkInspectorPlacement(_ mock: MockRenderer) {
    func presented(width: Double, height: Double) -> Bool {
        Runtime.shared.installRootView { InspectorScreen() }
        Runtime.shared.start(host: StubHost(), width: width, height: height)
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        guard let tree = mock.lastTree else { return false }
        var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: tree))
        let root = getRoot(byteBuffer: &buffer) as IsoFlat_Node
        func sheet(_ node: IsoFlat_Node) -> Bool { node.kind == .presentation || node.ch.contains(where: sheet) }
        return sheet(root)
    }
    expect(!presented(width: 1024, height: 768), "an iPad's inspector is a column")
    expect(presented(width: 760, height: 390), "a phone's in landscape is a sheet")
    expect(presented(width: 390, height: 760), "and in portrait")
}

@MainActor private var inspectedMade = 0

/// Names itself once: a view built again has another name.
struct InspectedPage: View {
    @State private var name = { inspectedMade += 1; return "Page \(inspectedMade)" }()
    var body: some View { Text(name) }
}

struct InspectorOpens: View {
    let open: Binding<Bool>
    var body: some View {
        NavigationStack { InspectedPage() }.inspector(isPresented: open) { Text("Details") }
    }
}

/// The view beside an inspector is the same one, in the same place, while
/// the inspector opens, closes and becomes a sheet.
@MainActor
func checkInspectedViewStays(_ mock: MockRenderer) {
    inspectedMade = 0
    var open = false
    Runtime.shared.installRootView { InspectorOpens(open: Binding(get: { open }, set: { open = $0 })) }
    Runtime.shared.start(host: StubHost(), width: 1024, height: 768)
    /// The kinds and places from the root to the page's text.
    func place() -> String {
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        guard let tree = mock.lastTree else { return "no tree" }
        var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: tree))
        let root = getRoot(byteBuffer: &buffer) as IsoFlat_Node
        func find(_ node: IsoFlat_Node, _ path: String) -> String? {
            if let words = node.v, words.hasPrefix("Page") { return "\(path) \(words)" }
            for (index, child) in node.ch.enumerated() {
                if let found = find(child, path + "/\(child.kind) \(index) \(child.key ?? "") \(child.view ?? "")") { return found }
            }
            return nil
        }
        return find(root, "") ?? "no page"
    }
    let closed = place()
    expect(closed.hasSuffix("Page 1"), "the inspected page shows: \(closed)")
    open = true
    let column = place()
    expect(column == closed, "an open inspector leaves the page where it was: \(column), not \(closed)")
    Runtime.shared.resize(width: 390, height: 844)
    let sheet = place()
    // (A sheet is beside the whole page, the two in a box of their own.)
    expect(sheet.hasSuffix(closed), "and one that became a sheet: \(sheet), not \(closed)")
    open = false
    let small = place()
    expect(small == closed, "and a closed one on a phone: \(small), not \(closed)")
}

/// A web page in a screen, an inspector beside it and two sheets over it.
struct PageScreen: View {
    let shown: Set<String>
    var body: some View {
        func asked(_ name: String) -> Binding<Bool> { .constant(shown.contains(name)) }
        return NavigationStack {
            WebView(url: URL(string: "https://example.org/")).navigationTitle("Page")
        }
        .sheet(isPresented: asked("sheet")) { Text("Sheet").sheet(isPresented: asked("second")) { Text("Second") } }
        .inspector(isPresented: asked("inspector")) { Text("Details") }
    }
}

/// The page as a split view's detail, a row beside it chosen.
struct PageSplit: View {
    let hidden: Bool
    @State private var chosen: Int? = 1
    var body: some View {
        NavigationSplitView(columnVisibility: .constant(hidden ? .detailOnly : .all)) {
            List(selection: $chosen) { Text("Row").tag(1) }.navigationTitle("Rows")
        } detail: {
            WebView(url: URL(string: "https://example.org/")).navigationTitle("Page")
        }
    }
}

/// `--page-frames`: the frames a web host is sent of PageScreen while its
/// inspector and its sheets come and go, then of PageSplit as its window
/// gets narrow and wide, a line each, "<name> <window's width> <the bytes in
/// hex>": tests/web_renderer/page_loads_test.mjs draws them and counts how
/// often the page is loaded.
@MainActor
func printPageFrames(_ mock: MockRenderer) {
    let host = StubHost(), wide = (1280, 832), narrow = (390, 844)
    let steps: [(name: String, shown: Set<String>, window: (width: Int, height: Int))] = [
        ("closed", [], wide),
        ("inspector", ["inspector"], wide),
        ("inspector-closed", [], wide),
        ("inspector-again", ["inspector"], wide),
        ("inspector-as-sheet", ["inspector"], narrow),
        ("inspector-wide-again", ["inspector"], wide),
        ("sheet-beside-inspector", ["inspector", "sheet"], wide),
        ("second-sheet", ["inspector", "sheet", "second"], wide),
        ("one-sheet-again", ["inspector", "sheet"], wide),
        ("all-closed", [], wide),
        ("closed-narrow", [], narrow),
        ("sheet-narrow", ["sheet"], narrow),
        ("closed-narrow-again", [], narrow),
    ]
    var shown: Set<String> = []
    Runtime.shared.installRootView { PageScreen(shown: shown) }
    Runtime.shared.start(host: host, width: 1280, height: 832)
    for step in steps {
        shown = step.shown
        Runtime.shared.resize(width: Double(step.window.width), height: Double(step.window.height))
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        guard let tree = mock.lastTree else { return expect(false, "a page renders") }
        let hex = FlatTreeEncoder().encode(root: tree).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        print(step.name, step.window.width, hex)
    }
    var hidden = false
    Runtime.shared.installRootView { PageSplit(hidden: hidden) }
    for (name, width, hides) in [("split", 1280, false), ("split-narrow", 590, false), ("split-wide-again", 880, false),
                                 ("split-detail-only", 1280, true), ("split-phone", 390, true), ("split-back", 1280, false)] {
        hidden = hides
        Runtime.shared.resize(width: Double(width), height: 832)
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        guard let tree = mock.lastTree else { return expect(false, "a split view renders") }
        print(name, width, FlatTreeEncoder().encode(root: tree).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined())
    }
}

/// A sheet whose stack's toolbar puts it away with `dismiss`, as Visor's
/// question sheet does with Skip and Send.
struct DismissSheetScreen: View {
    @State private var shown = true
    var body: some View {
        Text(shown ? "Shown" : "Gone").sheet(isPresented: $shown) { DismissingSheet() }
    }
}

struct DismissingSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Text("In the sheet")
                .navigationTitle("Question")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Skip") { dismiss() } } }
        }
    }
}

/// `dismiss` called from a sheet's toolbar puts the sheet away.
@MainActor
func checkDismissFromSheetToolbar(_ mock: MockRenderer) {
    Runtime.shared.installRootView { DismissSheetScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    let handlers = FlatTreeEncoder()
    var buffer = ByteBuffer(bytes: handlers.encode(root: mock.lastTree!))
    let root = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    func bar(_ node: IsoFlat_Node) -> IsoFlat_Node? {
        if node.view == "navstack", node.params.contains(where: { $0.key == "leading" && $0.value == "Skip" }) { return node }
        for child in node.ch { if let found = bar(child) { return found } }
        return nil
    }
    guard let stack = bar(root), let edit = stack.edit else { return expect(false, "the sheet's bar has Skip") }
    Runtime.shared.installTreeHandlers(handlers.handlers)
    Runtime.shared.hostViewEvent(id: edit, value: "leading:0")
    Runtime.shared.renderFrame()
    var after = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    func sheet(_ node: IsoFlat_Node) -> Bool { node.kind == .presentation || node.ch.contains(where: sheet) }
    expect(!sheet(getRoot(byteBuffer: &after) as IsoFlat_Node), "Skip's dismiss() put the sheet away")
    expect(findTextInTree(mock.lastTree!, "Gone"), "and the screen under it knows")

}

/// A selectable list whose row carries its tag behind row-action modifiers,
/// as apps write it: the tag must still make the row a selection target.
struct RowScreen: View {
    struct Project: Identifiable { var id: String; var names: [String] }
    let projects = [Project(id: "p", names: ["Alpha", "Beta"])]

    var body: some View {
        List(selection: Binding(get: { picked }, set: { picked = $0 })) {
            // The section behind an app's own view, as apps factor it.
            ComputerSection(projects: projects)
        }
    }
}

struct ComputerSection: View {
    let projects: [RowScreen.Project]

    var body: some View {
            Section {
                ForEach(projects) { project in
                    HStack { Text(project.id); Spacer(); Button("compose") {} }
                    ForEach(project.names, id: \.self) { name in
                        Label(name, systemImage: "circle")
                            .tag(name)
                            .swipeActions(edge: .trailing) { Button("Archive") {} }
                            .contextMenu { Button("Rename", systemImage: "pencil") {}; Button("Archive") {} }
                    }
                }
                Button("New Project") {}
            } header: {
                HStack { Text("Computer") }
            }
    }
}

/// A chat-like list of identified rows, each tappable.
struct ThreadScreen: View {
    struct Message: Identifiable { var id: String; var text: String }
    var body: some View {
        List {
            ForEach(thread) { message in
                Text(message.text).onTapGesture {}
            }
        }
    }
}

nonisolated(unsafe) var thread: [ThreadScreen.Message] = (0..<40).map { .init(id: "m\($0)", text: "Message \($0)") }

/// Op counts in a `Patch`: reorders (and the nodes they insert), subtree
/// replaces and attribute updates.
func patchStats(_ bytes: [UInt8]) -> (reorders: Int, inserts: Int, replaces: Int, attrs: Int) {
    var buffer = ByteBuffer(bytes: bytes)
    let patch = getRoot(byteBuffer: &buffer) as IsoFlat_Patch
    var stats = (reorders: 0, inserts: 0, replaces: 0, attrs: 0)
    for index in 0..<patch.ops.count {
        let op = patch.ops[index]
        if op.order.count > 0 { stats.reorders += 1; stats.inserts += op.inserts.count }
        else if op.attrsOnly { stats.attrs += 1 }
        else { stats.replaces += 1 }
    }
    return stats
}

/// Rows keep their identity through inserts, appends and removals: each
/// ships as the rows that changed, not the list, and a row's tap handler id
/// holds while rows move around it.
@MainActor
func checkKeyedList(_ mock: MockRenderer) {
    Runtime.shared.installRootView { ThreadScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    let encoder = FlatTreeEncoder()
    var root: PatchNode?
    _ = applyPatch(encoder.encodePatch(root: mock.lastTree!), into: &root)
    let tapOfFirst = encoder.handlers.keys.filter { $0.hasSuffix(".tap") }.sorted()

    @MainActor
    func step(_ change: () -> Void, _ label: String, inserts: Int) {
        change()
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        let tree = mock.lastTree!
        let bytes = encoder.encodePatch(root: tree)
        let stats = patchStats(bytes)
        _ = applyPatch(bytes, into: &root)
        expect(describeTree(root!) == fullDescribe(tree), "\(label): applied patch == full encode")
        // (One attribute update is the list's own: it carries its row count.)
        expect(stats.reorders == 1 && stats.inserts == inserts && stats.replaces == 0 && stats.attrs <= 1,
               "\(label): one reorder carrying \(inserts) node(s), nothing else (got \(stats))")
    }
    // The mock host draws list chrome itself (no separator nodes): a new
    // row ships as its one cell.
    step({ thread.insert(.init(id: "new", text: "New"), at: 0) }, "insert at top", inserts: 1)
    let tapsAfter = Set(encoder.handlers.keys.filter { $0.hasSuffix(".tap") })
    expect(tapOfFirst.allSatisfy(tapsAfter.contains), "rows keep their tap handler ids when a row is inserted above them")
    step({ thread.append(.init(id: "end", text: "End")) }, "append", inserts: 1)
    step({ thread.remove(at: 5) }, "remove", inserts: 0)
}

/// Rows as their own views (as apps write them): value inputs, some with
/// state of their own or an observed object.
@available(macOS 14.0, iOS 17.0, *)
struct ReuseScreen: View {
    var body: some View {
        List {
            ForEach(reuseThread) { message in
                ReuseRow(message: message)
            }
            ForEach(0..<3) { index in
                ObservingRow(model: ReuseModel.shared, index: index)
            }
        }
        .font(reuseLarge ? .title : .body)
    }
}

struct ReuseRow: View {
    let message: ThreadScreen.Message
    @State private var taps = 0
    var body: some View {
        HStack {
            Text(message.text)
            Text("\(taps)")
        }
        .onTapGesture { taps += 1 }
    }
}

@available(macOS 14.0, iOS 17.0, *)
@Observable final class ReuseModel {
    var label = "a"
    nonisolated(unsafe) static let shared = ReuseModel()
}

@available(macOS 14.0, iOS 17.0, *)
struct ObservingRow: View {
    let model: ReuseModel
    let index: Int
    var body: some View { Text(model.label + "\(index)") }
}

nonisolated(unsafe) var reuseThread: [ThreadScreen.Message] = (0..<30).map { .init(id: "r\($0)", text: "Row \($0)") }
nonisolated(unsafe) var reuseLarge = false

/// A new concrete type inside an erased input changes the body even when
/// every field compares equal. The surrounding view keeps its own state.
@MainActor
private func checkErasedChildReuse() {
    struct First: View { var body: some View { Text("First") } }
    struct Second: View { var body: some View { Text("Second") } }
    struct FirstLink: View {
        let id: Int
        var body: some View { NavigationLink("Open \(id)") { Text("First \(id)") } }
    }
    struct SecondLink: View {
        let id: Int
        var body: some View { NavigationLink("Open \(id)") { Text("Second \(id)") } }
    }
    enum Left { case value(Int) }
    enum Right { case value(Int) }
    struct Typed: View {
        let input: Any
        var body: some View { Text(input is Left ? "Left" : "Right") }
    }
    struct Holder: View {
        let child: AnyView
        @State var count = 0
        var body: some View {
            VStack {
                Button("Count \(count)") { count += 1 }
                NavigationStack { child }
            }
        }
    }

    for reuse in [false, true] {
        let runtime = Runtime(), mock = MockRenderer()
        Runtime.run(in: runtime) {
            defer { runtime.shutdown() }
            runtime.subtreeReuseEnabled = reuse
            Renderer.bind(mock)
            var child = AnyView(First())
            runtime.installRootView { VStack { Holder(child: child) } }
            runtime.start(host: StubHost(), width: 320, height: 480)
            @MainActor func show(_ label: String) {
                expect(HostFrame(mock.lastTree!).shows(label),
                       "erased child, reuse \(reuse), expected \(label), got \(fullDescribe(mock.lastTree!))")
            }
            @MainActor func replace(_ next: AnyView) {
                child = next
                runtime.setNeedsRender()
                runtime.renderFrame()
            }
            @MainActor func visit(_ detail: String) {
                expect(HostFrame(mock.lastTree!).tap("Open 7"), "open \(detail)")
                show(detail)
                expect(runtime.handleBackButton(), "back from \(detail)")
                runtime.renderFrame()
                show("Open 7")
            }

            show("First")
            let before = runtime.reusedSubtrees
            replace(AnyView(First()))
            expect((runtime.reusedSubtrees > before) == reuse, "unchanged erased child, reuse \(reuse)")
            expect(HostFrame(mock.lastTree!).tap("Count 0"), "increment the holder")
            show("Count 1")
            replace(AnyView(Second()))
            show("Second")
            replace(AnyView(Typed(input: Left.value(7))))
            show("Left")
            replace(AnyView(Typed(input: Right.value(7))))
            show("Right")
            // Same label and id. Only the tap reveals a stale destination.
            replace(AnyView(FirstLink(id: 7)))
            visit("First 7")
            replace(AnyView(SecondLink(id: 7)))
            visit("Second 7")
            show("Count 1")
        }
    }
}

/// A view whose inputs are unchanged is not rebuilt: an update to one row of
/// a list rebuilds that row; a row's own state rebuilds only it; rows that
/// observe an object are reused until it changes, and rebuilt when it does;
/// an environment change above rebuilds what it reaches. The patch stream
/// stays exact throughout.
@MainActor
func checkSubtreeReuse(_ mock: MockRenderer) {
    guard #available(macOS 14.0, iOS 17.0, *) else { return }
    Runtime.shared.installRootView { ReuseScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    let encoder = FlatTreeEncoder()
    var root: PatchNode?
    _ = applyPatch(encoder.encodePatch(root: mock.lastTree!), into: &root)

    @MainActor
    func frame(_ label: String, reused expected: Int, _ change: () -> Void) {
        change()
        let before = Runtime.shared.reusedSubtrees
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        let reused = Runtime.shared.reusedSubtrees - before
        let tree = mock.lastTree!
        _ = applyPatch(encoder.encodePatch(root: tree), into: &root)
        expect(describeTree(root!) == fullDescribe(tree), "\(label): applied patch == full encode")
        expect(reused == expected, "\(label): \(expected) row(s) reused (got \(reused))")
    }
    frame("one row's text changes", reused: 32) { reuseThread[29].text = "Changed" }
    expect(findTextInTree(mock.lastTree!, "Changed"), "the changed row shows its new text")
    frame("a row is added", reused: 33) { reuseThread.append(.init(id: "r30", text: "Row 30")) }
    // A row's own state: tap the first row.
    let tapIDs = FlatTreeEncoder().handlersAfterEncode(mock.lastTree!).filter { $0.hasSuffix(".tap") }
    if let first = tapIDs.first {
        Runtime.shared.installTreeHandlers(encoder.handlers)
        Runtime.shared.hostViewEvent(id: first, value: "")
        frame("a row's own state changes", reused: 33) {}
        expect(findTextInTree(mock.lastTree!, "1"), "the tapped row shows its new count")
    } else {
        expect(false, "rows register tap handlers")
    }
    frame("an observed object changes", reused: 31) { ReuseModel.shared.label = "b" }
    expect(findTextInTree(mock.lastTree!, "b0"), "rows observing an object rebuild when it changes")
    frame("the environment changes above", reused: 0) { reuseLarge = true }
}

/// A screen whose layout follows the size class, as Visor's root does
/// (`sizeClass == .compact` read each build), under a container with state
/// of its own, so the frame after a resize can reuse it.
struct SizeClassScreen: View {
    var body: some View {
        SizeClassBody()
    }
}

struct SizeClassBody: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var count = 0
    var body: some View {
        VStack {
            Text(sizeClass == .compact ? "layout compact" : "layout regular")
            Text("count \(count)")
        }
    }
}

/// A host that starts its guest before it knows its size (900 wide) and
/// then reports the real one (a phone's 393): the frame after the resize
/// is a whole build, and a view that reads the size class is rebuilt with
/// the new one, not reused as it was (Visor Isomer drew its two-column
/// layout on an iPhone until a reconnect rebuilt it).
@MainActor
func checkSizeClassResize(_ mock: MockRenderer) {
    Runtime.shared.installRootView { SizeClassScreen() }
    Runtime.shared.start(host: StubHost(), width: 900, height: 680)
    expect(findTextInTree(mock.lastTree!, "layout regular"), "900 wide is regular")
    Runtime.shared.resize(width: 393, height: 852)
    expect(findTextInTree(mock.lastTree!, "layout compact"), "after a resize to 393 the layout is compact")
    Runtime.shared.resize(width: 900, height: 680)
    expect(findTextInTree(mock.lastTree!, "layout regular"), "and regular again at 900")
}

/// A long list builds only the rows near what the host shows: the rest are
/// keyed placeholders, and a reported window builds around itself.
struct LongListScreen: View {
    var body: some View {
        List {
            ForEach(0..<200) { index in
                ReuseRow(message: .init(id: "l\(index)", text: "Line \(index)"))
            }
        }
    }
}

func countParam(_ node: IsoFlat_Node, key: String, value: String? = nil) -> Int {
    var count = node.params.contains { $0.key == key && (value == nil || $0.value == value) } ? 1 : 0
    for child in node.ch { count += countParam(child, key: key, value: value) }
    return count
}

@MainActor
func checkLazyRows(_ mock: MockRenderer) {
    Runtime.shared.installRootView { LongListScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    let encoder = FlatTreeEncoder()
    var root: PatchNode?
    _ = applyPatch(encoder.encodePatch(root: mock.lastTree!), into: &root)
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    let tree = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    expect(countParam(tree, key: "placeholder") == 140, "first frame builds 30 rows at each end (placeholders: \(countParam(tree, key: "placeholder")))")
    expect(findText(tree, "Line 0") && findText(tree, "Line 199") && !findText(tree, "Line 100"), "the ends are built, the middle is not")
    guard let window = findParam(tree, key: "window") else { expect(false, "a lazy list names where the host reports its window"); return }
    Runtime.shared.installTreeHandlers(encoder.handlers)
    Runtime.shared.hostViewEvent(id: window, value: "150,160")
    Runtime.shared.renderFrame()
    // The rows shown at once, the rest of the window a few at a time (a
    // frame never builds a whole page of new rows).
    let first = mock.lastTree!
    expect(findTextInTree(first, "Line 150") && findTextInTree(first, "Line 160") && !findTextInTree(first, "Line 80"),
           "a jump builds the rows shown first, the far window later")
    for _ in 0..<12 { Runtime.shared.setNeedsRender(); Runtime.shared.renderFrame() }
    let next = mock.lastTree!
    _ = applyPatch(encoder.encodePatch(root: next), into: &root)
    expect(describeTree(root!) == fullDescribe(next), "lazy rows: applied patch == full encode")
    expect(findTextInTree(next, "Line 150") && findTextInTree(next, "Line 80") && !findTextInTree(next, "Line 0"),
           "a reported window builds around itself (and lets the far rows go)")
    // Rows keep their keys built or not: the list's children keys don't change.
    Runtime.shared.hostViewEvent(id: window, value: "0,10")
    Runtime.shared.renderFrame()
    _ = applyPatch(encoder.encodePatch(root: mock.lastTree!), into: &root)
    expect(describeTree(root!) == fullDescribe(mock.lastTree!), "lazy rows back at the top: applied patch == full encode")
    expect(findTextInTree(mock.lastTree!, "Line 0"), "scrolling back builds the rows again")
}

func findTextInTree(_ node: RenderNode, _ value: String) -> Bool {
    let bytes = FlatTreeEncoder().encode(root: node)
    checkWireBytes(tree: bytes)
    var buffer = ByteBuffer(bytes: bytes)
    return findText(getRoot(byteBuffer: &buffer) as IsoFlat_Node, value)
}

extension FlatTreeEncoder {
    func handlersAfterEncode(_ tree: RenderNode) -> [String] {
        _ = encode(root: tree)
        return handlers.keys.sorted()
    }
}

var failures = 0
func expect(_ condition: Bool, _ message: String) {
    if !condition {
        failures += 1
        print("FAIL: \(message)")
    }
}

/// `.onKeyPress` on a field: the host reports keys through
/// `keyPressEvent`, which answers whether the app took the key (so the host
/// keeps it from the field).
nonisolated(unsafe) var keyLog: [String] = []
struct KeyScreen: View {
    @State private var text = ""
    var body: some View {
        TextField("", text: $text)
            .onKeyPress(.upArrow) { keyLog.append("up"); return .handled }
            .onKeyPress(phases: .down) { press in
                guard press.modifiers.contains(.control) else { return .ignored }
                keyLog.append("ctrl-\(press.key.character) \(press.characters.unicodeScalars.first!.value)")
                return .handled
            }
    }
}

@MainActor
func checkKeyPress(_ mock: MockRenderer) {
    Runtime.shared.installRootView { KeyScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    let encoder = FlatTreeEncoder()
    _ = encoder.encode(root: mock.lastTree!)
    Runtime.shared.installTreeHandlers(encoder.handlers)
    guard let id = encoder.handlers.keys.first(where: { $0.hasSuffix(".keys") }) else {
        return expect(false, "a field under .onKeyPress registers its key handler")
    }
    let unit = "\u{1F}"
    expect(Runtime.shared.keyPressEvent(id: id, value: "d\(unit)\u{F700}\(unit)\u{F700}"), "the up arrow is taken")
    expect(Runtime.shared.keyPressEvent(id: id, value: "r\(unit)\u{F700}\(unit)\u{F700}"), "a held up arrow repeats")
    expect(!Runtime.shared.keyPressEvent(id: id, value: "d\(unit)a\(unit)a"), "a plain letter is left to the field")
    expect(Runtime.shared.keyPressEvent(id: id, value: "dc\(unit)c\(unit)\u{3}"), "control-c is taken")
    expect(!Runtime.shared.keyPressEvent(id: id, value: "rc\(unit)c\(unit)\u{3}"), "a down-only handler ignores repeats")
    expect(keyLog == ["up", "up", "ctrl-c 3"], "the actions saw the keys (got \(keyLog))")
}

/// A modifier over several views applies to each, which stay the stack's
/// children (SwiftUI's rule); it was one box stacking them on each other.
struct GroupPaddingScreen: View {
    var body: some View {
        HStack {
            Group {
                Text("one")
                Text("two")
                Text("three")
            }
            .padding(.top, 4)
        }
    }
}

@MainActor
func checkModifierOverGroup(_ mock: MockRenderer) {
    Runtime.shared.installRootView { GroupPaddingScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    func stack(_ n: IsoFlat_Node) -> IsoFlat_Node? {
        if n.kind == .stack, n.axis == .horizontal { return n }
        for i in 0..<n.ch.count { if let s = stack(n.ch[i]) { return s } }
        return nil
    }
    guard let row = stack(getRoot(byteBuffer: &buffer) as IsoFlat_Node) else { return expect(false, "an HStack was built") }
    expect(row.ch.count == 3, "a modifier over a group leaves its three views in the stack (got \(row.ch.count))")
}

/// `.scrollEdgeEffectStyle` set on a container reaches the scroll views
/// inside it (as SwiftUI's does: a split view's column, a whole screen),
/// and an inner one overrides it.
struct EdgeStyleScreen: View {
    var body: some View {
        HStack {
            VStack {
                Text("Sidebar")
                List { Text("a") }
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
            VStack {
                ScrollView { Text("b") }.scrollEdgeEffectStyle(.soft, for: .top)
                ScrollView { Text("c") }
            }
            .scrollEdgeEffectStyle(.hard, for: [.top, .bottom])
            ScrollView { Text("d") }
        }
    }
}

@MainActor
func checkScrollEdgeStyle(_ mock: MockRenderer) {
    Runtime.shared.installRootView { EdgeStyleScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    let root = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    let tops = countParam(root, key: "edgeTop", value: "hard")
    let bottoms = countParam(root, key: "edgeBottom", value: "hard")
    let softTops = countParam(root, key: "edgeTop", value: "soft")
    expect(tops == 2, "a hard top edge on a container reaches its list and scroll, not an overridden or unstyled one (got \(tops))")
    expect(bottoms == 2, "a hard bottom edge reaches both scrolls inside, the top override aside (got \(bottoms))")
    expect(softTops == 1, "an inner soft top edge overrides the container's, and is sent (got \(softTops))")
}

/// An app's view whose body is several views is those views in its
/// container: two sections in a Form are two cards, two texts in a VStack
/// two rows (they used to overlap as one ZStack node).
struct TwoSections: View {
    let show: Bool
    var body: some View {
        if show { Section("Usage") { Text("Tokens") } }
        Section("Limits") { Text("Weekly") }
    }
}
struct TwoTexts: View {
    var body: some View {
        Text("first")
        Text("second")
    }
}
struct MultiBodyScreen: View {
    var body: some View {
        VStack {
            Form {
                Section("About") { Text("Title") }
                TwoSections(show: true)
                TwoSections(show: false)
                Section { Text("End") }
            }
            VStack { TwoTexts() }
        }
    }
}

@MainActor
func checkMultiViewBody(_ mock: MockRenderer) {
    Runtime.shared.installRootView { MultiBodyScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    let root = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    var depthStacks = 0
    func walk(_ n: IsoFlat_Node) {
        // (The Form's own ZStack, its grouped ground behind its scroll, aside.)
        if n.kind == .stack, n.axis == .depth, !(n.ch.count == 2 && n.ch[0].kind == .shape) { depthStacks += 1 }
        for i in 0..<n.ch.count { walk(n.ch[i]) }
    }
    walk(root)
    expect(depthStacks == 0, "a body of several views is not drawn as one ZStack (got \(depthStacks))")
    // The inner VStack holds TwoTexts' two texts side by side in its rows.
    func vstackWithTexts(_ n: IsoFlat_Node) -> IsoFlat_Node? {
        if n.kind == .stack, n.axis == .vertical, n.ch.count == 2, n.ch[0].kind == .text, n.ch[1].kind == .text { return n }
        for i in 0..<n.ch.count { if let s = vstackWithTexts(n.ch[i]) { return s } }
        return nil
    }
    expect(vstackWithTexts(root) != nil, "a VStack of a two-text view has the two texts as its rows")
}

/// `.textSelection` marks the view it is on for the host ("select": 1 or 0).
struct SelectableScreen: View {
    var body: some View {
        VStack {
            VStack {
                Text("selectable")
                Text("not").textSelection(.disabled)
            }
            .textSelection(.enabled)
            Text("plain")
        }
    }
}

@MainActor
func checkTextSelection(_ mock: MockRenderer) {
    Runtime.shared.installRootView { SelectableScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    var values: [String] = []
    func walk(_ n: IsoFlat_Node) {
        for kv in n.params where kv.key == "select" { values.append(kv.value ?? "") }
        for i in 0..<n.ch.count { walk(n.ch[i]) }
    }
    walk(getRoot(byteBuffer: &buffer) as IsoFlat_Node)
    expect(values.sorted() == ["0", "1"], "an enabled container and a disabled text inside it are marked (got \(values))")
}

/// A linear ProgressView takes the tint in scope, set on it or around it.
struct TintedProgressScreen: View {
    var body: some View {
        VStack {
            ProgressView(value: 0.4).tint(.red)
            VStack { ProgressView(value: 0.9) }.tint(.orange)
            ProgressView(value: 0.1)
        }
    }
}

/// An app's own `Shape`: its `path(in:)` travels to the host as the shape
/// node's `path` param, evaluated in the unit square.
struct CheckerShape: Shape {
    func path(in rect: SwiftUI.CGRect) -> Path {
        var path = Path()
        let cell = rect.width / 2
        path.addRect(SwiftUI.CGRect(x: rect.minX, y: rect.minY, width: cell, height: cell))
        path.addRect(SwiftUI.CGRect(x: rect.minX + cell, y: rect.minY + cell, width: cell, height: cell))
        return path
    }
}
struct CustomShapeScreen: View {
    var body: some View {
        VStack {
            CheckerShape().fill(Color.black).aspectRatio(1, contentMode: .fit).frame(maxWidth: 100)
            CheckerShape()
        }
    }
}

/// A retained guest can switch between a row and bare controls. Use one
/// encoder and decoder so both full replacements and attribute edits at "n"
/// have to address the wire root after the previous control was drawn.
@MainActor
func checkDecodedControlRoot(_ mock: MockRenderer) {
    let encoder = FlatTreeEncoder()
    var edits: [String] = []
    let decoder = FlatTreeDecoder { id, value in encoder.handlers[id]?(value) }
    var retained: RenderNode?
    let drawing = Runtime()
    let host = StubHost()
    var labels: [String: (Double, Double)] = [:]
    host.onTextCenter = { labels[$0] = ($1, $2) }
    Runtime.run(in: drawing) {
        Renderer.bind(MockRenderer())
        drawing.start(host: host, width: 390, height: 844)
    }

    for (step, kind) in ["row", "picker", "toggle", "picker"].enumerated() {
        switch kind {
        case "row":
            Runtime.shared.installRootView { Toggle("Lights", isOn: .constant(false)) }
        case "toggle":
            // Toggle normally wraps its switch in a row. Exercise the bare wire form too.
            Runtime.shared.installRootView {
                HostViewPrimitive(kind: "toggle", parameters: [:], value: "0") { edits.append("toggle " + $0) }
            }
        default:
            Runtime.shared.installRootView {
                Picker("Choice", selection: Binding(get: { 37 }, set: { edits.append("picker " + String($0)) })) {
                    Text("Sun").tag(11)
                    Text("Moon").tag(37)
                }.pickerStyle(.segmented)
            }
        }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        let bytes = encoder.encodePatch(root: mock.lastTree!)
        let patch = try? IsoFlat_Patch(patchBytes: bytes)
        guard let patch, patch.ops.count == 1 else {
            return expect(false, "one replacement for " + kind)
        }
        let op = patch.ops[0]
        expect(op.path == "n" && op.node != nil && op.attrsOnly == (step > 1), "root patch for " + kind)
        let tree = decoder.applyPatch(bytes: bytes, to: retained)
        retained = tree
        Runtime.run(in: drawing) {
            for _ in 0..<2 {
                labels.removeAll()
                drawing.drawTree(root: decoder.prepareForDrawing(tree))
                if kind != "row" {
                    let original = HostFrame(tree).root
                    expect(original.kind == .hostview && original.view == kind && original.ch.count == 0,
                           "drawing preserves the wire root for " + kind)
                }
            }
            if kind == "row" {
                expect(labels["Lights"] != nil, "draw the initial Toggle row")
                return
            }
            if kind == "toggle" { expect(labels["Sun"] == nil, "no stale segment after replacement") }
            let target = kind == "toggle" ? (195.0, 422.0) : labels["Sun"]
            guard let (x, y) = target else { return expect(false, "the replacement has a tap target") }
            drawing.pointerEvent(kind: 0, x: x, y: y)
            drawing.pointerEvent(kind: 1, x: x, y: y)
        }
    }
    expect(edits == ["picker 11", "toggle 1", "picker 11"], "each replacement routes its own edit once")
}

/// A bare SVG or GIF needs a still on the drawing path. StubHost supplies
/// a ready square for every source, with no network or platform decoder.
@MainActor
func checkImageRoot(_ mock: MockRenderer) {
    let runtime = Runtime.shared
    let host = StubHost()
    var images: [String] = []
    var widths: [Double] = []
    host.onImage = { images.append($0) }
    host.onImageClip = { widths.append(Double($0.width)) }
    let source = "https://example.invalid/sun.SVG?size=2"
    runtime.installRootView {
        AsyncImage(url: URL(string: source)).disabled(true)
            .accessibilityIdentifier("sky").accessibilityLabel("Sun")
    }
    runtime.start(host: host, width: 390, height: 844)
    guard let original = mock.lastTree else { return expect(false, "built the SVG") }
    for width in [390.0, 414.0, 390.0] {
        runtime.resize(width: width, height: 844)
        let (drawn, _) = runtime.layoutTree(root: original)
        let image = HostFrame(drawn).root
        expect(image.kind == .image && image.src == source && image.remote == true &&
               image.resizable == true && image.fit == true && image.opacity == 0.45,
               "bare SVG has the image child's fit and keeps disabled opacity")
        let view = laidOutViews(drawn).first
        expect(view?.kind == "image" && view?.depth == 0 && view?.identifier == "sky" &&
               view?.label == "Sun", "image root keeps its accessibility metadata")
        runtime.drawTree(root: original)
        let wire = HostFrame(original).root
        expect(runtime.retainedTree === original && drawn.semanticNode === original && wire.kind == .hostview &&
               wire.view == "image" && wire.v == source, "the retained SVG stays semantic")
    }
    expect(images == [source, source, source] && widths == [390, 414, 390],
           "draw one SVG in the current bounds on every resize")
}

/// A full image at n, followed by two attribute edits of the same leaf.
/// Each retained frame is drawn twice before the next patch arrives.
@MainActor
func checkDecodedImageRoot(_ mock: MockRenderer) {
    let encoder = FlatTreeEncoder()
    let decoder = FlatTreeDecoder { _, _ in }
    let drawing = Runtime()
    let host = StubHost()
    var images: [String] = []
    host.onImage = { images.append($0) }
    Runtime.run(in: drawing) {
        Renderer.bind(MockRenderer())
        drawing.start(host: host, width: 390, height: 844)
    }
    var retained: RenderNode?
    let sources = ["https://example.invalid/sun.svg", "file:///mock/moon.GIF#still",
                   "https://example.invalid/stars.gif?size=2"]
    for (index, source) in sources.enumerated() {
        Runtime.shared.installRootView { AsyncImage(url: URL(string: source)) }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        guard let original = mock.lastTree else { return expect(false, "built " + source) }
        let bytes = encoder.encodePatch(root: original)
        guard let patch = try? IsoFlat_Patch(patchBytes: bytes), patch.ops.count == 1 else {
            return expect(false, "one image patch for " + source)
        }
        let op = patch.ops[0]
        expect(op.path == "n" && op.node?.view == "image" && op.node?.v == source &&
               op.attrsOnly == (index > 0), "replace the root image at n")
        let tree = decoder.applyPatch(bytes: bytes, to: retained)
        retained = tree
        Runtime.run(in: drawing) {
            for _ in 0..<2 {
                let root = decoder.prepareForDrawing(tree)
                let (drawn, _) = drawing.layoutTree(root: root)
                let image = HostFrame(drawn).root
                expect(image.kind == .image && image.remote == (index != 1) && image.src == source,
                       "use the current image and remote flag for " + source)
                images.removeAll()
                drawing.drawTree(root: root)
                expect(images == [source], "draw the current still exactly once for " + source)
                let wire = HostFrame(tree).root
                expect(root === tree && drawn.semanticNode === tree && wire.kind == .hostview &&
                       wire.view == "image" && wire.v == source && wire.ch.count == 0, "preserve the wire image at n")
            }
        }
    }
}

/// Patch the original label after the drawn renderer has replaced the menu
/// with its button. The button style also adds a sibling for the indicator.
@MainActor
func checkDecodedMenuLabel(_ mock: MockRenderer) {
    let host = StubHost()
    var titles: [String] = []
    var images: [String] = []
    host.onVisibleText = { titles.append($0) }
    host.onImage = { images.append($0) }
    let runtime = Runtime.shared
    let encoder = FlatTreeEncoder()
    let decoder = FlatTreeDecoder { _, _ in }
    var retained: RenderNode?
    var value = "One"
    runtime.installRootView {
        VStack {
            Menu { Button("Share") {} } label: {
                HStack { Text("More"); Text(value); AsyncImage(url: URL(string: "https://example.invalid/menu.svg")).frame(width: 18, height: 18) }
            }
            Menu { Button("Sort") {} } label: {
                HStack { Text("More"); Text("Item " + value) }
            }.menuStyle(.button)
        }
    }
    runtime.start(host: host, width: 390, height: 844)
    for next in ["One", "Two", "Three"] {
        value = next
        runtime.setNeedsRender()
        runtime.renderFrame()
        let bytes = encoder.encodePatch(root: mock.lastTree!)
        let previous = retained
        retained = decoder.applyPatch(bytes: bytes, to: retained)
        if let previous { expect(previous === retained, "the label changes in place") }
        titles.removeAll()
        images.removeAll()
        runtime.drawTree(root: retained!)
        expect(titles.contains(next), "automatic menu shows \(next) in \(titles)")
        expect(titles.contains("Item " + next) && titles.contains("▾"),
               "button menu updates its label and retains the indicator in \(titles)")
        expect(images.contains("https://example.invalid/menu.svg"), "the drawn label expands its SVG image: \(images)")
    }
}

@MainActor
func checkCustomShape(_ mock: MockRenderer) {
    Runtime.shared.installRootView { CustomShapeScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    var paths: [String] = []
    func collect(_ n: IsoFlat_Node) {
        if n.kind == .shape, let path = n.params.first(where: { $0.key == "path" })?.value { paths.append(path) }
        for i in 0..<n.ch.count { collect(n.ch[i]) }
    }
    collect(getRoot(byteBuffer: &buffer) as IsoFlat_Node)
    expect(paths.count == 2, "both custom shapes carry a path (got \(paths.count))")
    expect(paths.first == "R 0 0 0.5 0.5 R 0.5 0.5 0.5 0.5", "the path is the unit-square outline (got \(paths.first ?? "nil"))")
}

/// An app's own shape with geometry of its own: corners of a set radius (the
/// left ones 12, as a segmented progress bar's outer ends). Counts the sizes
/// its `path(in:)` is asked in other than the unit square's.
nonisolated(unsafe) var cornerSegmentSizedCalls = 0
struct CornerSegment: Shape {
    func path(in rect: SwiftUI.CGRect) -> Path {
        if rect.width != 1 || rect.height != 1 { cornerSegmentSizedCalls += 1 }
        let r: SwiftUI.CGFloat = 12
        var path = Path()
        path.move(to: SwiftUI.CGPoint(x: rect.minX + r, y: rect.minY))
        path.addLine(to: SwiftUI.CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: SwiftUI.CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: SwiftUI.CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addArc(center: SwiftUI.CGPoint(x: rect.minX + r, y: rect.maxY - r), radius: r,
                    startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        path.addLine(to: SwiftUI.CGPoint(x: rect.minX, y: rect.minY + r))
        path.addArc(center: SwiftUI.CGPoint(x: rect.minX + r, y: rect.minY + r), radius: r,
                    startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.closeSubpath()
        return path
    }
}
/// A chevron drawn in fractions of its rect: the same in any size.
struct ProportionalChevron: Shape {
    func path(in rect: SwiftUI.CGRect) -> Path {
        var path = Path()
        path.move(to: SwiftUI.CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: SwiftUI.CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: SwiftUI.CGPoint(x: rect.minX, y: rect.maxY))
        return path
    }
}
struct SizedShapeScreen: View {
    var body: some View {
        VStack {
            Text("Submitted").padding(8).frame(maxWidth: .infinity)
                .background(CornerSegment().fill(Color.blue))
            ProportionalChevron().stroke(Color.black)
        }
    }
}

/// A shape whose path depends on its size, laid out by the host (in a
/// `.background`, no `.frame` fixing it): the host is asked its size (a
/// ".pathsize" id, "pathFor" empty until it answers), and the path comes
/// back asked in that size, in the unit square, never the 1×1 shape stretched
/// to the box (corners of 12 in a 1×1 box are wedges ten times the frame).
/// The same shape again asks the app's `path(in:)` nothing; a proportional
/// shape is asked no size at all.
@MainActor
func checkSizedCustomShape(_ mock: MockRenderer) {
    Runtime.shared.installRootView { SizedShapeScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    let encoder = FlatTreeEncoder()
    func flat() -> IsoFlat_Node? {
        guard let tree = mock.lastTree else { return nil }
        var buffer = ByteBuffer(bytes: encoder.encode(root: tree))
        return getRoot(byteBuffer: &buffer) as IsoFlat_Node
    }
    func shapes(_ node: IsoFlat_Node) -> [IsoFlat_Node] {
        var found: [IsoFlat_Node] = node.kind == .shape ? [node] : []
        for index in 0..<node.ch.count { found += shapes(node.ch[index]) }
        return found
    }
    func param(_ node: IsoFlat_Node, _ key: String) -> String? { node.params.first(where: { $0.key == key })?.value }
    guard let before = flat() else { expect(false, "a tree"); return }
    let found = shapes(before)
    guard let segment = found.first(where: { param($0, "pathSize") != nil }), let id = param(segment, "pathSize") else {
        expect(false, "the segment asks the host its size (shapes: \(found.map { $0.params.map(\.key) }))")
        return
    }
    expect(param(segment, "pathFor") == "", "no size yet: pathFor empty (got \(param(segment, "pathFor") ?? "nil"))")
    expect(found.filter { param($0, "pathSize") != nil }.count == 1, "the proportional chevron is asked no size")

    Runtime.shared.hostViewEvent(id: id, value: "120.0x36.0")
    var after: IsoFlat_Node?
    for _ in 0..<3 {
        Runtime.shared.renderFrame()
        after = flat()
    }
    guard let after, let sized = shapes(after).first(where: { param($0, "pathSize") != nil }) else {
        expect(false, "the segment after the report"); return
    }
    expect(param(sized, "pathFor") == "120.0x36.0", "the path is the one asked in the size reported (got \(param(sized, "pathFor") ?? "nil"))")
    let path = param(sized, "path") ?? ""
    let numbers = path.split(separator: " ").compactMap { Double($0) }
    expect(!numbers.isEmpty && numbers.allSatisfy { $0 >= -0.000001 && $0 <= 1.000001 },
           "every point is in the unit square, as the shape is in its frame (got \(path))")
    expect(path.hasPrefix("M 0.1 0 "), "the corner starts 12 of 120 in (got \(path.prefix(24)))")

    // The same shape encoded again: the app's path(in:) is asked nothing. One
    // made anew is asked in its size, and once whether it needs one.
    var calls = cornerSegmentSizedCalls
    _ = FlatTreeEncoder().encode(root: mock.lastTree!)
    expect(cornerSegmentSizedCalls == calls, "an unchanged shape is asked nothing (\(cornerSegmentSizedCalls - calls) calls)")
    calls = cornerSegmentSizedCalls
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    _ = flat()
    expect(cornerSegmentSizedCalls - calls <= 2, "one made anew is asked twice at most (\(cornerSegmentSizedCalls - calls) calls)")

    // Sizes of shapes long gone are dropped at the limit; the one on screen
    // keeps its own (its id registered, as a renderer installs the tree's
    // handlers each time it hands a tree on).
    Runtime.shared.installTreeHandlers(encoder.handlers)
    for index in 0..<(Runtime.shared.pathCacheLimit + 10) {
        Runtime.shared.hostViewEvent(id: "gone\(index).pathsize", value: "10.0x10.0")
    }
    expect(Runtime.shared.pathSizes.count <= Runtime.shared.pathCacheLimit,
           "the sizes kept are bounded (\(Runtime.shared.pathSizes.count))")
    expect(Runtime.shared.pathSizes[id]?.reported == "120.0x36.0", "the shape on screen keeps its size")
}

/// A level's bar, centred, at least a point high: in the unit square every
/// level is the whole square.
struct LevelBar: Shape {
    var level: SwiftUI.CGFloat
    func path(in rect: SwiftUI.CGRect) -> Path {
        let height = max(1, rect.height * level)
        return Path(SwiftUI.CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height))
    }
}
nonisolated(unsafe) var shownLevel: SwiftUI.CGFloat = 0.2
struct LevelScreen: View {
    var body: some View {
        VStack { LevelBar(level: shownLevel).frame(maxWidth: .infinity, maxHeight: .infinity) }
    }
}

/// A shape's new value is drawn at the size its view keeps, also where the
/// old value and the new are one path in the unit square.
@MainActor
func checkShapeValueAtOneSize(_ mock: MockRenderer) {
    shownLevel = 0.2
    Runtime.shared.installRootView { LevelScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    let encoder = FlatTreeEncoder()
    func bar() -> [String: String] {
        for _ in 0..<2 { Runtime.shared.renderFrame() }
        guard let tree = mock.lastTree else { return [:] }
        var buffer = ByteBuffer(bytes: encoder.encode(root: tree))
        func find(_ node: IsoFlat_Node) -> IsoFlat_Node? {
            if node.kind == .shape { return node }
            for index in 0..<node.ch.count { if let found = find(node.ch[index]) { return found } }
            return nil
        }
        guard let shape = find(getRoot(byteBuffer: &buffer) as IsoFlat_Node) else { return [:] }
        return Dictionary(shape.params.compactMap { entry in entry.key.map { ($0, entry.value ?? "") } }, uniquingKeysWith: { first, _ in first })
    }
    Runtime.shared.setNeedsRender()
    guard let id = bar()["pathSize"] else { expect(false, "a bar with a least height asks the host its size"); return }
    Runtime.shared.hostViewEvent(id: id, value: "10.0x50.0")
    for (level, path) in [(0.2, "R 0 0.4 1 0.2"), (0.8, "R 0 0.1 1 0.8"), (0.001, "R 0 0.49 1 0.02"), (0.5, "R 0 0.25 1 0.5")] {
        shownLevel = SwiftUI.CGFloat(level)
        Runtime.shared.setNeedsRender()
        let found = bar()
        expect(found["path"] == path, "a level of \(level) is \(path) (got \(found["path"] ?? "nil"))")
    }
    // The whole height is the same shape in any size: no size needed, and the
    // next level asks it again.
    shownLevel = 1
    Runtime.shared.setNeedsRender()
    expect(bar()["path"] == "R 0 0 1 1", "the whole height")
    shownLevel = 0.2
    Runtime.shared.setNeedsRender()
    expect(bar()["path"] == "R 0 0.4 1 0.2", "and back from it")

    // Drawn by the shared layout: here, and from the tree as a host that gets
    // it over the wire does (Linux, Windows), which says the size it gave.
    let host = StubHost()
    Runtime.shared.start(host: host, width: 320, height: 480)
    var drawn: [CGRect] = []
    for level in [0.2, 0.8, 0.001, 0.5, 1, 0.2] {
        shownLevel = SwiftUI.CGFloat(level)
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        let height = max(1, 480 * level), wanted = CGRect(x: 0, y: 240 - height / 2, width: 320, height: height)
        func check(_ how: String) {
            let found = drawn.last
            expect(found.map { abs($0.minY - wanted.minY) < 0.01 && abs($0.height - wanted.height) < 0.01 } == true,
                   "a level of \(level) drawn \(how): \(String(describing: found)), not \(wanted)")
        }
        host.onRect = { rect, _ in if rect.width == 320 { drawn.append(rect) } }
        drawn = []
        Runtime.shared.drawTree(root: mock.lastTree!)
        check("here")
        for _ in 0..<2 {
            let wire = FlatTreeDecoder { id, value in Runtime.shared.hostViewEvent(id: id, value: value) }
                .decode(bytes: encoder.encode(root: mock.lastTree!))
            drawn = []
            Runtime.shared.drawTree(root: wire)
            Runtime.shared.renderFrame()
        }
        check("over the wire")
    }
    host.onRect = nil
}

@MainActor
func checkSurfaceMargins(_ mock: MockRenderer) {
    let runtime = Runtime.shared
    let host = StubHost()
    runtime.installRootView { ScrollView { Color.blue.frame(height: 600) }.background(Color.red) }
    runtime.start(host: host, width: 320, height: 420)
    var paper: CGRect?
    host.onRect = { rect, color in if color.name == "red" || (color.red == 1 && color.green < 0.5) { paper = rect } }
    runtime.surfaceInsets = .init(top: 24, leading: 8, bottom: 20, trailing: 12)
    defer { runtime.surfaceInsets = .init() }
    var clips: [CGRect] = []
    host.onClip = { clips.append($0) }
    let root = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    runtime.drawTree(root: root)
    expect(paper == CGRect(x: 0, y: 0, width: 320, height: 420), "a default style background spans all four edges")
    expect(clips.contains(CGRect(x: 8, y: 24, width: 300, height: 396)), "scroll extends only under home indicator")
    for (edges, expected) in [(Edge.Set.bottom, CGRect(x: 8, y: 24, width: 300, height: 396)),
                              (Edge.Set(), CGRect(x: 8, y: 24, width: 300, height: 376))] {
        runtime.installRootView {
            Color.blue.background(Color.red, ignoresSafeAreaEdges: edges)
        }
        runtime.start(host: host, width: 320, height: 420)
        paper = nil
        runtime.drawTree(root: FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!)))
        expect(paper == expected, "only requested edges extend to the window")
    }
    let whole = CGRect(x: 0, y: 0, width: 320, height: 420)
    let inset = CGRect(x: 8, y: 24, width: 300, height: 376)
    func drawSurface() {
        runtime.start(host: host, width: 320, height: 420)
        paper = nil
        runtime.drawTree(root: FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!)))
    }
    runtime.installRootView { Color.blue.background(Color.red) }
    drawSurface()
    expect(flatNodes(lastFlatTree(mock)) { param($0, "bgEdges") != nil }.isEmpty,
           "default style backgrounds need no edge parameter")
    runtime.installRootView { Color.red.ignoresSafeArea() }
    drawSurface()
    expect(paper == whole, "a colour fills the explicit safe-area wrapper")
    runtime.installRootView { Color.red.ignoresSafeArea(.keyboard) }
    drawSurface()
    expect(paper == inset, "ignoring the keyboard preserves container margins")
    runtime.installRootView { Color.red.ignoresSafeArea(edges: .top) }
    drawSurface()
    expect(paper == CGRect(x: 8, y: 0, width: 300, height: 400), "ignore only the top edge")
    runtime.installRootView {
        Color.blue.background(Color.red, in: RoundedRectangle(cornerRadius: 16))
    }
    drawSurface()
    expect(flatNodes(lastFlatTree(mock)) { param($0, "bgEdges") != nil }.isEmpty,
           "rounded fills need no edge parameter")
    expect(paper == inset, "a card without an edge mask stays inside the safe bounds")

    var gradient: CGRect?
    host.onGradient = { gradient = $0 }
    runtime.installRootView {
        LinearGradient(colors: [.blue, .red], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
    }
    drawSurface()
    expect(gradient == whole, "a gradient fills the explicit safe-area wrapper")
    var image: CGRect?
    host.onImageClip = { image = $0 }
    runtime.installRootView { Image("landscape").resizable().ignoresSafeArea() }
    drawSurface()
    expect(image == whole, "an image receives the expanded frame")
    runtime.installRootView { Color.blue.background(Color.red).clipped() }
    drawSurface()
    expect(paper == inset, "a clipped background stops at the view's edges")
    runtime.installRootView { Color.blue.background(Color.red).cornerRadius(12) }
    drawSurface()
    expect(paper == inset, "a rounded background stops at the view's edges")
    runtime.installRootView {
        ScrollView {
            Color.red.ignoresSafeArea().frame(height: 600)
                .background(LinearGradient(colors: [.red, .blue], startPoint: .top, endPoint: .bottom))
        }
    }
    runtime.start(host: host, width: 320, height: 420)
    let scroller = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    for offset in [CGFloat(0), CGFloat(1)] {
        paper = nil
        gradient = nil
        runtime.drawTree(root: scroller)
        let row = CGRect(x: 0, y: 24 - offset, width: 320, height: 600)
        expect(paper == row, "an explicit wrapper keeps its height while scrolling")
        expect(gradient == row, "a row background extends only on the fixed axis")
        if offset == 0 { runtime.wheelEvent(x: 150, y: 100, deltaX: 0, deltaY: 1) }
    }
    runtime.surfaceInsets = .init()
    clips.removeAll()
    runtime.drawTree(root: root)
    expect(paper == CGRect(x: 0, y: 0, width: 320, height: 420), "embedded surface has no extra margins")

    let drawing = DrawingMockRenderer()
    Renderer.bind(drawing)
    defer { Renderer.bind(mock) }
    runtime.installRootView {
        NavigationSplitView { List { Text("Item") } } detail: { Text("Detail") }
    }
    runtime.start(host: host, width: 1376, height: 1032)
    runtime.surfaceInsets = .init(top: 32, leading: 0, bottom: 20, trailing: 0)
    var rects: [CGRect] = []
    host.onRect = { rect, _ in rects.append(rect) }
    let split = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: drawing.lastTree!))
    runtime.drawTree(root: split)
    expect(rects.contains { $0.minX == 0 && $0.minY == 0 && $0.height == 1032 && $0.width > 200 && $0.width < 500 },
           "the collapsed sidebar fill spans both safe areas after a wire round trip")
    expect(rects.contains { $0.minY == 0 && $0.height == 1032 && $0.width == 1 },
           "the split divider spans both safe areas")

    // At rest the sheet continues beneath the home indicator, while its
    // last line stays above it. An alert centres in the usable rectangle.
    let clock = stubHostNow
    defer { stubHostNow = clock }
    runtime.surfaceInsets = .init(top: 24, leading: 44, bottom: 40, trailing: 8)
    func centres() -> [String: CGPoint] {
        runtime.start(host: host, width: 390, height: 800)
        let decoder = FlatTreeDecoder { _, _ in }
        let tree = decoder.decode(bytes: FlatTreeEncoder().encode(root: drawing.lastTree!))
        runtime.drawTree(root: decoder.prepareForDrawing(tree))
        stubHostNow += 1
        var labels: [String: CGPoint] = [:]
        host.onTextCenter = { text, x, y in labels[text] = CGPoint(x: x, y: y) }
        rects.removeAll()
        runtime.drawTree(root: decoder.prepareForDrawing(tree))
        host.onTextCenter = nil
        return labels
    }
    runtime.installRootView {
        Text("Page").sheet(isPresented: .constant(true)) {
            VStack { Spacer(); Text("Done") }.frame(maxHeight: .infinity)
        }
    }
    let sheet = centres()
    expect(rects.contains { $0.width == 390 && $0.maxY > 800 }, "the panel continues under the home indicator")
    expect(sheet["Done"].map { $0.y + 10 <= 760 && $0.y > 600 } == true,
           "the bottom action clears the home indicator: \(sheet)")
    runtime.installRootView { RoleAlertScreen() }
    let alert = centres()
    expect(rects.contains { abs($0.midX - 213) < 0.01 && abs($0.midY - 392) < 0.01 && $0.width == 290 },
           "the alert centres between all four insets: \(rects)")
    expect(alert["Later"] != nil, "the alert still shows its cancel action: \(alert)")
}

@MainActor
func checkWindowGround(_ mock: MockRenderer) {
    let host = StubHost()
    let runtime = Runtime.shared
    runtime.installRootView { Text("Paper").background(.background) }
    runtime.start(host: host, width: 240, height: 100)
    let before = runtime.systemColorScheme
    defer { runtime.setSystemColorScheme(dark: before == .dark) }
    var fills: [HostColor] = []
    host.onRect = { _, color in fills.append(color) }
    runtime.setSystemColorScheme(dark: true)
    runtime.renderFrame()
    let tree = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    fills.removeAll()
    runtime.drawTree(root: tree)
    expect(fills.first?.red == 0.07, "hosts keep their dark window default")
    let custom = HostColor(red: 0.02, green: 0.01, blue: 0, opacity: 1)
    host.darkWindowBackground = custom
    fills.removeAll()
    runtime.drawTree(root: tree)
    expect(fills.first == custom && fills.filter { $0 == custom }.count >= 2,
           "decoded background and root take the host dark window colour")
    runtime.setSystemColorScheme(dark: false)
    fills.removeAll()
    runtime.drawTree(root: tree)
    expect(fills.first?.red == 1 && !fills.contains(custom), "light appearance does not use the dark override")
}

/// The app's own appearance is the whole window's, whatever the system's,
/// until the app lets go of it.
@MainActor
func checkPreferredSchemeDrawn(_ mock: MockRenderer) {
    let host = StubHost()
    let runtime = Runtime.shared
    let before = runtime.systemColorScheme
    defer { runtime.setSystemColorScheme(dark: before == .dark) }
    runtime.start(host: host, width: 240, height: 100)
    var fills: [HostColor] = []
    host.onRect = { _, color in fills.append(color) }
    func ground(asked scheme: ColorScheme?) -> Double? {
        runtime.installRootView {
            VStack {
                Text("Around")
                Text("Inside").preferredColorScheme(scheme)
            }
        }
        runtime.setNeedsRender()
        runtime.renderFrame()
        fills.removeAll()
        runtime.drawTree(root: mock.lastTree!)
        return fills.first?.red
    }
    for dark in [false, true] {
        runtime.setSystemColorScheme(dark: dark)
        expect(ground(asked: nil) == (dark ? 0.07 : 1), "the window is as the system is")
        expect(ground(asked: .light) == 1, "an app that asks for light is light")
        expect(ground(asked: .dark) == 0.07, "an app that asks for dark is dark")
        runtime.setSystemColorScheme(dark: !dark)
        expect(ground(asked: .dark) == 0.07, "and stays dark when the system changes")
        expect(ground(asked: nil) == (dark ? 1 : 0.07), "it follows the system again")
    }
}

/// The scheme a view reads in its environment, handed to `seen`.
private struct SchemeReader: View {
    @Environment(\.colorScheme) private var scheme
    let seen: @MainActor (ColorScheme) -> Void

    var body: some View {
        let _ = seen(scheme)
        Text(scheme == .dark ? "dark" : "light")
    }
}

/// An app that chooses its appearance in a view of its own, with views
/// around that one.
private struct SchemeChooser: View {
    let around: @MainActor (ColorScheme) -> Void
    let inside: @MainActor (ColorScheme) -> Void
    let choice: @MainActor (Binding<ColorScheme?>, Binding<String>) -> Void

    struct Choice: View {
        let inside: @MainActor (ColorScheme) -> Void
        let choice: @MainActor (Binding<ColorScheme?>, Binding<String>) -> Void
        @State private var asked: ColorScheme?
        @State private var note = ""

        var body: some View {
            let _ = choice($asked, $note)
            VStack {
                Text(note)
                SchemeReader(seen: inside)
            }
            .preferredColorScheme(asked)
        }
    }

    var body: some View {
        VStack {
            SchemeReader(seen: around)
            Choice(inside: inside, choice: choice)
        }
    }
}

/// A light window with a dark sheet.
private struct SchemeSheet: View {
    let around: @MainActor (ColorScheme) -> Void
    let inside: @MainActor (ColorScheme) -> Void
    let sheet: @MainActor (Binding<Bool>) -> Void
    @State private var shown = false

    var body: some View {
        let _ = sheet($shown)
        SchemeReader(seen: around)
            .sheet(isPresented: $shown) { SchemeReader(seen: inside).preferredColorScheme(.dark) }
            .preferredColorScheme(.light)
    }
}

/// The views around the one that asks for an appearance read it as well, in
/// the frame it is asked for, and the system's again once the app lets go.
@MainActor
func checkPreferredSchemeRead(_ mock: MockRenderer) {
    let host = StubHost()
    let runtime = Runtime.shared
    let before = runtime.systemColorScheme
    defer { runtime.setSystemColorScheme(dark: before == .dark) }
    var around: ColorScheme?, inside: ColorScheme?, asked: Binding<ColorScheme?>?, note: Binding<String>?
    runtime.start(host: host, width: 240, height: 200)
    runtime.setSystemColorScheme(dark: false)
    runtime.installRootView {
        SchemeChooser(around: { around = $0 }, inside: { inside = $0 }, choice: { (asked, note) = ($0, $1) })
    }
    runtime.setNeedsRender()
    runtime.renderFrame()
    func ask(_ scheme: ColorScheme?) {
        asked?.wrappedValue = scheme
        runtime.renderFrame()
    }
    func reads(_ scheme: ColorScheme, _ what: String) {
        expect(around == scheme, "around it, \(what)")
        expect(inside == scheme, "inside it, \(what)")
        expect(runtime.colorScheme == scheme, "the frame's, \(what)")
    }
    reads(.light, "the system's light")
    ask(.dark)
    reads(.dark, "the dark the app asks for")
    runtime.setSystemColorScheme(dark: true)
    runtime.renderFrame()
    ask(.light)
    reads(.light, "the light the app asks for")
    runtime.setSystemColorScheme(dark: false)
    runtime.renderFrame()
    runtime.setSystemColorScheme(dark: true)
    runtime.renderFrame()
    reads(.light, "the app's light as the system changes")
    ask(nil)
    reads(.dark, "the system's again")
    ask(.light)
    reads(.light, "the light asked for again")
    // The app's frames are still built in place while it holds its choice.
    let partials = runtime.partialFrameCount
    note?.wrappedValue = "changed"
    runtime.renderFrame()
    expect(findTextInTree(mock.lastTree!, "changed"), "a change beside the choice shows")
    expect(runtime.partialFrameCount == partials + 1, "and is built in place")
    reads(.light, "the light, with a change beside it")

    // A window's choice is its own: another window follows the system.
    let other = Runtime()
    var otherReads: ColorScheme?, otherAsks: Binding<ColorScheme?>?
    Runtime.run(in: other) {
        Renderer.bind(MockRenderer())
        other.setSystemColorScheme(dark: true)
        other.start(host: StubHost(), width: 240, height: 200)
        other.installRootView {
            SchemeChooser(around: { otherReads = $0 }, inside: { _ in }, choice: { asked, _ in otherAsks = asked })
        }
        other.setNeedsRender()
        other.renderFrame()
    }
    expect(otherReads == .dark, "another window follows the system")
    Runtime.run(in: other) {
        otherAsks?.wrappedValue = .dark
        other.renderFrame()
    }
    runtime.setNeedsRender()
    runtime.renderFrame()
    expect(otherReads == .dark && other.colorScheme == .dark, "it keeps the dark it asks for")
    reads(.light, "the light, with a dark window beside it")

    // A sheet that asks for another: it reads its own, and the window has
    // its own again once the sheet has gone.
    var sheetReads: ColorScheme?, shown: Binding<Bool>?
    runtime.installRootView {
        SchemeSheet(around: { around = $0 }, inside: { sheetReads = $0 }, sheet: { shown = $0 })
    }
    runtime.setNeedsRender()
    runtime.renderFrame()
    expect(around == .light, "the window's light before its sheet")
    shown?.wrappedValue = true
    runtime.renderFrame()
    expect(sheetReads == .dark, "a sheet reads the dark it asks for")
    shown?.wrappedValue = false
    runtime.renderFrame()
    expect(around == .light && runtime.colorScheme == .light, "the window's light after its sheet")
}

/// The blue segments in Storybook's background example have fixed
/// 12-point corners. Skip the unit-square placeholder, but keep a fitted
/// segment visible during a continuous resize.
@MainActor
func checkDecodedCustomShape(_ mock: MockRenderer) {
    let host = StubHost()
    var widths: [Double] = []
    host.onFilledPath = { paths in
        let xs = paths.flatMap { $0 }.map { Double($0.x) }
        if let left = xs.min(), let right = xs.max() { widths.append(right - left) }
    }
    let runtime = Runtime.shared
    runtime.installRootView { CornerSegment().fill(Color.blue) }
    runtime.start(host: host, width: 240, height: 48)
    let encoder = FlatTreeEncoder()
    var reports: [(String, String)] = []
    let decoder = FlatTreeDecoder { id, value in reports.append((id, value)) }
    func refresh() -> RenderNode {
        runtime.setNeedsRender()
        runtime.renderFrame()
        return decoder.decode(bytes: encoder.encode(root: mock.lastTree!))
    }
    let first = refresh()
    runtime.drawTree(root: first)
    runtime.drawTree(root: first)
    expect(widths.isEmpty, "the unsized path stays hidden")
    expect(reports.map { $0.1 } == ["240.0x48.0"], "one report for the initial shape size: \(reports)")
    guard let (id, value) = reports.first else { return }
    runtime.hostViewEvent(id: id, value: value)
    let fitted = refresh()
    runtime.drawTree(root: fitted)
    expect(widths.count == 1 && abs(widths[0] - 240) < 0.01, "the segment fits its actual width")
    runtime.resize(width: 190.34, height: 48)
    runtime.drawTree(root: fitted)
    expect(widths.count == 2 && abs(widths[1] - 190.34) < 0.01,
           "keep the fitted outline visible during a resize")
    expect(reports.map { $0.1 } == ["240.0x48.0", "190.3x48.0"], "resize requests the new size once")
    runtime.hostViewEvent(id: id, value: "190.3x48.0")
    runtime.drawTree(root: refresh())
    expect(widths.count == 3 && abs(widths[2] - 190.34) < 0.01 && reports.count == 2,
           "the updated path replaces it without another request")
}

/// `.onOpenURL`: a URL delivered to the runtime reaches the handler a view
/// registered, and a change it makes is rendered.
nonisolated(unsafe) var openedURLs: [String] = []
struct OpenURLScreen: View {
    @State private var opened = 0
    var body: some View {
        Text("Opened \(opened)")
            .onOpenURL { url in
                openedURLs.append(url.absoluteString)
                opened += 1
            }
    }
}

@MainActor
func checkOpenURL(_ mock: MockRenderer) {
    openedURLs = []
    Runtime.shared.installRootView { OpenURLScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    Runtime.shared.openURL(external: "visor://connect?code=abc")
    Runtime.shared.renderFrame()
    Runtime.shared.renderFrame()
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    var texts: [String] = []
    func collect(_ n: IsoFlat_Node) {
        if n.kind == .text, let t = n.v { texts.append(t) }
        for i in 0..<n.ch.count { collect(n.ch[i]) }
    }
    collect(getRoot(byteBuffer: &buffer) as IsoFlat_Node)
    expect(openedURLs == ["visor://connect?code=abc"], "the handler got the URL (got \(openedURLs))")
    expect(texts.contains("Opened 1"), "the change the handler made is rendered (got \(texts))")
}

/// An app that shows nothing until its URL has come (a web site's page is its
/// address) hears it all the same, in a window and in what scrolls.
private struct NothingUntilOpened: View {
    let scrolls: Bool
    @State private var page: String?

    @ViewBuilder private var pages: some View {
        if let page {
            Text("Page \(page)")
            Text("Below")
        }
    }

    var body: some View {
        if scrolls {
            ScrollView { Group { pages }.onOpenURL { opened($0) } }
        } else {
            Group { pages }.onOpenURL { opened($0) }
        }
    }

    private func opened(_ url: URL) {
        openedURLs.append(url.absoluteString)
        page = url.host
    }
}

@MainActor
func checkOpenURLBeforeAnyView() {
    for scrolls in [false, true] {
        openedURLs = []
        Runtime.shared.installRootView { NothingUntilOpened(scrolls: scrolls) }
        Runtime.shared.start(host: StubHost(), width: 320, height: 480)
        func settle() { var n = 0; while Runtime.shared.wantsFrame && n < 20 { Runtime.shared.renderFrame(); n += 1 } }
        settle()
        for page in ["first", "second"] {
            Runtime.shared.openURL(external: "isomer-tests://\(page)")
            settle()
            expect(findTextInTree(Runtime.shared.retainedTree!, "Page \(page)"), "the page its URL asks for shows, scrolls \(scrolls)")
        }
        expect(openedURLs == ["isomer-tests://first", "isomer-tests://second"],
               "each URL is heard once, over no view and over two, scrolls \(scrolls) (got \(openedURLs))")
    }
}

/// `Link`: a button with its title, whose tap asks the host to open the
/// destination (visor's onboarding has three in a Form). An app's own
/// `openURL` is asked first.
nonisolated(unsafe) var linkURLsHandled: [String] = []
struct LinkScreen: View {
    var body: some View {
        Form {
            Section {
                Link("Get Tailscale", destination: URL(string: "https://tailscale.com/download")!)
            }
        }
    }
}

struct HandledLinkScreen: View {
    var body: some View {
        VStack {
            Text("Guides").accessibilityAddTraits(.isHeader)
            Text("Start").accessibilityHeading(.h1).accessibilityAddTraits(.isHeader)
            Text("Plain").accessibilityAddTraits(.isHeader).accessibilityRemoveTraits(.isHeader)
            Text("Other").accessibilityAddTraits(.isImage)
            Link("Here", destination: URL(string: "docs/start.html")!)
            Link("Out", destination: URL(string: "https://example.com/")!).buttonStyle(.bordered).disabled(true)
        }
        .environment(\.openURL, OpenURLAction { url in
            linkURLsHandled.append(url.absoluteString)
            return .handled
        })
    }
}

@MainActor
func checkLink(_ mock: MockRenderer) {
    hostOpenedURLs = []
    Runtime.shared.installRootView { LinkScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    expect(findTextInTree(mock.lastTree!, "Get Tailscale"), "the link shows its title")
    let encoder = FlatTreeEncoder()
    _ = encoder.encode(root: mock.lastTree!)
    let taps = encoder.handlers.keys.filter { $0.hasSuffix(".tap") }
    expect(taps.count == 1, "the link is one tap target (got \(taps.count))")
    if let tap = taps.first {
        Runtime.shared.installTreeHandlers(encoder.handlers)
        Runtime.shared.hostViewEvent(id: tap, value: "")
    }
    expect(hostOpenedURLs == ["https://tailscale.com/download"], "a tap asks the host to open the destination (got \(hostOpenedURLs))")

    // The hosts know where it leads, and an app's `openURL` answers first.
    hostOpenedURLs = []
    linkURLsHandled = []
    Runtime.shared.installRootView { HandledLinkScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    let handled = FlatTreeEncoder()
    let tree = lastFlatTree(mock, handled)
    let links = flatNodes(tree) { param($0, "href") != nil }
    expect(links.map { param($0, "href") } == ["docs/start.html", "https://example.com/"], "each link says where it leads (got \(links.map { param($0, "href") }))")
    expect(links.last.map { param($0, "disabled") } == "1", "a disabled link says so")
    if let tap = links.first?.tap {
        Runtime.shared.installTreeHandlers(handled.handlers)
        Runtime.shared.hostViewEvent(id: tap, value: "")
    }
    expect(linkURLsHandled == ["docs/start.html"] && hostOpenedURLs == [], "the app's openURL takes the press (got \(linkURLsHandled), host \(hostOpenedURLs))")
    let headings = flatNodes(tree) { $0.kind == .text && $0.v != nil }.map { "\($0.v!):\(param($0, "a11yHeading") ?? "-")" }
    expect(Array(headings.prefix(4)) == ["Guides:0", "Start:1", "Plain:-", "Other:-"], "a heading crosses with its level (got \(headings))")
}

/// Toolbar content of an app's own (`@ToolbarContentBuilder`), as visor's
/// MigrationSheet has it: a `switch` over a phase with an associated value,
/// blocks of two items, an `if`; and `ProgressView(value:label:)`.
enum SheetPhase { case ready, moving, done(String), failed }
nonisolated(unsafe) var sheetPhase = SheetPhase.ready
nonisolated(unsafe) var sheetShowsHelp = false
struct MigrationLikeSheet: View {
    var body: some View {
        NavigationStack {
            Form {
                if case .moving = sheetPhase {
                    ProgressView(value: 0.5) { Text("Copying files") }
                }
                Text("Sheet")
            }
            .navigationTitle("Migrate")
            .toolbar { toolbar }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        switch sheetPhase {
        case .done(let session):
            ToolbarItem(placement: .confirmationAction) { Button("Open \(session)") {} }
        case .failed:
            ToolbarItem(placement: .cancellationAction) { Button("Close") {} }
            ToolbarItem(placement: .confirmationAction) { Button("Try Again") {} }
        case .moving:
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") {}.disabled(true) }
        case .ready:
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") {} }
            ToolbarItem(placement: .confirmationAction) { Button("Migrate") {} }
        }
        if sheetShowsHelp {
            ToolbarItem(placement: .primaryAction) { Button("Help") {} }
        }
    }
}

@MainActor
func checkToolbarContent(_ mock: MockRenderer) {
    sheetPhase = .ready
    sheetShowsHelp = false
    Runtime.shared.installRootView { MigrationLikeSheet() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    func bar() -> (leading: String, trailing: String) {
        var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
        let tree = getRoot(byteBuffer: &buffer) as IsoFlat_Node
        return (findParam(tree, key: "leading") ?? "", findParam(tree, key: "trailingItems") ?? "")
    }
    func frame() {
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
    }
    var items = bar()
    expect(items.leading == "Cancel" && items.trailing == "Migrate", "ready: Cancel and Migrate (got \(items))")
    sheetPhase = .moving
    frame()
    items = bar()
    expect(items.leading == "Cancel" && items.trailing == "", "moving: Cancel alone (got \(items))")
    expect(findTextInTree(mock.lastTree!, "Copying files"), "a progress bar's label of the app's")
    sheetPhase = .done("chat")
    sheetShowsHelp = true
    frame()
    items = bar()
    expect(items.leading == "" && items.trailing.contains("Open chat") && items.trailing.contains("Help"),
           "done: Open, and the if's Help (got \(items))")
    sheetPhase = .failed
    sheetShowsHelp = false
    frame()
    items = bar()
    expect(items.leading == "Close" && items.trailing == "Try Again", "failed: Close and Try Again (got \(items))")
}

/// `ToolbarContent.hidden(_:)`: hidden by default, shown for `false`, and
/// a hidden item takes no place in the bar.
nonisolated(unsafe) var closeHidden = false
struct HiddenToolbarSheet: View {
    var body: some View {
        NavigationStack {
            Text("Sheet")
                .navigationTitle("Inspector")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") {} }
                        .hidden(closeHidden)
                    ToolbarItem(placement: .confirmationAction) { Button("Done") {} }
                    ToolbarItem(placement: .primaryAction) { Button("Help") {} }
                        .hidden()
                }
        }
    }
}

@MainActor
func checkHiddenToolbarContent(_ mock: MockRenderer) {
    closeHidden = false
    Runtime.shared.installRootView { HiddenToolbarSheet() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    func bar() -> (leading: String, trailing: String) {
        var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
        let tree = getRoot(byteBuffer: &buffer) as IsoFlat_Node
        return (findParam(tree, key: "leading") ?? "", findParam(tree, key: "trailingItems") ?? "")
    }
    var items = bar()
    expect(items.leading == "Close", "hidden(false) shows the item (got \(items))")
    expect(items.trailing == "Done", "hidden() leaves the action out of the bar (got \(items))")
    closeHidden = true
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    items = bar()
    expect(items.leading == "" && items.trailing == "Done", "hidden(true) removes the item (got \(items))")
}

/// A view whose build registers what its navigation stack reads (a title,
/// a toolbar item, a URL handler) is reused like any other: its
/// registrations are made again, once, when it is.
nonisolated(unsafe) var replayTick = 0
nonisolated(unsafe) var titledPaneBuilds = 0
struct TitledPane: View {
    var body: some View {
        titledPaneBuilds += 1
        return Text("Pane")
            .navigationTitle("Hello")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Add") {} } }
            .onOpenURL { _ in replayURLsOpened += 1 }
    }
}
nonisolated(unsafe) var replayURLsOpened = 0
struct ReplayScreen: View {
    var body: some View {
        NavigationStack {
            VStack {
                Text("tick \(replayTick)")
                TitledPane()
            }
        }
    }
}

@MainActor
func checkRegistrationReplay(_ mock: MockRenderer) {
    titledPaneBuilds = 0
    replayTick = 0
    Runtime.shared.installRootView { ReplayScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    func bar() -> (title: Int, items: Int) {
        var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
        let tree = getRoot(byteBuffer: &buffer) as IsoFlat_Node
        return (countParam(tree, key: "title", value: "Hello"), countParam(tree, key: "trailingItems", value: "Add"))
    }
    let first = bar()
    expect(first.title == 1 && first.items == 1, "the bar has the pane's title and item (got \(first))")
    let builds = titledPaneBuilds
    for tick in 1...2 {
        replayTick = tick
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        expect(findTextInTree(mock.lastTree!, "tick \(tick)"), "the frame was built (tick \(tick))")
    }
    expect(titledPaneBuilds == builds, "the pane was reused (built \(titledPaneBuilds - builds) more times)")
    let later = bar()
    expect(later.title == 1 && later.items == 1, "the reused pane's title and item are in the bar, once (got \(later))")
    replayURLsOpened = 0
    Runtime.shared.openURL(external: "visor://x")
    Runtime.shared.renderFrame()
    expect(replayURLsOpened == 1, "its URL handler is registered once (ran \(replayURLsOpened) times)")
}

/// A self-drawing renderer's navigation (no semantic navigation): the large
/// title goes into the content's scroll once, frame after frame, though the
/// scroll is in a reused subtree (it was put in again every frame: the web
/// GPU renderer's sidebar showed "Isomer" once per frame drawn).
final class DrawingMockRenderer: TreeRenderer {
    let semanticNavigation = false
    private(set) var lastTree: RenderNode?

    func render(tree: RenderNode) {
        lastTree = tree
    }
}

/// The bar is a sibling of the changed content. Replacing the bar would
/// hide a stale scroll binding in the host's retained drawing tree.
private func changesOnlyNavigationContent(_ bytes: [UInt8]) -> Bool {
    guard let ops = try? IsoFlat_Patch(patchBytes: bytes).ops, !ops.isEmpty else { return false }
    return ops.allSatisfy { $0.path == "n.1" || $0.path?.hasPrefix("n.1.") == true }
}

/// Draw a guest's patches in a separate runtime so the guest never sees
/// the wheel. The scrolling title is bold and its inline copy is semibold.
@MainActor
private final class HeadingHost {
    private let runtime = Runtime(), host = StubHost()
    private var events: [(String, String)] = []
    private lazy var decoder = FlatTreeDecoder { [weak self] id, value in self?.events.append((id, value)) }
    private(set) var centers: [String: (Double, Double)] = [:]
    private(set) var ink: [Int: [Double]] = [:]
    private(set) var panes: [CGRect] = []

    private var alpha: Double { Runtime.run(in: runtime) { Color.primary.alpha } }
    var expanded: Bool { ink == [600: [0], 700: [alpha]] }
    var collapsed: Bool { ink[600] == [alpha] }

    init(width: Double, height: Double) {
        host.onInk = { [weak self] text, weight, color in
            if text == "Library" { self?.ink[weight, default: []].append(color.opacity) }
        }
        host.onTextCenter = { [weak self] text, x, y in self?.centers[text] = (x, y) }
        Runtime.run(in: runtime) {
            Renderer.bind(DrawingMockRenderer())
            runtime.start(host: host, width: width, height: height)
        }
    }

    @discardableResult
    private func draw(_ tree: RenderNode) -> RenderNode {
        centers.removeAll()
        ink.removeAll()
        runtime.drawTree(root: decoder.prepareForDrawing(tree))
        panes = laidOutViews(tree).filter { $0.kind == "scroll" }.map(\.frame)
        return tree
    }

    func apply(_ patch: [UInt8], to previous: RenderNode? = nil) -> RenderNode {
        Runtime.run(in: runtime) { draw(decoder.applyPatch(bytes: patch, to: previous)) }
    }

    func decode(_ full: [UInt8]) -> RenderNode {
        Runtime.run(in: runtime) { draw(decoder.decode(bytes: full)) }
    }

    func wheel(_ delta: Double, at point: (Double, Double), in tree: RenderNode) {
        Runtime.run(in: runtime) {
            runtime.wheelEvent(x: point.0, y: point.1, deltaX: 0, deltaY: delta)
            draw(tree)
        }
    }

    func tapSwap(in frame: HostFrame) -> Bool {
        guard let point = centers["Swap"] else { return false }
        events.removeAll()
        Runtime.run(in: runtime) {
            for kind in [0, 1] { runtime.pointerEvent(kind: kind, x: point.0, y: point.1) }
        }
        guard events.count == 1, let event = events.first, event.0 == frame.tapTarget("Swap") else { return false }
        return frame.send(event.0, event.1)
    }
}

/// Only this child reads the state. Its enclosing stack supplies the title.
private struct StatefulHeadingRows: View {
    let keyed: Bool
    @State private var alternate = false

    var body: some View {
        HStack(spacing: 0) {
            Button("Swap") { alternate.toggle() }
            ScrollView { Text(alternate ? "Row B" : "Row A").padding(.bottom, 900) }
                .id(keyed && alternate)
        }
    }
}

@MainActor
func checkStatefulHeading() {
    enum Swap { case newID, sameID, laterScroll }
    for swap in [Swap.newID, .sameID, .laterScroll] {
        var whole: IsoFlat_Node?
        for partial in [false, true] {
            let label = "\(swap), partial updates \(partial)"
            let feature = Runtime(), guest = DrawingMockRenderer()
            let drawing = HeadingHost(width: 360, height: 360)
            Runtime.run(in: feature) {
                Renderer.bind(guest)
                feature.partialFramesEnabled = partial
                feature.verifyPartialFrames = false // Verification would substitute a whole build.
                feature.installRootView {
                    NavigationStack {
                        VStack(spacing: 0) {
                            if swap == .laterScroll { ScrollView { Text("First") }.frame(height: 110) }
                            StatefulHeadingRows(keyed: swap != .sameID)
                        }
                        .navigationTitle("Library").toolbar(.visible, for: .navigationBar)
                    }
                }
                feature.start(host: StubHost(), width: 360, height: 360)
                let source = guest.lastTree!, initial = HostFrame(source)
                let root = drawing.apply(initial.encoder.encodePatch(root: source))
                let before = flatNodes(initial.root) { $0.kind == .scroll }
                guard let bar = initial.root.ch.first, bar.view == "navbar", param(bar, "large") == "1",
                      before.count == (swap == .laterScroll ? 2 : 1), let page = before.last,
                      let id = param(page, "scrollID"), !id.isEmpty, countFlatTexts(before[0], "Library") == 1,
                      countFlatTexts(page, "Row A") == 1, let row = drawing.centers["Row A"], drawing.expanded else {
                    return expect(false, "initial page and heading for \(label)")
                }
                if swap == .newID {
                    drawing.wheel(48, at: row, in: root)
                    expect(drawing.centers["Row A"].map { abs(row.1 - $0.1 - 48) < 0.001 } == true
                           && drawing.collapsed, "A collapses for \(label)")
                }

                let count = feature.partialFrameCount
                guard drawing.tapSwap(in: initial) else { return expect(false, "one routed tap for \(label)") }
                let updated = guest.lastTree!, wire = HostFrame(updated).root
                let after = flatNodes(wire) { $0.kind == .scroll }
                let patch = initial.encoder.encodePatch(root: updated)
                guard after.count == before.count, let next = after.last, let newID = param(next, "scrollID"),
                      !newID.isEmpty, (newID == id) == (swap == .sameID), countFlatTexts(next, "Row B") == 1,
                      countFlatTexts(next, "Row A") == 0, wire.ch.first == bar,
                      changesOnlyNavigationContent(patch) else {
                    return expect(false, "only page content changed for \(label)")
                }
                expect(countFlatTexts(after[0], "Library") == 1 && countFlatTexts(wire, "Library") == 1,
                       "the first scroll owns the only large title for \(label)")
                if partial {
                    expect(wire == whole, "guest matches the whole build for \(label)")
                    if swap == .laterScroll {
                        expect(feature.partialFrameCount == count + 1 && feature.frameStats.kind == .partial
                               && updated === source && after[0] == before[0], "owner stays in place for \(label)")
                    }
                } else {
                    expect(feature.partialFrameCount == count, "forced whole build for \(label)")
                    whole = wire
                }
                let retained = drawing.apply(patch, to: root)
                expect(retained === root && drawing.expanded, "one large title for \(label), saw \(drawing.ink)")
                expect(drawing.centers["Row B"].map { abs($0.1 - row.1) < 0.001 } == true,
                       "B starts below the heading for \(label)")
            }
        }
    }
}

/// The guest chooses the heading scroll before GeometryReader builds.
/// Its preview appears earlier on the wire but cannot own the heading.
@MainActor
func checkHeadingScrollAfterReaderPatch() {
    let feature = Runtime(), guest = DrawingMockRenderer(), encoder = FlatTreeEncoder()
    @MainActor func frame(preview: Bool) -> (patch: [UInt8], full: [UInt8]) {
        Runtime.run(in: feature) {
            Renderer.bind(guest)
            feature.installRootView {
                NavigationStack {
                    VStack(spacing: 0) {
                        GeometryReader { _ in
                            if preview {
                                ScrollView { Text("Preview").padding(.top, 40).padding(.bottom, 500) }
                            } else {
                                Text("Static")
                            }
                        }
                        .frame(height: 140)
                        ScrollView { Text("Row").padding(.bottom, 900) }
                    }
                    .navigationTitle("Library").toolbar(.visible, for: .navigationBar)
                }
            }
            feature.start(host: StubHost(), width: 320, height: 480)
            let source = guest.lastTree!
            return (encoder.encodePatch(root: source), FlatTreeEncoder().encode(root: source))
        }
    }

    let drawing = HeadingHost(width: 320, height: 480)
    let first = frame(preview: false)
    let root = drawing.apply(first.patch)
    guard let initial = try? IsoFlat_Node(treeBytes: first.full), let bar = initial.ch.first,
          bar.view == "navbar", param(bar, "large") == "1", countFlatTexts(initial, "Static") == 1 else {
        return expect(false, "large heading with a static preview")
    }
    let before = flatNodes(initial) { $0.kind == .scroll }
    guard before.count == 1, let id = param(before[0], "scrollID"), !id.isEmpty,
          countFlatTexts(before[0], "Library") == 1, countFlatTexts(before[0], "Row") == 1,
          drawing.panes.count == 1, !drawing.panes[0].isEmpty, let row = drawing.centers["Row"] else {
        return expect(false, "one scroll owns the heading and row")
    }
    expect(drawing.expanded, "heading starts expanded")
    drawing.wheel(48, at: row, in: root)
    expect(drawing.centers["Row"].map { abs(row.1 - $0.1 - 48) < 0.001 } == true, "page moves 48 points")
    expect(drawing.collapsed, "page reveals the inline title")

    let second = frame(preview: true)
    guard let wire = try? IsoFlat_Node(treeBytes: second.full), wire.ch.first == bar,
          changesOnlyNavigationContent(second.patch) else {
        return expect(false, "preview patch leaves the bar unchanged")
    }
    let after = flatNodes(wire) { $0.kind == .scroll }
    guard after.count == 2, let other = param(after[0], "scrollID"), !other.isEmpty, other != id,
          countFlatTexts(after[0], "Preview") == 1, countFlatTexts(after[0], "Library") == 0,
          param(after[1], "scrollID") == id, countFlatTexts(after[1], "Library") == 1,
          countFlatTexts(after[1], "Row") == 1 else {
        return expect(false, "the preview precedes the original heading scroll")
    }
    let updated = drawing.apply(second.patch, to: root)
    expect(updated === root, "the reader patch keeps the navigation column")
    let panes = drawing.panes
    guard panes.count == 2, !panes[0].isEmpty, !panes[1].isEmpty, panes[0].maxY <= panes[1].minY + 0.001,
          let preview = drawing.centers["Preview"], let moved = drawing.centers["Row"],
          abs(row.1 - moved.1 - 48) < 0.001 else {
        return expect(false, "the preview appears above the still-scrolled page")
    }
    expect(drawing.collapsed, "revealing the preview preserves the inline title, saw \(drawing.ink)")
    drawing.wheel(24, at: preview, in: updated)
    expect(drawing.centers["Preview"].map { abs(preview.1 - $0.1 - 24) < 0.001 } == true
           && drawing.centers["Row"]?.1 == moved.1, "only the preview moves 24 points")
    expect(drawing.collapsed, "scrolling the preview leaves the title alone, saw \(drawing.ink)")
    drawing.wheel(-48, at: moved, in: updated)
    expect(drawing.centers["Row"].map { abs($0.1 - row.1) < 0.001 } == true, "the heading row returns")
    expect(drawing.expanded, "only the page expands the title, saw \(drawing.ink)")

    // A fresh host can also pick the preview, so measure it independently.
    let fresh = HeadingHost(width: 320, height: 480)
    let control = fresh.decode(second.full)
    guard fresh.panes.count == 2, !fresh.panes[1].isEmpty,
          let start = fresh.centers["Row"], let marker = fresh.centers["Preview"] else {
        return expect(false, "fresh decode places both scrolls")
    }
    expect(fresh.expanded, "fresh heading starts expanded")
    fresh.wheel(48, at: start, in: control)
    expect(fresh.centers["Row"].map { abs(start.1 - $0.1 - 48) < 0.001 } == true
           && fresh.centers["Preview"]?.1 == marker.1, "only the fresh page moves 48 points")
    expect(fresh.collapsed, "fresh title follows the heading scroll, saw \(fresh.ink)")
}

/// The heading can move between a stateful leading pane and an unchanged sibling.
private struct ChangingLeadPane: View {
    let initiallyOpen: Bool
    @State private var swapped = false

    var body: some View {
        HStack(spacing: 0) {
            Button("Swap") { swapped.toggle() }
            if initiallyOpen != swapped {
                ScrollView { Text("Preview").padding(.bottom, 500) }
            } else {
                Text("Static")
            }
        }
    }
}

private struct CachedHeadingPage: View {
    var body: some View {
        // This cached root is distinct from the scroll the stack mutates.
        VStack(spacing: 0) { ScrollView { Text("Body").padding(.bottom, 900) } }
    }
}

@MainActor
func checkHeadingMovesAcrossSiblings() {
    for initiallyOpen in [false, true] {
        var reference: IsoFlat_Node?
        for reuse in [false, true] {
            let label = "preview starts open \(initiallyOpen), reuse \(reuse)"
            let feature = Runtime(), guest = DrawingMockRenderer(), drawing = HeadingHost(width: 320, height: 480)
            Runtime.run(in: feature) {
                Renderer.bind(guest)
                feature.subtreeReuseEnabled = reuse
                feature.verifyPartialFrames = false
                feature.installRootView {
                    NavigationStack {
                        VStack(spacing: 0) {
                            ChangingLeadPane(initiallyOpen: initiallyOpen).frame(height: 140)
                            CachedHeadingPage()
                        }
                        .navigationTitle("Library").toolbar(.visible, for: .navigationBar)
                    }
                }
                feature.start(host: StubHost(), width: 320, height: 480)
                let initial = HostFrame(guest.lastTree!)
                initial.encoder.verifyIncremental = true
                let root = drawing.apply(initial.encoder.encodePatch(root: guest.lastTree!))
                let before = flatNodes(initial.root) { $0.kind == .scroll }
                guard before.count == (initiallyOpen ? 2 : 1), let page = before.last,
                      let id = param(page, "scrollID"), !id.isEmpty, countFlatTexts(page, "Body") == 1,
                      countFlatTexts(before[0], "Library") == 1, drawing.expanded,
                      drawing.tapSwap(in: initial) else { return expect(false, "initial owner and Swap for \(label)") }
                let updated = guest.lastTree!, wire = HostFrame(updated).root
                let patch = initial.encoder.encodePatch(root: updated)
                let after = flatNodes(wire) { $0.kind == .scroll }
                guard after.count == (initiallyOpen ? 1 : 2), let body = after.last,
                      param(body, "scrollID") == id, countFlatTexts(body, "Body") == 1,
                      countFlatTexts(after[0], initiallyOpen ? "Body" : "Preview") == 1 else {
                    return expect(false, "only the leading pane changes scroll eligibility for \(label)")
                }
                if reuse { expect(wire == reference, "guest matches the uncached guest for \(label)") }
                else { reference = wire }
                expect(countFlatTexts(after[0], "Library") == 1 && countFlatTexts(wire, "Library") == 1,
                       "guest places exactly one title on its new owner for \(label)")
                expect(initial.encoder.incrementalMismatches == 0, "patch matches the fresh guest encoding for \(label)")
                let retained = drawing.apply(patch, to: root)
                expect(retained === root && drawing.expanded, "one drawn title for \(label), saw \(drawing.ink)")
            }
        }
    }
}

nonisolated(unsafe) var largeTitleTick = 0
struct TitledList: View {
    var body: some View {
        List { Text("Row") }.navigationTitle("Sidebar")
    }
}
struct LargeTitleScreen: View {
    var body: some View {
        NavigationStack {
            VStack {
                Text("tick \(largeTitleTick)")
                TitledList()
            }
        }
    }
}

func countTexts(_ node: RenderNode, _ value: String) -> Int {
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: node))
    return countFlatTexts(getRoot(byteBuffer: &buffer) as IsoFlat_Node, value)
}

func countFlatTexts(_ node: IsoFlat_Node, _ value: String) -> Int {
    var count = node.kind == .text && node.v == value ? 1 : 0
    for child in node.ch { count += countFlatTexts(child, value) }
    return count
}

private struct FilterPage: View {
    @State private var query = ""
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                TextField("Filter", text: $query)
                Text("Echo " + query)
                Color.clear.frame(height: 900)
            }
        }
    }
}

/// The page itself owns the scroll. Test the retained tree, then compare
/// each edit with a whole build, including the column's navigation content.
@MainActor
private func checkDirectHeadingEdits() {
    for verify in [false, true] {
        let feature = Runtime(), guest = DrawingMockRenderer()
        Runtime.run(in: feature) {
            Renderer.bind(guest)
            feature.subtreeReuseEnabled = true
            feature.partialFramesEnabled = true
            feature.verifyPartialFrames = verify
            feature.installRootView {
                NavigationStack {
                    FilterPage().navigationTitle("Library").toolbar(.visible, for: .navigationBar)
                }
            }
            feature.start(host: StubHost(), width: 320, height: 480)
            let partials = feature.partialFrameCount, mismatches = feature.partialMismatches
            let initial = HostFrame(guest.lastTree!), encoder = initial.encoder
            guard let field = flatNodes(initial.root, where: { $0.kind == .textfield }).first,
                  let edit = field.edit else { return expect(false, "page has a filter field") }
            encoder.incrementalEnabled = true
            encoder.verifyIncremental = true
            let drawing = HeadingHost(width: 320, height: 480)
            let root = drawing.apply(encoder.encodePatch(root: guest.lastTree!))
            expect(drawing.expanded, "the large title starts expanded")
            var text = "", encodedFromChanges = 0
            for character in "abcdefghijklmnop" {
                if text.count == 8 {
                    guard let row = drawing.centers["Echo " + text] else {
                        return expect(false, "the echo is visible before scrolling")
                    }
                    drawing.wheel(48, at: row, in: root)
                    expect(drawing.collapsed, "scrolling collapses the large title")
                }
                guard encoder.handlers[edit] != nil else { return expect(false, "live filter handler") }
                text.append(character)
                feature.installTreeHandlers(encoder.handlers)
                feature.hostViewEvent(id: edit, value: text)
                feature.renderFrame()
                let patch = encoder.encodePatch(root: guest.lastTree!)
                if encoder.lastPassIncremental { encodedFromChanges += 1 }
                let updated = drawing.apply(patch, to: root)
                guard updated === root, let page = firstVerticalScroll(updated) else {
                    return expect(false, "update the retained page after typing " + text)
                }
                expect(countTexts(page, "Echo " + text) == 1, "retained echo after typing " + text)
                expect(countTexts(page, "Library") == 1, "one retained large title after typing " + text)
                expect(text.count <= 8 ? drawing.expanded : drawing.collapsed,
                       "typing preserves the current title blend after " + text)
            }
            expect(verify || encodedFromChanges == text.count, "encode each partial frame from changes")
            expect(encoder.incrementalMismatches == 0, "incremental title patches agree with full encodings")
            expect(feature.partialFrameCount - partials == text.count, "typing rebuilds only the page")
            expect(feature.partialMismatches == mismatches, "partial page edits agree with a whole build")
        }
    }
}

/// Only the descendant rebuilds. Its VStack and the enclosing scroll keep
/// their kind and size while the last navigation registration disappears.
private struct ConditionalHeadingRows: View {
    @State private var query = ""
    var body: some View {
        VStack(spacing: 0) {
            TextField("Filter", text: $query)
            Text("Echo " + query)
            if query.isEmpty {
                Text("Row").navigationTitle("Library")
            } else {
                Text("Row")
            }
            Color.clear.frame(height: 800)
        }
    }
}

@MainActor
private func checkRemovedHeadingEffect(semantic: Bool) {
    var reference: [[UInt8]] = []
    for reuse in [false, true] {
        let feature = Runtime(), guest = DrawingMockRenderer(), host = MockRenderer()
        Runtime.run(in: feature) {
            if semantic { Renderer.bind(host) } else { Renderer.bind(guest) }
            feature.subtreeReuseEnabled = reuse
            feature.partialFramesEnabled = reuse
            // Observe the retained result before verification can substitute a whole build.
            feature.verifyPartialFrames = false
            feature.installRootView {
                NavigationStack {
                    ScrollView { ConditionalHeadingRows() }
                        .toolbar(.visible, for: .navigationBar)
                }
            }
            feature.start(host: StubHost(), width: 320, height: 480)
            var kinds: [String] = [], titles: [Int] = []
            for (step, query) in ["", "a", "ab", "", "c"].enumerated() {
                let label = "removed heading semantic=\(semantic) step \(step) reuse=\(reuse)"
                if step > 0 {
                    let before = HostFrame((semantic ? host.lastTree : guest.lastTree)!)
                    guard let field = flatNodes(before.root, where: { $0.kind == .textfield }).first,
                          let edit = field.edit, before.encoder.handlers[edit] != nil else {
                        return expect(false, "\(label) has an edit handler")
                    }
                    feature.installTreeHandlers(before.encoder.handlers)
                    feature.hostViewEvent(id: edit, value: query)
                    feature.renderFrame()
                    kinds.append(feature.frameStats.kind.rawValue)
                    let partial = reuse && step == 2
                    expect(feature.frameStats.kind == (partial ? .partial : .whole),
                           "\(label) rebuilds the stack only when the title changes")
                }
                let tree = (semantic ? host.lastTree : guest.lastTree)!, frame = HostFrame(tree)
                let bytes = FlatTreeEncoder().encode(root: tree)
                if reuse {
                    expect(reference.indices.contains(step) && reference[step] == bytes,
                           "\(label) equals the uncached build")
                } else {
                    reference.append(bytes)
                }
                if semantic {
                    guard let stack = frame.hostViews("navstack").first else {
                        return expect(false, "\(label) keeps the host stack")
                    }
                    let title = stack.v ?? ""
                    titles.append(title.isEmpty ? 0 : 1)
                    expect(title == (query.isEmpty ? "Library" : ""), "\(label) refreshes the host title")
                    if !query.isEmpty { expect(frame.shows("Echo " + query), "\(label) updates host rows") }
                    continue
                }
                guard let bar = frame.root.ch.first, bar.view == "navbar",
                      let page = flatNodes(frame.root, where: { $0.kind == .scroll }).first else {
                    return expect(false, "\(label) keeps the bar and page")
                }
                let count = countFlatTexts(page, "Library")
                titles.append(count)
                expect(count == (query.isEmpty ? 1 : 0), "\(label) removes the stale large title")
                expect((param(bar, "title") ?? "") == (query.isEmpty ? "Library" : "")
                       && param(bar, "large") == (query.isEmpty ? "1" : "0"),
                       "\(label) refreshes the bar")
                if !query.isEmpty { expect(countFlatTexts(page, "Echo " + query) == 1, "\(label) updates rows") }
            }
            print("Removed heading semantic=\(semantic) reuse=\(reuse) titles=\(titles) kinds=\(kinds)")
        }
    }
}

@MainActor
func checkLargeTitleOnce(_ previous: MockRenderer) {
    let drawing = DrawingMockRenderer()
    Renderer.bind(drawing)
    defer { Renderer.bind(previous) }
    largeTitleTick = 0
    Runtime.shared.installRootView { LargeTitleScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    expect(countTexts(drawing.lastTree!, "Sidebar") == 1, "the large title is in the first frame once (got \(countTexts(drawing.lastTree!, "Sidebar")))")
    for tick in 1...3 {
        largeTitleTick = tick
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
    }
    expect(findTextInTree(drawing.lastTree!, "tick 3"), "the frames were built")
    expect(countTexts(drawing.lastTree!, "Sidebar") == 1, "the large title is there once after three frames (got \(countTexts(drawing.lastTree!, "Sidebar")))")
}

/// A drawn compact split (a phone under the GPU renderer) shows its detail
/// column's back to the sidebar, however the detail's stack is made: the
/// Gallery's page is a view whose body is a NavigationStack(path:), under an
/// `.id`.
nonisolated(unsafe) var compactSplitCase = 0
struct CompactSplitPage: View {
    @State private var path: [Int] = []
    var body: some View {
        NavigationStack(path: $path) {
            Text("Page body").navigationTitle("Page")
        }
    }
}
struct CompactSplitScreen: View {
    @State private var column: NavigationSplitViewColumn = .detail
    var body: some View {
        NavigationSplitView(preferredCompactColumn: $column) {
            List { Text("Row") }.navigationTitle("Sidebar")
        } detail: {
            switch compactSplitCase {
            case 0: NavigationStack { Text("Page body").navigationTitle("Page") }
            case 1: CompactSplitPage()
            case 3:
                NavigationStack {
                    Text("Page body").navigationTitle("Page")
                        .sheet(isPresented: .constant(true)) {
                            NavigationStack { Text("Diagnostics").navigationTitle("Build failed") }
                        }
                }
            default: CompactSplitPage().id(1)
            }
        }
    }
}

func flatNavbarParam(_ node: IsoFlat_Node, _ key: String) -> String? {
    if node.view == "navbar" { for kv in node.params where kv.key == key { return kv.value } }
    for child in node.ch { if let found = flatNavbarParam(child, key) { return found } }
    return nil
}

@MainActor
func checkCompactSplitBack(_ previous: MockRenderer) {
    let drawing = DrawingMockRenderer()
    Renderer.bind(drawing)
    defer { Renderer.bind(previous) }
    for (index, label) in ["a NavigationStack", "a view whose body is a NavigationStack(path:)", "that view under an id"].enumerated() {
        compactSplitCase = index
        Runtime.shared.installRootView { CompactSplitScreen() }
        Runtime.shared.start(host: StubHost(), width: 390, height: 800)
        var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: drawing.lastTree!))
        let back = flatNavbarParam(getRoot(byteBuffer: &buffer) as IsoFlat_Node, "back")
        expect(back == "1", "a drawn compact split's detail that is \(label) goes back to the sidebar (its bar's back: \(back ?? "no bar"))")
    }
}

/// The compact detail goes back to the sidebar. Its sheet has no previous page.
@MainActor
func checkCompactSplitSheet(_ previous: MockRenderer) {
    let drawing = DrawingMockRenderer()
    Renderer.bind(drawing)
    let previousCase = compactSplitCase
    defer {
        compactSplitCase = previousCase
        Renderer.bind(previous)
    }
    compactSplitCase = 3
    Runtime.shared.installRootView { CompactSplitScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 800)
    let bars = HostFrame(drawing.lastTree!).hostViews("navbar")
    func back(_ title: String) -> String? {
        bars.first { flatParam($0, "title") == title }.flatMap { flatParam($0, "back") }
    }
    expect(back("Page") == "1", "the detail keeps its column Back action")
    expect(back("Build failed") == "0", "the sheet has its own navigation root")
}

/// Sub-pages of a chat (a fork, a side question): a split view's detail is
/// a NavigationStack bound to a path of routes, the chat at its root with
/// the destination for the routes' type. A button's action appends a
/// route, a link pushes one by value, and Back returns to the chat before
/// the sidebar, as SwiftUI's split view does wide and on a phone.
enum ChatRoute: Hashable { case fork(Int), question(Int) }

@Observable final class SplitPathModel {
    var column: NavigationSplitViewColumn = .detail
    var selection: String? = "Session"
}

/// The detail's path where the app holds it, for the checks to read and set.
nonisolated(unsafe) var splitPathRoutes: Binding<[ChatRoute]>?

struct SplitPathScreen: View {
    @Bindable var model: SplitPathModel
    var body: some View {
        NavigationSplitView(preferredCompactColumn: $model.column) {
            List(selection: $model.selection) {
                Text("Session").tag("Session")
            }
            .navigationTitle("Sessions")
        } detail: {
            SplitPathDetail()
        }
    }
}

struct SplitPathDetail: View {
    @State private var routes: [ChatRoute] = []
    var body: some View {
        splitPathRoutes = $routes
        return NavigationStack(path: $routes) {
            SplitPathChat(routes: $routes)
        }
    }
}

struct SplitPathChat: View {
    @Binding var routes: [ChatRoute]
    var body: some View {
        VStack {
            Text("Chat body")
            Button("Fork") { routes.append(.fork(1)) }
            NavigationLink("Ask", value: ChatRoute.question(1))
        }
        .navigationTitle("Chat")
        .navigationDestination(for: ChatRoute.self) { route in
            SplitPathSubpage(route: route, routes: $routes)
        }
    }
}

struct SplitPathSubpage: View {
    let route: ChatRoute
    @Binding var routes: [ChatRoute]
    @ViewBuilder var body: some View {
        switch route {
        case .fork(let number):
            VStack {
                Text("Fork \(number) body")
                Button("Fork again") { routes.append(.fork(number + 1)) }
            }
            .navigationTitle("Fork \(number)")
        case .question(let number):
            Text("Question \(number) body").navigationTitle("Question \(number)")
        }
    }
}

/// A phone's split under an app that writes its column and its selections.
@Observable final class CompactColumnModel {
    var column: NavigationSplitViewColumn = .sidebar
    var side: String?
    var middle: String?
    var keepsSide = false
    init(_ column: NavigationSplitViewColumn = .sidebar, side: String? = nil, middle: String? = nil, keepsSide: Bool = false) {
        self.column = column; self.side = side; self.middle = middle; self.keepsSide = keepsSide
    }
}

struct CompactColumnScreen: View {
    @Bindable var model: CompactColumnModel
    let three: Bool
    var constant = false
    private var column: Binding<NavigationSplitViewColumn> { constant ? .constant(.detail) : $model.column }
    private var sidebar: some View {
        List(selection: Binding(get: { model.side }, set: { if $0 != nil || !model.keepsSide { model.side = $0 } })) {
            Text("Side a").tag("a")
            Text("Side b").tag("b")
        }
    }
    @ViewBuilder var body: some View {
        if three {
            NavigationSplitView(preferredCompactColumn: column) { sidebar } content: {
                List(selection: $model.middle) { Text("Middle x").tag("x") }
            } detail: { Text("Main") }
        } else {
            NavigationSplitView(preferredCompactColumn: column) { sidebar } detail: { Text("Main") }
        }
    }
}

/// What a phone shows of a split view, step by step as SwiftUI does on iOS
/// 27.2: the furthest column the app's column or a selection asks for; Back
/// clears the selections from the column it goes to. Under hosts with their
/// own navigation, and drawn.
@MainActor
func checkCompactColumns(_ mock: MockRenderer) {
    typealias Step = (what: String, change: (CompactColumnModel) -> Void, shows: String, column: String, side: String?, middle: String?)
    let back = "the user goes back"
    let two: [Step] = [
        ("start", { _ in }, "sidebar", "sidebar", nil, nil),
        ("the app writes detail", { $0.column = .detail }, "detail", "detail", nil, nil),
        ("the app writes sidebar", { $0.column = .sidebar }, "sidebar", "sidebar", nil, nil),
        ("the app writes detail", { $0.column = .detail }, "detail", "detail", nil, nil),
        (back, { _ in }, "sidebar", "sidebar", nil, nil),
        ("the app selects a", { $0.side = "a" }, "detail", "sidebar", "a", nil),
        ("the app writes detail", { $0.column = .detail }, "detail", "detail", "a", nil),
        ("the app writes sidebar", { $0.column = .sidebar }, "detail", "sidebar", "a", nil),
        ("the app selects b", { $0.side = "b" }, "detail", "sidebar", "b", nil),
        ("the app selects nothing", { $0.side = nil }, "sidebar", "sidebar", nil, nil),
        ("the app writes detail", { $0.column = .detail }, "detail", "detail", nil, nil),
        ("the app selects b", { $0.side = "b" }, "detail", "detail", "b", nil),
        ("the app selects nothing", { $0.side = nil }, "detail", "detail", nil, nil),
        ("the app selects a and writes sidebar", { $0.side = "a"; $0.column = .sidebar }, "detail", "sidebar", "a", nil),
        (back, { _ in }, "sidebar", "sidebar", nil, nil),
        ("the app selects a and writes detail", { $0.side = "a"; $0.column = .detail }, "detail", "detail", "a", nil),
        (back, { _ in }, "sidebar", "sidebar", nil, nil),
    ]
    let three: [Step] = [
        ("start", { _ in }, "sidebar", "sidebar", nil, nil),
        ("the app selects a", { $0.side = "a" }, "content", "sidebar", "a", nil),
        ("the app selects x", { $0.middle = "x" }, "detail", "sidebar", "a", "x"),
        ("the app writes content", { $0.column = .content }, "detail", "content", "a", "x"),
        ("the app writes sidebar", { $0.column = .sidebar }, "detail", "sidebar", "a", "x"),
        ("the app writes detail", { $0.column = .detail }, "detail", "detail", "a", "x"),
        (back, { _ in }, "content", "content", "a", nil),
        (back, { _ in }, "sidebar", "sidebar", nil, nil),
        ("the app writes content", { $0.column = .content }, "content", "content", nil, nil),
        ("the app writes detail", { $0.column = .detail }, "detail", "detail", nil, nil),
        ("the app writes sidebar", { $0.column = .sidebar }, "sidebar", "sidebar", nil, nil),
        ("the app selects a and x", { $0.side = "a"; $0.middle = "x" }, "detail", "sidebar", "a", "x"),
        ("the app clears x", { $0.middle = nil }, "content", "sidebar", "a", nil),
        ("the app clears a", { $0.side = nil }, "sidebar", "sidebar", nil, nil),
        ("the app selects a", { $0.side = "a" }, "content", "sidebar", "a", nil),
        ("the app writes detail", { $0.column = .detail }, "detail", "detail", "a", nil),
        ("the app writes content", { $0.column = .content }, "content", "content", "a", nil),
        ("the app clears a", { $0.side = nil }, "content", "content", nil, nil),
    ]
    // How a split starts, and where one Back leaves it.
    let launches: [(name: String, three: Bool, constant: Bool, model: () -> CompactColumnModel, start: String, back: String, column: String, side: String?)] = [
        ("a row chosen at launch", false, false, { .init(side: "a") }, "detail", "sidebar", "sidebar", nil),
        ("three columns, a chosen at launch", true, false, { .init(side: "a") }, "content", "sidebar", "sidebar", nil),
        ("three columns, a and x chosen at launch", true, false, { .init(side: "a", middle: "x") }, "detail", "content", "sidebar", "a"),
        ("the detail at launch, nothing chosen", false, false, { .init(.detail) }, "detail", "sidebar", "sidebar", nil),
        ("the detail at launch, a chosen", false, false, { .init(.detail, side: "a") }, "detail", "sidebar", "sidebar", nil),
        ("an app that keeps its selection", false, false, { .init(side: "a", keepsSide: true) }, "detail", "sidebar", "sidebar", "a"),
        ("a constant column", false, true, { .init() }, "detail", "sidebar", "sidebar", nil),
        ("a constant column and a selection kept", false, true, { .init(side: "a", keepsSide: true) }, "detail", "sidebar", "sidebar", "a"),
        ("a constant column, asked again as the selection goes", false, true, { .init(side: "a") }, "detail", "detail", "sidebar", nil),
    ]
    let drawing = DrawingMockRenderer()
    defer { Renderer.bind(mock) }
    for drawn in [false, true] {
        Renderer.bind(drawn ? drawing : mock)
        func frame() -> HostFrame { HostFrame((drawn ? drawing.lastTree : mock.lastTree)!) }
        func shown() -> String {
            let now = frame()
            guard drawn else { return now.hostViews("navsplit").first.map { flatParam($0, "compact") ?? "sidebar" } ?? "no split" }
            return now.shows("Main") ? "detail" : now.shows("Middle x") ? "content" : "sidebar"
        }
        func start(_ model: CompactColumnModel, three: Bool, constant: Bool = false) {
            Runtime.shared.installRootView { CompactColumnScreen(model: model, three: three, constant: constant).id(ObjectIdentifier(model)) }
            Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        }
        func goBack(three: Bool) {
            let now = frame()
            if drawn { expect(now.send(now.hostViews("navbar").last?.edit, "back"), "drawn: the bar takes Back"); return }
            let to = shown() == "detail" && three ? "content" : "sidebar"
            expect(now.send(now.hostViews("navsplit").first?.edit, "compact:\(to):back"), "the split takes the host's Back")
        }
        for launch in launches {
            let model = launch.model(), label = "\(drawn ? "drawn" : "hosted"), \(launch.name)"
            start(model, three: launch.three, constant: launch.constant)
            expect(shown() == launch.start, "\(label): starts on \(shown()), not \(launch.start)")
            goBack(three: launch.three)
            Runtime.shared.renderFrame()
            expect(shown() == launch.back && columnName(model.column) == launch.column && model.side == launch.side,
                   "\(label): Back shows \(shown()), column \(columnName(model.column)), \(model.side ?? "nil"), not \(launch.back)")
        }
        for (name, steps) in [("two columns", two), ("three columns", three)] {
            let model = CompactColumnModel(), isThree = name == "three columns"
            start(model, three: isThree)
            for (index, step) in steps.enumerated() {
                let tick = frame().hostViews("navsplit").first.flatMap { flatParam($0, "compactTick") }
                let before = shown()
                if step.what == back { goBack(three: isThree) } else { step.change(model); Runtime.shared.renderFrame() }
                let found = "\(shown()), column \(columnName(model.column)), \(model.side ?? "nil") \(model.middle ?? "nil")"
                let wanted = "\(step.shows), column \(step.column), \(step.side ?? "nil") \(step.middle ?? "nil")"
                expect(found == wanted, "\(drawn ? "drawn" : "hosted"), \(name), step \(index + 1), \(step.what): shows \(found), not \(wanted)")
                if !drawn {
                    let now = frame().hostViews("navsplit").first.flatMap { flatParam($0, "compactTick") }
                    expect((now != tick) == (before != step.shows), "\(name), step \(index + 1): a host is asked to move only to another column")
                }
            }
        }
    }
}

/// A frame as a host sees it: the flat tree, and the handlers its taps and
/// edits go to.
@MainActor
final class HostFrame {
    let encoder = FlatTreeEncoder()
    let root: IsoFlat_Node

    init(_ tree: RenderNode) {
        var buffer = ByteBuffer(bytes: encoder.encode(root: tree))
        root = getRoot(byteBuffer: &buffer)
    }

    func shows(_ text: String) -> Bool { findText(root, text) }

    /// The host views of a kind, in the tree's order.
    func hostViews(_ kind: String) -> [IsoFlat_Node] { flatHostViews(root, kind) }

    /// The innermost tap target whose label holds the text.
    func tapTarget(_ label: String) -> String? {
        func walk(_ node: IsoFlat_Node) -> String? {
            for child in node.ch { if let found = walk(child) { return found } }
            if let tap = node.tap, findText(node, label) { return tap }
            return nil
        }
        return walk(root)
    }

    /// A host's event (a tap, a bar's "back"), then the frame it asks for.
    @discardableResult
    func send(_ id: String?, _ value: String = "") -> Bool {
        guard let id, encoder.handlers[id] != nil else { return false }
        Runtime.shared.installTreeHandlers(encoder.handlers)
        Runtime.shared.hostViewEvent(id: id, value: value)
        Runtime.shared.renderFrame()
        return true
    }

    @discardableResult
    func tap(_ label: String) -> Bool { send(tapTarget(label)) }
}

func flatHostViews(_ node: IsoFlat_Node, _ kind: String) -> [IsoFlat_Node] {
    var found: [IsoFlat_Node] = []
    func walk(_ node: IsoFlat_Node) {
        if node.kind == .hostview, node.view == kind { found.append(node) }
        for child in node.ch { walk(child) }
    }
    walk(node)
    return found
}

func flatParam(_ node: IsoFlat_Node, _ key: String) -> String? {
    for kv in node.params where kv.key == key { return kv.value }
    return nil
}

func columnName(_ column: NavigationSplitViewColumn) -> String {
    column == .sidebar ? "sidebar" : column == .content ? "content" : "detail"
}

/// The screens SplitPathScreen can show, by their texts.
let splitPathScreens = ["Session", "Chat body", "Fork 1 body", "Fork 2 body", "Question 1 body"]

/// What a host with navigation of its own is handed of the split: the
/// detail's navstack (its depth, title and the one screen it carries, the
/// top) and the sidebar's rows beside it; on a phone, the column the split
/// is asked to show.
@MainActor
func describeSemanticSplit(_ frame: HostFrame) -> String {
    guard let split = frame.hostViews("navsplit").first, split.ch.count == 2,
          let sidebar = flatHostViews(split.ch[0], "navstack").first,
          let detail = flatHostViews(split.ch[1], "navstack").first
    else { return "no split" }
    let shown = splitPathScreens.filter { findText(detail, $0) }.joined(separator: ", ")
    var text = "depth \(flatParam(detail, "depth") ?? "-") \(flatParam(detail, "title") ?? "-"): \(shown)"
    if findText(sidebar, "Session") { text += " | sidebar" }
    if Runtime.shared.compactWidth { text += " | compact \(flatParam(split, "compact") ?? "-")" }
    return text
}

/// What the drawn split shows: the detail's bar (its Back and title) over
/// its screen, and the sidebar when it is in the frame.
@MainActor
func describeDrawnSplit(_ frame: HostFrame) -> String {
    let bar = frame.hostViews("navbar").last
    let shown = splitPathScreens.filter { frame.shows($0) }.joined(separator: ", ")
    return "back \(bar.flatMap { flatParam($0, "back") } ?? "-") \(bar.flatMap { flatParam($0, "title") } ?? "-"): \(shown)"
}

/// The steps a host takes through SplitPathScreen, and what each shows.
enum SplitPathStep {
    /// Nothing: what the frame shows as it is.
    case look
    /// A tap on what the label names.
    case tap(String)
    /// The detail bar's Back.
    case back
    /// The system's Back (`handleBackButton`), and whether the runtime took it.
    case systemBack(Bool)
    /// The app taking the last route off its path.
    case removeLast
    /// The host's split moving its column ("compact:<column>[:back]").
    case split(String)
}

@MainActor
func runSplitPath(
    _ label: String, model: SplitPathModel, tree: () -> RenderNode, describe: (HostFrame) -> String,
    backID: (HostFrame) -> String?, _ steps: [(SplitPathStep, String, [ChatRoute], String)]
) {
    for (step, expected, routes, what) in steps {
        let frame = HostFrame(tree())
        switch step {
        case .look:
            break
        case .tap(let target):
            expect(frame.tap(target), "\(label): \(target) is a tap target")
        case .back:
            expect(frame.send(backID(frame), "back"), "\(label): the detail's bar has a Back")
        case .systemBack(let taken):
            let took = Runtime.shared.handleBackButton()
            Runtime.shared.renderFrame()
            expect(took == taken, "\(label): the system's Back is \(taken ? "taken" : "left to the host") (\(what))")
        case .removeLast:
            splitPathRoutes?.wrappedValue.removeLast()
            Runtime.shared.renderFrame()
        case .split(let value):
            expect(frame.send(frame.hostViews("navsplit").first?.edit, value), "\(label): the split takes the host's \(value)")
        }
        let got = describe(HostFrame(tree())) + " / \(columnName(model.column)) \(model.selection ?? "nil")"
        expect(got == expected, "\(label): \(what) (got \(got), wanted \(expected))")
        expect(splitPathRoutes?.wrappedValue == routes,
               "\(label): \(what): the path is \(routes) (\(splitPathRoutes?.wrappedValue.description ?? "none"))")
    }
}

/// Under a host with navigation of its own (Apple's tree renderer, React,
/// Compose): wide, the detail's navstack goes one level deeper for each
/// route and back one at a time, its sidebar beside it; on a phone its bar's
/// Back and the system's pop the route and leave the chat's Back to the
/// host's split, which goes to the sidebar.
@MainActor
func checkSplitDetailPath(_ mock: MockRenderer) {
    let wide = SplitPathModel()
    Runtime.shared.installRootView { SplitPathScreen(model: wide) }
    Runtime.shared.start(host: StubHost(), width: 1200, height: 800)
    let detailBack: (HostFrame) -> String? = { frame in
        guard let split = frame.hostViews("navsplit").first, split.ch.count == 2 else { return nil }
        return flatHostViews(split.ch[1], "navstack").first?.edit
    }
    runSplitPath("semantic, wide", model: wide, tree: { mock.lastTree! }, describe: describeSemanticSplit, backID: detailBack, [
        (.look, "depth 0 Chat: Chat body | sidebar / detail Session", [], "the chat shows beside the sidebar"),
        (.tap("Fork"), "depth 1 Fork 1: Fork 1 body | sidebar / detail Session", [.fork(1)],
         "a route appended by a button's action pushes in the detail, the sidebar beside it"),
        (.tap("Fork again"), "depth 2 Fork 2: Fork 2 body | sidebar / detail Session", [.fork(1), .fork(2)], "a second route pushes again"),
        (.back, "depth 1 Fork 1: Fork 1 body | sidebar / detail Session", [.fork(1)], "Back pops one level"),
        (.back, "depth 0 Chat: Chat body | sidebar / detail Session", [], "and the next to the chat"),
        (.tap("Ask"), "depth 1 Question 1: Question 1 body | sidebar / detail Session", [.question(1)],
         "a link with a value pushes the same way"),
        (.removeLast, "depth 0 Chat: Chat body | sidebar / detail Session", [], "the app taking the route off pops it"),
        (.tap("Fork"), "depth 1 Fork 1: Fork 1 body | sidebar / detail Session", [.fork(1)], "pushed again"),
        (.systemBack(true), "depth 0 Chat: Chat body | sidebar / detail Session", [], "the system's Back pops it too"),
    ])

    let phone = SplitPathModel()
    Runtime.shared.installRootView { SplitPathScreen(model: phone) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    runSplitPath("semantic, compact", model: phone, tree: { mock.lastTree! }, describe: describeSemanticSplit, backID: detailBack, [
        (.look, "depth 0 Chat: Chat body | sidebar | compact detail / detail Session", [], "the split is asked to show the detail"),
        (.tap("Fork"), "depth 1 Fork 1: Fork 1 body | sidebar | compact detail / detail Session", [.fork(1)],
         "a route appended by a button's action pushes"),
        (.back, "depth 0 Chat: Chat body | sidebar | compact detail / detail Session", [], "Back returns to the chat, not the sidebar"),
        (.systemBack(false), "depth 0 Chat: Chat body | sidebar | compact detail / detail Session", [],
         "the system's Back at the chat is the host's split's"),
        (.split("compact:sidebar:back"), "depth 0 Chat: Chat body | sidebar | compact sidebar / sidebar nil", [],
         "the split's Back goes to the sidebar and clears its selection"),
        (.tap("Session"), "depth 0 Chat: Chat body | sidebar | compact detail / sidebar Session", [], "a row opens the detail"),
        (.split("compact:detail"), "depth 0 Chat: Chat body | sidebar | compact detail / sidebar Session", [], "the host shows it"),
        (.tap("Fork"), "depth 1 Fork 1: Fork 1 body | sidebar | compact detail / sidebar Session", [.fork(1)], "pushed again"),
        (.systemBack(true), "depth 0 Chat: Chat body | sidebar | compact detail / sidebar Session", [],
         "the system's Back returns to the chat, as the bar's does"),
        (.systemBack(false), "depth 0 Chat: Chat body | sidebar | compact detail / sidebar Session", [],
         "and then is the split's, as the bar's is"),
    ])
}

/// Under the drawn renderer (the GPU renderer's path): wide, the detail's
/// bar gets a Back for each route and steps back one at a time beside the
/// sidebar; on a phone its Back returns to the chat and then to the
/// sidebar, and the system's Back goes the same way.
@MainActor
func checkDrawnSplitDetailPath(_ previous: MockRenderer) {
    let drawing = DrawingMockRenderer()
    Renderer.bind(drawing)
    defer { Renderer.bind(previous) }
    let barBack: (HostFrame) -> String? = { $0.hostViews("navbar").last?.edit }

    let wide = SplitPathModel()
    Runtime.shared.installRootView { SplitPathScreen(model: wide) }
    Runtime.shared.start(host: StubHost(), width: 1200, height: 800)
    runSplitPath("drawn, wide", model: wide, tree: { drawing.lastTree! }, describe: describeDrawnSplit, backID: barBack, [
        (.look, "back 0 Chat: Session, Chat body / detail Session", [], "the chat shows beside the sidebar"),
        (.tap("Fork"), "back 1 Fork 1: Session, Fork 1 body / detail Session", [.fork(1)],
         "a route appended by a button's action pushes in the detail, the sidebar beside it"),
        (.tap("Fork again"), "back 1 Fork 2: Session, Fork 2 body / detail Session", [.fork(1), .fork(2)], "a second route pushes again"),
        (.back, "back 1 Fork 1: Session, Fork 1 body / detail Session", [.fork(1)], "Back pops one level"),
        (.back, "back 0 Chat: Session, Chat body / detail Session", [], "and the next to the chat"),
        (.tap("Ask"), "back 1 Question 1: Session, Question 1 body / detail Session", [.question(1)],
         "a link with a value pushes the same way"),
        (.removeLast, "back 0 Chat: Session, Chat body / detail Session", [], "the app taking the route off pops it"),
        (.tap("Fork"), "back 1 Fork 1: Session, Fork 1 body / detail Session", [.fork(1)], "pushed again"),
        (.systemBack(true), "back 0 Chat: Session, Chat body / detail Session", [], "the system's Back pops it too"),
    ])

    let phone = SplitPathModel()
    Runtime.shared.installRootView { SplitPathScreen(model: phone) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    runSplitPath("drawn, compact", model: phone, tree: { drawing.lastTree! }, describe: describeDrawnSplit, backID: barBack, [
        (.look, "back 1 Chat: Chat body / detail Session", [], "the detail shows, its Back the sidebar's"),
        (.tap("Fork"), "back 1 Fork 1: Fork 1 body / detail Session", [.fork(1)], "a route appended by a button's action pushes"),
        (.back, "back 1 Chat: Chat body / detail Session", [], "Back returns to the chat, whose Back is the sidebar's"),
        (.back, "back - -: Session / sidebar nil", [], "the next Back goes to the sidebar and clears its selection"),
        (.tap("Session"), "back 1 Chat: Chat body / sidebar Session", [], "a row opens the detail again"),
        (.tap("Fork"), "back 1 Fork 1: Fork 1 body / sidebar Session", [.fork(1)], "pushed again"),
        (.systemBack(true), "back 1 Chat: Chat body / sidebar Session", [], "the system's Back returns to the chat, as the bar's does"),
        (.systemBack(true), "back - -: Session / sidebar nil", [], "and then goes to the sidebar, as the bar's does"),
    ])
}

/// A binding read stops reuse only between the state's owner and the
/// reader: the owner is reused while nothing of its changed, and a change
/// to the state reaches the reader.
nonisolated(unsafe) var bindingOwnerBuilds = 0
nonisolated(unsafe) var bindingOwnerText: Binding<String>?
nonisolated(unsafe) var scopedReaderBuilds = 0
nonisolated(unsafe) var bindingOwnerCount: Binding<Int>?
struct ScopedBindingReader: View {
    @Binding var text: String
    var body: some View {
        scopedReaderBuilds += 1
        return Text("text \(text)")
    }
}
struct BindingOwner: View {
    @State private var text = "a"
    @State private var count = 0
    var body: some View {
        bindingOwnerBuilds += 1
        bindingOwnerText = $text
        bindingOwnerCount = $count
        return VStack {
            Text("owner \(count)")
            ScopedBindingReader(text: $text)
        }
    }
}
struct BindingOwnerScreen: View {
    var body: some View {
        VStack {
            Text("tick \(replayTick)")
            BindingOwner()
        }
    }
}

@MainActor
func checkBindingReadScope(_ mock: MockRenderer) {
    bindingOwnerBuilds = 0
    replayTick = 0
    Runtime.shared.installRootView { BindingOwnerScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    let builds = bindingOwnerBuilds
    replayTick = 1
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    expect(bindingOwnerBuilds == builds, "the owner of the state its child reads is reused (built \(bindingOwnerBuilds - builds) more times)")
    bindingOwnerText?.wrappedValue = "b"
    Runtime.shared.renderFrame()
    expect(findTextInTree(mock.lastTree!, "text b"), "a change to the state reaches the reader")
    let readerBuilds = scopedReaderBuilds
    bindingOwnerCount?.wrappedValue = 1
    Runtime.shared.renderFrame()
    expect(findTextInTree(mock.lastTree!, "owner 1"), "the owner's other state changes")
    expect(scopedReaderBuilds == readerBuilds, "the reader is reused while the state it reads is unchanged (built \(scopedReaderBuilds - readerBuilds) more times)")
}

/// A list inside a view that is reused: the view is reused while nothing
/// changes, and a window the host reports still builds its rows (the list's
/// state marks it changed), the far ones over the next frames.
nonisolated(unsafe) var windowPaneBuilds = 0
struct WindowPane: View {
    var body: some View {
        windowPaneBuilds += 1
        return List {
            ForEach(0..<200) { index in
                ReuseRow(message: .init(id: "w\(index)", text: "Win \(index)"))
            }
        }
    }
}
struct WindowScreen: View {
    var body: some View {
        VStack {
            Text("tick \(replayTick)")
            WindowPane()
        }
    }
}

@MainActor
func checkListInReusedView(_ mock: MockRenderer) {
    windowPaneBuilds = 0
    replayTick = 0
    Runtime.shared.installRootView { WindowScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    let encoder = FlatTreeEncoder()
    var root: PatchNode?
    _ = applyPatch(encoder.encodePatch(root: mock.lastTree!), into: &root)
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    let tree = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    guard let window = findParam(tree, key: "window") else { expect(false, "the list names its window"); return }
    let builds = windowPaneBuilds
    replayTick = 1
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    expect(windowPaneBuilds == builds, "the view holding the list is reused (built \(windowPaneBuilds - builds) more times)")
    Runtime.shared.installTreeHandlers(encoder.handlers)
    Runtime.shared.hostViewEvent(id: window, value: "150,160")
    Runtime.shared.renderFrame()
    expect(findTextInTree(mock.lastTree!, "Win 155"), "a reported window builds its rows inside the reused view")
    for _ in 0..<12 { Runtime.shared.setNeedsRender(); Runtime.shared.renderFrame() }
    let next = mock.lastTree!
    _ = applyPatch(encoder.encodePatch(root: next), into: &root)
    expect(describeTree(root!) == fullDescribe(next), "list in a reused view: applied patch == full encode")
    expect(findTextInTree(next, "Win 80"), "the far rows of the window follow over the next frames")
    let settled = windowPaneBuilds
    replayTick = 2
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    expect(windowPaneBuilds == settled, "once the window is built, the view is reused again")
}

/// A view holding `@FocusState` is reused like any other, and the host
/// moving focus reaches it (the state underneath is marked changed).
nonisolated(unsafe) var focusPaneBuilds = 0
struct FocusPane: View {
    @FocusState private var focused: Bool
    @State private var text = ""
    var body: some View {
        focusPaneBuilds += 1
        return VStack {
            Text(focused ? "focus on" : "focus off")
            TextField("Message", text: $text).focused($focused)
        }
    }
}
struct FocusScreen: View {
    var body: some View {
        VStack {
            Text("tick \(replayTick)")
            FocusPane()
        }
    }
}

@MainActor
func checkFocusStateReuse(_ mock: MockRenderer) {
    focusPaneBuilds = 0
    replayTick = 0
    Runtime.shared.installRootView { FocusScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    let builds = focusPaneBuilds
    replayTick = 1
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    expect(focusPaneBuilds == builds, "the view holding @FocusState is reused (built \(focusPaneBuilds - builds) more times)")
    let encoder = FlatTreeEncoder()
    var buffer = ByteBuffer(bytes: encoder.encode(root: mock.lastTree!))
    let tree = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    guard let focusID = findParam(tree, key: "focusId") else { expect(false, "the field names its focus handler"); return }
    Runtime.shared.installTreeHandlers(encoder.handlers)
    Runtime.shared.hostViewEvent(id: focusID, value: "1")
    Runtime.shared.renderFrame()
    expect(findTextInTree(mock.lastTree!, "focus on"), "the host focusing the field reaches the view")
}

/// `scrollTo` a row the list has not built, inside a view that is reused:
/// the list builds it (the request marks the list changed).
nonisolated(unsafe) var scrollPaneProxy: ScrollViewProxy?
struct ScrollTargetPane: View {
    var body: some View {
        ScrollViewReader { proxy in
            let _ = (scrollPaneProxy = proxy)
            List {
                ForEach(0..<200) { index in
                    ReuseRow(message: .init(id: "s\(index)", text: "Target \(index)"))
                }
            }
        }
    }
}
struct ScrollTargetScreen: View {
    var body: some View {
        VStack {
            Text("tick \(replayTick)")
            ScrollTargetPane()
        }
    }
}

@MainActor
func checkScrollToUnbuiltRow(_ mock: MockRenderer) {
    scrollPaneProxy = nil
    replayTick = 0
    Runtime.shared.installRootView { ScrollTargetScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    replayTick = 1
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    expect(!findTextInTree(mock.lastTree!, "Target 100"), "the middle row is not built at first")
    guard let proxy = scrollPaneProxy else { expect(false, "the reader hands out its proxy"); return }
    proxy.scrollTo(100)
    Runtime.shared.renderFrame()
    expect(findTextInTree(mock.lastTree!, "Target 100"), "scrolling to it builds the row, in a reused view")
}

/// A view in a scheme of its own: hosts that resolve the system's colours by
/// name are told it, on the node around everything the view draws.
struct SchemeBadgeScreen: View {
    struct Badge: View {
        @Environment(\.colorScheme) private var colorScheme
        var body: some View {
            Text("Badge").padding(10)
                .background(colorScheme == .dark ? Color.black : Color.white)
                .cornerRadius(8)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.4)))
        }
    }
    var body: some View {
        VStack {
            Badge().environment(\.colorScheme, .dark)
            Badge().environment(\.colorScheme, .light)
        }
    }
}

@MainActor
func checkSchemeOfOverlay(_ mock: MockRenderer) {
    Runtime.shared.installRootView { SchemeBadgeScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 480)
    let badges = HostFrame(mock.lastTree!).root.ch
    expect(badges.count == 2 && flatParam(badges[0], "scheme") == "dark" && flatParam(badges[1], "scheme") == nil,
           "in a stack too, a view's own scheme is on its node, and only where it differs (\(badges.map { flatParam($0, "scheme") }))")
    expect(badges.first.map { !flatNodes($0, where: { flatParam($0, "strokeName") == "secondary@0.40" }).isEmpty } == true,
           "its border is inside it, by name")
}

/// `scrollTo` a view deep in a list's row (a disclosure group's stack of
/// files): the list holding it is handed the request, and no other list is.
struct ScrollIntoRowScreen: View {
    var body: some View {
        ScrollViewReader { proxy in
            let _ = (scrollPaneProxy = proxy)
            HStack {
                List {
                    DisclosureGroup("Files", isExpanded: .constant(true)) {
                        VStack(alignment: .leading) {
                            ForEach(0..<120, id: \.self) { index in Text("File \(index)").id("file-\(index)") }
                        }
                    }
                }
                List { Text("Elsewhere") }
            }
        }
    }
}

@MainActor
func checkScrollIntoRow(_ mock: MockRenderer) {
    scrollPaneProxy = nil
    Runtime.shared.installRootView { ScrollIntoRowScreen() }
    Runtime.shared.start(host: StubHost(), width: 640, height: 480)
    func requests() -> [String?] {
        var found: [String?] = []
        func walk(_ node: IsoFlat_Node) {
            if node.kind == .scroll { found.append(flatParam(node, "scrollTo")) }
            for child in node.ch { walk(child) }
        }
        walk(HostFrame(mock.lastTree!).root)
        return found
    }
    for (turn, file) in [119, 3].enumerated() {
        scrollPaneProxy?.scrollTo("file-\(file)", anchor: .center)
        Runtime.shared.renderFrame()
        let got = requests()
        expect(got.count == 2 && got[0]?.hasPrefix("file-\(file)|") == true && got[0]?.hasSuffix("|center") == true && got[1] == nil,
               "request \(turn + 1), to a view deep in a row, goes to its list alone (\(got))")
    }
    scrollPaneProxy?.scrollTo("no such file")
    Runtime.shared.renderFrame()
    expect(requests().allSatisfy { $0 == nil }, "a target nowhere goes to no list")
}

/// A navigation stack inside a view that is reused: a push marks the
/// stack changed, so the pushed screen is built.
nonisolated(unsafe) var stackPaneBuilds = 0
struct StackPane: View {
    var body: some View {
        stackPaneBuilds += 1
        return NavigationStack {
            NavigationLink(destination: Text("Pushed screen")) { Text("Open") }
                .navigationTitle("Stack")
        }
    }
}
struct StackScreen: View {
    var body: some View {
        VStack {
            Text("tick \(replayTick)")
            StackPane()
        }
    }
}

@MainActor
func checkPushInReusedStack(_ mock: MockRenderer) {
    stackPaneBuilds = 0
    replayTick = 0
    Runtime.shared.installRootView { StackScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    let builds = stackPaneBuilds
    replayTick = 1
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    expect(stackPaneBuilds == builds, "the view holding the stack is reused (built \(stackPaneBuilds - builds) more times)")
    let encoder = FlatTreeEncoder()
    _ = encoder.encode(root: mock.lastTree!)
    let taps = encoder.handlers.keys.filter { $0.hasSuffix(".tap") }
    guard let tap = taps.first else { expect(false, "the link is a tap target"); return }
    Runtime.shared.installTreeHandlers(encoder.handlers)
    Runtime.shared.hostViewEvent(id: tap, value: "")
    Runtime.shared.renderFrame()
    expect(findTextInTree(mock.lastTree!, "Pushed screen"), "the push reaches the reused stack")
}

/// A value mid-animation moves each frame while the views beside it are
/// reused.
nonisolated(unsafe) var fadeShown: Binding<Bool>?
nonisolated(unsafe) var fadeSiblingBuilds = 0
struct FadePane: View {
    @State private var shown = false
    var body: some View {
        fadeShown = $shown
        return Text("Fading").opacity(shown ? 1 : 0)
    }
}
struct FadeSibling: View {
    var body: some View {
        fadeSiblingBuilds += 1
        return Text("Sibling")
    }
}
struct FadeScreen: View {
    var body: some View {
        VStack {
            FadePane()
            FadeSibling()
        }
    }
}

@MainActor
func checkAnimationInReusedTree(_ mock: MockRenderer) {
    fadeSiblingBuilds = 0
    stubHostNow = 0
    Runtime.shared.installRootView { FadeScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    // A text's opacity is its colour's alpha and the opacities of the nodes
    // around it (`.opacity` is its node's), relative to an unfaded one's.
    func alpha(of text: String) -> Double? {
        var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
        func find(_ n: IsoFlat_Node, _ above: Double = 1) -> Double?? {
            let faded = above * (n.v == text ? 1 : (n.opacity ?? 1))
            if n.v == text { return .some((n.color.map { Double($0.a) } ?? n.opacity ?? 1) * faded) }
            for i in 0..<n.ch.count { if let found = find(n.ch[i], faded) { return found } }
            return nil
        }
        return find(getRoot(byteBuffer: &buffer) as IsoFlat_Node) ?? nil
    }
    func opacity() -> Double? {
        guard let faded = alpha(of: "Fading"), let full = alpha(of: "Sibling"), full > 0 else { return nil }
        return faded / full
    }
    expect((opacity() ?? 1) == 0, "it starts hidden (opacity \(String(describing: opacity())))")
    let builds = fadeSiblingBuilds
    withAnimation(.linear(duration: 1)) { fadeShown?.wrappedValue = true }
    Runtime.shared.renderFrame()
    stubHostNow = 0.5
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    let middle = opacity() ?? 1
    expect(middle > 0.3 && middle < 0.7, "half way through, the value is half way (\(middle))")
    stubHostNow = 1.2
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    expect(abs((opacity() ?? 0) - 1) < 0.001, "it ends at its target (\(String(describing: opacity())))")
    expect(fadeSiblingBuilds == builds, "the view beside it is reused throughout (built \(fadeSiblingBuilds - builds) more times)")
    stubHostNow = 0
}

/// The encoder keeps a reused subtree holding a text field and a list as
/// it was while their live values hold, and flattens it again when one
/// changes (the text, the focus, a scroll request): every frame's patch
/// applied is the full encoding.
nonisolated(unsafe) var liveFieldText: Binding<String>?
nonisolated(unsafe) var liveFieldFocus: FocusState<Bool>.Binding?
nonisolated(unsafe) var liveListProxy: ScrollViewProxy?
struct LiveFieldPane: View {
    @State private var text = "draft"
    var body: some View {
        liveFieldText = $text
        return VStack {
            ScrollViewReader { proxy in
                let _ = (liveListProxy = proxy)
                List {
                    ForEach(0..<40) { index in
                        ReuseRow(message: .init(id: "lf\(index)", text: "Live \(index)"))
                    }
                }
            }
            LiveField(text: $text)
        }
    }
}
/// The field in a view of its own, given the binding: reused when the text
/// changes (it does not read it while building), so only the encoder sees.
nonisolated(unsafe) var liveFieldBuilds = 0
struct LiveField: View {
    @Binding var text: String
    @FocusState private var focused: Bool
    var body: some View {
        liveFieldBuilds += 1
        liveFieldFocus = $focused
        return TextField("Message", text: $text).focused($focused)
    }
}
struct LiveFieldScreen: View {
    var body: some View {
        VStack {
            Text("tick \(replayTick)")
            LiveFieldPane()
        }
    }
}

@MainActor
func checkEncoderLiveValues(_ mock: MockRenderer) {
    replayTick = 0
    Runtime.shared.installRootView { LiveFieldScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    let encoder = FlatTreeEncoder()
    var root: PatchNode?
    _ = applyPatch(encoder.encodePatch(root: mock.lastTree!), into: &root)
    func frame(_ label: String, _ change: () -> Void) {
        change()
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        let tree = mock.lastTree!
        _ = applyPatch(encoder.encodePatch(root: tree), into: &root)
        expect(describeTree(root!) == fullDescribe(tree), "\(label): applied patch == full encode")
    }
    frame("nothing of it changes") { replayTick = 1 }
    let fieldBuilds = liveFieldBuilds
    frame("the text changes") { liveFieldText?.wrappedValue = "changed" }
    expect(liveFieldBuilds == fieldBuilds, "the field's view is reused across the change (built \(liveFieldBuilds - fieldBuilds) more times)")
    expect(describeTree(root!).contains("changed"), "the field shows its new text")
    frame("the focus changes") { liveFieldFocus?.wrappedValue = true }
    frame("a scroll request") { liveListProxy?.scrollTo(30) }
    frame("nothing changes again") { replayTick = 2 }
}

/// A scroll view capped by `.frame(maxHeight:)` is greedy up to the cap
/// only: the stacks above it are not greedy for it (Visor's composer, its
/// suggestions list so capped, filled the screen when the list came in).
struct CappedScrollScreen: View {
    var body: some View {
        VStack {
            Text("Transcript")
            VStack {
                ScrollView { Text("/compact") }.frame(maxHeight: 92)
                TextField("Message", text: .constant("/c"))
            }
        }
    }
}

@MainActor
func checkCappedScrollGreediness(_ mock: MockRenderer) {
    Runtime.shared.installRootView { CappedScrollScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let tree = lastFlatTree(mock)
    func holds(_ node: IsoFlat_Node, _ kind: IsoFlat_Kind) -> Bool {
        !flatNodes(node) { $0.kind == kind }.isEmpty
    }
    let stacks = flatNodes(tree) { $0.kind == .stack && holds($0, .scroll) && holds($0, .textfield) }
    expect(!stacks.isEmpty, "the composer's stacks are in the tree")
    expect(stacks.allSatisfy { !$0.growH }, "no stack above the capped scroll view grows in height (\(stacks.filter(\.growH).count) of \(stacks.count) do)")
    expect(flatNodes(tree) { $0.kind == .scroll }.first?.growH == true, "the scroll view still fills its cap")
}

/// `.scrollDisabled(true)` reaches the scroll it is around (a List here,
/// as AgentUI's held empty state is) and not a sibling's; the environment
/// reads it as SwiftUI's `\.isScrollEnabled`.
nonisolated(unsafe) var readScrollEnabled: [Bool] = []
struct ScrollEnabledProbe: View {
    @Environment(\.isScrollEnabled) private var enabled
    var body: some View {
        readScrollEnabled.append(enabled)
        return Text(enabled ? "scrolls" : "still")
    }
}
struct ScrollDisabledScreen: View {
    var body: some View {
        VStack {
            List { ScrollEnabledProbe() }.scrollDisabled(true)
            ScrollView { ScrollEnabledProbe() }
        }
    }
}

@MainActor
func checkScrollDisabled(_ mock: MockRenderer) {
    readScrollEnabled = []
    Runtime.shared.installRootView { ScrollDisabledScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    var disabled: [Bool] = []
    func collect(_ n: IsoFlat_Node) {
        if n.kind == .scroll { disabled.append(n.params.contains { $0.key == "scrollDisabled" && $0.value == "1" }) }
        for i in 0..<n.ch.count { collect(n.ch[i]) }
    }
    collect(getRoot(byteBuffer: &buffer) as IsoFlat_Node)
    expect(disabled == [true, false], "the disabled List's scroll carries scrollDisabled, the other scroll not (got \(disabled))")
    expect(readScrollEnabled.prefix(2) == [false, true], "\\.isScrollEnabled reads false inside, true outside (got \(readScrollEnabled))")
}

/// The chrome a native host draws itself, carried as what it is: a list
/// section header's `.textCase(nil)`, a tinted swipe button (the tint is
/// an environment modifier around the button), the bottom bar's items, and
/// a split view's style and column bounds.
struct NativeChromeScreen: View {
    @State private var search = ""
    var body: some View {
        NavigationSplitView {
            List {
                Section {
                    Text("Row").swipeActions {
                        Button("Archive") {}.tint(.orange)
                    }
                } header: {
                    Text("Head").textCase(nil)
                }
            }
            .searchable(text: $search, prompt: "Find")
            .toolbar {
                DefaultToolbarItem(kind: .search, placement: .bottomBar)
                ToolbarSpacer(.fixed, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    Button("New", systemImage: "square.and.pencil") {}
                }
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 440)
        } detail: {
            Text("Detail")
        }
        .navigationSplitViewStyle(.balanced)
    }
}

@MainActor
func checkNativeChrome(_ mock: MockRenderer) {
    Runtime.shared.installRootView { NativeChromeScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    let root = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    var cases: [String] = []
    var swipe: String?
    var bar: String?
    var split: [String: String] = [:]
    func collect(_ n: IsoFlat_Node) {
        if n.kind == .text, n.v == "Head" { cases.append(n.params.first { $0.key == "textCase" }?.value ?? "") }
        if let value = n.params.first(where: { $0.key == "swipeTrailing" })?.value { swipe = value }
        if let value = n.params.first(where: { $0.key == "bottomBar" })?.value { bar = value }
        if n.kind == .hostview, n.view == "navsplit" { for kv in n.params { split[kv.key] = kv.value } }
        for i in 0..<n.ch.count { collect(n.ch[i]) }
    }
    collect(root)
    expect(cases == ["none"], "a header's .textCase(nil) rides its text (got \(cases))")
    let fields = swipe?.split(separator: "\u{1E}", omittingEmptySubsequences: false).map(String.init) ?? []
    expect(fields.count == 5 && fields[1] == "Archive" && fields[4].hasPrefix("#"),
           "a tinted swipe button is collected through .tint, with its colour (got \(fields))")
    expect(bar == "search\nfixed\nbutton", "the bottom bar names its items (got \(bar ?? "nil"))")
    expect(split["style"] == "balanced" && split["sidebarWidth"] == "300" && split["sidebarWidthMin"] == "240"
           && split["sidebarWidthMax"] == "440", "the split carries its style and the sidebar's bounds (got \(split))")
}

/// The same buttons in a context menu, in swipe actions and in a menu, each
/// with something else around it.
nonisolated(unsafe) var modifiedButtonTaps: [String] = []

struct ModifiedButtonsScreen: View {
    struct Quiet: ViewModifier {
        func body(content: Content) -> some View { content.tint(.orange).accessibilityHint("Quiet") }
    }
    struct OwnButton: View {
        @Environment(\.isEnabled) private var isEnabled
        var body: some View { Button(isEnabled ? "Own" : "Off") { modifiedButtonTaps.append("own") } }
    }
    @ViewBuilder var buttons: some View {
        Button(role: .destructive) { modifiedButtonTaps.append("delete") } label: { Label("Delete", systemImage: "trash") }
            .accessibilityLabel("Delete Counter")
        Button("Quiet") { modifiedButtonTaps.append("quiet") }.modifier(Quiet())
        Button("Padded") { modifiedButtonTaps.append("padded") }.padding(4).accessibilityIdentifier("padded")
            .tag(1).animation(.default, value: 1).onChange(of: 1) {}.task {}.rotationEffect(.degrees(0)).onLongPressGesture {}
        AnyView(Button("Wrapped") { modifiedButtonTaps.append("wrapped") })
        Section { OwnButton() }
        Button("Hidden") { modifiedButtonTaps.append("hidden") }.hidden()
        Button("Clear") { modifiedButtonTaps.append("clear") }.opacity(0)
        OwnButton().disabled(true)
    }
    var body: some View {
        VStack {
            List { Text("Row").contextMenu { buttons } }
            List { Text("Row").swipeActions { buttons } }
            Menu("More") { buttons }
        }
    }
}

@MainActor
func checkModifiedButtonsInMenus(_ mock: MockRenderer) {
    Runtime.shared.installRootView { ModifiedButtonsScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let encoder = FlatTreeEncoder()
    var buffer = ByteBuffer(bytes: encoder.encode(root: mock.lastTree!))
    let root = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    // As SwiftUI on iOS 27.2: a hidden button is left out, a transparent one isn't.
    let titles = ["Delete", "Quiet", "Padded", "Wrapped", "Own", "Clear", "Off"]
    func check(_ place: String, _ found: [String], first: Int, id: String?) {
        expect(found == titles, "\(place): every button is there, whatever is around it (got \(found))")
        modifiedButtonTaps = []
        for index in titles.indices { encoder.handlers[id ?? ""]?("\(index + first)") }
        expect(modifiedButtonTaps == ["delete", "quiet", "padded", "wrapped", "own", "clear"],
               "\(place): each does its own, a disabled one nothing (got \(modifiedButtonTaps))")
    }
    for (place, key, list) in [("context menu", "ctxmenu", "ctxitems"), ("swipe actions", "swipe", "swipeTrailing")] {
        // Per item: its index, title, symbol, "d" for destructive, tint, "1" when disabled.
        let items = (findParam(root, key: list) ?? "").split(separator: "\u{1F}")
            .map { $0.split(separator: "\u{1E}", omittingEmptySubsequences: false).map(String.init) }
        check(place, items.map { $0[1] }, first: 0, id: findParam(root, key: key))
        guard items.count == titles.count else { continue }
        expect(items[0][2] == "trash" && items.map { $0[3] } == ["d", "", "", "", "", "", ""],
               "\(place): the symbol and the role of a button with an accessibility label (got \(items))")
        expect(items[1][4].hasPrefix("#") && items[2][4].isEmpty, "\(place): the tint an app's own modifier sets, on its button alone (got \(items))")
        expect(items.map { $0.count > 5 ? $0[5] : "" } == ["", "", "", "", "", "", "1"], "\(place): the disabled one says so (got \(items))")
    }
    var menu: IsoFlat_Node?
    func findMenu(_ node: IsoFlat_Node) {
        if node.kind == .hostview, node.view == "menu" { menu = node }
        for i in 0..<node.ch.count { findMenu(node.ch[i]) }
    }
    findMenu(root)
    // The first option is the menu's own label.
    check("menu", (0..<(menu?.options.count ?? 0)).dropFirst().map { menu!.options[$0] ?? "" }, first: 1, id: menu?.edit)
    expect(menu?.params.first { $0.key == "roles" }?.value?.hasPrefix("destructive\n") == true, "menu: the role")
    expect(menu?.params.first { $0.key == "disabledItems" }?.value == "\n\n\n\n\n\n1", "menu: the disabled one")
}

/// Everything a menu can hold besides buttons, in a menu and in a context
/// menu.
struct MenuPartsScreen: View {
    @State private var on = true
    @State private var off = false
    @State private var pick = 2
    @ViewBuilder var parts: some View {
        Button("First") {}
        Section("Titled") { Button("In titled") {}; Button("Second in titled") {} }
        Section { Button("In plain") {} } header: { Label("Head label", systemImage: "leaf") } footer: { Text("Foot") }
        Section("Empty") { if off { Button("Never") {} } }
        Divider()
        Divider()
        Toggle("On", isOn: $on)
        Toggle(isOn: $off) { Label("Off", systemImage: "leaf") }
        Picker("Pick", selection: $pick) { Text("One").tag(1); Label("Two", systemImage: "leaf").tag(2) }
        more
    }
    @ViewBuilder var more: some View {
        Picker("Pick menu", selection: $pick) { Text("One").tag(1); Text("Two").tag(2) }.pickerStyle(.menu).disabled(true)
        Menu("Inner") { Button("x") {}; Divider(); Menu { Button("y") {} } label: { Label("Deeper", systemImage: "leaf") } }
        Text("Just text")
        Label("Just label", systemImage: "leaf")
        Button {} label: { Text("Two lines"); Text("The second") }
        Divider()
    }
    var body: some View {
        VStack {
            Text("Row").contextMenu { parts }
            Menu("More") { parts }.tint(.purple)
            Menu("Plain") { Button("Only") {} }
            Text("On \(on ? 1 : 0) off \(off ? 1 : 0) pick \(pick)")
        }
    }
}

@MainActor
func checkMenuParts(_ mock: MockRenderer) {
    // What SwiftUI's own menu has (its UIMenu on iOS 27.2) for this: a "-" is
    // a line, "[ ]" and "[x]" can have a checkmark, "(dead)" does nothing.
    let expected = """
        First
        -
        # Titled
        In titled
        Second in titled
        -
        # Head label
        In plain
        -
        [x] On
        [ ] Off <leaf>
        -
        [ ] One
        [x] Two <leaf>
        -
        > Pick menu
          [ ] One (dead)
          [x] Two (dead)
        > Inner
          x
          -
          > Deeper <leaf>
            y
        Just text (dead)
        Just label <leaf> (dead)
        Two lines / The second
        """
    func drawn(_ layout: String?, _ items: [(title: String, symbol: String, dead: Bool, subtitle: String)]) -> String {
        var out: [String] = [], depth = 0
        for part in (layout ?? "").split(separator: "\u{1F}", omittingEmptySubsequences: false) {
            let fields = part.split(separator: "\u{1E}", omittingEmptySubsequences: false).map(String.init)
            var line = ""
            switch fields[0] {
            case "i":
                guard let index = Int(fields[1]), items.indices.contains(index) else { line = "?"; break }
                let item = items[index]
                line = (fields.count > 2 ? fields[2] == "1" ? "[x] " : "[ ] " : "") + item.title
                    + (item.subtitle.isEmpty ? "" : " / " + item.subtitle) + (item.symbol.isEmpty ? "" : " <\(item.symbol)>") + (item.dead ? " (dead)" : "")
            case "l": line = "-"
            case "h": line = "# " + fields[1]
            case "m": line = "> " + fields[1] + (fields[2].isEmpty ? "" : " <\(fields[2])>")
            default: depth -= 1; continue
            }
            out.append(String(repeating: "  ", count: depth) + line)
            if fields[0] == "m" { depth += 1 }
        }
        return out.joined(separator: "\n")
    }
    Runtime.shared.installRootView { MenuPartsScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let encoder = FlatTreeEncoder()
    var buffer = ByteBuffer(bytes: encoder.encode(root: mock.lastTree!))
    let root = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    let inContext = (findParam(root, key: "ctxitems") ?? "").split(separator: "\u{1F}").map { item in
        let f = item.split(separator: "\u{1E}", omittingEmptySubsequences: false).map(String.init)
        return (title: f[1], symbol: f[2], dead: f.count > 5 && f[5] == "1", subtitle: f.count > 6 ? f[6] : "")
    }
    expect(drawn(findParam(root, key: "ctxlayout"), inContext) == expected,
           "a context menu's parts are SwiftUI's (got \(drawn(findParam(root, key: "ctxlayout"), inContext)))")
    var menus: [IsoFlat_Node] = []
    func findMenus(_ node: IsoFlat_Node) {
        if node.kind == .hostview, node.view == "menu" { menus.append(node) }
        for i in 0..<node.ch.count { findMenus(node.ch[i]) }
    }
    findMenus(root)
    guard menus.count == 2 else { return expect(false, "both menus are there (got \(menus.count))") }
    func list(_ key: String) -> [String] {
        (menus[0].params.first { $0.key == key }?.value ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
    let titles = (0..<menus[0].options.count).dropFirst().map { menus[0].options[$0] ?? "" }
    let symbols = list("symbols"), dead = list("disabledItems"), subtitles = list("subtitles")
    guard symbols.count == titles.count, dead.count == titles.count, subtitles.count == titles.count else {
        return expect(false, "the menu's lists are as long as its items")
    }
    let inMenu = titles.indices.map { (title: titles[$0], symbol: symbols[$0], dead: dead[$0] == "1", subtitle: subtitles[$0]) }
    let layout = menus[0].params.first { $0.key == "layout" }?.value
    expect(drawn(layout, inMenu) == expected, "a menu's parts are SwiftUI's (got \(drawn(layout, inMenu)))")
    expect(list("tints").count == titles.count && list("tints")[0].hasPrefix("#"), "the menu's tint is its symbols'")
    expect(!menus[1].params.contains { $0.key == "layout" }, "buttons alone need no layout")
    // A toggle turns, a picker's choice is taken, from the menu and from the
    // context menu.
    encoder.handlers[menus[0].edit ?? ""]?("\(titles.firstIndex(of: "Off")! + 1)")
    encoder.handlers[menus[0].edit ?? ""]?("\(titles.firstIndex(of: "One")! + 1)")
    encoder.handlers[findParam(root, key: "ctxmenu") ?? ""]?("\(titles.firstIndex(of: "On")!)")
    Runtime.shared.renderFrame()
    var after = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    var words: [String] = []
    func collect(_ n: IsoFlat_Node) {
        if n.kind == .text, let v = n.v { words.append(v) }
        for i in 0..<n.ch.count { collect(n.ch[i]) }
    }
    collect(getRoot(byteBuffer: &after) as IsoFlat_Node)
    expect(words.contains("On 0 off 1 pick 1"), "a toggle and a picker's choice act (got \(words))")
}

/// A string literal given to Text is a LocalizedStringKey: its markdown
/// styles the text and its links (bracketed and bare) are links; a String
/// variable stays as it is, and so does what is interpolated.
struct MarkdownLiteralScreen: View {
    let plain = "**not bold**"
    let name = "a_b*c"
    var body: some View {
        VStack {
            Text("See **this** and [notes](https://example.com/n) or http://192.168.1.20:7433, `code`.")
            Text(plain)
            Text("Hi \(name)!")
        }
    }
}

@MainActor
func checkMarkdownLiteral(_ mock: MockRenderer) {
    Runtime.shared.installRootView { MarkdownLiteralScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    var texts: [(String, String?, String?)] = []
    func collect(_ n: IsoFlat_Node) {
        if n.kind == .text { texts.append((n.v ?? "", n.params.first { $0.key == "runs" }?.value, n.params.first { $0.key == "runLinks" }?.value)) }
        for i in 0..<n.ch.count { collect(n.ch[i]) }
    }
    collect(getRoot(byteBuffer: &buffer) as IsoFlat_Node)
    let first = texts.first { $0.0.hasPrefix("See") }
    expect(first?.0 == "See this and notes or http://192.168.1.20:7433, code.", "the literal's markup is gone from its words (got \(first?.0 ?? "nil"))")
    expect(first?.1?.contains(":b") == true && first?.1?.contains(":m") == true && first?.1?.contains("l") == true,
           "its runs are bold, monospaced and links (got \(first?.1 ?? "nil"))")
    expect(first?.2 == "https://example.com/n\u{1F}http://192.168.1.20:7433", "its links carry their URLs (got \(first?.2 ?? "nil"))")
    expect(texts.contains { $0.0 == "**not bold**" && $0.1 == nil }, "a String variable is not markdown")
    expect(texts.contains { $0.0 == "Hi a_b*c!" && $0.1 == nil }, "an interpolated value is taken as it is")
}

/// An `@Observable` model (the Observation module), as SwiftUI takes it:
/// held by a view, put in the environment, bound with `@Bindable`.
@available(macOS 14.0, iOS 17.0, *)
@Observable final class CounterModel {
    var count = 0
    var title = "Counter"
    var unread = 0
}

@available(macOS 14.0, iOS 17.0, *)
struct ObservationScreen: View {
    let model: CounterModel
    var body: some View {
        VStack {
            CountLabel(model: model)
            TitleLabel()
            Text("\(Text("Joined").bold()) \(model.title)!")
        }
        .environment(model)
    }
}

@available(macOS 14.0, iOS 17.0, *)
struct CountLabel: View {
    let model: CounterModel
    var body: some View { Text("Count \(model.count)") }
}

@available(macOS 14.0, iOS 17.0, *)
struct TitleLabel: View {
    @Environment(CounterModel.self) private var model
    var body: some View { Text(model.title) }
}

/// A view re-evaluates when a property its body read changes, and only
/// then: a view that read another is reused, and a property no body read
/// asks for no frame. `@Environment(Model.self)` finds the model
/// `.environment(_:)` put there; `@Bindable` binds to its properties; a Text
/// interpolated into a literal keeps its styles.
@MainActor
func checkObservation(_ mock: MockRenderer) {
    guard #available(macOS 14.0, iOS 17.0, *) else { return }
    let model = CounterModel()
    Runtime.shared.installRootView { ObservationScreen(model: model) }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    expect(findTextInTree(mock.lastTree!, "Count 0"), "a model's property shows")
    expect(findTextInTree(mock.lastTree!, "Counter"), "@Environment(Model.self) reads the model .environment(_:) put there")
    expect(!Runtime.shared.wantsFrame, "nothing is pending after the first frame")

    model.unread = 1
    expect(!Runtime.shared.wantsFrame, "a property no body read asks for no frame")

    model.count = 3
    expect(Runtime.shared.wantsFrame, "a property a body read asks for a frame")
    var before = Runtime.shared.reusedSubtrees
    Runtime.shared.renderFrame()
    expect(findTextInTree(mock.lastTree!, "Count 3"), "the view that read it shows the new value")
    expect(Runtime.shared.reusedSubtrees - before >= 1, "the view that read another property is reused")

    model.title = "Renamed"
    before = Runtime.shared.reusedSubtrees
    Runtime.shared.renderFrame()
    expect(findTextInTree(mock.lastTree!, "Renamed"), "the environment's reader shows the new value")

    let title = Bindable(model).title
    title.wrappedValue = "Bound"
    expect(model.title == "Bound", "a @Bindable binding writes the model")
    Runtime.shared.renderFrame()
    expect(findTextInTree(mock.lastTree!, "Bound"), "and the views that read it follow")

    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    var joined: (String, String?)?
    func collect(_ n: IsoFlat_Node) {
        if n.kind == .text, (n.v ?? "").hasPrefix("Joined") { joined = (n.v ?? "", n.params.first { $0.key == "runs" }?.value) }
        for i in 0..<n.ch.count { collect(n.ch[i]) }
    }
    collect(getRoot(byteBuffer: &buffer) as IsoFlat_Node)
    expect(joined?.0 == "Joined Bound!", "a Text interpolated into a literal joins it where it stands (got \(joined?.0 ?? "nil"))")
    expect(joined?.1?.hasPrefix("6:b") == true, "and keeps its own styles (got \(joined?.1 ?? "nil"))")
}

/// A split view's detail that brings its own NavigationStack — behind a
/// modifier, a `switch`, a `Group` and an `if`, as an app's detail often is —
/// keeps that one bar; a detail that brings none gets the split's.
nonisolated(unsafe) var splitDetailCase = 0

struct SplitDetailScreen: View {
    var body: some View {
        NavigationSplitView {
            List { Text("Row") }.navigationTitle("Sidebar")
        } detail: {
            detail.detailChrome()
        }
    }

    @ViewBuilder var detail: some View {
        switch splitDetailCase {
        case 0: NavigationStack { Text("Overview").navigationTitle("Overview") }
        case 1: Group { if splitDetailCase == 1 { NavigationStack { Text("Login").navigationTitle("Login") } } }
        case 2: ProviderPane(connected: false)
        case 3: ProviderPane(connected: true)
        default: Text("Plain").navigationTitle("Plain")
        }
    }
}

/// An app's own view in the detail, its stacks in its body (an app's
/// provider panes): a TabView of stacks when connected, a stack otherwise.
struct ProviderPane: View {
    let connected: Bool
    @State private var showSettings = false
    var body: some View {
        Group {
            if connected {
                TabView {
                    NavigationStack { Text("Costs").navigationTitle("Costs") }.tabItem { Text("Costs") }
                    NavigationStack { Text("Resources").navigationTitle("Resources") }.tabItem { Text("Resources") }
                }
            } else {
                NavigationStack { Text("Sign in").navigationTitle("AWS") }
            }
        }
        .sheet(isPresented: $showSettings) { Text("Settings") }
    }
}

/// A sidebar that brings its own NavigationStack: one bar, its own.
struct SplitSidebarStackScreen: View {
    var body: some View {
        NavigationSplitView {
            NavigationStack { List { Text("Row") }.navigationTitle("Sidebar") }
        } detail: {
            Text("Detail").navigationTitle("Detail")
        }
    }
}

extension View {
    @ViewBuilder func detailChrome() -> some View {
        if splitDetailCase >= 0 { self.scrollEdgeEffectStyle(.hard, for: .top) } else { self }
    }
}

@MainActor
func checkSplitDetailStack(_ mock: MockRenderer) {
    func stacksInDetail() -> Int {
        var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
        func find(_ n: IsoFlat_Node) -> IsoFlat_Node? {
            if n.view == "navsplit" { return n }
            for i in 0..<n.ch.count { if let f = find(n.ch[i]) { return f } }
            return nil
        }
        func count(_ n: IsoFlat_Node) -> Int {
            var c = n.view == "navstack" ? 1 : 0
            for i in 0..<n.ch.count { c += count(n.ch[i]) }
            return c
        }
        guard let split = find(getRoot(byteBuffer: &buffer) as IsoFlat_Node), split.ch.count >= 2 else { return -1 }
        return count(split.ch[split.ch.count - 1])
    }
    func stacksInColumn(_ index: Int) -> Int {
        var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
        func find(_ n: IsoFlat_Node) -> IsoFlat_Node? {
            if n.view == "navsplit" { return n }
            for i in 0..<n.ch.count { if let f = find(n.ch[i]) { return f } }
            return nil
        }
        func count(_ n: IsoFlat_Node) -> Int {
            var c = n.view == "navstack" ? 1 : 0
            for i in 0..<n.ch.count { c += count(n.ch[i]) }
            return c
        }
        guard let split = find(getRoot(byteBuffer: &buffer) as IsoFlat_Node), split.ch.count > index else { return -1 }
        return count(split.ch[index])
    }
    let cases = [(0, "a NavigationStack", 1), (1, "a NavigationStack in a Group's if", 1),
                 (2, "an app's view whose body is a NavigationStack", 1),
                 (3, "an app's view whose body is a TabView of stacks (its selected tab's)", 1), (4, "a plain view", 1)]
    for (detailCase, label, expected) in cases {
        splitDetailCase = detailCase
        Runtime.shared.installRootView { SplitDetailScreen() }
        Runtime.shared.start(host: StubHost(), width: 1200, height: 800)
        let stacks = stacksInDetail()
        expect(stacks == expected, "a split's detail that is \(label) has \(expected) navigation bar(s), none of the split's (got \(stacks))")
    }
    Runtime.shared.installRootView { SplitSidebarStackScreen() }
    Runtime.shared.start(host: StubHost(), width: 1200, height: 800)
    let sidebarStacks = stacksInColumn(0)
    expect(sidebarStacks == 1, "a sidebar that brings its own NavigationStack has one navigation bar (got \(sidebarStacks))")
}

@MainActor
func checkProgressTint(_ mock: MockRenderer) {
    Runtime.shared.installRootView { TintedProgressScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    var bars: [IsoFlat_Node] = []
    func collect(_ n: IsoFlat_Node) {
        if n.kind == .progress { bars.append(n) }
        for i in 0..<n.ch.count { collect(n.ch[i]) }
    }
    collect(getRoot(byteBuffer: &buffer) as IsoFlat_Node)
    let tints = bars.map { bar in bar.params.first { $0.key == "tint" }?.value }
    expect(bars.count == 3, "three bars (got \(bars.count))")
    expect(tints.count == 3 && tints[0] != nil && tints[1] != nil && tints[0] != tints[1] && tints[2] == nil,
           "a bar carries the tint set on it or around it, and an untinted one none (got \(tints))")
}

/// Rows handed a `$state` binding are reused while only the state changes
/// (a binding to the same state is the same binding); a row that reads the
/// binding's value is rebuilt with it.
nonisolated(unsafe) var bindingTick = 0
struct BindingRow: View {
    let index: Int
    let opened: Binding<Int>
    var body: some View {
        Text("Row \(index)").onTapGesture { opened.wrappedValue = index }
    }
}
struct BindingReader: View {
    let opened: Binding<Int>
    var body: some View { Text("Opened \(opened.wrappedValue)") }
}
struct BindingScreen: View {
    @State private var opened = 0
    @State private var other = 0
    var body: some View {
        VStack {
            Text("Other \(other)")
            BindingReader(opened: $opened)
            ForEach(1..<21, id: \.self) { BindingRow(index: $0, opened: $opened) }
        }
    }
}

@MainActor
func checkBindingReuse(_ mock: MockRenderer) {
    Runtime.shared.installRootView { BindingScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    let encoder = FlatTreeEncoder()
    _ = encoder.encode(root: mock.lastTree!)
    Runtime.shared.installTreeHandlers(encoder.handlers)
    let taps = encoder.handlers.keys.filter { $0.hasSuffix(".tap") }.sorted()
    guard let rowTap = taps.first else { return expect(false, "rows register taps") }
    // Tap a row: `opened` changes; the reader shows it, the rows are reused.
    let before = Runtime.shared.reusedSubtrees
    Runtime.shared.hostViewEvent(id: rowTap, value: "")
    Runtime.shared.renderFrame()
    let reused = Runtime.shared.reusedSubtrees - before
    expect(reused >= 18, "rows holding $opened are reused when it changes (got \(reused))")
    expect(!findTextInTree(mock.lastTree!, "Opened 0"), "the row reading $opened shows its new value")
}

/// A view whose own state changes is built again alone, where it stands:
/// the views above it and beside it are not built (InPlace.swift).
nonisolated(unsafe) var inPlaceScreenBuilds = 0
nonisolated(unsafe) var inPlaceSiblingBuilds = 0
@available(macOS 14.0, iOS 17.0, *)
@Observable final class InPlaceModel {
    var name = "m0"
    nonisolated(unsafe) static let shared = InPlaceModel()
}

/// Each pass at a place of its own (state is kept by place).
@available(macOS 14.0, iOS 17.0, *)
struct InPlaceRoot: View {
    let pass: Int
    var body: some View {
        if pass == 0 { InPlaceScreen() } else { InPlaceScreen() }
    }
}

@available(macOS 14.0, iOS 17.0, *)
struct InPlaceScreen: View {
    var body: some View {
        let _ = inPlaceScreenBuilds += 1
        VStack {
            Text("Header")
            InPlaceCounter(title: "A")
                .accessibilityIdentifier("counter")
            InPlaceSibling(action: {})
            InPlaceObserver(model: InPlaceModel.shared)
        }
    }
}

struct InPlaceCounter: View {
    let title: String
    @State private var count = 0
    var body: some View {
        if count == 2 {
            // Registers for the stack above: built with what is around it.
            Button("\(title) \(count)") { count += 1 }
                .navigationTitle("Two")
        } else if count >= 3 {
            // Sizes differently from before at 3 (the stack above reads it).
            Button("\(title) \(count)") { count += 1 }
                .frame(maxWidth: .infinity)
        } else {
            Button("\(title) \(count)") { count += 1 }
        }
    }
}

/// Holds a closure: built whenever the view around it is.
struct InPlaceSibling: View {
    let action: () -> Void
    var body: some View {
        let _ = inPlaceSiblingBuilds += 1
        Text("Sibling")
    }
}

@available(macOS 14.0, iOS 17.0, *)
struct InPlaceObserver: View {
    let model: InPlaceModel
    var body: some View { Text("Model \(model.name)") }
}

@MainActor
func checkInPlaceRebuild(_ mock: MockRenderer) {
    guard #available(macOS 14.0, iOS 17.0, *) else { return }
    let verifying = Runtime.shared.verifyPartialFrames
    defer { Runtime.shared.verifyPartialFrames = verifying }
    for verify in [true, false] {
        Runtime.shared.verifyPartialFrames = verify
        InPlaceModel.shared.name = "m0"
        Runtime.shared.installRootView { InPlaceRoot(pass: verify ? 0 : 1) }
        Runtime.shared.start(host: StubHost(), width: 320, height: 480)
        let encoder = FlatTreeEncoder()
        var root: PatchNode?
        _ = applyPatch(encoder.encodePatch(root: mock.lastTree!), into: &root)
        let label = verify ? " (checked against a whole build)" : ""

        @MainActor
        func frame(_ step: String, inPlace: Bool, _ change: () -> Void) {
            let screens = inPlaceScreenBuilds, siblings = inPlaceSiblingBuilds
            let partials = Runtime.shared.partialFrameCount, mismatches = Runtime.shared.partialMismatches
            change()
            Runtime.shared.renderFrame()
            let tree = mock.lastTree!
            _ = applyPatch(encoder.encodePatch(root: tree), into: &root)
            expect(describeTree(root!) == fullDescribe(tree), "\(step)\(label): applied patch == full encode")
            expect(Runtime.shared.partialMismatches == mismatches, "\(step)\(label): the frame built in place is the whole build's")
            expect((Runtime.shared.partialFrameCount > partials) == inPlace,
                   "\(step)\(label): \(inPlace ? "built in place" : "built whole")")
            if inPlace, !verify {
                expect(inPlaceScreenBuilds == screens && inPlaceSiblingBuilds == siblings,
                       "\(step): the views above and beside it are not built (\(inPlaceScreenBuilds - screens), \(inPlaceSiblingBuilds - siblings))")
            }
        }
        @MainActor
        func tapCounter() {
            let handlers = FlatTreeEncoder()
            _ = handlers.encode(root: mock.lastTree!)
            guard let tap = handlers.handlers.keys.first(where: { $0.hasSuffix(".tap") }) else {
                return expect(false, "the counter is tappable")
            }
            Runtime.shared.installTreeHandlers(handlers.handlers)
            Runtime.shared.hostViewEvent(id: tap, value: "")
        }
        frame("a view's own state", inPlace: true) { tapCounter() }
        expect(findTextInTree(mock.lastTree!, "A 1"), "the counter shows its new count\(label)")
        var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
        expect(findParam(getRoot(byteBuffer: &buffer) as IsoFlat_Node, key: "a11yId") == "counter",
               "what the modifier around it did to its node is made again\(label)")
        frame("a view that now registers a title", inPlace: false) { tapCounter() }
        expect(findTextInTree(mock.lastTree!, "A 2"), "the counter shows 2\(label)")
        frame("a view that sizes differently", inPlace: false) { tapCounter() }
        frame("the same again", inPlace: true) { tapCounter() }
        expect(findTextInTree(mock.lastTree!, "A 4"), "the counter shows 4\(label)")
        // An @Observable model: built in place on wasm and Android, where
        // the Observation scope around a view is set aside while it builds;
        // on this host the views above are marked too (ObservationSupport.swift).
        frame("an observed model", inPlace: false) { InPlaceModel.shared.name = "m1" }
        expect(findTextInTree(mock.lastTree!, "Model m1"), "the observing view shows the change\(label)")
    }
}

/// A state passed down as a binding (a composer's draft): a change rebuilds
/// the views that read it, not the view owning it nor its other children;
/// a state that no build reads rebuilds nothing.
nonisolated(unsafe) var draftOwnerBuilds = 0
nonisolated(unsafe) var draftSiblingBuilds = 0
nonisolated(unsafe) var draftBinding: Binding<String>?
nonisolated(unsafe) var draftUnreadBinding: Binding<Int>?

struct DraftRoot: View {
    let pass: Int
    var body: some View {
        if pass == 0 { DraftOwner() } else { DraftOwner() }
    }
}

struct DraftOwner: View {
    @State private var draft = ""
    @State private var unread = 0
    var body: some View {
        let _ = draftOwnerBuilds += 1
        let _ = (draftBinding = $draft)
        let _ = (draftUnreadBinding = $unread)
        VStack {
            DraftSibling(action: {})
            TextField("Message", text: $draft)
            DraftSend(text: $draft)
        }
    }
}

struct DraftSibling: View {
    let action: () -> Void
    var body: some View {
        let _ = draftSiblingBuilds += 1
        Text("Sibling")
    }
}

struct DraftSend: View {
    @Binding var text: String
    var body: some View { Text(text.isEmpty ? "Mic" : "Send") }
}

@MainActor
func checkStateReaders(_ mock: MockRenderer) {
    let verifying = Runtime.shared.verifyPartialFrames
    defer { Runtime.shared.verifyPartialFrames = verifying }
    for verify in [true, false] {
        Runtime.shared.verifyPartialFrames = verify
        Runtime.shared.installRootView { DraftRoot(pass: verify ? 0 : 1) }
        Runtime.shared.start(host: StubHost(), width: 320, height: 480)
        let encoder = FlatTreeEncoder()
        var root: PatchNode?
        _ = applyPatch(encoder.encodePatch(root: mock.lastTree!), into: &root)
        let label = verify ? " (checked against a whole build)" : ""
        @MainActor
        func frame(_ step: String, _ change: () -> Void) {
            let owners = draftOwnerBuilds, siblings = draftSiblingBuilds
            let partials = Runtime.shared.partialFrameCount, mismatches = Runtime.shared.partialMismatches
            change()
            Runtime.shared.renderFrame()
            let tree = mock.lastTree!
            _ = applyPatch(encoder.encodePatch(root: tree), into: &root)
            expect(describeTree(root!) == fullDescribe(tree), "\(step)\(label): applied patch == full encode")
            expect(Runtime.shared.partialFrameCount > partials, "\(step)\(label): built in place")
            expect(Runtime.shared.partialMismatches == mismatches, "\(step)\(label): as a whole build")
            if !verify {
                expect(draftOwnerBuilds == owners && draftSiblingBuilds == siblings,
                       "\(step): the owner and its other child are not built (\(draftOwnerBuilds - owners), \(draftSiblingBuilds - siblings))")
            }
        }
        frame("the draft typed into") { draftBinding?.wrappedValue = "h" }
        expect(findTextInTree(mock.lastTree!, "Send"), "the view reading the draft shows it\(label)")
        frame("a state no build reads") { draftUnreadBinding?.wrappedValue = 5 }
        frame("the draft cleared") { draftBinding?.wrappedValue = "" }
        expect(findTextInTree(mock.lastTree!, "Mic"), "the view reading the draft shows it cleared\(label)")
    }
}

/// A modifier's own `@State` belongs to the view it modifies, kept from
/// frame to frame (its properties are found in the view's fields).
struct CountingModifier: ViewModifier {
    @State private var taps = 0
    func body(content: Content) -> some View {
        VStack {
            content
            Button("Taps \(taps)") { taps += 1 }
        }
    }
}

struct ModifierStateScreen: View {
    var body: some View { Text("Modified").modifier(CountingModifier()) }
}

@MainActor
func checkModifierState(_ mock: MockRenderer) {
    Runtime.shared.installRootView { ModifierStateScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    for expected in ["Taps 1", "Taps 2"] {
        let encoder = FlatTreeEncoder()
        _ = encoder.encode(root: mock.lastTree!)
        guard let tap = encoder.handlers.keys.first(where: { $0.hasSuffix(".tap") }) else {
            return expect(false, "the modifier's button is tappable")
        }
        Runtime.shared.installTreeHandlers(encoder.handlers)
        Runtime.shared.hostViewEvent(id: tap, value: "")
        Runtime.shared.renderFrame()
        expect(findTextInTree(mock.lastTree!, expected), "a modifier's own state counts: \(expected)")
    }
}

/// A List row's onAppear fires as it comes on screen (within a screen of
/// what the host shows), not when the list builds it ahead; onDisappear as
/// it scrolls away.
nonisolated(unsafe) var appearedRows: Set<Int> = []
struct AppearListScreen: View {
    var body: some View {
        List {
            ForEach(0..<200, id: \.self) { index in
                Text("Row \(index)")
                    .onAppear { appearedRows.insert(index) }
                    .onDisappear { appearedRows.remove(index) }
            }
        }
    }
}

@MainActor
func checkRowAppearance(_ mock: MockRenderer) {
    appearedRows = []
    Runtime.shared.installRootView { AppearListScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    let encoder = FlatTreeEncoder()
    var buffer = ByteBuffer(bytes: encoder.encode(root: mock.lastTree!))
    guard let window = findParam(getRoot(byteBuffer: &buffer) as IsoFlat_Node, key: "window") else {
        return expect(false, "a lazy list names where the host reports its window")
    }
    Runtime.shared.installTreeHandlers(encoder.handlers)
    // The host shows rows 100–109: those and a screen around them appear,
    // though the list builds a hundred rows either way.
    Runtime.shared.hostViewEvent(id: window, value: "100,109")
    for _ in 0..<12 {
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        // What a component-system renderer does with each tree.
        let frameEncoder = FlatTreeEncoder()
        _ = frameEncoder.encode(root: mock.lastTree!)
        Runtime.shared.fireTreeAppearances(frameEncoder.appearances, disappearances: frameEncoder.disappearances)
    }
    expect(appearedRows.contains(100) && appearedRows.contains(109) && appearedRows.contains(92),
           "the rows shown and a screen around them appeared")
    expect(!appearedRows.contains(60) && !appearedRows.contains(150), "rows built ahead have not appeared (\(appearedRows.count))")
    // Scrolling (a report alone, no render): rows come and go.
    Runtime.shared.hostViewEvent(id: window, value: "140,149")
    expect(appearedRows.contains(145) && !appearedRows.contains(100), "scrolling appears the rows reached and disappears those left")
}

@main
struct Main {
    static func main() {
        let mock = MockRenderer()
        Renderer.bind(mock)
        // Every frame built in place is checked against the whole build of
        // the same changes, all through (InPlace.swift).
        Runtime.shared.verifyPartialFrames = true
        // And every patch an encoder makes from a frame's changes alone,
        // against a whole pass of the same tree (TreeEncoder.swift).
        FlatTreeEncoder.verifyIncrementalByDefault = true
        // And every navigation level taken as kept, against a fresh build of
        // it (NavigationLevels.swift).
        Runtime.shared.verifyNavigationLevels = true
        // What kind of view each type is, read from its `Body`, checked
        // against the casts it replaced.
        _verifyViewKinds = true
        if CommandLine.arguments.contains("--page-frames") { return printPageFrames(mock) }
        if let at = CommandLine.arguments.firstIndex(of: "--picture-pages"), at + 1 < CommandLine.arguments.count {
            checkPictureSizes(mock, writing: CommandLine.arguments[at + 1])
            exit(failures == 0 ? 0 : 1)
        }
        if let at = CommandLine.arguments.firstIndex(of: "--baseline-pages"), at + 1 < CommandLine.arguments.count {
            writeBaselinePages(mock, to: CommandLine.arguments[at + 1])
            exit(failures == 0 ? 0 : 1)
        }
        Runtime.shared.installRootView { ToggleScreen() }
        Runtime.shared.start(host: StubHost(), width: 320, height: 480)

        expect(mock.renderCount >= 1, "start renders through the bound renderer")
        guard let tree = mock.lastTree else {
            print("FAIL: no tree delivered")
            exit(1)
        }

        // The canonical tree carries chrome as semantic host views — the
        // renderer decides how to visualize them; the core does not. The
        // wire format is the tree.proto message.
        let encoder = FlatTreeEncoder()
        let bytes = encoder.encode(root: tree)
        expect(!bytes.isEmpty, "encoder produces a buffer")
        expect(
            encoder.handlers.keys.contains { $0.hasSuffix(".host") },
            "toggle onChange registers a host handler")
        var buffer = ByteBuffer(bytes: bytes)
        let root = getRoot(byteBuffer: &buffer) as IsoFlat_Node
        expect(findToggle(root)?.v == "0", "toggle serializes off as a semantic host view")
        expect(findText(root, "Settings"), "text serializes")

        // A state change re-renders through the same opaque API.
        let before = mock.renderCount
        flag = true
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        expect(mock.renderCount == before + 1, "state change renders exactly once more")
        let encoder2 = FlatTreeEncoder()
        var buffer2 = ByteBuffer(bytes: encoder2.encode(root: mock.lastTree!))
        let root2 = getRoot(byteBuffer: &buffer2) as IsoFlat_Node
        expect(findToggle(root2)?.v == "1", "flipped toggle serializes as on")

        checkDiffAwarePatches(mock)
        checkKeyedList(mock)
        checkSubtreeReuse(mock)
        checkErasedChildReuse()
        checkSizeClassResize(mock)
        checkLazyRows(mock)
        checkTaskCancellation(mock)
        checkOnChangeAfterReappearing(mock)
        checkOnChangeAcrossBranches(mock)
        checkStateMacro(mock)
        checkButtonRoles(mock)
        checkDisabledBarItems(mock)
        checkInspectorPlacement(mock)
        checkInspectedViewStays(mock)
        checkDismissFromSheetToolbar(mock)
        checkRewrappedRowLink()
        checkKeptRowLinkDrawn()
        checkReplacedRowLink()
        checkSwitchingRowLink()
        checkChangingRowLink()
        checkPickerInFormRow(mock)
        checkDisabledPicker(mock)
        checkValueNavigation(mock)
        checkListRowLinkIsWholeRow(mock)
        checkObservableObject(mock)
        checkTwoRoots(mock)
        checkScenesByID(mock)
        checkHandlePrefix(mock)
        checkForgottenSceneIsReleased(mock)
        checkRoundedCorners()
        checkRasterCache()
        checkPresentedDestinations(mock)
        checkEllipticalGradient(mock)
        checkDatePickerValue(mock)
        checkDatePickerRange(mock)
        checkControlLabels(mock)
        checkDatePickerStyle(mock)
        checkDrawnDatePicker(mock)
        checkDescribedMonth(mock)
        checkDrawnSwitchTint(mock)
        checkItemDialogs(mock)
        checkItemAlerts(mock)
        checkProgressViewStyle(mock)
        checkGestures(mock)
        checkStatefulHeading()
        checkHeadingScrollAfterReaderPatch()
        checkDirectHeadingEdits()
        checkHeadingMovesAcrossSiblings()
        checkLayoutPriority(mock)
        checkListEditing(mock)
        checkEditActions(mock)
        checkEditActionsSelection(mock)
        checkIdentifiedSelection(mock)
        checkPickerLabels(mock)
        checkListSectionFooter(mock)
        checkAlignmentGuideInOverlay(mock)
        checkFloatingProbeBuilds(mock)
        checkKeyPress(mock)
        checkModifierOverGroup(mock)
        checkScrollEdgeStyle(mock)
        checkProgressTint(mock)
        checkHeadlessControlRoot(mock)
        checkDrawnRowHeights(mock)
        checkDecodedControlRoot(mock)
        checkImageRoot(mock)
        checkDecodedImageRoot(mock)
        checkDecodedMenuLabel(mock)
        checkCustomShape(mock)
        checkSizedCustomShape(mock)
        checkShapeValueAtOneSize(mock)
        checkDecodedCustomShape(mock)
        checkWindowGround(mock)
        checkPreferredSchemeDrawn(mock)
        checkPreferredSchemeRead(mock)
        checkSurfaceMargins(mock)
        checkOpenURL(mock)
        checkOpenURLBeforeAnyView()
        checkLink(mock)
        checkRegistrationReplay(mock)
        checkToolbarContent(mock)
        checkHiddenToolbarContent(mock)
        checkRemovedHeadingEffect(semantic: false)
        checkRemovedHeadingEffect(semantic: true)
        checkLargeTitleOnce(mock)
        checkBindingReadScope(mock)
        checkListInReusedView(mock)
        checkFocusStateReuse(mock)
        checkScrollToUnbuiltRow(mock)
        checkPushInReusedStack(mock)
        checkAnimationInReusedTree(mock)
        checkEncoderLiveValues(mock)
        checkScrollDisabled(mock)
        checkCappedScrollGreediness(mock)
        checkScrollPhaseOnAppear(mock)
        checkNativeChrome(mock)
        checkModifiedButtonsInMenus(mock)
        checkMenuParts(mock)
        checkMarkdownLiteral(mock)
        checkLiteralTitles(mock)
        checkObservation(mock)
        checkSplitDetailStack(mock)
        checkMultiViewBody(mock)
        checkTextSelection(mock)
        checkBindingReuse(mock)
        checkRowAppearance(mock)
        checkInPlaceRebuild(mock)
        checkModifierState(mock)
        checkStateReaders(mock)
        checkAPIAdditions(mock)
        checkCompactSplitBack(mock)
        checkCompactSplitSheet(mock)
        checkScrollIntoRow(mock)
        checkSchemeOfOverlay(mock)
        checkCompactColumns(mock)
        checkSplitDetailPath(mock)
        checkDrawnSplitDetailPath(mock)
        checkFieldOnPathScreen(mock)
        checkTextEditFrames()
        checkDragFrames(mock)
        checkDrawnDragFrames(mock)
        checkEquatableViews(mock)
        checkPresentFromPartialFrame()
        checkVolatileSites()
        checkAnimatedTransforms(mock)
        checkFrozenAnimations(mock)
        checkAnimationsEndWithTheirViews(mock)
        checkStateLifetime(mock)
        checkStateStorage(mock)
        checkStateBuiltOutsideBuilds(mock)
        checkClassState(mock)
        checkWholeFrameReasons(mock)
        checkOpenURLAfterPartialFrames()
        checkIDsInPaths()
        checkListRowSpans(mock)
        checkNavigationLevels(mock)
        checkOwnState(mock)

        // Row actions: the tagged row is a tap target and carries its menu.
        Runtime.shared.installRootView { RowScreen() }
        Runtime.shared.start(host: StubHost(), width: 320, height: 480)
        if let rowTree = mock.lastTree {
            let rowEncoder = FlatTreeEncoder()
            var rowBuffer = ByteBuffer(bytes: rowEncoder.encode(root: rowTree))
            let rowRoot = getRoot(byteBuffer: &rowBuffer) as IsoFlat_Node
            expect(findTappableAncestor(rowRoot, ofText: "Alpha"), "a tagged row behind swipeActions/contextMenu is selectable")
            expect(rowEncoder.handlers.keys.contains { $0.hasSuffix(".ctx") }, "the context menu registers its handler")
            expect(findParam(rowRoot, key: "ctxitems")?.contains("Rename") == true, "a Label's title, not its glyph, names the menu item")
            expect(rowEncoder.handlers.keys.contains { $0.hasSuffix(".swipe") }, "the swipe actions register their handler")
        } else {
            expect(false, "row screen rendered")
        }

        expect(Runtime.shared.navigationLevelMismatches == 0 && Runtime.shared.navigationLevelsReused > 0,
               "navigation levels taken as kept match fresh builds (\(Runtime.shared.navigationLevelMismatches) of \(Runtime.shared.navigationLevelsReused) differ)")
        print("navigation levels taken as kept: \(Runtime.shared.navigationLevelsReused)")
        expect(Runtime.shared.partialMismatches == 0,
               "frames built in place match the whole builds (\(Runtime.shared.partialMismatches) of \(Runtime.shared.partialFrameCount) differ)")
        print("frames built in place: \(Runtime.shared.partialFrameCount)")
        expect(FlatTreeEncoder.totalIncrementalMismatches == 0,
               "patches from frames' changes match whole passes (\(FlatTreeEncoder.totalIncrementalMismatches) of \(FlatTreeEncoder.totalIncrementalPasses) differ)")
        expect(FlatTreeEncoder.totalIncrementalPasses > 20, "frames were encoded from their changes (\(FlatTreeEncoder.totalIncrementalPasses))")
        print("frames encoded from their changes: \(FlatTreeEncoder.totalIncrementalPasses)")
        expect(_knownViewKindMismatches.isEmpty, "view kinds told beforehand match the casts (\(_knownViewKindMismatches))")
        expect(_viewKindMismatches.isEmpty, "view kinds read from Body match the casts (\(_viewKindMismatches.prefix(5)))")
        expect(wireChecked.trees > 100 && wireChecked.patches > 10,
               "the encoder's trees and patches were checked against SwiftProtobuf's (\(wireChecked))")
        print("wire bytes checked against SwiftProtobuf's: \(wireChecked.trees) trees, \(wireChecked.patches) patches")

        if failures > 0 {
            print("FAILED: \(failures) check(s)")
            exit(1)
        }
        print("OK: mock renderer checks passed")
    }
}


/// Depth-first search for the toggle host-view node.
func findToggle(_ node: IsoFlat_Node) -> IsoFlat_Node? {
    if node.kind == .hostview, node.view == "toggle" { return node }
    for child in node.ch {
        if let found = findToggle(child) { return found }
    }
    return nil
}

/// The first value of a param with the key, anywhere in the tree.
func findParam(_ node: IsoFlat_Node, key: String) -> String? {
    for kv in node.params where kv.key == key { return kv.value }
    for child in node.ch {
        if let found = findParam(child, key: key) { return found }
    }
    return nil
}

/// Whether a node with the text has a tappable node above (or at) it.
func findTappableAncestor(_ node: IsoFlat_Node, ofText value: String, tapAbove: Bool = false) -> Bool {
    let tappable = tapAbove || node.tap != nil
    if node.kind == .text, node.v == value { return tappable }
    for child in node.ch {
        if findTappableAncestor(child, ofText: value, tapAbove: tappable) { return true }
    }
    return false
}

/// Depth-first search for a text node with the given value.
func findText(_ node: IsoFlat_Node, _ value: String) -> Bool {
    if node.kind == .text, node.v == value { return true }
    for child in node.ch {
        if findText(child, value) { return true }
    }
    return false
}

// MARK: - Diff-aware patch round-trip

/// The host's retained node: own-attribute description + children. Mirrors what
/// a component-system host (Compose UNode / SwiftUI) keeps and patches in place.
final class PatchNode {
    var desc: String
    var children: [PatchNode]
    init(_ desc: String, _ children: [PatchNode]) {
        self.desc = desc
        self.children = children
    }
}

/// Own attributes (children excluded) the round-trip compares on.
func ownDescribe(_ n: IsoFlat_Node) -> String {
    "k=\(n.kind.rawValue);key=\(n.key ?? "");v=\(n.v ?? "");num=\(n.num ?? -1);edit=\(n.edit ?? "");"
        + "tap=\(n.tap ?? "");color=\(n.color.map { "\($0.r),\($0.g),\($0.b),\($0.a)" } ?? "")"
}

func buildPatchNode(_ n: IsoFlat_Node) -> PatchNode {
    PatchNode(ownDescribe(n), (0..<n.ch.count).map { buildPatchNode(n.ch[$0]) })
}

func describeTree(_ n: PatchNode) -> String {
    "[" + n.desc + n.children.map(describeTree).joined() + "]"
}

func describeTreeFB(_ n: IsoFlat_Node) -> String {
    "[" + ownDescribe(n) + (0..<n.ch.count).map { describeTreeFB(n.ch[$0]) }.joined() + "]"
}

func countFB(_ n: IsoFlat_Node) -> Int {
    1 + (0..<n.ch.count).reduce(0) { $0 + countFB(n.ch[$1]) }
}

/// The full-encode of a tree, described canonically — the oracle the applied
/// patch stream must reproduce.
func fullDescribe(_ tree: RenderNode) -> String {
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: tree))
    return describeTreeFB(getRoot(byteBuffer: &buffer) as IsoFlat_Node)
}

/// Applies a `Patch` buffer to the retained `root`, returning the op count. The
/// reference implementation of what every host does (Compose FlatTree.applyPatch,
/// etc.): `attrsOnly` keeps the retained children; otherwise rebuild the subtree.
func applyPatch(_ bytes: [UInt8], into root: inout PatchNode?) -> Int {
    checkWireBytes(patch: bytes)
    var buffer = ByteBuffer(bytes: bytes)
    let patch = getRoot(byteBuffer: &buffer) as IsoFlat_Patch
    for index in 0..<patch.ops.count {
        let op = patch.ops[index]
        guard let path = op.path else { continue }
        let segments = path.split(separator: ".").dropFirst().map { Int($0)! } // drop "n"
        if op.order.count > 0 {
            var target = root!
            for segment in segments { target = target.children[segment] }
            let old = target.children
            var inserted = 0
            target.children = op.order.map { index -> PatchNode in
                if index >= 0 { return old[Int(index)] }
                defer { inserted += 1 }
                return buildPatchNode(op.inserts[inserted])
            }
            continue
        }
        guard let node = op.node else { continue }
        if segments.isEmpty {
            root = op.attrsOnly
                ? PatchNode(ownDescribe(node), root?.children ?? [])
                : buildPatchNode(node)
            continue
        }
        var cursor = root!
        for segment in segments.dropLast() { cursor = cursor.children[segment] }
        let index = segments.last!
        cursor.children[index] = op.attrsOnly
            ? PatchNode(ownDescribe(node), cursor.children[index].children)
            : buildPatchNode(node)
    }
    return patch.ops.count
}

/// End-to-end: encoding a tree as patches and applying them reproduces the
/// full-encode, the first patch is one root op, and a state flip ships a small
/// patch (not a full re-send).
@MainActor
func checkDiffAwarePatches(_ mock: MockRenderer) {
    let encoder = FlatTreeEncoder()

    flag = false
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    let tree0 = mock.lastTree!
    var root: PatchNode?
    let ops0 = applyPatch(encoder.encodePatch(root: tree0), into: &root)
    expect(ops0 == 1, "first patch is a single root op carrying the full tree")
    expect(describeTree(root!) == fullDescribe(tree0), "applied first patch == full encode")

    flag = true
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    let tree1 = mock.lastTree!
    var full1 = ByteBuffer(bytes: FlatTreeEncoder().encode(root: tree1))
    let nodeCount = countFB(getRoot(byteBuffer: &full1) as IsoFlat_Node)
    let ops1 = applyPatch(encoder.encodePatch(root: tree1), into: &root)
    expect(ops1 >= 1, "a state change emits at least one op")
    expect(ops1 < nodeCount, "the patch is smaller than a full re-send (\(ops1) < \(nodeCount))")
    expect(describeTree(root!) == fullDescribe(tree1), "applied patch == full encode of changed tree")
}

/// `onScrollPhaseChange` runs once as its scroll view appears, idle to idle,
/// as SwiftUI's does (Apple's, logged on a simulator: `idle -> idle` at the
/// first frame), and not again for the same scroll view.
nonisolated(unsafe) var scrollPhaseCalls: [String] = []
struct ScrollPhaseAppearScreen: View {
    var body: some View {
        ScrollView { Text("Row") }
            .onScrollPhaseChange { oldPhase, newPhase in scrollPhaseCalls.append("\(oldPhase) -> \(newPhase)") }
    }
}

@MainActor
func checkScrollPhaseOnAppear(_ mock: MockRenderer) {
    scrollPhaseCalls = []
    Runtime.shared.installRootView { ScrollPhaseAppearScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    for _ in 0..<3 {
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        let encoder = FlatTreeEncoder()
        _ = encoder.encode(root: mock.lastTree!)
        Runtime.shared.fireTreeAppearances(encoder.appearances, disappearances: encoder.disappearances)
    }
    expect(scrollPhaseCalls == ["idle -> idle"], "the action ran once as the scroll view appeared, idle to idle (\(scrollPhaseCalls))")
}

/// A stack bound to an `@Observable` model's path (the model held in
/// `@State`), its pushed screen a field: focusing the field and the
/// keyboard resizing the window settle in a frame or two, and nothing
/// writes the path but a push or a pop that changes it (a link whose value
/// the path can't hold leaves the binding unwritten).
@Observable final class FieldPathModel {
    var path: [Int] = [] { didSet { fieldPathWrites += 1 } }
    var name = ""
}
nonisolated(unsafe) var fieldPathWrites = 0
nonisolated(unsafe) var fieldPathRootBuilds = 0

struct FieldPathScreen: View {
    @State private var model = FieldPathModel()
    var body: some View {
        fieldPathRootBuilds += 1
        return NavigationStack(path: $model.path) {
            List {
                NavigationLink("Edit 1", value: 1)
                // Not an Int: an [Int] path has nowhere to put it.
                NavigationLink("Stray", value: "stray")
            }
            .navigationTitle("Items")
            .navigationDestination(for: Int.self) { number in
                FieldPathEditor(number: number, model: model)
            }
        }
    }
}

struct FieldPathEditor: View {
    let number: Int
    @Bindable var model: FieldPathModel
    @FocusState private var focused: Bool
    var body: some View {
        Form {
            TextField("Name", text: $model.name).focused($focused)
            Text(focused ? "editing \(number)" : "item \(number)")
        }
        .navigationTitle("Item \(number)")
    }
}

@MainActor
func checkFieldOnPathScreen(_ mock: MockRenderer) {
    fieldPathWrites = 0
    Runtime.shared.installRootView { FieldPathScreen() }
    Runtime.shared.start(host: StubHost(), width: 411, height: 914)
    /// Frames until nothing more is asked for (at most `limit`).
    func settle(_ limit: Int = 20) -> Int {
        var frames = 0
        while Runtime.shared.wantsFrame && frames < limit {
            Runtime.shared.renderFrame()
            frames += 1
        }
        return frames
    }
    _ = settle()
    let open = HostFrame(mock.lastTree!)
    guard let tap = open.tapTarget("Edit 1") else { expect(false, "the link is a tap target"); return }
    Runtime.shared.installTreeHandlers(open.encoder.handlers)
    Runtime.shared.hostViewEvent(id: tap, value: "")
    let pushFrames = settle()
    expect(pushFrames < 20, "the push settles (\(pushFrames) frames)")
    expect(fieldPathWrites == 1, "the push wrote the path once (\(fieldPathWrites))")
    expect(findTextInTree(mock.lastTree!, "item 1"), "the pushed screen shows")
    let writesBefore = fieldPathWrites
    let rootBuildsBefore = fieldPathRootBuilds
    // The host focuses the field; the keyboard then shrinks the window
    // (below its width at the end: a landscape window builds every view
    // afresh).
    let pushed = HostFrame(mock.lastTree!)
    guard let focusID = findParam(pushed.root, key: "focusId") else { expect(false, "the field names its focus handler"); return }
    Runtime.shared.installTreeHandlers(pushed.encoder.handlers)
    Runtime.shared.hostViewEvent(id: focusID, value: "1")
    let focusFrames = settle()
    expect(focusFrames < 20, "focusing the field settles (\(focusFrames) frames)")
    expect(findTextInTree(mock.lastTree!, "editing 1"), "the field's focus reaches the screen")
    for height in stride(from: 900.0, through: 350.0, by: -50.0) {
        Runtime.shared.resize(width: 411, height: height)
        let frames = settle()
        expect(frames < 20, "the keyboard's resize to \(height) settles (\(frames) frames)")
    }
    let typed = HostFrame(mock.lastTree!)
    if let edit = typed.encoder.handlers.keys.first(where: { $0.hasSuffix(".text") }) {
        Runtime.shared.installTreeHandlers(typed.encoder.handlers)
        Runtime.shared.hostViewEvent(id: edit, value: "Ada")
        let frames = settle()
        expect(frames < 20, "typing settles (\(frames) frames)")
    } else {
        expect(false, "the field takes edits")
    }
    expect(fieldPathWrites == writesBefore, "focus, resize and typing never wrote the path (\(fieldPathWrites - writesBefore) writes)")
    print("field on a path screen: root built \(fieldPathRootBuilds - rootBuildsBefore) more times")
    // Back: one write, the path empty again.
    expect(Runtime.shared.handleBackButton(), "back pops the pushed screen")
    _ = settle()
    expect(fieldPathWrites == writesBefore + 1, "the pop wrote the path once (\(fieldPathWrites - writesBefore))")
    // A link whose value the path can't hold changes nothing: no write.
    let root = HostFrame(mock.lastTree!)
    guard let stray = root.tapTarget("Stray") else { expect(false, "the stray link is a tap target"); return }
    Runtime.shared.installTreeHandlers(root.encoder.handlers)
    Runtime.shared.hostViewEvent(id: stray, value: "")
    _ = settle()
    expect(fieldPathWrites == writesBefore + 1, "a value the path can't hold left the binding unwritten (\(fieldPathWrites - writesBefore - 1) writes)")
    Runtime.shared.resize(width: 411, height: 914)
}

// MARK: - Text edits from a component-system renderer

/// A sign-in screen: two fields, a button whose state reads both, a title
/// and rows the edits never touch, and the `.task`/`.onChange` an app's form
/// has.
nonisolated(unsafe) var editScreenBuilds = 0
nonisolated(unsafe) var editRowsBuilds = 0
nonisolated(unsafe) var editChanges = 0

struct EditRoot: View {
    var body: some View {
        NavigationStack { EditScreen() }
    }
}

struct EditScreen: View {
    @State private var email = ""
    @State private var password = ""
    @State private var loaded = false
    var body: some View {
        let _ = editScreenBuilds += 1
        ScrollView {
            VStack(spacing: 12) {
                EditRows(count: 30)
                TextField("Email", text: $email)
                SecureField("Password", text: $password)
                EditSubmit(email: $email, password: $password)
            }
            // A card behind the form (a filled shape, as the Storybook's
            // pages have).
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.gray))
        }
        .navigationTitle("Sign in")
        .task { loaded = true }
        .onChange(of: email) { _, _ in editChanges += 1 }
    }
}

struct EditRows: View {
    let count: Int
    var body: some View {
        let _ = editRowsBuilds += 1
        // One node (a body of several views is built with the view around
        // it: InPlace.swift).
        VStack {
            ForEach(0..<count, id: \.self) { index in
                HStack { Text("Row \(index)"); Spacer(); Text("detail") }
            }
        }
    }
}

struct EditSubmit: View {
    @Binding var email: String
    @Binding var password: String
    var body: some View {
        Button(email.isEmpty || password.isEmpty ? "Fill in both" : "Sign in") {}
    }
}

/// Each keystroke, as Compose's field (or the web's) reports it: the
/// field's edit handler with the field's whole text, then the frames that
/// follow. One frame a keystroke, built in place (the views reading the
/// field, not the views beside them), its patch diffed only along the
/// changed path.
@MainActor
func checkTextEditFrames() {
    let previous = Renderer.current
    let compose = JetpackComposeRenderer(send: { _ in })
    Renderer.bind(compose)
    let verifying = Runtime.shared.verifyPartialFrames
    Runtime.shared.verifyPartialFrames = false
    defer {
        Runtime.shared.verifyPartialFrames = verifying
        Renderer.bind(previous)
    }
    Runtime.shared.installRootView { EditRoot() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    func settle(_ limit: Int = 20) -> Int {
        var frames = 0
        while Runtime.shared.wantsFrame && frames < limit {
            Runtime.shared.renderFrame()
            frames += 1
        }
        return frames
    }
    // The render log on (its frames' details), its lines to the stub host.
    let logging = (Runtime.shared.renderLogEnabled, Runtime.shared.renderLogChecked)
    (Runtime.shared.renderLogEnabled, Runtime.shared.renderLogChecked) = (true, true)
    defer { (Runtime.shared.renderLogEnabled, Runtime.shared.renderLogChecked) = logging }
    _ = settle()
    // The tree's size: what a diff of all of it compares.
    func count(_ node: IsoFlat_Node) -> Int { 1 + node.ch.reduce(0) { $0 + count($1) } }
    let whole = count(HostFrame(Runtime.shared.retainedTree!).root)
    expect(whole > 60, "the screen's tree is big enough to tell (\(whole) nodes)")
    func editHandler(_ placeholder: String) -> String? {
        let frame = HostFrame(Runtime.shared.retainedTree!)
        func walk(_ node: IsoFlat_Node) -> String? {
            if node.kind == .textfield, node.placeholder == placeholder, let edit = node.edit { return edit }
            for child in node.ch { if let found = walk(child) { return found } }
            return nil
        }
        return walk(frame.root)
    }
    for (field, text) in [("Email", "ada@example.com"), ("Password", "hunter22")] {
        guard let edit = editHandler(field) else { return expect(false, "the \(field) field takes edits") }
        var typed = ""
        for character in text {
            typed.append(character)
            let screens = editScreenBuilds, rows = editRowsBuilds
            let frames = Runtime.shared.renderedFrameCount, wholeFrames = Runtime.shared.wholeFrameCount
            Runtime.shared.hostViewEvent(id: edit, value: typed)
            let settled = settle()
            let stats = Runtime.shared.frameStats
            let label = "typing \"\(typed)\" into \(field)"
            expect(settled == 1 && Runtime.shared.renderedFrameCount == frames + 1, "\(label): one frame (\(settled))")
            expect(Runtime.shared.wholeFrameCount == wholeFrames && stats.kind == .partial,
                   "\(label): built in place, not whole (\(stats.kind.rawValue): \(stats.detail))")
            // The screen reads the email (its `.onChange`), as SwiftUI's
            // body would: built again, its rows reused.
            expect(editScreenBuilds - screens <= 1 && editRowsBuilds == rows,
                   "\(label): only the views reading the field are built, not the rows (\(editScreenBuilds - screens), \(editRowsBuilds - rows))")
            expect(stats.built <= 3, "\(label): only the views reading the field are built (\(stats.built))")
            expect(stats.diffedNodes * 4 < whole, "\(label): the patch diffs the changed path, not the tree (\(stats.diffedNodes) of \(whole) nodes)")
            expect(stats.encodedFromChanges, "\(label): encoded from the frame's changes (whole: \(stats.encodedWholeBecause))")
        }
    }
    expect(editChanges == "ada@example.com".count, "the screen's onChange saw every edit of the email (\(editChanges))")
    // The same edits, each frame built in place checked against a whole
    // build of it.
    Runtime.shared.verifyPartialFrames = true
    let mismatches = Runtime.shared.partialMismatches
    if let edit = editHandler("Email") {
        for typed in ["ada@example.co", "ada@example.c", ""] {
            Runtime.shared.hostViewEvent(id: edit, value: typed)
            _ = settle()
        }
    }
    expect(Runtime.shared.partialMismatches == mismatches, "edits built in place match their whole builds")
    expect(findTextInTree(Runtime.shared.retainedTree!, "Fill in both"), "clearing the email shows in the button")
    Runtime.shared.verifyPartialFrames = false
    // Nothing written, nothing asked for: no frame comes on its own.
    expect(!Runtime.shared.wantsFrame, "an idle screen asks for no frame")
}

// MARK: - Presenting from a frame built in place

/// Its parent, kept for reuse: a frame after the sheet is presented must
/// not hand back the parent's last build, which held no sheet.
struct EditSheetParent: View {
    var body: some View {
        VStack {
            Text("Above")
            EditSheetScreen()
        }
    }
}

struct EditSheetScreen: View {
    @State private var showing = false
    var body: some View {
        VStack {
            Button("Show sheet") { showing = true }
            RoundedRectangle(cornerRadius: 8).fill(Color.gray).frame(height: 20)
        }
        .sheet(isPresented: $showing) {
            EditSheetContent()
        }
    }
}

struct EditSheetContent: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack {
            Text("A sheet")
            Button("Done") { dismiss() }
        }
    }
}

/// A sheet presented by a state write in a tree that is built in place:
/// shown with its content, and dismissed by its own button.
@MainActor
func checkPresentFromPartialFrame() {
    let previous = Renderer.current
    Renderer.bind(JetpackComposeRenderer(send: { _ in }))
    defer { Renderer.bind(previous) }
    Runtime.shared.installRootView { NavigationStack { EditSheetParent() } }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    func settle() { var n = 0; while Runtime.shared.wantsFrame && n < 20 { Runtime.shared.renderFrame(); n += 1 } }
    settle()
    func frame() -> HostFrame { HostFrame(Runtime.shared.retainedTree!) }
    guard let show = frame().tapTarget("Show sheet") else { return expect(false, "the button is a tap target") }
    Runtime.shared.installTreeHandlers(frame().encoder.handlers)
    Runtime.shared.hostViewEvent(id: show, value: "")
    settle()
    // A whole frame after it (an animation's, a resize's): still presented.
    Runtime.shared.setNeedsRender()
    settle()
    let shown = frame()
    expect(shown.shows("A sheet"), "the sheet's content shows")
    guard let done = shown.tapTarget("Done") else { return expect(false, "the sheet's button is a tap target") }
    Runtime.shared.installTreeHandlers(shown.encoder.handlers)
    Runtime.shared.hostViewEvent(id: done, value: "")
    settle()
    expect(!frame().shows("A sheet"), "Done dismisses the sheet")
}


// MARK: - Volatile builds as sites of their own

/// A screen with views whose builds read runtime state (a toggle, an
/// `@AppStorage`) beside a counter, presenting a sheet: a frame that changes
/// the counter is built in place, the volatile views built again with it,
/// the rest not; with the sheet open too.
nonisolated(unsafe) var volatileToggleBuilds = 0
nonisolated(unsafe) var volatileStoredBuilds = 0
nonisolated(unsafe) var volatileSiblingBuilds = 0
nonisolated(unsafe) var volatileSheet: Binding<Bool>?
nonisolated(unsafe) var volatileCount: Binding<Int>?

/// Each pass at a place of its own (state is kept by place).
struct VolatileRoot: View {
    let pass: Int
    var body: some View {
        if pass == 0 { VolatileScreen() } else { VolatileScreen() }
    }
}

struct VolatileScreen: View {
    @State private var sheet = false
    var body: some View {
        let _ = (volatileSheet = $sheet)
        VStack {
            VolatileCounter()
            VolatileTogglePane()
            VolatileStoredPane()
            VolatileSibling(title: "Beside")
        }
        .sheet(isPresented: $sheet) { Text("Sheet body") }
    }
}

struct VolatileCounter: View {
    @State private var count = 0
    var body: some View {
        let _ = (volatileCount = $count)
        Text("Count \(count)")
    }
}

/// A toggle's build reads runtime state: built again every frame.
struct VolatileTogglePane: View {
    @State private var on = false
    var body: some View {
        let _ = volatileToggleBuilds += 1
        Toggle("Switch", isOn: $on)
    }
}

/// An `@AppStorage`'s value can change outside any state: built every frame.
struct VolatileStoredPane: View {
    @AppStorage("isomer.tests.volatile") private var stored = 0
    var body: some View {
        let _ = volatileStoredBuilds += 1
        Text("Stored \(stored)")
    }
}

struct VolatileSibling: View {
    let title: String
    var body: some View {
        let _ = volatileSiblingBuilds += 1
        Text(title).animation(.default, value: title)
    }
}

@MainActor
func checkVolatileSites() {
    let previous = Renderer.current
    Renderer.bind(JetpackComposeRenderer(send: { _ in }))
    defer { Renderer.bind(previous) }
    let verifying = Runtime.shared.verifyPartialFrames
    defer { Runtime.shared.verifyPartialFrames = verifying }
    for verify in [true, false] {
        Runtime.shared.verifyPartialFrames = verify
        Runtime.shared.installRootView { NavigationStack { VolatileRoot(pass: verify ? 0 : 1) } }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        func settle() { var n = 0; while Runtime.shared.wantsFrame && n < 20 { Runtime.shared.renderFrame(); n += 1 } }
        settle()
        let label = verify ? " (checked against a whole build)" : ""
        @MainActor
        func frame(_ step: String, inPlace: Bool, _ change: () -> Void) {
            let toggles = volatileToggleBuilds, stored = volatileStoredBuilds, siblings = volatileSiblingBuilds
            let partials = Runtime.shared.partialFrameCount, mismatches = Runtime.shared.partialMismatches
            change()
            settle()
            let stats = Runtime.shared.frameStats
            expect(Runtime.shared.partialMismatches == mismatches, "\(step)\(label): the frame built in place is the whole build's")
            expect((Runtime.shared.partialFrameCount > partials) == inPlace,
                   "\(step)\(label): \(inPlace ? "built in place" : "built whole") (\(stats.kind.rawValue): \(stats.detail))")
            if inPlace, !verify {
                expect(volatileToggleBuilds > toggles && volatileStoredBuilds > stored,
                       "\(step): the volatile views are built again (\(volatileToggleBuilds - toggles), \(volatileStoredBuilds - stored))")
                expect(volatileSiblingBuilds == siblings,
                       "\(step): the view beside them is not built (\(volatileSiblingBuilds - siblings))")
            }
        }
        frame("a counter beside volatile views", inPlace: true) { volatileCount?.wrappedValue += 1 }
        expect(findTextInTree(Runtime.shared.retainedTree!, "Count 1"), "the counter shows its count\(label)")
        frame("the sheet presented", inPlace: false) { volatileSheet?.wrappedValue = true }
        expect(HostFrame(Runtime.shared.retainedTree!).shows("Sheet body"), "the sheet shows\(label)")
        frame("a counter under the open sheet", inPlace: true) { volatileCount?.wrappedValue += 1 }
        expect(findTextInTree(Runtime.shared.retainedTree!, "Count 2"), "the counter shows its count under the sheet\(label)")
        expect(HostFrame(Runtime.shared.retainedTree!).shows("Sheet body"), "the sheet stays\(label)")
        frame("the sheet dismissed", inPlace: false) { volatileSheet?.wrappedValue = false }
        expect(!HostFrame(Runtime.shared.retainedTree!).shows("Sheet body"), "the sheet is gone\(label)")
    }
}


// MARK: - Animating transforms moved in place

/// Spinners turning forever: one in a view of its own beside others, one in
/// the root's own body (which has no site to build alone). Each frame of
/// their animation is built in place, their nodes moved where they stand,
/// no view built.
nonisolated(unsafe) var spinnerBuilds = 0
nonisolated(unsafe) var spinnerSiblingBuilds = 0
nonisolated(unsafe) var rootTurning: Binding<Bool>?
nonisolated(unsafe) var spinnerSpinning: Binding<Bool>?

struct SpinnerRoot: View {
    let pass: Int
    @State private var turning = false
    var body: some View {
        let _ = (rootTurning = $turning)
        VStack {
            Text("Root \(pass)")
                .rotationEffect(.degrees(turning ? 360 : 0))
                .animation(.linear(duration: 1).repeatForever(autoreverses: false), value: turning)
            Spinner()
            SpinnerSibling(title: "Loading")
        }
    }
}

struct Spinner: View {
    @State private var spinning = false
    var body: some View {
        let _ = spinnerBuilds += 1
        let _ = (spinnerSpinning = $spinning)
        Text("Spinner")
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .scaleEffect(spinning ? 2 : 1)
            .animation(.linear(duration: 1).repeatForever(autoreverses: false), value: spinning)
    }
}

struct SpinnerSibling: View {
    let title: String
    var body: some View {
        let _ = spinnerSiblingBuilds += 1
        Text(title)
    }
}

/// A driver's `freeze` (before a picture): every animated value shown at
/// its end, a `repeatForever` included, the same whenever it is frozen and in
/// every frame after, until `thaw`.
@MainActor
func checkFrozenAnimations(_ mock: MockRenderer) {
    defer {
        Runtime.shared.thawAnimations()
        stubHostNow = 0
    }
    func rotations() -> [String] {
        var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
        return allParams(getRoot(byteBuffer: &buffer) as IsoFlat_Node, key: "rotation")
    }
    func frozen(after elapsed: Double) -> [String] {
        stubHostNow = 0
        Runtime.shared.installRootView { SpinnerRoot(pass: 2) }
        Runtime.shared.start(host: StubHost(), width: 320, height: 480)
        rootTurning?.wrappedValue = true
        spinnerSpinning?.wrappedValue = true
        var time = 0.0
        while time < elapsed {
            stubHostNow += 0.05
            time += 0.05
            Runtime.shared.renderFrame()
        }
        Runtime.shared.freezeAnimations()
        Runtime.shared.renderFrame()
        let shown = rotations()
        stubHostNow += 0.37
        Runtime.shared.renderFrame()
        expect(rotations() == shown, "frozen after \(elapsed) s: a later frame shows the same (\(shown) then \(rotations()))")
        Runtime.shared.thawAnimations()
        return shown
    }
    let early = frozen(after: 0.2), late = frozen(after: 0.65)
    expect(!early.isEmpty, "frozen: the spinners' rotations are drawn")
    expect(early == late, "frozen: the same whenever frozen (\(early) and \(late))")
}

@MainActor
func checkAnimatedTransforms(_ mock: MockRenderer) {
    let verifying = Runtime.shared.verifyPartialFrames
    defer {
        Runtime.shared.verifyPartialFrames = verifying
        stubHostNow = 0
    }
    for verify in [true, false] {
        Runtime.shared.verifyPartialFrames = verify
        stubHostNow = 0
        Runtime.shared.installRootView { SpinnerRoot(pass: verify ? 0 : 1) }
        Runtime.shared.start(host: StubHost(), width: 320, height: 480)
        let label = verify ? " (checked against a whole build)" : ""
        let encoder = FlatTreeEncoder()
        var root: PatchNode?
        _ = applyPatch(encoder.encodePatch(root: mock.lastTree!), into: &root)
        func rotations() -> [String] {
            var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
            return allParams(getRoot(byteBuffer: &buffer) as IsoFlat_Node, key: "rotation")
        }
        // Both start turning (as an `.onAppear` would start them).
        rootTurning?.wrappedValue = true
        spinnerSpinning?.wrappedValue = true
        for _ in 0..<3 {
            stubHostNow += 0.01
            Runtime.shared.renderFrame()
            _ = applyPatch(encoder.encodePatch(root: mock.lastTree!), into: &root)
        }
        var last = rotations()
        for step in 1...5 {
            let spinners = spinnerBuilds, siblings = spinnerSiblingBuilds
            let partials = Runtime.shared.partialFrameCount, mismatches = Runtime.shared.partialMismatches
            stubHostNow += 0.1
            Runtime.shared.renderFrame()
            let stats = Runtime.shared.frameStats
            let tree = mock.lastTree!
            _ = applyPatch(encoder.encodePatch(root: tree), into: &root)
            let now = rotations()
            expect(describeTree(root!) == fullDescribe(tree), "turning, frame \(step)\(label): applied patch == full encode")
            expect(Runtime.shared.partialMismatches == mismatches, "turning, frame \(step)\(label): as a whole build")
            expect(Runtime.shared.partialFrameCount > partials,
                   "turning, frame \(step)\(label): built in place (\(stats.kind.rawValue): \(stats.detail))")
            expect(now.count == 2 && now[0] != last[0] && now[1] != last[1],
                   "turning, frame \(step)\(label): both turn (\(last) to \(now))")
            if !verify {
                expect(spinnerBuilds == spinners && spinnerSiblingBuilds == siblings,
                       "turning, frame \(step): no view is built (\(spinnerBuilds - spinners), \(spinnerSiblingBuilds - siblings))")
            }
            last = now
        }
    }
}


// MARK: - URL handlers after partial frames

/// A view holding `.onOpenURL`, whose closure reads its state, built again
/// as that state changes: a URL delivered later reaches the handler of the
/// view as it is now. Two things hold it today, and this test holds them
/// to it: `.onOpenURL`'s registration reaches the views above it and isn't
/// comparable, so no site holding one is built alone (its changes build the
/// whole frame); and a delivered URL asks for a whole build, so the handlers
/// dispatched to are that frame's own. (Partial frames keep the handlers the
/// last whole build registered, `_FrameRegistrations` comparing their count:
/// a handler replaced in place would go unseen there.)
nonisolated(unsafe) var openURLSeenCounts: [Int] = []
nonisolated(unsafe) var openURLHolderCount: Binding<Int>?

struct OpenURLAfterPartialRoot: View {
    let pass: Int
    var body: some View {
        if pass == 0 { OpenURLAfterPartialScreen() } else { OpenURLAfterPartialScreen() }
    }
}

struct OpenURLAfterPartialScreen: View {
    var body: some View {
        VStack {
            OpenURLHolder()
            Text("Beside")
        }
    }
}

struct OpenURLHolder: View {
    @State private var count = 0
    var body: some View {
        let _ = (openURLHolderCount = $count)
        Text("Held \(count)")
            .onOpenURL { _ in openURLSeenCounts.append(count) }
    }
}

@MainActor
func checkOpenURLAfterPartialFrames() {
    let previous = Renderer.current
    Renderer.bind(JetpackComposeRenderer(send: { _ in }))
    defer { Renderer.bind(previous) }
    let verifying = Runtime.shared.verifyPartialFrames
    defer { Runtime.shared.verifyPartialFrames = verifying }
    for verify in [true, false] {
        Runtime.shared.verifyPartialFrames = verify
        openURLSeenCounts = []
        Runtime.shared.installRootView { NavigationStack { OpenURLAfterPartialRoot(pass: verify ? 0 : 1) } }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        func settle() { var n = 0; while Runtime.shared.wantsFrame && n < 20 { Runtime.shared.renderFrame(); n += 1 } }
        settle()
        let label = verify ? " (checked against a whole build)" : ""
        let mismatches = Runtime.shared.partialMismatches
        openURLHolderCount?.wrappedValue = 1
        settle()
        openURLHolderCount?.wrappedValue = 2
        settle()
        expect(Runtime.shared.partialMismatches == mismatches, "the frames built in place are the whole builds'\(label)")
        expect(findTextInTree(Runtime.shared.retainedTree!, "Held 2"), "the holder shows its count\(label)")
        Runtime.shared.openURL(external: "isomer-tests://open")
        settle()
        expect(openURLSeenCounts == [2], "the URL reaches the handler of the view as it is now\(label) (got \(openURLSeenCounts))")
    }
}


// MARK: - Animations end with their views

/// A loading screen with a spinner (a rotation repeating forever, started
/// by `.onAppear`) that a change replaces with content: the animation goes
/// with its view, frames with nothing written build nothing, and the app
/// stops asking for frames. A spinner beside a counter keeps turning in
/// place while the counter's changes are built in place; a spinner taken
/// away and shown again starts again.
nonisolated(unsafe) var endingLoaded: Binding<Bool>?
nonisolated(unsafe) var endingShowsSpinner: Binding<Bool>?
nonisolated(unsafe) var endingCount: Binding<Int>?

struct EndingSpinner: View {
    @State private var turning = false
    var body: some View {
        Text("Turning")
            .rotationEffect(.degrees(turning ? -360 : 0))
            .animation(.linear(duration: 4).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
    }
}

struct EndingCounter: View {
    @State private var count = 0
    var body: some View {
        let _ = (endingCount = $count)
        Text("Count \(count)")
    }
}

/// Each pass at a place of its own (state is kept by place).
struct EndingRoot: View {
    let pass: Int
    var body: some View {
        if pass == 0 { EndingScreen() } else { EndingScreen() }
    }
}

struct EndingScreen: View {
    @State private var loaded = false
    @State private var showsSpinner = true
    var body: some View {
        let _ = (endingLoaded = $loaded)
        let _ = (endingShowsSpinner = $showsSpinner)
        if loaded {
            VStack {
                if showsSpinner { EndingSpinner() }
                EndingCounter()
            }
        } else {
            VStack {
                EndingSpinner()
                Text("Loading")
            }
        }
    }
}

@MainActor
func checkAnimationsEndWithTheirViews(_ mock: MockRenderer) {
    let verifying = Runtime.shared.verifyPartialFrames
    defer {
        Runtime.shared.verifyPartialFrames = verifying
        stubHostNow = 0
    }
    for verify in [true, false] {
        Runtime.shared.verifyPartialFrames = verify
        stubHostNow = 0
        Runtime.shared.installRootView { EndingRoot(pass: verify ? 0 : 1) }
        Runtime.shared.start(host: StubHost(), width: 320, height: 480)
        let label = verify ? " (checked against a whole build)" : ""
        // Each frame delivered as a renderer delivers it: its patch encoded,
        // and what appeared in it told to the runtime, which runs the views'
        // `.onAppear` (the spinner's, which starts it turning).
        let encoder = FlatTreeEncoder()
        func frame() {
            stubHostNow += 0.1
            Runtime.shared.renderFrame()
            _ = encoder.encodePatch(root: mock.lastTree!)
            Runtime.shared.fireTreeAppearances(encoder.appearances, disappearances: encoder.disappearances)
        }
        func rotations() -> [String] {
            var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
            return allParams(getRoot(byteBuffer: &buffer) as IsoFlat_Node, key: "rotation")
        }
        // The loading screen's spinner turns.
        for _ in 0..<4 { frame() }
        let first = rotations()
        frame()
        expect(Runtime.shared.wantsFrame, "loading\(label): the spinner asks for frames")
        expect(first.count == 1 && rotations() != first, "loading\(label): the spinner turns (\(first) to \(rotations()))")

        // Loaded: the loading screen and its spinner are replaced.
        let mismatches = Runtime.shared.partialMismatches
        endingLoaded?.wrappedValue = true
        frame()
        frame()
        expect(findTextInTree(Runtime.shared.retainedTree!, "Count 0"), "loaded\(label): the content shows")
        expect(!findTextInTree(Runtime.shared.retainedTree!, "Loading"), "loaded\(label): the loading screen is gone")
        // (Loaded shows a spinner of its own: take it away for the idle check.)
        endingShowsSpinner?.wrappedValue = false
        frame()
        frame()
        expect(!Runtime.shared.wantsFrame,
               "loaded, no spinner\(label): no animation is left to ask for frames (\(Runtime.shared.frameStats.kind.rawValue): \(Runtime.shared.frameStats.detail))")
        let partials = Runtime.shared.partialFrameCount
        frame()
        expect(Runtime.shared.partialFrameCount > partials,
               "idle\(label): a frame with nothing written is built in place (\(Runtime.shared.frameStats.kind.rawValue): \(Runtime.shared.frameStats.detail))")

        // A counter's change is built in place.
        let counted = Runtime.shared.partialFrameCount
        endingCount?.wrappedValue += 1
        frame()
        expect(Runtime.shared.partialFrameCount > counted && findTextInTree(Runtime.shared.retainedTree!, "Count 1"),
               "the counter\(label): built in place (\(Runtime.shared.frameStats.kind.rawValue): \(Runtime.shared.frameStats.detail))")

        // The spinner shown again starts again, and turns in place beside
        // the counter, whose changes stay in place.
        endingShowsSpinner?.wrappedValue = true
        for _ in 0..<3 { frame() }
        expect(Runtime.shared.wantsFrame, "shown again\(label): the spinner asks for frames again")
        var last = rotations()
        for step in 1...3 {
            let before = Runtime.shared.partialFrameCount
            if step == 2 { endingCount?.wrappedValue += 1 }
            frame()
            let now = rotations()
            expect(Runtime.shared.partialFrameCount > before,
                   "turning beside the counter, frame \(step)\(label): built in place (\(Runtime.shared.frameStats.kind.rawValue): \(Runtime.shared.frameStats.detail))")
            expect(now.count == 1 && now != last, "turning beside the counter, frame \(step)\(label): it turns (\(last) to \(now))")
            last = now
        }
        expect(findTextInTree(Runtime.shared.retainedTree!, "Count 2"), "turning beside the counter\(label): the counter's change shows")
        expect(Runtime.shared.partialMismatches == mismatches, "the frames built in place are the whole builds'\(label)")
    }
}


// MARK: - A view's state lasts as long as the view

/// Each tally's count, written through its binding as a tap would.
nonisolated(unsafe) var lifetimeCounts: [String: Binding<Int>] = [:]
nonisolated(unsafe) var lifetimeShows: Binding<Bool>?
nonisolated(unsafe) var lifetimeItems: Binding<[Int]>?
nonisolated(unsafe) var lifetimeTab: Binding<Int>?
nonisolated(unsafe) var lifetimePath: Binding<[Int]>?
nonisolated(unsafe) var lifetimeHeldTaps = 0

/// A count of its own, which starts at 0.
struct LifetimeTally: View {
    let name: String
    @State private var count = 0
    var body: some View {
        let _ = (lifetimeCounts[name] = $count)
        Text("\(name) \(count)")
    }
}

/// The same, holding a closure: its inputs can't be compared, so no cache
/// entry keeps it, and a view around it reused hands it over as reached
/// from its own entry.
struct LifetimeHeldTally: View {
    let name: String
    let onTap: () -> Void
    @State private var count = 0
    var body: some View {
        let _ = (lifetimeCounts[name] = $count)
        Button("\(name) \(count)", action: onTap)
    }
}

/// An if's branch, a ForEach's items, a view holding a closure and one
/// left alone.
struct LifetimeScreen: View {
    @State private var shows = true
    @State private var items = [1, 2]
    var body: some View {
        let _ = (lifetimeShows = $shows)
        let _ = (lifetimeItems = $items)
        VStack {
            if shows { LifetimeTally(name: "Branch") } else { Text("The other branch") }
            ForEach(items, id: \.self) { item in LifetimeTally(name: "Item \(item)") }
            LifetimeHeldTally(name: "Held") { lifetimeHeldTaps += 1 }
            LifetimeTally(name: "Stays")
        }
    }
}

struct LifetimeTabs: View {
    @State private var tab = 0
    var body: some View {
        let _ = (lifetimeTab = $tab)
        TabView(selection: $tab) {
            LifetimeTally(name: "First tab").tabItem { Text("One") }.tag(0)
            LifetimeTally(name: "Second tab").tabItem { Text("Two") }.tag(1)
        }
    }
}

struct LifetimeStack: View {
    @State private var path: [Int] = []
    var body: some View {
        let _ = (lifetimePath = $path)
        NavigationStack(path: $path) {
            LifetimeTally(name: "Level 0")
                .navigationDestination(for: Int.self) { level in LifetimeTally(name: "Level \(level)") }
        }
    }
}

/// A List longer than the rows it builds at once.
struct LifetimeList: View {
    var body: some View {
        List {
            ForEach(0..<200) { row in LifetimeTally(name: "Row \(row)") }
        }
    }
}

/// Each case at a place of its own, each pass too (a case of its own): a
/// place shared with the pass before would hold its views, and their state.
/// Each in a stack, so its view's node is not the tree's root, which no
/// view is built again alone in place of.
struct LifetimeRoot: View {
    let place: Int
    var body: some View {
        VStack {
            switch place {
            case 0, 1: if place == 0 { LifetimeScreen() } else { LifetimeScreen() }
            case 2, 3: if place == 2 { LifetimeTabs() } else { LifetimeTabs() }
            case 4, 5: if place == 4 { LifetimeStack() } else { LifetimeStack() }
            default: if place == 6 { LifetimeList() } else { LifetimeList() }
            }
        }
    }
}

/// A view's state lasts as long as the view, as in SwiftUI: an if's branch
/// swapped away and back, or a ForEach's item removed and added again,
/// starts again from 0, in a frame built in place and in one built whole;
/// a view that stays keeps its count, one holding a closure too. A TabView's
/// unselected tab, a stack's level under the one shown and a List's row off
/// the rows it builds keep theirs; a level popped and pushed again starts
/// again. Each with partial frames checked against whole builds, and not.
@MainActor
func checkStateLifetime(_ mock: MockRenderer) {
    let verifying = Runtime.shared.verifyPartialFrames
    defer { Runtime.shared.verifyPartialFrames = verifying }
    for verify in [true, false] {
        Runtime.shared.verifyPartialFrames = verify
        let label = verify ? " (checked against a whole build)" : ""
        func settle() { var n = 0; while Runtime.shared.wantsFrame && n < 40 { Runtime.shared.renderFrame(); n += 1 } }
        func shows(_ text: String) -> Bool { findTextInTree(Runtime.shared.retainedTree!, text) }
        func start(_ place: Int) {
            lifetimeCounts = [:]
            Runtime.shared.installRootView { LifetimeRoot(place: place) }
            Runtime.shared.start(host: StubHost(), width: 390, height: 844)
            settle()
        }
        func tap(_ name: String) {
            guard let count = lifetimeCounts[name] else { return expect(false, "\(name)\(label): its tally is built") }
            count.wrappedValue += 1
            settle()
        }
        /// A change, in a frame built in place (or asked to be built whole),
        /// as a whole build of it would be.
        func frame(_ step: String, whole: Bool = false, _ change: () -> Void) {
            let partials = Runtime.shared.partialFrameCount, mismatches = Runtime.shared.partialMismatches
            change()
            if whole { Runtime.shared.setNeedsRender() }
            settle()
            let stats = Runtime.shared.frameStats
            expect(Runtime.shared.partialMismatches == mismatches, "\(step)\(label): the frames built in place are the whole builds'")
            if !whole {
                expect(Runtime.shared.partialFrameCount > partials,
                       "\(step)\(label): built in place (\(stats.kind.rawValue): \(stats.detail))")
            }
        }

        // An if, a ForEach, a view holding a closure, one left alone.
        start(verify ? 0 : 1)
        for name in ["Branch", "Item 1", "Item 2", "Held", "Stays"] { tap(name) }
        expect(shows("Branch 1") && shows("Item 2 1") && shows("Held 1") && shows("Stays 1"), "the tallies count\(label)")
        frame("an if's branch swapped away") { lifetimeShows?.wrappedValue = false }
        expect(shows("The other branch"), "the other branch shows\(label)")
        frame("and back") { lifetimeShows?.wrappedValue = true }
        expect(shows("Branch 0"), "an if's branch swapped away and back, in place, starts again\(label)")
        tap("Branch")
        frame("an if's branch swapped away, built whole", whole: true) { lifetimeShows?.wrappedValue = false }
        frame("and back, built whole", whole: true) { lifetimeShows?.wrappedValue = true }
        expect(shows("Branch 0"), "an if's branch swapped away and back, built whole, starts again\(label)")
        frame("a ForEach's item removed") { lifetimeItems?.wrappedValue = [1] }
        expect(!shows("Item 2 1"), "the item is gone\(label)")
        frame("and added again") { lifetimeItems?.wrappedValue = [1, 2] }
        expect(shows("Item 2 0"), "a ForEach's item removed and added again starts again\(label)")
        expect(shows("Item 1 1") && shows("Held 1") && shows("Stays 1"),
               "the views that stayed keep their counts, the one holding a closure too\(label)")
        // A whole build that reuses the screen: its views are reached
        // through its cache entry, the one holding a closure among them.
        frame("a whole build reusing the screen", whole: true) {}
        expect(shows("Item 1 1") && shows("Held 1") && shows("Stays 1"),
               "a whole build reusing them keeps their counts, the one holding a closure too\(label)")
        tap("Held")
        expect(shows("Held 2"), "the view holding a closure counts on from its own count\(label)")

        // A TabView: the tab not shown keeps its count.
        start(verify ? 2 : 3)
        tap("First tab")
        frame("the second tab selected", whole: true) { lifetimeTab?.wrappedValue = 1 }
        expect(shows("Second tab 0") && !shows("First tab 1"), "the second tab shows\(label)")
        tap("Second tab")
        frame("the first tab selected again", whole: true) { lifetimeTab?.wrappedValue = 0 }
        expect(shows("First tab 1"), "a tab not shown keeps its count\(label)")
        frame("the second tab again", whole: true) { lifetimeTab?.wrappedValue = 1 }
        expect(shows("Second tab 1"), "and so does the other\(label)")

        // A NavigationStack: a level under the one shown keeps its count; a
        // level popped doesn't.
        start(verify ? 4 : 5)
        tap("Level 0")
        frame("a level pushed", whole: true) { lifetimePath?.wrappedValue = [1] }
        expect(shows("Level 1 0") && !shows("Level 0 1"), "the level pushed shows\(label)")
        tap("Level 1")
        frame("a level pushed above it", whole: true) { lifetimePath?.wrappedValue = [1, 2] }
        frame("and popped", whole: true) { lifetimePath?.wrappedValue = [1] }
        expect(shows("Level 1 1"), "a level under the one shown keeps its count\(label)")
        frame("popped to the root", whole: true) { lifetimePath?.wrappedValue = [] }
        expect(shows("Level 0 1"), "the root under the levels keeps its count\(label)")
        frame("the level pushed again", whole: true) { lifetimePath?.wrappedValue = [1] }
        expect(shows("Level 1 0"), "a level popped and pushed again starts again\(label)")

        // A List: a row off the rows it builds keeps its count.
        start(verify ? 6 : 7)
        tap("Row 5")
        guard let list = Runtime.shared.listsWithUnbuiltRows.first?.list else {
            expect(false, "the list leaves rows unbuilt\(label)")
            continue
        }
        Runtime.shared.showListRows(list, 150...160)
        settle()
        expect(!shows("Row 5 1") && !shows("Row 5 0"), "the row is off the rows built\(label)")
        Runtime.shared.showListRows(list, 0...10)
        settle()
        expect(shows("Row 5 1"), "a row off the rows built keeps its count\(label)")
    }
}


// MARK: - Why a frame is built whole

/// A drawn Toggle and a DisclosureGroup are as tall as they are: a Spacer
/// below them takes the height that is left, as below a Text.
@MainActor
func checkDrawnRowHeights(_ previous: MockRenderer) {
    let headless = HeadlessLikeRenderer()
    Renderer.bind(headless)
    defer { Renderer.bind(previous) }
    func top<V: View>(_ what: String, _ row: @escaping () -> V) {
        let runtime = Runtime.shared
        runtime.installRootView {
            VStack(spacing: 0) {
                row()
                Spacer()
                Text("End").accessibilityIdentifier("end")
            }
        }
        runtime.start(host: StubHost(), width: 390, height: 844)
        guard let tree = headless.lastTree else { return expect(false, "\(what) laid out") }
        let views = laidOutViews(tree)
        let label = views.first { $0.label == "Row" }?.frame ?? .zero
        let end = views.first { $0.identifier == "end" }?.frame ?? .zero
        expect(!label.isEmpty && label.maxY < 60, "\(what) is at the top, above the Spacer (\(label))")
        expect(end.maxY > 780, "and what is below the Spacer at the bottom (\(end))")
    }
    top("a Toggle") { Toggle("Row", isOn: .constant(false)) }
    top("a DisclosureGroup") { DisclosureGroup("Row") { Text("Inside") } }
}

/// Headless layout reads drawn segments. The driver still sees the Picker.
@MainActor
func checkHeadlessControlRoot(_ previous: MockRenderer) {
    let headless = HeadlessLikeRenderer()
    Renderer.bind(headless)
    defer { Renderer.bind(previous) }
    let runtime = Runtime.shared
    runtime.installRootView {
        Picker("Choice", selection: .constant(1)) {
            Text("Sun").tag(0)
            Text("Moon").tag(1)
        }.pickerStyle(.segmented).accessibilityIdentifier("choice")
            .accessibilityLabel("Sky")
    }
    runtime.start(host: StubHost(), width: 390, height: 844)
    guard let source = runtime.retainedTree else { return expect(false, "retained Picker") }
    for width in [390.0, 414.0, 390.0] {
        runtime.resize(width: width, height: 844)
        guard let tree = headless.lastTree else { return expect(false, "laid-out Picker") }
        let views = laidOutViews(tree)
        let frame = views.first?.frame ?? .zero
        let titles = views.filter { $0.kind == "text" }
        expect(!frame.isEmpty && frame != laidOutViews(source).first?.frame &&
               titles.allSatisfy { frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) },
               "the Picker reports its placed frame instead of the semantic frame")
        expect(views.first?.kind == "picker" && views.first?.depth == 0,
               "headless layout keeps the Picker at depth zero")
        expect(views.first?.identifier == "choice" && views.first?.label == "Sky",
               "headless layout keeps the root identifier and label")
        expect(views.dropFirst().allSatisfy { $0.depth > 0 && $0.identifier != "choice" },
               "the drawn segments are descendants of a single Picker")
        let labels = views.filter { $0.kind == "text" && $0.frame.width > 0 }.map { $0.label }
        expect(labels.contains("Sun") && labels.contains("Moon"), "headless layout includes both segments")
        expect(runtime.retainedTree === source && HostFrame(source).root.view == "picker",
               "resize leaves the semantic root at its original path")
    }

    // A bare control also has a root record without accessibility modifiers.
    runtime.installRootView {
        Picker("", selection: .constant(0)) {
            Text("Red").tag(0)
            Text("Blue").tag(1)
        }.pickerStyle(.segmented)
    }
    runtime.renderFrame()
    guard let picker = headless.lastTree else { return expect(false, "unlabelled Picker") }
    let choices = laidOutViews(picker)
    expect(choices.first?.frame.isEmpty == false,
           "the unlabelled Picker reports its placed frame")
    expect(choices.first?.kind == "picker" && choices.first?.depth == 0,
           "an unlabelled Picker keeps its root kind")
    let titles = choices.filter { $0.kind == "text" && $0.depth > 0 }.map { $0.label }
    expect(titles == ["Red", "Blue"], "the unlabelled Picker still reports both drawn segments")

    // Public Toggle wraps its switch in a row. Exercise the bare switch.
    runtime.installRootView {
        HostViewPrimitive(kind: "toggle", parameters: [:], value: "1") { _ in }
    }
    runtime.renderFrame()
    guard let toggle = headless.lastTree else { return expect(false, "unlabelled switch") }
    let switches = laidOutViews(toggle)
    expect(switches.first?.frame.isEmpty == false,
           "the switch reports its placed frame")
    expect(switches.first?.kind == "toggle" && switches.first?.depth == 0,
           "an unlabelled switch keeps its root kind")
    expect(switches.dropFirst().allSatisfy { $0.depth > 0 }, "the switch has only one root record")

    runtime.installRootView {
        VStack {
            Picker("First", selection: .constant(1)) {
                Text("Day").tag(0)
                Text("Night").tag(1)
            }.pickerStyle(.segmented)
                .accessibilityIdentifier("nested")
                .accessibilityLabel("Time of day")
            Picker("Second", selection: .constant(0)) {
                Text("Hidden A").tag(0)
                Text("Hidden B").tag(1)
            }.pickerStyle(.segmented)
                .accessibilityIdentifier("hidden")
                .accessibilityHidden(true)
            Picker("Season", selection: .constant("Spring")) {
                Text("Spring")
                Text("Autumn")
            }.pickerStyle(.segmented)
            HostViewPrimitive(kind: "toggle", parameters: [:], value: "1") { _ in }
                .accessibilityIdentifier("power")
                .accessibilityLabel("Lights")
            Button("Save") {}
        }
    }
    runtime.renderFrame()
    guard let stack = headless.lastTree else { return expect(false, "nested Pickers") }
    let rows = laidOutViews(stack)
    let controls = rows.filter { $0.depth == 1 }
    expect(controls.map { $0.kind } == ["picker", "picker", "toggle", "button"],
           "nested controls keep their kinds beside an ordinary button")
    expect(controls.allSatisfy { $0.frame.width > 0 && $0.frame.height > 0 },
           "nested controls report their drawn frames")
    expect(controls.filter { $0.kind == "picker" }.map { $0.identifier } == ["nested", ""],
           "both identified and anonymous Pickers keep one record")
    expect(controls.contains { $0.kind == "toggle" && $0.identifier == "power" && $0.label == "Lights" },
           "nested switch keeps its identifier and label")
    expect(controls.contains { $0.kind == "button" && $0.label == "Save" },
           "ordinary button keeps its title")
    let visible = rows.filter { $0.identifier == "nested" }
    expect(visible.count == 1 && visible.first?.label == "Time of day",
           "nested Picker keeps its identifier and label")
    let segments = rows.filter { $0.kind == "text" && $0.label != "Save" }
    expect(segments.map { $0.label } == ["Day", "Night", "Spring", "Autumn"],
           "both Pickers report their segments in order")
    expect(segments.allSatisfy { $0.depth > 1 && $0.frame.width > 0 && $0.frame.height > 0 },
           "segment titles have frames below their Picker")
    expect(!rows.contains { $0.identifier == "hidden" || $0.label.hasPrefix("Hidden ") },
           "hidden Picker omits its segments")
}

/// Renders as the headless head does (headless/libraries/swift_ui/
/// HeadlessHead.swift): the tree laid out with its chrome drawn, as the
/// self-drawing renderer lays it out, then encoded for its handlers and
/// appearances. Nothing drawn.
final class HeadlessLikeRenderer: TreeRenderer {
    let semanticNavigation = false
    private let encoder = FlatTreeEncoder()
    private(set) var lastTree: RenderNode?

    init() { encoder.semantic = true }

    func render(tree: RenderNode) {
        let runtime = Runtime.shared
        let (drawn, reports) = runtime.layoutTree(root: tree)
        _ = runtime.layoutPresentations()
        _ = encoder.encodePatch(root: tree)
        runtime.installTreeHandlers(encoder.handlers)
        runtime.fireTreeAppearances(encoder.appearances, disappearances: encoder.disappearances)
        lastTree = drawn
        for report in reports { report() }
    }
}

nonisolated(unsafe) var refusalTap: (@MainActor () -> Void)?

struct RefusalCounter: View {
    @State private var count = 0
    var body: some View {
        let _ = (refusalTap = { count += 1 })
        HStack {
            Text("Count \(count)")
            Button("+") { count += 1 }
        }
    }
}

struct RefusalScreen: View {
    var body: some View {
        NavigationStack {
            VStack {
                Text("Refusals")
                RefusalCounter()
            }
            .navigationTitle("Counter")
        }
    }
}

/// A frame built whole says why. Under a renderer that draws its chrome (the
/// headless head's, the GPU renderer's) a tap's frame is built in place, as
/// under a component-system renderer (until 0.69 it was built whole, by
/// design: the drawn navigation stack built every frame); it is not the
/// root's environment either, which is the same frame to frame there (the
/// label these frames had before that).
@MainActor
func checkWholeFrameReasons(_ previous: MockRenderer) {
    let logChecked = Runtime.shared.renderLogChecked, logEnabled = Runtime.shared.renderLogEnabled
    Runtime.shared.renderLogChecked = true
    Runtime.shared.renderLogEnabled = true
    defer {
        Runtime.shared.renderLogChecked = logChecked
        Runtime.shared.renderLogEnabled = logEnabled
        Renderer.bind(previous)
    }
    func settle() { var n = 0; while Runtime.shared.wantsFrame && n < 40 { Runtime.shared.renderFrame(); n += 1 } }

    let headless = HeadlessLikeRenderer()
    Renderer.bind(headless)
    Runtime.shared.installRootView { RefusalScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    settle()
    for step in 1...2 {
        refusalTap?()
        settle()
        let stats = Runtime.shared.frameStats
        expect(stats.kind == .partial,
               "a tap's frame under drawn chrome is built in place too, \(step) (\(stats.kind.rawValue): \(stats.detail))")
        expect(findTextInTree(headless.lastTree!, "Count \(step)"), "and shows the count, \(step)")
    }

    Renderer.bind(previous)
    Runtime.shared.installRootView { RefusalScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    settle()
    let partials = Runtime.shared.partialFrameCount
    refusalTap?()
    settle()
    let stats = Runtime.shared.frameStats
    expect(Runtime.shared.partialFrameCount > partials && stats.kind == .partial,
           "the same tap under a component-system renderer is built in place (\(stats.kind.rawValue): \(stats.detail))")
}


// MARK: - A state's storage

nonisolated(unsafe) var storageTitlesMade = 0
nonisolated(unsafe) var storageParentPass: Binding<Int>?
nonisolated(unsafe) var storageChildTap: (@MainActor () -> Void)?
nonisolated(unsafe) var storageHandTap: (@MainActor () -> Void)?

func makeStorageTitle() -> String {
    storageTitlesMade += 1
    return "Title"
}

/// Four states, one private with an initial value made by a call (a
/// LazyState), the rest `State`s; a child writing one through `$count`, and
/// another writing one through a binding made by hand.
struct StorageScreen: View {
    let pass: Int
    @State private var title = makeStorageTitle()
    @State var count = 0
    @State var name = "a"
    @State var manual = 0
    var body: some View {
        VStack {
            Text("\(title) pass \(pass) count \(count) manual \(manual) name \(name)")
            StorageCounter(value: $count)
            StorageHand(value: Binding(get: { manual }, set: { manual = $0 }))
        }
    }
}

/// Writes its binding as its button's action would.
struct StorageCounter: View {
    @Binding var value: Int
    var body: some View {
        let _ = (storageChildTap = { value += 1 })
        Text("Counter \(value)")
    }
}

struct StorageHand: View {
    let value: Binding<Int>
    var body: some View {
        let _ = (storageHandTap = { value.wrappedValue += 10 })
        Text("Hand \(value.wrappedValue)")
    }
}

/// Makes the screen again whenever its own state changes: in a frame built
/// in place, the screen's value is made anew and built.
struct StorageParent: View {
    @State private var pass = 0
    var body: some View {
        let _ = (storageParentPass = $pass)
        StorageScreen(pass: pass)
    }
}

/// Each pass at a place of its own (state is kept by place).
struct StorageRoot: View {
    let place: Int
    var body: some View {
        VStack {
            if place == 0 { StorageParent() } else { StorageParent() }
        }
    }
}

/// The class instances `value` holds, by their paths in it.
func classReferences(in value: Any, at path: String = "", depth: Int = 0) -> [String] {
    if type(of: value) is AnyClass { return [path] }
    guard depth < 6 else { return [] }
    var found: [String] = []
    for (index, child) in Mirror(reflecting: value).children.enumerated() {
        found += classReferences(in: child.value, at: path + "." + (child.label ?? String(index)), depth: depth + 1)
    }
    return found
}

/// `@State` is stored as Apple's is: a view's value holds each state's
/// value (or, a LazyState, the closure making it) inline and no object, and
/// the runtime writes the state's location into the copy of the view it
/// builds. A location is made once per state, however often the view's
/// value is made and built (in frames built in place, built whole, and
/// built whole with nothing reused), and a private state's initial value
/// once. A child writing through `$count`, and one writing through a
/// binding made by hand, change the state, in frames built in place.
@MainActor
func checkStateStorage(_ mock: MockRenderer) {
    let made = StorageScreen(pass: 0)
    let objects = classReferences(in: made)
    expect(objects.isEmpty, "a view's value as made holds no object for its states (\(objects))")
    let locationFields = Mirror(reflecting: made).children.filter { child in
        Mirror(reflecting: child.value).children.contains { $0.label == "_location" }
    }
    expect(locationFields.count == 4, "each of its four states has a location to be given (\(locationFields.count))")
    #if compiler(>=6.4)
    // (The property wrapper, before 6.4, makes it with each view value.)
    expect(storageTitlesMade == 0, "a private state's initial value isn't made with the view's value (\(storageTitlesMade))")
    #endif

    let verifying = Runtime.shared.verifyPartialFrames
    defer {
        Runtime.shared.verifyPartialFrames = verifying
        Runtime.shared.subtreeReuseEnabled = true
    }
    for verify in [true, false] {
        Runtime.shared.verifyPartialFrames = verify
        let label = verify ? " (checked against a whole build)" : ""
        func settle() { var n = 0; while Runtime.shared.wantsFrame && n < 40 { Runtime.shared.renderFrame(); n += 1 } }
        func shows(_ text: String) -> Bool { findTextInTree(Runtime.shared.retainedTree!, text) }
        func frame(_ step: String, _ change: () -> Void) {
            let partials = Runtime.shared.partialFrameCount, mismatches = Runtime.shared.partialMismatches
            change()
            settle()
            let stats = Runtime.shared.frameStats
            expect(Runtime.shared.partialMismatches == mismatches, "\(step)\(label): the frames built in place are the whole builds'")
            expect(Runtime.shared.partialFrameCount > partials,
                   "\(step)\(label): built in place (\(stats.kind.rawValue): \(stats.detail))")
        }

        storageTitlesMade = 0
        let locations = Runtime.shared.stateLocationsMade
        Runtime.shared.installRootView { StorageRoot(place: verify ? 0 : 1) }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        settle()
        expect(Runtime.shared.stateLocationsMade - locations == 5,
               "a location for each state, the screen's four and its parent's\(label) (\(Runtime.shared.stateLocationsMade - locations))")
        expect(shows("Title pass 0 count 0 manual 0 name a"), "the screen reads its states\(label)")

        // The parent's state changes: the screen's value made again and
        // built, in place.
        for pass in 1...3 {
            frame("the screen made again, pass \(pass)") { storageParentPass?.wrappedValue = pass }
            expect(shows("Title pass \(pass) count 0 manual 0 name a"), "the screen made again shows pass \(pass)\(label)")
        }
        // Built whole, every view built again (none reused).
        Runtime.shared.subtreeReuseEnabled = false
        for _ in 0..<3 {
            Runtime.shared.setNeedsRender()
            settle()
        }
        Runtime.shared.subtreeReuseEnabled = true
        Runtime.shared.setNeedsRender()
        settle()

        frame("the child writes through $count") { storageChildTap?() }
        expect(shows("Title pass 3 count 1 manual 0 name a") && shows("Counter 1"), "a child's write through $count shows\(label)")
        frame("a binding made by hand") { storageHandTap?() }
        expect(shows("Title pass 3 count 1 manual 10 name a") && shows("Hand 10"), "a write through a binding made by hand shows\(label)")
        frame("the screen made again after the writes") { storageParentPass?.wrappedValue = 4 }
        frame("the child writes again") { storageChildTap?() }
        frame("and the hand-made binding") { storageHandTap?() }
        expect(shows("Title pass 4 count 2 manual 20 name a") && shows("Counter 2") && shows("Hand 20"),
               "the states kept their values through the screen made again\(label)")

        expect(Runtime.shared.stateLocationsMade - locations == 5,
               "no location made again, however often the views were made and built\(label) (\(Runtime.shared.stateLocationsMade - locations))")
        #if compiler(>=6.4)
        expect(storageTitlesMade == 1, "a private state's initial value is made once\(label) (\(storageTitlesMade))")
        #endif
    }
}


// MARK: - Ids with "/", "#" or "%" in a view's path

/// ForEach rows whose ids hold a path's separator, a state's "#" or an
/// escape's "%": each row's state is its own ("a/b" and "a%2Fb" are two
/// rows, not one), and a row removed and added again starts afresh while the
/// others keep theirs.
nonisolated(unsafe) var pathIDCounts: [String: Binding<Int>] = [:]
nonisolated(unsafe) var pathIDItems: Binding<[String]>?

struct PathIDRoot: View {
    let place: Int
    var body: some View {
        if place == 0 { PathIDScreen() } else { PathIDScreen() }
    }
}

struct PathIDScreen: View {
    @State private var items = ["a/b", "a#b", "a%2Fb"]
    var body: some View {
        let _ = (pathIDItems = $items)
        VStack {
            ForEach(items, id: \.self) { item in PathIDCounter(name: item) }
        }
    }
}

struct PathIDCounter: View {
    let name: String
    @State private var count = 0
    var body: some View {
        let _ = (pathIDCounts[name] = $count)
        Text("\(name): \(count)")
    }
}

@MainActor
func checkIDsInPaths() {
    let verifying = Runtime.shared.verifyPartialFrames
    defer { Runtime.shared.verifyPartialFrames = verifying }
    for verify in [true, false] {
        Runtime.shared.verifyPartialFrames = verify
        let label = verify ? " (checked against a whole build)" : ""
        func settle() { var n = 0; while Runtime.shared.wantsFrame && n < 40 { Runtime.shared.renderFrame(); n += 1 } }
        func shows(_ text: String) -> Bool { findTextInTree(Runtime.shared.retainedTree!, text) }
        pathIDCounts = [:]
        Runtime.shared.installRootView { PathIDRoot(place: verify ? 0 : 1) }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        settle()
        let mismatches = Runtime.shared.partialMismatches
        pathIDCounts["a/b"]?.wrappedValue = 1
        pathIDCounts["a#b"]?.wrappedValue = 2
        pathIDCounts["a%2Fb"]?.wrappedValue = 3
        settle()
        expect(shows("a/b: 1") && shows("a#b: 2") && shows("a%2Fb: 3"), "ids in paths\(label): each row keeps its own count")
        pathIDItems?.wrappedValue = ["a#b", "a%2Fb"]
        settle()
        pathIDItems?.wrappedValue = ["a/b", "a#b", "a%2Fb"]
        settle()
        expect(shows("a/b: 0"), "ids in paths\(label): a row removed and added again starts afresh")
        expect(shows("a#b: 2") && shows("a%2Fb: 3"), "ids in paths\(label): the other rows keep theirs")
        expect(Runtime.shared.partialMismatches == mismatches, "ids in paths\(label): the frames built in place are the whole builds'")
    }
}


// MARK: - State first kept outside a build

/// A renderer that lays the tree out as the self-drawing one does, its
/// chrome drawn (the headless head's way): a menu's drawn pop-up, and the
/// pop-up's rows once it opens, are built as the tree is laid out, outside
/// the frame's build.
final class LayingOutMockRenderer: TreeRenderer {
    let semanticNavigation = false
    private(set) var lastTree: RenderNode?
    private(set) var layers: [RenderNode] = []

    func render(tree: RenderNode) {
        let (drawn, reports) = Runtime.shared.layoutTree(root: tree)
        layers = Runtime.shared.layoutPresentations()
        lastTree = drawn
        for report in reports { report() }
    }
}

nonisolated(unsafe) var drawnMenuPlace = 0

/// A menu whose place is new each time `drawnMenuPlace` changes (its view
/// given a new id): each one a menu the app hasn't drawn before.
struct DrawnMenuHolder: View {
    let place: Int
    var body: some View {
        VStack {
            Text("Holder \(place)")
            Menu("Actions \(place)") {
                Button("Rename") {}
                Button("Delete") {}
            }
        }
    }
}

struct DrawnMenuScreen: View {
    var body: some View {
        VStack {
            Text("Menus")
            DrawnMenuHolder(place: drawnMenuPlace).id(drawnMenuPlace)
        }
    }
}

/// The state of views built outside a frame's build (a drawn menu, and its
/// pop-up's rows once it opens) goes with the view it was built for: opening
/// and closing many distinct menus leaves the state kept as it was.
@MainActor
func checkStateBuiltOutsideBuilds(_ previous: MockRenderer) {
    let drawing = LayingOutMockRenderer()
    Renderer.bind(drawing)
    defer { Renderer.bind(previous) }
    func settle() { var n = 0; while Runtime.shared.wantsFrame && n < 40 { Runtime.shared.renderFrame(); n += 1 } }
    drawnMenuPlace = 0
    Runtime.shared.installRootView { DrawnMenuScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    settle()

    var opened = 0
    var counts: [(owners: Int, states: Int)] = []
    for place in 0..<24 {
        if place > 0 {
            drawnMenuPlace = place
            Runtime.shared.setNeedsRender()
            settle()
        }
        guard let tree = drawing.lastTree else { return expect(false, "the drawn menus render") }
        // Opened, its pop-up's rows built; then closed by one of them.
        if HostFrame(tree).tap("Actions \(place)") {
            settle()
            if let layer = drawing.layers.last, HostFrame(layer).tap("Rename") {
                opened += 1
                settle()
            }
        }
        counts.append((Runtime.shared.stateOwnerCount, Runtime.shared.keptStateCount))
    }
    expect(opened == 24, "each drawn menu opens and closes by its row (\(opened) of 24)")
    let first = counts[1], last = counts[counts.count - 1]
    expect(last.owners <= first.owners && last.states <= first.states,
           "the views kept and their states stay as many, however many distinct menus were opened (owners \(counts.map(\.owners)), states \(counts.map(\.states)))")

    Runtime.shared.installRootView {
        VStack {
            Menu { Button("Share") {} } label: { HStack { Text("More"); Text("Options") } }
            Menu("Sort") { Button("By name") {} }.menuStyle(.button).menuIndicator(.hidden)
        }
    }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    settle()
    guard let tree = drawing.lastTree else { return expect(false, "drawn menu labels render") }
    let labels = HostFrame(tree)
    expect(!labels.shows("▾"), "automatic and hidden indicators leave the menu label alone")
    expect(labels.tap("Options"), "the entire custom menu label opens the menu")
    settle()
    expect(drawing.layers.last.map { HostFrame($0).tap("Share") } == true, "the custom menu retains its rows")
    settle()
}

// MARK: - A class's state

nonisolated(unsafe) var classStateWrite: (@MainActor () -> Void)?

/// A view that is a class (Apple's SwiftUI wants structs): its fields can't
/// be read in place, so its state gets no location. (Its storage written by
/// hand: the `@State` macro, as Apple's, expands to a `nonmutating` setter,
/// which a class can't have.)
final class ClassStateView: View {
    var _count = State(wrappedValue: 0)
    var body: some View {
        let count = _count
        let _ = (classStateWrite = { count.wrappedValue += 1 })
        Text("Class count \(count.wrappedValue)")
    }
}

struct ClassStateScreen: View {
    var body: some View {
        VStack {
            Text("Class")
            ClassStateView()
        }
    }
}

/// A class's `@State` can't be kept: the runtime says so once for the type,
/// and the view shows its initial value without failing.
@MainActor
func checkClassState(_ mock: MockRenderer) {
    func settle() { var n = 0; while Runtime.shared.wantsFrame && n < 40 { Runtime.shared.renderFrame(); n += 1 } }
    hostLogs = []
    Runtime.shared.installRootView { ClassStateScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    settle()
    for _ in 0..<3 {
        classStateWrite?()
        Runtime.shared.setNeedsRender()
        settle()
    }
    expect(findTextInTree(Runtime.shared.retainedTree!, "Class count 0"), "a class's state shows its initial value")
    let said = hostLogs.filter { $0.contains("ClassStateView's @State can't be kept") }
    expect(said.count == 1, "a class's state that can't be kept is said once (\(said))")
}


// MARK: - The wire format, by hand

nonisolated(unsafe) var wireChecked = (trees: 0, patches: 0)

/// The encoder writes tree.proto by hand and the reader reads it by hand
/// (TreeEncoder.swift, TreeReader.swift): the bytes are SwiftProtobuf's own
/// for the same message (parsed and written again, they come out the same),
/// and the reader reads them as SwiftProtobuf's parse, mapped field by field,
/// reads them. Every tree and patch the checks encode is held to this.
func checkWireBytes(tree bytes: [UInt8]) {
    wireChecked.trees += 1
    guard let wire = try? Wire_Node(serializedBytes: bytes) else { return expect(false, "a tree's bytes parse as a Node") }
    let again: [UInt8] = (try? wire.serializedBytes()) ?? []
    if again != bytes { expect(false, "a tree's bytes are SwiftProtobuf's (\(bytes.count) bytes, SwiftProtobuf's \(again.count))") }
    let read = try? IsoFlat_Node(treeBytes: bytes)
    if read.map({ String(describing: $0) }) != String(describing: IsoFlat_Node(wire)) {
        expect(false, "the reader reads a tree as SwiftProtobuf's parse does")
    }
}

func checkWireBytes(patch bytes: [UInt8]) {
    wireChecked.patches += 1
    guard let wire = try? Wire_Patch(serializedBytes: bytes) else { return expect(false, "a patch's bytes parse as a Patch") }
    let again: [UInt8] = (try? wire.serializedBytes()) ?? []
    if again != bytes { expect(false, "a patch's bytes are SwiftProtobuf's (\(bytes.count) bytes, SwiftProtobuf's \(again.count))") }
    let read = try? IsoFlat_Patch(patchBytes: bytes)
    let expected = wire.ops.map { op -> String in
        var parsed = String(describing: op.path) + "|" + String(describing: op.attrsOnly) + "|" + String(describing: op.order)
        parsed += "|" + String(describing: op.reorder) + "|" + (op.hasNode ? String(describing: IsoFlat_Node(op.node)) : "-")
        return parsed + "|" + op.inserts.map { String(describing: IsoFlat_Node($0)) }.joined(separator: ",")
    }
    let got = read?.ops.map { op -> String in
        var parsed = String(describing: op.path ?? "") + "|" + String(describing: op.attrsOnly) + "|" + String(describing: op.order)
        parsed += "|" + String(describing: op.hasOrder) + "|" + (op.node.map { String(describing: $0) } ?? "-")
        return parsed + "|" + op.inserts.map { String(describing: $0) }.joined(separator: ",")
    }
    if got != expected { expect(false, "the reader reads a patch as SwiftProtobuf's parse does") }
}
