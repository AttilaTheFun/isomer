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
    /// value -> handler; "tap" events send an empty value. Every handler of
    /// the tree the encoder retains: registered as kept subtrees come into
    /// it and dropped as they leave it (`retain`, `release`), not made again
    /// each pass.
    public private(set) var handlers: [String: (String) -> Void] = [:]
    /// onAppear handlers of the retained tree, keyed by node path, in the
    /// order they were registered.
    public var appearances: [(id: String, appear: () -> Void)] {
        if let appearanceList { return appearanceList }
        let made = appearanceTable.sorted { $0.value.order < $1.value.order }.map { (id: $0.key, appear: $0.value.appear) }
        appearanceList = made
        return made
    }
    /// What to run when a node recorded in `appearances` is no longer in the
    /// tree (`onDisappear`), by the same id.
    public private(set) var disappearances: [String: () -> Void] = [:]
    /// Which kept subtree registered each handler, appearance and
    /// disappearance: one leaving the tree drops only its own (a subtree
    /// flattened again has registered the same ids already).
    private var handlerOwners: [String: ObjectIdentifier] = [:]
    private var appearanceTable: [String: (order: Int, appear: () -> Void, owner: ObjectIdentifier)] = [:]
    private var appearanceList: [(id: String, appear: () -> Void)]?
    private var appearanceOrder = 0
    private var disappearanceOwners: [String: ObjectIdentifier] = [:]
    /// The handler ids the retained tree holds, with the identity each was
    /// made for and how many kept subtrees hold it: two identities that hash
    /// alike are kept apart.
    private var handleOwners: [String: (ident: String, refs: Int)] = [:]
    /// The handler ids handed out this pass, by node: two nodes of one
    /// identity in a pass are kept apart too.
    private var passHandles: [String: ObjectIdentifier] = [:]
    /// The live values the retained tree read, by probe.
    private var liveProbeTable: [Int: LiveProbe] = [:]

    /// The previous frame's flattened tree, retained so `encodePatch` can diff
    /// against it. Positional-path diff: stable while structure is unchanged
    /// (the common in-place value update — a tap flipping state), full-replaces a
    /// subtree on any kind/child-count change.
    private var previous: Int32?
    /// The retained tree's nodes (FlatStore): the tree last encoded, and the
    /// kept subtrees' flattenings, which are nodes of it.
    private var store = FlatStore()
    /// The kept subtrees' entries by the id of their flattening's root: a
    /// subtree let go is freed down to the kept subtrees still held.
    private var entryRoots: [Int32: FlattenCacheEntry] = [:]
    /// The subtrees the pass replaced, freed once its patch is written.
    private var pendingFree: [Int32] = []
    /// The last pass put in place (`unitUndo`): taken back when a pass
    /// from changes gives up partway (the pass from the top diffs against
    /// the tree as it was).
    private var unitUndo: [(parent: Int32, index: Int, old: Int32)] = []
    /// `encode(root:)` made the registrations another tree's: the next
    /// patch is a whole pass.
    private var registrationsForeign = false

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


    /// The flattened form of the kept subtrees (a reused view's, Reuse.swift;
    /// a view's built in place, InPlace.swift) by node: a subtree the core
    /// handed back unbuilt flattens to what it did last frame, without being
    /// walked again. Each entry is a record in a tree of records: what its
    /// own nodes registered, and the kept subtrees directly inside it. The
    /// tree's registrations are those of the entries reachable from the top
    /// (`retain`, `release`, counted by `refs`): a subtree flattened again
    /// takes its old entry's place under its parent's, and only what left
    /// with it is dropped. Held strongly (identity stays unique) and dropped
    /// when the tree no longer holds it.
    private final class FlattenCacheEntry {
        let node: RenderNode
        let ident: String
        let anchor: String?
        /// The node's `contentEpoch` when flattened: a node below it replaced
        /// in place since (InPlace.swift) makes this stale.
        let epoch: Int
        /// Its flattening's root in the store.
        let root: Int32
        /// What its own nodes registered (not those of the kept subtrees
        /// inside it, which have records of their own).
        let own: FlattenRecord
        /// The kept subtrees directly inside it.
        var inner: [FlattenCacheEntry]
        /// The live values the flattening read (text fields, scrolls, inline
        /// images), its inner subtrees' too: the cached form holds while each
        /// reads the same.
        let probes: [LiveProbe]
        /// The scroll targets inside it.
        let targets: Set<String>
        /// What the geometry readers inside it present.
        let presented: [PendingPresentation]
        /// Its root keyed among its siblings (its key relative to
        /// `keyAnchor`, written on the node), so a pass reaching it again
        /// skips the key work.
        var keyed = false
        var keyAnchor: String?
        /// How many entries (or the top) hold it in the retained tree: its
        /// registrations are the tree's while it is above zero.
        var refs = 0

        init(node: RenderNode, ident: String, anchor: String?, root: Int32, own: FlattenRecord,
             inner: [FlattenCacheEntry], probes: [LiveProbe], targets: Set<String>, presented: [PendingPresentation] = []) {
            self.node = node
            self.ident = ident
            self.anchor = anchor
            self.epoch = node.contentEpoch
            self.root = root
            self.own = own
            self.inner = inner
            self.probes = probes
            self.targets = targets
            self.presented = presented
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
    /// What flattening a subtree's own nodes registered.
    private struct FlattenRecord {
        var handlers: [(String, (String) -> Void)] = []
        var appearances: [(String, () -> Void)] = []
        var disappearances: [(String, () -> Void)] = []
        /// Handler ids, with the identity each was made for.
        var handles: [(String, String)] = []
        var probes: [LiveProbe] = []
    }
    /// A kept subtree being flattened: its own registrations and the kept
    /// subtrees met directly inside it.
    private struct Recorder {
        var record = FlattenRecord()
        var inner: [FlattenCacheEntry] = []
    }
    private var flattenCache: [ObjectIdentifier: FlattenCacheEntry] = [:]
    private var recorders: [Recorder] = []
    /// The top of the retained tree: the presentations' registrations, the
    /// root's entry and the presented contents' (`topPass`).
    private var topEntry: FlattenCacheEntry?
    /// The nodes flattened as kept subtrees though no view keeps them: the
    /// root, and each presented layer's content.
    private var forcedKept: Set<ObjectIdentifier> = []
    /// The presentations the retained tree layers over the root.
    private var encodedPresentations: [String] = []
    /// What the geometry readers met in this pass present.
    private var readersPresent: [PendingPresentation] = []
    /// Bumped by nodes whose flattened form is built from live runtime
    /// state (a geometry reader's content, built for its measured size):
    /// subtrees holding one are flattened afresh every pass. Nodes that only
    /// read a few live values (text fields, scrolls) leave a `LiveProbe`
    /// instead, and their subtrees stay cached while the values hold.
    private var flattenVolatility = 0
    /// Handler ids made again for a second identity that hashed alike.
    private var handleCollisions = 0

    public init() {}

    /// Encode a drawn subtree as the semantic host view it replaced (its
    /// `semanticNode`): the tree as the app means it, whatever the renderer
    /// drew, for a driver reading the screen (drive/driver). Off for
    /// renderers.
    package var semantic = false

    /// Off: a navigation stack's levels kept hidden under its top
    /// (NavigationLevels.swift) are left out, with the params naming them:
    /// the tree as a host shows it, for a driver reading the screen.
    package var showsHiddenNavigationLevels = true

    /// How many of a `navstack` node's last children are levels kept hidden.
    private func _hiddenNavigationLevelCount(_ node: RenderNode) -> Int {
        guard case .hostView(let spec) = node.kind, spec.kind == "navstack",
              let count = spec.params["hiddenLevels"].flatMap(Int.init) else { return 0 }
        return min(count, node.children.count)
    }

    /// The runtime's `revealEpoch` this encoder last flattened for.
    private var revealEpoch = 0

    /// A driver's reveal since the last pass: the cached subtrees, flattened
    /// without its mark, are flattened again.
    private func noteReveal() {
        let epoch = Runtime.shared.revealEpoch
        if epoch != revealEpoch {
            revealEpoch = epoch
            resetRegistrations()
            flattenCache = [:]
            entryRoots = [:]
        }
    }

    /// Drop the retained tree so the next `encodePatch` re-sends the full tree as
    /// a single root op (e.g. after the consumer resets, or a bundle reload).
    public func resetRetainedTree() {
        previous = nil
        resetRegistrations()
        flattenCache = [:]
        store = FlatStore()
        entryRoots = [:]
        pendingFree = []
    }

    // MARK: - Registrations: a tree of records

    /// Forgets every registration and hold (a whole pass makes them again).
    private func resetRegistrations() {
        handlers = [:]
        handlerOwners = [:]
        appearanceTable = [:]
        appearanceList = nil
        disappearances = [:]
        disappearanceOwners = [:]
        handleOwners = [:]
        liveProbeTable = [:]
        for entry in flattenCache.values { entry.refs = 0 }
        topEntry = nil
        appearancesChanged = true
    }

    /// One more hold on `entry`: the first makes its registrations, and its
    /// inner subtrees', the tree's.
    private func retain(_ entry: FlattenCacheEntry) {
        entry.refs += 1
        guard entry.refs == 1 else { return }
        let owner = ObjectIdentifier(entry)
        for (id, handler) in entry.own.handlers {
            handlers[id] = handler
            handlerOwners[id] = owner
        }
        if !entry.own.appearances.isEmpty || !entry.own.disappearances.isEmpty {
            for (id, appear) in entry.own.appearances {
                appearanceOrder &+= 1
                appearanceTable[id] = (appearanceOrder, appear, owner)
            }
            for (id, disappear) in entry.own.disappearances {
                disappearances[id] = disappear
                disappearanceOwners[id] = owner
            }
            appearanceList = nil
            appearancesChanged = true
        }
        for (handle, ident) in entry.own.handles {
            handleOwners[handle] = (ident, (handleOwners[handle]?.refs ?? 0) + 1)
        }
        for probe in entry.own.probes { liveProbeTable[probe.id] = probe }
        for inner in entry.inner { retain(inner) }
    }

    /// One hold on `entry` let go: the last drops its registrations (those
    /// no other entry made since) and its inner subtrees' holds, and the
    /// entry itself.
    private func release(_ entry: FlattenCacheEntry) {
        entry.refs -= 1
        guard entry.refs == 0 else { return }
        let owner = ObjectIdentifier(entry)
        for (id, _) in entry.own.handlers where handlerOwners[id] == owner {
            handlers[id] = nil
            handlerOwners[id] = nil
        }
        if !entry.own.appearances.isEmpty || !entry.own.disappearances.isEmpty {
            for (id, _) in entry.own.appearances where appearanceTable[id]?.owner == owner { appearanceTable[id] = nil }
            for (id, _) in entry.own.disappearances where disappearanceOwners[id] == owner {
                disappearances[id] = nil
                disappearanceOwners[id] = nil
            }
            appearanceList = nil
            appearancesChanged = true
        }
        for (handle, _) in entry.own.handles {
            if let held = handleOwners[handle] {
                handleOwners[handle] = held.refs <= 1 ? nil : (held.ident, held.refs - 1)
            }
        }
        for probe in entry.own.probes { liveProbeTable[probe.id] = nil }
        for inner in entry.inner { release(inner) }
        if flattenCache[ObjectIdentifier(entry.node)] === entry { flattenCache[ObjectIdentifier(entry.node)] = nil }
    }

    /// Frees the subtree at `id`, down to the kept subtrees still held (a
    /// subtree flattened again shares those with the one it replaced).
    private func freeSubtree(_ id: Int32) {
        if let entry = entryRoots[id] {
            if entry.refs > 0 { return }
            entryRoots[id] = nil
            if flattenCache[ObjectIdentifier(entry.node)] === entry { flattenCache[ObjectIdentifier(entry.node)] = nil }
        }
        guard store.contains(id) else { return }
        let children = store.nodes[Int(id)].children
        store.remove(id)
        for child in children { freeSubtree(child) }
    }

    /// The top flattened afresh: the root (its kept subtrees as they are)
    /// and the presented layers over it, held in place of the old top.
    private func topPass(_ root: RenderNode) -> Int32 {
        recorders = [Recorder()]
        let tree = flattenRoot(root)
        let top = recorders.removeLast()
        let entry = FlattenCacheEntry(node: root, ident: "top", anchor: nil, root: tree, own: top.record,
                                      inner: top.inner, probes: [], targets: [])
        retain(entry)
        if let old = topEntry { release(old) }
        topEntry = entry
        encodedPresentations = Runtime.shared.pendingPresentations.map(\.id)
        return tree
    }

    // MARK: - Full-tree encode

    /// Encodes `root` (with any pending presentations layered over it) as a
    /// `Node` root. Unchanged from the pre-diff wire format.
    public func encode(root: RenderNode) -> [UInt8] {
        // Flattened by an encoder of its own (this one's retained tree is
        // the host's), whose registrations become this one's: the next
        // patch is made whole.
        let whole = FlatTreeEncoder()
        whole.handlePrefix = handlePrefix
        whole.semantic = semantic
        whole.showsHiddenNavigationLevels = showsHiddenNavigationLevels
        let bytes = whole.encodeWhole(root)
        handlers = whole.handlers
        appearanceTable = whole.appearanceTable
        appearanceList = nil
        disappearances = whole.disappearances
        registrationsForeign = true
        return bytes
    }

    /// The whole tree's bytes, from a new encoder.
    private func encodeWhole(_ root: RenderNode) -> [UInt8] {
        noteReveal()
        let tree = topPass(root)
        return _TreeWire.nodeBytes(store, tree, sizes: &wireSizes)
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
        lastPassKind = .whole
        // From the top when the tree is new to this encoder (or a driver's
        // reveal changed how it reads): what the oracle of the other kinds
        // of pass does every time (`incrementalEnabled` off).
        let whole: String? = !incrementalEnabled ? "off" : semantic ? "semantic" : previous == nil ? "no tree"
            : runtime.revealEpoch != revealEpoch ? "a reveal" : registrationsForeign ? "a whole encode in between" : nil
        if whole == nil, let previous {
            // A frame built in place, after the one this encoder encoded
            // last: its changes alone, where they are in the retained tree.
            let changes = runtime.frameChanges
            incrementalRefusal = changes == nil ? "no changes said" : encodedRoot !== root ? "the root built again"
                : encodedSerial &+ 1 != runtime.frameSerial ? "not the next frame"
                : encodedPresentations != runtime.pendingPresentations.map(\.id) || runtime.pendingPresentations.contains(where: \.inReader) ? "the presentations" : nil
            readersPresent.removeAll(keepingCapacity: true)
            Self.phaseProbe?("checked")
            unitUndo.removeAll(keepingCapacity: true)
            if incrementalRefusal == nil, let changes, let ops = encodeChanges(changes, root: root, previous: previous), readersPresent.isEmpty {
                Self.phaseProbe?("changes")
                lastPassKind = .changes
                return finishPass(root, ops)
            }
            // What a pass from changes put in place, taken back.
            for undo in unitUndo.reversed() {
                if undo.parent < 0 { self.previous = undo.old } else { store.nodes[Int(undo.parent)].children[undo.index] = undo.old }
            }
            unitUndo.removeAll(keepingCapacity: true)
            pendingFree.removeAll(keepingCapacity: true)
            // Otherwise from the top: the root's own nodes flattened again,
            // its kept subtrees as they are, the registrations of those that
            // came and went made and dropped.
            lastPassKind = .top
            greedinessMemo.removeAll(keepingCapacity: true)
            let tree = topPass(root)
            var ops: [_WireOp] = []
            diffedNodes = 0
            diff(previous, tree, path: "n", &ops)
            pendingFree.append(previous)
            self.previous = tree
            return finishPass(root, ops)
        }
        incrementalRefusal = whole
        noteReveal()
        resetRegistrations()
        registrationsForeign = false
        let tree = topPass(root)
        if Runtime.shared.frameLog != nil {
            let stale = passStats.stale.prefix(6).joined(separator: ", ") + (passStats.stale.count > 6 ? " (+\(passStats.stale.count - 6))" : "")
            Runtime.shared.host?.log("[encode] flattened \(passStats.nodes) nodes | cached subtrees replayed \(passStats.hits), flattened again \(passStats.stale.count): \(stale.isEmpty ? "-" : stale) | new \(passStats.fresh.count): \(passStats.fresh.prefix(4).joined(separator: ", "))")
        }
        var ops: [_WireOp] = []
        diffedNodes = 0
        diff(previous, tree, path: "n", &ops)
        if let previous { pendingFree.append(previous) }
        previous = tree
        // What no hold reaches (a rebuilt row's old subtree) goes.
        flattenCache = flattenCache.filter { $0.value.refs > 0 }
        return finishPass(root, ops)
    }

    /// The pass's counts, its check against a whole pass, and its bytes.
    private func finishPass(_ root: RenderNode, _ ops: [_WireOp]) -> [UInt8] {
        lastPassIncremental = lastPassKind == .changes
        lastPassFlattened = passStats.nodes
        lastPassReplayed = passStats.hits
        if verifyIncremental, lastPassKind != .whole { verifyAgainstWholePass(root) }
        Runtime.shared.noteFrameDiff(nodes: diffedNodes, ops: ops.count,
                                     wholeBecause: lastPassKind == .changes ? nil : lastPassKind == .top ? "top: " + (incrementalRefusal ?? "") : incrementalRefusal ?? "")
        let bytes = _TreeWire.patchBytes(store, ops, sizes: &wireSizes)
        Self.phaseProbe?("wire")
        // The subtrees replaced, now the patch is written.
        for id in pendingFree { freeSubtree(id) }
        pendingFree.removeAll(keepingCapacity: true)
        Self.phaseProbe?("free")
        return bytes
    }

    /// What kind of pass the last `encodePatch` was: from the frame's changes
    /// alone; from the top, the root's own nodes flattened again and its kept
    /// subtrees as they were; or whole, everything flattened and registered
    /// again (a new tree, and the oracle the others are checked against).
    package enum PassKind: String { case changes, top, whole }
    package private(set) var lastPassKind = PassKind.whole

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
    /// The kept subtrees being flattened, innermost last (a probe's owner).
    private var flatteningOwners: [RenderNode] = []

    /// The patch for a frame built in place: each node it changed (the
    /// nearest kept subtree around it) flattened again where it stands,
    /// diffed against what was there, and its entry put in its old one's
    /// place under the entry holding it; the rest of the retained tree is
    /// neither flattened, compared nor registered again. Nil when a change
    /// can't be placed that way (the pass is then made from the top).
    private func encodeChanges(_ changes: [_TreeChange], root: RenderNode, previous: Int32) -> [_WireOp]? {
        // Each change's unit: the nearest node at or above it whose
        // flattening is kept whole (a view's), and where it stands.
        struct Unit {
            let old: RenderNode
            let new: RenderNode
            let trail: [RenderNode]
            let position: [Int]
            let ident: String
            let anchor: String?
            /// A node changed where it stands that no view keeps (an animated
            /// offset's box): flattened alone, its kept subtrees as they are,
            /// when it registers nothing of its own.
            var light = false
        }
        greedinessMemo.removeAll(keepingCapacity: true)
        passHandles.removeAll(keepingCapacity: true)
        liveProbes.removeAll(keepingCapacity: true)
        defer { greedinessMemo.removeAll(keepingCapacity: true) }
        let base: [Int] = Runtime.shared.pendingPresentations.isEmpty ? [] : [0]
        func unitsOf(_ changes: [_TreeChange]) -> [Unit]? {
            var units: [Unit] = []
            for change in changes {
                var old = change.old
                var new = change.new
                var trail = change.trail
                if old === new, !old.keepsItsBuild, !forcedKept.contains(ObjectIdentifier(old)),
                   let placed = place(old, trail: trail, root: root) {
                    units.append(Unit(old: old, new: new, trail: trail, position: base + placed.position,
                                      ident: placed.ident, anchor: placed.anchor, light: true))
                    continue
                }
                // A node changed where it stands that is no view's: the view's
                // around it (the root's, at the least).
                while !old.keepsItsBuild && !(old === root && forcedKept.contains(ObjectIdentifier(root))) {
                    guard let parent = trail.popLast() else { _ = refuse("no view around a change"); return nil }
                    old = parent
                    new = parent
                }
                if old === root {
                    guard let entry = flattenCache[ObjectIdentifier(root)], entry.node === root else {
                        _ = refuse("no flattening kept for the root")
                        return nil
                    }
                    units.append(Unit(old: root, new: root, trail: [], position: base, ident: entry.ident, anchor: entry.anchor))
                    continue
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
                units.append(Unit(old: old, new: new, trail: trail, position: base + placed.position, ident: placed.ident, anchor: placed.anchor))
            }
            // One inside another is flattened with it.
            return units.filter { unit in
                !units.contains { other in
                    other.position.count < unit.position.count && Array(unit.position.prefix(other.position.count)) == other.position
                }
            }
        }
        /// The entry holding `entry` among its inner subtrees: the nearest
        /// kept node's above it that does.
        func holder(of entry: FlattenCacheEntry, trail: [RenderNode]) -> FlattenCacheEntry? {
            if let topEntry, topEntry.inner.contains(where: { $0 === entry }) { return topEntry }
            for node in trail.reversed() {
                if let above = flattenCache[ObjectIdentifier(node)], above.node === node,
                   above.inner.contains(where: { $0 === entry }) {
                    return above
                }
            }
            return nil
        }
        guard var units = unitsOf(changes) else { return nil }
        var ops: [_WireOp] = []
        diffedNodes = 0
        var done: [[Int]] = []
        for round in 0..<3 {
            for unit in units where !done.contains(unit.position) {
                done.append(unit.position)
                if unit.light {
                    guard let oldFlat = nodeID(at: unit.position[...]) else { return refuse("not in the retained tree") }
                    recorders = [Recorder()]
                    targetCollectors.append([])
                    let flat = flatten(unit.new, ident: unit.ident, anchor: unit.anchor)
                    let targets = targetCollectors.removeLast()
                    let made = recorders.removeLast()
                    // Nothing of its own registered, and every kept subtree
                    // in it the one already held there.
                    guard made.record.handlers.isEmpty, made.record.handles.isEmpty, made.record.probes.isEmpty,
                          made.record.appearances.isEmpty, made.record.disappearances.isEmpty,
                          made.inner.allSatisfy({ $0.refs > 0 }), targets.isEmpty,
                          store.nodes[Int(flat)].growW == store.nodes[Int(oldFlat)].growW,
                          store.nodes[Int(flat)].growH == store.nodes[Int(oldFlat)].growH else {
                        return refuse("a moved node registers, or holds a subtree new to the tree")
                    }
                    store.nodes[Int(flat)].setKey(store.nodes[Int(oldFlat)].key, fallback: store.nodes[Int(oldFlat)].matchKey)
                    diff(oldFlat, flat, path: Self.wirePath(unit.position), &ops)
                    putInPlace(flat, at: unit.position[...])
                    continue
                }
                guard let oldFlat = nodeID(at: unit.position[...]),
                      let old = flattenCache[ObjectIdentifier(unit.old)], old.node === unit.old else { return refuse("not in the retained tree") }
                guard let parent = holder(of: old, trail: unit.trail) else { return refuse("held by no entry above it") }
                let collisionsBefore = handleCollisions
                recorders = [Recorder()]
                targetCollectors.append([])
                Self.phaseProbe?("before flatten")
                let flat = flatten(unit.new, ident: unit.ident, anchor: unit.anchor)
                Self.phaseProbe?("flatten")
                let targets = targetCollectors.removeLast()
                let made = recorders.removeLast()
                guard made.inner.count == 1, let fresh = made.inner.first, fresh.node === unit.new,
                      made.record.handlers.isEmpty, made.record.handles.isEmpty, made.record.probes.isEmpty,
                      made.record.appearances.isEmpty, made.record.disappearances.isEmpty else {
                    return refuse("flattened as no kept subtree")
                }
                guard handleCollisions == collisionsBefore,
                      targets == old.targets,
                      // Its size behaviour, which the nodes above it read.
                      store.nodes[Int(flat)].growW == store.nodes[Int(oldFlat)].growW,
                      store.nodes[Int(flat)].growH == store.nodes[Int(oldFlat)].growH else {
                    return refuse("a changed node's handler ids collide, its scroll targets or its size behaviour changed")
                }
                store.nodes[Int(flat)].setKey(store.nodes[Int(oldFlat)].key, fallback: store.nodes[Int(oldFlat)].matchKey)
                fresh.keyed = true
                fresh.keyAnchor = unit.anchor
                // Its entry where the old one was: what came with it is
                // registered, what left with the old one dropped.
                if fresh !== old, let index = parent.inner.firstIndex(where: { $0 === old }) {
                    parent.inner[index] = fresh
                    retain(fresh)
                    release(old)
                }
                Self.phaseProbe?("before diff")
                diff(oldFlat, flat, path: Self.wirePath(unit.position), &ops)
                Self.phaseProbe?("diff")
                Self.phaseProbe?("before replace")
                putInPlace(flat, at: unit.position[...])
                Self.phaseProbe?("replace")
            }
            // Live values read outside what changed (a field's text the host
            // changed, with no view around it built again): the subtrees
            // that read them, flattened again too.
            let stale = liveProbeTable.values.filter { $0.read() != $0.value }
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
        return ops
    }

    /// The node at `position` in the retained tree.
    private func nodeID(at position: ArraySlice<Int>) -> Int32? {
        guard var id = previous else { return nil }
        for index in position {
            let children = store.nodes[Int(id)].children
            guard children.indices.contains(index) else { return nil }
            id = children[index]
        }
        return id
    }

    /// `id` put at `position` in the retained tree, the subtree there freed
    /// once the patch is written (and the change noted, to take back).
    private func putInPlace(_ id: Int32, at position: ArraySlice<Int>) {
        guard let old = nodeID(at: position) else { return }
        if position.isEmpty {
            unitUndo.append((-1, 0, old))
            previous = id
        } else {
            guard let parent = nodeID(at: position.dropLast()) else { return }
            unitUndo.append((parent, position.last!, old))
            store.nodes[Int(parent)].children[position.last!] = id
        }
        if old != id { pendingFree.append(old) }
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
    /// A shape or gradient in an app's own shape (a path of its `path(in:)`).
    private static func isCustomShape(_ decoration: RenderNode) -> Bool {
        if case .shape(.path, _, _) = decoration.kind { return true }
        if case .gradient(.path, _) = decoration.kind { return true }
        return false
    }

    private static func collapsesToFill(_ decoration: RenderNode) -> Bool {
        // An app's own shape stays a layer: a box's fill is a rectangle (or
        // a built-in shape's corners), and its path would be lost.
        if isCustomShape(decoration) { return false }
        if case .shape(_, let fill, _) = decoration.kind, fill != nil { return true }
        if case .gradient(_, let paint) = decoration.kind { return paint.material == nil }
        return false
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
        check.showsHiddenNavigationLevels = showsHiddenNavigationLevels
        let whole = check.flattenForCheck(root)
        let a = _TreeWire.nodeBytes(store, incremental, sizes: &wireSizes)
        let b = _TreeWire.nodeBytes(check.store, whole, sizes: &wireSizes)
        Self.totalIncrementalPasses += 1
        if a != b || Set(check.handlers.keys) != Set(handlers.keys)
            || Set(check.appearances.map(\.id)) != Set(appearances.map(\.id))
            || Set(check.disappearances.keys) != Set(disappearances.keys) {
            incrementalMismatches += 1
            Self.totalIncrementalMismatches += 1
            Runtime.shared.host?.log("[encode] a pass from changes differs from a whole pass")
        }
    }

    private func flattenForCheck(_ root: RenderNode) -> Int32 {
        resetRegistrations()
        return topPass(root)
    }

    // MARK: - Diff

    /// The nodes the last `encodePatch` compared (the render log's, and
    /// tests'): a subtree kept from last frame as it was counts nothing.
    package private(set) var diffedNodes = 0
    /// The nodes the last `encodePatch` flattened, and the cached subtrees
    /// it replayed instead (tests' and benchmarks').
    /// The nodes the store holds (the retained tree's): what a long run
    /// must not grow past the tree.
    package var retainedNodeCount: Int { store.count }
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
        _ old: Int32?, _ new: Int32, path: String, _ ops: inout [_WireOp]
    ) {
        // The same node as last frame (a kept subtree met again): nothing
        // in it changed.
        if let old, old == new { return }
        // (Read in place: a node passed by value is a copy of every string
        // and array it holds, each retained.)
        guard let old, store.nodes.withUnsafeBufferPointer({ $0[Int(old)].kind == $0[Int(new)].kind }) else {
            diffedNodes &+= 1
            ops.append(.node(path: path, node: new, attrsOnly: false))
            return
        }
        diffedNodes &+= 1
        let (same, oldChildren, newChildren) = store.nodes.withUnsafeBufferPointer { nodes in
            (FlatNode.sameOwnAttributes(nodes.baseAddress! + Int(old), nodes.baseAddress! + Int(new)),
             nodes[Int(old)].children, nodes[Int(new)].children)
        }
        if !same {
            ops.append(.node(path: path, node: new, attrsOnly: true))
        }
        // Where each new child was among the old ones (-1: it is new).
        var sameOrder = oldChildren.count == newChildren.count
        if sameOrder {
            sameOrder = store.nodes.withUnsafeBufferPointer { nodes in
                for index in newChildren.indices where oldChildren[index] != newChildren[index]
                    && nodes[Int(oldChildren[index])].matchKey != nodes[Int(newChildren[index])].matchKey {
                    return false
                }
                return true
            }
        }
        if sameOrder {
            for index in newChildren.indices {
                diff(oldChildren[index], newChildren[index], path: "\(path).\(index)", &ops)
            }
            return
        }
        // No children left: a plain replace (an `order` op is never empty,
        // so readers can tell one by its entries).
        if newChildren.isEmpty {
            ops.append(.node(path: path, node: new, attrsOnly: false))
            return
        }
        var order: [Int32] = []
        order.reserveCapacity(newChildren.count)
        var inserts: [Int32] = []
        store.nodes.withUnsafeBufferPointer { nodes in
            var oldIndex: [String: Int] = [:]
            oldIndex.reserveCapacity(oldChildren.count)
            for (index, child) in oldChildren.enumerated() { oldIndex[nodes[Int(child)].matchKey] = index }
            for child in newChildren {
                if let index = oldIndex[nodes[Int(child)].matchKey], nodes[Int(oldChildren[index])].kind == nodes[Int(child)].kind {
                    order.append(Int32(index))
                } else {
                    order.append(-1)
                    inserts.append(child)
                }
            }
        }
        ops.append(.reorder(path: path, order: order, inserts: inserts))
        for (index, child) in newChildren.enumerated() where order[index] >= 0 {
            diff(oldChildren[Int(order[index])], child, path: "\(path).\(index)", &ops)
        }
    }

    // MARK: - Flatten (RenderNode -> FlatNode)

    /// Flattens `root` and layers any pending presentations over it exactly as
    /// the wire format expects (each a `presentation` node over the root inside a
    /// depth stack), collecting handlers/appearances as it goes.
    private func flattenRoot(_ root: RenderNode) -> Int32 {
        greedinessMemo.removeAll(keepingCapacity: true)
        passHandles.removeAll(keepingCapacity: true)
        liveProbes.removeAll(keepingCapacity: true)
        defer { greedinessMemo.removeAll(keepingCapacity: true) }
        // The root and the presented contents are kept subtrees of their own,
        // held by the top.
        let runtime = Runtime.shared
        runtime.pendingPresentations.removeAll(where: \.inReader)
        readersPresent.removeAll(keepingCapacity: true)
        forcedKept = Set([ObjectIdentifier(root)] + runtime.pendingPresentations.map { ObjectIdentifier($0.content) })
        let rootNode = flatten(root, ident: root.buildPath ?? "n", anchor: root.buildPath)
        store.nodes[Int(rootNode)].setKey(nil, fallback: "#0")
        presentReaders()

        defer { runtime.topPresentationDismiss = runtime.pendingPresentations.last?.dismiss }
        guard !runtime.pendingPresentations.isEmpty else { return rootNode }

        var layers: [Int32] = [rootNode]
        // By index: a reader in what is presented may present something too.
        var index = 0
        while index < runtime.pendingPresentations.count {
            let presentation = runtime.pendingPresentations[index]
            index += 1
            let dismissID = "presentation.\(presentation.id)"
            let dismiss = presentation.dismiss
            register(dismissID, { _ in dismiss() })
            let content = flatten(
                presentation.content, ident: presentation.content.buildPath ?? "p.\(presentation.id)",
                anchor: presentation.content.buildPath)
            store.nodes[Int(content)].setKey(nil, fallback: "#0")
            presentReaders()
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
                if presentation.content.presentationDismissDisabled { node.params = [("nodismiss", "1")] }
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
            layers.append(store.add(node))
        }
        var wrapper = FlatNode(kind: .stack)
        wrapper.axis = .depth
        wrapper.growW = true
        wrapper.growH = true
        wrapper.children = layers
        return store.add(wrapper)
    }

    /// What the readers just flattened present, over what there is.
    private func presentReaders() {
        for var presentation in readersPresent {
            presentation.inReader = true
            Runtime.shared.pendingPresentations.append(presentation)
            forcedKept.insert(ObjectIdentifier(presentation.content))
        }
        readersPresent.removeAll(keepingCapacity: true)
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    /// `ident` is the node's identity (its build path, or its parent's with
    /// its position for the nodes the runtime synthesizes); handler ids
    /// derive from it, so they hold while rows move around the node.
    /// `anchor` is the nearest build path above, which children's keys are
    /// written relative to.
    private func flatten(_ node: RenderNode, ident: String, anchor: String?) -> Int32 {
        if semantic, let original = node.semanticNode { return flatten(original, ident: ident, anchor: anchor) }
        let id = ObjectIdentifier(node)
        guard node.keepsItsBuild || forcedKept.contains(id) else { return flattenNode(node, ident: ident, anchor: anchor) }
        if let entry = flattenCache[id], entry.ident == ident, entry.anchor == anchor, entry.stillLive {
            // Its registrations are the tree's while an entry holds it.
            recorders[recorders.count - 1].inner.append(entry)
            liveProbes += entry.probes
            collectTargets(entry.targets)
            if !entry.presented.isEmpty { readersPresent += entry.presented }
            passStats.hits += 1
            return entry.root
        }
        if Runtime.shared.frameLog != nil {
            if flattenCache[id] != nil { passStats.stale.append(_pathTail(ident, 2)) }
            else { passStats.fresh.append(_pathTail(ident, 3)) }
        }
        recorders.append(Recorder())
        let volatilityBefore = flattenVolatility
        let probesBefore = liveProbes.count, presentedBefore = readersPresent.count
        targetCollectors.append([])
        flatteningOwners.append(node)
        let flat = flattenNode(node, ident: ident, anchor: anchor)
        flatteningOwners.removeLast()
        let targets = targetCollectors.removeLast()
        let made = recorders.removeLast()
        if flattenVolatility == volatilityBefore {
            let entry = FlattenCacheEntry(node: node, ident: ident, anchor: anchor, root: flat, own: made.record,
                                          inner: made.inner, probes: Array(liveProbes[probesBefore...]), targets: targets,
                                          presented: Array(readersPresent[presentedBefore...]))
            flattenCache[id] = entry
            entryRoots[flat] = entry
            recorders[recorders.count - 1].inner.append(entry)
        } else {
            // Not kept: what it registered is the enclosing subtree's own.
            merge(made)
        }
        return flat
    }

    /// Scroll targets met (or replayed): every scroll and cached subtree being
    /// flattened holds them.
    private func collectTargets(_ targets: Set<String>) {
        guard !targets.isEmpty else { return }
        for index in targetCollectors.indices { targetCollectors[index].formUnion(targets) }
    }

    /// A registration of the kept subtree being flattened (made the tree's
    /// when its entry is held, `retain`).
    private func register(_ id: String, _ handler: @escaping (String) -> Void) {
        recorders[recorders.count - 1].record.handlers.append((id, handler))
    }

    private func recordAppearance(_ id: String, _ appear: @escaping () -> Void, _ disappear: (() -> Void)?) {
        recorders[recorders.count - 1].record.appearances.append((id, appear))
        if let disappear { recorders[recorders.count - 1].record.disappearances.append((id, disappear)) }
    }

    private func recordHandle(_ handle: String, ident: String) {
        recorders[recorders.count - 1].record.handles.append((handle, ident))
    }

    private func recordProbe(_ probe: LiveProbe) {
        liveProbes.append(probe)
        recorders[recorders.count - 1].record.probes.append(probe)
    }

    /// A subtree flattened but not kept: its registrations and inner
    /// subtrees are the enclosing one's.
    private func merge(_ made: Recorder) {
        let index = recorders.count - 1
        recorders[index].record.handlers += made.record.handlers
        recorders[index].record.appearances += made.record.appearances
        recorders[index].record.disappearances += made.record.disappearances
        recorders[index].record.handles += made.record.handles
        recorders[index].record.probes += made.record.probes
        recorders[index].inner += made.inner
    }

    private func flattenNode(_ node: RenderNode, ident: String, anchor: String?) -> Int32 {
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
            let me = ObjectIdentifier(node)
            // Another identity's (or another node's this pass): the next.
            while handleOwners[made].map({ $0.ident != ident }) ?? false || passHandles[made].map({ $0 != me }) ?? false {
                made = handlerID(ident) + "d\(n)"
                n += 1
                handleCollisions &+= 1
            }
            passHandles[made] = me
            recordHandle(made, ident: ident)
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
            recordProbe(LiveProbe(read: readSize, value: readSize(), owner: flatteningOwners.last))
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
            let runtime = Runtime.shared, presented = runtime.pendingPresentations.count
            let content = build(size, measured ? origin : nil)
            if runtime.pendingPresentations.count > presented {
                readersPresent += runtime.pendingPresentations[presented...]
                runtime.pendingPresentations.removeLast(runtime.pendingPresentations.count - presented)
            }
            out.children = flattenChildren([content], ident: ident, anchor: childAnchor)
            return store.add(out)
        }

        var out = FlatNode(kind: .box)
        // A scroll: the targets inside it, for its scroll requests.
        var isScroll = false
        if case .scroll = node.kind { isScroll = true; targetCollectors.append([]) }
        // (A driver's encoder: a stack's levels kept hidden left out, as a
        // host leaves them unshown.)
        let hiddenTail = showsHiddenNavigationLevels ? 0 : _hiddenNavigationLevelCount(node)
        out.children = flattenChildren(hiddenTail > 0 ? Array(node.children.dropLast(hiddenTail)) : node.children,
                                       ident: ident, anchor: childAnchor)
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
        // (Marked on the layer's node in place: a kept one met again is
        // marked already, and is marked once.)
        func layered(_ id: Int32, key: String, _ layer: String, _ alignment: Alignment) -> Int32 {
            store.nodes[Int(id)].setKey(key, fallback: "")
            store.nodes[Int(id)].markLayer(layer, align: alignName(alignment))
            return id
        }
        var backgroundLayers: [Int32] = []
        for (index, decoration) in node.background.enumerated() where !(index == 0 && Self.collapsesToFill(decoration)) {
            let layer = flatten(decoration, ident: decoration.buildPath ?? "\(ident)~bg\(index)", anchor: childAnchor)
            backgroundLayers.append(layered(layer, key: "~bg\(index)", "background", node.backgroundAlignment))
        }
        var overlayLayers: [Int32] = []
        for (index, decoration) in node.overlay.enumerated() {
            let layer = flatten(decoration, ident: decoration.buildPath ?? "\(ident)~ov\(index)", anchor: childAnchor)
            overlayLayers.append(layered(layer, key: "~ov\(index)", "overlay", node.overlayAlignment))
        }
        var maskLayers: [Int32] = []
        for (index, decoration) in node.mask.enumerated() {
            let layer = flatten(decoration, ident: decoration.buildPath ?? "\(ident)~mask\(index)", anchor: childAnchor)
            maskLayers.append(layered(layer, key: "~mask\(index)", "mask", node.maskAlignment))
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
        // A span of List rows off screen: each row's key, as its own cell
        // would have had it (its place, "~cell", from the same anchor).
        if let rows = node.rowSpan { out.params = (out.params ?? []) + Self.rowSpanParams(rows, anchor: anchor) }
        // The view a driver is about to use: a scroll target its scroll
        // brings into sight (Runtime.reveal).
        if let reveal = Runtime.shared.revealHandle, handleCache == reveal {
            collectTargets([Runtime.revealTarget])
            out.params = (out.params ?? []) + [("vid", Runtime.revealTarget)]
        }
        return store.add(out)
    }

    /// `.onKeyPress`: the host reports the focused view's keys
    /// synchronously (Runtime.keyPressEvent), so that a key taken here
    /// is not also typed.
    private func encodeKeys(_ node: RenderNode, into out: inout FlatNode, handle: () -> String) {
        guard !node.keyPress.isEmpty else { return }
        let handlers = node.keyPress
        let id = "\(handle()).keys"
        register(id, { value in
            guard let press = KeyPress(hostValue: value) else { return }
            if handlers.take(press) { Runtime.shared.keyPressHandled = true }
        })
        let phases = handlers.reduce(KeyPress.Phases()) { $0.union($1.phases) }
        out.params = (out.params ?? []) + [("keys", id), ("keyUp", phases.contains(.up) ? "1" : "0")]
    }
    /// `.focused`: `focus` = what the app wants now; `focusId` = where
    /// the host reports the view gaining or losing the focus ("1"/"0").
    private func encodeFocus(_ node: RenderNode, into out: inout FlatNode, handle: () -> String) {
        guard let focusGet = node.focusGet, let focusSet = node.focusSet else { return }
        let id = "\(handle()).focus"
        register(id, { value in
            Runtime.shared.hostFocus = value == "1" ? (id, focusSet) : nil
            focusSet(value == "1")
        })
        out.params = (out.params ?? []) + [("focus", focusGet() ? "1" : "0"), ("focusId", id)]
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
                out.params = (out.params ?? []) + Self.outlineParams(node)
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
                    // Its size where it is not the text's ("z34").
                    if let size = run.size { flags += "z\(formatNumber(size))" }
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
                // The text styles of the runs with a size of their own, in
                // run order ("" for none): a host with a type ramp of its
                // own takes the size from it.
                if node.textRuns.contains(where: { $0.textStyle != nil }) {
                    out.params = (out.params ?? []) + [("runStyles", node.textRuns.map { $0.textStyle ?? "" }.joined(separator: ";"))]
                }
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
                var unit = node.pathSize.map { path.unitPath(for: $0) } ?? path
                // A shape whose path depends on its size (a fixed radius, an
                // arc of a set size) and that no frame fixes: the host lays it
                // out, so it reports the size ("<w>x<h>" in points on the
                // node's ".pathsize" id, as a geometry reader reports its own)
                // and the path goes asked in that size, with the size it was
                // asked in ("pathFor": the report as sent; "" until one comes),
                // which the host draws only while it is the one it laid out.
                // Scaled from the unit square it would be the shape in a 1×1
                // box stretched to the frame.
                if node.pathSize == nil, !path.isProportional {
                    let id = "\(handle()).pathsize"
                    register(id, { value in Runtime.shared.recordPathSize(id: id, value: value) })
                    let reported = Runtime.shared.pathSizes[id]
                    if let reported { unit = path.sized(reported.size) }
                    out.params = (out.params ?? []) + [("pathSize", id), ("pathFor", reported?.reported ?? "")]
                    let readSize: () -> String = { Runtime.shared.pathSizes[id]?.reported ?? "" }
                    recordProbe(LiveProbe(read: readSize, value: readSize(), owner: flatteningOwners.last))
                }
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
            recordProbe(LiveProbe(read: { Runtime.shared.inlineImages[source] == nil ? "" : "bytes" }, value: "", owner: flatteningOwners.last))
        case .textField(let placeholder):
            // Its text and focus are read live: the subtree is cached while
            // they hold.
            let textGet = node.textGet, focusGet = node.focusGet, selectionGet = node.selectionGet
            let readField: () -> String = {
                (textGet?() ?? "") + "\u{1}" + (focusGet.map { $0() ? "1" : "0" } ?? "")
                    + "\u{1}" + (selectionGet?().map { "\($0.request)" } ?? "")
            }
            recordProbe(LiveProbe(read: readField, value: readField(), owner: flatteningOwners.last))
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
            encodeKeys(node, into: &out, handle: handle)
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
            encodeFocus(node, into: &out, handle: handle)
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
            if let document = node.document {
                out.params = (out.params ?? []) + [("container", document.encoded)]
                if let control = document.pageControl {
                    let id = "\(handle()).page.\(control.id)"
                    register(id, { value in
                        let fields = value.split(separator: ",", omittingEmptySubsequences: false)
                        guard fields.count == 5, let start = Int(fields[0]), let end = Int(fields[1]),
                              start >= 0, end >= start, let request = Int(fields[4]),
                              fields[2] == "0" || fields[2] == "1", fields[3] == "0" || fields[3] == "1" else { return }
                        control.report(start..<end, fields[2] == "1", fields[3] == "1", request)
                    })
                    out.params = (out.params ?? []) + [("pageId", id), ("pageRequest", String(control.request))]
                }
                out.color = flatColor(node.color)
                out.weight = Int32(node.font.weight.value)
            }
            if node.textEditor {
                out.params = (out.params ?? []) + [("editor", "1")]
            }
            if node.font.design == .monospaced {
                out.params = (out.params ?? []) + [("mono", "1")]
            }
        case .slider:
            out.kind = .slider
            out.num = node.sliderFraction
            if let steps = node.sliderSteps { out.params = (out.params ?? []) + [("steps", String(steps))] }
            if let set = node.sliderSet {
                let id = "\(handle()).slider"
                let editing = node.sliderEditing
                register(id, { value in
                    switch value {
                    case "begin": editing?(true)
                    case "end": editing?(false)
                    default: set(Double(value) ?? 0)
                    }
                })
                out.edit = id
                // Asks the host to say when an edit begins and ends, by the
                // edit's own event. One that doesn't know this says neither.
                if editing != nil { out.params = (out.params ?? []) + [("editing", "1")] }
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
                if !showsHiddenNavigationLevels, spec.params["hiddenLevels"] != nil {
                    out.params = out.params?.filter { $0.0 != "hiddenLevels" && $0.0 != "hiddenKeys" }
                }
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
            // A scroll is handed a request only for a target inside it (the
            // host acts on the scroll holding it): an `.id` within, however
            // deep in a row; or a lazy list's row, built or not.
            let holdsTarget: (String) -> Bool = { target in
                if let lazyList {
                    let runtime = Runtime.shared
                    if runtime.listHoldsScrollTarget(lazyList) { return true }
                    if runtime.isInHiddenNavigationLevel(lazyList) { return false }
                }
                return scrollTargets.contains(target)
            }
            let readScroll: () -> String = {
                let runtime = Runtime.shared
                var value = ""
                if let pending = runtime.pendingScroll, holdsTarget(pending.target) {
                    value = "\(pending.target)|\(pending.tick)|\(pending.anchor)|\(pending.animated)"
                }
                if let list = lazyList {
                    value += "|\(runtime.listEpochs[list] ?? -1)|\(runtime.listRowCounts[list] ?? -1)"
                }
                return value
            }
            recordProbe(LiveProbe(read: readScroll, value: readScroll(), owner: flatteningOwners.last))
            out.axis = flatAxis(axis)
            // Drawn hosts key offset, inertia and phase by scroll identity.
            // The existing handler identity follows keyed views across moves,
            // unlike a child index, and stays stable across attribute patches.
            var scrollParams: [(String, String)] = [("scrollID", handle())]
            if let pending = Runtime.shared.pendingScroll, holdsTarget(pending.target) {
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
        case .image(_, let isRemote, let resizable, let scaling):
            out.remote = isRemote
            out.resizable = resizable
            out.fit = scaling != .fill
        default:
            break
        }

        // A shape/gradient background collapses onto the node as a fill.
        var bgRadius: Double? = nil
        var collapsedEdges: Edge.Set?
        if let background = node.background.first, !Self.isCustomShape(background) {
            func backgroundRadius(_ shapeKind: ShapeKind) -> Double? {
                collapsedEdges = background.ignoresSafeArea ? background.ignoredContainerEdges : background.fillEdges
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
            if let at = node.tapAt {
                // Where the tap was, "x,y", from a host that knows.
                register(id, { value in
                    let numbers = value.split(separator: ",").compactMap { Double($0) }
                    if numbers.count == 2 { at(CGPoint(x: numbers[0], y: numbers[1])) } else { action() }
                })
                out.params = (out.params ?? []) + [("tapAt", node.tapsInWindow ? "global" : "local")]
            } else {
                register(id, { _ in action() })
            }
            out.tap = id
            out.feedback = Int32(node.pressFeedback.rawValue)
            if let link = node.linkDestination { out.params = (out.params ?? []) + [("href", link)] }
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
            out.params = (out.params ?? []) + [("ctxmenu", id), ("ctxitems", encodeRowActions(items, keepSystemTint: true))]
            if let layout = node.contextMenuLayout { out.params?.append(("ctxlayout", MenuContents.encoded(layout))) }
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
        if case .stack(let axis) = node.kind {
            if node.stackAlignment.horizontal != .center {
                out.alignH = flatAlign(node.stackAlignment.horizontal)
            }
            let vertical = node.stackAlignment.vertical
            if axis == .horizontal, !node.isGridRow,
               vertical == .firstTextBaseline || vertical == .lastTextBaseline {
                // Keep alignV absent, as it was when baseline meant center.
                // A host that knows the font metrics can use the guide.
                let guide = vertical == .firstTextBaseline ? "first" : "last"
                out.params = (out.params ?? []) + [("alignBaseline", guide)]
            } else if flatAlign(vertical) != .center {
                out.alignV = flatAlign(vertical)
            }
        } else if node.alignment.horizontal != .center || flatAlign(node.alignment.vertical) != .center {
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
        // Resolve the default against the radius the decoder actually sees.
        // Older guests omit the mask on both plain fills and rounded cards.
        if let edges = collapsedEdges {
            let implied: Edge.Set = (out.radius ?? 0) > 0 ? [] : .all
            if edges != implied {
                out.params = (out.params ?? []) + [("bgEdges", String(edges.rawValue))]
            }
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
        if case .image(_, _, true, .stretch) = node.kind {
            out.params = (out.params ?? []) + [("stretch", "1")]
        }
        if node.pixelsPerPoint != 1 {
            out.params = (out.params ?? []) + [("perPoint", formatNumber(Double(node.pixelsPerPoint)))]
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
        if let stop = node.focusStop {
            // `.focusable()`: read where it is sent, as a field's focus is:
            // a change of it alone builds no view.
            if let focusGet = node.focusGet {
                let read = { focusGet() ? "1" : "0" }
                recordProbe(LiveProbe(read: read, value: read(), owner: flatteningOwners.last))
            }
            out.params = (out.params ?? []) + [("focusStop", stop.ring ? "ring" : "1")]
            encodeKeys(node, into: &out, handle: handle)
            encodeFocus(node, into: &out, handle: handle)
        }
        if let hover = node.hoverAction {
            let id = "\(handle()).hover"
            register(id, { value in hover(value == "1") })
            out.params = (out.params ?? []) + [("hover", id)]
        }
        if let press = node.pressChanged {
            let id = "\(handle()).press"
            register(id, { value in press(value == "1") })
            out.params = (out.params ?? []) + [("press", id)]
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
        if let role = node.formRole {
            out.params = (out.params ?? []) + [("form", role)] + (role == "row" ? Self.outlineParams(node) : [])
        }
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
        // Asked for ("dragAt"), where the drag began follows: "changed:x,y,startX,startY",
        // in the view as it then stood or in the window ("dragSpace").
        let finished = node.gestureFinished
        if let gesture = node.dragGesture {
            let id = "\(handle()).drag"
            register(id, { value in
                if value == "cancelled" {
                    DragGesture.VelocityTracker.cancel(id: id)
                    finished?()
                    return
                }
                let parts = value.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { return }
                let numbers = parts[1].split(separator: ",")
                guard numbers.count >= 2, let x = Double(numbers[0]), let y = Double(numbers[1]) else { return }
                var start = CGPoint.zero
                if numbers.count == 4, let startX = Double(numbers[2]), let startY = Double(numbers[3]) {
                    start = CGPoint(x: startX, y: startY)
                }
                // The velocity is worked out here, from the translations as
                // they arrive (hosts report none).
                let velocity = DragGesture.VelocityTracker.add(
                    CGPoint(x: x, y: y), id: id, ended: parts[0] == "ended")
                let payload = DragGesture.Value(
                    startLocation: start, location: CGPoint(x: start.x + x, y: start.y + y), velocity: velocity)
                switch parts[0] {
                case "changed": gesture.onChangedAction?(payload)
                case "ended":
                    gesture.onEndedAction?(payload)
                    finished?()
                default: break
                }
            })
            out.drag = id
            out.params = (out.params ?? []) + [("dragAt", "1")]
            // Old hosts and local drags retain local coordinates.
            if gesture.usesGlobalSpace { out.params = (out.params ?? []) + [("dragSpace", "global")] }
            // How far the pointer moves before the drag begins: a press that
            // moves less stays a tap for the views inside.
            out.params = (out.params ?? []) + [("dragMin", formatNumber(Double(gesture.minimumDistance)))]
        }
        // A pinch: the host reports the magnification since it began
        // ("changed:<m>" as it moves, "ended:<m>" when the fingers lift,
        // "cancelled" when the system took the touch: no onEnded, but the
        // gesture's state resets, as SwiftUI's does).
        if node.magnifyChanged != nil || node.magnifyEnded != nil {
            let id = "\(handle()).magnify"
            let changed = node.magnifyChanged
            let ended = node.magnifyEnded
            register(id, { value in
                if value == "cancelled" {
                    finished?()
                    return
                }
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
            if node.ignoredContainerEdges != .all {
                out.params = (out.params ?? []) + [("safeEdges", String(node.ignoredContainerEdges.rawValue))]
            }
        }
        var a11y: [(String, String)] = []
        if let target = node.scrollTarget { a11y.append(("vid", target)) }
        if let label = node.accessibilityLabel { a11y.append(("a11yLabel", label)) }
        if let hint = node.accessibilityHint { a11y.append(("a11yHint", hint)) }
        if let value = node.accessibilityValue { a11y.append(("a11yValue", value)) }
        if let id = node.accessibilityIdentifier { a11y.append(("a11yId", id)) }
        if node.accessibilityHidden { a11y.append(("a11yHidden", "1")) }
        if let level = node.accessibilityHeading { a11y.append(("a11yHeading", String(level))) }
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
        case .center, .firstTextBaseline, .lastTextBaseline: return .center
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
    private func flattenChildren(_ children: [RenderNode], ident: String, anchor: String?) -> [Int32] {
        var seen: Set<String> = []
        var out: [Int32] = []
        out.reserveCapacity(children.count)
        for (index, child) in children.enumerated() {
            // A reused subtree reached the same way as last pass: its keyed
            // form as it was.
            if child.keepsItsBuild, let path = child.buildPath {
                let id = ObjectIdentifier(child)
                if let entry = flattenCache[id], entry.keyed, entry.keyAnchor == anchor, entry.ident == path,
                   entry.stillLive {
                    recorders[recorders.count - 1].inner.append(entry)
                    liveProbes += entry.probes
                    collectTargets(entry.targets)
                    if let key = store.nodes[Int(entry.root)].key { seen.insert(key) }
                    passStats.hits += 1
                    out.append(entry.root)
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
            let flat = flatten(child, ident: child.buildPath ?? "\(ident)/#\(index)", anchor: anchor)
            store.nodes[Int(flat)].setKey(key, fallback: "#\(index)")
            if child.keepsItsBuild, child.buildPath != nil {
                let id = ObjectIdentifier(child)
                if let entry = flattenCache[id], entry.root == flat {
                    entry.keyed = true
                    entry.keyAnchor = anchor
                }
            }
            out.append(flat)
        }
        return out
    }

    /// A row in an outline: "level", how many disclosure groups it is in
    /// (each starts it `outlineIndent` further in); "outline", on a group's
    /// own row, "1" while it is open, else "0".
    static func outlineParams(_ node: RenderNode) -> [(String, String)] {
        var out: [(String, String)] = []
        if node.outlineLevel > 0 { out.append(("level", String(node.outlineLevel))) }
        if let expanded = node.outlineExpanded { out.append(("outline", expanded ? "1" : "0")) }
        return out
    }

    /// A row span's params: "spanKeys", its rows' keys (each "<place>~cell",
    /// relative to `anchor` as `flattenChildren` writes a cell's key) less
    /// what they all start and end with, separated by U+001E; and that
    /// start and end, "spanPrefix" and "spanSuffix", where not empty. A host
    /// draws a placeholder row for each, keyed `prefix + key + suffix`.
    static func rowSpanParams(_ rows: [String], anchor: String?) -> [(String, String)] {
        // Each key read in place, from its place's bytes and the cell's
        // "~cell" after them: a span's thousand rows made a thousand keys,
        // and the bytes of each, as their span was flattened (a pop back to
        // a long list flattens every span).
        let cell = Array("~cell".utf8)
        let anchorCount = anchor.map { $0.utf8.count + 1 } ?? 0
        /// Where a row's key starts in its place's bytes: past the anchor
        /// and its "/", where the place runs through it.
        func start(_ path: String) -> Int {
            guard let anchor, _byteAfterPrefix(path, anchor) == UInt8(ascii: "/") else { return 0 }
            return anchorCount
        }
        @inline(__always) func byte(_ bytes: UnsafeBufferPointer<UInt8>, _ from: Int, _ index: Int) -> UInt8 {
            let tail = bytes.count - from
            return index < tail ? bytes[from + index] : cell[index - tail]
        }
        // The first key, and what every key starts and ends with, in bytes
        // (the separator and the keys' own characters stay whole: a cut is
        // only ever after an ASCII byte, so a middle always decodes).
        var firstPath = rows[0]
        let firstStart = start(firstPath)
        let first: [UInt8] = firstPath.withUTF8 { bytes in (firstStart..<bytes.count).map { bytes[$0] } + cell }
        var prefix = first.count
        var suffix = first.count
        var shortest = first.count
        for path in rows.dropFirst() {
            var path = path
            let from = start(path)
            path.withUTF8 { bytes in
                let count = bytes.count - from + cell.count
                shortest = min(shortest, count)
                var p = 0
                while p < min(prefix, count), byte(bytes, from, p) == first[p] { p += 1 }
                prefix = p
                var q = 0
                while q < min(suffix, count), byte(bytes, from, count - 1 - q) == first[first.count - 1 - q] { q += 1 }
                suffix = q
            }
        }
        while prefix > 0, first[prefix - 1] >= 0x80 { prefix -= 1 }
        while suffix > 0, first[first.count - suffix] >= 0x80 { suffix -= 1 }
        // A key never loses all of itself to both (one key wholly the
        // other's start and end).
        if prefix + suffix > shortest { suffix = max(0, shortest - prefix) }
        var joined: [UInt8] = []
        joined.reserveCapacity(rows.count * 6)
        for (index, path) in rows.enumerated() {
            if index > 0 { joined.append(_rowSpanSeparator) }
            var path = path
            let from = index == 0 ? firstStart : start(path)
            path.withUTF8 { bytes in
                let count = bytes.count - from + cell.count
                var at = prefix
                while at < count - suffix {
                    joined.append(byte(bytes, from, at))
                    at += 1
                }
            }
        }
        var params: [(String, String)] = [("spanKeys", String(decoding: joined, as: UTF8.self))]
        if prefix > 0 { params.append(("spanPrefix", String(decoding: first[..<prefix], as: UTF8.self))) }
        if suffix > 0 { params.append(("spanSuffix", String(decoding: first[(first.count - suffix)...], as: UTF8.self))) }
        return params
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
            return (store.nodes[Int(entry.root)].growW, store.nodes[Int(entry.root)].growH)
        }
        var w = node.expandsWidth || node.maxWidth == .infinity
        var h = node.expandsHeight || node.maxHeight == .infinity
        switch node.kind {
        case .scroll(let axis):
            if axis == .vertical { h = true } else { w = true }
        case .spacer:
            if node.spacerAxis == .vertical { h = true }
            if node.spacerAxis == .horizontal { w = true }
        case .divider:
            // As long as its stack is across: upright in a row.
            if node.spacerAxis == .horizontal { h = true } else { w = true }
        case .slider:
            w = true
        case .progress(let value):
            // A bar fills the width it is offered; a spinner and a ring are
            // their own size (core layout's rule).
            if value != nil, node.progressStyle != "circular" { w = true }
        case .shape, .gradient:
            // Shapes fill their proposed space (a fixed frame cancels below).
            w = true
            h = true
        case .image(_, _, true, let scaling) where scaling != .fit:
            // (One that fits takes only as much as its proportions let it.)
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
        // With proportions of its own its height follows from its width.
        if node.aspectRatio != nil { h = false }
        // At its ideal size (`.fixedSize()`) nothing in it is offered room.
        if let fixed = node.fixedSize {
            if fixed.contains("h") { w = false }
            if fixed.contains("v") { h = false }
        }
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

// MARK: - The store

/// The encoder's retained tree as an arena: one non-copyable store owning
/// every node in contiguous storage, each addressed by a stable integer id
/// (its index), its children by their ids. A kept subtree met again is its
/// root's id, neither copied nor walked; a subtree replaced is freed (its
/// slots reused) once the patch is written. Ids last while their node is
/// in the tree, so the diff skips an unchanged subtree by its id, and they
/// are what ops addressed by id would carry (docs/update_pipeline.md).
private struct FlatStore: ~Copyable {
    var nodes: [FlatNode] = []
    private var freeIDs: [Int32] = []
    private var live: [Bool] = []

    mutating func add(_ node: consuming FlatNode) -> Int32 {
        if let id = freeIDs.popLast() {
            nodes[Int(id)] = node
            live[Int(id)] = true
            return id
        }
        nodes.append(node)
        live.append(true)
        return Int32(nodes.count - 1)
    }

    mutating func remove(_ id: Int32) {
        guard contains(id) else { return }
        // (Its strings and arrays let go now, not when the slot is reused.)
        nodes[Int(id)] = FlatNode(kind: .box)
        live[Int(id)] = false
        freeIDs.append(id)
    }

    func contains(_ id: Int32) -> Bool { id >= 0 && Int(id) < live.count && live[Int(id)] }

    var count: Int { live.count - freeIDs.count }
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

    /// Its children, by their ids in the store.
    var children: [Int32] = []

    mutating func setKey(_ key: String?, fallback: String) {
        self.key = key
        matchKey = key ?? fallback
    }

    /// A decoration layer's params ("layer", "layerAlign"), once.
    mutating func markLayer(_ layer: String, align: String) {
        var params = self.params ?? []
        params.removeAll { $0.0 == "layer" || $0.0 == "layerAlign" }
        params += [("layer", layer), ("layerAlign", align)]
        self.params = params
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
    /// The same as `sameOwnAttributes`, read in place (a node passed by
    /// value is a copy of each string and array it holds, each retained).
    static func sameOwnAttributes(_ a: UnsafePointer<FlatNode>, _ b: UnsafePointer<FlatNode>) -> Bool {
        a.pointee.kind == b.pointee.kind && a.pointee.v == b.pointee.v && a.pointee.num == b.pointee.num && a.pointee.id == b.pointee.id && a.pointee.fontSize == b.pointee.fontSize
            && a.pointee.weight == b.pointee.weight && Self.same(a.pointee.color, b.pointee.color) && a.pointee.lines == b.pointee.lines && a.pointee.shape == b.pointee.shape
            && Self.same(a.pointee.fill, b.pointee.fill) && Self.same(a.pointee.stroke, b.pointee.stroke) && a.pointee.strokeWidth == b.pointee.strokeWidth
            && a.pointee.axis == b.pointee.axis && a.pointee.spacing == b.pointee.spacing && a.pointee.min == b.pointee.min && a.pointee.src == b.pointee.src && a.pointee.remote == b.pointee.remote
            && a.pointee.resizable == b.pointee.resizable && a.pointee.fit == b.pointee.fit && a.pointee.placeholder == b.pointee.placeholder && a.pointee.edit == b.pointee.edit
            && a.pointee.view == b.pointee.view && a.pointee.options == b.pointee.options && Self.same(a.pointee.params, b.pointee.params)
            && a.pointee.growW == b.pointee.growW && a.pointee.growH == b.pointee.growH && a.pointee.alignH == b.pointee.alignH && a.pointee.alignV == b.pointee.alignV
            && Self.same(a.pointee.shadow, b.pointee.shadow) && a.pointee.padding == b.pointee.padding && a.pointee.width == b.pointee.width && a.pointee.height == b.pointee.height
            && a.pointee.expandW == b.pointee.expandW && a.pointee.expandH == b.pointee.expandH && a.pointee.radius == b.pointee.radius && a.pointee.opacity == b.pointee.opacity
            && Self.same(a.pointee.bg, b.pointee.bg) && a.pointee.gradient == b.pointee.gradient && a.pointee.tap == b.pointee.tap && a.pointee.feedback == b.pointee.feedback
            && a.pointee.style == b.pointee.style && a.pointee.title == b.pointee.title && a.pointee.message == b.pointee.message && a.pointee.dismiss == b.pointee.dismiss
            && a.pointee.offsetX == b.pointee.offsetX && a.pointee.offsetY == b.pointee.offsetY && a.pointee.scale == b.pointee.scale && a.pointee.drag == b.pointee.drag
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

/// "#rrggbbaa" (`wireHexColor`'s) as a colour.
package func wireColor(_ text: String) -> Color? {
    let digits = Array(text.utf8.dropFirst())
    guard text.hasPrefix("#"), digits.count == 8 else { return nil }
    func nibble(_ c: UInt8) -> Int? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return Int(c - UInt8(ascii: "0"))
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return Int(c - UInt8(ascii: "a")) + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return Int(c - UInt8(ascii: "A")) + 10
        default: return nil
        }
    }
    var parts: [Double] = []
    for i in stride(from: 0, to: 8, by: 2) {
        guard let high = nibble(digits[i]), let low = nibble(digits[i + 1]) else { return nil }
        parts.append(Double(high * 16 + low) / 255)
    }
    return Color(red: parts[0], green: parts[1], blue: parts[2], opacity: parts[3])
}

/// Row actions as a param: per item its index (the event's value), title,
/// symbol, "d" when destructive and its tint ("#rrggbbaa", or empty), then
/// optionally disabled, subtitle and the tint's system name for menus and
/// groups. Fields are record-separated and items unit-separated.
func encodeRowActions(_ items: [RowActionItem], indices: [Int]? = nil, keepSystemTint: Bool = false) -> String {
    zip(indices ?? Array(items.indices), items).map { index, item in
        let name = keepSystemTint ? item.tint.flatMap(systemColorName) : nil
        var fields = [String(index), item.title, item.symbol ?? "", item.destructive ? "d" : "",
                      item.tint.map(wireHexColor) ?? ""]
        if item.disabled || item.subtitle != nil || name != nil { fields.append(item.disabled ? "1" : "") }
        if item.subtitle != nil || name != nil { fields.append(item.subtitle ?? "") }
        if let name { fields.append(name) }
        return fields.joined(separator: "\u{1E}")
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
    case node(path: String, node: Int32, attrsOnly: Bool)
    case reorder(path: String, order: [Int32], inserts: [Int32])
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
    static func nodeBytes(_ store: borrowing FlatStore, _ node: Int32, sizes: inout [Int]) -> [UInt8] {
        var sizer = _WireSizer(reusing: &sizes)
        _visitNode(store, node, children: true, &sizer)
        return write(sizer, sizes: &sizes) { _visitNode(store, node, children: true, &$0) }
    }

    /// A tree.proto Patch of `ops`.
    static func patchBytes(_ store: borrowing FlatStore, _ ops: [_WireOp], sizes: inout [Int]) -> [UInt8] {
        var sizer = _WireSizer(reusing: &sizes)
        _visitPatch(store, ops, &sizer)
        return write(sizer, sizes: &sizes) { _visitPatch(store, ops, &$0) }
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

private func _visitPatch<S: _WireSink & ~Copyable>(_ store: borrowing FlatStore, _ ops: [_WireOp], _ sink: inout S) {
    for index in ops.indices {
        sink.begin(1)
        switch ops[index] {
        case .node(let path, let node, let attrsOnly):
            if !path.isEmpty { sink.string(1, path) }
            sink.begin(2)
            _visitNode(store, node, children: !attrsOnly, &sink)
            sink.end()
            if attrsOnly { sink.varint(3, 1) }
        case .reorder(let path, let order, let inserts):
            if !path.isEmpty { sink.string(1, path) }
            sink.packedInt32s(4, order)
            for insert in inserts.indices {
                sink.begin(5)
                _visitNode(store, inserts[insert], children: true, &sink)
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
private func _visitNode<S: _WireSink & ~Copyable>(_ store: borrowing FlatStore, _ id: Int32, children: Bool, _ sink: inout S) {
    _visitNode(store.nodes[Int(id)], store, children: children, &sink)
}

/// A node's fields, read in place from the store.
private func _visitNode<S: _WireSink & ~Copyable>(_ node: borrowing FlatNode, _ store: borrowing FlatStore, children: Bool, _ sink: inout S) {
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
            _visitNode(store, node.children[index], children: true, &sink)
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
