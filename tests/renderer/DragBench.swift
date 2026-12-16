// What a frame costs while a view is dragged or animated, measured: a
// horizontally paged row of cards over a full-screen host view (a GL
// surface), each card a stack of text, an icon, a shape background and five
// buttons in an app's own `ButtonStyle`, positioned by hand (`.frame`,
// `.scaleEffect`, `.opacity`, `.offset`) and dragged with a
// `.highPriorityGesture(DragGesture(…))` whose `onChanged` writes one
// `@State`. The cards take only an `Equatable` model, which a drag doesn't
// change.
//
// Each drag frame writes that state once and renders; the counts are what
// the frame did: card bodies evaluated, buttons built, composite views
// built, nodes the encoder flattened and cached subtrees it replayed, nodes
// diffed, patch ops and bytes, and the Swift side's time. The same with a
// thousand-row list beside the cards, and with a long-running
// `withAnimation` of the cards' offset. The checks lock in that a frame's
// cost follows what changed (the cards' own placement), not the tree.

import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

nonisolated(unsafe) var dragCardBodies = 0
nonisolated(unsafe) var dragStyleBodies = 0
nonisolated(unsafe) var dragPagerBodies = 0
nonisolated(unsafe) var dragRowBodies = 0
nonisolated(unsafe) var dragSet: ((CGFloat) -> Void)?
nonisolated(unsafe) var dragAnimate: ((CGFloat) -> Void)?
nonisolated(unsafe) var dragStyleTint = Color.blue
nonisolated(unsafe) var dragModels: [DragCardModel] = (0..<6).map {
    DragCardModel(id: $0, title: "Card \($0)", symbol: "star")
}
nonisolated(unsafe) var dragListRows = 0
nonisolated(unsafe) var dragAccent = Color.orange
nonisolated(unsafe) var dragCardTaps: [Int: () -> Void] = [:]

struct DragCardModel: Equatable {
    let id: Int
    var title: String
    var symbol: String
}

/// An app's button style, with an input of its own.
struct DragCardButtonStyle: ButtonStyle {
    var tint: Color
    func makeBody(configuration: Configuration) -> some View {
        dragStyleBodies += 1
        return configuration.label
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 8).fill(tint))
    }
}

/// The card: its model alone, and a counter of its own.
struct DragCard: View {
    let model: DragCardModel
    @State private var taps = 0
    var body: some View {
        dragCardBodies += 1
        dragCardTaps[model.id] = { taps += 1 }
        return VStack(spacing: 8) {
            Text(model.title)
            Text("taps \(taps)")
            Image(systemName: model.symbol)
            ForEach(0..<5, id: \.self) { index in
                Button("Action \(index)") {}
            }
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.white))
    }
}

/// The full-screen surface behind the cards.
struct DragSurface: PlatformViewRepresentable {
    var kind: String { "metal" }
    var value: String { "" }
    func onValueChanged(_ value: String) {}
}

/// The row of cards, placed by the drag.
struct DragPager: View {
    @State private var horizontalDrag: CGFloat = 0
    var body: some View {
        dragPagerBodies += 1
        dragSet = { horizontalDrag = $0 }
        dragAnimate = { value in withAnimation(.linear(duration: 1)) { horizontalDrag = value } }
        return ZStack {
            DragSurface()
            ForEach(dragModels, id: \.id) { model in
                card(model)
            }
        }
    }

    func card(_ model: DragCardModel) -> some View {
        let x = CGFloat(model.id) * 300 + horizontalDrag
        let distance = min(abs(x) / 300, 1)
        return DragCard(model: model)
            .buttonStyle(DragCardButtonStyle(tint: dragStyleTint))
            .frame(width: 280, height: 400)
            .scaleEffect(1 - 0.1 * distance)
            .opacity(1 - 0.5 * distance)
            .offset(x: x)
            .highPriorityGesture(DragGesture(coordinateSpace: .global).onChanged { value in
                horizontalDrag = value.translation.width
            })
    }
}

struct DragListRow: View {
    let index: Int
    var body: some View {
        dragRowBodies += 1
        return HStack {
            Text("Row \(index)")
            Spacer()
            Text("detail")
        }
    }
}

struct DragRoot: View {
    let rows: Int
    var body: some View {
        ZStack {
            if rows > 0 {
                List(0..<rows, id: \.self) { index in
                    DragListRow(index: index)
                }
            }
            DragPager()
        }
        .tint(dragAccent)
    }
}

/// What one frame did.
struct DragFrameCost: CustomStringConvertible {
    var cardBodies = 0
    var buttonBuilds = 0
    var pagerBodies = 0
    var rowBodies = 0
    var built = 0
    var flattened = 0
    var replayed = 0
    var diffed = 0
    var ops = 0
    var bytes = 0
    var micros = 0
    var kind = ""
    var encoded = ""

    var description: String {
        "\(kind) | encoded \(encoded) | card bodies \(cardBodies) | buttons built \(buttonBuilds) | pager bodies \(pagerBodies) | row bodies \(rowBodies) | composites built \(built) | flattened \(flattened) | replayed \(replayed) | diffed \(diffed) | ops \(ops) | bytes \(bytes) | \(micros) µs"
    }
}

@MainActor
private func measureDragFrame(_ mock: MockRenderer, _ encoder: FlatTreeEncoder, _ root: inout PatchNode?,
                              check: Bool = true, _ change: () -> Void) -> DragFrameCost {
    let cards = dragCardBodies, styles = dragStyleBodies, pagers = dragPagerBodies, rows = dragRowBodies
    let clock = ContinuousClock()
    let start = clock.now
    change()
    Runtime.shared.renderFrame()
    let bytes = encoder.encodePatch(root: mock.lastTree!)
    let elapsed = clock.now - start
    let stats = Runtime.shared.frameStats
    var cost = DragFrameCost()
    cost.cardBodies = dragCardBodies - cards
    cost.buttonBuilds = dragStyleBodies - styles
    cost.pagerBodies = dragPagerBodies - pagers
    cost.rowBodies = dragRowBodies - rows
    cost.built = stats.built
    cost.flattened = encoder.lastPassFlattened
    cost.replayed = encoder.lastPassReplayed
    cost.diffed = encoder.diffedNodes
    cost.bytes = bytes.count
    cost.kind = stats.kind.rawValue + (stats.detail.isEmpty ? "" : " (\(stats.detail))")
    cost.micros = Int(elapsed.components.seconds * 1_000_000 + elapsed.components.attoseconds / 1_000_000_000_000)
    cost.encoded = encoder.incrementalRefusal.map { "whole: " + $0 } ?? "from changes"
    cost.ops = applyPatch(bytes, into: &root)
    if check {
        expect(describeTree(root!) == fullDescribe(mock.lastTree!), "drag frame: applied patch == full encode")
    }
    return cost
}

/// The median of each count over the frames.
private func typical(_ costs: [DragFrameCost]) -> DragFrameCost {
    func median(_ values: [Int]) -> Int { values.sorted()[values.count / 2] }
    var cost = DragFrameCost()
    cost.cardBodies = median(costs.map(\.cardBodies))
    cost.buttonBuilds = median(costs.map(\.buttonBuilds))
    cost.pagerBodies = median(costs.map(\.pagerBodies))
    cost.rowBodies = median(costs.map(\.rowBodies))
    cost.built = median(costs.map(\.built))
    cost.flattened = median(costs.map(\.flattened))
    cost.replayed = median(costs.map(\.replayed))
    cost.diffed = median(costs.map(\.diffed))
    cost.ops = median(costs.map(\.ops))
    cost.bytes = median(costs.map(\.bytes))
    cost.micros = median(costs.map(\.micros))
    cost.kind = costs.last?.kind ?? ""
    cost.encoded = costs.last?.encoded ?? ""
    return cost
}

/// The bench: drag frames over the cards alone, then beside a thousand-row
/// list, then a long-running animation; and the changes inside a card that
/// must still rebuild it (and only it).
@MainActor
func checkDragFrames(_ mock: MockRenderer) {
    let verifying = Runtime.shared.verifyPartialFrames
    defer {
        Runtime.shared.verifyPartialFrames = verifying
        stubHostNow = 0
    }
    Runtime.shared.verifyPartialFrames = false
    for rows in [0, 1000] {
        stubHostNow = 0
        Runtime.shared.installRootView { DragRoot(rows: rows) }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        let encoder = FlatTreeEncoder()
        // Timed: not checked against a whole pass (the cards' changes are,
        // below).
        encoder.verifyIncremental = false
        var root: PatchNode?
        _ = applyPatch(encoder.encodePatch(root: mock.lastTree!), into: &root)
        let label = rows == 0 ? "drag" : "drag beside \(rows) rows"
        func count(_ node: PatchNode) -> Int { 1 + node.children.reduce(0) { $0 + count($1) } }
        let whole = count(root!)
        var costs: [DragFrameCost] = []
        for step in 1...20 {
            stubHostNow += 0.016
            costs.append(measureDragFrame(mock, encoder, &root) { dragSet?(CGFloat(-7 * step)) })
        }
        let cost = typical(costs)
        print("[bench] \(label) (tree \(whole) nodes): \(cost)")
        let cards = dragModels.count
        expect(cost.cardBodies == 0, "\(label): no card body runs (\(cost.cardBodies))")
        expect(cost.buttonBuilds == 0, "\(label): no button in a card is built (\(cost.buttonBuilds))")
        expect(cost.rowBodies == 0, "\(label): no list row is built (\(cost.rowBodies))")
        expect(cost.built <= 1, "\(label): only the pager is built (\(cost.built))")
        // Each card's wrapping nodes (gesture, offset, opacity, scale), the
        // pager's stack and the path to it: not the cards' insides, nor the
        // list's rows.
        expect(cost.flattened <= 6 * cards + 12, "\(label): flattened O(cards), not O(tree) (\(cost.flattened) of \(whole))")
        expect(cost.diffed <= 6 * cards + 12, "\(label): diffed O(cards), not O(tree) (\(cost.diffed) of \(whole))")
        expect(cost.ops <= 4 * cards, "\(label): the cards' placement alone ships (\(cost.ops) ops)")
        expect(cost.bytes < 100 * cards, "\(label): a small patch (\(cost.bytes) bytes)")

        // A long-running animation of the same value: each frame moves the
        // cards, nothing is built.
        stubHostNow += 0.016
        _ = measureDragFrame(mock, encoder, &root) { dragAnimate?(-600) }
        var animated: [DragFrameCost] = []
        for _ in 1...10 {
            stubHostNow += 0.05
            animated.append(measureDragFrame(mock, encoder, &root) {})
        }
        let animation = typical(animated)
        print("[bench] \(label), animated: \(animation)")
        expect(animation.cardBodies == 0 && animation.buttonBuilds == 0 && animation.rowBodies == 0,
               "\(label), animated: no card, button or row is built (\(animation))")
        expect(animation.ops > 0, "\(label), animated: the cards move")
        expect(animation.diffed <= 6 * cards + 12, "\(label), animated: diffed O(cards) (\(animation.diffed) of \(whole))")
        // Let it end.
        for _ in 1...30 {
            stubHostNow += 0.05
            _ = measureDragFrame(mock, encoder, &root, check: false) {}
        }
        _ = measureDragFrame(mock, encoder, &root) {}
    }
    checkDragCardChanges(mock)
}

/// The cards' "taps" texts, in tree order.
@MainActor
private func dragTapsTexts(_ node: RenderNode) -> [String] {
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: node))
    return flatNodes(getRoot(byteBuffer: &buffer) as IsoFlat_Node) { $0.v?.hasPrefix("taps ") == true }.compactMap(\.v)
}

/// What does change a card still rebuilds it: exactly that card for its own
/// model or state, every card for the environment or the button style's
/// inputs.
@MainActor
private func checkDragCardChanges(_ mock: MockRenderer) {
    for verify in [false, true] {
        Runtime.shared.verifyPartialFrames = verify
        let label = verify ? " (checked against a whole build)" : ""
        dragModels = (0..<6).map { DragCardModel(id: $0, title: "Card \($0)", symbol: "star") }
        dragStyleTint = .blue
        dragAccent = .orange
        Runtime.shared.installRootView { DragRoot(rows: 0) }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        let encoder = FlatTreeEncoder()
        var root: PatchNode?
        _ = applyPatch(encoder.encodePatch(root: mock.lastTree!), into: &root)
        let mismatches = Runtime.shared.partialMismatches

        var cost = measureDragFrame(mock, encoder, &root) {
            dragModels[2].title = "Renamed"
            dragSet?(-3)
        }
        if !verify { expect(cost.cardBodies == 1 && cost.buttonBuilds == 5, "a card's model changes\(label): that card alone is built (\(cost))") }
        expect(findTextInTree(mock.lastTree!, "Renamed"), "a card's model changes\(label): it shows")

        let taps = dragTapsTexts(mock.lastTree!)
        cost = measureDragFrame(mock, encoder, &root) { dragCardTaps[4]?() }
        if !verify { expect(cost.cardBodies == 1 && cost.pagerBodies == 0, "a card's own state changes\(label): that card alone is built (\(cost))") }
        let tapped = dragTapsTexts(mock.lastTree!)
        expect(tapped != taps && tapped.filter { !taps.contains($0) }.count == 1,
               "a card's own state changes\(label): it shows (\(taps) to \(tapped))")
        // Dragged again: the cards (the tapped one too) are reused. (The
        // first frame is encoded whole: the pager's kept flattening went
        // with the card changed inside it.)
        for step in 1...3 {
            cost = measureDragFrame(mock, encoder, &root) { dragSet?(CGFloat(-10 * step)) }
            if !verify {
                expect(cost.cardBodies == 0 && (step == 1 || cost.encoded == "from changes"),
                       "dragged after a tap\(label): no card is built (\(cost))")
            }
        }

        cost = measureDragFrame(mock, encoder, &root) {
            dragStyleTint = .red
            dragSet?(-4)
        }
        if !verify { expect(cost.cardBodies == 6 && cost.buttonBuilds == 30, "the button style's input changes\(label): every card is built (\(cost))") }

        cost = measureDragFrame(mock, encoder, &root) {
            dragAccent = .purple
            Runtime.shared.setNeedsRender()
        }
        if !verify { expect(cost.cardBodies == 6, "the environment changes\(label): every card is built (\(cost))") }
        expect(Runtime.shared.partialMismatches == mismatches, "card changes\(label): frames built in place match whole builds")
        expect(encoder.incrementalMismatches == 0, "card changes\(label): patches from the changes match whole passes")
    }
    dragModels = (0..<6).map { DragCardModel(id: $0, title: "Card \($0)", symbol: "star") }
    dragStyleTint = .blue
    dragAccent = .orange
}

// MARK: - `.equatable()`

nonisolated(unsafe) var equatableTileBodies = 0
nonisolated(unsafe) var equatableNoise = 0
nonisolated(unsafe) var equatableTitle = "Tile"
nonisolated(unsafe) var equatableTick: Binding<Int>?

/// A view whose `==` leaves out one of its inputs.
struct EquatableTile: View, Equatable {
    let title: String
    let noise: Int
    nonisolated static func == (a: EquatableTile, b: EquatableTile) -> Bool { a.title == b.title }
    var body: some View {
        equatableTileBodies += 1
        return Text(title)
    }
}

struct EquatableScreen: View {
    @State private var tick = 0
    var body: some View {
        equatableTick = $tick
        return VStack {
            Text("tick \(tick)")
            // Compared field by field (its fields are all cheap to compare):
            // the noise rebuilds it.
            EquatableTile(title: equatableTitle, noise: equatableNoise)
            // Compared by its `==`: the noise doesn't.
            EquatableTile(title: equatableTitle, noise: equatableNoise).equatable()
        }
    }
}

/// `.equatable()` compares a view by its `==`, as SwiftUI's does; without
/// it, a view whose fields can all be compared is compared field by field.
@MainActor
func checkEquatableViews(_ mock: MockRenderer) {
    let verifying = Runtime.shared.verifyPartialFrames
    Runtime.shared.verifyPartialFrames = false
    defer { Runtime.shared.verifyPartialFrames = verifying }
    equatableTitle = "Tile"
    Runtime.shared.installRootView { VStack { EquatableScreen() } }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    var before = equatableTileBodies
    equatableNoise += 1
    equatableTick?.wrappedValue += 1
    Runtime.shared.renderFrame()
    expect(equatableTileBodies - before == 1,
           "the noise rebuilds the plain tile, not the equatable one (\(equatableTileBodies - before))")
    before = equatableTileBodies
    equatableTitle = "Renamed"
    equatableTick?.wrappedValue += 1
    Runtime.shared.renderFrame()
    expect(equatableTileBodies - before >= 2, "a change its `==` sees rebuilds both (\(equatableTileBodies - before))")
    expect(findTextInTree(mock.lastTree!, "Renamed"), "the equatable tile shows its new title")
}
