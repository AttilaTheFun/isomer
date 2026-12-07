// Two roots in one process (docs/roadmap.md, "Several features in one
// runtime: a root per feature"): each builds its own view with its own
// state, renderer and host; an event in one changes only it; and a model
// both observe, changed outside either root's call, rebuilds both.

import Combine
import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)

final class TwoRootsModel: ObservableObject {
    @Published var value = 0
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
    Runtime.shared.installRootView { TwoRootsScreen(name: "A", model: model) }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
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

    // A model both observe, changed outside either root's call: each root's
    // view rebuilds (each observation keeps the root that made it).
    model.value = 3
    Runtime.shared.renderFrame()
    Runtime.run(in: second) { second.renderFrame() }
    expect(findTextInTree(mock.lastTree!, "A sees 3"), "root 0's view saw the model change")
    expect(findTextInTree(secondMock.lastTree!, "B sees 3"), "the second root's view saw it too")
}
