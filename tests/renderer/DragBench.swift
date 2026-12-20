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
#if canImport(Glibc)
import Glibc
#endif
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

// MARK: - Counting the Swift runtime's retains, releases and allocations

/// The Swift runtime's own hooks (the entry points Instruments swizzles):
/// each retain, release and object allocation counted while `counting`.
typealias _ARCRetain = @convention(c) (UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
typealias _ARCRetainN = @convention(c) (UnsafeMutableRawPointer?, UInt32) -> UnsafeMutableRawPointer?
typealias _ARCRelease = @convention(c) (UnsafeMutableRawPointer?) -> Void
typealias _ARCReleaseN = @convention(c) (UnsafeMutableRawPointer?, UInt32) -> Void
typealias _ARCAlloc = @convention(c) (UnsafeRawPointer?, Int, Int) -> UnsafeMutableRawPointer?
nonisolated(unsafe) var arcRetains = 0
nonisolated(unsafe) var arcReleases = 0
nonisolated(unsafe) var arcAllocations = 0
nonisolated(unsafe) var arcOriginalRetain: _ARCRetain?
nonisolated(unsafe) var arcOriginalRetainN: _ARCRetainN?
nonisolated(unsafe) var arcOriginalRelease: _ARCRelease?
nonisolated(unsafe) var arcOriginalReleaseN: _ARCReleaseN?
nonisolated(unsafe) var arcOriginalAlloc: _ARCAlloc?
nonisolated(unsafe) var arcSwizzleFlag: UnsafeMutablePointer<Bool>?

/// Installs the counters once; false where the runtime's hooks can't be
/// found (a statically linked runtime): the counts are then left out.
func installARCCounters() -> Bool {
    if arcSwizzleFlag != nil { return true }
    func find(_ name: String) -> UnsafeMutableRawPointer? {
        if let handle = dlopen(nil, RTLD_NOW), let found = dlsym(handle, name) { return found }
        return _localSymbol(name)
    }
    guard let flag = find("_swift_enableSwizzlingOfAllocationAndRefCountingFunctions_forInstrumentsOnly"),
          let retain = find("_swift_retain"), let retainN = find("_swift_retain_n"),
          let release = find("_swift_release"), let releaseN = find("_swift_release_n"),
          let alloc = find("_swift_allocObject") else { return false }
    let retainSlot = retain.assumingMemoryBound(to: _ARCRetain.self)
    let retainNSlot = retainN.assumingMemoryBound(to: _ARCRetainN.self)
    let releaseSlot = release.assumingMemoryBound(to: _ARCRelease.self)
    let releaseNSlot = releaseN.assumingMemoryBound(to: _ARCReleaseN.self)
    let allocSlot = alloc.assumingMemoryBound(to: _ARCAlloc.self)
    arcOriginalRetain = retainSlot.pointee
    arcOriginalRetainN = retainNSlot.pointee
    arcOriginalRelease = releaseSlot.pointee
    arcOriginalReleaseN = releaseNSlot.pointee
    arcOriginalAlloc = allocSlot.pointee
    retainSlot.pointee = { object in
        arcRetains &+= 1
        return arcOriginalRetain.unsafelyUnwrapped(object)
    }
    retainNSlot.pointee = { object, n in
        arcRetains &+= Int(n)
        return arcOriginalRetainN.unsafelyUnwrapped(object, n)
    }
    releaseSlot.pointee = { object in
        arcReleases &+= 1
        arcOriginalRelease.unsafelyUnwrapped(object)
    }
    releaseNSlot.pointee = { object, n in
        arcReleases &+= Int(n)
        arcOriginalReleaseN.unsafelyUnwrapped(object, n)
    }
    allocSlot.pointee = { metadata, size, alignMask in
        arcAllocations &+= 1
        return arcOriginalAlloc.unsafelyUnwrapped(metadata, size, alignMask)
    }
    arcSwizzleFlag = flag.assumingMemoryBound(to: Bool.self)
    arcSlots = (retainSlot, retainNSlot, releaseSlot, releaseNSlot, allocSlot)
    arcCounters = (retainSlot.pointee, retainNSlot.pointee, releaseSlot.pointee, releaseNSlot.pointee, allocSlot.pointee)
    arcRestore()
    return true
}

nonisolated(unsafe) var arcSlots: (UnsafeMutablePointer<_ARCRetain>, UnsafeMutablePointer<_ARCRetainN>,
                                   UnsafeMutablePointer<_ARCRelease>, UnsafeMutablePointer<_ARCReleaseN>,
                                   UnsafeMutablePointer<_ARCAlloc>)?
nonisolated(unsafe) var arcCounters: (_ARCRetain, _ARCRetainN, _ARCRelease, _ARCReleaseN, _ARCAlloc)?

/// The runtime's own entry points back (counting slows every retain).
func arcRestore() {
    guard let slots = arcSlots else { return }
    slots.0.pointee = arcOriginalRetain!
    slots.1.pointee = arcOriginalRetainN!
    slots.2.pointee = arcOriginalRelease!
    slots.3.pointee = arcOriginalReleaseN!
    slots.4.pointee = arcOriginalAlloc!
}

func arcInstall() {
    guard let slots = arcSlots, let counters = arcCounters else { return }
    slots.0.pointee = counters.0
    slots.1.pointee = counters.1
    slots.2.pointee = counters.2
    slots.3.pointee = counters.3
    slots.4.pointee = counters.4
}

#if os(Linux)
/// The address of a symbol of the program's own (a statically linked Swift
/// runtime's hooks are local symbols, which `dlsym` doesn't see): read from
/// the program's ELF symbol table, moved by where the program was loaded.
func _localSymbol(_ name: String) -> UnsafeMutableRawPointer? {
    if _elfSymbols == nil { _elfSymbols = _readELFSymbols() }
    guard let value = _elfSymbols?[name], let bias = _programLoadBias() else { return nil }
    return UnsafeMutableRawPointer(bitPattern: bias + UInt(value))
}

nonisolated(unsafe) private var _elfSymbols: [String: UInt64]?

private func _readELFSymbols() -> [String: UInt64] {
    guard let data = FileManager.default.contents(atPath: "/proc/self/exe"), data.count > 64 else { return [:] }
    let bytes = [UInt8](data)
    func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
    func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
    func u64(_ at: Int) -> UInt64 { UInt64(u32(at)) | UInt64(u32(at + 4)) << 32 }
    // ELF64, little-endian.
    guard bytes[0] == 0x7f, bytes[4] == 2, bytes[5] == 1 else { return [:] }
    _programIsPIE = u16(16) == 3
    let sectionHeaders = Int(u64(0x28))
    let sectionSize = u16(0x3A)
    let sectionCount = u16(0x3C)
    var symtab: (offset: Int, size: Int, entry: Int, link: Int)?
    var sections: [(offset: Int, size: Int)] = []
    for index in 0..<sectionCount {
        let header = sectionHeaders + index * sectionSize
        let type = u32(header + 4)
        let offset = Int(u64(header + 0x18))
        let size = Int(u64(header + 0x20))
        sections.append((offset, size))
        if type == 2 { symtab = (offset, size, Int(u64(header + 0x38)), u32(header + 0x28)) }
    }
    guard let symtab, symtab.entry > 0, symtab.link < sections.count else { return [:] }
    let strings = sections[symtab.link]
    let wanted: Set<String> = ["_swift_enableSwizzlingOfAllocationAndRefCountingFunctions_forInstrumentsOnly",
                               "_swift_retain", "_swift_retain_n", "_swift_release", "_swift_release_n", "_swift_allocObject"]
    var found: [String: UInt64] = [:]
    var at = symtab.offset
    while at + symtab.entry <= symtab.offset + symtab.size {
        let nameOffset = strings.offset + u32(at)
        var end = nameOffset
        while end < bytes.count, bytes[end] != 0 { end += 1 }
        if end - nameOffset < 90, bytes[nameOffset] == UInt8(ascii: "_") {
            let name = String(decoding: bytes[nameOffset..<end], as: UTF8.self)
            if wanted.contains(name) { found[name] = u64(at + 8) }
        }
        at += symtab.entry
    }
    return found
}

/// Where the program itself was loaded: nothing for a fixed-address
/// program; a position-independent one's first mapping of its file
/// (its first segment at address 0, as linkers lay them out).
nonisolated(unsafe) private var _programIsPIE = true
private func _programLoadBias() -> UInt? {
    guard _programIsPIE else { return 0 }
    guard let exe = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe"),
          let maps = try? String(contentsOfFile: "/proc/self/maps", encoding: .utf8) else { return nil }
    for line in maps.split(separator: "\n") {
        let fields = line.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count >= 6, String(fields[5...].joined(separator: " ")) == exe,
              UInt(fields[2], radix: 16) == 0,
              let start = fields[0].split(separator: "-").first.flatMap({ UInt($0, radix: 16) }) else { continue }
        return start
    }
    return nil
}
#else
func _localSymbol(_ name: String) -> UnsafeMutableRawPointer? { nil }
#endif

/// The retains, releases and allocations `body` made.
func countingARC(_ body: () -> Void) -> (retains: Int, releases: Int, allocations: Int)? {
    guard installARCCounters(), let flag = arcSwizzleFlag else {
        body()
        return nil
    }
    let start = (arcRetains, arcReleases, arcAllocations)
    arcInstall()
    flag.pointee = true
    body()
    flag.pointee = false
    arcRestore()
    return (arcRetains - start.0, arcReleases - start.1, arcAllocations - start.2)
}

nonisolated(unsafe) var dragCardBodies = 0
nonisolated(unsafe) var dragEncoderPhases = ""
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
        dragCardView(model, drag: horizontalDrag) { horizontalDrag = $0 }
    }
}

/// A card placed by the drag (the row's, or the root's).
@MainActor
func dragCardView(_ model: DragCardModel, drag: CGFloat, onDrag: @escaping (CGFloat) -> Void) -> some View {
    let x = CGFloat(model.id) * 300 + drag
    let distance = min(abs(x) / 300, 1)
    return DragCard(model: model)
        .buttonStyle(DragCardButtonStyle(tint: dragStyleTint))
        .frame(width: 280, height: 400)
        .scaleEffect(1 - 0.1 * distance)
        .opacity(1 - 0.5 * distance)
        .offset(x: x)
        .highPriorityGesture(DragGesture(coordinateSpace: .global).onChanged { value in
            onDrag(value.translation.width)
        })
}

/// The same row with its state in the root view's own body, beside a
/// thousand-row list: the root's body is evaluated again each frame.
struct DragRootScreen: View {
    @State private var horizontalDrag: CGFloat = 0
    var body: some View {
        dragPagerBodies += 1
        dragSet = { horizontalDrag = $0 }
        dragAnimate = { value in withAnimation(.linear(duration: 1)) { horizontalDrag = value } }
        return ZStack {
            List(0..<1000, id: \.self) { index in
                DragListRow(index: index)
            }
            DragSurface()
            ForEach(dragModels, id: \.id) { model in
                dragCardView(model, drag: horizontalDrag) { horizontalDrag = $0 }
            }
        }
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
    var retains = -1
    var releases = -1
    var allocations = -1
    var encodeRetains = -1
    var encodeAllocations = -1

    var description: String {
        "\(kind) | encoded \(encoded) | card bodies \(cardBodies) | buttons built \(buttonBuilds) | pager bodies \(pagerBodies) | row bodies \(rowBodies) | composites built \(built) | flattened \(flattened) | replayed \(replayed) | diffed \(diffed) | ops \(ops) | bytes \(bytes) | \(micros) µs | retains \(retains) (encoder \(encodeRetains)), releases \(releases), allocations \(allocations) (encoder \(encodeAllocations))"
    }
}

@MainActor
private func measureDragFrame(_ mock: MockRenderer, _ encoder: FlatTreeEncoder, _ root: inout PatchNode?,
                              check: Bool = true, countARC: Bool = false, _ change: () -> Void) -> DragFrameCost {
    let cards = dragCardBodies, styles = dragStyleBodies, pagers = dragPagerBodies, rows = dragRowBodies
    let clock = ContinuousClock()
    let start = clock.now
    var bytes: [UInt8] = []
    var counts: (retains: Int, releases: Int, allocations: Int)?
    var encodeCounts: (retains: Int, releases: Int, allocations: Int)?
    if countARC {
        counts = countingARC {
            change()
            Runtime.shared.renderFrame()
        }
        var phases: [(String, Int)] = []
        var last = 0
        FlatTreeEncoder.phaseProbe = { name in
            phases.append((name, arcRetains - last))
            last = arcRetains
        }
        encodeCounts = countingARC {
            last = arcRetains
            bytes = encoder.encodePatch(root: mock.lastTree!)
        }
        FlatTreeEncoder.phaseProbe = nil
        var merged: [String: Int] = [:]
        for (name, count) in phases { merged[name, default: 0] += count }
        dragEncoderPhases = merged.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
    } else {
        change()
        Runtime.shared.renderFrame()
        bytes = encoder.encodePatch(root: mock.lastTree!)
    }
    let elapsed = clock.now - start
    let stats = Runtime.shared.frameStats
    var cost = DragFrameCost()
    if let counts, let encodeCounts {
        (cost.retains, cost.releases, cost.allocations) = (counts.retains + encodeCounts.retains,
            counts.releases + encodeCounts.releases, counts.allocations + encodeCounts.allocations)
        cost.encodeRetains = encodeCounts.retains
        cost.encodeAllocations = encodeCounts.allocations
    }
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
    cost.encoded = encoder.lastPassKind == .changes ? "from changes"
        : "\(encoder.lastPassKind.rawValue): \(encoder.incrementalRefusal ?? "")"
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
    cost.retains = median(costs.map(\.retains))
    cost.releases = median(costs.map(\.releases))
    cost.allocations = median(costs.map(\.allocations))
    cost.encodeRetains = median(costs.map(\.encodeRetains))
    cost.encodeAllocations = median(costs.map(\.encodeAllocations))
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
    for rows in [0, 1000, -1] {
        stubHostNow = 0
        if rows < 0 {
            Runtime.shared.installRootView { DragRootScreen() }
        } else {
            Runtime.shared.installRootView { DragRoot(rows: rows) }
        }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        let encoder = FlatTreeEncoder()
        // Timed: not checked against a whole pass (the cards' changes are,
        // below).
        encoder.verifyIncremental = false
        var root: PatchNode?
        _ = applyPatch(encoder.encodePatch(root: mock.lastTree!), into: &root)
        let label = rows == 0 ? "drag" : rows < 0 ? "drag, its state in the root view, beside 1000 rows" : "drag beside \(rows) rows"
        func count(_ node: PatchNode) -> Int { 1 + node.children.reduce(0) { $0 + count($1) } }
        let whole = count(root!)
        var costs: [DragFrameCost] = []
        for step in 1...20 {
            stubHostNow += 0.016
            costs.append(measureDragFrame(mock, encoder, &root) { dragSet?(CGFloat(-7 * step)) })
        }
        var cost = typical(costs)
        // The same frames again, the runtime's retains, releases and
        // allocations counted (apart: counting slows them).
        var counted: [DragFrameCost] = []
        for step in 21...30 {
            stubHostNow += 0.016
            counted.append(measureDragFrame(mock, encoder, &root, countARC: true) { dragSet?(CGFloat(-7 * step)) })
        }
        let arc = typical(counted)
        (cost.retains, cost.releases, cost.allocations) = (arc.retains, arc.releases, arc.allocations)
        (cost.encodeRetains, cost.encodeAllocations) = (arc.encodeRetains, arc.encodeAllocations)
        print("[bench] \(label) (tree \(whole) nodes): \(cost)")
        if cost.encodeRetains >= 0, cost.flattened + cost.replayed > 0 {
            print("[bench]   encoder per flattened node: \(cost.encodeRetains / max(1, cost.flattened)) retains, \(cost.encodeAllocations * 10 / max(1, cost.flattened)) allocations per 10 nodes")
        }
        expect(encoder.retainedNodeCount <= whole + 8, "\(label): the store holds the tree, no more (\(encoder.retainedNodeCount) of \(whole))")
        print("[bench]   encoder retains by phase: \(dragEncoderPhases)")
        let cards = dragModels.count
        expect(cost.cardBodies == 0, "\(label): no card body runs (\(cost.cardBodies))")
        expect(cost.buttonBuilds == 0, "\(label): no button in a card is built (\(cost.buttonBuilds))")
        expect(cost.rowBodies == 0, "\(label): no list row is built (\(cost.rowBodies))")
        expect(cost.built <= 1, "\(label): only the pager is built (\(cost.built))")
        expect(rows < 0 ? cost.encoded.hasPrefix("top") : cost.encoded == "from changes", "\(label): encoded \(cost.encoded)")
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
        for frame in 1...10 {
            stubHostNow += 0.05
            animated.append(measureDragFrame(mock, encoder, &root, countARC: frame > 5) {})
        }
        var animation = typical(Array(animated.prefix(5)))
        let animationARC = typical(Array(animated.suffix(5)))
        (animation.retains, animation.releases, animation.allocations) = (animationARC.retains, animationARC.releases, animationARC.allocations)
        (animation.encodeRetains, animation.encodeAllocations) = (animationARC.encodeRetains, animationARC.encodeAllocations)
        print("[bench] \(label), animated: \(animation)")
        expect(animation.cardBodies == 0 && animation.buttonBuilds == 0 && animation.rowBodies == 0,
               "\(label), animated: no card, button or row is built (\(animation))")
        expect(animation.ops > 0, "\(label), animated: the cards move")
        expect(animation.diffed <= 6 * cards + 12, "\(label), animated: diffed O(cards) (\(animation.diffed) of \(whole))")
        expect(animation.encoded == "from changes", "\(label), animated: encoded \(animation.encoded)")
        expect(animation.replayed <= 2 * cards, "\(label), animated: the cards' insides as they are (\(animation.replayed))")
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
        // Dragged again: the cards (the tapped one too) are reused, and
        // encoded from the changes (the pager's record holds the tapped
        // card's new one).
        for step in 1...3 {
            cost = measureDragFrame(mock, encoder, &root) { dragSet?(CGFloat(-10 * step)) }
            if !verify {
                expect(cost.cardBodies == 0 && cost.encoded == "from changes",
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

// MARK: - The same drag, self-drawn

/// A self-drawing renderer (as MetalRenderer heads are): the runtime lays the
/// tree out and draws it through its host.
final class DrawnBenchRenderer: TreeRenderer {
    var supportedModes: Set<IntegrationMode> { [.embedded, .app] }
    var semanticNavigation: Bool { false }
    func render(tree: RenderNode) { Runtime.shared.drawTree(root: tree) }
}

/// A host counting what the runtime draws through it.
final class CountingDrawHost: HostBridge {
    var draws = 0
    func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize {
        CGSize(width: fontSize * 0.6 * Double(text.count), height: fontSize * 1.3)
    }
    func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus { .ready(CGSize(width: 24, height: 24)) }
    func beginFrame(width: Double, height: Double) {}
    func fillRect(_ rect: CGRect, cornerRadius: Double, color: HostColor) { draws += 1 }
    func strokeRect(_ rect: CGRect, cornerRadius: Double, lineWidth: Double, color: HostColor) { draws += 1 }
    func fillGradient(_ rect: CGRect, cornerRadius: Double, gradientJSON: String) { draws += 1 }
    func drawShadow(_ rect: CGRect, cornerRadius: Double, color: HostColor, radius: Double, x: Double, y: Double) { draws += 1 }
    func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, color: HostColor) { draws += 1 }
    func drawImage(_ source: String, isRemote: Bool, in dest: CGRect, clip: CGRect, cornerRadius: Double, opacity: Double) { draws += 1 }
    func pushClip(_ rect: CGRect, cornerRadius: Double) {}
    func popClip() {}
    func syncHostViews(_ viewsJSON: String) {}
    func endFrame() {}
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double) {}
    func endTextInput() {}
    func scheduleRender() {}
    func log(_ message: String) {
        if message.hasPrefix("[partial]") { print(message) }
    }
    func openURL(_ url: String) {}
    func now() -> Double { stubHostNow }
}

/// What a self-drawn frame did.
struct DrawnFrameCost: CustomStringConvertible {
    var kind = ""
    var cardBodies = 0
    var built = 0
    var measured = 0
    var placed = 0
    var draws = 0
    var micros = 0
    var description: String {
        "\(kind) | card bodies \(cardBodies) | composites built \(built) | measured \(measured) | placed \(placed) | drawn \(draws) | \(micros) µs"
    }
}

/// The drag frames under a self-drawing renderer: what is built, laid out
/// and drawn each frame.
@MainActor
func checkDrawnDragFrames(_ mock: MockRenderer) {
    let previous = Renderer.current
    let drawn = DrawnBenchRenderer()
    Renderer.bind(drawn)
    let verifying = Runtime.shared.verifyPartialFrames
    Runtime.shared.verifyPartialFrames = false
    defer {
        Runtime.shared.verifyPartialFrames = verifying
        Renderer.bind(previous)
        stubHostNow = 0
    }
    for rows in [0, 1000] {
        stubHostNow = 0
        let host = CountingDrawHost()
        Runtime.shared.installRootView { DragRoot(rows: rows) }
        Runtime.shared.start(host: host, width: 390, height: 844)
        let label = rows == 0 ? "drawn drag" : "drawn drag beside \(rows) rows"
        func frame(_ change: () -> Void) -> DrawnFrameCost {
            let cards = dragCardBodies
            let counts = _layoutCounts
            let draws = host.draws
            let clock = ContinuousClock()
            let start = clock.now
            change()
            Runtime.shared.renderFrame()
            let elapsed = clock.now - start
            var cost = DrawnFrameCost()
            let stats = Runtime.shared.frameStats
            cost.kind = stats.kind.rawValue + (stats.detail.isEmpty ? "" : " (\(stats.detail))")
            cost.cardBodies = dragCardBodies - cards
            cost.built = stats.built
            cost.measured = _layoutCounts.measured - counts.measured
            cost.placed = _layoutCounts.placed - counts.placed
            cost.draws = host.draws - draws
            cost.micros = Int(elapsed.components.seconds * 1_000_000 + elapsed.components.attoseconds / 1_000_000_000_000)
            return cost
        }
        func median(_ costs: [DrawnFrameCost]) -> DrawnFrameCost {
            func m(_ values: [Int]) -> Int { values.sorted()[values.count / 2] }
            var cost = DrawnFrameCost()
            cost.kind = costs.last?.kind ?? ""
            cost.cardBodies = m(costs.map(\.cardBodies))
            cost.built = m(costs.map(\.built))
            cost.measured = m(costs.map(\.measured))
            cost.placed = m(costs.map(\.placed))
            cost.draws = m(costs.map(\.draws))
            cost.micros = m(costs.map(\.micros))
            return cost
        }
        var costs: [DrawnFrameCost] = []
        for step in 1...20 {
            stubHostNow += 0.016
            costs.append(frame { dragSet?(CGFloat(-7 * step)) })
        }
        let cost = median(costs)
        print("[bench] \(label): \(cost)")
        stubHostNow += 0.016
        _ = frame { dragAnimate?(-600) }
        var animated: [DrawnFrameCost] = []
        for _ in 1...10 {
            stubHostNow += 0.05
            animated.append(frame {})
        }
        let animation = median(animated)
        print("[bench] \(label), animated: \(animation)")
        for _ in 1...30 {
            stubHostNow += 0.05
            _ = frame {}
        }
        expect(cost.cardBodies == 0 && animation.cardBodies == 0, "\(label): no card body runs (\(cost.cardBodies), \(animation.cardBodies))")
        expect(cost.kind.hasPrefix("partial") && animation.kind.hasPrefix("partial"), "\(label): built in place (\(cost.kind), \(animation.kind))")
        expect(cost.built <= 1 && animation.built == 0, "\(label): only the row of cards is built (\(cost.built), \(animation.built))")
        // The row of cards' own nodes and the path to them are measured and
        // placed; the cards' insides and the list's rows keep their layout
        // (moved with what moved them).
        let cards = dragModels.count
        for (what, frame) in [("dragged", cost), ("animated", animation)] {
            expect(frame.measured <= 10 * cards + 12, "\(label), \(what): measured O(cards) (\(frame.measured))")
            expect(frame.placed <= 6 * cards + 12, "\(label), \(what): placed O(cards) (\(frame.placed))")
            // What can be seen is drawn: the cards and the rows on screen,
            // not the rows off it.
            expect(frame.draws <= 30 * cards + 80, "\(label), \(what): drawn what is on screen (\(frame.draws))")
        }
        dragDrawnCosts[label] = (cost, animation)
    }
}

nonisolated(unsafe) var dragDrawnCosts: [String: (drag: DrawnFrameCost, animation: DrawnFrameCost)] = [:]
