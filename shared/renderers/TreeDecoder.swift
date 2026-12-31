// Decodes a `tree.proto` message (produced by `FlatTreeEncoder`) back into a
// `RenderNode` tree so a self-drawing renderer (`MetalRenderer`) can draw a
// wasm-delivered UI. The exact inverse of `FlatTreeEncoder`: it reads the same
// `IsoFlat_Node` accessors Apple's `IsomerTreeView` reads, but rebuilds
// `RenderNode`s instead of SwiftUI views. Interactive nodes get synthesized
// closures (`tapAction`/`textSet`/`sliderSet`/host `onChange`) that call the
// `send(id, value)` closure — the same id the encoder registered in its
// `handlers` table and that the host echoes back (to the reactor's
// `iso_hot_event` in the desktop wasm host, or to `encoder.handlers[id]` in a round-trip test).
//
// The visual transforms (`.offset`, `.scaleEffect`), `.position`, clipping,
// a drag's handler and a scroll's phases round-trip. The drawn host places
// backgrounds and overlays separately and clips masks to their frame.
// Rotation remains unsupported (docs/desktop_wasm_implementation_notes.md, blocker 2).

internal import IsomerSwiftUI

package final class FlatTreeDecoder {
    /// Routes an interactive node's event to the source of truth, keyed by the
    /// stable id the encoder assigned (`"<path>.tap"`, `".text"`, `".slider"`,
    /// `".host"`, `"presentation.<id>"`). "tap" events send an empty value.
    private let send: (String, String) -> Void
    /// What each geometry reader was last told (its `.geo` id: "<w>x<h>@<x>,<y>").
    private var reportedGeometry: [String: String] = [:]

    public init(send: @escaping (String, String) -> Void) {
        self.send = send
    }

    /// Prepare a host-owned frame without rebuilding the feature. Keep the
    /// wire wrapper intact so the next patch still addresses the same paths.
    @MainActor
    package func prepareForDrawing(_ tree: RenderNode) -> RenderNode {
        let runtime = Runtime.shared
        if let host = runtime.host {
            runtime.animationTime = host.now()
            runtime.stepFling(now: runtime.animationTime)
        }
        runtime.pendingPresentations.removeAll(keepingCapacity: true)
        guard case .stack(.depth) = tree.kind, tree.children.count > 1,
              let base = tree.children.first else { return tree }
        for layer in tree.children.dropFirst() {
            guard let present = layer.decodedPresentation, let content = layer.children.first else {
                runtime.pendingPresentations.removeAll(keepingCapacity: true)
                return tree
            }
            runtime.pendingPresentations.append(present(content))
        }
        return base
    }

    /// Decodes a finished `tree.proto` buffer into a fresh `RenderNode` tree.
    public func decode(bytes: [UInt8]) -> RenderNode {
        // A tree that doesn't parse (a desynced stream) decodes as nothing.
        guard let root = try? IsoFlat_Node(treeBytes: bytes) else { return RenderNode(kind: .box) }
        return node(root)
    }

    /// Applies a `Patch` buffer — the only wire format the reactor ships — to
    /// the retained tree and returns the new root.
    /// The desktop peer of the Android host's `FlatTree.applyPatch`: each op
    /// targets a node by positional path ("n", "n.0.1", …); `attrs_only`
    /// replaces just that node's attributes (children kept), otherwise the
    /// decoded subtree replaces it wholesale. The first patch after enabling
    /// diffs (and after every hot-reload swap, when `retained` is nil again) is
    /// a single full-tree op at "n". RenderNode is a reference type, so ops
    /// splice in place; unchanged subtrees keep their nodes (and closures).
    public func applyPatch(bytes: [UInt8], to retained: RenderNode?) -> RenderNode {
        guard let patch = try? IsoFlat_Patch(patchBytes: bytes) else { return retained ?? RenderNode(kind: .box) }
        var root = retained
        // A splice keeps the parent objects. Invalidate the same path as
        // InPlace.swift so chrome expansion, measurement and placement reach
        // the new nodes even when the window and proposal haven't changed.
        var trail: [RenderNode] = []
        // A drawn control can have a different child order from the wire
        // node it replaced. Walk the original, then restore it for expansion
        // only if the entire path was valid and the patch was applied.
        var expanded: [(RenderNode, Int, RenderNode)] = []
        func descend(_ parent: RenderNode, _ index: Int) -> RenderNode? {
            let children = parent.wireChildren
            guard children.indices.contains(index) else { return nil }
            trail.append(parent)
            let child = children[index]
            if let original = child.semanticNode {
                expanded.append((parent, index, original))
                return original
            }
            return child
        }
        func invalidatePath() {
            for (parent, index, original) in expanded { parent.wireChildren[index] = original }
            for ancestor in trail { ancestor.contentEpoch &+= 1 }
        }
        for index in 0..<patch.ops.count {
            expanded.removeAll(keepingCapacity: true)
            trail.removeAll(keepingCapacity: true)
            let op = patch.ops[index]
            guard let path = op.path else { continue }
            let segments = path.split(separator: ".").dropFirst().compactMap { Int($0) }
            if op.hasOrder || !op.order.isEmpty {
                // Reorder: the retained children by old index, -1 = the next insert.
                var target = root
                for segment in segments {
                    guard let cursor = target else { break }
                    target = descend(cursor, segment)
                }
                guard let target else { continue }
                trail.append(target)
                let old = target.wireChildren
                var inserted = 0
                target.wireChildren = op.order.compactMap { index -> RenderNode? in
                    if index >= 0, Int(index) < old.count { return old[Int(index)] }
                    guard inserted < op.inserts.count else { return nil }
                    defer { inserted += 1 }
                    return node(op.inserts[inserted])
                }
                invalidatePath()
                continue
            }
            guard let flat = op.node else { continue }
            let decoded = node(flat)
            if segments.isEmpty {
                // Root op: replace the whole tree (attrs-only keeps old children).
                if op.attrsOnly { decoded.wireChildren = root?.wireChildren ?? [] }
                root = decoded
                continue
            }
            // Walk to the op's parent; a path outside the retained shape means a
            // desynced stream — drop the op rather than splice at a wrong spot.
            var parent = root
            for segment in segments.dropLast() {
                guard let cursor = parent else { break }
                parent = descend(cursor, segment)
            }
            guard let parent, let leaf = segments.last, parent.wireChildren.indices.contains(leaf) else { continue }
            trail.append(parent)
            if op.attrsOnly {
                let old = parent.wireChildren[leaf]
                decoded.wireChildren = (old.semanticNode ?? old).wireChildren
            }
            if parent.hasWireLayers || decoded.decodedLayer != nil {
                parent.wireChildren[leaf] = decoded
            } else {
                parent.children[leaf] = decoded
            }
            invalidatePath()
        }
        // Non-nil after the first (root) op; the empty box guards a degenerate
        // empty-ops patch against a still-empty retained tree.
        return root ?? RenderNode(kind: .box)
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func node(_ n: IsoFlat_Node) -> RenderNode {
        let out = RenderNode(kind: kind(n))

        // Text / control attributes.
        attributes: switch n.kind {
        case .shape:
            // Fixed radii do not scale from the unit square. Ask for the
            // laid-out size after drawing, as the geometry reader does.
            if let id = n.params.first(where: { $0.key == "pathSize" })?.value {
                let requested = n.params.first(where: { $0.key == "pathFor" })?.value ?? ""
                out.awaitingFirstPath = requested.isEmpty
                let route = send
                var last = requested
                out.layoutReport = { frame in
                    let value = Self.pathKey(frame.size)
                    guard !value.isEmpty, value != last else { return }
                    last = value
                    route(id, value)
                }
            }
        case .text:
            out.font = Font(
                size: n.size.map { CGFloat($0) } ?? Font.body.size,
                weight: Font.Weight(value: Int(n.weight ?? 400)))
            if let color = n.color { out.color = self.color(color) }
            out.lineLimit = n.lines.map { Int($0) }
            for pair in n.params {
                switch pair.key {
                case "runs": out.textRuns = Self.colorRuns(pair.value ?? "")
                case "autoColor": out.colorAuto = pair.value == "1"
                case "colorName":
                    // A named label color follows this host's scheme. Keep
                    // literal RGB colors untouched, even when they coincide.
                    let parts = (pair.value ?? "").split(separator: "@")
                    let label: Color
                    switch parts.first ?? "" {
                    case "primary": label = .primary
                    case "secondary": label = .secondary
                    case "accentColor": label = .accentColor
                    default: continue
                    }
                    var opacity = parts.count == 2 ? Double(parts[1]) ?? 1 : 1
                    guard (0...1).contains(opacity) else { continue }
                    if let rgba = n.color {
                        // The name rounds opacity to hundredths. Recover the
                        // multiplier from the guest's alpha when needed. Only
                        // primary has different base alphas (black or white).
                        let base = rgba.r == Float(label.dr) ? label.da : label.la
                        if Float(base * opacity) != rgba.a {
                            opacity = Double(rgba.a) / base
                        }
                    }
                    if (0...1).contains(opacity) { out.color = label.opacity(opacity) }
                case "mono" where pair.value == "1": out.font.design = .monospaced
                case "textStyle": out.font.textStyle = pair.value
                case "tnum" where pair.value == "1": out.font = out.font.monospacedDigit()
                case "design" where pair.value == "serif": out.font.design = .serif
                case "design" where pair.value == "rounded": out.font.design = .rounded
                case "family": out.font.family = pair.value
                case "symbol": out.symbolName = pair.value
                case "symbolImage": out.symbolIsImage = pair.value == "1"
                case "imageScale":
                    if let scale = pair.value, ["small", "medium", "large"].contains(scale) {
                        out.hostHints.append(("imageScale", scale))
                    }
                case "symbol2": out.symbolSecondary = pair.value.flatMap(Self.hexColor)
                default: break
                }
            }
        case .scroll:
            // Without a path all scrolls share the empty key. The shortest
            // pane then clamps every other pane's offset during placement.
            for pair in n.params {
                switch pair.key {
                case "scrollID": out.identityPath = pair.value
                case "bounce": out.scrollBounce = pair.value
                case "scrollDisabled": out.scrollDisabled = pair.value == "1"
                case "indicators": out.showsIndicators = pair.value != "hidden"
                default: break
                }
            }
        case .spacer:
            // Stacks assign an axis in the source tree. The encoder carries
            // it in the growth flags. Without it the spacer is flexible on
            // both axes when an enclosing stack measures the whole row.
            if n.growW != n.growH {
                out.spacerAxis = n.growW ? .horizontal : .vertical
            }
        case .textfield:
            out.font = Font(size: n.size.map { CGFloat($0) } ?? Font.body.size)
            out.identityPath = n.id
            out.fontAuto = true
            var minimumLines = 1
            var maximumLines = 5
            for kv in n.params {
                switch kv.key {
                case "secure": out.secureEntry = kv.value == "1"
                case "container":
                    out.document = kv.value.flatMap(DocumentContainer.init)
                    if let id = n.params.first(where: { $0.key == "pageId" })?.value, !id.isEmpty,
                       let value = n.params.first(where: { $0.key == "pageRequest" })?.value,
                       let request = Int(value), request != Int.min {
                        let route = self.send
                        out.document?.pageControl = .init(id: id, request: request) { range, back, forward, seq in
                            route(id, "\(range.lowerBound),\(range.upperBound),\(back ? 1 : 0),\(forward ? 1 : 0),\(seq)")
                        }
                    }
                    if let color = n.color { out.color = self.color(color) }
                    out.font.weight = Font.Weight(value: Int(n.weight ?? 400))
                case "design" where kv.value == "serif": out.font.design = .serif
                case "design" where kv.value == "rounded": out.font.design = .rounded
                case "family": out.font.family = kv.value
                case "selId":
                    guard let id = kv.value, !id.isEmpty else { break }
                    let route = self.send
                    out.selectionSet = { start, end in route(id, "\(start),\(end)") }
                case "sel":
                    let values = kv.value?.split(separator: ",", omittingEmptySubsequences: false) ?? []
                    guard values.count == 3, let start = Int(values[0]), let end = Int(values[1]),
                          let request = Int(values[2]), start >= 0, end >= start, request > 0 else { break }
                    out.selectionGet = { (start, end, request) }
                case "editor": out.textEditor = kv.value == "1"
                case "mono" where kv.value == "1": out.font = out.font.monospaced()
                case "textStyle": out.font.textStyle = kv.value
                case "appFont": out.fontAuto = kv.value != "1"
                case "axis" where kv.value == "v": out.textAxis = .vertical
                case "minLines": minimumLines = max(1, Int(kv.value ?? "") ?? 1)
                case "maxLines": maximumLines = max(1, Int(kv.value ?? "") ?? 5)
                case "submit":
                    guard let id = kv.value, !id.isEmpty else { break }
                    let route = self.send
                    out.textSubmit = { route(id, "") }
                default: break
                }
            }
            if out.textAxis == .vertical {
                out.lineRange = minimumLines ... max(minimumLines, maximumLines)
            }
            let initial = n.v ?? ""
            out.textGet = { initial }
            if let edit = n.edit {
                let route = self.send
                out.textSet = { value in route(edit, value) }
            }
        case .box:
            // A geometry reader: the guest built its content for the whole
            // window until told otherwise (TreeEncoder), so its frame here,
            // once laid out, goes back to it. It builds again at that size,
            // which then reports the same and settles. Untold, a reader's
            // content as tall as the window under a navigation bar made the
            // column taller than the window, and the window centred it: the
            // bar half above the top.
            for kv in n.params where kv.key == "geo" {
                guard let id = kv.value else { continue }
                out.layoutReport = { [weak self] frame in self?.report(id: id, frame: frame) }
            }
            // `ViewThatFits`, for the core's layout to choose (Layout.swift).
            for kv in n.params where kv.key == "fits" {
                var axes: Axis.Set = []
                if kv.value.contains("h") { axes.insert(.horizontal) }
                if kv.value.contains("v") { axes.insert(.vertical) }
                out.fitsAxes = axes
            }
        case .presentation:
            guard let id = n.dismiss else { break }
            let route = self.send
            var params: [String: String] = [:]
            for pair in n.params { params[pair.key] = pair.value }
            let style: PresentationStyle
            switch n.style ?? .sheet {
            case .sheet:
                if let kind = params["request"] {
                    guard let result = params["result"] else { break attributes }
                    let options = n.params.filter { $0.key != "request" && $0.key != "result" }
                    style = .request(kind: kind, params: options.map { ($0.key, $0.value) },
                                     onResult: { route(result, $0) })
                } else {
                    style = params["cover"] == "1" ? .cover : .sheet
                }
            case .popover: style = .popover
            case .alert: style = .alert(title: n.title ?? "", message: n.message ?? "")
            }
            out.decodedPresentation = { content in
                // Modifiers travel on the wrapper, but the drawn host reads
                // them from the current (possibly replaced) content.
                content.presentationDetents = params["detents"]
                content.presentationDragIndicator = params["grabber"].map { $0 == "0" ? "hidden" : "visible" }
                content.presentationDismissDisabled = params["nodismiss"] == "1"
                content.presentationSizing = params["sizing"]
                content.presentationCompactAdaptation = params["compact"]
                return PendingPresentation(
                    id: params["popoverId"] ?? id, style: style, content: content,
                    dismiss: { route(id, "") }, popoverAttachment: params["attach"],
                    popoverArrowEdge: params["arrowEdge"])
            }
        case .slider:
            out.sliderFraction = n.num ?? 0
            out.sliderSteps = n.params.first { $0.key == "steps" }.flatMap { Double($0.value) }
            if let edit = n.edit {
                out.identityPath = n.id ?? edit
                let route = self.send
                out.sliderSet = { value in route(edit, String(value)) }
                // Only a guest that asks: another reads "begin" as a value.
                if n.params.contains(where: { $0.key == "editing" && $0.value == "1" }) {
                    out.sliderEditing = { editing in route(edit, editing ? "begin" : "end") }
                }
            }
        default:
            break
        }

        // Stack vs. leaf alignment + spacing.
        if case .stack = n.kind {
            out.stackAlignment = alignment(n)
            out.stackSpacing = n.spacing.map { CGFloat($0) }
            out.isLabel = n.params.contains { $0.key == "label" && $0.value == "1" }
        } else {
            out.alignment = alignment(n)
        }

        // Frame / greediness (encoder folds maxWidth==.infinity into expandW,
        // and propagated child greediness into growW; IsomerTreeView unions
        // both into a stretched frame, so we do too).
        out.fixedWidth = n.width.map { CGFloat($0) }
        out.fixedHeight = n.height.map { CGFloat($0) }
        out.expandsWidth = n.expandW || n.growW
        out.expandsHeight = n.expandH || n.growH

        if let inset = padding(n) { out.padding = inset }
        out.opacity = n.opacity ?? 1
        if let blur = n.params.first(where: { $0.key == "blur" })?.value {
            out.hostHints.append(("blur", blur))
        }

        // `radius` is shared: the shape/gradient kinds consumed it as the shape
        // corner (in `kind(_:)`); for every other kind it's the node's own
        // cornerRadius (or, for a plain box, the corner of its bg fill).
        if case .shape = n.kind {} else if case .gradient = n.kind {} else {
            out.cornerRadius = CGFloat(n.radius ?? 0)
        }

        // Collapsed background fill (solid color or gradient) → a background node.
        if let bg = n.bg {
            out.background = [fillNode(shape: bgShape(n), fill: ground(bg, node: n, key: "bgName"))]
        } else if case .gradient = n.kind {
            // handled by kind()
        } else if let gradient = n.gradient, let paint = parseGradient(gradient) {
            out.background = [RenderNode(kind: .gradient(bgShape(n), paint))]
        }
        // Old guests send no mask. Only plain fills extend by default.
        if (n.radius ?? 0) <= 0 { out.background.first?.fillEdges = .all }

        if let shadow = n.shadow {
            out.shadow = ShadowSpec(
                color: color(shadow.color),
                radius: CGFloat(shadow.radius),
                x: CGFloat(shadow.x),
                y: CGFloat(shadow.y))
        }

        if let tap = n.tap {
            let route = self.send
            out.tapAction = { route(tap, "") }
            if let count = n.params.first(where: { $0.key == "tapCount" })?.value {
                out.tapCount = Int(count) ?? 1
            }
            if let space = n.params.first(where: { $0.key == "tapAt" })?.value {
                out.tapAt = { route(tap, "\($0.x),\($0.y)") }
                out.tapsInWindow = space == "global"
            }
            out.pressFeedback = PressFeedback(rawValue: Int(n.feedback ?? 0)) ?? .none
        }

        // Visual transforms, as the guest's animator left them this frame
        // (a 2048 board's cells are each `.offset` into place).
        out.offsetX = CGFloat(n.offsetX ?? 0)
        out.offsetY = CGFloat(n.offsetY ?? 0)
        out.scaleEffect = CGFloat(n.scale ?? 1)
        for kv in n.params {
            switch kv.key {
            case "button": out.buttonStyleName = kv.value
            case "compactLargeTitle" where kv.value == "1": out.hostHints.append(("compactLargeTitle", "1"))
            case "undimmedLabel" where kv.value == "1": out.hostHints.append(("undimmedLabel", "1"))
            case "role" where kv.value == "destructive": out.buttonRole = .destructive
            case "controlSize": out.buttonControlSize = kv.value
            case "borderShape": out.buttonBorderShape = kv.value
            case "disabled": out.buttonDisabled = kv.value == "1"
            case "tint":
                if let color = kv.value.flatMap(Self.hexColor) {
                    out.tint = namedFill(n.params.first { $0.key == "tintName" }?.value, fallback: color)
                }
            case "safeArea": out.ignoresSafeArea = kv.value == "ignore"
            case "safeEdges":
                if let mask = Int8(kv.value) {
                    out.ignoredContainerEdges = Edge.Set(rawValue: mask).intersection(.all)
                }
            case "bgEdges":
                if let mask = Int8(kv.value) {
                    out.background.first?.fillEdges = Edge.Set(rawValue: mask).intersection(.all)
                }
            // Finite frame limits travel separately from fixed dimensions.
            // A capped scroll view must not consume the whole window.
            case "minW": out.minWidth = Double(kv.value).map { CGFloat($0) }
            case "maxW": out.maxWidth = Double(kv.value).map { CGFloat($0) }
            case "minH": out.minHeight = Double(kv.value).map { CGFloat($0) }
            case "maxH": out.maxHeight = Double(kv.value).map { CGFloat($0) }
            case "posX": out.positionX = Double(kv.value).map { CGFloat($0) }
            case "posY": out.positionY = Double(kv.value).map { CGFloat($0) }
            case "clip": out.clipsContent = kv.value == "1"
            case "select": out.textSelection = kv.value == "1"
            case "nohit": out.hitTestingDisabled = kv.value == "1"
            // A template image's colour ("#rrggbbaa").
            case "template": out.imageTint = kv.value.flatMap(Self.hexColor)
            case "layer":
                guard let kind = kv.value, ["background", "overlay", "mask"].contains(kind) else { break }
                let axes = n.params.first { $0.key == "layerAlign" }?.value?.split(separator: ",") ?? []
                let h: HorizontalAlignment = axes.first == "start" ? .leading : axes.first == "end" ? .trailing : .center
                let v: VerticalAlignment = axes.last == "start" ? .top : axes.last == "end" ? .bottom : .center
                out.decodedLayer = (kind, Alignment(horizontal: h, vertical: v))
            // `onScrollPhaseChange` on a scroll: the phases this host's
            // drag, fling and wheel give it go back to the guest's scroll.
            case "phase":
                guard let id = kv.value else { break }
                let route = self.send
                out.scrollPhaseHandlers = [(id, { phase, geometry, velocity in
                    let size = geometry.map { g in
                        [g.contentOffset.x, g.contentOffset.y, g.contentSize.width, g.contentSize.height,
                         g.containerSize.width, g.containerSize.height, g.contentInsets.top, g.contentInsets.leading,
                         g.contentInsets.bottom, g.contentInsets.trailing].map { String(Double($0)) }.joined(separator: ",")
                    } ?? ""
                    let speed = velocity.map { "\(Double($0.dx)),\(Double($0.dy))" } ?? ""
                    route(id, "\(phase.debugDescription);\(size);\(speed)")
                })]
            default: break
            }
        }
        // A drag on the node: its movement goes back to the guest's
        // onChanged/onEnded by the node's drag id, as Apple's tree view sends it.
        if let drag = n.drag {
            let route = self.send
            var params: [String: String] = [:]
            for pair in n.params where pair.key.hasPrefix("drag") { params[pair.key] = pair.value }
            // Older guests omitted the distance. Keep the six-point fallback.
            let distance = params["dragMin"].flatMap(Double.init) ?? 6
            var gesture = DragGesture(
                minimumDistance: distance.isFinite ? CGFloat(max(0, distance)) : 6,
                coordinateSpace: params["dragSpace"] == "global" ? CoordinateSpace.global : .local)
            let from = params["dragAt"] != nil
            let moved = { (value: DragGesture.Value) in
                "\(value.translation.width),\(value.translation.height)"
                    + (from ? ",\(value.startLocation.x),\(value.startLocation.y)" : "")
            }
            gesture.onChangedAction = { value in route(drag, "changed:" + moved(value)) }
            gesture.onEndedAction = { value in route(drag, "ended:" + moved(value)) }
            gesture.onCancelledAction = { route(drag, "cancelled") }
            out.dragGesture = gesture
        }

        if !n.ch.isEmpty {
            out.wireChildren = (0..<n.ch.count).map { node(n.ch[$0]) }
        }
        return out
    }

    // MARK: - Kind

    // swiftlint:disable:next cyclomatic_complexity
    private func kind(_ n: IsoFlat_Node) -> RenderNode.Kind {
        switch n.kind {
        case .box:
            return .box
        case .text:
            return .text(n.v ?? "")
        case .shape:
            return .shape(shapeKind(n), fill: n.fill.map { ground($0, node: n, key: "fillName") }, stroke: stroke(n))
        case .stack:
            return .stack(axis(n.axis))
        case .spacer:
            return .spacer(n.min.map { CGFloat($0) })
        case .divider:
            return .divider
        case .scroll:
            return .scroll(axis(n.axis))
        case .image:
            return .image(
                source: n.src ?? "",
                isRemote: n.remote ?? false,
                resizable: n.resizable ?? false,
                fit: n.fit ?? false)
        case .textfield:
            return .textField(placeholder: n.placeholder ?? "")
        case .slider:
            return .slider
        case .gradient:
            let paint = n.gradient.flatMap(parseGradient)
                ?? GradientPaint(kind: .solid, stops: [Gradient.Stop(color: .clear, location: 0)])
            return .gradient(shapeKind(n), paint)
        case .hostview:
            return .hostView(hostSpec(n))
        case .progress:
            return .progress(n.num)
        case .presentation:
            // Keep the wire layer addressable until prepareForDrawing.
            return .stack(.depth)
        }
    }

    // Match the native host's tenths of a point without a locale-dependent
    // decimal separator. The encoder echoes the same key in pathFor.
    private static func pathKey(_ size: CGSize) -> String {
        let width = (Double(size.width) * 10).rounded() / 10
        let height = (Double(size.height) * 10).rounded() / 10
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return "" }
        return "\(width)x\(height)"
    }

    private func report(id: String, frame: CGRect) {
        let value = "\(Double(frame.width))x\(Double(frame.height))@\(Double(frame.minX)),\(Double(frame.minY))"
        guard reportedGeometry[id] != value else { return }
        reportedGeometry[id] = value
        send(id, value)
    }

    private func hostSpec(_ n: IsoFlat_Node) -> HostViewSpec {
        var params: [String: String] = [:]
        for kv in n.params { params[kv.key] = kv.value }
        var onChange: ((String) -> Void)?
        if let edit = n.edit {
            let route = self.send
            onChange = { value in route(edit, value) }
        }
        return HostViewSpec(
            id: n.edit ?? n.id ?? "",
            kind: n.view ?? "",
            params: params,
            value: n.v ?? "",
            options: n.options.compactMap { $0 },
            onChange: onChange)
    }

    // MARK: - Scalar mappings

    // FlatTreeEncoder sends Character counts, style flags (possibly
    // empty), optional RGBA and an optional system colour name. Retain
    // uncoloured spans too so the next token keeps its position.
    private static func colorRuns(_ value: String) -> [TextRun] {
        var result: [TextRun] = []
        for part in value.split(separator: ";") {
            let fields = part.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count >= 2, let length = Int(fields[0]), length >= 0 else { return [] }
            var run = TextRun(length: length)
            if fields.count >= 3 {
                let rgba = fields[2].split(separator: ",", omittingEmptySubsequences: false)
                guard rgba.count == 4, let red = Double(rgba[0]), let green = Double(rgba[1]),
                      let blue = Double(rgba[2]), let alpha = Double(rgba[3]),
                      red.isFinite, green.isFinite, blue.isFinite, alpha.isFinite else { return [] }
                run.color = Color(red: red, green: green, blue: blue, opacity: alpha)
            }
            result.append(run)
        }
        return result
    }

    /// "#rrggbbaa" (the encoder's `wireHexColor`) as a colour.
    static func hexColor(_ text: String) -> Color? {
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

    // A guest may run on a different platform. Keep semantic window
    // grounds distinct from literal fills of the same RGB value.
    private func ground(_ c: IsoFlat_ColorRGBA, node: IsoFlat_Node, key: String) -> Color {
        let name = node.params.first(where: { $0.key == key })?.value
        if isWindowGround(name) { return Color.windowBackground.opacity(Double(c.a)) }
        #if os(iOS)
        return namedFill(name, fallback: color(c))
        #else
        return color(c)
        #endif
    }

    // A name such as secondary@0.08 describes both the dynamic color and
    // its multiplier. Retain the fallback RGBA for hosts without that color.
    private func namedFill(_ name: String?, fallback: Color) -> Color {
        guard let name else { return fallback }
        let parts = name.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count <= 2, let first = parts.first, !first.isEmpty else { return fallback }
        var fill = fallback
        if parts.count == 2 {
            guard let alpha = Double(parts[1]), (0...1).contains(alpha) else { return fallback }
            fill.systemOpacity = alpha
        }
        fill.systemName = String(first)
        return fill
    }

    private func isWindowGround(_ name: String?) -> Bool {
        name == "windowBackground" || name?.hasPrefix("windowBackground@") == true
    }

    private func color(_ c: IsoFlat_ColorRGBA) -> Color {
        Color(red: Double(c.r), green: Double(c.g), blue: Double(c.b), opacity: Double(c.a))
    }

    private func stroke(_ n: IsoFlat_Node) -> (Color, CGFloat)? {
        guard let s = n.stroke else { return nil }
        return (color(s), CGFloat(n.strokeWidth ?? 1))
    }

    private func axis(_ axis: IsoFlat_Axis?) -> StackAxis {
        switch axis {
        case .horizontal: return .horizontal
        case .depth: return .depth
        default: return .vertical
        }
    }

    /// The shape kind for a `.shape`/`.gradient` node: `radius` carried the
    /// shape's own corner radius (encoder `flatShape`).
    private func shapeKind(_ n: IsoFlat_Node) -> ShapeKind {
        // An app's own shape travels as its path (encoder: the `path` param).
        for kv in n.params where kv.key == "path" {
            if let text = kv.value, let path = Path(serialized: text) { return .path(path) }
        }
        switch n.shape {
        case .circle: return .circle
        case .capsule: return .capsule
        default:
            let radius = n.radius ?? 0
            return radius > 0 ? .roundedRectangle(CGFloat(radius)) : .rectangle
        }
    }

    /// The shape a collapsed background fill takes: encoder stored 9999 for
    /// circle/capsule backgrounds and the literal radius otherwise.
    private func bgShape(_ n: IsoFlat_Node) -> ShapeKind {
        let radius = n.radius ?? 0
        if radius >= 9999 { return .capsule }
        return radius > 0 ? .roundedRectangle(CGFloat(radius)) : .rectangle
    }

    private func fillNode(shape: ShapeKind, fill: Color) -> RenderNode {
        RenderNode(kind: .shape(shape, fill: fill, stroke: nil))
    }

    private func alignment(_ n: IsoFlat_Node) -> Alignment {
        let horizontal: HorizontalAlignment
        switch n.alignH {
        case .start: horizontal = .leading
        case .end: horizontal = .trailing
        default: horizontal = .center
        }
        let vertical: VerticalAlignment
        switch n.alignV {
        case .start: vertical = .top
        case .end: vertical = .bottom
        default: vertical = .center
        }
        return Alignment(horizontal: horizontal, vertical: vertical)
    }

    private func padding(_ n: IsoFlat_Node) -> EdgeInsets? {
        guard n.padding.count == 4 else { return nil }
        return EdgeInsets(
            top: CGFloat(n.padding[0]),
            leading: CGFloat(n.padding[1]),
            bottom: CGFloat(n.padding[2]),
            trailing: CGFloat(n.padding[3]))
    }

    // MARK: - Gradient JSON → GradientPaint (inverse of GradientPaint.json())

    private func parseGradient(_ json: String) -> GradientPaint? {
        guard let root = parseJSON(json), case .object = root else { return nil }
        let stops: [Gradient.Stop] = (root["stops"].array ?? []).compactMap { entry in
            guard let c = entry["c"].array?.compactMap({ $0.double }), c.count == 4 else { return nil }
            return Gradient.Stop(
                color: isWindowGround(entry["n"].string)
                    ? Color.windowBackground.opacity(c[3])
                    : Color(red: c[0], green: c[1], blue: c[2], opacity: c[3]),
                location: CGFloat(entry["l"].double ?? 0))
        }
        guard !stops.isEmpty else { return nil }

        func point(_ key: String, _ fallback: UnitPoint) -> UnitPoint {
            guard let p = root[key].array?.compactMap({ $0.double }), p.count == 2 else { return fallback }
            return UnitPoint(x: p[0], y: p[1])
        }

        let kind: GradientPaint.Kind
        switch root["kind"].string {
        case "linear":
            kind = .linear(start: point("p0", .top), end: point("p1", .bottom))
        case "radial" where (root["ell"].array?.count ?? 0) == 2:
            let fractions: [Double] = root["ell"].array?.map { $0.double ?? 0 } ?? [0, 0.5]
            kind = .elliptical(
                center: point("c", .center),
                startFraction: CGFloat(fractions[0]),
                endFraction: CGFloat(fractions[1]))
        case "radial":
            kind = .radial(
                center: point("c", .center),
                startRadius: CGFloat(root["sr"].double ?? 0),
                endRadius: CGFloat(root["er"].double ?? 0))
        case "angular":
            kind = .angular(
                center: point("c", .center),
                startAngle: Angle(radians: root["a0"].double ?? 0),
                endAngle: Angle(radians: root["a1"].double ?? 0))
        default:
            kind = .solid
        }
        return GradientPaint(kind: kind, stops: stops, material: root["material"].string)
    }
}

private extension RenderNode {
    var hasWireLayers: Bool {
        background.last?.decodedLayer != nil || !overlay.isEmpty || !mask.isEmpty
    }

    // The encoder prepends backgrounds and appends overlays and masks.
    // Keep patch indices in that order. A folded fill has no wire index.
    var wireChildren: [RenderNode] {
        get {
            guard hasWireLayers else { return children }
            return background.filter { $0.decodedLayer != nil } + children + overlay + mask
        }
        set {
            guard hasWireLayers || newValue.contains(where: { $0.decodedLayer != nil }) else {
                children = newValue
                return
            }
            background.removeAll { $0.decodedLayer != nil }
            children.removeAll()
            overlay.removeAll()
            mask.removeAll()
            for child in newValue {
                guard let layer = child.decodedLayer else { children.append(child); continue }
                switch layer.kind {
                case "background":
                    backgroundAlignment = layer.alignment
                    background.append(child)
                case "overlay":
                    overlayAlignment = layer.alignment
                    overlay.append(child)
                default:
                    maskAlignment = layer.alignment
                    mask.append(child)
                }
            }
        }
    }
}
