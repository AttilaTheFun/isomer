// Two roots in one process (docs/roadmap.md, "Several features in one
// runtime: a root per feature"): each builds its own view with its own
// state, renderer and host; an event in one changes only it; and a model
// both observe, changed outside either root's call, rebuilds both. A third
// root's renderer of another kind (drawn navigation) leaves root 0's trees
// as they were, and once that root is let go a model only it observed
// redraws no other root in its place.

import Combine
import Foundation
import Observation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)

final class TwoRootsModel: ObservableObject {
    @Published var value = 0
}

/// A model only the third root's view observes (an `@Observable` one: its
/// observation stays registered with the model, not the root, until it
/// changes).
@available(macOS 14.0, iOS 17.0, *)
@Observable final class LoneRootModel {
    var value = 0
}

@available(macOS 14.0, iOS 17.0, *)
struct LoneRootScreen: View {
    let model: LoneRootModel
    var body: some View { Text("C sees \(model.value)") }
}

/// A renderer that draws its own navigation chrome.
final class DrawnNavigationMockRenderer: TreeRenderer {
    private(set) var lastTree: RenderNode?
    var semanticNavigation: Bool { false }
    func render(tree: RenderNode) { lastTree = tree }
}

struct TwoRootsScreen: View {
    let name: String
    @ObservedObject var model: TwoRootsModel
    @State private var count = 0

    var body: some View {
        VStack {
            Text("\(name) \(count)")
            Button("Add") { count += 1 }
            Text("\(name) sees \(model.value)")
        }
    }
}

@MainActor
func checkTwoRoots(_ mock: MockRenderer) {
    let model = TwoRootsModel()
    // Root 0: the first feature's.
    let host = StubHost()
    Runtime.shared.installRootView { TwoRootsScreen(name: "A", model: model) }
    Runtime.shared.start(host: host, width: 320, height: 480)
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    // A second root, with a renderer of its own, current while it is called.
    let second = Runtime()
    let secondMock = MockRenderer()
    Runtime.run(in: second) {
        Renderer.bind(secondMock)
        second.installRootView { TwoRootsScreen(name: "B", model: model) }
        second.start(host: StubHost(), width: 320, height: 480)
        second.setNeedsRender()
        second.renderFrame()
    }
    expect((Renderer.current as AnyObject) === mock, "root 0 keeps its renderer when another root binds one")
    expect(findTextInTree(mock.lastTree!, "A 0") && !findTextInTree(mock.lastTree!, "B 0"),
           "root 0 draws its own view")
    guard let secondTree = secondMock.lastTree else {
        expect(false, "the second root drew a frame to its own renderer")
        return
    }
    expect(findTextInTree(secondTree, "B 0") && !findTextInTree(secondTree, "A 0"),
           "the second root draws its own view")

    // The second root's button: its state changes, root 0's doesn't.
    let encoder = FlatTreeEncoder()
    _ = encoder.encode(root: secondTree)
    guard let tap = encoder.handlers.keys.filter({ $0.hasSuffix(".tap") }).sorted().first else {
        expect(false, "the second root's button is a tap target")
        return
    }
    Runtime.run(in: second) {
        second.installTreeHandlers(encoder.handlers)
        second.hostViewEvent(id: tap, value: "")
        second.renderFrame()
    }
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    expect(findTextInTree(secondMock.lastTree!, "B 1"), "the second root's state changed")
    expect(findTextInTree(mock.lastTree!, "A 0") && !findTextInTree(mock.lastTree!, "A 1"),
           "root 0's state did not")

    // A GPU view may send a tap synchronously to the compiled app. The
    // decoded tree and the app share code, but have distinct current roots.
    let appEncoder = FlatTreeEncoder()
    _ = appEncoder.encode(root: mock.lastTree!)
    guard let appTap = appEncoder.handlers.keys.first(where: { $0.hasSuffix(".tap") }) else {
        expect(false, "the compiled app has a button")
        return
    }
    Runtime.shared.installTreeHandlers(appEncoder.handlers)
    Runtime.run(in: second) {
        Runtime.run(in: .primary) {
            Runtime.shared.hostViewEvent(id: appTap, value: "")
            Runtime.shared.renderFrame()
        }
        expect(Runtime.shared === second && (Renderer.current as AnyObject) === secondMock,
               "returning from an app event restores the drawing root")
        Runtime.shared.renderFrame()
    }
    expect(findTextInTree(mock.lastTree!, "A 1") && findTextInTree(secondMock.lastTree!, "B 1"),
           "a nested event updates only its destination")

    // A model both observe, changed outside either root's call: each root's
    // view rebuilds (each observation keeps the root that made it).
    model.value = 3
    Runtime.shared.renderFrame()
    Runtime.run(in: second) { second.renderFrame() }
    expect(findTextInTree(mock.lastTree!, "A sees 3"), "root 0's view saw the model change")
    expect(findTextInTree(secondMock.lastTree!, "B sees 3"), "the second root's view saw it too")

    // A third root, with a renderer that draws its own navigation, observing
    // a model no other root does. Root 0's trees stay built for its own
    // renderer's navigation.
    guard #available(macOS 14.0, iOS 17.0, *) else { return }
    let lone = LoneRootModel()
    weak var gone: Runtime?
    do {
        let third = Runtime()
        gone = third
        Runtime.run(in: third) {
            Renderer.bind(DrawnNavigationMockRenderer())
            expect(!Renderer.hostRendersNavigation, "the third root's trees are built for drawn navigation")
            third.installRootView { LoneRootScreen(model: lone) }
            third.start(host: StubHost(), width: 320, height: 480)
            third.setNeedsRender()
            third.renderFrame()
        }
        expect(Renderer.hostRendersNavigation, "root 0's stay built for semantic navigation")
        Runtime.run(in: third) { third.shutdown() }
    }
    // Let go (its feature stopped): the model's next change has no view to
    // redraw, and asks root 0 for no frame in its place.
    expect(gone == nil, "a root let go is freed")
    Runtime.shared.renderFrame()
    let asked = host.scheduledRenders
    lone.value = 1
    expect(host.scheduledRenders == asked, "a change seen only by a root that is gone asks root 0 for no frame")
}

// MARK: Scenes by id

/// An app of two window groups: the main one, and one a host shows by its id.
struct TwoScenesApp: App {
    var body: some Scene {
        WindowGroup { Text("Main scene") }
        WindowGroup("**Detail**", id: "detail") { Text("Detail scene") }
    }
}

/// An app of one scene, as every app before SceneBuilder.
/// (Its title is a literal: the marks are no part of it, LiteralTitles.swift.)
struct OneSceneApp: App {
    var body: some Scene {
        WindowGroup("**One**") { Text("Only scene") }
    }
}

/// What a root of its own draws for `make`.
@MainActor
func drawnByOwnRoot(_ make: @escaping () -> any View) -> RenderNode? {
    let root = Runtime()
    let mock = MockRenderer()
    Runtime.run(in: root) {
        Renderer.bind(mock)
        root.installRootView(make)
        root.start(host: StubHost(), width: 320, height: 480)
        root.setNeedsRender()
        root.renderFrame()
    }
    return mock.lastTree
}

@MainActor
func checkScenesByID(_ mock: MockRenderer) {
    let app = Runtime()
    Runtime.run(in: app) { app.installApp(TwoScenesApp()) }
    let detail = app.sceneRootView(id: "detail")
    let unknown = app.sceneRootView(id: "elsewhere")
    expect(detail?.title == "Detail", "a window group by its id (got \(detail?.title ?? "none"))")
    expect(unknown?.title == "", "an id no window group has: the app's first (got \(unknown?.title ?? "none"))")
    if let detail, let tree = drawnByOwnRoot(detail.make) {
        expect(findTextInTree(tree, "Detail scene") && !findTextInTree(tree, "Main scene"), "the detail scene's root draws its view")
    } else {
        expect(false, "the detail scene drew a frame")
    }
    if let unknown, let tree = drawnByOwnRoot(unknown.make) {
        expect(findTextInTree(tree, "Main scene"), "another id's root draws the app's first scene")
    } else {
        expect(false, "the first scene drew a frame")
    }

    // One scene: as before SceneBuilder, the app's root and its title.
    let single = Runtime()
    Runtime.run(in: single) { single.installApp(OneSceneApp()) }
    expect(single.windowTitle == "One", "one window group's title (got \(single.windowTitle))")
    expect(single.sceneRootView(id: "any")?.title == "One", "any id shows the one scene")
}

/// A root beside another (a scene by key) names its handlers with a prefix
/// of its own, so a host can route each event to its root, and the same
/// view in two roots has handlers that never meet.
@MainActor
func checkHandlePrefix(_ mock: MockRenderer) {
    var trees: [RenderNode] = []
    for _ in 0..<2 {
        if let tree = drawnByOwnRoot({ TwoRootsScreen(name: "P", model: TwoRootsModel()) }) { trees.append(tree) }
    }
    guard trees.count == 2 else {
        expect(false, "both roots drew a frame")
        return
    }
    let plain = FlatTreeEncoder()
    _ = plain.encode(root: trees[0])
    let prefixed = FlatTreeEncoder()
    prefixed.handlePrefix = "s1_"
    _ = prefixed.encode(root: trees[1])
    let plainTaps = plain.handlers.keys.filter { $0.hasSuffix(".tap") }
    let prefixedTaps = prefixed.handlers.keys.filter { $0.hasSuffix(".tap") }
    expect(!plainTaps.isEmpty && plainTaps.allSatisfy { $0.hasPrefix("n") }, "the process's root's ids as before (got \(plainTaps))")
    expect(!prefixedTaps.isEmpty && prefixedTaps.allSatisfy { $0.hasPrefix("s1_n") }, "a scene's ids carry its prefix (got \(prefixedTaps))")
    expect(Set(plainTaps).isDisjoint(with: prefixedTaps), "the same view's handlers in two roots never meet")
}

// MARK: A forgotten scene keeps nothing

/// A model a scene's view makes, remembered weakly where it was made last.
final class ForgetProbeModel: ObservableObject {
    @Published var value = 0
    nonisolated(unsafe) static weak var last: ForgetProbeModel?

    init() { Self.last = self }
}

struct ForgetProbeScreen: View {
    @StateObject private var model = ForgetProbeModel()
    @State private var count = 0

    var body: some View {
        VStack {
            Text("forget \(count) \(model.value)")
            Button("Add") {
                count += 1
                model.value += 1
            }
        }
    }
}

/// A scene by key, forgotten (KeyedScenes.forget): nothing keeps its root,
/// nor what its views made, so a host making and forgetting scenes (a tab
/// each) doesn't grow.
@MainActor
func checkForgottenSceneIsReleased(_ mock: MockRenderer) {
    Runtime.shared.installRootView { ForgetProbeScreen() }
    weak var root: Runtime?
    weak var model: ForgetProbeModel?
    do {
        let sceneMock = MockRenderer()
        ForgetProbeModel.last = nil
        guard let scene = KeyedScenes.make("forget-probe", start: { scene, rootView in
            Renderer.bind(sceneMock)
            scene.root.installRootView(rootView)
            scene.root.start(host: StubHost(), width: 320, height: 480)
            scene.root.setNeedsRender()
            scene.root.renderFrame()
        }) else {
            expect(false, "a scene by key is made once the process's root has a view")
            return
        }
        root = scene.root
        model = ForgetProbeModel.last
        expect(model != nil, "the scene's view made its model")
        expect(sceneMock.lastTree.map { findTextInTree($0, "forget 0 0") } ?? false, "the scene drew its own view")
        expect(KeyedScenes.scene(forHandle: scene.prefix + "nabc")?.key == "forget-probe", "its handler ids find it")
        expect(KeyedScenes.scene(forHandle: "nabc") == nil, "the process's root's ids find no scene")
        KeyedScenes.forget("forget-probe")
    }
    expect(KeyedScenes.scene("forget-probe") == nil, "a forgotten scene is gone from the scenes")
    expect(root == nil, "nothing keeps a forgotten scene's root")
    expect(model == nil, "nor a model its view made")
}
