// Encodes the resolved (pre-layout) `RenderNode` tree as a protobuf message
// (shared/wire/tree.proto) for component-system renderers. Interactive
// nodes register their closures in `handlers`, keyed by a stable id the
// consumer echoes back through `Runtime.hostViewEvent(id:value:)`; nodes
// with `onAppear` collect into `appearances` for the renderer to fire after
// handing the tree over. The successor of the JSON TreeSerializer — same
// ids, same semantics, binary wire format.
//
// Two encode paths share one `flatten` pass:
//   • `encodePatch(root:)`— a `Patch` (diff) against the retained previous
//                           tree — THE wire format every host consumes. Only
//                           what changed is shipped; the host keeps its own
//                           retained tree and redraws only the changed nodes.
//   • `encode(root:)`     — the full tree as a `Node` root; kept as the
//                           round-trip test's reference encoding.
// `flatten` produces `FlatNode` — the encoder's own retained, value-typed
// mirror of the tree (children, and own attributes compared field by field)
// — which is both what gets serialized and what the next frame diffs against.

internal import IsomerSwiftUI

nonisolated(unsafe) private var _liveProbeCount = 0
private func _nextLiveProbeID() -> Int {
    _liveProbeCount &+= 1
    return _liveProbeCount
}

package final class FlatTreeEncoder {
    /// value -> handler; "tap" events send an empty value.
    public private(set) var handlers: [String: (String) -> Void] = [:]
    /// onAppear handlers found in this pass, keyed by node path.
    public private(set) var appearances: [(id: String, appear: () -> Void)] = []
    /// What to run when a node recorded in `appearances` is no longer in the
    /// tree (`onDisappear`), by the same id.
    public private(set) var disappearances: [String: () -> Void] = [:]

    /// The previous frame's flattened tree, retained so `encodePatch` can diff
    /// against it. Positional-path diff: stable while structure is unchanged
    /// (the common in-place value update — a tap flipping state), full-replaces a
    /// subtree on any kind/child-count change.
    private var previous: FlatNode?

    /// The sizes the wire writer measures, kept from pass to pass with their
    /// storage (`_TreeWire`): made afresh, a large tree's grew through a
    /// string of allocations every frame, and the frames built after them
    /// came slower in the tail.
    private var wireSizes: [Int] = []

    /// Each node's greediness for the current pass. Every node asks for its
    /// own, and a node's answer takes its whole subtree's, so without this a
    /// deep tree (a long transcript) paid subtree-size times depth per frame.
    /// Each entry holds its node until the pass ends: a GeometryReader's
    /// content is built mid-pass and let go, and a node allocated after it
    /// at the same address would otherwise be handed the freed node's answer
    /// (a bar's track shape came out not greedy, and drew 0x0 on the web).
    private var greedinessMemo: [ObjectIdentifier: (node: RenderNode, w: Bool, h: Bool)] = [:]

    /// Handler ids handed out this pass, to keep two identities that hash
    /// alike apart.
    private var usedHandles: Set<String> = []

    /// The flattened form of the reused subtrees (Reuse.swift) by node: a
    /// subtree the core handed back unbuilt flattens to what it did last
    /// frame, so its handlers and appearances are replayed instead of the
    /// subtree being walked again. Held strongly (identity stays unique) and
    /// dropped once a pass no longer reaches the node.
    private final class FlattenCacheEntry {
        let node: RenderNode
        let ident: String
        let anchor: String?
        /// The node's `contentEpoch` when flattened: a node below it replaced
        /// in place since (InPlace.swift) makes this stale.
        let epoch: Int
        let flat: FlatNode
        let record: FlattenRecord
        /// The live values the flattening read (text fields, scrolls, inline
        /// images): the cached form holds while each reads the same.
        let probes: [LiveProbe]
        /// The scroll targets inside it.
        let targets: Set<String>
        /// The node as last keyed among its siblings (its key relative to
        /// `keyAnchor`), so a pass reaching it again skips the key work.
        var keyed: FlatNode?
        var keyAnchor: String?

        init(node: RenderNode, ident: String, anchor: String?, flat: FlatNode, record: FlattenRecord, probes: [LiveProbe], targets: Set<String>) {
            self.node = node
            self.ident = ident
            self.anchor = anchor
            self.epoch = node.contentEpoch
            self.flat = flat
            self.record = record
            self.probes = probes
            self.targets = targets
        }

        /// Whether the live values it read are unchanged, and nothing below
        /// the node was replaced since.
        var stillLive: Bool { epoch == node.contentEpoch && probes.allSatisfy { $0.read() == $0.value } }
    }
    /// A value a node's flattened form reads from outside the tree (a text
    /// field's text and focus, a scroll's pending request and row count, an
    /// image's pending bytes), with what it read.
    private struct LiveProbe {
        let read: () -> String
        let value: String
        /// Which probe it is (a pass from changes replaces a subtree's).
        let id: Int = _nextLiveProbeID()
        /// The innermost kept subtree it was read in: flattened again when
        /// the value changes (a field's text typed into, with no view
        /// around it built again).
        var owner: RenderNode? = nil
    }
    /// The probes of the pass, in order: a cached subtree keeps those read
    /// while it was flattened (Reuse's reused subtrees, flattenCache).
    private var liveProbes: [LiveProbe] = []
    /// The scroll targets (`.id`s) met while flattening, one set per scroll
    /// (and per cached subtree) being flattened: a scroll is handed a scroll
    /// request only for a target inside it.
    private var targetCollectors: [Set<String>] = []
    /// With the frame log on (FrameLog.swift): what a pass flattened.
    private var passStats = (nodes: 0, hits: 0, fresh: [String](), stale: [String]())
    /// What flattening a subtree registered.
    private struct FlattenRecord {
        var handlers: [(String, (String) -> Void)] = []
        var appearances: [(String, () -> Void)] = []
        var disappearances: [(String, () -> Void)] = []
        var handles: [String] = []
        /// The cached subtrees inside this one, kept while it is.
        var inner: [ObjectIdentifier] = []
    }
    private var flattenCache: [ObjectIdentifier: FlattenCacheEntry] = [:]
    private var flattenCacheReached: Set<ObjectIdentifier> = []
    private var recorders: [FlattenRecord] = []
    /// Bumped by nodes whose flattened form is built from live runtime
    /// state (a geometry reader's content, built for its measured size):
    /// subtrees holding one are flattened afresh every pass. Nodes that only
    /// read a few live values (text fields, scrolls) leave a `LiveProbe`
    /// instead, and their subtrees stay cached while the values hold.
    private var flattenVolatility = 0
    /// Handler ids made again for a second identity that hashed alike.
    private var handleCollisions = 0
    private var nextSubtreeToken = 0

    public init() {}

    /// Encode a drawn subtree as the semantic host view it replaced (its
    /// `semanticNode`): the tree as the app means it, whatever the renderer
    /// drew, for a driver reading the screen (drive/driver). Off for
    /// renderers.
    package var semantic = false

    /// The runtime's `revealEpoch` this encoder last flattened for.
    private var revealEpoch = 0

    /// A driver's reveal since the last pass: the cached subtrees, flattened
    /// without its mark, are flattened again.
    private func noteReveal() {
        let epoch = Runtime.shared.revealEpoch
        if epoch != revealEpoch {
            revealEpoch = epoch
            flattenCache = [:]
        }
    }

    /// Drop the retained tree so the next `encodePatch` re-sends the full tree as
    /// a single root op (e.g. after the consumer resets, or a bundle reload).
    public func resetRetainedTree() {
        previous = nil
        flattenCache = [:]
    }

    // MARK: - Full-tree encode

    /// Encodes `root` (with any pending presentations layered over it) as a
    /// `Node` root. Unchanged from the pre-diff wire format.
    public func encode(root: RenderNode) -> [UInt8] {
        noteReveal()
        handlers = [:]
        appearances = []
        disappearances = [:]
        let tree = flattenRoot(root)
        return _TreeWire.nodeBytes(tree, sizes: &wireSizes)
    }

    // MARK: - Diff-aware encode

    /// Encodes only what changed since the last `encode`/`encodePatch` as a
    /// `Patch`. The first call (or one after `resetRetainedTree`) emits a single
    /// op at path "n" carrying the whole tree. Ships over the same transport as
    /// `encode` — the host distinguishes them because it opted into diffs.
    public func encodePatch(root: RenderNode) -> [UInt8] {
        let runtime = Runtime.shared
        defer {
            encodedSerial = runtime.frameSerial
            encodedRoot = root
        }
        passStats = (0, 0, [], [])
        // A frame built in place, after the one this encoder encoded last:
        // its changes alone (the retained tree as it was, but where they are).
        let changes = runtime.frameChanges
        incrementalRefusal = changes == nil ? "built whole" : !incrementalEnabled ? "off" : semantic ? "semantic"
            : previous == nil ? "no tree" : encodedRoot !== root ? "another root"
            : encodedSerial &+ 1 != runtime.frameSerial ? "not the next frame"
            : runtime.revealEpoch != revealEpoch ? "a reveal"
            : incrementalPasses >= Self.incrementalPassLimit ? "a whole pass due" : nil
        Self.phaseProbe?("checked")
        if incrementalRefusal == nil, let changes, let previous,
           let ops = encodeChanges(changes, root: root, previous: previous) {
            Self.phaseProbe?("changes")
            incrementalPasses += 1
            lastPassIncremental = true
            lastPassFlattened = passStats.nodes
            lastPassReplayed = passStats.hits
            if verifyIncremental { verifyAgainstWholePass(root) }
            runtime.noteFrameDiff(nodes: diffedNodes, ops: ops.count)
            let bytes = _TreeWire.patchBytes(ops, sizes: &wireSizes)
            Self.phaseProbe?("wire")
            return bytes
        }
        incrementalPasses = 0
        lastPassIncremental = false
        appearancesChanged = true
        noteReveal()
        handlers = [:]
        appearances = []
        disappearances = [:]
        let tree = flattenRoot(root)
        retainedProbes = liveProbes
        if Runtime.shared.frameLog != nil {
            let stale = passStats.stale.prefix(6).joined(separator: ", ") + (passStats.stale.count > 6 ? " (+\(passStats.stale.count - 6))" : "")
            Runtime.shared.host?.log("[encode] flattened \(passStats.nodes) nodes | cached subtrees replayed \(passStats.hits), flattened again \(passStats.stale.count): \(stale.isEmpty ? "-" : stale) | new \(passStats.fresh.count): \(passStats.fresh.prefix(4).joined(separator: ", "))")
        }
        var ops: [_WireOp] = []
        diffedNodes = 0
        diff(previous, tree, path: "n", &ops)
        previous = tree
        lastPassFlattened = passStats.nodes
        lastPassReplayed = passStats.hits
        Runtime.shared.noteFrameDiff(nodes: diffedNodes, ops: ops.count, wholeBecause: incrementalRefusal ?? "")
        return _TreeWire.patchBytes(ops, sizes: &wireSizes)
    }

    // MARK: - From the frame's changes

    /// Off: every pass flattens and diffs the whole tree (tests compare).
    package var incrementalEnabled = true
    /// Each pass worked from the changes checked against a whole pass of
    /// the same tree (tests): a difference is counted, and logged.
    package var verifyIncremental = FlatTreeEncoder.verifyIncrementalByDefault
    package private(set) var incrementalMismatches = 0
    /// What new encoders start with (a test suite checks every encoder's
    /// passes), and the mismatches all of them found.
    nonisolated(unsafe) package static var verifyIncrementalByDefault = false
    /// Called between a pass's phases (a benchmark's counters).
    nonisolated(unsafe) package static var phaseProbe: ((String) -> Void)?
    nonisolated(unsafe) package static var totalIncrementalMismatches = 0
    nonisolated(unsafe) package static var totalIncrementalPasses = 0
    /// Why the last `encodePatch` encoded the tree whole (tests' and the
    /// render log's), nil when it worked from the frame's changes.
    package private(set) var incrementalRefusal: String?
    private var placeFailure = ""
    private func refuse(_ reason: String) -> [_WireOp]? {
        incrementalRefusal = reason
        return nil
    }
    /// Whether the last `encodePatch` worked from the frame's changes.
    package private(set) var lastPassIncremental = false
    /// Whether the last pass changed what appears (`appearances`): a pass
    /// from changes that met no `onAppear` or `onDisappear` leaves them.
    package private(set) var appearancesChanged = true
    /// The frame (`Runtime.frameSerial`) and tree this encoder encoded last.
    private var encodedSerial = -1
    private weak var encodedRoot: RenderNode?
    /// The live values the retained tree's flattening read (every cached
    /// subtree's among them): a pass from changes holds while they do.
    private var retainedProbes: [LiveProbe] = []
    /// The kept subtrees being flattened, innermost last (a probe's owner).
    private var flatteningOwners: [RenderNode] = []
    /// Passes from changes since the last whole one: a whole one now and
    /// then lets go of the cached flattenings no longer reached.
    private var incrementalPasses = 0
    private static let incrementalPassLimit = 600

    /// The patch for a frame built in place: each node it changed (the
    /// nearest cached subtree around it) flattened again where it stands,
    /// and diffed against what was there; the rest of the retained tree
    /// is neither flattened nor compared. Nil when a change can't be placed
    /// that way (the frame is then encoded whole).
    private func encodeChanges(_ changes: [_TreeChange], root: RenderNode, previous: FlatNode) -> [_WireOp]? {
        // Each change's unit: the nearest node at or above it whose
        // flattening is kept whole (a view's), and where it stands.
        struct Unit {
            let old: RenderNode
            let new: RenderNode
            let position: [Int]
            let ident: String
            let anchor: String?
        }
        let base: [Int] = Runtime.shared.pendingPresentations.isEmpty ? [] : [0]
        func unitsOf(_ changes: [_TreeChange]) -> [Unit]? {
            var units: [Unit] = []
            for change in changes {
                var old = change.old
                var new = change.new
                var trail = change.trail
                // A node changed where it stands that is no view's: the view's
                // around it.
                while !old.keepsItsBuild {
                    guard let parent = trail.popLast() else { _ = refuse("no view around a change"); return nil }
                    old = parent
                    new = parent
                }
                guard let entry = flattenCache[ObjectIdentifier(old)], entry.node === old else {
                    _ = refuse("no flattening kept for \(_pathTail(old.buildPath ?? "?", 2))")
                    return nil
                }
                guard new.buildPath == old.buildPath else { _ = refuse("put in at another path"); return nil }
                guard let placed = place(new, trail: trail, root: root) else {
                    _ = refuse("not placed: \(_pathTail(old.buildPath ?? "?", 2)): \(placeFailure)")
                    return nil
                }
                guard entry.ident == placed.ident, entry.anchor == placed.anchor else { _ = refuse("placed elsewhere"); return nil }
                units.append(Unit(old: old, new: new, position: base + placed.position, ident: placed.ident, anchor: placed.anchor))
            }
            // One inside another is flattened with it.
            return units.filter { unit in
                !units.contains { other in
                    other.position.count < unit.position.count && Array(unit.position.prefix(other.position.count)) == other.position
                }
            }
        }
        // Each node's greediness as of this pass (a node above a change may
        // have changed), and the kept flattenings reached (a whole pass's
        // bookkeeping) not carried from pass to pass.
        greedinessMemo.removeAll(keepingCapacity: true)
        flattenCacheReached.removeAll(keepingCapacity: true)
        defer { greedinessMemo.removeAll(keepingCapacity: true) }
        guard var units = unitsOf(changes) else { return nil }
        var ops: [_WireOp] = []
        var tree = previous
        diffedNodes = 0
        appearancesChanged = false
        var done: [[Int]] = []
        var flattenedUnits: [RenderNode] = []
        // The live values the tree read: those of the subtrees flattened
        // again are read again.
        var probes = retainedProbes
        liveProbes.removeAll(keepingCapacity: true)
        var extraTrails: [[RenderNode]] = []
        for round in 0..<3 {
            for unit in units where !done.contains(unit.position) {
                done.append(unit.position)
                flattenedUnits.append(unit.new)
                guard let oldFlat = Self.node(in: tree, at: unit.position[...]),
                      let entry = flattenCache[ObjectIdentifier(unit.old)] else { return refuse("not in the retained tree") }
                // Its registrations go with it: flattened again, the new ones
                // take their place (its handler ids are its own again).
                usedHandles.subtract(entry.record.handles)
                for (id, _) in entry.record.handlers { handlers[id] = nil }
                if !entry.record.appearances.isEmpty || !entry.record.disappearances.isEmpty {
                    let gone = Set(entry.record.appearances.map(\.0))
                    appearances.removeAll { gone.contains($0.id) }
                    for (id, _) in entry.record.disappearances { disappearances[id] = nil }
                    appearancesChanged = true
                }
                let probesBefore = liveProbes.count
                let collisionsBefore = handleCollisions
                recorders.append(FlattenRecord())
                targetCollectors.append([])
                Self.phaseProbe?("before flatten")
                var flat = flatten(unit.new, ident: unit.ident, anchor: unit.anchor)
                Self.phaseProbe?("flatten")
                let targets = targetCollectors.removeLast()
                let record = recorders.removeLast()
                if !entry.probes.isEmpty {
                    let gone = Set(entry.probes.map(\.id))
                    probes.removeAll { gone.contains($0.id) }
                }
                probes += liveProbes[probesBefore...]
                guard handleCollisions == collisionsBefore,
                      targets == entry.targets,
                      // Its size behaviour, which the nodes above it read.
                      flat.growW == oldFlat.growW, flat.growH == oldFlat.growH else { return refuse("a changed node's handler ids collide, its scroll targets or its size behaviour changed") }
                // (Its handlers and appearances were registered as it was flattened.)
                if !record.appearances.isEmpty || !record.disappearances.isEmpty { appearancesChanged = true }
                flat.setKey(oldFlat.key, fallback: oldFlat.matchKey)
                if let fresh = flattenCache[ObjectIdentifier(unit.new)], fresh.node === unit.new {
                    fresh.keyed = flat
                    fresh.keyAnchor = unit.anchor
                }
                // What was flattened before and is no longer in the tree.
                if unit.old !== unit.new { flattenCache[ObjectIdentifier(unit.old)] = nil }
                Self.phaseProbe?("before diff")
                diff(oldFlat, flat, path: Self.wirePath(unit.position), &ops)
                Self.phaseProbe?("diff")
                Self.phaseProbe?("before replace")
                Self.replace(in: &tree, at: unit.position[...], with: flat)
                Self.phaseProbe?("replace")
            }
            // Live values read outside what changed (a field's text the host
            // changed, with no view around it built again): the subtrees
            // that read them, flattened again too.
            let stale = probes.filter { $0.read() != $0.value }
            if stale.isEmpty { break }
            guard round < 2, stale.allSatisfy({ $0.owner != nil }) else { return refuse("a live value changed") }
            var more: [_TreeChange] = []
            for probe in stale {
                guard let owner = probe.owner, !more.contains(where: { $0.old === owner }) else { continue }
                let path = owner.rebuildSite?.path ?? owner.buildPath ?? ""
                guard let trail = Runtime.shared.trail(to: owner, path: path, in: root) else {
                    return refuse("a live value changed (its view is not in the tree)")
                }
                more.append(_TreeChange(old: owner, new: owner, trail: trail))
                extraTrails.append(trail)
            }
            guard let next = unitsOf(more) else { return nil }
            // (Not those inside a subtree flattened this pass.)
            units = next.filter { unit in
                !done.contains { position in
                    position.count <= unit.position.count && Array(unit.position.prefix(position.count)) == position
                }
            }
            if units.isEmpty { return refuse("a live value changed in a subtree flattened this pass") }
        }
        // The views around the changes: their kept flattenings no longer
        // hold what is below them (their content epochs moved on too).
        // (Not the changes' views themselves, flattened afresh above.)
        let flattened = Set(flattenedUnits.map { ObjectIdentifier($0) })
        for trail in changes.map(\.trail) + extraTrails {
            for above in trail where above.keepsItsBuild && !flattened.contains(ObjectIdentifier(above)) {
                flattenCache[ObjectIdentifier(above)] = nil
            }
        }
        retainedProbes = probes
        self.previous = tree
        return ops
    }

    /// Where `node` stands in the flattened tree (its children's indices
    /// from the root down), with the identity and anchor its flattening
    /// was given: worked out from the nodes above it as `flattenNode` lays
    /// them out (its decorations before and after its children). Nil where
    /// the flattened tree is not the nodes' (a geometry reader's content,
    /// a decoration folded into its node, a node drawn in another's place).
    private func place(_ node: RenderNode, trail: [RenderNode], root: RenderNode) -> (position: [Int], ident: String, anchor: String?)? {
        guard let top = trail.first ?? Optional(node), top === root else { placeFailure = "not under the root (\(trail.count))"; return nil }
        var position: [Int] = []
        var ident = root.buildPath ?? "n"
        var anchor = root.buildPath
        let chain = trail + [node]
        for level in 1..<chain.count {
            let parent = chain[level - 1]
            let child = chain[level]
            guard parent.semanticNode == nil, child.semanticNode == nil else { placeFailure = "semantic"; return nil }
            if case .geometryReader = parent.kind { placeFailure = "reader"; return nil }
            let childAnchor = parent.buildPath ?? anchor
            let folded = parent.background.first.map(Self.collapsesToFill) ?? false
            let layers = parent.background.count - (folded ? 1 : 0)
            if let index = parent.children.firstIndex(where: { $0 === child }) {
                position.append(layers + index)
                ident = child.buildPath ?? "\(ident)/#\(index)"
            } else {
                // A decoration: its flattening is given its layer's params
                // after it; not placed (the whole tree is encoded).
                placeFailure = "not a child at level \(level) of \(chain.count)"
                return nil
            }
            anchor = childAnchor
        }
        if chain.count == 1 { placeFailure = "the root"; return nil }
        return (position, ident, anchor)
    }

    /// Whether a background decoration is folded into its node as a fill
    /// (`flattenNode`'s rule, and `place`'s). A material (glass) stays a
    /// layer: hosts draw it over a blur of what lies behind, which a plain
    /// fill on the node cannot carry.
    private static func collapsesToFill(_ decoration: RenderNode) -> Bool {
        if case .shape(_, let fill, _) = decoration.kind, fill != nil { return true }
        if case .gradient(_, let paint) = decoration.kind { return paint.material == nil }
        return false
    }

    private static func node(in tree: FlatNode, at position: ArraySlice<Int>) -> FlatNode? {
        guard let first = position.first else { return tree }
        guard tree.children.indices.contains(first) else { return nil }
        return node(in: tree.children[first], at: position.dropFirst())
    }

    private static func replace(in tree: inout FlatNode, at position: ArraySlice<Int>, with new: FlatNode) {
        guard let first = position.first else {
            tree = new
            return
        }
        replace(in: &tree.children[first], at: position.dropFirst(), with: new)
    }

    private static func wirePath(_ position: [Int]) -> String {
        var path = "n"
        for index in position { path += ".\(index)" }
        return path
    }

    /// The tree as a whole pass would flatten it, compared with the one the
    /// changes made (`verifyIncremental`).
    private func verifyAgainstWholePass(_ root: RenderNode) {
        guard let incremental = previous else { return }
        let check = FlatTreeEncoder()
        check.handlePrefix = handlePrefix
        check.incrementalEnabled = false
        let whole = check.flattenForCheck(root)
        let a = _TreeWire.nodeBytes(incremental, sizes: &wireSizes)
        let b = _TreeWire.nodeBytes(whole, sizes: &wireSizes)
        Self.totalIncrementalPasses += 1
        if a != b || Set(check.handlers.keys) != Set(handlers.keys) {
            incrementalMismatches += 1
            Self.totalIncrementalMismatches += 1
            Runtime.shared.host?.log("[encode] a pass from changes differs from a whole pass")
        }
    }

    private func flattenForCheck(_ root: RenderNode) -> FlatNode {
        handlers = [:]
        appearances = []
        disappearances = [:]
        return flattenRoot(root)
    }

    // MARK: - Diff

    /// The nodes the last `encodePatch` compared (the render log's, and
    /// tests'): a subtree kept from last frame as it was counts nothing.
    package private(set) var diffedNodes = 0
    /// The nodes the last `encodePatch` flattened, and the cached subtrees
    /// it replayed instead (tests' and benchmarks').
    package private(set) var lastPassFlattened = 0
    package private(set) var lastPassReplayed = 0

    /// Walks old/new together, appending the minimal set of `PatchOp`s. A
    /// kind change replaces the whole subtree; an own-attribute change
    /// replaces just the node's attributes (children kept). Children match
    /// by key — their identity — not by position, as SwiftUI's do: when the
    /// children differ in membership or order, one `order` op says where each
    /// kept child now sits and carries only the new ones, and every kept
    /// child is then diffed against itself. A row inserted above a thousand
    /// others ships as that row alone.
    ///
    /// Ops run in the order they are emitted, and paths are positions in the
    /// tree as it stands when the op runs: a node's own ops come before its
    /// children's, so a child's path is its position after any reorder.
    private func diff(
        _ old: FlatNode?, _ new: FlatNode, path: String, _ ops: inout [_WireOp]
    ) {
        guard let old, old.kind == new.kind else {
            diffedNodes &+= 1
            ops.append(.node(path: path, node: new, attrsOnly: false))
            return
        }
        // The same cached subtree as last frame (a reused view's): nothing
        // in it changed.
        if new.subtreeToken != 0, new.subtreeToken == old.subtreeToken { return }
        diffedNodes &+= 1
        if !old.sameOwnAttributes(as: new) {
            ops.append(.node(path: path, node: new, attrsOnly: true))
        }
        // Where each new child was among the old ones (-1: it is new).
        var sameOrder = old.children.count == new.children.count
        var order: [Int32] = []
        order.reserveCapacity(new.children.count)
        if sameOrder {
            for index in new.children.indices where old.children[index].matchKey != new.children[index].matchKey {
                sameOrder = false
                break
            }
        }
        if sameOrder {
            for index in new.children.indices {
                diff(old.children[index], new.children[index], path: "\(path).\(index)", &ops)
            }
            return
        }
        // No children left: a plain replace (an `order` op is never empty,
        // so readers can tell one by its entries).
        if new.children.isEmpty {
            ops.append(.node(path: path, node: new, attrsOnly: false))
            return
        }
        var oldIndex: [String: Int] = [:]
        oldIndex.reserveCapacity(old.children.count)
        for (index, child) in old.children.enumerated() { oldIndex[child.matchKey] = index }
        var inserts: [FlatNode] = []
        for child in new.children {
            if let index = oldIndex[child.matchKey], old.children[index].kind == child.kind {
                order.append(Int32(index))
            } else {
                order.append(-1)
                inserts.append(child)
            }
        }
        ops.append(.reorder(path: path, order: order, inserts: inserts))
        for (index, child) in new.children.enumerated() where order[index] >= 0 {
            diff(old.children[Int(order[index])], child, path: "\(path).\(index)", &ops)
        }
    }

    // MARK: - Flatten (RenderNode -> FlatNode)

    /// Flattens `root` and layers any pending presentations over it exactly as
    /// the wire format expects (each a `presentation` node over the root inside a
    /// depth stack), collecting handlers/appearances as it goes.
    private func flattenRoot(_ root: RenderNode) -> FlatNode {
        greedinessMemo.removeAll(keepingCapacity: true)
        usedHandles.removeAll(keepingCapacity: true)
        flattenCacheReached.removeAll(keepingCapacity: true)
        liveProbes.removeAll(keepingCapacity: true)
        defer {
            greedinessMemo.removeAll(keepingCapacity: true)
            // Entries no longer reached (a rebuilt row's old subtree) go once
            // they add up, not on every pass.
            if flattenCache.count > flattenCacheReached.count + flattenCacheReached.count / 4 + 32 {
                flattenCache = flattenCache.filter { flattenCacheReached.contains($0.key) }
            }
        }
        var rootNode = flatten(root, ident: root.buildPath ?? "n", anchor: root.buildPath)
        rootNode.setKey(nil, fallback: "#0")

        let presentations = Runtime.shared.pendingPresentations
        Runtime.shared.topPresentationDismiss = presentations.last?.dismiss
        guard !presentations.isEmpty else { return rootNode }

        var layers: [FlatNode] = [rootNode]
        for presentation in presentations {
            let dismissID = "presentation.\(presentation.id)"
            let dismiss = presentation.dismiss
            register(dismissID, { _ in dismiss() })
            var content = flatten(
                presentation.content, ident: presentation.content.buildPath ?? "p.\(presentation.id)",
                anchor: presentation.content.buildPath)
            content.setKey(nil, fallback: "#0")
            var node = FlatNode(kind: .presentation)
            node.setKey("~p\(presentation.id)", fallback: "")
            // The content's presentation modifiers, as the sheet's params.
            var sheetParams: [(String, String)] = []
            if let detents = presentation.content.presentationDetents, !detents.isEmpty { sheetParams.append(("detents", detents)) }
            if let grabber = presentation.content.presentationDragIndicator { sheetParams.append(("grabber", grabber == "hidden" ? "0" : "1")) }
            if presentation.content.presentationDismissDisabled { sheetParams.append(("nodismiss", "1")) }
            if let sizing = presentation.content.presentationSizing, sizing != "automatic" { sheetParams.append(("sizing", sizing)) }
            switch presentation.style {
            case .sheet:
                node.style = .sheet
                if !sheetParams.isEmpty { node.params = sheetParams }
            case .cover:
                // A sheet on the wire, flagged full-screen (no schema change).
                node.style = .sheet
                node.params = [("cover", "1")]
            case .popover:
                node.style = .popover
                // Where it hangs from (the node with param "popover" of
                // this id), its attachment and arrow, and how it shows
                // at a compact size.
                var popoverParams: [(String, String)] = [("popoverId", presentation.id)]
                if let attachment = presentation.popoverAttachment { popoverParams.append(("attach", attachment)) }
                if let edge = presentation.popoverArrowEdge { popoverParams.append(("arrowEdge", edge)) }
                if let compact = presentation.content.presentationCompactAdaptation { popoverParams.append(("compact", compact)) }
                node.params = popoverParams
            case .alert(let title, let message):
                node.style = .alert
                node.title = title
                node.message = message
            case .request(let kind, let params, let onResult):
                // A sheet on the wire flagged as a request: hosts run their
                // own picker and answer on the result handler.
                let resultID = "presentation.\(presentation.id).result"
                register(resultID, { value in
                    dismiss()
                    onResult(value)
                })
                node.style = .sheet
                node.params = [("request", kind), ("result", resultID)] + params
            }
            // The panel fill and head-text color, scheme-resolved at encode
            // time (like every other color on the wire) — component-system
            // renderers draw the panel chrome themselves and must not
            // hardcode a light palette.
            node.bg = flatColor(Color.secondaryBackground)
            node.color = flatColor(Color.primary)
            node.dismiss = dismissID
            node.children = [content]
            layers.append(node)
        }
        var wrapper = FlatNode(kind: .stack)
        wrapper.axis = .depth
        wrapper.growW = true
        wrapper.growH = true
        wrapper.children = layers
        return wrapper
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    /// `ident` is the node's identity (its build path, or its parent's with
    /// its position for the nodes the runtime synthesizes); handler ids
    /// derive from it, so they hold while rows move around the node.
    /// `anchor` is the nearest build path above, which children's keys are
    /// written relative to.
    private func flatten(_ node: RenderNode, ident: String, anchor: String?) -> FlatNode {
        if semantic, let original = node.semanticNode { return flatten(original, ident: ident, anchor: anchor) }
        guard node.keepsItsBuild else { return flattenNode(node, ident: ident, anchor: anchor) }
        let id = ObjectIdentifier(node)
        if let entry = flattenCache[id], entry.ident == ident, entry.anchor == anchor, entry.stillLive {
            flattenCacheReached.insert(id)
            for index in recorders.indices { recorders[index].inner.append(id) }
            replay(entry.record)
            liveProbes += entry.probes
            collectTargets(entry.targets)
            passStats.hits += 1
            return entry.flat
        }
        if Runtime.shared.frameLog != nil {
            if flattenCache[id] != nil { passStats.stale.append(_pathTail(ident, 2)) }
            else { passStats.fresh.append(_pathTail(ident, 3)) }
        }
        recorders.append(FlattenRecord())
        let volatilityBefore = flattenVolatility
        let probesBefore = liveProbes.count
        targetCollectors.append([])
        flatteningOwners.append(node)
        var flat = flattenNode(node, ident: ident, anchor: anchor)
        flatteningOwners.removeLast()
        let targets = targetCollectors.removeLast()
        let record = recorders.removeLast()
        if !recorders.isEmpty { merge(record, into: recorders.count - 1) }
        if flattenVolatility == volatilityBefore {
            for index in recorders.indices { recorders[index].inner.append(id) }
            nextSubtreeToken &+= 1
            flat.subtreeToken = nextSubtreeToken
            flattenCache[id] = FlattenCacheEntry(node: node, ident: ident, anchor: anchor, flat: flat, record: record,
                                                 probes: Array(liveProbes[probesBefore...]), targets: targets)
            flattenCacheReached.insert(id)
        }
        return flat
    }

    /// Scroll targets met (or replayed): every scroll and cached subtree being
    /// flattened holds them.
    private func collectTargets(_ targets: Set<String>) {
        guard !targets.isEmpty else { return }
        for index in targetCollectors.indices { targetCollectors[index].formUnion(targets) }
    }

    private func register(_ id: String, _ handler: @escaping (String) -> Void) {
        handlers[id] = handler
        for index in recorders.indices { recorders[index].handlers.append((id, handler)) }
    }

    private func recordAppearance(_ id: String, _ appear: @escaping () -> Void, _ disappear: (() -> Void)?) {
        appearances.append((id, appear))
        for index in recorders.indices { recorders[index].appearances.append((id, appear)) }
        if let disappear {
            disappearances[id] = disappear
            for index in recorders.indices { recorders[index].disappearances.append((id, disappear)) }
        }
    }

    private func recordHandle(_ handle: String) {
        for index in recorders.indices { recorders[index].handles.append(handle) }
    }

    /// A cached subtree's registrations, made again (and recorded for any
    /// cached subtree around it).
    private func replay(_ record: FlattenRecord) {
        for (id, handler) in record.handlers { handlers[id] = handler }
        appearances.append(contentsOf: record.appearances)
        for (id, disappear) in record.disappearances { disappearances[id] = disappear }
        usedHandles.formUnion(record.handles)
        for inner in record.inner { flattenCacheReached.insert(inner) }
        for index in recorders.indices { merge(record, into: index) }
    }

    private func merge(_ record: FlattenRecord, into index: Int) {
        recorders[index].handlers.append(contentsOf: record.handlers)
        recorders[index].appearances.append(contentsOf: record.appearances)
        recorders[index].disappearances.append(contentsOf: record.disappearances)
        recorders[index].handles.append(contentsOf: record.handles)
        recorders[index].inner.append(contentsOf: record.inner)
    }

    private func flattenNode(_ node: RenderNode, ident: String, anchor: String?) -> FlatNode {
        passStats.nodes += 1
        if let target = node.scrollTarget { collectTargets([target]) }
        if node.hasLifecycle {
            // Key by build identity AND node identity: the first separates a
            // pushed screen from the one it replaced at the same slot (its
            // onAppear must fire), the second screens that share a build path.
            // A node with only an onDisappear is recorded too: it has to be
            // known to be there before it can be seen to have gone.
            recordAppearance("\(node.identityPath ?? "")|\(ident)", node.onAppear ?? {}, node.disappearHandler)
        }
        // The id every handler on this node is named from: a short hash of
        // its identity (the wire carries it for every interactive node).
        var handleCache: String?
        func handle() -> String {
            if let handleCache { return handleCache }
            var made = handlerID(ident)
            var n = 1
            while !usedHandles.insert(made).inserted { made = handlerID(ident) + "d\(n)"; n += 1; handleCollisions &+= 1 }
            recordHandle(made)
            handleCache = made
            return made
        }
        let childAnchor = node.buildPath ?? anchor

        // Geometry readers under component-system renderers: the host owns
        // layout, so the real size arrives from the renderer as a measurement
        // event ("<w>x<h>" on the node's ".geo" id — ResizeObserver on web,
        // onSizeChanged on Compose, a layout listener on classic Views). The
        // content builds against the last reported size and the wrapper is
        // greedy on both axes, matching core layout's geometryReader. Until a
        // measurement lands (or on renderers that never send one) the build
        // falls back to the canvas size — the historical behavior. A same-size
        // re-report converges: the rebuilt tree is identical, the patch is
        // empty, and the host observes no further size change.
        if case .geometryReader = node.kind, let build = node.geometryBuild {
            let id = "\(handle()).geo"
            let size = Runtime.shared.geometrySizes[id]
                ?? CGSize(width: Runtime.shared.width, height: Runtime.shared.height)
            let origin = Runtime.shared.geometryOrigins[id] ?? .zero
            let measured = Runtime.shared.geometrySizes[id] != nil
            // Its content is built here for the size (and place) measured:
            // the same reader (a reused node: nothing it shows changed, or
            // the view around it would have been built again) at the same
            // size and place builds the same, so the subtree stays cached
            // while they hold.
            let readSize: () -> String = {
                let size = Runtime.shared.geometrySizes[id]
                    ?? CGSize(width: Runtime.shared.width, height: Runtime.shared.height)
                let origin = Runtime.shared.geometryOrigins[id] ?? .zero
                return "\(size.width)x\(size.height)@\(origin.x),\(origin.y)"
            }
            liveProbes.append(LiveProbe(read: readSize, value: readSize(), owner: flatteningOwners.last))
            // "<w>x<h>", and where the host knows it the reader's place in the
            // window: "<w>x<h>@<x>,<y>" (for `frame(in: .global)`).
            register(id, { value in Runtime.shared.recordGeometry(id: id, value: value) })
            var out = FlatNode(kind: .box)
            out.growW = true
            out.growH = true
            // SwiftUI places a reader's content at its top leading corner;
            // a host's box would centre it.
            out.alignH = .start
            out.alignV = .start
            out.params = [("geo", id)]
            out.children = flattenChildren([build(size, measured ? origin : nil)], ident: ident, anchor: childAnchor)
            return out
        }

        var out = FlatNode(kind: .box)
        // A scroll: the targets inside it, for its scroll requests.
        var isScroll = false
        if case .scroll = node.kind { isScroll = true; targetCollectors.append([]) }
        out.children = flattenChildren(node.children, ident: ident, anchor: childAnchor)
        let scrollTargets = isScroll ? targetCollectors.removeLast() : []
        // `.background(view)` / `.overlay(view)`: decoration layers, marked
        // ("layer" param) so component hosts place them behind / over the
        // content sized to this box (a filled shape or gradient as the FIRST
        // background collapses onto the node as a fill instead, below).
        func alignName(_ alignment: Alignment) -> String {
            func h(_ a: HorizontalAlignment) -> String { a.kind == .leading ? "start" : a.kind == .trailing ? "end" : "center" }
            func v(_ a: VerticalAlignment) -> String { a.kind == .top ? "start" : a.kind == .bottom ? "end" : "center" }
            return h(alignment.horizontal) + "," + v(alignment.vertical)
        }
        var backgroundLayers: [FlatNode] = []
        for (index, decoration) in node.background.enumerated() where !(index == 0 && Self.collapsesToFill(decoration)) {
            var layer = flatten(decoration, ident: decoration.buildPath ?? "\(ident)~bg\(index)", anchor: childAnchor)
            layer.setKey("~bg\(index)", fallback: "")
            layer.params = (layer.params ?? []) + [("layer", "background"), ("layerAlign", alignName(node.backgroundAlignment))]
            backgroundLayers.append(layer)
        }
        var overlayLayers: [FlatNode] = []
        for (index, decoration) in node.overlay.enumerated() {
            var layer = flatten(decoration, ident: decoration.buildPath ?? "\(ident)~ov\(index)", anchor: childAnchor)
            layer.setKey("~ov\(index)", fallback: "")
            layer.params = (layer.params ?? []) + [("layer", "overlay"), ("layerAlign", alignName(node.overlayAlignment))]
            overlayLayers.append(layer)
        }
        var maskLayers: [FlatNode] = []
        for (index, decoration) in node.mask.enumerated() {
            var layer = flatten(decoration, ident: decoration.buildPath ?? "\(ident)~mask\(index)", anchor: childAnchor)
            layer.setKey("~mask\(index)", fallback: "")
            layer.params = (layer.params ?? []) + [("layer", "mask"), ("layerAlign", alignName(node.maskAlignment))]
            maskLayers.append(layer)
        }
        if !backgroundLayers.isEmpty || !overlayLayers.isEmpty || !maskLayers.isEmpty {
            out.children = backgroundLayers + out.children + overlayLayers + maskLayers
        }

        // What the node is and carries, written by a function of its own:
        // this one recurses (children, decorations), and a browser's
        // baseline wasm compiler gives every frame of it a slot for each
        // of its locals. With the hundreds of kinds and modifiers below in
        // it, a frame was some 80 KB, and a tree a dozen deep exhausted
        // V8's stack in a page's first frames (before the optimizing tier
        // took over): a story opened by link at launch did (isomer#56).
        describe(node, into: &out, scrollTargets: scrollTargets, handle: handle)
        // The view a driver is about to use: a scroll target its scroll
        // brings into sight (Runtime.reveal).
        if let reveal = Runtime.shared.revealHandle, handleCache == reveal {
            collectTargets([Runtime.revealTarget])
            out.params = (out.params ?? []) + [("vid", Runtime.revealTarget)]
        }
        return out
    }

    /// Everything of `node` but its children and decorations, onto `out`:
    /// its kind, values, handlers and modifiers. Never inlined into
    /// `flattenNode`, whose frames stay small (see there).
    @inline(never)
    private func describe(_ node: RenderNode, into out: inout FlatNode, scrollTargets: Set<String>, handle: () -> String) {
        var shapeRadius: Double? = nil
        switch node.kind {
        case .box:
            out.kind = .box
            // List-cell role in semantic mode ("row"/"header"): hosts apply
            // their platform's row metrics and separators keyed on it.
            if let cell = node.listCell {
                out.params = [("cell", cell)] + (node.listSelected ? [("selected", "1")] : [])
                if node.hidesRowSeparator { out.params = (out.params ?? []) + [("noSeparator", "1")] }
                // `.listRowInsets` ("top,leading,bottom,trailing") and
                // `.listRowBackground` (a colour) on the row.
                // A side left to the host (the edge form of `.listRowInsets`)
                // is "-": the host's own metric there.
                if let insets = node.listRowInsets {
                    let value = [insets.top, insets.leading, insets.bottom, insets.trailing]
                        .map { $0.isInfinite ? "-" : formatNumber(Double($0)) }.joined(separator: ",")
                    out.params = (out.params ?? []) + [("rowInsets", value)]
                }
                if let background = node.listRowBackground { out.params = (out.params ?? []) + [("rowBg", hexColor(background))] }
                // A view behind the row (its background layer): the host
                // draws neither its cell fill nor its selection.
                if node.listRowBackgroundNode != nil { out.params = (out.params ?? []) + [("rowOwnBg", "1")] }
            }
            // A List row off screen, not built: the host keeps its place.
            if node.isRowPlaceholder { out.params = (out.params ?? []) + [("placeholder", "1")] }
            // `ViewThatFits`: its children are the candidates; the host shows
            // the first whose ideal size fits along these axes ("h", "v",
            // "hv"), else the last.
            if let axes = node.fitsAxes {
                let named = (axes.contains(.horizontal) ? "h" : "") + (axes.contains(.vertical) ? "v" : "")
                out.params = (out.params ?? []) + [("fits", named)]
            }
        case .text(let string):
            out.kind = .text
            out.v = string
            if let symbol = node.symbolName {
                out.params = [("symbol", symbol)]
                if let secondary = node.symbolSecondary { out.params?.append(("symbol2", hexColor(secondary))) }
                if node.symbolIsImage { out.params?.append(("symbolImage", "1")) }
            }
            if !node.textRuns.isEmpty {
                let encoded = node.textRuns.map { run -> String in
                    var flags = ""
                    if run.bold { flags += "b" }
                    if run.italic { flags += "i" }
                    if run.monospaced { flags += "m" }
                    if run.underline { flags += "u" }
                    if run.strikethrough { flags += "s" }
                    // Its exact weight ("w600"), for hosts with every weight.
                    if let weight = run.weight { flags += "w\(weight)" }
                    if run.link != nil { flags += "l" }
                    if run.strong { flags += "S" }
                    if run.emphasized { flags += "E" }
                    if run.tabular { flags += "t" }
                    var part = "\(run.length):\(flags)"
                    if let color = run.color {
                        let c = flatColor(color)
                        part += ":" + [c.r, c.g, c.b, c.a].map { formatNumber(Double($0)) }.joined(separator: ",")
                        // A system colour's name too, as a text's own
                        // (`colorName`): a host with the system's colours
                        // draws its own `.primary` (black on iOS, the Mac's
                        // 85% black being what the RGBA says).
                        if let name = systemColorName(color) { part += ":" + name }
                    }
                    return part
                }.joined(separator: ";")
                out.params = (out.params ?? []) + [("runs", encoded)]
                // Underline and strikethrough colours of their own, in run
                // order ("<underline>|<strikethrough>" a run, ";" between):
                // a system colour's name, else its RGBA, else nothing.
                if node.textRuns.contains(where: { $0.underlineColor != nil || $0.strikethroughColor != nil }) {
                    func spec(_ color: Color?) -> String {
                        guard let color else { return "" }
                        if let name = systemColorName(color) { return name }
                        let c = flatColor(color)
                        return [c.r, c.g, c.b, c.a].map { formatNumber(Double($0)) }.joined(separator: ",")
                    }
                    let lines = node.textRuns.map { spec($0.underlineColor) + "|" + spec($0.strikethroughColor) }
                    out.params = (out.params ?? []) + [("runLines", lines.joined(separator: ";"))]
                }
                // The runs that are SF Symbols, by name in run order ("" for
                // the others, ";" between), for hosts with the system's symbols.
                if node.textRuns.contains(where: { $0.symbol != nil }) {
                    out.params = (out.params ?? []) + [("runSymbols", node.textRuns.map { $0.symbol ?? "" }.joined(separator: ";"))]
                }
                // Link runs' URLs, in run order (unit-separated).
                let links = node.textRuns.compactMap(\.link)
                if !links.isEmpty { out.params = (out.params ?? []) + [("runLinks", links.joined(separator: "\u{1F}"))] }
            }
            if let truncation = node.truncation { out.params = (out.params ?? []) + [("truncation", truncation)] }
            if let scale = node.minimumScaleFactor { out.params = (out.params ?? []) + [("minScale", String(scale))] }
            if let textCase = node.textCase { out.params = (out.params ?? []) + [("textCase", textCase)] }
            if let spacing = node.lineSpacing, spacing > 0 { out.params = (out.params ?? []) + [("lineSpacing", formatNumber(spacing))] }
            // `.tracking` / `.kerning`: points between characters.
            if let tracking = node.tracking, tracking != 0 { out.params = (out.params ?? []) + [("tracking", formatNumber(tracking))] }
            // `.multilineTextAlignment`: its lines' alignment, apart from where
            // the text sits in its box (alignH), for hosts that align a
            // paragraph's lines themselves.
            if node.textAlignmentExplicit {
                let lines = node.alignment.horizontal == .leading ? "leading" : node.alignment.horizontal == .trailing ? "trailing" : "center"
                out.params = (out.params ?? []) + [("textAlign", lines)]
            }
        case .shape(let shapeKind, _, _):
            out.kind = .shape
            (out.shape, shapeRadius) = flatShape(shapeKind)
            // An app's own shape: its path in the unit square, for the host
            // to scale to the frame (asked in the frame's size when the
            // view has a fixed one, Shapes.swift's `unitPath(for:)`).
            if case .path(let path) = shapeKind {
                let unit = node.pathSize.map { path.unitPath(for: $0) } ?? path
                out.params = (out.params ?? []) + [("path", unit.serialized)]
                // Its parts exactly as added (curves and arcs whole), for
                // hosts that draw them with their own path calls (Apple's).
                if let exact = unit.exactSerialized { out.params = (out.params ?? []) + [("pathExact", exact)] }
            }
            // `.trim(from:to:)`: the arc a ring draws.
            if let trim = node.trim {
                out.params = (out.params ?? []) + [("trim", "\(formatNumber(Double(trim.0))),\(formatNumber(Double(trim.1)))")]
            }
        case .stack:
            out.kind = .stack
        case .spacer:
            out.kind = .spacer
        case .divider:
            out.kind = .divider
        case .scroll:
            out.kind = .scroll
        case .image(let source, _, _, _):
            out.kind = .image
            out.src = source
            // A picture's bytes for a host without an image channel, once.
            if !Runtime.shared.inlineImages.isEmpty, let bytes = Runtime.shared.inlineImages.removeValue(forKey: source) {
                out.params = (out.params ?? []) + [("imageData", base64Encoded(bytes))]
            }
            // Bytes that come later flatten it again (taking them).
            liveProbes.append(LiveProbe(read: { Runtime.shared.inlineImages[source] == nil ? "" : "bytes" }, value: "", owner: flatteningOwners.last))
        case .textField(let placeholder):
            // Its text and focus are read live: the subtree is cached while
            // they hold.
            let textGet = node.textGet, focusGet = node.focusGet, selectionGet = node.selectionGet
            let readField: () -> String = {
                (textGet?() ?? "") + "\u{1}" + (focusGet.map { $0() ? "1" : "0" } ?? "")
                    + "\u{1}" + (selectionGet?().map { "\($0.request)" } ?? "")
            }
            liveProbes.append(LiveProbe(read: readField, value: readField(), owner: flatteningOwners.last))
            out.kind = .textfield
            out.placeholder = placeholder
            // A stable identity so consumers can hold focus-local edit state.
            out.id = node.identityPath ?? handle()
            if let get = node.textGet { out.v = get() }
            if let style = node.textFieldStyle, style != "automatic" {
                out.params = (out.params ?? []) + [("fieldStyle", style)]
            }
            if let submit = node.textSubmit {
                let id = "\(handle()).submit"
                register(id, { _ in submit() })
                out.params = (out.params ?? []) + [("submit", id)]
            }
            if !node.keyPress.isEmpty {
                // `.onKeyPress`: the host reports the field's keys
                // synchronously (Runtime.keyPressEvent) so a key taken
                // here is not also typed.
                let handlers = node.keyPress
                let id = "\(handle()).keys"
                register(id, { value in
                    guard let press = KeyPress(hostValue: value) else { return }
                    for handler in handlers where handler.phases.contains(press.phase) {
                        if handler.action(press) == .handled {
                            Runtime.shared.keyPressHandled = true
                            return
                        }
                    }
                })
                let phases = handlers.reduce(KeyPress.Phases()) { $0.union($1.phases) }
                out.params = (out.params ?? []) + [("keys", id), ("keyUp", phases.contains(.up) ? "1" : "0")]
            }
            if let keyboard = node.keyboardType, keyboard != "default" {
                out.params = (out.params ?? []) + [("keyboard", keyboard)]
            }
            if node.secureEntry { out.params = (out.params ?? []) + [("secure", "1")] }
            if let autocap = node.autocapitalization {
                out.params = (out.params ?? []) + [("autocap", autocap)]
            }
            if node.autocorrectionDisabled {
                out.params = (out.params ?? []) + [("autocorrect", "0")]
            }
            if let focusGet = node.focusGet, let focusSet = node.focusSet {
                // `focus` = what the guest wants now; `focusId` = where the
                // host reports the field gaining/losing focus ("1"/"0").
                let id = "\(handle()).focus"
                register(id, { value in focusSet(value == "1") })
                out.params = (out.params ?? []) + [("focus", focusGet() ? "1" : "0"), ("focusId", id)]
            }
            if let set = node.textSet {
                let id = "\(handle()).text"
                register(id, set)
                out.edit = id
            }
            if let selectionSet = node.selectionSet {
                // `TextField(_:text:selection:)`: `selId` = where the host
                // reports the field's selection ("start,end", UTF-16
                // offsets); `sel` = one the app set for the host to show,
                // "start,end,request" (a host shows each request once, so its
                // own reports coming back don't move the caret).
                let id = "\(handle()).selection"
                register(id, { value in
                    let bounds = value.split(separator: ",").compactMap { Int($0) }
                    if bounds.count == 2 { selectionSet(bounds[0], bounds[1]) }
                })
                out.params = (out.params ?? []) + [("selId", id)]
                if let requested = node.selectionGet?() {
                    out.params = (out.params ?? []) + [("sel", "\(requested.start),\(requested.end),\(requested.request)")]
                }
            }
            // Growing multi-line form (`TextField(_:text:axis: .vertical)`):
            // rides the generic params channel; hosts render a wrapping
            // input sized between minLines and maxLines.
            if node.textAxis == .vertical {
                let range = node.lineRange ?? 1 ... 5
                out.params = (out.params ?? []) + [
                    ("axis", "v"),
                    ("minLines", "\(max(1, range.lowerBound))"),
                    ("maxLines", "\(max(1, range.upperBound))"),
                ]
            }
            // `TextEditor`: a multi-line editor that FILLS its container
            // (no line cap) — hosts render a full-height text view.
            if node.textEditor {
                out.params = (out.params ?? []) + [("editor", "1")]
            }
            if node.font.design == .monospaced {
                out.params = (out.params ?? []) + [("mono", "1")]
            }
        case .slider:
            out.kind = .slider
            out.num = node.sliderFraction
            if let set = node.sliderSet {
                let id = "\(handle()).slider"
                register(id, { value in set(Double(value) ?? 0) })
                out.edit = id
            }
        case .gradient(let shapeKind, let paint):
            out.kind = .gradient
            (out.shape, shapeRadius) = flatShape(shapeKind)
            out.gradient = paint.json()
        case .hostView(let spec):
            out.kind = .hostview
            out.view = spec.kind
            out.v = spec.value
            if let onChange = spec.onChange {
                let id = "\(handle()).host"
                register(id, onChange)
                out.edit = id
            }
            if !spec.options.isEmpty { out.options = spec.options }
            if !spec.params.isEmpty {
                out.params = spec.params.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
            }
            // A menu whose label is a view of the app's own: the host draws
            // the child instead of the label's words.
            if spec.kind == "menu", !node.children.isEmpty {
                out.params = (out.params ?? []) + [("labelContent", "1")]
            }
        case .progress(let value):
            out.kind = .progress
            out.num = value
            if let size = node.controlSize { out.params = [("size", size)] }
            if let style = node.progressStyle { out.params = (out.params ?? []) + [("pstyle", style)] }
        case .geometryReader:
            out.kind = .box // unreachable (handled above); box keeps layout sane
        }

        // Text / control typography.
        switch node.kind {
        case .text:
            out.fontSize = Double(node.font.size)
            out.weight = Int32(node.font.weight.value)
            // `Text.bold()`: the weight before it, for hosts that draw the
            // bold trait themselves (Apple's draws it apart from `.bold`).
            if let base = node.boldTraitBase { out.params = (out.params ?? []) + [("boldTrait", String(base))] }
            out.color = flatColor(node.color)
            if let name = systemColorName(node.color) { out.params = (out.params ?? []) + [("colorName", name)] }
            // The text style (hosts with a type ramp use it) and whether the
            // colour is the container's to choose.
            if let style = node.font.textStyle { out.params = (out.params ?? []) + [("textStyle", style)] }
            if node.colorAuto { out.params = (out.params ?? []) + [("autoColor", "1")] }
            if node.fontAuto { out.params = (out.params ?? []) + [("autoFont", "1")] }
            if let limit = node.lineLimit { out.lines = Int32(limit) }
            // `.font(.system(_, design: .monospaced))` / `.monospaced()`.
            if node.font.design == .monospaced {
                out.params = (out.params ?? []) + [("mono", "1")]
            }
            // The other designs, and a typeface by name (`Font.custom`).
            if node.font.design == .serif { out.params = (out.params ?? []) + [("design", "serif")] }
            if node.font.design == .rounded { out.params = (out.params ?? []) + [("design", "rounded")] }
            if let family = node.font.family { out.params = (out.params ?? []) + [("family", family)] }
            // `.monospacedDigit()`: tabular figures.
            if node.font.monospacedDigits { out.params = (out.params ?? []) + [("tnum", "1")] }
        case .textField:
            out.fontSize = Double(node.font.size)
            // Its text style, as a Text's: a field's line height is its
            // font's, and a growing field (a composer) is lines of it.
            if let style = node.font.textStyle { out.params = (out.params ?? []) + [("textStyle", style)] }
            // A font the app chose (`.font(.system(size: 13, design:
            // .monospaced))` on a code editor): hosts with a field font of
            // their own (Compose's) draw the app's instead, in its design.
            if !node.fontAuto {
                out.params = (out.params ?? []) + [("appFont", "1")]
                if node.font.design == .serif { out.params = (out.params ?? []) + [("design", "serif")] }
                if node.font.design == .rounded { out.params = (out.params ?? []) + [("design", "rounded")] }
                if let family = node.font.family { out.params = (out.params ?? []) + [("family", family)] }
            }
        default:
            break
        }

        // Shape fill/stroke.
        if case .shape(_, let fill, let stroke) = node.kind {
            if let fill {
                out.fill = flatColor(fill)
                if let name = systemColorName(fill) { out.params = (out.params ?? []) + [("fillName", name)] }
            }
            if let stroke {
                out.stroke = flatColor(stroke.0)
                out.strokeWidth = Double(stroke.1)
                // By name too, as the fill: a host's own accent dims behind
                // a popover, as SwiftUI's does (a card's border).
                if let name = systemColorName(stroke.0) { out.params = (out.params ?? []) + [("strokeName", name)] }
            }
        }

        // A `Grid`'s line (row or spanning view): its index among the lines.
        if let line = node.gridLine { out.params = (out.params ?? []) + [("gridLine", String(line))] }

        // Axis / spacing / spacer / image flags.
        switch node.kind {
        case .stack(let axis):
            out.axis = flatAxis(axis)
            if let spacing = node.stackSpacing { out.spacing = Double(spacing) }
            // `.safeAreaInset(edge:)`: the inset child is bar chrome at that edge.
            if let edge = node.safeAreaEdge {
                out.params = (out.params ?? []) + [("inset", edge)]
                if node.safeAreaBar { out.params = (out.params ?? []) + [("insetBar", "1")] }
                if let spacing = node.safeAreaSpacing { out.params = (out.params ?? []) + [("insetSpacing", String(Double(spacing)))] }
            }
            if let bar = node.bottomBarItems { out.params = (out.params ?? []) + [("bottomBar", bar)] }
            if let columns = node.gridColumns { out.params = (out.params ?? []) + [("grid", String(columns))] }
            if node.isGridRow { out.params = (out.params ?? []) + [("gridRow", "1")] }
        case .scroll(let axis):
            // A pending scroll request, and a lazy list's epoch and row
            // count, are read live: the subtree is cached while they hold.
            let lazyList = node.lazyRows ? node.identityPath : nil
            let readScroll: () -> String = {
                let runtime = Runtime.shared
                var value = ""
                if let pending = runtime.pendingScroll, lazyList.map(runtime.listHoldsScrollTarget) ?? scrollTargets.contains(pending.target) {
                    value = "\(pending.target)|\(pending.tick)|\(pending.anchor)|\(pending.animated)"
                }
                if let list = lazyList {
                    value += "|\(runtime.listEpochs[list] ?? -1)|\(runtime.listRowCounts[list] ?? -1)"
                }
                return value
            }
            liveProbes.append(LiveProbe(read: readScroll, value: readScroll(), owner: flatteningOwners.last))
            out.axis = flatAxis(axis)
            var scrollParams: [(String, String)] = []
            // A scroll is handed a request only for a target inside it (the
            // host acts on the scroll holding it): a lazy list, for a row it
            // has (built or not); another scroll, for an `.id` within.
            if let pending = Runtime.shared.pendingScroll,
               lazyList.map(Runtime.shared.listHoldsScrollTarget) ?? scrollTargets.contains(pending.target) {
                scrollParams.append(("scrollTo", "\(pending.target)|\(pending.tick)|\(pending.anchor)" + (pending.animated ? "|a" : "")))
            }
            // `.defaultScrollAnchor(.bottom)`: hosts start the scroll at the
            // bottom and keep it pinned there while at that edge as content
            // grows (chat logs). Only the bottom anchor crosses the wire —
            // the top is the default and other anchors have no consumer yet.
            if let anchor = node.scrollAnchor, anchor.y == 1 {
                scrollParams.append(("anchor", "bottom"))
                if let role = node.scrollAnchorRole { scrollParams.append(("anchorFor", role)) }
            }
            // Content shorter than the scroll sits at its bottom (the
            // alignment role; plain `.defaultScrollAnchor(.bottom)` has it).
            if let alignment = node.scrollAlignment, alignment.y == 1 {
                scrollParams.append(("anchorAlign", "bottom"))
            }
            // `onScrollGeometryChange`: the host reports the scroll's
            // geometry as it changes (not a render by itself).
            if !node.scrollGeometryHandlers.isEmpty {
                let handlers = node.scrollGeometryHandlers
                let id = "\(handle()).geometry"
                register(id, { value in
                    guard let geometry = ScrollGeometry(hostValue: value) else { return }
                    MainActor.assumeIsolated { for entry in handlers { entry.handler(geometry) } }
                })
                scrollParams.append(("geometry", id))
            }
            // `onScrollPhaseChange`: the host reports what moves the scroll
            // ("interacting", "decelerating", …; see ScrollPhaseReport).
            if !node.scrollPhaseHandlers.isEmpty {
                let handlers = node.scrollPhaseHandlers
                let id = "\(handle()).phase"
                register(id, { value in
                    guard let report = ScrollPhaseReport(hostValue: value) else { return }
                    MainActor.assumeIsolated {
                        for entry in handlers { entry.handler(report.phase, report.geometry, report.velocity) }
                    }
                })
                scrollParams.append(("phase", id))
            }
            // `.scrollEdgeEffectStyle(_:for:)`: "hard", an opaque band under
            // the bar at that edge, or "soft", fading and visible (a plain
            // List's own edge on iOS 26 is hard; a host with the effect
            // applies either, others draw the band for hard alone).
            if let name = scrollEdgeStyleName(node.scrollEdgeTop) { scrollParams.append(("edgeTop", name)) }
            if let name = scrollEdgeStyleName(node.scrollEdgeBottom) { scrollParams.append(("edgeBottom", name)) }
            // A `List`: hosts with a native list component render it as one.
            if node.isList { scrollParams.append(("list", "1")) }
            // Lazy rows: the host reports the rows it shows ("first,last"),
            // and the list builds around them.
            if node.lazyRows, let list = node.identityPath {
                let id = "\(handle()).window"
                register(id, { value in Runtime.shared.listWindowReported(list: list, value: value) })
                scrollParams.append(("window", id))
                // Its rows replaced wholesale (another conversation): a
                // bottom-anchored host lands at the new bottom at once.
                if let epoch = Runtime.shared.listEpochs[list] { scrollParams.append(("epoch", String(epoch))) }
                // The rows this build has, echoed in the host's reports.
                if let rows = Runtime.shared.listRowCounts[list] { scrollParams.append(("rows", String(rows))) }
            }
            if let style = node.listStyle, style != "automatic" { scrollParams.append(("listStyle", style)) }
            if node.isList, !node.listRowSeparators { scrollParams.append(("separators", "0")) }
            if !node.showsIndicators { scrollParams.append(("indicators", "hidden")) }
            if node.contentBackgroundHidden { scrollParams.append(("contentBg", "hidden")) }
            if node.isList, let least = node.minListRowHeight { scrollParams.append(("minRowHeight", formatNumber(Double(least)))) }
            // `.scrollDisabled(true)`: the host doesn't let it scroll.
            if node.scrollDisabled { scrollParams.append(("scrollDisabled", "1")) }
            if let bounce = node.scrollBounce, !bounce.hasPrefix("automatic") {
                scrollParams.append(("bounce", bounce))
            }
            if let mode = node.dismissesKeyboard, mode != "automatic" {
                scrollParams.append(("dismissKeyboard", mode))
            }
            if !scrollParams.isEmpty { out.params = scrollParams }
        case .spacer(let minLength):
            if let minLength { out.min = Double(minLength) }
        case .image(_, let isRemote, let resizable, let fit):
            out.remote = isRemote
            out.resizable = resizable
            out.fit = fit
        default:
            break
        }

        // A shape/gradient background collapses onto the node as a fill.
        var bgRadius: Double? = nil
        if let background = node.background.first {
            func backgroundRadius(_ shapeKind: ShapeKind) -> Double? {
                guard node.cornerRadius == 0 else { return nil }
                switch shapeKind {
                case .roundedRectangle(let radius): return Double(radius)
                case .circle, .capsule: return 9999
                case .rectangle, .path: return nil
                }
            }
            if case .shape(let shapeKind, let fill, _) = background.kind, let fill {
                out.bg = flatColor(fill)
                if let name = systemColorName(fill) { out.params = (out.params ?? []) + [("bgName", name)] }
                bgRadius = backgroundRadius(shapeKind)
            } else if case .gradient(let shapeKind, let paint) = background.kind {
                out.gradient = paint.json()
                bgRadius = backgroundRadius(shapeKind)
            }
        }

        if let action = node.tapAction {
            let id = "\(handle()).tap"
            register(id, { _ in action() })
            out.tap = id
            out.feedback = Int32(node.pressFeedback.rawValue)
            if node.tapCount > 1 { out.params = (out.params ?? []) + [("tapCount", String(node.tapCount))] }
            // `.contentShape`: on the tap's node, or on its label below it.
            if let shape = node.contentShape ?? contentShape(under: node) {
                out.params = (out.params ?? []) + [("contentShape", shape)]
            }
        }
        // `.dropDestination`: the host takes the drop, stores the files and
        // sends their paths ("over:1" / "over:0" while a drag hovers).
        if let drop = node.dropAction {
            let id = "\(handle()).drop"
            let targeted = node.dropTargeted
            register(id, { value in
                if value.hasPrefix("over:") { targeted?(value == "over:1"); return }
                drop(value.split(separator: "\n").map(String.init).filter { !$0.isEmpty })
            })
            out.params = (out.params ?? []) + [("drop", id)]
        }

        // Row actions: the items as params (title, symbol, destructive per
        // item; unit-separated), the handler keyed by the item's index.
        if !node.contextMenuItems.isEmpty {
            let id = "\(handle()).ctx"
            let items = node.contextMenuItems
            register(id, { raw in if let i = Int(raw), items.indices.contains(i) { items[i].action() } })
            out.params = (out.params ?? []) + [("ctxmenu", id), ("ctxitems", encodeRowActions(items))]
        }
        if !node.swipeItems.isEmpty {
            let id = "\(handle()).swipe"
            let items = node.swipeItems
            register(id, { raw in if let i = Int(raw), items.indices.contains(i) { items[i].item.action() } })
            let leading = items.filter { $0.edge == .leading }
            let trailing = items.filter { $0.edge == .trailing }
            var params: [(String, String)] = [("swipe", id)]
            if !leading.isEmpty { params.append(("swipeLeading", encodeRowActions(leading.map(\.item), indices: items.indices.filter { items[$0].edge == .leading }))) }
            if !trailing.isEmpty { params.append(("swipeTrailing", encodeRowActions(trailing.map(\.item), indices: items.indices.filter { items[$0].edge == .trailing }))) }
            if items.contains(where: { $0.fullSwipe }) { params.append(("swipeFull", "1")) }
            out.params = (out.params ?? []) + params
        }

        let inset = node.padding
        if inset.top != 0 || inset.leading != 0 || inset.bottom != 0 || inset.trailing != 0 {
            out.padding = [
                Double(inset.top), Double(inset.leading),
                Double(inset.bottom), Double(inset.trailing),
            ]
        }

        // SwiftUI greediness propagates up: a container holding a greedy
        // descendant (scroll, spacer, .infinity frame) is itself greedy. The
        // consumer maps these to flex-grow/stretch along its layout axes.
        let grow = greediness(node)
        out.growW = grow.w
        out.growH = grow.h

        // Alignment (leading/top = start, trailing/bottom = end).
        if case .stack = node.kind {
            if node.stackAlignment.horizontal != .center {
                out.alignH = flatAlign(node.stackAlignment.horizontal)
            }
            if node.stackAlignment.vertical != .center {
                out.alignV = flatAlign(node.stackAlignment.vertical)
            }
        } else if node.alignment != .center {
            out.alignH = flatAlign(node.alignment.horizontal)
            out.alignV = flatAlign(node.alignment.vertical)
        } else if node.textAlignmentExplicit {
            out.alignH = flatAlign(HorizontalAlignment.center)
        }

        if let shadow = node.shadow {
            out.shadow = IsoFlat_ShadowSpec(
                color: flatColor(shadow.color),
                radius: Float32(shadow.radius),
                x: Float32(shadow.x),
                y: Float32(shadow.y))
        }

        out.width = node.fixedWidth.map { Double($0) }
        out.height = node.fixedHeight.map { Double($0) }
        out.expandW = node.expandsWidth || node.maxWidth == .infinity
        out.expandH = node.expandsHeight || node.maxHeight == .infinity
        // Finite frame bounds (`.frame(minWidth:maxWidth:…)`) ride the params
        // channel; hosts clamp the flexible frame to them.
        if let maxWidth = node.maxWidth, maxWidth != .infinity { out.params = (out.params ?? []) + [("maxW", "\(Int(maxWidth))")] }
        if let maxHeight = node.maxHeight, maxHeight != .infinity { out.params = (out.params ?? []) + [("maxH", "\(Int(maxHeight))")] }
        if let minWidth = node.minWidth, node.fixedWidth == nil { out.params = (out.params ?? []) + [("minW", "\(Int(minWidth))")] }
        if let minHeight = node.minHeight, node.fixedHeight == nil { out.params = (out.params ?? []) + [("minH", "\(Int(minHeight))")] }
        if node.cornerRadius != 0 {
            out.radius = Double(node.cornerRadius)
        } else if let shapeRadius {
            out.radius = shapeRadius
        } else if let bgRadius {
            out.radius = bgRadius
            // The background's corners only: hosts round the fill with it,
            // but SwiftUI's `.background(RoundedRectangle(…))` and
            // `.glassEffect(in:)` don't clip what is in front (a glass's
            // rim and shadow lie on its edge).
            out.params = (out.params ?? []) + [("radiusOf", "bg")]
        }
        if node.opacity != 1 { out.opacity = node.opacity }
        // Visual transforms: the animator has already interpolated these
        // toward their targets (Animation.swift), so a `withAnimation`
        // change ships as a short run of patches and the host applies each
        // frame's value — the same motion every renderer sees.
        if node.offsetX != 0 { out.offsetX = Double(node.offsetX) }
        if node.offsetY != 0 { out.offsetY = Double(node.offsetY) }
        if node.scaleEffect != 1 { out.scale = Double(node.scaleEffect) }
        // `.rotationEffect`: radians about the centre, for hosts that turn
        // the view themselves (Apple's; the GPU renderer turns what it draws).
        if node.rotation != 0 { out.params = (out.params ?? []) + [("rotation", String(node.rotation))] }
        // The visual transforms the app's view has (Node.swift's
        // `visualTransforms`), whatever their values now.
        if !node.visualTransforms.isEmpty { out.params = (out.params ?? []) + [("fx", node.visualTransforms)] }
        // `.position`: the greedy box's child centered at (x, y); hosts
        // apply their own positioning (SwiftUI `.position`, CSS absolute).
        if let x = node.positionX, let y = node.positionY {
            out.params = (out.params ?? []) + [("posX", formatNumber(Double(x))), ("posY", formatNumber(Double(y)))]
        }
        if node.clipsContent {
            out.params = (out.params ?? []) + [("clip", "1")]
        }
        if let fixed = node.fixedSize {
            out.params = (out.params ?? []) + [("fixed", fixed)]
        }
        if let ratio = node.aspectRatio {
            out.params = (out.params ?? []) + [("aspect", formatNumber(Double(ratio))), ("aspectMode", node.aspectFill ? "fill" : "fit")]
        }
        if let interpolation = node.imageInterpolation {
            out.params = (out.params ?? []) + [("interp", interpolation)]
        }
        if let tint = node.imageTint {
            out.params = (out.params ?? []) + [("template", hexColor(tint))]
        }
        if node.zIndex != 0 { out.params = (out.params ?? []) + [("z", formatNumber(node.zIndex))] }
        if node.buttonDisabled { out.params = (out.params ?? []) + [("disabled", "1")] }
        if node.hitTestingDisabled { out.params = (out.params ?? []) + [("nohit", "1")] }
        if node.floatsAboveChrome { out.params = (out.params ?? []) + [("float", "1")] }
        if let hover = node.hoverAction {
            let id = "\(handle()).hover"
            register(id, { value in hover(value == "1") })
            out.params = (out.params ?? []) + [("hover", id)]
        }
        if !node.hostHints.isEmpty { out.params = (out.params ?? []) + node.hostHints }
        // `.textSelection`: "1" the text inside is selectable, "0" it isn't.
        if let selectable = node.textSelection {
            out.params = (out.params ?? []) + [("select", selectable ? "1" : "0")]
        }
        // `.tint`: the subtree's accent color, as #rrggbbaa.
        // A Button (its style, size, shape, role) and a Label's stack, for
        // hosts that make the system's own.
        if let style = node.buttonStyleName {
            var params: [(String, String)] = [("button", style)]
            if let size = node.buttonControlSize { params.append(("controlSize", size)) }
            if let shape = node.buttonBorderShape { params.append(("borderShape", shape)) }
            if let role = node.buttonRole { params.append(("role", role.wireName)) }
            out.params = (out.params ?? []) + params
        }
        if node.isLabel { out.params = (out.params ?? []) + [("label", "1")] }
        if let role = node.formRole { out.params = (out.params ?? []) + [("form", role)] }
        if let width = node.columnWidth {
            var params: [(String, String)] = [("colWidth", String(Int(width.ideal)))]
            if let min = width.min { params.append(("colWidthMin", String(Int(min)))) }
            if let max = width.max { params.append(("colWidthMax", String(Int(max)))) }
            out.params = (out.params ?? []) + params
        }
        if let item = node.shareItem {
            var params: [(String, String)] = [("share", item)]
            if let subject = node.shareSubject { params.append(("shareSubject", subject)) }
            if let message = node.shareMessage { params.append(("shareMessage", message)) }
            if let style = node.shareStyle { params.append(("shareStyle", style)) }
            if let preview = node.sharePreview { params.append(("sharePreview", preview)) }
            out.params = (out.params ?? []) + params
        }
        if let tint = node.tint {
            out.params = (out.params ?? []) + [("tint", hexColor(tint))]
            if let name = systemColorName(tint) { out.params = (out.params ?? []) + [("tintName", name)] }
        }
        // A drag gesture: the host tracks the pointer and reports the running
        // translation ("changed:x,y") and the release ("ended:x,y") on the
        // node's ".drag" id; the guest's DragGesture callbacks run from there.
        let finished = node.gestureFinished
        if let gesture = node.dragGesture {
            let id = "\(handle()).drag"
            register(id, { value in
                let parts = value.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { return }
                let numbers = parts[1].split(separator: ",")
                guard numbers.count == 2, let x = Double(numbers[0]), let y = Double(numbers[1]) else { return }
                // The velocity is worked out here, from the translations as
                // they arrive (hosts report none).
                let velocity = DragGesture.VelocityTracker.add(
                    CGPoint(x: x, y: y), id: id, ended: parts[0] == "ended")
                let payload = DragGesture.Value(startLocation: .zero, location: CGPoint(x: x, y: y), velocity: velocity)
                switch parts[0] {
                case "changed": gesture.onChangedAction?(payload)
                case "ended":
                    gesture.onEndedAction?(payload)
                    finished?()
                default: break
                }
            })
            out.drag = id
            // How far the pointer moves before the drag begins: a press that
            // moves less stays a tap for the views inside.
            out.params = (out.params ?? []) + [("dragMin", formatNumber(Double(gesture.minimumDistance)))]
        }
        // A pinch: the host reports the magnification since it began
        // ("changed:<m>" as it moves, "ended:<m>" when the fingers lift).
        if node.magnifyChanged != nil || node.magnifyEnded != nil {
            let id = "\(handle()).magnify"
            let changed = node.magnifyChanged
            let ended = node.magnifyEnded
            register(id, { value in
                let parts = value.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, let m = Double(parts[1]) else { return }
                if parts[0] == "changed" { changed?(CGFloat(m)) } else if parts[0] == "ended" { ended?(CGFloat(m)); finished?() }
            })
            out.params = (out.params ?? []) + [("magnify", id)]
        }
        // A long press: the host reports "press:1" when the pointer goes
        // down, "fire" once it has been held long enough without moving
        // away, and "press:0" when it lifts (or the press is lost).
        if let press = node.longPress {
            let id = "\(handle()).longpress"
            register(id, { value in
                switch value {
                case "press:1": press.pressing?(true)
                case "fire": press.perform?()
                case "press:0":
                    press.pressing?(false)
                    finished?()
                default: break
                }
            })
            out.params = (out.params ?? []) + [
                ("longPress", id),
                ("lpMin", formatNumber(press.minimumDuration)),
                ("lpDist", formatNumber(Double(press.maximumDistance))),
            ]
        }
        if let matched = node.matchedGeometry {
            out.params = (out.params ?? []) + [("match", matched.key)]
            if matched.properties != MatchedGeometryProperties.frame.rawValue {
                out.params = (out.params ?? []) + [("matchProps", String(matched.properties))]
            }
            if !matched.isSource { out.params = (out.params ?? []) + [("matchSource", "0")] }
        }
        if node.layoutPriority != 0 {
            out.params = (out.params ?? []) + [("layoutPriority", formatNumber(node.layoutPriority))]
        }
        if node.ignoresSafeArea {
            out.params = (out.params ?? []) + [("safeArea", "ignore")]
        }
        var a11y: [(String, String)] = []
        if let target = node.scrollTarget { a11y.append(("vid", target)) }
        if let label = node.accessibilityLabel { a11y.append(("a11yLabel", label)) }
        if let hint = node.accessibilityHint { a11y.append(("a11yHint", hint)) }
        if let value = node.accessibilityValue { a11y.append(("a11yValue", value)) }
        if let id = node.accessibilityIdentifier { a11y.append(("a11yId", id)) }
        if node.accessibilityHidden { a11y.append(("a11yHidden", "1")) }
        if let children = node.accessibilityChildren { a11y.append(("a11yChildren", children)) }
        // What assistive tech can do with the view: adjust it (the host calls
        // the handler with "increment" or "decrement") and its named actions
        // (one handler each, offered under its name).
        if let adjust = node.accessibilityAdjust {
            let id = "\(handle()).a11yAdjust"
            register(id, { value in
                switch value {
                case "increment": adjust(.increment)
                case "decrement": adjust(.decrement)
                default: break
                }
            })
            a11y.append(("a11yAdjust", id))
        }
        if !node.accessibilityActions.isEmpty {
            var lines: [String] = []
            for (index, action) in node.accessibilityActions.enumerated() {
                let id = "\(handle()).a11yAction\(index)"
                let handler = action.handler
                register(id, { _ in handler() })
                lines.append("\(id)\t\(action.name)")
            }
            a11y.append(("a11yActions", lines.joined(separator: "\n")))
        }
        if !a11y.isEmpty { out.params = (out.params ?? []) + a11y }
        // The view a popover hangs from (hosts that present popovers
        // natively anchor it here; the others ignore it).
        if let popover = node.popoverAnchor { out.params = (out.params ?? []) + [("popover", popover)] }
    }

    // MARK: - Mapping helpers

    /// "#rrggbbaa" for a color (no Foundation formatting here).
    private func hexColor(_ value: Color) -> String { wireHexColor(value) }

    /// A number as a short decimal string ("12.5", "-3", "0").
    private func formatNumber(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        if rounded == rounded.rounded() { return String(Int(rounded)) }
        return String(rounded)
    }

    private func flatColor(_ value: Color) -> IsoFlat_ColorRGBA {
        IsoFlat_ColorRGBA(
            r: Float32(value.red), g: Float32(value.green),
            b: Float32(value.blue), a: Float32(value.alpha))
    }

    private func flatAxis(_ axis: StackAxis) -> IsoFlat_Axis {
        switch axis {
        case .horizontal: return .horizontal
        case .vertical: return .vertical
        case .depth: return .depth
        }
    }

    private func flatAlign(_ alignment: HorizontalAlignment) -> IsoFlat_Align {
        switch alignment.kind {
        case .leading: return .start
        case .center: return .center
        case .trailing: return .end
        }
    }

    private func flatAlign(_ alignment: VerticalAlignment) -> IsoFlat_Align {
        switch alignment.kind {
        case .top: return .start
        case .center: return .center
        case .bottom: return .end
        }
    }

    private func flatShape(_ shape: ShapeKind) -> (IsoFlat_Shape, Double?) {
        switch shape {
        case .rectangle: return (.rect, nil)
        case .roundedRectangle(let radius): return (.rect, Double(radius))
        case .circle: return (.circle, nil)
        case .capsule: return (.capsule, nil)
        case .path: return (.rect, nil)
        }
    }

    /// Flattens a node's children, keying each on its identity relative to
    /// `anchor` (unique among the siblings; position for the runtime's own
    /// nodes). The keys are what the diff matches children on and what hosts
    /// key their components on.
    private func flattenChildren(_ children: [RenderNode], ident: String, anchor: String?) -> [FlatNode] {
        var seen: Set<String> = []
        var out: [FlatNode] = []
        out.reserveCapacity(children.count)
        for (index, child) in children.enumerated() {
            // A reused subtree reached the same way as last pass: its keyed
            // form as it was.
            if child.keepsItsBuild, let path = child.buildPath {
                let id = ObjectIdentifier(child)
                if let entry = flattenCache[id], let keyed = entry.keyed, entry.keyAnchor == anchor, entry.ident == path,
                   entry.stillLive {
                    flattenCacheReached.insert(id)
                    for index in recorders.indices { recorders[index].inner.append(id) }
                    replay(entry.record)
                    liveProbes += entry.probes
                    collectTargets(entry.targets)
                    if let key = keyed.key { seen.insert(key) }
                    passStats.hits += 1
                    out.append(keyed)
                    continue
                }
            }
            var key: String?
            if let path = child.buildPath {
                // Relative to the anchor when the path runs through it
                // ("<anchor>/…"). On UTF-8 bytes: build paths are long, and
                // Character counting and offsetting walk the whole string.
                if let anchor, _byteAfterPrefix(path, anchor) == UInt8(ascii: "/") {
                    let bytes = path.utf8
                    key = String(path[bytes.index(bytes.startIndex, offsetBy: anchor.utf8.count + 1)...])
                } else {
                    key = path
                }
                if !seen.insert(key!).inserted { key = key! + "#\(index)"; seen.insert(key!) }
            }
            var flat = flatten(child, ident: child.buildPath ?? "\(ident)/#\(index)", anchor: anchor)
            flat.setKey(key, fallback: "#\(index)")
            if child.keepsItsBuild, child.buildPath != nil {
                let id = ObjectIdentifier(child)
                if let entry = flattenCache[id] {
                    entry.keyed = flat
                    entry.keyAnchor = anchor
                }
            }
            out.append(flat)
        }
        return out
    }

    /// "n" and a base-36 FNV-1a hash of the identity: short, stable across
    /// frames and processes, and in the [a-z0-9.] alphabet tools scan for.
    private func handlerID(_ ident: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in ident.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return handlePrefix + "n" + String(hash, radix: 36)
    }

    /// What every handler id this encoder makes starts with: "" for a
    /// process's one root; a root of its own beside it (a scene by key) has
    /// its own, so its ids never meet the other's and a host can route an
    /// event by it.
    package var handlePrefix = ""

    private func greediness(_ node: RenderNode) -> (w: Bool, h: Bool) {
        if let known = greedinessMemo[ObjectIdentifier(node)] { return (known.w, known.h) }
        // A reused subtree's root, flattened before: as it was (its subtree is
        // the same), without walking it again.
        if node.keepsItsBuild, let entry = flattenCache[ObjectIdentifier(node)], entry.node === node,
           entry.epoch == node.contentEpoch {
            return (entry.flat.growW, entry.flat.growH)
        }
        var w = node.expandsWidth || node.maxWidth == .infinity
        var h = node.expandsHeight || node.maxHeight == .infinity
        switch node.kind {
        case .scroll(let axis):
            if axis == .vertical { h = true } else { w = true }
        case .spacer:
            if node.spacerAxis == .vertical { h = true }
            if node.spacerAxis == .horizontal { w = true }
        case .shape, .gradient:
            // Shapes fill their proposed space (a fixed frame cancels below).
            w = true
            h = true
        case .geometryReader:
            // Greedy on both axes (core layout's rule) — and greediness must
            // reach the wire so the measured wrapper's ANCESTORS stretch too;
            // a content-sized ancestor would otherwise feed the reader its
            // own content width back, shrinking it geometrically.
            w = true
            h = true
        default:
            break
        }
        // A ViewThatFits is greedy as the candidate the host chooses is: the
        // host applies that one's (its own flags say only its frame's).
        for child in node.children where node.fitsAxes == nil {
            let g = greediness(child)
            w = w || g.w
            h = h || g.h
        }
        if node.fixedWidth != nil { w = false }
        if node.fixedHeight != nil { h = false }
        // A finite maximum height bounds what a greedy descendant takes
        // (`.frame(maxHeight: 92)` around a ScrollView: at most 92, as in
        // SwiftUI), so the views above it are not greedy for it. (They were:
        // a composer's suggestions list, a scroll view so capped, made the
        // composer fill the screen, and the flags its views changed made the
        // host build its field again, which took the keyboard away.)
        if let maxHeight = node.maxHeight, maxHeight.isFinite { h = false }
        greedinessMemo[ObjectIdentifier(node)] = (node, w, h)
        return (w, h)
    }
}

// MARK: - FlatNode

/// The encoder's retained, value-typed mirror of one render node: its own
/// serializable attributes and its child `FlatNode`s; `sameOwnAttributes`
/// compares the own attributes (children excluded) against the previous
/// frame's.
private struct FlatNode {
    var kind: IsoFlat_Kind

    var v: String?
    var num: Double?
    var id: String?
    var fontSize: Double?
    var weight: Int32?
    var color: IsoFlat_ColorRGBA?
    var lines: Int32?
    var shape: IsoFlat_Shape?
    var fill: IsoFlat_ColorRGBA?
    var stroke: IsoFlat_ColorRGBA?
    var strokeWidth: Double?
    var axis: IsoFlat_Axis?
    var spacing: Double?
    var min: Double?
    var src: String?
    var remote: Bool?
    var resizable: Bool?
    var fit: Bool?
    var placeholder: String?
    var edit: String?
    var view: String?
    var options: [String]?
    var params: [(String, String)]?
    var growW: Bool = false
    var growH: Bool = false
    var alignH: IsoFlat_Align?
    var alignV: IsoFlat_Align?
    var shadow: IsoFlat_ShadowSpec?
    var padding: [Double]?
    var width: Double?
    var height: Double?
    var expandW: Bool = false
    var expandH: Bool = false
    var radius: Double?
    var opacity: Double?
    var bg: IsoFlat_ColorRGBA?
    var gradient: String?
    var tap: String?
    var feedback: Int32?
    var style: IsoFlat_PresentationStyle?
    var title: String?
    var message: String?
    var dismiss: String?
    var offsetX: Double?
    var offsetY: Double?
    var scale: Double?
    var drag: String?
    /// The node's identity among its siblings, on the wire (nil for the
    /// runtime's own unkeyed nodes, which hosts key by position).
    var key: String?
    /// What the diff matches this node on among its siblings: the key, or
    /// its position.
    private(set) var matchKey: String = ""
    /// Nonzero on a cached subtree's root: the same token next frame means
    /// the very same subtree (its key aside), which the diff skips.
    var subtreeToken = 0

    var children: [FlatNode] = []

    mutating func setKey(_ key: String?, fallback: String) {
        self.key = key
        matchKey = key ?? fallback
    }

    init(kind: IsoFlat_Kind) { self.kind = kind }

    /// Whether this node's own attributes (children, key and token aside)
    /// are another's: what the diff sends an attributes op for when not.
    /// Compared field by field: it was a string of every attribute, built
    /// for every node on every frame, numbers formatted as text.
    func sameOwnAttributes(as o: FlatNode) -> Bool {
        kind == o.kind && v == o.v && num == o.num && id == o.id && fontSize == o.fontSize
            && weight == o.weight && Self.same(color, o.color) && lines == o.lines && shape == o.shape
            && Self.same(fill, o.fill) && Self.same(stroke, o.stroke) && strokeWidth == o.strokeWidth
            && axis == o.axis && spacing == o.spacing && min == o.min && src == o.src && remote == o.remote
            && resizable == o.resizable && fit == o.fit && placeholder == o.placeholder && edit == o.edit
            && view == o.view && options == o.options && Self.same(params, o.params)
            && growW == o.growW && growH == o.growH && alignH == o.alignH && alignV == o.alignV
            && Self.same(shadow, o.shadow) && padding == o.padding && width == o.width && height == o.height
            && expandW == o.expandW && expandH == o.expandH && radius == o.radius && opacity == o.opacity
            && Self.same(bg, o.bg) && gradient == o.gradient && tap == o.tap && feedback == o.feedback
            && style == o.style && title == o.title && message == o.message && dismiss == o.dismiss
            && offsetX == o.offsetX && offsetY == o.offsetY && scale == o.scale && drag == o.drag
    }

    private static func same(_ a: IsoFlat_ColorRGBA?, _ b: IsoFlat_ColorRGBA?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return a.r == b.r && a.g == b.g && a.b == b.b && a.a == b.a
        default: return false
        }
    }

    private static func same(_ a: IsoFlat_ShadowSpec?, _ b: IsoFlat_ShadowSpec?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?):
            return same(a.color, b.color) && a.radius == b.radius && a.x == b.x && a.y == b.y
        default: return false
        }
    }

    private static func same(_ a: [(String, String)]?, _ b: [(String, String)]?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?):
            return a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: return false
        }
    }
}

/// "#rrggbbaa" for a color (no Foundation formatting here).
/// A scroll edge style's wire name; nil for automatic (the host's own).
func scrollEdgeStyleName(_ style: ScrollEdgeEffectStyle?) -> String? {
    switch style?.kind {
    case .hard?: return "hard"
    case .soft?: return "soft"
    case .automatic?, nil: return nil
    }
}

func wireHexColor(_ value: Color) -> String {
    let digits = Array("0123456789abcdef")
    func pair(_ component: Double) -> String {
        let byte = Int((min(1, max(0, component)) * 255).rounded())
        return String(digits[byte >> 4]) + String(digits[byte & 0xF])
    }
    return "#" + pair(value.red) + pair(value.green) + pair(value.blue) + pair(value.alpha)
}

/// Row actions as a param: per item its index (the event's value), title,
/// symbol, "d" when destructive and its tint ("#rrggbbaa", or empty), the
/// fields record-separated and the items unit-separated.
func encodeRowActions(_ items: [RowActionItem], indices: [Int]? = nil) -> String {
    zip(indices ?? Array(items.indices), items).map { index, item in
        [String(index), item.title, item.symbol ?? "", item.destructive ? "d" : "", item.tint.map(wireHexColor) ?? ""].joined(separator: "\u{1E}")
    }.joined(separator: "\u{1F}")
}

/// Base64 (standard alphabet, padded), without Foundation.
func base64Encoded(_ bytes: [UInt8]) -> String {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
    var out: [UInt8] = []
    out.reserveCapacity((bytes.count + 2) / 3 * 4)
    var index = 0
    while index + 2 < bytes.count {
        let n = UInt32(bytes[index]) << 16 | UInt32(bytes[index + 1]) << 8 | UInt32(bytes[index + 2])
        out += [alphabet[Int(n >> 18 & 63)], alphabet[Int(n >> 12 & 63)], alphabet[Int(n >> 6 & 63)], alphabet[Int(n & 63)]]
        index += 3
    }
    let rest = bytes.count - index
    if rest == 1 {
        let n = UInt32(bytes[index]) << 16
        out += [alphabet[Int(n >> 18 & 63)], alphabet[Int(n >> 12 & 63)], UInt8(ascii: "="), UInt8(ascii: "=")]
    } else if rest == 2 {
        let n = UInt32(bytes[index]) << 16 | UInt32(bytes[index + 1]) << 8
        out += [alphabet[Int(n >> 18 & 63)], alphabet[Int(n >> 12 & 63)], alphabet[Int(n >> 6 & 63)], UInt8(ascii: "=")]
    }
    return String(decoding: out, as: UTF8.self)
}

/// A system colour's name for hosts with the system's colours ("green",
/// "green@0.5" with an opacity on it), or nil for any other colour.
func systemColorName(_ color: Color) -> String? {
    guard let name = color.systemName else { return nil }
    guard color.systemOpacity != 1 else { return name }
    // Two decimals ("0.50"), without Foundation's formatting.
    let hundredths: Int = Int((color.systemOpacity * 100).rounded())
    let whole: String = String(hundredths / 100)
    let fraction: String = String(String(100 + hundredths % 100).dropFirst())
    return name + "@" + whole + "." + fraction
}

// MARK: - The wire format, written by hand

// tree.proto's messages written straight from the encoder's FlatNodes into
// one buffer of the size they come to: no SwiftProtobuf message made per
// node (each with storage of its own, its fields copied in), no sizes worked
// out again at each level of nesting (a deep tree's leaves were measured once
// for every message around them), no array grown as it fills. Two passes over
// the same walk (`_visitNode`): the first measures every message, in the
// order they are written; the second writes them, each one's length taken
// from the first. The bytes are SwiftProtobuf's for the same messages, field
// by field in number order, as tree.proto's readers (the web's flat_tree.js,
// Android's FlatTree.kt, TreeReader.swift) read them.
//
// Not through OutputSpan: on Apple's systems before 26 it is in a
// back-deployment library (libswiftCompatibilitySpan) that an app at
// Isomer's floor (iOS 16) would have to embed. The writer keeps its
// discipline instead: it owns its place in the array's own uninitialized
// storage, can't be copied, and checks every write against the size measured.

/// One operation of a patch (tree.proto's PatchOp): a node replaced (or its
/// attributes alone), or a node's children reordered with the new ones.
private enum _WireOp {
    case node(path: String, node: FlatNode, attrsOnly: Bool)
    case reorder(path: String, order: [Int32], inserts: [FlatNode])
}

/// What the walk writes to: the measuring pass or the writing one.
private protocol _WireSink: ~Copyable {
    mutating func varint(_ field: Int, _ value: UInt64)
    mutating func fixed32(_ field: Int, _ bits: UInt32)
    mutating func fixed64(_ field: Int, _ bits: UInt64)
    mutating func string(_ field: Int, _ value: String)
    mutating func packedDoubles(_ field: Int, _ values: [Double])
    mutating func packedInt32s(_ field: Int, _ values: [Int32])
    /// A nested message starts: its fields follow, until `end()`.
    mutating func begin(_ field: Int)
    mutating func end()
}

/// The bytes a varint of `value` takes.
@inline(__always)
private func _varintSize(_ value: UInt64) -> Int {
    (64 - (value | 1).leadingZeroBitCount + 6) / 7
}

/// The bytes a field's tag takes.
@inline(__always)
private func _tagSize(_ field: Int) -> Int {
    _varintSize(UInt64(field) << 3)
}

/// An int32 field's varint: a negative value sign-extended to 64 bits, as
/// protobuf writes it.
@inline(__always)
private func _int32Bits(_ value: Int32) -> UInt64 {
    UInt64(bitPattern: Int64(value))
}

/// The measuring pass: each message's size, in the order the walk meets
/// them, for the writing pass to write its length from.
private struct _WireSizer: _WireSink, ~Copyable {
    /// The size of the message being measured so far.
    var count = 0
    var sizes: [Int]
    /// The messages around the one being measured: each one's slot in
    /// `sizes` and its size so far.
    private var open: [(slot: Int, outer: Int, field: Int)] = []

    /// Measures into `sizes`' storage, emptied.
    init(reusing sizes: inout [Int]) {
        sizes.removeAll(keepingCapacity: true)
        self.sizes = sizes
        // (Moved out, so the measuring appends to storage no one else holds.)
        sizes = []
    }

    mutating func varint(_ field: Int, _ value: UInt64) { count += _tagSize(field) + _varintSize(value) }
    mutating func fixed32(_ field: Int, _ bits: UInt32) { count += _tagSize(field) + 4 }
    mutating func fixed64(_ field: Int, _ bits: UInt64) { count += _tagSize(field) + 8 }

    mutating func string(_ field: Int, _ value: String) {
        let length = value.utf8.count
        count += _tagSize(field) + _varintSize(UInt64(length)) + length
    }

    mutating func packedDoubles(_ field: Int, _ values: [Double]) {
        guard !values.isEmpty else { return }
        let length = values.count * 8
        count += _tagSize(field) + _varintSize(UInt64(length)) + length
    }

    mutating func packedInt32s(_ field: Int, _ values: [Int32]) {
        guard !values.isEmpty else { return }
        var length = 0
        for value in values { length += _varintSize(_int32Bits(value)) }
        count += _tagSize(field) + _varintSize(UInt64(length)) + length
    }

    mutating func begin(_ field: Int) {
        open.append((sizes.count, count, field))
        sizes.append(0)
        count = 0
    }

    mutating func end() {
        let (slot, outer, field) = open.removeLast()
        let inner = count
        sizes[slot] = inner
        count = outer + _tagSize(field) + _varintSize(UInt64(inner)) + inner
    }
}

/// The writing pass: into the array's uninitialized storage, which it alone
/// writes, each write checked against the size the measuring pass found.
private struct _WireWriter: _WireSink, ~Copyable {
    private let base: UnsafeMutablePointer<UInt8>
    private let capacity: Int
    private let sizes: [Int]
    private var next = 0
    private(set) var position = 0

    init(_ buffer: UnsafeMutableBufferPointer<UInt8>, sizes: [Int]) {
        // (A buffer of no bytes has no address: nothing is written to it.)
        base = buffer.baseAddress ?? UnsafeMutablePointer(bitPattern: 1)!
        capacity = buffer.count
        self.sizes = sizes
    }

    @inline(__always)
    private mutating func room(_ bytes: Int) {
        precondition(position + bytes <= capacity, "the tree's bytes outgrew the size measured")
    }

    @inline(__always)
    private mutating func rawVarint(_ value: UInt64) {
        room(_varintSize(value))
        var value = value
        while value >= 0x80 {
            base[position] = UInt8(truncatingIfNeeded: value) | 0x80
            position += 1
            value >>= 7
        }
        base[position] = UInt8(truncatingIfNeeded: value)
        position += 1
    }

    @inline(__always)
    private mutating func tag(_ field: Int, _ wireType: UInt64) {
        rawVarint(UInt64(field) << 3 | wireType)
    }

    @inline(__always)
    private mutating func raw64(_ bits: UInt64) {
        room(8)
        UnsafeMutableRawPointer(base + position).storeBytes(of: bits.littleEndian, as: UInt64.self)
        position += 8
    }

    mutating func varint(_ field: Int, _ value: UInt64) {
        tag(field, 0)
        rawVarint(value)
    }

    mutating func fixed32(_ field: Int, _ bits: UInt32) {
        tag(field, 5)
        room(4)
        UnsafeMutableRawPointer(base + position).storeBytes(of: bits.littleEndian, as: UInt32.self)
        position += 4
    }

    mutating func fixed64(_ field: Int, _ bits: UInt64) {
        tag(field, 1)
        raw64(bits)
    }

    mutating func string(_ field: Int, _ value: String) {
        let length = value.utf8.count
        tag(field, 2)
        rawVarint(UInt64(length))
        room(length)
        let copied: Void? = value.utf8.withContiguousStorageIfAvailable { bytes in
            if let source = bytes.baseAddress { (base + position).update(from: source, count: length) }
        }
        if copied == nil {
            var at = position
            for byte in value.utf8 {
                base[at] = byte
                at += 1
            }
        }
        position += length
    }

    mutating func packedDoubles(_ field: Int, _ values: [Double]) {
        guard !values.isEmpty else { return }
        tag(field, 2)
        rawVarint(UInt64(values.count * 8))
        for value in values { raw64(value.bitPattern) }
    }

    mutating func packedInt32s(_ field: Int, _ values: [Int32]) {
        guard !values.isEmpty else { return }
        var length = 0
        for value in values { length += _varintSize(_int32Bits(value)) }
        tag(field, 2)
        rawVarint(UInt64(length))
        for value in values { rawVarint(_int32Bits(value)) }
    }

    mutating func begin(_ field: Int) {
        let size = sizes[next]
        next += 1
        tag(field, 2)
        rawVarint(UInt64(size))
    }

    // (Each length was written as the message began; the whole is checked
    // against its size at the end.)
    mutating func end() {}
}

private enum _TreeWire {
    /// A tree.proto Node: the tree `encode(root:)` writes.
    /// (`sizes`: the measuring's storage, kept by the encoder.)
    static func nodeBytes(_ node: FlatNode, sizes: inout [Int]) -> [UInt8] {
        var sizer = _WireSizer(reusing: &sizes)
        _visitNode(node, children: true, &sizer)
        return write(sizer, sizes: &sizes) { _visitNode(node, children: true, &$0) }
    }

    /// A tree.proto Patch of `ops`.
    static func patchBytes(_ ops: [_WireOp], sizes: inout [Int]) -> [UInt8] {
        var sizer = _WireSizer(reusing: &sizes)
        _visitPatch(ops, &sizer)
        return write(sizer, sizes: &sizes) { _visitPatch(ops, &$0) }
    }

    /// What `body` writes (the walk `measured` measured), in an array of
    /// exactly that many bytes; the sizes measured handed back to `sizes`.
    private static func write(
        _ measured: consuming _WireSizer, sizes: inout [Int], _ body: (inout _WireWriter) -> Void
    ) -> [UInt8] {
        let total = measured.count
        sizes = measured.sizes
        return [UInt8](unsafeUninitializedCapacity: total) { buffer, initialized in
            var writer = _WireWriter(buffer, sizes: sizes)
            body(&writer)
            precondition(writer.position == total, "the tree's bytes differ from their size measured")
            initialized = total
        }
    }
}

private func _visitPatch<S: _WireSink & ~Copyable>(_ ops: [_WireOp], _ sink: inout S) {
    for index in ops.indices {
        sink.begin(1)
        switch ops[index] {
        case .node(let path, let node, let attrsOnly):
            if !path.isEmpty { sink.string(1, path) }
            sink.begin(2)
            _visitNode(node, children: !attrsOnly, &sink)
            sink.end()
            if attrsOnly { sink.varint(3, 1) }
        case .reorder(let path, let order, let inserts):
            if !path.isEmpty { sink.string(1, path) }
            sink.packedInt32s(4, order)
            for insert in inserts.indices {
                sink.begin(5)
                _visitNode(inserts[insert], children: true, &sink)
                sink.end()
            }
            sink.varint(6, 1)
        }
        sink.end()
    }
}

/// A Color (proto3 floats: each one that isn't zero; -0 is written).
private func _visitColor<S: _WireSink & ~Copyable>(_ field: Int, _ color: IsoFlat_ColorRGBA, _ sink: inout S) {
    sink.begin(field)
    if color.r.bitPattern != 0 { sink.fixed32(1, color.r.bitPattern) }
    if color.g.bitPattern != 0 { sink.fixed32(2, color.g.bitPattern) }
    if color.b.bitPattern != 0 { sink.fixed32(3, color.b.bitPattern) }
    if color.a.bitPattern != 0 { sink.fixed32(4, color.a.bitPattern) }
    sink.end()
}

/// A Node's fields in number order; its children (field 45) unless
/// `children` is false (an attributes op, whose reader keeps its own).
private func _visitNode<S: _WireSink & ~Copyable>(_ node: borrowing FlatNode, children: Bool, _ sink: inout S) {
    if node.kind != .box { sink.varint(1, UInt64(node.kind.rawValue)) }
    if let v = node.v { sink.string(2, v) }
    if let num = node.num { sink.fixed64(3, num.bitPattern) }
    if let id = node.id { sink.string(4, id) }
    if let size = node.fontSize { sink.fixed64(5, size.bitPattern) }
    if let weight = node.weight { sink.varint(6, _int32Bits(weight)) }
    if let color = node.color { _visitColor(7, color, &sink) }
    if let lines = node.lines { sink.varint(8, _int32Bits(lines)) }
    if let shape = node.shape { sink.varint(9, UInt64(shape.rawValue)) }
    if let fill = node.fill { _visitColor(10, fill, &sink) }
    if let stroke = node.stroke { _visitColor(11, stroke, &sink) }
    if let strokeWidth = node.strokeWidth { sink.fixed64(12, strokeWidth.bitPattern) }
    if let axis = node.axis { sink.varint(13, UInt64(axis.rawValue)) }
    if let spacing = node.spacing { sink.fixed64(14, spacing.bitPattern) }
    if let min = node.min { sink.fixed64(15, min.bitPattern) }
    if let src = node.src { sink.string(16, src) }
    if let remote = node.remote { sink.varint(17, remote ? 1 : 0) }
    if let resizable = node.resizable { sink.varint(18, resizable ? 1 : 0) }
    if let fit = node.fit { sink.varint(19, fit ? 1 : 0) }
    if let placeholder = node.placeholder { sink.string(20, placeholder) }
    if let edit = node.edit { sink.string(21, edit) }
    if let view = node.view { sink.string(22, view) }
    if let options = node.options {
        for index in options.indices { sink.string(23, options[index]) }
    }
    if let params = node.params {
        for index in params.indices {
            sink.begin(24)
            if !params[index].0.isEmpty { sink.string(1, params[index].0) }
            if !params[index].1.isEmpty { sink.string(2, params[index].1) }
            sink.end()
        }
    }
    if node.growW { sink.varint(25, 1) }
    if node.growH { sink.varint(26, 1) }
    if let alignH = node.alignH { sink.varint(27, UInt64(alignH.rawValue)) }
    if let alignV = node.alignV { sink.varint(28, UInt64(alignV.rawValue)) }
    if let shadow = node.shadow {
        sink.begin(29)
        // (Its colour is always set, as the message's field.)
        _visitColor(1, shadow.color, &sink)
        if shadow.radius.bitPattern != 0 { sink.fixed32(2, shadow.radius.bitPattern) }
        if shadow.x.bitPattern != 0 { sink.fixed32(3, shadow.x.bitPattern) }
        if shadow.y.bitPattern != 0 { sink.fixed32(4, shadow.y.bitPattern) }
        sink.end()
    }
    if let padding = node.padding { sink.packedDoubles(30, padding) }
    if let width = node.width { sink.fixed64(31, width.bitPattern) }
    if let height = node.height { sink.fixed64(32, height.bitPattern) }
    if node.expandW { sink.varint(33, 1) }
    if node.expandH { sink.varint(34, 1) }
    if let radius = node.radius { sink.fixed64(35, radius.bitPattern) }
    if let opacity = node.opacity { sink.fixed64(36, opacity.bitPattern) }
    if let bg = node.bg { _visitColor(37, bg, &sink) }
    if let gradient = node.gradient { sink.string(38, gradient) }
    if let tap = node.tap {
        sink.string(39, tap)
        if let feedback = node.feedback { sink.varint(40, _int32Bits(feedback)) }
    }
    if let style = node.style { sink.varint(41, UInt64(style.rawValue)) }
    if let title = node.title { sink.string(42, title) }
    if let message = node.message { sink.string(43, message) }
    if let dismiss = node.dismiss { sink.string(44, dismiss) }
    if children {
        for index in node.children.indices {
            sink.begin(45)
            _visitNode(node.children[index], children: true, &sink)
            sink.end()
        }
    }
    if let offsetX = node.offsetX { sink.fixed64(46, offsetX.bitPattern) }
    if let offsetY = node.offsetY { sink.fixed64(47, offsetY.bitPattern) }
    if let scale = node.scale { sink.fixed64(48, scale.bitPattern) }
    if let drag = node.drag { sink.string(49, drag) }
    if let key = node.key { sink.string(50, key) }
}

/// `.contentShape` set on a tap's label (`Button { } label: { … .contentShape(Circle()) }`):
/// the first one down the tap node's single-child wrappers, stopping at
/// another tap, whose shape is its own.
func contentShape(under node: RenderNode) -> String? {
    var current = node.children.count == 1 ? node.children.first : nil
    while let n = current, n.tapAction == nil {
        if let shape = n.contentShape { return shape }
        current = n.children.count == 1 ? n.children.first : nil
    }
    return nil
}
