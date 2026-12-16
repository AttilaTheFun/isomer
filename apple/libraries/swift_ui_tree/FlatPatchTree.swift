// The SwiftUI host's retained render tree + tree.proto `Patch` applier — the
// Swift analogue of the Android Compose host's `FlatTree.applyPatch`
// (FlatTree.kt). Patches are the ONLY wire format the reactor ships (the
// first patch after start/reload is a single full-tree op at "n").
//
// The retained tree is made of `PatchedNode` objects that live as long as
// the node they stand for: an op changes the node it names, in place, and
// nothing above it. Each node is observable (Observation), so the one
// `NodeView` that draws it is drawn again and no other: a node's own
// attributes and its children are observed apart, and its drawn transforms
// and opacity (`NodeLayer`) apart again, read only by the modifiers that
// apply them, so a drag frame that moves a view re-evaluates no view's body
// (docs/host_updates.md, "Apple").

import Foundation
public import Observation
public import IsomerSwiftUI

/// Counters of the tree head's work: what each patch's ops did, and how
/// many node views SwiftUI evaluated to draw them. With `ISO_TREE_STATS=1`
/// in the environment each patch logs a line (`[iso-tree-stats]`): its ops
/// by how they applied, and the node bodies evaluated since the patch
/// before (a drag frame's should be none).
public enum IsomerTreeStats {
    /// `NodeView` bodies evaluated (all of them, from the start).
    nonisolated(unsafe) public static var nodeBodies = 0
    /// Every patch's ops, added up.
    nonisolated(unsafe) public static var ops = FlatPatchTree.Stats()
    /// Patches applied.
    nonisolated(unsafe) public static var patches = 0

    static let logging = ProcessInfo.processInfo.environment["ISO_TREE_STATS"] == "1"
    nonisolated(unsafe) private static var bodiesAtLastPatch = 0

    static func applied(_ stats: FlatPatchTree.Stats) {
        if logging {
            NSLog("[iso-tree-stats] node bodies since the last patch: %d", nodeBodies - bodiesAtLastPatch)
            NSLog("[iso-tree-stats] patch: layer %d, attributes %d, unchanged %d, structure %d",
                  stats.layer, stats.attributes, stats.unchanged, stats.structure)
        }
        bodiesAtLastPatch = nodeBodies
        patches += 1
        ops.unchanged += stats.unchanged
        ops.layer += stats.layer
        ops.attributes += stats.attributes
        ops.structure += stats.structure
    }
}

/// A node's drawn geometry and fade: `.offset`, `.scaleEffect`,
/// `.rotationEffect` and `.opacity`, which SwiftUI applies after layout (to
/// the view's layer: no layout, no body). Read only by `LayerOpacity` and
/// `LayerTransform`; an op that changes only these writes them here.
public final class NodeLayer: Observable {
    private let registrar = ObservationRegistrar()

    /// The values, announced together: an op that changes any of them
    /// changes the layer once (the two modifiers that read them are cheap;
    /// each announcement is not).
    private struct Values: Equatable {
        var opacity: Double
        var offsetX: Double
        var offsetY: Double
        var scale: Double
        var rotation: Double

        init(_ flat: IsoFlat_Node) {
            opacity = flat.opacity ?? 1
            offsetX = flat.offsetX ?? 0
            offsetY = flat.offsetY ?? 0
            scale = flat.scale ?? 1
            rotation = NodeLayer.rotation(of: flat)
        }
    }

    private var _values: Values
    private var values: Values {
        registrar.access(self, keyPath: \.values)
        return _values
    }

    init(_ flat: IsoFlat_Node) {
        _values = Values(flat)
    }

    public var opacity: Double { values.opacity }
    public var offsetX: Double { values.offsetX }
    public var offsetY: Double { values.offsetY }
    public var scale: Double { values.scale }
    /// Radians (the `rotation` param).
    public var rotation: Double { values.rotation }

    /// Takes the node's values, announced if any changed.
    func take(_ flat: IsoFlat_Node) {
        let next = Values(flat)
        guard next != _values else { return }
        registrar.withMutation(of: self, keyPath: \.values) { _values = next }
    }

    static func rotation(of flat: IsoFlat_Node) -> Double {
        for kv in flat.params where kv.key == "rotation" { return Double(kv.value) ?? 0 }
        return 0
    }

    /// Which transforms the node is drawn with: those its app code has
    /// (`fx`, whatever their values now) or whose values it has. Part of the
    /// node's attributes (a change of them is a change of the view's
    /// structure), not of its layer.
    struct Shape: Equatable {
        var rotation: Bool
        var scale: Bool
        var offset: Bool

        init(_ flat: IsoFlat_Node) {
            var fx = ""
            var rotationParam = false
            for kv in flat.params {
                if kv.key == "fx" { fx = kv.value } else if kv.key == "rotation" { rotationParam = true }
            }
            rotation = fx.contains("r") || rotationParam
            scale = fx.contains("s") || flat.scale != nil
            offset = fx.contains("o") || flat.offsetX != nil || flat.offsetY != nil
        }
    }
}

/// One retained node: the same object for as long as the node keeps its
/// identity (its key, kind and decoration role), its attributes and children
/// changed in place.
public final class PatchedNode: Observable {
    private let registrar = ObservationRegistrar()
    private var _flat: IsoFlat_Node
    private var _children: [PatchedNode]

    /// The node's key among its siblings (`IsoFlat_Node.key`), fixed for the
    /// object's life: a parent reads its children's keys without observing
    /// their attributes.
    public let key: String?
    /// The node's kind, fixed for the object's life.
    public let kind: IsoFlat_Kind
    /// Its decoration role, the `layer` param ("background", "overlay",
    /// "mask"), fixed for the object's life.
    public let layerRole: String?
    /// The drawn transforms and opacity.
    public let layer: NodeLayer
    /// The bytes of the patch the node's attributes last came from.
    public private(set) var buffer: [UInt8]

    /// The node's own attributes (its `ch` empty: the children are
    /// `children`). Observed: a view that reads them is drawn again when an
    /// op changes them. The layer's values in them (opacity, offset, scale,
    /// rotation) may be behind `layer`'s, which is what is drawn.
    public var flat: IsoFlat_Node {
        registrar.access(self, keyPath: \.flat)
        return _flat
    }

    /// The node's children. Observed apart from its attributes.
    public var children: [PatchedNode] {
        registrar.access(self, keyPath: \.children)
        return _children
    }

    /// The children, unobserved: the applier's walk.
    var currentChildren: [PatchedNode] { _children }

    /// Headless-verification hook: a compact structural dump of the subtree
    /// (kind, view kind, grow/expand flags, sizes, leading text), used with
    /// the `ISO_DUMP_TREE=<path>` env hook on the example hosts.
    public func structureDump(indent: String = "") -> String {
        let n = _flat
        var line = indent + "\(n.kind)"
        if let view = n.view { line += " view=\(view)" }
        line += " axis=\(n.axis)"
        if n.growW { line += " growW" }
        if n.growH { line += " growH" }
        if n.expandW { line += " expandW" }
        if n.expandH { line += " expandH" }
        if let w = n.width { line += " w=\(w)" }
        if let h = n.height { line += " h=\(h)" }
        if let min = n.min { line += " min=\(min)" }
        if let v = n.v, !v.isEmpty { line += " v=\"\(v.prefix(24))\"" }
        if let lines = n.lines { line += " lines=\(lines)" }
        if let key = n.key { line += " key=\(key.suffix(40))" }
        if n.tap != nil { line += " tap" }
        for kv in n.params where kv.key != "imageData" && kv.key != "runs" && kv.key != "runLinks" {
            line += " \(kv.key)=\(kv.value.prefix(20))"
        }
        var out = line + "\n"
        for child in _children {
            out += child.structureDump(indent: indent + "  ")
        }
        return out
    }

    init(flat: IsoFlat_Node, buffer: [UInt8], children: [PatchedNode]) {
        var own = flat
        own.ch = []
        _flat = own
        _children = children
        self.buffer = buffer
        key = own.key
        kind = own.kind
        layerRole = PatchedNode.layerRole(of: own)
        layer = NodeLayer(own)
    }

    /// Wrap a decoded subtree: a new object for each of its nodes.
    static func wrap(flat: IsoFlat_Node, buffer: [UInt8]) -> PatchedNode {
        rememberImages(flat)
        var children: [PatchedNode] = []
        children.reserveCapacity(flat.ch.count)
        for child in flat.ch {
            children.append(wrap(flat: child, buffer: buffer))
        }
        return PatchedNode(flat: flat, buffer: buffer, children: children)
    }

    /// A picture's bytes ride the first node that shows them, once: kept as
    /// the patch arrives, whether or not that node is ever drawn (it may be
    /// built again, without them, before it is).
    static func rememberImages(_ flat: IsoFlat_Node) {
        if flat.kind == .image, let source = flat.src {
            for kv in flat.params where kv.key == "imageData" { HostImages.shared.remember(source, base64: kv.value) }
        }
    }

    static func layerRole(of flat: IsoFlat_Node) -> String? {
        for kv in flat.params where kv.key == "layer" { return kv.value }
        return nil
    }

    /// Whether `flat` is this node still (an op on it changes it in place)
    /// rather than another node in its place (a new object).
    func isSameNode(as flat: IsoFlat_Node) -> Bool {
        flat.key == key && flat.kind == kind && PatchedNode.layerRole(of: flat) == layerRole
    }

    /// How an op's attributes differ from the node's.
    enum Change: Equatable {
        case none
        /// Only the drawn transforms' and the opacity's values.
        case layer
        case attributes
    }

    static func change(from old: IsoFlat_Node, to new: IsoFlat_Node) -> Change {
        if old == new { return .none }
        guard NodeLayer.Shape(old) == NodeLayer.Shape(new) else { return .attributes }
        return withoutLayer(old) == withoutLayer(new) ? .layer : .attributes
    }

    private static func withoutLayer(_ flat: IsoFlat_Node) -> IsoFlat_Node {
        var out = flat
        out.opacity = nil
        out.offsetX = nil
        out.offsetY = nil
        out.scale = nil
        if out.params.contains(where: { $0.key == "rotation" }) {
            out.params.removeAll { $0.key == "rotation" }
        }
        return out
    }

    /// An attributes op: the node's own attributes, its children kept.
    /// Answers what changed.
    @discardableResult
    func setAttributes(_ flat: IsoFlat_Node, buffer: [UInt8]) -> Change {
        PatchedNode.rememberImages(flat)
        var own = flat
        own.ch = []
        let change = PatchedNode.change(from: _flat, to: own)
        switch change {
        case .none:
            return .none
        case .layer:
            // Not announced: no view draws these from `flat`.
            _flat = own
        case .attributes:
            registrar.withMutation(of: self, keyPath: \.flat) { _flat = own }
        }
        self.buffer = buffer
        layer.take(own)
        return change
    }

    /// A full op on this node: its attributes and a new subtree.
    func replace(with flat: IsoFlat_Node, buffer: [UInt8]) {
        var children: [PatchedNode] = []
        children.reserveCapacity(flat.ch.count)
        for child in flat.ch {
            children.append(PatchedNode.wrap(flat: child, buffer: buffer))
        }
        setAttributes(flat, buffer: buffer)
        setChildren(children)
    }

    func setChildren(_ children: [PatchedNode]) {
        registrar.withMutation(of: self, keyPath: \.children) { _children = children }
    }
}

public enum FlatPatchTree {
    /// What the last `apply` did, for the stats log (`ISO_TREE_STATS=1`)
    /// and the tests: ops whose attributes were equal, those that only
    /// moved or faded the node, those that changed its attributes, and those
    /// that put in new nodes or reordered children.
    public struct Stats: Equatable, Sendable {
        public var unchanged = 0
        public var layer = 0
        public var attributes = 0
        public var structure = 0
        public init() {}
    }

    nonisolated(unsafe) public private(set) static var lastStats = Stats()

    /// Apply a `Patch` buffer to the retained tree, returning the root: the
    /// same object as `retained` unless the patch put in a new root.
    /// `retained` is nil before the first frame and after a reactor reload
    /// (the fresh reactor's first patch rebuilds from scratch). Ops whose path
    /// falls outside the retained shape indicate a desynced stream and are
    /// dropped rather than spliced at a wrong spot.
    ///
    /// Each op changes the node it names, in place: an attributes op its
    /// attributes (or, if only its transforms and opacity changed, its
    /// layer), a full op its attributes and subtree, a reorder its children
    /// (the kept ones the same objects). The nodes above it are not touched.
    /// A node whose key, kind or role changed is a new object in its parent.
    public static func apply(patch bytes: [UInt8], to retained: PatchedNode?) -> PatchedNode? {
        guard let patch = try? IsoFlat_Patch(patchBytes: bytes) else { return retained }
        var stats = Stats()
        defer {
            lastStats = stats
            IsomerTreeStats.applied(stats)
        }
        var root = retained
        var segments: [Int] = []
        for op in patch.ops {
            guard let path = op.path, parse(path, into: &segments) else { continue }
            if op.hasOrder || !op.order.isEmpty {
                // Reorder: kept children by old index (their identity kept),
                // -1 = the next insert.
                guard let target = root.flatMap({ node(at: segments[...], in: $0) }) else { continue }
                let old = target.currentChildren
                var inserted = 0
                var children: [PatchedNode] = []
                children.reserveCapacity(op.order.count)
                for index in op.order {
                    if index >= 0, Int(index) < old.count {
                        children.append(old[Int(index)])
                    } else if inserted < op.inserts.count {
                        children.append(PatchedNode.wrap(flat: op.inserts[inserted], buffer: bytes))
                        inserted += 1
                    }
                }
                target.setChildren(children)
                stats.structure += 1
                continue
            }
            guard let flat = op.node else { continue }
            if segments.isEmpty {
                if let current = root, current.isSameNode(as: flat) {
                    if op.attrsOnly {
                        count(current.setAttributes(flat, buffer: bytes), in: &stats)
                    } else {
                        current.replace(with: flat, buffer: bytes)
                        stats.structure += 1
                    }
                } else {
                    // Root op: replace the whole tree (attrs-only keeps children).
                    root = op.attrsOnly
                        ? PatchedNode(flat: flat, buffer: bytes, children: root?.currentChildren ?? [])
                        : PatchedNode.wrap(flat: flat, buffer: bytes)
                    stats.structure += 1
                }
                continue
            }
            guard let current = root, let parent = node(at: segments.dropLast(), in: current) else { continue }
            let index = segments[segments.count - 1]
            let siblings = parent.currentChildren
            guard index < siblings.count else { continue }
            let child = siblings[index]
            if child.isSameNode(as: flat) {
                if op.attrsOnly {
                    count(child.setAttributes(flat, buffer: bytes), in: &stats)
                } else {
                    child.replace(with: flat, buffer: bytes)
                    stats.structure += 1
                }
            } else {
                // Another node in its place: a new object, which its parent
                // draws (by its key) in place of the old.
                var children = siblings
                children[index] = op.attrsOnly
                    ? PatchedNode(flat: flat, buffer: bytes, children: child.currentChildren)
                    : PatchedNode.wrap(flat: flat, buffer: bytes)
                parent.setChildren(children)
                stats.structure += 1
            }
        }
        return root
    }

    private static func count(_ change: PatchedNode.Change, in stats: inout Stats) {
        switch change {
        case .none: stats.unchanged += 1
        case .layer: stats.layer += 1
        case .attributes: stats.attributes += 1
        }
    }

    /// "n.0.3.1" → [0, 3, 1] ("n", or "", the root: []); false for a path
    /// that isn't one.
    static func parse(_ path: String, into segments: inout [Int]) -> Bool {
        segments.removeAll(keepingCapacity: true)
        if path.isEmpty { return true }
        var utf8 = path.utf8.makeIterator()
        guard utf8.next() == UInt8(ascii: "n") else { return false }
        var value = -1
        while let byte = utf8.next() {
            if byte == UInt8(ascii: ".") {
                if value >= 0 { segments.append(value) }
                value = 0
            } else if byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9"), value >= 0 {
                value = value * 10 + Int(byte - UInt8(ascii: "0"))
            } else {
                return false
            }
        }
        if value >= 0 { segments.append(value) }
        return true
    }

    /// The node at `segments` below `node`, nil when the path leaves the tree.
    private static func node(at segments: ArraySlice<Int>, in node: PatchedNode) -> PatchedNode? {
        var current = node
        for index in segments {
            let children = current.currentChildren
            guard index < children.count else { return nil }
            current = children[index]
        }
        return current
    }
}
