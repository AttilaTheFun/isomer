// The native SwiftUIRenderer's Apple half: interprets the render-tree
// protobuf message (shared/wire/tree.proto) as REAL SwiftUI views. The tree
// producer runs elsewhere — a wasm module under WasmKit in the hot-reload
// example host, where the runtime binds `SwiftUIRenderer { bytes in … }` —
// and events go back by node id through `send` (the counterpart of
// `Runtime.hostViewEvent(id:value:)`).
//
// v1 kind coverage (grow with the demo): box/stack/scroll/spacer/divider/
// text/shape/gradient/image/progress/textField/slider/toggle/picker/menu/
// datepicker/navbar/tabbar host views, presentations as overlay layers.
// Native `.sheet`/NavigationStack mapping is future work — presentations
// and bars render as styled layers driven purely by the tree.

import IsomerMapKit
import os
import SwiftUI
public import IsomerSwiftUI

/// Renders the retained patch tree (`FlatPatchTree.apply` output). Cheap:
/// node views read own attributes zero-copy from the flatbuffer, and an
/// unchanged subtree keeps its `PatchedNode` reference across frames.
public struct IsomerTreeView: View {
    private let root: PatchedNode
    private let send: (String, String) -> Void

    public init(root: PatchedNode, send: @escaping (String, String) -> Void) {
        self.root = root
        self.send = send
    }

    /// Whether a feature's `map` nodes are drawn: only in an app with a map
    /// engine linked (//shared:map_engine_apple). The feature has to know
    /// before it starts (WasmView).
    package static var showsMaps: Bool { HostMap.isDrawn }

    public var body: some View {
        IsomerTreeBenchHook.bodyTick?()
        // Presentations arrive as extra depth-stack layers over the root;
        // peel them off and present them NATIVELY (real .sheet / .alert)
        // instead of drawing overlay panels.
        let (base, presentations) = Self.splitPresentations(root)
        // Popovers hang from their views (param "popover"), as SwiftUI's
        // do: the views find their layers here.
        var popovers: [String: PatchedNode] = [:]
        for layer in presentations where layer.flat.style == .popover {
            if let id = layer.flat.params.first(where: { $0.key == "popoverId" })?.value { popovers[id] = layer }
        }
        return NodeView(pnode: base, send: send)
            .environment(\.isoPopovers, popovers)
            .modifier(NativePresentations(presentations: presentations, send: send))
    }

    /// When the root is the presentation wrapper (a depth stack whose extra
    /// layers are `presentation` nodes), returns (base content, layers).
    static func splitPresentations(_ root: PatchedNode) -> (PatchedNode, [PatchedNode]) {
        guard root.kind == .stack, root.flat.axis == .depth,
              root.children.count > 1,
              root.children.dropFirst().allSatisfy({ $0.kind == .presentation }),
              let base = root.children.first
        else { return (root, []) }
        return (base, Array(root.children.dropFirst()))
    }
}

// MARK: - Node dispatch

/// A child node with its identity among its siblings: the key the guest
/// gives it (its place in the app's structure, `IsoFlat_Node.key`), else its
/// position. SwiftUI keeps a view across frames by that identity, so a view
/// stays the same view (a field its focus, a scroll view its offset) when a
/// sibling comes in before it, as in the app's own SwiftUI; by position, a
/// row of suggestions put in above a composer's field made the field a new
/// one, and the keyboard went away.
struct KeyedNode: Identifiable {
    let id: SiblingID
    let node: PatchedNode
}

func keyedNodes(_ nodes: [PatchedNode]) -> [KeyedNode] {
    // A node's key is fixed for its object's life: reading it observes
    // nothing of the child, so a child's change draws the child alone.
    zip(siblingIDs(nodes.map(\.key)), nodes).map { KeyedNode(id: $0, node: $1) }
}

/// A child's identity among its siblings. The two cases never equal each
/// other, so no key can pass for a position (a key spelled "#1" is still a
/// key), and the occurrence keeps a key the guest repeats distinct.
package enum SiblingID: Hashable {
    /// The guest's key, and which of the siblings with that key this is (0
    /// for the first): keys are unique among siblings, but a repeated one
    /// must not make two views one.
    case key(String, occurrence: Int)
    /// No key: the child's position among its siblings.
    case position(Int)
}

/// The identities of siblings with these keys (nil: no key), all distinct.
package func siblingIDs(_ keys: [String?]) -> [SiblingID] {
    var occurrences: [String: Int] = [:]
    return keys.enumerated().map { index, key in
        guard let key else { return .position(index) }
        let occurrence = occurrences[key, default: 0]
        occurrences[key] = occurrence + 1
        return .key(key, occurrence: occurrence)
    }
}

/// A node of the tree. Equal while its `PatchedNode` is the same object,
/// which it is for the node's life (FlatPatchTree changes nodes in place):
/// a parent drawn again skips its children's bodies. A node's own changes
/// reach this view alone, by Observation: its body reads the node's
/// attributes and children, so an op on them draws this view again and
/// none above it; its transforms and opacity are read only by the
/// `LayerOpacity` and `LayerTransform` modifiers, so an op that only moves
/// or fades it does not run this body at all. (`send` is the model's, the
/// same for a tree's life.)
struct NodeView: View, Equatable {
    let pnode: PatchedNode
    let send: (String, String) -> Void
    /// A text field's focus (`.focused` in the guest ↔ the real keyboard).
    @FocusState private var fieldFocused: Bool
    /// Inside a scroll: a geometry reader here reports its size alone.
    @Environment(\.isomerInScroll) private var inScroll

    static func == (lhs: NodeView, rhs: NodeView) -> Bool { lhs.pnode === rhs.pnode }

    /// Own attributes, zero-copy from the patch buffer.
    var node: IsoFlat_Node { pnode.flat }

    var body: some View {
        let _ = IsomerTreeStats.nodeBodies += 1
        content
            .modifier(Decorations(node: node, layer: pnode.layer, send: send))
    }

    /// Whether a Toggle and its label are the system's one control: on the
    /// iPhone and iPad, whose Toggle spreads over the width as the core's
    /// row does (the Mac's is a checkbox before its label).
    #if os(iOS)
    private static let drawsToggles = true
    #else
    private static let drawsToggles = false
    #endif

    @ViewBuilder private var content: some View {
        if nodeParam("native") == "stepper" {
            // The core's stepper (a label and two buttons): the system's.
            NativeStepper(pnode: pnode, send: send)
        } else if nodeParam("native") == "progress",
                  let bar = pnode.children.first(where: { $0.flat.kind == .progress }),
                  let label = pnode.children.first(where: { $0.flat.kind != .progress }) {
            // A ProgressView with a label: the system's, the label in its
            // own font and colour (a text's string as the app gave it).
            NativeLabelledProgress(bar: bar, label: label, send: send)
        } else if Self.drawsToggles, nodeParam("native") == "toggle",
                  let label = pnode.children.first, let control = pnode.children.last,
                  control.flat.kind == .hostview, control.flat.view == "toggle" {
            // A Toggle with its label: the system's.
            NativeToggle(control: control, label: label, send: send)
        } else if nodeParam("native") == "lazyvgrid" {
            // A LazyVGrid: the system's, its columns in its own width.
            NativeLazyVGrid(pnode: pnode, send: send)
        } else if nodeParam("native") == "unavailable" {
            // The core's ContentUnavailableView: the system's, from its parts.
            // In a scroll, at its ideal height, as Apple's lays out there:
            // otherwise its stack, placing it with the height it measured,
            // shares that between its flexible children, and the system
            // centres the symbol, title and description in the extra (9 pt
            // low beside another, iPhone parity's lists.empty).
            if inScroll {
                NativeUnavailable(pnode: pnode, send: send).fixedSize(horizontal: false, vertical: true)
            } else {
                NativeUnavailable(pnode: pnode, send: send)
            }
        } else if nodeParam("native") == "disclosure" {
            // The core's DisclosureGroup: the system's, from its parts (in a
            // List, its header and content are rows, its chevron trailing).
            NativeDisclosure(pnode: pnode, send: send)
        } else if nodeParam("native") == "groupbox" {
            // The core's GroupBox: the system's, from its parts.
            NativeGroupBox(pnode: pnode, send: send)
        } else if nodeParam("native") == "controlgroup" || nodeParam("native") == "controlgroupmenu" {
            // The core's ControlGroup: the system's, from its controls.
            NativeControlGroup(pnode: pnode, send: send)
        } else {
            kindContent
        }
    }

    @ViewBuilder private var kindContent: some View {
        switch node.kind {
        case .box:
            boxBody
        case .text:
            textBody
        case .shape:
            AnyShapeView(node: node, send: send)
        case .gradient:
            AnyShapeView(node: node, send: send)
        case .stack:
            stackBody
        case .spacer:
            Spacer(minLength: node.min.map { CGFloat($0) } ?? 0)
        case .divider:
            // Upright in a row, as the guest's layout says. The system's takes
            // the direction of the stack right around it, and a divider's
            // modifiers are boxes here, where it would lie flat.
            if node.growH { HStack(spacing: 0) { Divider() } } else { Divider() }
        case .scroll:
            if nodeParam("list") == "1", node.axis != .horizontal {
                // A `List` renders as the REAL thing: native separators,
                // insets, and (in a split sidebar) sidebar styling.
                ListBody(pnode: pnode, send: send)
                    .environment(\.isomerInScroll, true)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(node.axis == .horizontal ? .horizontal : .vertical, showsIndicators: false) {
                        children(inheritAxis: node.axis == .horizontal ? .horizontal : .vertical)
                            .environment(\.isomerInScroll, true)
                    }
                    .modifier(KeyboardDismissModifier(mode: nodeParam("dismissKeyboard")))
                    .modifier(ScrollBounceModifier(spec: nodeParam("bounce")))
                    .modifier(ScrollEdgeModifier(top: nodeParam("edgeTop"), bottom: nodeParam("edgeBottom")))
                    .modifier(ScrollAnchorModifier(anchor: nodeParam("anchor"), role: nodeParam("anchorFor"), align: nodeParam("anchorAlign")))
                    .modifier(ScrollGeometryReporter(id: nodeParam("geometry"), send: send))
                    .modifier(ScrollPhaseReporter(id: nodeParam("phase"), send: send))
                    // `ScrollViewProxy.scrollTo` from the guest: "<id>|<tick>|<anchor>".
                    // Every ScrollView sees it; only the one containing the id moves.
                    .onChange(of: nodeParam("scrollTo")) { request in hostScrollTo(request, proxy: proxy) }
                    .onAppear { hostScrollTo(nodeParam("scrollTo"), proxy: proxy) }
                }
            }
        case .image:
            imageBody
        case .textfield:
            textFieldBody
        case .slider:
            sliderBody
        case .progress:
            // `.progressViewStyle`: the guest's choice ("pstyle"), else the
            // platform's.
            switch (node.num, nodeParam("pstyle")) {
            case (let value?, "circular"): ProgressView(value: value).progressViewStyle(.circular)
            case (let value?, "linear"): ProgressView(value: value).progressViewStyle(.linear)
            case (let value?, _): ProgressView(value: value)
            case (nil, "circular"): ProgressView().progressViewStyle(.circular)
            case (nil, "linear"): ProgressView().progressViewStyle(.linear)
            case (nil, _): ProgressView()
            }
        case .hostview:
            switch node.view {
            case "navstack":
                NavStackBody(pnode: pnode, send: send)
            case "navsplit":
                NavSplitBody(pnode: pnode, send: send)
            case "tabs":
                TabsBody(pnode: pnode, send: send)
            case "menu" where !pnode.children.isEmpty:
                // A label of the app's own (a symbol in a circle, an
                // avatar): drawn as the app made it, not as the word "Menu"
                // (which a composer's 44 pt attach button cut to "M…").
                Menu {
                    MenuItems(node: node, send: send)
                } label: {
                    NodeView(pnode: pnode.children[0], send: send)
                }
                .modifier(MenuIndicatorHidden(hidden: nodeParam("indicator") == "hidden"))
                .modifier(NativeMenuStyle(name: nodeParam("menuStyle")))
            default:
                HostViewBody(node: node, send: send)
            }
        case .presentation:
            PresentationBody(pnode: pnode, send: send)
        }
    }

    /// A child's decoration layer ("background" / "overlay"), if it is one.
    private func layer(of child: PatchedNode) -> String? {
        child.layerRole
    }

    /// `.overlay(alignment:)` / `.background(alignment:)` from the layer's
    /// "layerAlign" param ("<start|center|end>,<start|center|end>").
    private func layerAlignment(_ child: PatchedNode?) -> Alignment {
        guard let child else { return .center }
        var value = "center,center"
        for kv in child.flat.params where kv.key == "layerAlign" { value = kv.value }
        let parts = value.split(separator: ",").map(String.init)
        let horizontal: HorizontalAlignment = parts.first == "start" ? .leading : parts.first == "end" ? .trailing : .center
        let vertical: VerticalAlignment = parts.last == "start" ? .top : parts.last == "end" ? .bottom : .center
        return Alignment(horizontal: horizontal, vertical: vertical)
    }

    @ViewBuilder private var boxBody: some View {
        if let item = nodeParam("share") {
            // A ShareLink: the system's share sheet, from its label (before
            // iOS 16, the guest's tap, which asks the host to share).
            if #available(iOS 16.0, macOS 13.0, *) {
                if let preview = nodeParam("sharePreview") {
                    ShareLink(item: item, subject: nodeParam("shareSubject").map { Text($0) },
                              message: nodeParam("shareMessage").map { Text($0) }, preview: SharePreview(preview)) {
                        ForEach(0..<pnode.children.count, id: \.self) { index in
                            NodeView(pnode: pnode.children[index], send: send)
                        }
                    }
                    .modifier(HostButtonStyle(name: nodeParam("shareStyle")))
                } else {
                    ShareLink(item: item, subject: nodeParam("shareSubject").map { Text($0) },
                              message: nodeParam("shareMessage").map { Text($0) }) {
                        ForEach(0..<pnode.children.count, id: \.self) { index in
                            NodeView(pnode: pnode.children[index], send: send)
                        }
                    }
                    .modifier(HostButtonStyle(name: nodeParam("shareStyle")))
                }
            } else {
                Button {
                    if let tap = node.tap { send(tap, "") }
                } label: {
                    ForEach(0..<pnode.children.count, id: \.self) { index in
                        NodeView(pnode: pnode.children[index], send: send)
                    }
                }
                .modifier(HostButtonStyle(name: nodeParam("shareStyle")))
            }
        } else if nodeParam("button") != nil {
            NativeButtonBody(pnode: pnode, send: send)
        } else if pnode.children.isEmpty {
            Color.clear.frame(width: 0, height: 0)
        } else if pnode.children.contains(where: { layer(of: $0) != nil }) {
            // `.background(view)` / `.overlay(view)` layers around the content,
            // sized to this box the way SwiftUI's own modifiers size them.
            let content = pnode.children.filter { layer(of: $0) == nil }
            // `.glassEffect` on this view: the glass is the view's own (its
            // content takes the glass's look, as SwiftUI's does), not a
            // layer drawn behind it.
            let glassLayer = pnode.children.first { layer(of: $0) == "background" && Self.glass(of: $0) != nil }
            let backgrounds = pnode.children.filter { layer(of: $0) == "background" && $0 !== glassLayer }
            let overlays = pnode.children.filter { layer(of: $0) == "overlay" }
            Box(alignment: alignment) {
                ForEach(keyedNodes(content)) { child in NodeView(pnode: child.node, send: send) }
            }
            .modifier(OverMaterial(material: overMaterial(backgrounds)))
            .background(alignment: layerAlignment(backgrounds.first)) {
                ZStack {
                    ForEach(keyedNodes(backgrounds)) { child in
                        // A material is sent twice, as the box's fill and as
                        // the layer that draws it. Only that layer inherits
                        // the fill's edges. Other views carry their own.
                        let isFill = node.gradient != nil && child.node.flat.gradient == node.gradient
                        NodeView(pnode: child.node, send: send)
                            .ignoresSafeArea(edges: isFill ? node.backgroundEdges : [])
                    }
                }
            }
            .modifier(GlassEffectModifier(fill: glassLayer.flatMap(Self.glass), shape: glassLayer.map {
                NodeShape(kind: $0.flat.shape, radius: CGFloat($0.flat.radius ?? 0))
            }))
            .overlay(alignment: layerAlignment(overlays.first)) {
                ZStack { ForEach(keyedNodes(overlays)) { child in NodeView(pnode: child.node, send: send) } }
            }
            .modifier(MaskLayers(masks: pnode.children.filter { layer(of: $0) == "mask" },
                                 alignment: layerAlignment(pnode.children.first { layer(of: $0) == "mask" }),
                                 send: send))
        } else if let axes = nodeParam("fits") {
            // `ViewThatFits`: SwiftUI's own over the candidates. Before iOS
            // 16 the last of them, the one meant for when nothing fits.
            if #available(iOS 16, macOS 13, *) {
                ViewThatFits(in: (axes.contains("h") ? Axis.Set.horizontal : []).union(axes.contains("v") ? .vertical : [])) {
                    ForEach(keyedNodes(pnode.children)) { child in NodeView(pnode: child.node, send: send) }
                }
            } else if let last = pnode.children.last {
                NodeView(pnode: last, send: send)
            }
        } else if let geo = nodeParam("geo") {
            // A GeometryReader wrapper: report the size SwiftUI offers it
            // ("<w>x<h>" on the `.geo` id) so the guest rebuilds the reader's
            // content against its CONTAINER, not the canvas. The wrapper IS a
            // SwiftUI GeometryReader — greedy, sized by its parent — and the
            // content is pinned to that size. Measuring a content-fitting
            // ZStack instead echoed the content's own size back: the first
            // frame is built for the reactor's default canvas (900x680 until
            // the host's resize lands), so the report said 900 wide, the
            // guest rebuilt at 900, and the layout stayed off-screen on a
            // phone. A same-size re-report rebuilds an identical tree (empty
            // patch) and settles.
            GeometryReader { proxy in
                ZStack(alignment: alignment) { childViews }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: alignment)
                    .onAppear { reportGeometry(geo, proxy) }
                    .onChange(of: proxy.size) { _ in reportGeometry(geo, proxy) }
                    // Its place in the window too (`frame(in: .global)`),
                    // outside a scroll only: inside one it moves with every
                    // frame of a scroll, and the reader would be built again
                    // for each.
                    .onChange(of: inScroll ? .zero : proxy.frame(in: .global).origin) { _ in reportGeometry(geo, proxy) }
            }
        } else {
            Box(alignment: alignment) { childViews }
        }
    }

    /// The material of this box's own `.background(.regularMaterial)`: the
    /// one sent as its fill too. A view with a material in it, behind the
    /// content (`.background { Rectangle().fill(.regularMaterial) }`), isn't.
    private func overMaterial(_ backgrounds: [PatchedNode]) -> Material? {
        guard let json = node.gradient, backgrounds.contains(where: { $0.flat.gradient == json }),
              let fill = MaterialFill(json: json), fill.glass == nil else { return nil }
        return fill.swiftMaterialFill
    }

    /// A background layer that is Liquid Glass (`.glassEffect`), as its fill.
    static func glass(of layer: PatchedNode) -> MaterialFill? {
        guard let json = layer.flat.gradient, let fill = MaterialFill(json: json), fill.glass != nil else { return nil }
        return fill
    }

    private func reportGeometry(_ id: String, _ proxy: GeometryProxy) {
        let w = Int(proxy.size.width.rounded())
        let h = Int(proxy.size.height.rounded())
        guard w > 0, h > 0 else { return }
        if inScroll {
            send(id, "\(w)x\(h)")
        } else {
            let origin = proxy.frame(in: .global).origin
            send(id, "\(w)x\(h)@\(Int(origin.x.rounded())),\(Int(origin.y.rounded()))")
        }
    }

    private var textBody: some View {
        // `Image(systemName:)`: the glyph node names its symbol; draw the
        // real SF Symbol at the glyph's font, falling back to the glyph
        // only when the symbol doesn't exist on this OS.
        // A colour the app did not set ("autoColor") is the container's:
        // a list header's, a button style's, the label's in a list row.
        let ownColor = nodeParam("autoColor") == "1" ? nil : node.color
        if let symbol = nodeParam("symbol"), symbolExists(symbol) {
            let color = ownColor.map { nodeParam("colorName").flatMap(hostSystemColor) ?? swiftColor($0) }
            // An `Image(systemName:)` is an image, as in SwiftUI (a list
            // row's separator starts at its text, not at the symbol); a
            // `Text(Image(…))` on its own is text.
            if nodeParam("symbolImage") == "1" {
                // `.imageScale` in the app: the symbol's size beside its
                // font. Without one the container's: a List draws a Label's
                // symbol large.
                let image = Image(systemName: symbol).symbolRenderingMode(symbolMode).font(textFont)
                    .modifier(HostImageScale(name: nodeParam("imageScale")))
                if let color { return AnyView(image.foregroundColor(color)) }
                return AnyView(image)
            }
            var image = Text(Image(systemName: symbol)).font(textFont)
            if let color { image = image.foregroundColor(color) }
            return AnyView(image)
        }
        // A font the app did not choose ("autoFont") is the container's: a
        // Form's or a list's section header, a button's control size.
        var text = Self.styledText(node.v ?? "", runs: nodeParam("runs"), links: nodeParam("runLinks"), lines: nodeParam("runLines"),
                                   symbols: nodeParam("runSymbols"), styles: nodeParam("runStyles"))
        if nodeParam("autoFont") != "1" { text = text.font(textFont) }
        if nodeParam("boldTrait") != nil { text = text.bold() }
        if nodeParam("tnum") == "1" { text = text.monospacedDigit() }
        if let color = ownColor {
            text = text.foregroundColor(nodeParam("colorName").flatMap(hostSystemColor) ?? swiftColor(color))
        }
        // Only apply an EXPLICIT limit: `.lineLimit(nil)` would override the
        // environment default a native container sets (a List's sidebar rows
        // truncate at one line; unlimited text there wraps mid-word).
        // `.tracking` / `.kerning`: points between characters.
        if let tracking = nodeParam("tracking").flatMap(Double.init) {
            if #available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *) {
                text = text.tracking(CGFloat(tracking))
            } else {
                text = text.kerning(CGFloat(tracking))
            }
        }
        var truncated = AnyView(text)
        switch nodeParam("truncation") {
        case "head": truncated = AnyView(text.truncationMode(.head))
        case "middle": truncated = AnyView(text.truncationMode(.middle))
        case "tail": truncated = AnyView(text.truncationMode(.tail))
        default: break
        }
        if let spacing = nodeParam("lineSpacing").flatMap(Double.init) { truncated = AnyView(truncated.lineSpacing(CGFloat(spacing))) }
        // `.multilineTextAlignment`: the paragraph's lines.
        switch nodeParam("textAlign") {
        case "leading": truncated = AnyView(truncated.multilineTextAlignment(.leading))
        case "center": truncated = AnyView(truncated.multilineTextAlignment(.center))
        case "trailing": truncated = AnyView(truncated.multilineTextAlignment(.trailing))
        default: break
        }
        if let lines = node.lines {
            truncated = AnyView(truncated.lineLimit(Int(lines)))
        }
        if let scale = nodeParam("minScale").flatMap(Double.init) {
            truncated = AnyView(truncated.minimumScaleFactor(CGFloat(scale)))
        }
        // `.textCase` in scope in the app: "none" keeps a container from
        // casing it (a list's section header); the guest cased the string
        // itself for the others.
        switch nodeParam("textCase") {
        case "none": return AnyView(truncated.textCase(nil))
        case "upper": return AnyView(truncated.textCase(.uppercase))
        case "lower": return AnyView(truncated.textCase(.lowercase))
        default: return truncated
        }
    }

    /// A concatenated or markdown Text's styled runs ("length:flags[:r,g,b,a]"
    /// joined by ";", lengths in characters; flags b/i/m/u/s, "w<weight>"
    /// and "z<size>")
    /// as SwiftUI's Text concatenation.
    static func styledText(_ string: String, runs: String?, links: String? = nil, lines: String? = nil, symbols: String? = nil, styles: String? = nil) -> Text {
        guard let runs, !runs.isEmpty else { return Text(verbatim: string) }
        var linkURLs = (links ?? "").split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)[...]
        // Each run's underline and strikethrough colours (`runLines`).
        let lineColors = (lines ?? "").split(separator: ";", omittingEmptySubsequences: false).map { run -> (Color?, Color?) in
            let sides = run.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            func color(_ spec: String?) -> Color? {
                guard let spec, !spec.isEmpty else { return nil }
                if let named = hostSystemColor(spec) { return named }
                let c = spec.split(separator: ",").compactMap { Double($0) }
                return c.count == 4 ? Color(red: c[0], green: c[1], blue: c[2], opacity: c[3]) : nil
            }
            return (color(sides.first), color(sides.count > 1 ? sides[1] : nil))
        }
        // The runs that are SF Symbols (`runSymbols`), drawn as the
        // system's symbol where it has it, as `Text(Image(systemName:))` is.
        let symbolNames = (symbols ?? "").split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        // The runs whose size is a text style's (`runStyles`).
        let textStyles = (styles ?? "").split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        var runIndex = 0
        var result = Text(verbatim: "")
        var index = string.startIndex
        for run in runs.split(separator: ";") {
            let parts = run.split(separator: ":", omittingEmptySubsequences: false)
            guard let length = parts.first.flatMap({ Int($0) }) else { continue }
            let end = string.index(index, offsetBy: length, limitedBy: string.endIndex) ?? string.endIndex
            let flags = parts.count > 1 ? String(parts[1]) : ""
            var piece: Text
            // A link: the system's (the tint's colour, unless the run has a
            // colour of its own, as an attributed string's link with a
            // foreground colour has in SwiftUI; a tap opens it).
            // Markdown's emphasis (S, E) is the system's markdown's, through
            // its presentation intents, as SwiftUI draws a literal's.
            let isLink = flags.contains("l")
            let strong = flags.contains("S"), emphasized = flags.contains("E")
            let linkURL = isLink ? linkURLs.popFirst().flatMap({ URL(string: $0) }) : nil
            let rgba = parts.count > 2 ? parts[2].split(separator: ",").compactMap { Double($0) } : []
            // The system colour by name where the run names one (the
            // platform's `.primary`), else its RGBA.
            let named = parts.count > 3 ? hostSystemColor(String(parts[3])) : nil
            let ownColor = named ?? (rgba.count == 4 ? Color(red: rgba[0], green: rgba[1], blue: rgba[2], opacity: rgba[3]) : nil)
            if linkURL != nil || strong || emphasized {
                var attributed = AttributedString(String(string[index..<end]))
                if let linkURL {
                    attributed.link = linkURL
                    if let ownColor { attributed.foregroundColor = ownColor }
                }
                var intent: InlinePresentationIntent = []
                if strong { intent.insert(.stronglyEmphasized) }
                if emphasized { intent.insert(.emphasized) }
                if !intent.isEmpty { attributed.inlinePresentationIntent = intent }
                piece = Text(attributed)
            } else if runIndex < symbolNames.count, !symbolNames[runIndex].isEmpty, symbolExists(symbolNames[runIndex]) {
                piece = Text(Image(systemName: symbolNames[runIndex]))
            } else {
                piece = Text(verbatim: String(string[index..<end]))
            }
            if runIndex < textStyles.count, let style = hostTextStyle(textStyles[runIndex]) {
                piece = piece.font(.system(style))
            } else if let range = flags.range(of: "z"), let size = Double(flags[range.upperBound...].prefix { $0.isNumber || $0 == "." }) {
                piece = piece.font(.system(size: size))
            }
            if let range = flags.range(of: "w"), let weight = Int32(flags[range.upperBound...].prefix { $0.isNumber }) {
                piece = piece.fontWeight(flatFontWeight(weight))
            } else if flags.contains("b"), !strong {
                piece = piece.bold()
            }
            if flags.contains("i"), !emphasized { piece = piece.italic() }
            if flags.contains("m") {
                if #available(iOS 16.4, macOS 13.3, tvOS 16.4, watchOS 9.4, *) {
                    piece = piece.monospaced()
                } else {
                    piece = piece.font(.system(.body, design: .monospaced))
                }
            }
            let (underlineColor, strikethroughColor) = runIndex < lineColors.count ? lineColors[runIndex] : (nil, nil)
            runIndex += 1
            if flags.contains("u") { piece = piece.underline(true, color: underlineColor) }
            if flags.contains("s") { piece = piece.strikethrough(true, color: strikethroughColor) }
            if flags.contains("t") { piece = piece.monospacedDigit() }
            if let ownColor, !isLink { piece = piece.foregroundColor(ownColor) }
            result = result + piece
            index = end
        }
        if index < string.endIndex { result = result + Text(verbatim: String(string[index...])) }
        return result
    }

    /// `.symbolRenderingMode` in the app; nil, the symbol's own.
    private var symbolMode: SymbolRenderingMode? {
        switch nodeParam("symbolMode") {
        case "monochrome": .monochrome
        case "multicolor": .multicolor
        case "hierarchical": .hierarchical
        case "palette": .palette
        default: nil
        }
    }

    /// The text's font: its text style where it has one (the platform's
    /// leading and Dynamic Type), else its size; with its weight and design.
    /// A named typeface (`Font.custom`, param "family") is the system's
    /// by that name, the app's bundled fonts among them.
    private var textFont: Font {
        // `Text.bold()`: the font at its weight before, the bold trait
        // applied to the text (textBody), as the app's is.
        let weight = flatFontWeight(nodeParam("boldTrait").flatMap(Int32.init) ?? node.weight ?? 400)
        if let family = nodeParam("family") {
            return Font.custom(family, fixedSize: node.size.map { CGFloat($0) } ?? 15).weight(weight)
        }
        let design: Font.Design
        switch nodeParam("design") {
        case _ where nodeParam("mono") == "1": design = .monospaced
        case "serif": design = .serif
        case "rounded": design = .rounded
        default: design = .default
        }
        if let style = nodeParam("textStyle").flatMap(hostTextStyle) {
            if #available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *) {
                return .system(style, design: design, weight: weight)
            }
            return .system(style, design: design).weight(weight)
        }
        return .system(size: node.size.map { CGFloat($0) } ?? 15, weight: weight, design: design)
    }

    @ViewBuilder private var stackBody: some View {
        let spacing = node.spacing.map { CGFloat($0) }
        if nodeParam("bottomBar") != nil {
            BottomBarBody(pnode: pnode, send: send)
        } else if let edge = nodeParam("inset"), pnode.children.count == 2 {
            // `.safeAreaInset` / `.safeAreaBar`: the system's, so the
            // content runs beneath the bar to the screen's edge with the
            // bar's height (and the keyboard's, under a composer) as its
            // inset, as the app's own does — not stacked above it.
            let top = edge == "top"
            NodeView(pnode: pnode.children[top ? 1 : 0], send: send)
                .modifier(SafeAreaSlot(
                    edge: top ? .top : .bottom,
                    spacing: nodeParam("insetSpacing").flatMap(Double.init).map { CGFloat($0) },
                    bar: nodeParam("insetBar") == "1",
                    inset: NodeView(pnode: pnode.children[top ? 0 : 1], send: send)))
        } else if nodeParam("grid") != nil, pnode.children.contains(where: { Self.isGridRow($0) }) {
            // A `Grid`: the system's, so its columns line up across rows
            // (each sized by its widest cell); a row that is no GridRow (a
            // Divider) spans the grid. The rows' spacing is the columns'.
            let columnSpacing = pnode.children.first(where: { Self.isGridRow($0) })?.flat.spacing.map { CGFloat($0) }
            Grid(alignment: alignment, horizontalSpacing: columnSpacing ?? 8, verticalSpacing: spacing ?? 8) {
                ForEach(keyedNodes(pnode.children)) { row in
                    if Self.isGridRow(row.node) {
                        GridRow {
                            ForEach(keyedNodes(row.node.children)) { cell in
                                NodeView(pnode: cell.node, send: send)
                            }
                        }
                    } else {
                        NodeView(pnode: row.node, send: send)
                    }
                }
            }
        } else if nodeParam("label") == "1", pnode.children.count == 2 {
            // A Label: the system's, from its icon and title.
            Label {
                NodeView(pnode: pnode.children[1], send: send)
            } icon: {
                NodeView(pnode: pnode.children[0], send: send)
            }
        } else {
            plainStackBody(spacing: spacing)
        }
    }

    private static func isGridRow(_ node: PatchedNode) -> Bool {
        node.flat.params.contains { $0.key == "gridRow" && $0.value == "1" }
    }

    /// A stack with no spacing of its own gets the system's (nil: adaptive,
    /// by what is either side), as the app's stack does in SwiftUI.
    @ViewBuilder private func plainStackBody(spacing: CGFloat?) -> some View {
        switch node.axis {
        case .horizontal:
            HStack(alignment: rowAlignment, spacing: spacing) { childViews }
        case .depth:
            if nodeParam("form") == "form" {
                FormBody(pnode: pnode, send: send)
            } else {
                ZStack(alignment: alignment) { childViews }
            }
        default:
            VStack(alignment: horizontalAlignment, spacing: spacing) { childViews }
        }
    }

    @ViewBuilder private var imageBody: some View {
        let source = node.src ?? ""
        let pixelated = nodeParam("interp") == "none"
        let scaling = PictureScaling(
            resizable: node.resizable == true, fit: node.fit == true, stretch: nodeParam("stretch") == "1",
            perPoint: nodeParam("perPoint").flatMap(Double.init).map { CGFloat($0) } ?? 1)
        if source.hasPrefix("isomer-image://") {
            // A picture the app decoded (ImageIO, Image(data:)): its bytes
            // came with the node that first showed it; kept by source.
            if let image = HostImages.shared.image(for: source, base64: nodeParam("imageData")) {
                #if canImport(UIKit)
                scaling.apply(Image(uiImage: scaling.scaled(image)), pixelated: pixelated)
                #else
                scaling.apply(Image(nsImage: scaling.scaled(image)), pixelated: pixelated)
                #endif
            } else {
                Color(white: 0.5, opacity: 0.08)
            }
        } else if node.remote == true, let url = URL(string: source) {
            RemoteImageView(url: url, scaling: scaling, pixelated: pixelated)
        } else if let tint = nodeParam("template").flatMap(colorFromHex) {
            // `.renderingMode(.template)`: the picture's shape in the colour.
            scaling.apply(Image(source).renderingMode(.template), pixelated: pixelated)
                .foregroundStyle(tint)
        } else {
            scaling.apply(Image(source), pixelated: pixelated)
        }
    }

    /// The field, disabled where the guest's is: its text shows, and it
    /// takes no focus or typing.
    private var textFieldBody: some View {
        editableFieldBody.disabled(nodeParam("disabled") == "1")
    }

    private var editableFieldBody: some View {
        let size = node.size.map { CGFloat($0) } ?? 15
        let design: Font.Design = nodeParam("mono") == "1" ? .monospaced : .default
        // The field's text style where it has one (the platform's metrics,
        // as the app's own field has), else its size.
        let fieldFont: Font = nodeParam("textStyle").flatMap(hostTextStyle).map { .system($0, design: design) }
            ?? .system(size: size, design: design)
        let selectionID = nodeParam("selId"), selectionRequest = nodeParam("sel"), guestText = node.v ?? ""
        if nodeParam("editor") == "1" {
            // `TextEditor`: a container-filling text view.
            var editor = AnyView(EchoedText(value: guestText, send: sendEdit) { text in
                if #available(iOS 18.0, macOS 15.0, *), let selectionID {
                    SelectionTextField(
                        placeholder: "", text: text, vertical: true, minLines: 1, maxLines: nil,
                        request: selectionRequest, guestText: guestText, report: { send(selectionID, $0) },
                        editor: true)
                } else {
                    TextEditor(text: text)
                }
            }.font(fieldFont))
            #if os(iOS)
            if let keyboard = nodeParam("keyboard") { editor = AnyView(editor.keyboardType(hostKeyboardType(keyboard))) }
            if let autocap = nodeParam("autocap") { editor = AnyView(editor.textInputAutocapitalization(hostAutocapitalization(autocap))) }
            #endif
            if nodeParam("autocorrect") == "0" { editor = AnyView(editor.autocorrectionDisabled(true)) }
            return editor
        }
        let placeholder = node.placeholder ?? ""
        // `TextField(_:text:axis: .vertical)` grows with its text between its
        // line bounds (`.lineLimit(1...10)`), as a composer does.
        let vertical = nodeParam("axis") == "v"
        let minLines = nodeParam("minLines").flatMap(Int.init) ?? 1
        let maxLines = nodeParam("maxLines").flatMap(Int.init)
        // `TextField(_:text:selection:)` in the guest: the selection goes back
        // and forth too (SelectionTextField), where SwiftUI has it.
        let field = EchoedText(value: guestText, send: sendEdit) { text in
            if nodeParam("secure") == "1" {
                SecureField(placeholder, text: text)
            } else if #available(iOS 18.0, macOS 15.0, *), let selectionID {
                SelectionTextField(
                    placeholder: placeholder, text: text, vertical: vertical, minLines: minLines, maxLines: maxLines,
                    request: selectionRequest, guestText: guestText, report: { send(selectionID, $0) })
            } else if #available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *), vertical {
                if let maxLines {
                    TextField(placeholder, text: text, axis: .vertical).lineLimit(minLines...max(minLines, maxLines))
                } else {
                    TextField(placeholder, text: text, axis: .vertical).lineLimit(minLines...)
                }
            } else {
                TextField(placeholder, text: text)
            }
        }
            .font(fieldFont)
            .onSubmit {
                if let submit = nodeParam("submit") { send(submit, "") }
            }
        var styled: AnyView
        // SwiftUI's default (`.automatic`) text field on iOS draws no border —
        // apps compose their own capsule/background around it, as the
        // Snapchat mock does — so only an explicit `.roundedBorder` gets one.
        if nodeParam("fieldStyle") == "roundedBorder" {
            styled = AnyView(field.textFieldStyle(.roundedBorder))
        } else {
            styled = AnyView(field.textFieldStyle(.plain))
        }
        #if os(iOS)
        if let keyboard = nodeParam("keyboard") { styled = AnyView(styled.keyboardType(hostKeyboardType(keyboard))) }
        if let autocap = nodeParam("autocap") { styled = AnyView(styled.textInputAutocapitalization(hostAutocapitalization(autocap))) }
        #endif
        if nodeParam("autocorrect") == "0" { styled = AnyView(styled.autocorrectionDisabled(true)) }
        if let focusID = nodeParam("focusId") {
            // The guest's `.focused` state drives the real focus, and the
            // real focus (keyboard shown/dismissed) is reported back.
            let wanted = nodeParam("focus") == "1"
            styled = AnyView(styled
                .focused($fieldFocused)
                .onAppear { if wanted { DispatchQueue.main.async { fieldFocused = true } } }
                .onChange(of: nodeParam("focus")) { value in
                    let want = value == "1"
                    if want != fieldFocused { fieldFocused = want }
                }
                .onChange(of: fieldFocused) { focused in
                    if focused != (nodeParam("focus") == "1") { send(focusID, focused ? "1" : "0") }
                })
        }
        return styled
    }

    @ViewBuilder
    private var sliderBody: some View {
        let value = Binding(
            get: { node.num ?? 0 },
            set: { value in
                if let edit = node.edit { send(edit, String(value)) }
            })
        // Only to a guest that asks: another reads "begin" as a value.
        let editing = { (editing: Bool) in
            if nodeParam("editing") == "1" { sendEdit(editing ? "begin" : "end") }
        }
        Group {
            if let steps = nodeParam("steps").flatMap(Double.init), steps >= 1 {
                Slider(value: value, in: 0 ... 1, step: 1 / steps, onEditingChanged: editing)
            } else {
                Slider(value: value, onEditingChanged: editing)
            }
        }
        .disabled(nodeParam("disabled") == "1")
    }

    /// A field's edit, to the guest.
    private func sendEdit(_ value: String) {
        if let edit = node.edit { send(edit, value) }
    }

    private func nodeParam(_ key: String) -> String? {
        for kv in node.params where kv.key == key { return kv.value }
        return nil
    }

    @ViewBuilder private var childViews: some View {
        children(inheritAxis: nil)
    }

    @ViewBuilder private func children(inheritAxis: Axis?) -> some View {
        ForEach(keyedNodes(pnode.children)) { child in
            NodeView(pnode: child.node, send: send)
        }
    }

    private var alignment: Alignment {
        Alignment(horizontal: horizontalAlignment, vertical: verticalAlignment)
    }

    private var horizontalAlignment: HorizontalAlignment {
        switch node.alignH {
        case .start: return .leading
        case .end: return .trailing
        default: return .center
        }
    }

    private var rowAlignment: VerticalAlignment {
        switch nodeParam("alignBaseline") {
        case "first": return .firstTextBaseline
        case "last": return .lastTextBaseline
        default: return verticalAlignment
        }
    }

    private var verticalAlignment: VerticalAlignment {
        switch node.alignV {
        case .start: return .top
        case .end: return .bottom
        default: return .center
        }
    }
}

/// The box round a view that a modifier is here: a ZStack of it that offers
/// it what the box is offered, as SwiftUI's own modifiers do. A ZStack
/// measures its view and then offers it the size it took. With a divider's
/// third of a point in a row on the iPhone, a view takes a hair more than its
/// offer, a text then rounds that up to a pixel, and every ZStack round a page
/// made what is in it one pixel wider.
private struct Box<Content: View>: View {
    let alignment: Alignment
    @ViewBuilder let content: Content

    var body: some View {
        if #available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *) {
            BoxLayout(stack: ZStackLayout(alignment: alignment)) { content }
        } else {
            ZStack(alignment: alignment) { content }
        }
    }
}

@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *)
private struct BoxLayout<Stack: Layout>: Layout {
    let stack: Stack

    func makeCache(subviews: Subviews) -> Stack.Cache { stack.makeCache(subviews: subviews) }

    func updateCache(_ cache: inout Stack.Cache, subviews: Subviews) { stack.updateCache(&cache, subviews: subviews) }

    func spacing(subviews: Subviews, cache: inout Stack.Cache) -> ViewSpacing { stack.spacing(subviews: subviews, cache: &cache) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Stack.Cache) -> CGSize {
        stack.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Stack.Cache) {
        if subviews.count == 1 {
            subviews[0].place(at: bounds.origin, proposal: proposal)
        } else {
            stack.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &cache)
        }
    }

    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Stack.Cache
    ) -> CGFloat? {
        stack.explicitAlignment(of: guide, in: bounds, proposal: proposal, subviews: subviews, cache: &cache)
    }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Stack.Cache
    ) -> CGFloat? {
        stack.explicitAlignment(of: guide, in: bounds, proposal: proposal, subviews: subviews, cache: &cache)
    }
}

/// As large as it is offered, round a view that is greedy for what is in it:
/// `.frame(maxWidth: .infinity)`, but with the view offered what this is. The
/// system's frame offers its view the size it took itself, as a ZStack does
/// (see `Box`), and the app has no frame here.
private struct Filling: ViewModifier {
    let width: Bool
    let height: Bool
    let alignment: Alignment

    func body(content: Content) -> some View {
        if #available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *) {
            FillingLayout(width: width, height: height, alignment: alignment) { content }
        } else {
            content.frame(maxWidth: width ? .infinity : nil, maxHeight: height ? .infinity : nil, alignment: alignment)
        }
    }
}

@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *)
private struct FillingLayout: Layout {
    let width: Bool
    let height: Bool
    let alignment: Alignment

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        var size = CGSize.zero
        for view in subviews {
            let own = view.sizeThatFits(proposal)
            size = CGSize(width: max(size.width, own.width), height: max(size.height, own.height))
        }
        if width, let offered = proposal.width { size.width = max(size.width, offered) }
        if height, let offered = proposal.height { size.height = max(size.height, offered) }
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let x: CGFloat = alignment.horizontal == .leading ? 0 : alignment.horizontal == .trailing ? bounds.width : bounds.width / 2
        let y: CGFloat = alignment.vertical == .top ? 0 : alignment.vertical == .bottom ? bounds.height : bounds.height / 2
        for view in subviews {
            let size = view.dimensions(in: proposal)
            // The difference first: nothing at all where the view is as large
            // as this. A last digit lost moves a text that is centred between
            // two pixels to the other one.
            view.place(at: CGPoint(x: bounds.minX + (x - size[alignment.horizontal]), y: bounds.minY + (y - size[alignment.vertical])), proposal: proposal)
        }
    }
}

/// The core's LazyVGrid as the system's: its columns ("gridColumns",
/// Grid.swift's `gridItemSpec`), spacing and alignment, and its cells, the
/// core's lines' cells in order.
struct NativeLazyVGrid: View {
    let pnode: PatchedNode
    let send: (String, String) -> Void

    private func param(_ key: String) -> String? { pnode.flat.params.first { $0.key == key }?.value }

    private var columns: [GridItem] {
        (param("gridColumns") ?? "").split(separator: ";").compactMap { spec in
            let parts = spec.split(separator: ",").map(String.init)
            guard parts.count == 4 else { return nil }
            func n(_ text: String) -> CGFloat { text == "inf" ? .infinity : CGFloat(Double(text) ?? 0) }
            let spacing = parts[3] == "-" ? nil : CGFloat(Double(parts[3]) ?? 0)
            switch parts[0] {
            case "f": return GridItem(.fixed(n(parts[1])), spacing: spacing)
            case "a": return GridItem(.adaptive(minimum: n(parts[1]), maximum: n(parts[2])), spacing: spacing)
            default: return GridItem(.flexible(minimum: n(parts[1]), maximum: n(parts[2])), spacing: spacing)
            }
        }
    }

    var body: some View {
        let cells = pnode.children.flatMap(\.children).compactMap { $0.children.first }
        let alignment: HorizontalAlignment = param("gridAlign") == "leading" ? .leading : param("gridAlign") == "trailing" ? .trailing : .center
        LazyVGrid(columns: columns, alignment: alignment, spacing: param("gridSpacing").flatMap(Double.init).map { CGFloat($0) }) {
            ForEach(keyedNodes(cells)) { cell in NodeView(pnode: cell.node, send: send) }
        }
    }
}

/// The core's ContentUnavailableView as the system's: the label's symbol
/// and title, the description's text, and the actions as the app made
/// them (the parts marked "part").
struct NativeUnavailable: View {
    let pnode: PatchedNode
    let send: (String, String) -> Void

    private static func part(_ name: String, in node: PatchedNode) -> PatchedNode? {
        if node.flat.params.contains(where: { $0.key == "part" && $0.value == name }) { return node }
        for child in node.children {
            if let found = part(name, in: child) { return found }
        }
        return nil
    }

    /// The first node under `node` (itself included) that `match` takes.
    private static func first(in node: PatchedNode, where match: (PatchedNode) -> Bool) -> PatchedNode? {
        if match(node) { return node }
        for child in node.children {
            if let found = first(in: child, where: match) { return found }
        }
        return nil
    }

    @ViewBuilder private func unavailableLabel(title: String, symbol: String?) -> some View {
        if let symbol {
            Label(title, systemImage: symbol)
        } else {
            Text(verbatim: title)
        }
    }

    var body: some View {
        let label = Self.part("label", in: pnode)
        let symbol = label.flatMap { Self.first(in: $0) { $0.flat.params.contains { $0.key == "symbol" } } }?
            .flat.params.first { $0.key == "symbol" }?.value
        let title = label.flatMap { Self.first(in: $0) { $0.flat.kind == .text && !$0.flat.params.contains { $0.key == "symbol" } } }?.flat.v ?? ""
        let description = Self.part("description", in: pnode).flatMap { Self.first(in: $0) { $0.flat.kind == .text } }?.flat.v
        let actions = Self.part("actions", in: pnode)
        if #available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *) {
            // With actions only where the app gave some: the system lays an
            // actions area out (it sat the rest 9 pt lower) even for none.
            // None is an empty container: a box, or the empty stack an
            // `EmptyView` builds (a multi-view of no views).
            if let actions, !actions.children.isEmpty || (actions.flat.kind != .box && actions.flat.kind != .stack) {
                ContentUnavailableView {
                    unavailableLabel(title: title, symbol: symbol)
                } description: {
                    if let description { Text(verbatim: description) }
                } actions: {
                    NodeView(pnode: actions, send: send)
                }
            } else {
                ContentUnavailableView {
                    unavailableLabel(title: title, symbol: symbol)
                } description: {
                    if let description { Text(verbatim: description) }
                }
            }
        } else {
            // Before the system had one: the core's composite (its padding
            // too, which Decorations leaves to this).
            ForEach(keyedNodes(pnode.children)) { child in NodeView(pnode: child.node, send: send) }
                .padding(.horizontal, 16)
        }
    }
}

/// The core's DisclosureGroup, as the system's: its label and content the
/// core's nodes, its expansion the guest's (a change taps the header, as the
/// core's own chevron does).
struct NativeDisclosure: View {
    let pnode: PatchedNode
    let send: (String, String) -> Void

    private static func part(_ name: String, in node: PatchedNode) -> PatchedNode? {
        if node.flat.params.contains(where: { $0.key == "part" && $0.value == name }) { return node }
        for child in node.children {
            // Not into a group or a box inside this one: its parts are its own.
            if child.flat.params.contains(where: { $0.key == "native" && ($0.value == "disclosure" || $0.value == "groupbox") }) { continue }
            if let found = part(name, in: child) { return found }
        }
        return nil
    }

    var body: some View {
        let expanded = pnode.flat.params.contains { $0.key == "expanded" && $0.value == "1" }
        let tap = Self.part("header", in: pnode)?.flat.tap
        let label = Self.part("label", in: pnode)
        // The content's rows: the children of the stack the core indents.
        let rows = Self.part("content", in: pnode)?.children.first?.children ?? []
        DisclosureGroup(isExpanded: Binding(
            get: { expanded },
            set: { wanted in
                if wanted != expanded, let tap { send(tap, "") }
            })) {
            ForEach(keyedNodes(rows)) { row in NodeView(pnode: row.node, send: send) }
        } label: {
            if let label { NodeView(pnode: label, send: send) }
        }
    }
}

/// The core's GroupBox, as the system's: its label and content the core's
/// nodes.
struct NativeGroupBox: View {
    let pnode: PatchedNode
    let send: (String, String) -> Void

    private static func part(_ name: String, in node: PatchedNode) -> PatchedNode? {
        if node.flat.params.contains(where: { $0.key == "part" && $0.value == name }) { return node }
        // Not into the other part: what is inside it may have parts too.
        if node.flat.params.contains(where: { $0.key == "part" }) { return nil }
        for child in node.children {
            if let found = part(name, in: child) { return found }
        }
        return nil
    }

    var body: some View {
        let content = Self.part("content", in: pnode)
        if let label = Self.part("label", in: pnode) {
            GroupBox {
                if let content { NodeView(pnode: content, send: send) }
            } label: {
                NodeView(pnode: label, send: send)
            }
        } else {
            GroupBox {
                if let content { NodeView(pnode: content, send: send) }
            }
        }
    }
}

/// The core's ControlGroup. The labels and toggle values are on its node.
/// Each button has a tap and each menu has its own rows and event.
struct NativeControlGroup: View {
    let pnode: PatchedNode
    let send: (String, String) -> Void

    private enum Segment {
        case button(String?)
        case menu(IsoFlat_Node)
    }

    private static func segments(in node: PatchedNode) -> [Segment] {
        if node.flat.params.contains(where: { $0.key == "part" && $0.value == "segment" }) {
            return [.button(tap(in: node))]
        }
        if node.flat.kind == .hostview, node.flat.view == "menu" { return [.menu(node.flat)] }
        return node.children.flatMap { segments(in: $0) }
    }

    private static func tap(in node: PatchedNode) -> String? {
        node.flat.tap ?? node.children.lazy.compactMap { tap(in: $0) }.first
    }

    private func param(_ key: String) -> String? { pnode.flat.params.first { $0.key == key }?.value }

    var body: some View {
        let items = RowAction.parse(param("cgItems"))
        let on = (param("cgOn") ?? "").split(separator: "\n", omittingEmptySubsequences: false)
        let controls = Self.segments(in: pnode)
        ControlGroup {
            ForEach(items.indices, id: \.self) { at in
                let press: () -> Void = {
                    if at < controls.count, case .button(let tap?) = controls[at] { send(tap, "") }
                }
                if at < controls.count, case .menu(let menu) = controls[at] {
                    items[at].tinted(Menu { MenuItems(node: menu, send: send) } label: { items[at].label })
                } else if at < on.count, !on[at].isEmpty {
                    items[at].tinted(Toggle(isOn: Binding(get: { on[at] == "1" }, set: { _ in press() })) { items[at].label })
                } else {
                    items[at].button(press)
                }
            }
        }
        .disabled(param("cgOff") == "1")
    }
}

/// The core's ProgressView with a label, as the system's.
struct NativeLabelledProgress: View {
    let bar: PatchedNode
    let label: PatchedNode
    let send: (String, String) -> Void

    @ViewBuilder private var labelView: some View {
        if label.flat.kind == .text, label.children.isEmpty {
            Text(verbatim: label.flat.v ?? "")
        } else {
            NodeView(pnode: label, send: send)
        }
    }

    var body: some View {
        let style = bar.flat.params.first { $0.key == "pstyle" }?.value
        Group {
            if let value = bar.flat.num {
                ProgressView(value: value) { labelView }
            } else {
                ProgressView { labelView }
            }
        }
        .modifier(NativeProgressStyle(style: style))
        .tint(Self.tint(of: bar.flat))
    }

    /// The bar's `.tint`, if the guest gave one.
    static func tint(of node: IsoFlat_Node) -> Color? {
        func param(_ key: String) -> String? { node.params.first { $0.key == key }?.value }
        return param("tintName").flatMap(hostSystemColor) ?? param("tint").flatMap(colorFromHex)
    }
}

/// `.progressViewStyle` by the guest's choice ("pstyle").
struct NativeProgressStyle: ViewModifier {
    let style: String?

    func body(content: Content) -> some View {
        switch style {
        case "circular": content.progressViewStyle(.circular)
        case "linear": content.progressViewStyle(.linear)
        default: content
        }
    }
}

/// A symbol's `.imageScale` from the guest (absent: the container's).
struct HostImageScale: ViewModifier {
    let name: String?

    func body(content: Content) -> some View {
        switch name {
        case "small": content.imageScale(.small)
        case "medium": content.imageScale(.medium)
        case "large": content.imageScale(.large)
        default: content
        }
    }
}

/// The core's Toggle with its label, as the system's one control: in a List,
/// where the switch takes no height from its row, and to VoiceOver.
struct NativeToggle: View {
    let control: PatchedNode
    let label: PatchedNode
    let send: (String, String) -> Void

    var body: some View {
        let node = control.flat
        Toggle(isOn: Binding(
            get: { node.v == "1" },
            set: { on in
                if let edit = node.edit { send(edit, on ? "1" : "0") }
            })) {
            NodeView(pnode: label, send: send)
        }
        .tint(NativeLabelledProgress.tint(of: node))
        .disabled(node.params.contains { $0.key == "disabled" && $0.value == "1" })
    }
}

/// The core's Stepper as the system's: its title the label, its two
/// buttons' taps (− then +) the halves, a half off at its bound
/// ("stepperCan": decrement, increment, 1 or 0).
struct NativeStepper: View {
    let pnode: PatchedNode
    let send: (String, String) -> Void

    private func param(_ key: String) -> String? { pnode.flat.params.first { $0.key == key }?.value }

    var body: some View {
        let taps = Self.taps(in: pnode)
        let can = Array(param("stepperCan") ?? "11")
        let decrement: (() -> Void)? = taps.count == 2 && can.first == "1" ? { send(taps[0], "") } : nil
        let increment: (() -> Void)? = taps.count == 2 && can.last == "1" ? { send(taps[1], "") } : nil
        Stepper(onIncrement: increment, onDecrement: decrement) { Text(verbatim: param("stepperTitle") ?? "") }
    }

    /// The taps under the node, in order.
    static func taps(in node: PatchedNode) -> [String] {
        var found: [String] = []
        func walk(_ node: PatchedNode) {
            if let tap = node.flat.tap { found.append(tap) }
            for child in node.children { walk(child) }
        }
        walk(node)
        return found
    }
}

// MARK: - Shapes & gradients

/// The node's shape as one type (SwiftUI's own `AnyShape` is iOS 16).
/// An app's own shape (`Ellipse`, a `Path`, a custom `Shape`, a rotated
/// one) is its parts in the unit square, scaled to the frame: replayed
/// with the system's path calls where the tree has them exactly
/// (`pathExact`: curves and arcs as the app drew them), else its outline
/// (`path`: curves as lines).
struct NodeShape: Shape {
    let kind: IsoFlat_Shape?
    let radius: CGFloat
    var exact: String? = nil
    var outline: String? = nil
    /// For an app's own shape whose path depends on its size: the size the
    /// path was asked in. Hide the unit-square placeholder until the first
    /// reply, then scale the last fitted outline while a resize is in flight.
    var pathFor: String? = nil

    /// A laid-out size as the host reports it and the core echoes it:
    /// "<w>x<h>" in points, to a tenth ("" for an empty size).
    static func pathSizeKey(_ size: CGSize) -> String {
        guard size.width > 0, size.height > 0 else { return "" }
        return String(format: "%.1fx%.1f", Double(size.width), Double(size.height))
    }

    func path(in rect: CGRect) -> Path {
        if pathFor == "" { return Path() }
        let toRect = CGAffineTransform(a: rect.width, b: 0, c: 0, d: rect.height, tx: rect.minX, ty: rect.minY)
        if let exact, let path = Self.exactPath(exact, in: toRect) { return path }
        if let outline, let unit = Self.outlinePath(outline) { return unit.applying(toRect) }
        switch kind {
        case .circle: return Circle().path(in: rect)
        case .capsule: return Capsule().path(in: rect)
        default:
            return radius > 0
                ? RoundedRectangle(cornerRadius: radius).path(in: rect)
                : Rectangle().path(in: rect)
        }
    }

    /// The `pathExact` param (Shapes.swift's `exactSerialized`), from the
    /// unit square to where `toFrame` puts it. Each part is added there at
    /// once: a turned rounded rect added in the unit square and scaled up
    /// after it has its corners smoothed otherwise than the system's own.
    static func exactPath(_ text: String, in toFrame: CGAffineTransform) -> Path? {
        let tokens = text.split(separator: " ")
        var i = 0
        func n() -> CGFloat? {
            guard i < tokens.count, let v = Double(tokens[i]) else { return nil }
            i += 1
            return CGFloat(v)
        }
        func unitPoint() -> CGPoint? { guard let x = n(), let y = n() else { return nil }; return CGPoint(x: x, y: y) }
        func point() -> CGPoint? { unitPoint()?.applying(toFrame) }
        func rect() -> CGRect? {
            guard let x = n(), let y = n(), let w = n(), let h = n() else { return nil }
            return CGRect(x: x, y: y, width: w, height: h)
        }
        func transform() -> CGAffineTransform? {
            guard let a = n(), let b = n(), let c = n(), let d = n(), let tx = n(), let ty = n() else { return nil }
            return CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty).concatenating(toFrame)
        }
        var path = Path()
        while i < tokens.count {
            let op = tokens[i]
            i += 1
            switch op {
            case "M": guard let p = point() else { return nil }; path.move(to: p)
            case "L": guard let p = point() else { return nil }; path.addLine(to: p)
            case "Q": guard let p = point(), let c = point() else { return nil }; path.addQuadCurve(to: p, control: c)
            case "C": guard let p = point(), let c1 = point(), let c2 = point() else { return nil }; path.addCurve(to: p, control1: c1, control2: c2)
            case "Z": path.closeSubpath()
            case "R": guard let r = rect(), let t = transform() else { return nil }; path.addRect(r, transform: t)
            case "O":
                guard let r = rect(), let w = n(), let h = n(), let continuous = n(), let t = transform() else { return nil }
                path.addRoundedRect(in: r, cornerSize: CGSize(width: w, height: h), style: continuous == 1 ? .continuous : .circular, transform: t)
            case "E": guard let r = rect(), let t = transform() else { return nil }; path.addEllipse(in: r, transform: t)
            case "A":
                guard let c = unitPoint(), let radius = n(), let start = n(), let end = n(), let clockwise = n(), let t = transform() else { return nil }
                path.addArc(center: c, radius: radius, startAngle: .radians(Double(start)), endAngle: .radians(Double(end)),
                            clockwise: clockwise == 1, transform: t)
            case "N":
                guard let p1 = unitPoint(), let p2 = unitPoint(), let radius = n(), let t = transform() else { return nil }
                path.addArc(tangent1End: p1, tangent2End: p2, radius: radius, transform: t)
            default: return nil
            }
        }
        return path
    }

    /// The `path` param (Shapes.swift's `serialized`): lines and whole
    /// shapes, curves already as lines.
    static func outlinePath(_ text: String) -> Path? {
        let tokens = text.split(separator: " ")
        var i = 0
        func n() -> CGFloat? {
            guard i < tokens.count, let v = Double(tokens[i]) else { return nil }
            i += 1
            return CGFloat(v)
        }
        var path = Path()
        while i < tokens.count {
            let op = tokens[i]
            i += 1
            switch op {
            case "M": guard let x = n(), let y = n() else { return nil }; path.move(to: CGPoint(x: x, y: y))
            case "L": guard let x = n(), let y = n() else { return nil }; path.addLine(to: CGPoint(x: x, y: y))
            case "R": guard let x = n(), let y = n(), let w = n(), let h = n() else { return nil }; path.addRect(CGRect(x: x, y: y, width: w, height: h))
            case "Q":
                guard let x = n(), let y = n(), let w = n(), let h = n(), let r = n() else { return nil }
                path.addRoundedRect(in: CGRect(x: x, y: y, width: w, height: h), cornerSize: CGSize(width: r, height: r))
            case "E": guard let x = n(), let y = n(), let w = n(), let h = n() else { return nil }; path.addEllipse(in: CGRect(x: x, y: y, width: w, height: h))
            case "Z": path.closeSubpath()
            default: return nil
            }
        }
        return path
    }
}

struct AnyShapeView: View {
    let node: IsoFlat_Node
    var send: (String, String) -> Void = { _, _ in }

    private var fillName: String? {
        for kv in node.params where kv.key == "fillName" { return kv.value }
        return nil
    }

    private func param(_ key: String) -> String? {
        for kv in node.params where kv.key == key { return kv.value }
        return nil
    }

    /// The stroke's style: its width, and the cap, join, miter limit and
    /// dashes the guest gave ("strokeStyle": "cap,join,miter,phase,dash…").
    private var strokeStyle: StrokeStyle {
        var style = StrokeStyle(lineWidth: CGFloat(node.strokeWidth ?? 1))
        guard let spec = param("strokeStyle") else { return style }
        let parts = spec.split(separator: ",").map(String.init)
        guard parts.count >= 4 else { return style }
        style.lineCap = parts[0] == "round" ? .round : parts[0] == "square" ? .square : .butt
        style.lineJoin = parts[1] == "round" ? .round : parts[1] == "bevel" ? .bevel : .miter
        style.miterLimit = CGFloat(Double(parts[2]) ?? 10)
        style.dashPhase = CGFloat(Double(parts[3]) ?? 0)
        style.dash = parts.dropFirst(4).compactMap { Double($0) }.map { CGFloat($0) }
        return style
    }

    /// The shape stroked as the guest asked: its style, and only the part
    /// `.trim(from:to:)` kept ("trim": "from,to").
    @ViewBuilder private func stroked(_ shape: NodeShape, _ color: Color) -> some View {
        let range = (param("trim") ?? "").split(separator: ",").compactMap { Double($0) }
        if range.count == 2 {
            shape.trim(from: CGFloat(range[0]), to: CGFloat(range[1])).stroke(color, style: strokeStyle)
        } else {
            shape.stroke(color, style: strokeStyle)
        }
    }

    /// The stroke's colour, the system's by name when the guest gave one
    /// (`strokeName`).
    private func strokeColor(_ stroke: IsoFlat_ColorRGBA) -> Color {
        for kv in node.params where kv.key == "strokeName" { return hostSystemColor(kv.value) ?? swiftColor(stroke) }
        return swiftColor(stroke)
    }

    var body: some View {
        if param("pathSize") != nil {
            reportingPathSize(shapeBody)
        } else {
            shapeBody
        }
    }

    @ViewBuilder private var shapeBody: some View {
        let radius = CGFloat(node.radius ?? 0)
        Group {
            if let gradient = node.gradient, let material = MaterialFill(json: gradient) {
                // A material or Liquid Glass: the system's, over what lies
                // behind.
                material.view(in: shape(radius: radius))
            } else if let gradient = node.gradient, let paint = gradientPaint(gradient) {
                shape(radius: radius).fill(paint)
            } else if let fill = node.fill {
                let filled = shape(radius: radius).fill(fillName.flatMap(hostSystemColor) ?? swiftColor(fill))
                if let stroke = node.stroke {
                    filled.overlay(stroked(shape(radius: radius), strokeColor(stroke)))
                } else {
                    filled
                }
            } else if let stroke = node.stroke {
                stroked(shape(radius: radius), strokeColor(stroke))
            } else {
                shape(radius: radius).fill(Color.clear)
            }
        }
    }

    private func shape(radius: CGFloat) -> NodeShape {
        func param(_ key: String) -> String? {
            for kv in node.params where kv.key == key { return kv.value }
            return nil
        }
        return NodeShape(kind: node.shape, radius: radius, exact: param("pathExact"), outline: param("path"),
                         pathFor: param("pathSize") == nil ? nil : (param("pathFor") ?? ""))
    }

    /// An app's own shape whose path depends on its size: the size it is laid
    /// out at, reported on its ".pathsize" id (TreeEncoder), so the path
    /// comes back asked in that size.
    private func reportingPathSize<V: View>(_ content: V) -> some View {
        let id = param("pathSize")
        return content.onGeometryChange(for: String.self) { NodeShape.pathSizeKey($0.size) } action: { value in
            if let id, !value.isEmpty { send(id, value) }
        }
    }
}

/// Parses the runtime's gradient paint JSON (shared with
/// HostBridge.fillGradient): {kind, stops: [{c: [r,g,b,a], l}]} with a
/// linear one's p0/p1, a radial one's c/sr/er (an elliptical one's c/ell),
/// an angular one's c/a0/a1.
func gradientPaint(_ json: String) -> AnyShapeStyle? {
    guard let data = json.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let stops = object["stops"] as? [[String: Any]] else { return nil }
    let colors: [Gradient.Stop] = stops.compactMap { stop in
        guard let c = stop["c"] as? [Double], c.count == 4 else { return nil }
        // The system's colour by name where the stop names one ("n"), as a
        // fill's `fillName`, else its RGBA.
        return Gradient.Stop(
            color: (stop["n"] as? String).flatMap(hostSystemColor) ?? Color(red: c[0], green: c[1], blue: c[2], opacity: c[3]),
            location: CGFloat(stop["l"] as? Double ?? 0))
    }
    guard !colors.isEmpty else { return nil }
    func point(_ key: String, _ fallback: UnitPoint) -> UnitPoint {
        guard let p = object[key] as? [Double], p.count == 2 else { return fallback }
        return UnitPoint(x: p[0], y: p[1])
    }
    func number(_ key: String) -> CGFloat { CGFloat(object[key] as? Double ?? 0) }
    // A `Color.gradient` (its colour as "anyName" / "anyColor"): the
    // system's own shading of that colour, not the stops Isomer guessed.
    if #available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *) {
        let rgba = object["anyColor"] as? [Double] ?? []
        if let base = (object["anyName"] as? String).flatMap(hostSystemColor)
            ?? (rgba.count == 4 ? Color(red: rgba[0], green: rgba[1], blue: rgba[2], opacity: rgba[3]) : nil) {
            switch object["kind"] as? String {
            case "radial" where (object["ell"] as? [Double])?.count == 2:
                let fractions = object["ell"] as? [Double] ?? [0, 0.5]
                return AnyShapeStyle(.ellipticalGradient(
                    base.gradient, center: point("c", .center),
                    startRadiusFraction: fractions[0], endRadiusFraction: fractions[1]))
            case "radial":
                return AnyShapeStyle(.radialGradient(
                    base.gradient, center: point("c", .center), startRadius: number("sr"), endRadius: number("er")))
            case "angular":
                return AnyShapeStyle(.angularGradient(
                    base.gradient, center: point("c", .center),
                    startAngle: .radians(Double(number("a0"))), endAngle: .radians(Double(number("a1")))))
            default:
                return AnyShapeStyle(.linearGradient(
                    base.gradient, startPoint: point("p0", .top), endPoint: point("p1", .bottom)))
            }
        }
    }
    let gradient = Gradient(stops: colors)
    switch object["kind"] as? String {
    case "radial" where (object["ell"] as? [Double])?.count == 2:
        let fractions = object["ell"] as? [Double] ?? [0, 0.5]
        return AnyShapeStyle(EllipticalGradient(
            gradient: gradient, center: point("c", .center),
            startRadiusFraction: fractions[0], endRadiusFraction: fractions[1]))
    case "radial":
        return AnyShapeStyle(RadialGradient(
            gradient: gradient, center: point("c", .center),
            startRadius: number("sr"), endRadius: number("er")))
    case "angular":
        return AnyShapeStyle(AngularGradient(
            gradient: gradient, center: point("c", .center),
            startAngle: .radians(Double(number("a0"))), endAngle: .radians(Double(number("a1")))))
    default:
        return AnyShapeStyle(LinearGradient(
            gradient: gradient, startPoint: point("p0", .top), endPoint: point("p1", .bottom)))
    }
}

// MARK: - Host views (semantic chrome)

/// A menu's rows: index 0 of the options is its label, 1... its buttons,
/// each with its symbol, role and tint, laid out as the guest laid them out.
struct MenuItems: View {
    let node: IsoFlat_Node
    let send: (String, String) -> Void

    var body: some View {
        MenuRows(items: items, layout: value("layout")) { index in
            if let edit = node.edit { send(edit, String(index + 1)) }
        }
    }

    private var items: [RowAction] {
        let symbols = list("symbols"), roles = list("roles"), tints = list("tints"), disabled = list("disabledItems")
        let subtitles = list("subtitles"), tintNames = list("tintNames")
        func at(_ list: [String], _ index: Int) -> String { index < list.count ? list[index] : "" }
        return node.options.compactMap { $0 }.dropFirst().enumerated().map { index, title in
            RowAction(index: String(index + 1), title: title, subtitle: at(subtitles, index), symbol: at(symbols, index),
                      role: at(roles, index) == "destructive" ? .destructive : at(roles, index) == "cancel" ? .cancel : nil,
                      tint: hostSystemColor(at(tintNames, index)) ?? colorFromHex(at(tints, index)), disabled: at(disabled, index) == "1")
        }
    }

    private func value(_ key: String) -> String? { node.params.first { $0.key == key }?.value }

    private func list(_ key: String) -> [String] {
        (value(key) ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
}

/// The rows of a menu or a context menu as the system's own controls: buttons
/// in sections, toggles, and menus of their own. Without a layout (a guest
/// from before it), the buttons one after another.
struct MenuRows: View {
    let items: [RowAction]
    let groups: [MenuGroup]
    let choose: (Int) -> Void

    init(items: [RowAction], layout: String?, choose: @escaping (Int) -> Void) {
        self.items = items
        self.groups = layout.map(MenuGroup.parse) ?? [MenuGroup(rows: items.indices.map { .item($0, on: nil) })]
        self.choose = choose
    }

    private init(items: [RowAction], groups: [MenuGroup], choose: @escaping (Int) -> Void) {
        self.items = items
        self.groups = groups
        self.choose = choose
    }

    var body: some View {
        if groups.count == 1, groups[0].heading.isEmpty {
            rows(groups[0].rows)
        } else {
            ForEach(groups.indices, id: \.self) { index in
                if groups[index].heading.isEmpty {
                    Section { rows(groups[index].rows) }
                } else {
                    Section { rows(groups[index].rows) } header: { Text(groups[index].heading) }
                }
            }
        }
    }

    @ViewBuilder private func item(_ index: Int, on: Bool?, switchStyle: Bool) -> some View {
        if items.indices.contains(index) {
            if let on {
                let toggle = Toggle(isOn: Binding(get: { on }, set: { _ in choose(index) })) { items[index].label }
                if switchStyle {
                    items[index].tinted(toggle.toggleStyle(.switch))
                } else {
                    items[index].tinted(toggle)
                }
            } else {
                items[index].button { choose(index) }
            }
        }
    }

    private func rows(_ rows: [MenuGroup.Row]) -> some View {
        ForEach(rows.indices, id: \.self) { at in
            switch rows[at] {
            case .item(let index, let on, let switchStyle):
                item(index, on: on, switchStyle: switchStyle)
            case .together(let together, let how):
                let group = ControlGroup { AnyView(self.rows(together)) }
                if how == "2", #available(iOS 17.0, macOS 14.0, tvOS 17.0, *) {
                    AnyView(group.controlGroupStyle(.palette))
                } else if how != "0", #available(iOS 16.4, macOS 13.3, tvOS 17.0, *) {
                    AnyView(group.controlGroupStyle(.compactMenu))
                } else {
                    AnyView(group)
                }
            case .menu(let title, let symbol, let inner):
                AnyView(Menu { MenuRows(items: items, groups: inner, choose: choose) } label: { MenuGroup.label(title, symbol) })
            }
        }
    }
}

/// The rows between two lines of a menu, under a heading if they have one
/// (the guest's `MenuContents`).
struct MenuGroup {
    enum Row {
        /// A button, by its index among the menu's; on or off, or neither.
        case item(Int, on: Bool?, switchStyle: Bool = false)
        case menu(title: String, symbol: String, [MenuGroup])
        /// A `ControlGroup`'s buttons and menus: with their titles ("0"),
        /// symbols alone ("1"), or as a palette ("2").
        case together([Row], how: String)
    }

    var heading = ""
    var rows: [Row] = []

    static func parse(_ layout: String) -> [MenuGroup] {
        let parts = layout.split(separator: "\u{1F}", omittingEmptySubsequences: false)
            .map { $0.split(separator: "\u{1E}", omittingEmptySubsequences: false).map(String.init) }
        var at = 0
        return groups(parts, &at)
    }

    private static func groups(_ parts: [[String]], _ at: inout Int) -> [MenuGroup] {
        var out = [MenuGroup()]
        // How many of the next rows are a control group's.
        var left = 0
        func add(_ row: Row) {
            let group = out.count - 1
            if left > 0, case .together(let rows, let how)? = out[group].rows.last {
                left -= 1
                out[group].rows[out[group].rows.count - 1] = .together(rows + [row], how: how)
            } else {
                out[group].rows.append(row)
            }
        }
        while at < parts.count {
            let part = parts[at]
            func field(_ index: Int) -> String { index < part.count ? part[index] : "" }
            at += 1
            switch field(0) {
            case "i":
                if let index = Int(field(1)) {
                    add(.item(index, on: part.count > 2 ? field(2) == "1" : nil, switchStyle: field(3) == "switch"))
                }
            case "t":
                left = Int(field(1)) ?? 0
                out[out.count - 1].rows.append(.together([], how: field(2)))
            case "l":
                out.append(MenuGroup())
            case "h":
                out[out.count - 1].heading = field(1)
            case "m":
                add(.menu(title: field(1), symbol: field(2), groups(parts, &at)))
            case "e":
                return out
            default:
                break
            }
        }
        return out
    }

    /// A row's words, with its symbol if there is one here.
    @ViewBuilder static func label(_ title: String, _ symbol: String) -> some View {
        if symbol.isEmpty || !symbolExists(symbol) {
            Text(title)
        } else {
            Label(title, systemImage: symbol)
        }
    }
}

struct HostViewBody: View {
    let node: IsoFlat_Node
    let send: (String, String) -> Void
    @Environment(\.isGuestTree) private var isGuestTree

    private func param(_ key: String) -> String? {
        for kv in node.params where kv.key == key { return kv.value }
        return nil
    }

    private var options: [String] {
        node.options.compactMap { $0 }
    }

    var body: some View {
        switch node.view {
        case "webview":
            // `WebView(url:)` and `WebView(_ page:)`: a WKWebView, as an app
            // built against Apple's SwiftUI shows it.
            let request = TreeWebViewRequest(
                url: node.v ?? "", page: param("page") == "1", load: param("load"), html: param("html"),
                command: param("command"), ephemeral: param("ephemeral") == "1")
            TreeWebView(
                request: isGuestTree ? request.ofGuest() : request,
                report: { value in if let edit = node.edit { send(edit, value) } })
        case "video":
            // `VideoPlayer(url:)`: AVKit's, as the Isomer module's on Apple.
            TreeVideoPlayer(url: node.v.flatMap { URL(string: $0) })
        case "map" where IsomerTreeView.showsMaps:
            // IsomerMapKit's `Map`, as an app on Apple's SwiftUI has it.
            HostMap(value: node.v ?? "", parameters: param) { command in
                if let edit = node.edit { send(edit, command) }
            }
        case "toggle":
            Toggle("", isOn: Binding(
                get: { node.v == "1" },
                set: { on in
                    if let edit = node.edit { send(edit, on ? "1" : "0") }
                }))
                .labelsHidden()
                .disabled(param("disabled") == "1")
        case "picker":
            // The system's Picker as the app made it: its title shown where
            // SwiftUI shows one (a Form row) unless `.labelsHidden()`, its
            // style.
            Picker(param("title") ?? "", selection: Binding(
                get: { Int(node.v ?? "0") ?? 0 },
                set: { index in
                    if let edit = node.edit { send(edit, String(index)) }
                })) {
                let rows = options
                ForEach(0..<rows.count, id: \.self) { index in
                    Text(rows[index]).tag(index)
                }
            }
            .modifier(HostPickerStyle(name: param("style")))
            .modifier(LabelsHiddenModifier(hidden: param("labelsHidden") == "1"))
            .disabled(param("disabled") == "1")
        case "menu":
            Menu(param("label") ?? "Menu") {
                MenuItems(node: node, send: send)
            }
            .modifier(MenuIndicatorHidden(hidden: param("indicator") == "hidden"))
            .modifier(NativeMenuStyle(name: param("menuStyle")))
        case "datepicker":
            NativeDatePicker(
                title: param("title") ?? "",
                date: node.v ?? "",
                time: param("time") ?? "",
                components: param("components") ?? "date",
                first: param("minDate").map { ($0, param("minTime")) },
                last: param("maxDate").map { ($0, param("maxTime")) },
                onChange: { value in
                    if let edit = node.edit { send(edit, value) }
                })
                .modifier(HostDatePickerStyle(name: param("style")))
                .modifier(LabelsHiddenModifier(hidden: param("labelsHidden") == "1"))
                .disabled(param("disabled") == "1")
        case "search":
            EchoedText(value: node.v ?? "", send: { value in if let edit = node.edit { send(edit, value) } }) { text in
                TextField(param("prompt") ?? "Search", text: text)
            }
                .textFieldStyle(.roundedBorder)
        case "navbar":
            NavBarBody(node: node, send: send)
        case "tabbar":
            TabBarBody(node: node, send: send)
        default:
            if let kind = node.view, kind.hasPrefix("bridge:"),
               let bridged = BridgedViewRegistry.shared.view(
                    for: String(kind.dropFirst("bridge:".count)),
                    parameters: paramDict,
                    value: node.v ?? "",
                    send: { value in if let edit = node.edit { send(edit, value) } }) {
                // A native view the app registered by id — render it for real.
                bridged
            } else {
                // Representables and unbridged chrome: an inert placeholder in
                // the layout slot, matching the drawn path's fallback.
                RoundedRectangle(cornerRadius: 6).fill(Color(white: 0, opacity: 0.04))
            }
        }
    }

    private var paramDict: [String: String] {
        var out: [String: String] = [:]
        for kv in node.params { out[kv.key] = kv.value }
        return out
    }
}

/// A serialized `List` (a scroll node with the `list` param) mounted as the
/// REAL SwiftUI `List`, as the app's own `List` would be: its sections (a
/// `header` cell opens one; an empty one is the gap between sections
/// without headers), its selection (a selectable row's cell carries the
/// row's tap, the selected one `selected`; the native selection sends the
/// tap, so a phone's split view opens the row as SwiftUI's does), its style,
/// separators, swipe actions and context menus. Rows the guest has not
/// built (`placeholder`) hold their place until they come on screen, when
/// the rows shown are reported on the list's `window` id and the guest
/// builds them.
struct ListBody: View {
    let pnode: PatchedNode
    let send: (String, String) -> Void
    /// The rows on screen, for the build window: a reference, not view
    /// state, so a row coming on screen does not rebuild the list (as it
    /// would, every row of a scroll, through @State).
    @State private var window = RowWindow()
    /// The selection as of the list's last body, read by its binding.
    @State private var selectionState = ListSelection()

    var node: IsoFlat_Node { pnode.flat }

    var body: some View {
        let cells = listCells
        let sections = Self.sections(of: cells)
        let _ = window.keys = cells.map(Self.identity)
        let _ = selectionState.update(cells.first { Self.param($0, "selected") == "1" }.map(Self.identity), cells: cells)
        // The binding reads and writes the list as it is NOW, not as this
        // body saw it: SwiftUI keeps bindings from earlier bodies and reads
        // them again, and a phone's collapsed NavigationSplitView takes a
        // sidebar selection it reads as a detail to show. One captured at
        // launch, when the app opened on a row's detail
        // (`preferredCompactColumn` .detail, the selection already set),
        // read back that row after Back had cleared it, and the split went
        // straight on to the detail again (its placeholder, with Back).
        let state = selectionState
        let selection = Binding<String?>(
            get: { state.selected },
            set: { key in
                // A row chosen: the guest's own selection is set by the
                // row's tap. (Deselection comes from the guest: a phone's
                // split going back clears it.)
                guard let key, let cell = state.cells.first(where: { Self.identity($0) == key }),
                      let tap = cell.flat.tap else { return }
                send(tap, "")
            })
        ScrollViewReader { proxy in
            List(selection: selection) {
                ForEach(sections) { section in
                    let footer = section.footer?.children.first
                    if let header = section.header, let content = header.children.first,
                       !(content.flat.kind == .box && content.children.isEmpty) {
                        Section {
                            rows(section.rows, cells: cells)
                        } header: {
                            NodeView(pnode: content, send: send)
                        } footer: {
                            if let footer { NodeView(pnode: footer, send: send) }
                        }
                    } else {
                        Section {
                            rows(section.rows, cells: cells)
                        } footer: {
                            if let footer { NodeView(pnode: footer, send: send) }
                        }
                    }
                }
            }
            .modifier(ListStyleModifier(style: param("listStyle")))
            .modifier(ScrollEdgeModifier(top: param("edgeTop"), bottom: param("edgeBottom")))
            .modifier(ScrollAnchorModifier(anchor: param("anchor"), role: param("anchorFor"), align: param("anchorAlign")))
            .modifier(ScrollGeometryReporter(id: param("geometry"), send: send))
            .modifier(ScrollPhaseReporter(id: param("phase"), send: send))
            .modifier(BottomPin(on: param("anchor") == "bottom" && param("anchorFor") != "initialOffset",
                                window: window, proxy: proxy))
            .modifier(MinRowHeightModifier(height: param("minRowHeight").flatMap(Double.init)))
            .modifier(KeyboardDismissModifier(mode: param("dismissKeyboard")))
            .modifier(ScrollBounceModifier(spec: param("bounce")))
            .onChange(of: param("scrollTo")) { request in listScrollTo(request, proxy: proxy) }
            .onAppear { listScrollTo(param("scrollTo"), proxy: proxy) }
        }
    }

    /// The guest's `scrollTo` ("<id>|<tick>|<anchor>[|a]") in the native
    /// list, to the row it names by its key — among the rows as they are
    /// now (a closure kept from an earlier body holds earlier rows); a view
    /// deep in a row is named by its own `.id`.
    private func listScrollTo(_ request: String?, proxy: ScrollViewProxy) {
        guard let request else { return }
        let parts = request.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard let target = parts.first, !target.isEmpty else { return }
        let key = scrollKey(target) ?? target
        let named = ([key] + parts.dropFirst()).joined(separator: "|")
        hostScrollTo(named, proxy: proxy)
        // (An outline's rows have their own kind of name.)
        hostScrollTo(named, proxy: proxy) { OutlineItem.ID(key: $0) }
    }

    @ViewBuilder private func rows(_ indices: [Int], cells: [PatchedNode]) -> some View {
        let hideAll = param("separators") == "0"
        // An outline's rows, in the system's disclosure groups again: they
        // draw the chevrons, the indents and the motion.
        if indices.contains(where: { Self.param(cells[$0], "outline") != nil }) {
            OutlineRows(items: OutlineItem.nested(indices.map { ($0, cells[$0]) }), send: send) { item in
                dressed(rowContent(item.cell), item.index, cells: cells, hideAll: hideAll)
            } label: { item in
                dressed(OutlineLabel(item: item, send: send), item.index, cells: cells, hideAll: hideAll)
            }
        } else {
            // Each row by its own identity — its ForEach id where it has one
            // (which `scrollTo` names), else its place in the content — not
            // by its index: rows put in above are an insert, and the rows on
            // screen stay on screen.
            ForEach(indices.map { RowRef(index: $0, id: rowKey(cells[$0])) }) { ref in
                dressed(rowContent(cells[ref.index]), ref.index, cells: cells, hideAll: hideAll)
            }
        }
    }

    /// A row's selection tag, for the native list.
    private func rowContent(_ cell: PatchedNode) -> some View {
        row(cell).tag(Self.identity(cell))
    }

    /// A row as the app dressed it (its line, insets and background), and
    /// told when it is on screen.
    private func dressed(_ content: some View, _ index: Int, cells: [PatchedNode], hideAll: Bool) -> some View {
        let cell = cells[index]
        return content
            .modifier(RowSeparatorModifier(hidden: hideAll || Self.param(cell, "noSeparator") == "1"))
            .modifier(RowChromeModifier(insets: Self.param(cell, "rowInsets"), background: Self.param(cell, "rowBg"),
                                        backgroundView: rowBackground(cell)))
            .onAppear { rowShown(index, true, count: cells.count) }
            .onDisappear { rowShown(index, false, count: cells.count) }
    }

    /// A cell's content, without the cell box: the native row is the cell
    /// (its insets, its height, its highlight), and the box's tap is the
    /// selection's.
    @ViewBuilder private func row(_ cell: PatchedNode) -> some View {
        let key = Self.identity(cell)
        if Self.param(cell, "placeholder") == "1" || cell.children.isEmpty {
            // The row's height when it was last built, else the rows' usual
            // one: rows built above the reader as the build window moves
            // then come in at about the height they held, and what is on
            // screen stays where it is.
            Color.clear.frame(height: window.placeholderHeight(key))
        } else if cell.flat.tap == nil && Self.param(cell, "cell") == nil {
            // Not a semantic cell (a guest drawing its own rows): as is.
            NodeView(pnode: cell, send: send)
                .modifier(RowHeightRecorder(window: window, key: key))
        } else {
            // The content: the cell's child that is not a layer (a row's own
            // background, `.listRowBackground(view)`, rides beside it).
            NodeView(pnode: cell.children.first { Self.param($0, "layer") == nil } ?? cell.children[0], send: send)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(RowHeightRecorder(window: window, key: key))
        }
    }

    /// The view a row draws behind itself (`.listRowBackground(view)`).
    private func rowBackground(_ cell: PatchedNode) -> AnyView? {
        guard Self.param(cell, "rowOwnBg") == "1",
              let layer = cell.children.first(where: { Self.param($0, "layer") == "background" }) else { return nil }
        return AnyView(NodeView(pnode: layer, send: send))
    }

    /// Rows coming on screen and leaving it: report the span shown
    /// ("first,last,rows") once it moves, for the guest to build around it —
    /// once a scroll settles a moment, not for every row it passes.
    private func rowShown(_ index: Int, _ visible: Bool, count: Int) {
        if visible { window.shown.insert(index) } else { window.shown.remove(index) }
        guard let id = param("window") else { return }
        let rows = param("rows") ?? String(count)
        window.schedule { [window, send] in
            guard let first = window.shown.min(), let last = window.shown.max() else { return }
            let report = "\(first),\(last),\(rows)"
            guard report != window.reported else { return }
            window.reported = report
            send(id, report)
        }
    }

    /// The scroll's column's children, minus the guest-drawn separators
    /// (the native List draws its own).
    private var listCells: [PatchedNode] {
        guard let column = pnode.children.first else { return [] }
        return column.children.filter { !Self.isDividerBox($0) }
    }

    struct ListSection: Identifiable {
        let id: String
        let header: PatchedNode?
        var rows: [Int]
        var footer: PatchedNode? = nil
    }

    /// The cells grouped into sections: a header cell starts one (keyed by
    /// the header, so a section keeps its identity as rows come and go); a
    /// footer cell is the section's footer.
    static func sections(of cells: [PatchedNode]) -> [ListSection] {
        var out: [ListSection] = []
        for (index, cell) in cells.enumerated() {
            if param(cell, "cell") == "header" {
                out.append(ListSection(id: cell.key ?? "header\(out.count)", header: cell, rows: []))
            } else if param(cell, "cell") == "footer" {
                if out.isEmpty { out.append(ListSection(id: "first", header: nil, rows: [])) }
                out[out.count - 1].footer = cell
            } else {
                if out.isEmpty { out.append(ListSection(id: "first", header: nil, rows: [])) }
                out[out.count - 1].rows.append(index)
            }
        }
        return out
    }

    /// A cell's identity: its key (the row's place in the app's content).
    static func identity(_ cell: PatchedNode) -> String {
        cell.key ?? ""
    }

    struct RowRef: Identifiable {
        let index: Int
        let id: String
    }

    /// A row's identity in the native list: its key, the same whether the
    /// guest built it or sent its placeholder (an identity that changed as
    /// the build window moved would make it another row). The names
    /// `scrollTo` uses are mapped to keys (`scrollKey`): the ForEach id in a
    /// key, an `.id` the row had when last built.
    private func rowKey(_ cell: PatchedNode) -> String {
        let key = cell.key ?? ""
        if let target = Self.explicitID(cell) { window.targets[target] = key }
        return key
    }

    /// The `.id` on a built row or the wrappers just inside it, as the guest
    /// finds it.
    static func explicitID(_ cell: PatchedNode) -> String? {
        var current: PatchedNode? = cell
        for _ in 0..<5 {
            guard let node = current else { break }
            if let vid = param(node, "vid") { return vid }
            current = node.children.count == 1 ? node.children[0] : nil
        }
        return nil
    }

    /// The row a `scrollTo` names: one whose `.id` it is, else one whose
    /// ForEach id it is; nil when no row of this list is.
    private func scrollKey(_ target: String) -> String? {
        if let key = window.targets[target], window.keys.contains(key) { return key }
        let segment = Self.pathSegment(target)
        return window.keys.first { Self.forEachID($0) == segment }
    }

    /// An id as the core puts it in a path (its `_pathSegment`: "%", "/"
    /// and "#" escaped), to compare with the one in a cell's key.
    static func pathSegment(_ id: String) -> String {
        guard id.contains(where: { $0 == "%" || $0 == "/" || $0 == "#" }) else { return id }
        return id.replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "/", with: "%2F")
            .replacingOccurrences(of: "#", with: "%23")
    }

    /// The ForEach id in a cell's key ("…/fe-<id>/…~cell"), as escaped there.
    static func forEachID(_ key: String) -> String? {
        guard let range = key.range(of: "/fe-", options: .backwards) ?? (key.hasPrefix("fe-") ? key.range(of: "fe-") : nil) else { return nil }
        let rest = key[range.upperBound...]
        let end = rest.firstIndex { $0 == "/" || $0 == "~" } ?? rest.endIndex
        let id = String(rest[..<end])
        return id.isEmpty ? nil : id
    }

    static func param(_ node: PatchedNode, _ key: String) -> String? {
        for kv in node.flat.params where kv.key == key { return kv.value }
        return nil
    }

    private func param(_ key: String) -> String? { Self.param(pnode, key) }

    private static func isDividerBox(_ node: PatchedNode) -> Bool {
        if node.flat.kind == .divider { return true }
        if node.flat.kind == .box, node.children.count == 1, param(node, "cell") == nil {
            return isDividerBox(node.children[0])
        }
        return false
    }
}

/// A row of an outline with the rows under it, made again from the guest's
/// flat rows by how deep each is ("level").
struct OutlineItem: Identifiable {
    /// A type of its own, not the row's key: a ForEach's id is its rows'
    /// selection tag where they have none, and a group that chooses nothing
    /// is to open when it is tapped, not to be chosen.
    struct ID: Hashable { let key: String }

    let id: ID
    let index: Int
    let cell: PatchedNode
    var children: [OutlineItem] = []

    static func param(_ node: PatchedNode, _ key: String) -> String? {
        node.flat.params.first { $0.key == key }?.value
    }

    /// Whether it is open; nil for a row that is no group's.
    var expanded: Bool? { Self.param(cell, "outline").map { $0 == "1" } }

    func part(_ name: String) -> PatchedNode? {
        cell.children.first { Self.param($0, "layer") == nil }?.children.first { Self.param($0, "part") == name }
    }

    /// A tap on the row chooses it: its chevron has the tap that opens it.
    var picks: Bool { part("chevron")?.flat.tap != nil }
    var toggle: String? { part("chevron")?.flat.tap ?? cell.flat.tap }

    static func nested(_ rows: [(index: Int, cell: PatchedNode)]) -> [OutlineItem] {
        func level(_ row: (index: Int, cell: PatchedNode)) -> Int { param(row.cell, "level").flatMap { Int($0) } ?? 0 }
        var out: [OutlineItem] = []
        var at = 0
        while at < rows.count {
            let own = level(rows[at])
            var end = at + 1
            while end < rows.count, level(rows[end]) > own { end += 1 }
            var item = OutlineItem(id: ID(key: rows[at].cell.key ?? String(rows[at].index)), index: rows[at].index, cell: rows[at].cell)
            item.children = nested(Array(rows[(at + 1)..<end]))
            out.append(item)
            at = end
        }
        return out
    }
}

/// An outline's rows as the system's disclosure groups.
struct OutlineRows<Row: View, Label: View>: View {
    let items: [OutlineItem]
    let send: (String, String) -> Void
    @ViewBuilder let row: (OutlineItem) -> Row
    @ViewBuilder let label: (OutlineItem) -> Label

    var body: some View {
        ForEach(items) { item in
            if let expanded = item.expanded {
                let group = DisclosureGroup(isExpanded: Binding(
                    get: { expanded },
                    set: { wanted in
                        if wanted != expanded, let toggle = item.toggle { send(toggle, "") }
                    })) {
                    OutlineRows(items: item.children, send: send, row: row, label: label)
                } label: {
                    label(item)
                }
                if item.picks { group.tag(item.id.key) } else { group }
            } else {
                row(item)
            }
        }
    }
}

/// What a disclosure group's own row says, without the guest's chevron.
struct OutlineLabel: View {
    let item: OutlineItem
    let send: (String, String) -> Void

    var body: some View {
        if let label = item.part("label") {
            NodeView(pnode: label, send: send)
        } else {
            // (Off screen, not built: its place alone.)
            Color.clear.frame(height: 22)
        }
    }
}

/// `.listStyle` from the guest (absent: the platform's automatic style).
struct ListStyleModifier: ViewModifier {
    let style: String?

    func body(content: Content) -> some View {
        switch style {
        case "plain": content.listStyle(.plain)
        #if os(iOS)
        case "insetGrouped": content.listStyle(.insetGrouped)
        case "grouped": content.listStyle(.grouped)
        #endif
        case "inset": content.listStyle(.inset)
        case "sidebar": content.listStyle(.sidebar)
        default: content
        }
    }
}

/// `\.defaultMinListRowHeight` on a list.
struct MinRowHeightModifier: ViewModifier {
    let height: Double?

    func body(content: Content) -> some View {
        if let height {
            content.environment(\.defaultMinListRowHeight, CGFloat(height))
        } else {
            content
        }
    }
}

/// `.listRowInsets` ("top,leading,bottom,trailing", "-" for a side left to
/// the list) and `.listRowBackground` (a colour, or the row's own view) on a
/// row.
struct RowChromeModifier: ViewModifier {
    let insets: String?
    let background: String?
    var backgroundView: AnyView? = nil

    func body(content: Content) -> some View {
        let inset = inset(content)
        if let backgroundView {
            inset.listRowBackground(backgroundView)
        } else if let fill = background.flatMap(colorFromHex) {
            inset.listRowBackground(fill)
        } else {
            inset
        }
    }

    private func inset(_ content: Content) -> AnyView {
        let parts = (insets ?? "").split(separator: ",", omittingEmptySubsequences: false).map { Double($0).map { CGFloat($0) } }
        guard parts.count == 4 else { return AnyView(content) }
        if parts.allSatisfy({ $0 != nil }) {
            return AnyView(content.listRowInsets(EdgeInsets(top: parts[0]!, leading: parts[1]!, bottom: parts[2]!, trailing: parts[3]!)))
        }
        // Some sides only: the others stay the list's (iOS 26's form; before
        // it, UIKit's row margins stand in for them).
        if #available(iOS 26, macOS 26, *) {
            var view = AnyView(content)
            for (edge, value) in [(Edge.Set.top, parts[0]), (.leading, parts[1]), (.bottom, parts[2]), (.trailing, parts[3])] {
                if let value { view = AnyView(view.listRowInsets(edge, value)) }
            }
            return view
        }
        return AnyView(content.listRowInsets(EdgeInsets(top: parts[0] ?? 11, leading: parts[1] ?? 20, bottom: parts[2] ?? 11, trailing: parts[3] ?? 20)))
    }
}

/// `.listRowSeparator(.hidden)` on a row.
struct RowSeparatorModifier: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        if hidden {
            content.listRowSeparator(.hidden)
        } else {
            content
        }
    }
}

/// A semantic `tabs` node mounted as the REAL SwiftUI `TabView`: the guest
/// carries the items (labels) as params and the SELECTED tab's content as
/// the single child; native tab selection reports back through the
/// host-event channel and the guest swaps the content.
struct TabsBody: View {
    let pnode: PatchedNode
    let send: (String, String) -> Void
    @State private var selected = 0

    var node: IsoFlat_Node { pnode.flat }

    var body: some View {
        let count = Int(param("count") ?? "0") ?? 0
        let guestSelected = Int(param("selected") ?? "0") ?? 0
        TabView(selection: $selected) {
            ForEach(0 ..< max(count, 1), id: \.self) { index in
                Group {
                    if index == guestSelected, let content = pnode.children.first {
                        NodeView(pnode: content, send: send)
                    } else {
                        Color.clear
                    }
                }
                .modifier(TabBarHiddenModifier(hidden: param("barHidden") == "1"))
                .tabItem { Text(param("label\(index)") ?? "") }
                .badge(param("badge\(index)").map { Text($0) })
                .tag(index)
            }
        }
        .onAppear { selected = guestSelected }
        .onChange(of: guestSelected) { value in
            if selected != value { selected = value }
        }
        .onChange(of: selected) { value in
            let current = Int(param("selected") ?? "0") ?? 0
            if value != current, let edit = node.edit { send(edit, String(value)) }
        }
    }

    private func param(_ key: String) -> String? {
        for kv in node.params where kv.key == key { return kv.value }
        return nil
    }
}

/// Presents the tree's presentation layers NATIVELY: the topmost sheet-style
/// layer as a real `.sheet`, an alert layer as a real `.alert` (title +
/// message from the node; its serialized action buttons become alert
/// buttons). Native dismissal (swipe, Esc, an action) reports the node's
/// dismiss event and the guest removes the layer.
struct NativePresentations: ViewModifier {
    let presentations: [PatchedNode]
    let send: (String, String) -> Void

    private var sheet: PatchedNode? {
        presentations.last { $0.flat.style != .alert && !Self.isCover($0) && !Self.isRequest($0) && !Self.isAnchoredPopover($0) }
    }
    /// A popover presented from its view (AnchoredPopover), not as a sheet.
    private static func isAnchoredPopover(_ node: PatchedNode) -> Bool {
        node.flat.style == .popover && node.flat.params.contains { $0.key == "popoverId" }
    }
    /// A picker the app asked for: the system's own, not a sheet
    /// (PickerRequests.swift). Shown as a sheet it was an empty one.
    private var request: PatchedNode? {
        presentations.last { Self.isRequest($0) }
    }
    private static func isRequest(_ node: PatchedNode) -> Bool {
        node.flat.params.contains { $0.key == "request" }
    }
    /// A `.fullScreenCover` layer (a sheet flagged `cover` on the wire).
    private var cover: PatchedNode? {
        presentations.last { Self.isCover($0) }
    }
    private static func isCover(_ node: PatchedNode) -> Bool {
        node.flat.params.contains { $0.key == "cover" && $0.value == "1" }
    }
    private var alert: PatchedNode? {
        presentations.last { $0.flat.style == .alert }
    }

    func body(content: Content) -> some View {
        requested(covered(content))
            .sheet(isPresented: presentedBinding(sheet)) {
                // The sheet as the app asked for it: its detents, grabber
                // and whether a swipe dismisses it.
                if let sheet, let inner = sheet.children.first {
                    NodeView(pnode: inner, send: send)
                        .modifier(SheetTraits(sheet: sheet))
                }
            }
            .alert(
                alert.flatMap { $0.flat.title } ?? "",
                isPresented: presentedBinding(alert)
            ) {
                if let alert {
                    let actions = Self.alertActions(alert)
                    ForEach(actions.indices, id: \.self) { index in
                        Button(actions[index].title) {
                            send(actions[index].tap, "")
                        }
                    }
                }
            } message: {
                if let message = alert.flatMap({ $0.flat.message }), !message.isEmpty {
                    Text(message)
                }
            }
    }

    @ViewBuilder private func requested(_ content: some View) -> some View {
        #if os(iOS) || os(macOS)
        content.modifier(PickerRequests(request: request, send: send))
        #else
        content
        #endif
    }

    @ViewBuilder private func covered(_ content: Content) -> some View {
        #if os(iOS)
        content.fullScreenCover(isPresented: presentedBinding(cover)) {
            if let cover, let inner = cover.children.first {
                NodeView(pnode: inner, send: send)
            }
        }
        #else
        content.sheet(isPresented: presentedBinding(cover)) {
            if let cover, let inner = cover.children.first {
                NodeView(pnode: inner, send: send).frame(minWidth: 600, minHeight: 500)
            }
        }
        #endif
    }

    private func presentedBinding(_ node: PatchedNode?) -> Binding<Bool> {
        Binding(
            get: { node != nil },
            set: { presented in
                if !presented, let dismiss = node?.flat.dismiss { send(dismiss, "") }
            })
    }

    /// The serialized action buttons inside an alert layer: (label, tap id).
    static func alertActions(_ node: PatchedNode) -> [(title: String, tap: String)] {
        var out: [(String, String)] = []
        func walk(_ n: PatchedNode) {
            if let tap = n.flat.tap {
                out.append((firstTextIn(n) ?? "OK", tap))
                return
            }
            for child in n.children { walk(child) }
        }
        for child in node.children { walk(child) }
        return out
    }

    private static func firstTextIn(_ node: PatchedNode) -> String? {
        if node.flat.kind == .text { return node.flat.v }
        for child in node.children {
            if let text = firstTextIn(child) { return text }
        }
        return nil
    }
}

/// A semantic `navstack` node mounted as a REAL SwiftUI `NavigationStack`:
/// the guest owns the navigation STATE (its `depth` param mirrors into the
/// path, native pops report back as "back" events) while SwiftUI owns the
/// chrome — bar, large/inline title, toolbar items, search field, push/pop
/// animation. Indistinguishable from compiled native navigation.
struct NavStackBody: View {
    let pnode: PatchedNode
    let send: (String, String) -> Void

    var node: IsoFlat_Node { pnode.flat }

    /// The guest is the source of truth: the path IS its `depth` param,
    /// derived on every render (no local @State to fall out of sync when
    /// the node is re-created by a patch — that left pushes rendered at the
    /// root with no back button). A native pop (back button, swipe) hands
    /// the shrunken path back as "back" events, and the guest's next frame
    /// carries the new depth.
    private var path: Binding<[Int]> {
        Binding(
            get: { Array(0 ..< depth) },
            set: { newValue in
                if newValue.count < depth, let edit = node.edit {
                    for _ in newValue.count ..< depth { send(edit, "back") }
                }
            })
    }

    var body: some View {
        if #available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *) {
            NavigationStack(path: path) {
                level
                    .navigationDestination(for: Int.self) { _ in
                        // Every level renders the CURRENT serialized content —
                        // the guest only ever serializes the top of its stack.
                        level
                    }
            }
        } else {
            // Before NavigationStack (iOS 15): a NavigationView showing the
            // guest's current top screen — bar, title and toolbar are still
            // the system's — with a back button of our own on a pushed
            // screen, since there is no path to pop. No push animation.
            legacyStack
        }
    }

    @ViewBuilder private var legacyStack: some View {
        let pushed = level.toolbar {
            ToolbarItem(placement: .navigation) {
                if depth > 0 {
                    Button {
                        if let edit = node.edit { send(edit, "back") }
                    } label: {
                        Image(systemName: "chevron.backward")
                    }
                    .accessibilityLabel("Back")
                }
            }
        }
        #if os(iOS)
        NavigationView { pushed }.navigationViewStyle(.stack)
        #else
        NavigationView { pushed }
        #endif
    }

    @ViewBuilder private var level: some View {
        let leading = items("leading")
        let trailing = items("trailingItems")
        let leadingLabels = labels("leadingLabels", count: leading.count)
        let trailingLabels = labels("trailingLabels", count: trailing.count)
        let leadingSymbols = labels("leadingSymbols", count: leading.count)
        let trailingSymbols = labels("trailingSymbols", count: trailing.count)
        let leadingDisabled = labels("leadingDisabled", count: leading.count)
        let trailingDisabled = labels("trailingDisabled", count: trailing.count)
        let leadingMenus = menus("leading", count: leading.count)
        let trailingMenus = menus("trailing", count: trailing.count)
        let leadingFonts = labels("leadingFonts", count: leading.count)
        let trailingFonts = labels("trailingFonts", count: trailing.count)
        content
            .navigationTitle(param("title") ?? "")
            .modifier(TitleDisplayModeModifier(mode: param("displayMode")))
            .modifier(BackButtonHiddenModifier(hidden: param("backHidden") == "1"))
            .modifier(BarVisibilityModifier(visibility: param("barVisibility")))
            .modifier(PreferredSchemeModifier(scheme: param("scheme")))
            .modifier(NavSearchModifier(
                prompt: param("searchPrompt"),
                value: param("searchValue") ?? "",
                send: { value in
                    if let edit = node.edit { send(edit, "search:\(value)") }
                }))
            .toolbar {
                // Only declare a group when the screen HAS items for it: an
                // empty `.navigation` group still claims the bar's leading
                // slot on iOS and displaces the system back button, leaving
                // a pushed screen with no way back but a swipe. Each item
                // goes where the app put it: a confirmation is bold, a
                // cancellation where the system puts one.
                let leadingPlaced = placements("leadingPlacements", count: leading.count)
                let trailingPlaced = placements("trailingPlacements", count: trailing.count)
                let cancels = leading.indices.filter { leadingPlaced[$0] == "cancellationAction" }
                let navigation = leading.indices.filter { leadingPlaced[$0] != "cancellationAction" }
                let confirms = trailing.indices.filter { trailingPlaced[$0] == "confirmationAction" }
                let primary = trailing.indices.filter { trailingPlaced[$0] != "confirmationAction" }
                if !cancels.isEmpty {
                    ToolbarItemGroup(placement: .cancellationAction) {
                        ForEach(cancels, id: \.self) { index in
                            barButton(leading[index], symbol: leadingSymbols[index], label: leadingLabels[index], disabled: leadingDisabled[index] == "1", event: "leading:\(index)",
                                      menu: leadingMenus[index], menuEvent: "leadingMenu:\(index)", font: leadingFonts[index])
                        }
                    }
                }
                if !navigation.isEmpty {
                    ToolbarItemGroup(placement: .navigation) {
                        ForEach(navigation, id: \.self) { index in
                            barButton(leading[index], symbol: leadingSymbols[index], label: leadingLabels[index], disabled: leadingDisabled[index] == "1", event: "leading:\(index)",
                                      menu: leadingMenus[index], menuEvent: "leadingMenu:\(index)", font: leadingFonts[index])
                        }
                    }
                }
                if !confirms.isEmpty {
                    ToolbarItemGroup(placement: .confirmationAction) {
                        ForEach(confirms, id: \.self) { index in
                            barButton(trailing[index], symbol: trailingSymbols[index], label: trailingLabels[index], disabled: trailingDisabled[index] == "1", event: "trailingItem:\(index)",
                                      menu: trailingMenus[index], menuEvent: "trailingMenu:\(index)", font: trailingFonts[index])
                        }
                    }
                }
                if !primary.isEmpty {
                    ToolbarItemGroup(placement: .primaryAction) {
                        ForEach(primary, id: \.self) { index in
                            barButton(trailing[index], symbol: trailingSymbols[index], label: trailingLabels[index], disabled: trailingDisabled[index] == "1", event: "trailingItem:\(index)",
                                      menu: trailingMenus[index], menuEvent: "trailingMenu:\(index)", font: trailingFonts[index])
                        }
                    }
                }
            }
    }

    /// One bar item: the system's bar button, its tap the guest's event;
    /// disabled as the guest's button is (the system greys it).
    @ViewBuilder
    private func barButton(_ title: String, symbol: String, label: String, disabled: Bool, event: String,
                           menu: BarMenu? = nil, menuEvent: String = "", font: String = "") -> some View {
        if menu == nil {
            Button {
                if let edit = node.edit { send(edit, event) }
            } label: {
                BarItemContent(title: title, symbol: symbol, font: font)
            }
            .modifier(BarItemLabel(label: label))
            .disabled(disabled)
        } else {
            // A toolbar Menu: the system's, its actions reported by index
            // ("<side>Menu:<item>:<index>").
            Menu {
                MenuRows(items: menu?.items ?? [], layout: menu?.layout) { index in
                    if let edit = node.edit { send(edit, "\(menuEvent):\(index)") }
                }
            } label: {
                BarItemContent(title: title, symbol: symbol, font: font)
            }
            .modifier(BarItemLabel(label: label))
            .disabled(disabled)
        }
    }

    private struct BarMenu {
        var items: [RowAction]
        var layout: String?
    }

    /// Each item's menu, nil for an item that isn't one: the "leadingMenuItems"
    /// / "trailingMenuItems" param (its rows, and their layout after U+001D),
    /// or, from a guest before it, the rows' titles ("leadingMenus").
    private func menus(_ side: String, count: Int) -> [BarMenu?] {
        if let whole = param(side + "MenuItems"), !whole.isEmpty {
            return labels(side + "MenuItems", count: count).map { menu in
                guard !menu.isEmpty else { return nil }
                let parts = menu.components(separatedBy: "\u{1D}")
                return BarMenu(items: RowAction.parse(parts[0]), layout: parts.count > 1 ? parts[1] : nil)
            }
        }
        return labels(side + "Menus", count: count).map { menu in
            guard !menu.isEmpty else { return nil }
            return BarMenu(items: menu.components(separatedBy: "\u{1F}").enumerated().map { index, title in
                RowAction(index: String(index), title: title, subtitle: "", symbol: "", role: nil, tint: nil, disabled: false)
            })
        }
    }

    /// Each item's placement name ("" when the guest sent none).
    private func placements(_ key: String, count: Int) -> [String] {
        labels(key, count: count)
    }

    @ViewBuilder private var content: some View {
        if pnode.children.isEmpty {
            Color.clear
        } else {
            NodeView(pnode: pnode.children[0], send: send)
        }
    }

    private var depth: Int { Int(param("depth") ?? "0") ?? 0 }

    /// Per-item accessibility labels ("" = none), padded to `count`.
    private func labels(_ key: String, count: Int) -> [String] {
        var out = (param(key) ?? "").components(separatedBy: "\n")
        if out.count < count { out += Array(repeating: "", count: count - out.count) }
        return out
    }


    private func param(_ key: String) -> String? {
        for kv in node.params where kv.key == key { return kv.value }
        return nil
    }

    private func items(_ key: String) -> [String] {
        (param(key) ?? "").split(separator: "\n").map(String.init)
    }
}

/// `.preferredColorScheme` from the guest: the native chrome (navigation
/// title, status bar) follows the app's declared scheme, not the system's.
struct PreferredSchemeModifier: ViewModifier {
    let scheme: String?

    func body(content: Content) -> some View {
        switch scheme {
        case "light": content.preferredColorScheme(.light)
        case "dark": content.preferredColorScheme(.dark)
        default: content
        }
    }
}

/// A bar item's label: the real SF Symbol when the item is an
/// `Image(systemName:)`, else its text.
struct BarItemContent: View {
    let title: String
    let symbol: String
    /// The label's `Font.custom` typeface ("<family>\t<size>"), "" for the
    /// system's.
    var font: String = ""

    var body: some View {
        if !symbol.isEmpty, symbolExists(symbol), !title.isEmpty {
            // `Label(title, systemImage:)`, as the app wrote it: the bar
            // shows its icon, sized and placed as the system's label is.
            Label(title, systemImage: symbol)
        } else if !symbol.isEmpty, symbolExists(symbol) {
            Image(systemName: symbol)
        } else if !font.isEmpty {
            let parts = font.components(separatedBy: "\t")
            Text(title).font(.custom(parts[0], size: parts.count > 1 ? CGFloat(Double(parts[1]) ?? 17) : 17))
        } else {
            Text(title)
        }
    }
}

/// A bar item's `.accessibilityLabel` (icon-only buttons), when it has one.
struct BarItemLabel: ViewModifier {
    let label: String

    func body(content: Content) -> some View {
        if label.isEmpty { content } else { content.accessibilityLabel(label) }
    }
}

/// `.scrollBounceBehavior` from the guest ("<behavior>:<axes>").
struct ScrollBounceModifier: ViewModifier {
    let spec: String?

    func body(content: Content) -> some View {
        if #available(iOS 16.4, macOS 13.3, *), let spec {
            let parts = spec.split(separator: ":", omittingEmptySubsequences: false)
            let behavior: ScrollBounceBehavior = parts.first == "always" ? .always : parts.first == "basedOnSize" ? .basedOnSize : .automatic
            let names = parts.count > 1 ? parts[1] : "v"
            let axes: Axis.Set = [names.contains("v") ? .vertical : [], names.contains("h") ? .horizontal : []]
            content.scrollBounceBehavior(behavior, axes: axes)
        } else {
            content
        }
    }
}

/// `.scrollDismissesKeyboard` from the guest, where the OS has it (iOS).
struct KeyboardDismissModifier: ViewModifier {
    let mode: String?

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            switch mode {
            case "immediately": content.scrollDismissesKeyboard(.immediately)
            case "interactively": content.scrollDismissesKeyboard(.interactively)
            case "never": content.scrollDismissesKeyboard(.never)
            default: content
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// `.toolbarTitleDisplayMode`, applied when the OS has it (the wire value is
/// advisory chrome — older OSes keep the automatic style).
struct TitleDisplayModeModifier: ViewModifier {
    let mode: String?

    func body(content: Content) -> some View {
        // Only `.inline` crosses the wire meaningfully — large is what
        // `.automatic` already does, and `.large` isn't available on macOS.
        if mode == "inline", #available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, *) {
            content.toolbarTitleDisplayMode(.inline)
        } else {
            content
        }
    }
}

/// `.navigationBarBackButtonHidden`, where the OS has it.
struct BackButtonHiddenModifier: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        if hidden, #available(macOS 13.0, iOS 13.0, tvOS 13.0, watchOS 6.0, *) {
            content.navigationBarBackButtonHidden(true)
        } else {
            content
        }
    }
}

/// `.toolbarVisibility(_:for: .navigationBar)` as the page asked ("hidden",
/// "visible"; otherwise the stack decides).
struct BarVisibilityModifier: ViewModifier {
    let visibility: String?

    func body(content: Content) -> some View {
        // Not on the Mac: there the bar is the window's toolbar, and hiding it
        // for one screen would hide it for every screen in the window.
        #if os(macOS)
        content
        #else
        if #available(iOS 16.0, tvOS 16.0, watchOS 9.0, *), let visibility, visibility == "hidden" || visibility == "visible" {
            content.toolbar(visibility == "hidden" ? .hidden : .visible, for: .navigationBar)
        } else {
            content
        }
        #endif
    }
}

/// `.toolbarVisibility(.hidden, for: .tabBar)` on the tab shown. The Mac's
/// TabView has no bar of this kind.
struct TabBarHiddenModifier: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        #if os(macOS)
        content
        #else
        if #available(iOS 16.0, tvOS 16.0, watchOS 9.0, *), hidden {
            content.toolbar(.hidden, for: .tabBar)
        } else {
            content
        }
        #endif
    }
}

/// `.searchable` for a navstack that declared a search field.
struct NavSearchModifier: ViewModifier {
    let prompt: String?
    let value: String
    let send: (String) -> Void

    func body(content: Content) -> some View {
        if let prompt {
            EchoedText(value: value, send: send) { text in
                content.searchable(text: text, prompt: prompt)
            }
        } else {
            content
        }
    }
}

/// A semantic `navsplit` node mounted as a REAL SwiftUI
/// `NavigationSplitView` — native column sizing, materials, and the sidebar
/// toggle. Children: [sidebar, content, detail], each usually a `navstack`.
struct NavSplitBody: View {
    let pnode: PatchedNode
    let send: (String, String) -> Void

    var body: some View {
        if #available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *) {
            NavSplitNativeBody(pnode: pnode, send: send)
        } else {
            // Before NavigationSplitView (iOS 15): NavigationView's columns.
            NavigationView {
                column(0)
                column(1)
                if pnode.flat.params.contains(where: { $0.key == "columns" && $0.value == "2" }) == false {
                    column(2)
                }
            }
        }
    }

    @ViewBuilder private func column(_ index: Int) -> some View {
        if pnode.children.count > index {
            NodeView(pnode: pnode.children[index], send: send)
        } else {
            Color.clear
        }
    }
}

@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *)
struct NavSplitNativeBody: View {
    let pnode: PatchedNode
    let send: (String, String) -> Void
    /// `columnVisibility` from the guest ("visibility" param), driving the
    /// native split; the user's own toggling stays local.
    @State private var visibility: NavigationSplitViewVisibility = .automatic
    /// The column a phone shows: the guest's `preferredCompactColumn`
    /// ("compact"), moved again each time the guest asks (a new
    /// "compactTick": a row chosen, a selection cleared); a native back
    /// reports the column it went back to.
    /// ("sidebar" / "content" / "detail": the column type is iOS 17's.)
    @State private var compactColumn = "sidebar"
    @State private var appliedTick: String?

    /// The guest's visibility and phone column from the first frame: set in
    /// `onAppear` instead, an iPad drew `.automatic` (the detail alone, in
    /// portrait) for a few frames before the sidebar the guest asked for.
    init(pnode: PatchedNode, send: @escaping (String, String) -> Void) {
        self.pnode = pnode
        self.send = send
        _visibility = State(initialValue: Self.visibility(Self.param("visibility", of: pnode)))
        _compactColumn = State(initialValue: Self.compact(Self.param("compact", of: pnode)))
        _appliedTick = State(initialValue: Self.param("compactTick", of: pnode))
    }

    private static func param(_ key: String, of pnode: PatchedNode) -> String? {
        for kv in pnode.flat.params where kv.key == key { return kv.value }
        return nil
    }

    private func param(_ key: String) -> String? { Self.param(key, of: pnode) }

    private var requestedVisibility: NavigationSplitViewVisibility { Self.visibility(param("visibility")) }

    private static func visibility(_ name: String?) -> NavigationSplitViewVisibility {
        switch name {
        case "all": return .all
        case "doubleColumn": return .doubleColumn
        case "detailOnly": return .detailOnly
        default: return .automatic
        }
    }

    private var requestedCompact: String { Self.compact(param("compact")) }

    private static func compact(_ name: String?) -> String {
        switch name {
        case "content": return "content"
        case "detail": return "detail"
        default: return "sidebar"
        }
    }

    private static func rank(_ column: String) -> Int {
        column == "detail" ? 2 : column == "content" ? 1 : 0
    }

    /// The native split moving the phone's column (the back button, the
    /// edge swipe): the guest hears where it went, and ":back" when it went
    /// back, which clears the selections past it.
    @available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
    private var compactBinding: Binding<NavigationSplitViewColumn> {
        Binding(
            get: { compactColumn == "detail" ? .detail : compactColumn == "content" ? .content : .sidebar },
            set: { column in
                let name = column == .detail ? "detail" : column == .content ? "content" : "sidebar"
                let previous = compactColumn
                compactColumn = name
                guard name != previous, let edit = pnode.flat.edit else { return }
                let back = Self.rank(name) < Self.rank(previous)
                send(edit, "compact:" + name + (back ? ":back" : ""))
            })
    }

    var body: some View {
        split
            .modifier(SplitStyleModifier(style: param("style")))
            .onAppear {
                visibility = requestedVisibility
                compactColumn = requestedCompact
                appliedTick = param("compactTick")
            }
            .onChange(of: param("visibility")) { value in visibility = Self.visibility(value) }
            // The request as one value ("<tick>|<column>"), read from what
            // onChange is handed: the closure's own view may be the one
            // before the change.
            .onChange(of: compactRequest) { request in
                let parts = request.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 2, parts[0] != appliedTick ?? "" else { return }
                appliedTick = parts[0]
                compactColumn = parts[1]
            }
    }

    private var compactRequest: String { (param("compactTick") ?? "") + "|" + requestedCompact }

    /// The visibility is bound only for an app that binds one: bound to
    /// `.automatic`, an iPad held upright opens with its sidebar hidden,
    /// where one that binds nothing opens with it shown.
    @ViewBuilder private var split: some View {
        let bound = param("visibility") != nil
        if #available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *) {
            if param("columns") == "2" {
                if bound {
                    NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: compactBinding) {
                        sidebar
                    } detail: {
                        detail(1)
                    }
                } else {
                    NavigationSplitView(preferredCompactColumn: compactBinding) {
                        sidebar
                    } detail: {
                        detail(1)
                    }
                }
            } else if bound {
                NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: compactBinding) {
                    sidebar
                } content: {
                    column(1)
                } detail: {
                    detail(2)
                }
            } else {
                NavigationSplitView(preferredCompactColumn: compactBinding) {
                    sidebar
                } content: {
                    column(1)
                } detail: {
                    detail(2)
                }
            }
        } else {
            // iOS 16: no preferred compact column; a phone's split opens the
            // detail when the sidebar's (native) List selection changes.
            if param("columns") == "2" {
                if bound {
                    NavigationSplitView(columnVisibility: $visibility) {
                        sidebar
                    } detail: {
                        detail(1)
                    }
                } else {
                    NavigationSplitView {
                        sidebar
                    } detail: {
                        detail(1)
                    }
                }
            } else if bound {
                NavigationSplitView(columnVisibility: $visibility) {
                    sidebar
                } content: {
                    column(1)
                } detail: {
                    detail(2)
                }
            } else {
                NavigationSplitView {
                    sidebar
                } content: {
                    column(1)
                } detail: {
                    detail(2)
                }
            }
        }
    }

    /// The sidebar column; `.toolbar(removing: .sidebarToggle)` when the
    /// guest removed it (the sidebar stays put).
    @ViewBuilder private var sidebar: some View {
        // Column widths are applied where the app put them (colWidth).
        let base = column(0)
        if param("sidebarToggle") == "0", #available(iOS 17.0, macOS 14.0, *) {
            base.toolbar(removing: .sidebarToggle)
        } else {
            base
        }
    }

    @ViewBuilder private func column(_ index: Int) -> some View {
        if pnode.children.count > index {
            NodeView(pnode: pnode.children[index], send: send)
        } else {
            Color.clear
        }
    }

    /// The detail column; with nothing chosen on a phone it is not shown.
    @ViewBuilder private func detail(_ index: Int) -> some View {
        column(index)
    }
}

/// `.navigationSplitViewColumnWidth` from the guest (`<column>Width`, the
/// ideal, with `<column>WidthMin` / `WidthMax` when it gave bounds), else the
/// fallback (min, ideal).
@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *)
struct ColumnWidthModifier: ViewModifier {
    let ideal: Double?
    let min: Double?
    let max: Double?
    let fallback: (CGFloat, CGFloat)?

    init(_ node: PatchedNode, column: String, fallback: (CGFloat, CGFloat)?) {
        func param(_ key: String) -> Double? {
            for kv in node.flat.params where kv.key == key { return Double(kv.value) }
            return nil
        }
        ideal = param(column + "Width")
        min = param(column + "WidthMin")
        max = param(column + "WidthMax")
        self.fallback = fallback
    }

    func body(content: Content) -> some View {
        if let ideal, min != nil || max != nil {
            content.navigationSplitViewColumnWidth(min: min.map { CGFloat($0) }, ideal: CGFloat(ideal), max: max.map { CGFloat($0) })
        } else if let ideal {
            content.navigationSplitViewColumnWidth(CGFloat(ideal))
        } else if let fallback {
            content.navigationSplitViewColumnWidth(min: fallback.0, ideal: fallback.1)
        } else {
            content
        }
    }
}

/// `.navigationSplitViewStyle` from the guest ("balanced",
/// "prominentDetail"; absent: automatic).
@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *)
struct SplitStyleModifier: ViewModifier {
    let style: String?

    func body(content: Content) -> some View {
        switch style {
        case "balanced": content.navigationSplitViewStyle(.balanced)
        case "prominentDetail": content.navigationSplitViewStyle(.prominentDetail)
        default: content
        }
    }
}

/// The serialized navigation bar rendered with native SwiftUI components:
/// back chevron, inline title, and the screen's toolbar items
/// (`ToolbarItem(placement:)` — newline-joined `leading`/`trailingItems`
/// params, with the legacy single `trailing` as fallback).
struct NavBarBody: View {
    let node: IsoFlat_Node
    let send: (String, String) -> Void

    var body: some View {
        let leading = items("leading")
        var trailing = items("trailingItems")
        // A legacy single-trailing bundle (no item lists) gets the old
        // "trailing" event its dispatcher understands.
        var legacySingle = false
        if trailing.isEmpty, let legacy = param("trailing"), !legacy.isEmpty {
            trailing = [legacy]
            legacySingle = true
        }
        return HStack(spacing: 10) {
            if param("back") == "1" {
                Button {
                    if let edit = node.edit { send(edit, "back") }
                } label: {
                    Image(systemName: "chevron.left").font(.system(size: 16, weight: .semibold))
                }
                .buttonStyle(.plain)
            }
            ForEach(leading.indices, id: \.self) { index in
                Button(leading[index]) {
                    if let edit = node.edit { send(edit, "leading:\(index)") }
                }
                .disabled(flag("leadingDisabled", index))
            }
            Text(param("title") ?? "").font(.system(size: 16, weight: .bold))
            Spacer()
            ForEach(trailing.indices, id: \.self) { index in
                Button(trailing[index]) {
                    if let edit = node.edit {
                        send(edit, legacySingle ? "trailing" : "trailingItem:\(index)")
                    }
                }
                .disabled(flag("trailingDisabled", index))
            }
        }
        .padding(.horizontal, 12)
    }

    private func param(_ key: String) -> String? {
        for kv in node.params where kv.key == key { return kv.value }
        return nil
    }

    /// Item `index` of a per-item "1"/"0" list is "1".
    private func flag(_ key: String, _ index: Int) -> Bool {
        let values = (param(key) ?? "").components(separatedBy: "\n")
        return index < values.count && values[index] == "1"
    }

    private func items(_ key: String) -> [String] {
        (param(key) ?? "").split(separator: "\n").map(String.init)
    }
}

struct TabBarBody: View {
    let node: IsoFlat_Node
    let send: (String, String) -> Void

    var body: some View {
        let count = countParam
        let selected = Int(node.v ?? "0") ?? 0
        HStack {
            ForEach(0..<max(count, 1), id: \.self) { index in
                Button {
                    if let edit = node.edit { send(edit, String(index)) }
                } label: {
                    Text(param("label\(index)") ?? "")
                        .font(.system(size: 12))
                        .modifier(TabBarBadge(words: param("badge\(index)")))
                        .foregroundColor(index == selected ? .accentColor : .secondary)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var countParam: Int {
        Int(param("count") ?? "0") ?? 0
    }

    private func param(_ key: String) -> String? {
        for kv in node.params where kv.key == key { return kv.value }
        return nil
    }
}

/// A badge at the corner of a tab's name in the bar drawn here.
struct TabBarBadge: ViewModifier {
    let words: String?

    func body(content: Content) -> some View {
        content.overlay(alignment: .topTrailing) {
            if let words, !words.isEmpty {
                Text(words)
                    .font(.system(size: 11))
                    .foregroundColor(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 16, minHeight: 16)
                    .background(Capsule().fill(Color.red))
                    .fixedSize()
                    .offset(x: 16, y: -8)
            }
        }
    }
}

/// The guest's date picker: its date and time as the guest's wall clock
/// (yyyy-MM-dd, HH:mm, in its own time zone), shown and sent back in one
/// fixed zone so they come back as they went out, whatever the host's.
struct NativeDatePicker: View {
    let title: String
    let date: String
    let time: String
    let components: String
    /// A range's ends: a day, and its time where that day is the one shown.
    let first: (day: String, time: String?)?
    let last: (day: String, time: String?)?
    let onChange: (String) -> Void

    private static let wallClock = TimeZone(identifier: "UTC")!

    var body: some View {
        picker.environment(\.timeZone, Self.wallClock)
    }

    @ViewBuilder private var picker: some View {
        let selection = Binding(get: { parse() }, set: { onChange(format($0)) })
        let from = first.flatMap { formatter().date(from: "\($0.day)T\($0.time ?? "00:00")") }
        let through = last.flatMap { formatter().date(from: "\($0.day)T\($0.time ?? "23:59")") }
        // (A feature's ends may be in the wrong order, which no range is.)
        if let from, let through {
            DatePicker(title, selection: selection, in: from...max(from, through), displayedComponents: shown)
        } else if let from {
            DatePicker(title, selection: selection, in: from..., displayedComponents: shown)
        } else if let through {
            DatePicker(title, selection: selection, in: ...through, displayedComponents: shown)
        } else {
            DatePicker(title, selection: selection, displayedComponents: shown)
        }
    }

    private var shown: DatePickerComponents {
        var shown: DatePickerComponents = []
        let parts = components.split(separator: ",")
        if parts.contains("date") { shown.insert(.date) }
        if parts.contains("time") { shown.insert(.hourAndMinute) }
        return shown.isEmpty ? .date : shown
    }

    private func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        formatter.timeZone = Self.wallClock
        return formatter
    }

    private func parse() -> Date {
        formatter().date(from: "\(date)T\(time.isEmpty ? "00:00" : time)") ?? Date()
    }

    private func format(_ value: Date) -> String {
        formatter().string(from: value)
    }
}

// MARK: - Presentations

struct PresentationBody: View {
    let pnode: PatchedNode
    let send: (String, String) -> Void

    var node: IsoFlat_Node { pnode.flat }

    var body: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture {
                    if let dismiss = node.dismiss { send(dismiss, "") }
                }
            VStack(spacing: 10) {
                if let title = node.title, !title.isEmpty {
                    Text(title).font(.headline)
                }
                if let message = node.message, !message.isEmpty {
                    Text(message).font(.subheadline).foregroundColor(.secondary)
                }
                if !pnode.children.isEmpty {
                    NodeView(pnode: pnode.children[0], send: send)
                }
            }
            .padding(20)
            .background(RoundedRectangle(cornerRadius: 14).fill(.background))
            .shadow(radius: 24)
            .padding(40)
        }
    }
}

// MARK: - Shared decorations

/// A node's modifiers, in this order: its own (padding, frames, fills,
/// clips), its opacity, its shadow and tap and row actions, its transforms,
/// then the rest (gestures, identity, accessibility). The opacity and the
/// transforms are its layer's (`NodeLayer`), each read in a modifier of its
/// own, so an op that only moves, scales, turns or fades the node
/// re-evaluates those modifiers alone: not the node's body, not this.
struct Decorations: ViewModifier {
    let node: IsoFlat_Node
    let layer: NodeLayer
    let send: (String, String) -> Void

    func body(content: Content) -> some View {
        let shape = NodeLayer.Shape(node)
        // The parts a node has none of are left out, not applied empty: each
        // is views of SwiftUI's own (an `AnyView` and what is in it), and a
        // move or a fade marks every view below the moved one. Which parts
        // a node has changes only with its attributes, as the modifiers in
        // them did.
        content
            .modifier(OwnDecorations(node: node, send: send))
            // Always applied, at 1 when the guest sent none: a value that comes
            // and goes (a fade in, a row revealed) must not change what wraps
            // the view, or SwiftUI takes it for another view and builds it anew
            // — a list losing its scroll, a field its focus.
            .modifier(LayerOpacity(layer: layer))
            .modifier(IfApplies(TapDecorations(node: node, send: send), TapDecorations.applies(to: node)))
            // Visual transforms (`.rotationEffect`, `.scaleEffect`, `.offset`):
            // the guest ships the animator's per-frame values, so these are
            // plain modifiers here, on the views whose app code has them ("fx",
            // whatever their values now: one view while they animate) and on no
            // other. Identity ones everywhere moved views half a pixel's rounding
            // the other way from the app's own (a centred text 1 px lower).
            .modifier(IfApplies(LayerTransform(layer: layer, shape: shape), shape.rotation || shape.scale || shape.offset))
            .modifier(IfApplies(OuterDecorations(node: node, send: send), OuterDecorations.applies(to: node)))
    }
}

/// A modifier where it applies, else the content as it is.
struct IfApplies<Modifier: ViewModifier>: ViewModifier {
    let modifier: Modifier
    let applies: Bool

    init(_ modifier: Modifier, _ applies: Bool) {
        self.modifier = modifier
        self.applies = applies
    }

    @ViewBuilder func body(content: Content) -> some View {
        if applies { content.modifier(modifier) } else { content }
    }
}

/// A node's own modifiers, inside its opacity.
struct OwnDecorations: ViewModifier, NodeDecorating {
    let node: IsoFlat_Node
    let send: (String, String) -> Void

    func body(content: Content) -> some View {
        var view = AnyView(content)
        // A Button's padding, fill, corners and tap are the system button's
        // own (its style draws them, its action is the tap).
        let isButton = paramValue("button") != nil || paramValue("share") != nil
        // A composite drawn as the system's control has the control's own
        // insets, not the composite's padding.
        let drawnNative = paramValue("native") == "unavailable"
        if !isButton, !drawnNative, let padding = paddingInsets {
            view = AnyView(view.padding(padding))
        }
        // A fixed frame positions content by the frame's alignment too
        // (`.frame(width:height:alignment: .top)` pins content to the top).
        if node.width != nil || node.height != nil {
            view = AnyView(view.frame(
                width: node.width.map { CGFloat($0) },
                height: node.height.map { CGFloat($0) },
                alignment: frameAlignment))
        }
        // Grow flags become greedy frames — EXCEPT on spacers: a SwiftUI
        // Spacer already absorbs leftover space, and a maxWidth frame would
        // make it compete with siblings for their ideal width (an HStack's
        // Text then wraps despite room; the serializer's grow flag is for
        // the reimplementation's own layout engine). A Divider finds its own
        // way too, by the stack it is in.
        let isDivider = node.kind == .divider
        if let x = paramValue("posX").flatMap(Double.init), let y = paramValue("posY").flatMap(Double.init) {
            // `.position`: SwiftUI's own (it claims the proposed area itself).
            view = AnyView(view.position(x: CGFloat(x), y: CGFloat(y)))
        } else if node.kind != .spacer {
            // Finite bounds (`.frame(minWidth:maxWidth:…)`) ride the params.
            let minW = paramValue("minW").flatMap(Double.init).map { CGFloat($0) }
            let maxW = paramValue("maxW").flatMap(Double.init).map { CGFloat($0) }
            let minH = paramValue("minH").flatMap(Double.init).map { CGFloat($0) }
            let maxH = paramValue("maxH").flatMap(Double.init).map { CGFloat($0) }
            // A cap stands over greediness: a `.frame(maxWidth: 720)` round
            // greedy content (a transcript's rows, a composer) is the lesser
            // of 720 and what it is offered, as in SwiftUI, not the whole
            // width (an iPhone held sideways lost its chat column's cap).
            let fillsWidth = maxW == nil && (node.expandW || node.growW && !isDivider)
            let fillsHeight = maxH == nil && (node.expandH || node.growH && !isDivider)
            // Greedy by nature or for what is in it (a page, a stack): no
            // frame of the app's, which is a box's.
            let framed = node.kind == .box
            let passesWidth = fillsWidth && !(framed && node.expandW) && minW == nil
            let passesHeight = fillsHeight && !(framed && node.expandH) && minH == nil
            if passesWidth || passesHeight {
                view = AnyView(view.modifier(Filling(width: passesWidth, height: passesHeight, alignment: frameAlignment)))
            }
            if maxW != nil || fillsWidth && !passesWidth {
                view = AnyView(view.frame(minWidth: minW, maxWidth: maxW ?? .infinity, alignment: frameAlignment))
            } else if !passesWidth, minW != nil {
                view = AnyView(view.frame(minWidth: minW, alignment: frameAlignment))
            }
            if maxH != nil || fillsHeight && !passesHeight {
                view = AnyView(view.frame(minHeight: minH, maxHeight: maxH ?? .infinity, alignment: frameAlignment))
            } else if !passesHeight, minH != nil {
                view = AnyView(view.frame(minHeight: minH, alignment: frameAlignment))
            }
        }
        if let tint = paramValue("tintName").flatMap(hostSystemColor) ?? paramValue("tint").flatMap(colorFromHex) {
            view = AnyView(view.tint(tint))
        }
        if paramValue("clip") == "1" {
            view = AnyView(view.clipped())
        }
        if let fixed = paramValue("fixed") {
            view = AnyView(view.fixedSize(horizontal: fixed.contains("h"), vertical: fixed.contains("v")))
        }
        if let ratio = paramValue("aspect").flatMap(Double.init) {
            view = AnyView(view.aspectRatio(CGFloat(ratio), contentMode: paramValue("aspectMode") == "fill" ? .fill : .fit))
        }
        if !isButton, node.kind != .shape, node.kind != .gradient {
            let outerClip = paramValue("radiusOf") == "outer"
            let fillRadius = outerClip ? 0 : CGFloat(node.radius ?? 0)
            // A material's fill is drawn by its layer (the guest sends it as
            // both); only plain fills land on the node.
            if let gradient = node.gradient, node.kind != .gradient, MaterialFill(json: gradient) == nil,
               let paint = gradientPaint(gradient) {
                view = AnyView(view.background(
                    RoundedRectangle(cornerRadius: fillRadius).fill(paint)
                        .ignoresSafeArea(edges: node.backgroundEdges)))
            } else if let bg = node.bg, paramValue("native") != "groupbox" {
                // NativeGroupBox supplies its own background. The one on
                // its node belongs to the fallback for drawing hosts.
                view = AnyView(view.background(
                    RoundedRectangle(cornerRadius: fillRadius)
                        .fill(paramValue("bgName").flatMap(hostSystemColor) ?? swiftColor(bg))
                        .ignoresSafeArea(edges: node.backgroundEdges)))
            }
            // A background owns its radius. A shadow wrapper borrows
            // one for drawing hosts. Neither asks SwiftUI to clip the
            // content again before drawing the shadow.
            let radiusRole = paramValue("radiusOf")
            if let radius = node.radius, radius > 0, radiusRole != "bg", radiusRole != "shadow", !outerClip {
                if paramValue("clipShape") == "circle" {
                    view = AnyView(view.clipShape(Circle()))
                } else {
                    view = AnyView(view.clipShape(RoundedRectangle(cornerRadius: CGFloat(radius))))
                }
            }
        }
        // `.blur(radius:)`.
        if let radius = paramValue("blur").flatMap(Double.init) {
            view = AnyView(view.blur(radius: CGFloat(radius)))
        }
        return view
    }
}

/// Between the opacity and the transforms: the shadow, the tap, the row
/// actions.
struct TapDecorations: ViewModifier, NodeDecorating {
    let node: IsoFlat_Node
    let send: (String, String) -> Void

    /// Whether the node has any of these.
    static func applies(to node: IsoFlat_Node) -> Bool {
        node.shadow != nil || node.tap != nil
            || node.params.contains { $0.key == "swipe" || $0.key == "ctxmenu" }
    }

    func body(content: Content) -> some View {
        var view = AnyView(content)
        let isButton = paramValue("button") != nil || paramValue("share") != nil
        if let shadow = node.shadow {
            view = AnyView(view.shadow(
                color: swiftColor(shadow.color),
                radius: CGFloat(shadow.radius),
                x: CGFloat(shadow.x),
                y: CGFloat(shadow.y)))
        }
        if !isButton, let tap = node.tap {
            IsomerTreeBenchHook.lastTapID = tap
            let count = Int(paramValue("tapCount") ?? "") ?? 1
            if let space = paramValue("tapAt"), #available(iOS 16.0, macOS 13.0, *) {
                // A tap that is told where it was.
                view = AnyView(view.contentShape(Rectangle()).gesture(
                    SpatialTapGesture(count: count, coordinateSpace: space == "global" ? CoordinateSpace.global : .local)
                        .onEnded { value in
                            IsomerTreeBenchHook.onTapReceived?()
                            send(tap, "\(value.location.x),\(value.location.y)")
                        }))
            } else if paramValue("pressable") == "1", count == 1 {
                // A button in an app's style: a real one, which a long press
                // presses too, and which is let go off it.
                let press = paramValue("press"), shown = view
                view = AnyView(Button {
                    IsomerTreeBenchHook.onTapReceived?()
                    send(tap, "")
                } label: {
                    shown
                }.buttonStyle(ReportedPressStyle { down in
                    if let press { send(press, down ? "1" : "0") }
                }).disabled(paramValue("disabled") == "1"))
            } else {
                view = AnyView(view.contentShape(Rectangle()).onTapGesture(count: count) {
                    IsomerTreeBenchHook.onTapReceived?()
                    send(tap, "")
                })
            }
        }
        // Row actions: `.swipeActions` (a list row's) and `.contextMenu`, the
        // system's own; the item's index goes back on the node's id.
        if let swipe = paramValue("swipe") {
            view = AnyView(view.modifier(SwipeActionsModifier(
                id: swipe, leading: RowAction.parse(paramValue("swipeLeading")),
                trailing: RowAction.parse(paramValue("swipeTrailing")),
                full: paramValue("swipeFull") == "1", send: send)))
        }
        if let menu = paramValue("ctxmenu") {
            let items = RowAction.parse(paramValue("ctxitems"))
            view = AnyView(view.contextMenu {
                MenuRows(items: items, layout: paramValue("ctxlayout")) { send(menu, items[$0].index) }
            })
        }
        return view
    }
}

/// The style of a button whose look the guest makes, press included: nothing
/// of its own, and the guest told of the press.
private struct ReportedPressStyle: ButtonStyle {
    let report: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
            .onChange(of: configuration.isPressed) { down in report(down) }
    }
}

/// Outside the transforms: the gestures, identity, accessibility, safe
/// area, popover, scheme and layout priority.
struct OuterDecorations: ViewModifier, NodeDecorating {
    // Global translation stays independent of a node moving under the finger.
    static func guestDrag(space: String?, minimum: String? = nil) -> DragGesture {
        DragGesture(minimumDistance: minimum == "0" ? 0 : 6, coordinateSpace: space == "global" ? .global : .local)
    }

    /// A drag's travel, then where it began if the guest asks ("dragAt").
    static func moved(_ value: DragGesture.Value, from: Bool) -> String {
        "\(value.translation.width),\(value.translation.height)"
            + (from ? ",\(value.startLocation.x),\(value.startLocation.y)" : "")
    }

    let node: IsoFlat_Node
    let send: (String, String) -> Void

    private static let keys: Set<String> = [
        "magnify", "colWidth", "vid", "a11yLabel", "a11yHint", "a11yValue", "a11yId", "a11yHidden", "a11yChildren",
        "a11yHeading", "safeArea", "popover", "scheme", "layoutPriority",
    ]

    /// Whether the node has any of these.
    static func applies(to node: IsoFlat_Node) -> Bool {
        node.drag != nil || node.params.contains { keys.contains($0.key) }
    }

    func body(content: Content) -> some View {
        var view = AnyView(content)
        // A guest DragGesture: report the running translation and the release
        // on the node's drag id; the guest's onChanged/onEnded run from them.
        if let drag = node.drag {
            let from = paramValue("dragAt") != nil
            view = AnyView(view.contentShape(Rectangle()).gesture(
                Self.guestDrag(space: paramValue("dragSpace"), minimum: paramValue("dragMin"))
                    .onChanged { value in send(drag, "changed:" + Self.moved(value, from: from)) }
                    .onEnded { value in send(drag, "ended:" + Self.moved(value, from: from)) }))
        }
        // A pinch (`MagnifyGesture`), alongside any drag.
        if let magnify = paramValue("magnify") {
            view = AnyView(view.simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in send(magnify, "changed:\(value)") }
                    .onEnded { value in send(magnify, "ended:\(value)") }))
        }
        if let ideal = paramValue("colWidth").flatMap(Double.init), #available(iOS 16.0, macOS 13.0, *) {
            let min = paramValue("colWidthMin").flatMap(Double.init).map { CGFloat($0) }
            let max = paramValue("colWidthMax").flatMap(Double.init).map { CGFloat($0) }
            view = min == nil && max == nil
                ? AnyView(view.navigationSplitViewColumnWidth(CGFloat(ideal)))
                : AnyView(view.navigationSplitViewColumnWidth(min: min, ideal: CGFloat(ideal), max: max))
        }
        if let vid = paramValue("vid") { view = AnyView(view.id(vid)) }
        if let label = paramValue("a11yLabel") { view = AnyView(view.accessibilityLabel(label)) }
        if let hint = paramValue("a11yHint") { view = AnyView(view.accessibilityHint(hint)) }
        if let value = paramValue("a11yValue") { view = AnyView(view.accessibilityValue(value)) }
        if let id = paramValue("a11yId") { view = AnyView(view.accessibilityIdentifier(id)) }
        if paramValue("a11yHidden") == "1" { view = AnyView(view.accessibilityHidden(true)) }
        if let level = paramValue("a11yHeading").flatMap(UInt.init).flatMap(AccessibilityHeadingLevel.init) {
            view = AnyView(view.accessibilityAddTraits(.isHeader).accessibilityHeading(level))
        }
        switch paramValue("a11yChildren") {
        case "combine": view = AnyView(view.accessibilityElement(children: .combine))
        case "ignore": view = AnyView(view.accessibilityElement(children: .ignore))
        case "contain": view = AnyView(view.accessibilityElement(children: .contain))
        default: break
        }
        if paramValue("safeArea") == "ignore" {
            // The wire carries container edges. A keyboard-only request
            // has no container edges, so it must leave the bars alone.
            let edges = IsoFlat_Node.edges(paramValue("safeEdges")) ?? .all
            view = AnyView(view.ignoresSafeArea(edges.isEmpty ? .keyboard : .all, edges: edges.isEmpty ? .all : edges))
        }
        if let popover = paramValue("popover") {
            view = AnyView(view.modifier(AnchoredPopover(id: popover, send: send)))
        }
        // `.environment(\.colorScheme, …)` in the app: the subtree's
        // scheme, so the system's colours by name resolve in it.
        switch paramValue("scheme") {
        case "dark": view = AnyView(view.environment(\.colorScheme, .dark))
        case "light": view = AnyView(view.environment(\.colorScheme, .light))
        default: break
        }
        // `.layoutPriority`: what its stack gives it first, so outermost.
        if let priority = paramValue("layoutPriority").flatMap(Double.init) {
            view = AnyView(view.layoutPriority(priority))
        }
        return view
    }
}

/// The node's opacity, from its layer: always applied, so a fade that
/// comes and goes changes no structure.
struct LayerOpacity: ViewModifier {
    let layer: NodeLayer

    func body(content: Content) -> some View {
        content.opacity(layer.opacity)
    }
}

/// The node's `.rotationEffect`, `.scaleEffect` and `.offset` (in that
/// order), from its layer, each where its shape has it.
struct LayerTransform: ViewModifier {
    let layer: NodeLayer
    let shape: NodeLayer.Shape

    func body(content: Content) -> some View {
        content
            .modifier(RotationIf(angle: shape.rotation ? .radians(layer.rotation) : nil))
            .modifier(ScaleIf(scale: shape.scale ? CGFloat(layer.scale) : nil))
            .modifier(OffsetIf(offset: shape.offset ? CGSize(width: layer.offsetX, height: layer.offsetY) : nil))
    }
}

private struct RotationIf: ViewModifier {
    let angle: Angle?

    @ViewBuilder func body(content: Content) -> some View {
        if let angle { content.rotationEffect(angle) } else { content }
    }
}

private struct ScaleIf: ViewModifier {
    let scale: CGFloat?

    @ViewBuilder func body(content: Content) -> some View {
        if let scale { content.scaleEffect(scale) } else { content }
    }
}

private struct OffsetIf: ViewModifier {
    let offset: CGSize?

    @ViewBuilder func body(content: Content) -> some View {
        if let offset { content.offset(offset) } else { content }
    }
}

/// What the decorations read of their node.
protocol NodeDecorating {
    var node: IsoFlat_Node { get }
}

private extension IsoFlat_Node {
    // Match TreeEncoder's defaults when it leaves out the mask. A
    // rectangular style reaches all edges. A rounded card stays inset.
    var backgroundEdges: Edge.Set {
        let value = params.first { $0.key == "bgEdges" }?.value
        return Self.edges(value) ?? ((radius ?? 0) > 0 ? [] : .all)
    }

    static func edges(_ value: String?) -> Edge.Set? {
        guard let value, let bits = Edge.Set.RawValue(value) else { return nil }
        return Edge.Set(rawValue: bits).intersection(.all)
    }
}

extension NodeDecorating {
    fileprivate func paramValue(_ key: String) -> String? {
        for kv in node.params where kv.key == key { return kv.value }
        return nil
    }

    fileprivate var frameAlignment: Alignment {
        let horizontal: HorizontalAlignment
        switch node.alignH {
        case .start: horizontal = .leading
        case .end: horizontal = .trailing
        default: horizontal = .center
        }
        let vertical: VerticalAlignment
        switch node.alignV {
        case .start: vertical = .top
        case .end: vertical = .bottom
        default: vertical = .center
        }
        return Alignment(horizontal: horizontal, vertical: vertical)
    }

    fileprivate var paddingInsets: EdgeInsets? {
        guard node.padding.count == 4 else { return nil }
        return EdgeInsets(
            top: CGFloat(node.padding[0]),
            leading: CGFloat(node.padding[1]),
            bottom: CGFloat(node.padding[2]),
            trailing: CGFloat(node.padding[3]))
    }
}

// MARK: - Small helpers

/// Whether an SF Symbol name resolves on this OS.
func symbolExists(_ name: String) -> Bool {
    #if canImport(UIKit)
    return UIImage(systemName: name) != nil
    #elseif canImport(AppKit)
    return NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
    #else
    return false
    #endif
}

/// "#rrggbbaa" → Color.
func colorFromHex(_ hex: String) -> Color? {
    var text = Substring(hex)
    if text.hasPrefix("#") { text = text.dropFirst() }
    guard text.count == 8, let value = UInt64(text, radix: 16) else { return nil }
    return Color(
        red: Double((value >> 24) & 0xFF) / 255, green: Double((value >> 16) & 0xFF) / 255,
        blue: Double((value >> 8) & 0xFF) / 255, opacity: Double(value & 0xFF) / 255)
}

func swiftColor(_ value: IsoFlat_ColorRGBA) -> Color {
    Color(
        red: Double(value.r), green: Double(value.g), blue: Double(value.b),
        opacity: Double(value.a))
}

/// The guest's weight (100...900, CSS's scale: ultraLight 100 to black
/// 900) as the system's, each of the nine its own.
func flatFontWeight(_ weight: Int32) -> Font.Weight {
    switch weight {
    case ..<150: return .ultraLight
    case ..<250: return .thin
    case ..<350: return .light
    case ..<450: return .regular
    case ..<550: return .medium
    case ..<650: return .semibold
    case ..<750: return .bold
    case ..<850: return .heavy
    default: return .black
    }
}


/// Benchmark hook (the iOS wasm cell; see apple/libraries/bench): the id of
/// the most recently built tap-able node, so the harness can inject the same
/// event a tap would send. One assignment per build; dormant otherwise.
public enum IsomerTreeBenchHook {
    nonisolated(unsafe) public static var lastTapID: String?
    /// Fires at each tree body evaluation (see TapCounterBenchBridge.bodyTick).
    nonisolated(unsafe) public static var bodyTick: (() -> Void)?
    /// Fires the instant a real tap gesture is received (the UIEvent →
    /// handler edge), BEFORE the reactor event is sent — the signpost-begin
    /// point for the interaction benchmark (see apple/libraries/bench).
    nonisolated(unsafe) public static var onTapReceived: (() -> Void)?
}


// MARK: - Remote images

#if canImport(UIKit)
import UIKit
typealias TreePlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit
typealias TreePlatformImage = NSImage
#endif

/// Process-wide cache + in-flight dedupe for remote image bytes, keyed by
/// URL. SwiftUI's `AsyncImage` restarts (and can strand on its placeholder)
/// whenever the hosting view is re-created mid-download — which the tree
/// renderer does on every patch that touches the row (a detail page's second
/// fetch landing, a list re-diff). Loads here outlive the views: a re-created
/// row joins the in-flight task and gets the cached image on the next pass.
final class RemoteImageStore: @unchecked Sendable {
    static let shared = RemoteImageStore()
    private let cache = NSCache<NSURL, TreePlatformImage>()
    private var inflight: [URL: Task<TreePlatformImage?, Never>] = [:]
    private let lock = NSLock()

    func cached(_ url: URL) -> TreePlatformImage? { cache.object(forKey: url as NSURL) }

    func image(for url: URL) async -> TreePlatformImage? {
        if let hit = cached(url) { return hit }
        lock.lock()
        let task: Task<TreePlatformImage?, Never>
        if let running = inflight[url] {
            task = running
        } else {
            task = Task.detached(priority: .userInitiated) { [cache] in
                // Two attempts: transient failures (a dropped cellular
                // connection mid-body) otherwise strand the placeholder.
                for attempt in 0..<2 {
                    do {
                        var request = URLRequest(url: url)
                        request.cachePolicy = .returnCacheDataElseLoad
                        let (data, response) = try await URLSession.shared.data(for: request)
                        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                            throw URLError(.badServerResponse)
                        }
                        if let image = TreePlatformImage(data: data) {
                            cache.setObject(image, forKey: url as NSURL)
                            return image
                        }
                        NSLog("[tree-image] undecodable image at %@ (%d bytes)", url.absoluteString, data.count)
                        return nil
                    } catch {
                        NSLog("[tree-image] attempt %d failed for %@: %@", attempt + 1, url.absoluteString, String(describing: error))
                        if attempt == 0 { try? await Task.sleep(nanoseconds: 800_000_000) }
                    }
                }
                return nil
            }
            inflight[url] = task
        }
        lock.unlock()
        let result = await task.value
        lock.lock()
        inflight[url] = nil
        lock.unlock()
        return result
    }
}

#if !canImport(UIKit)
/// A picture as large as its pixels, `perPoint` of them to a point, whatever
/// dots an inch its file names, as SwiftUI's `AsyncImage` counts on a Mac
/// (`NSImage.size` follows the dots: a file at 144 is half as large). A vector
/// picture has no pixels and keeps its size.
package func sizedByPixels(_ image: NSImage, perPoint: CGFloat) -> NSImage {
    let bitmap = image.representations.max { $0.pixelsWide < $1.pixelsWide }
    let pixels = bitmap.flatMap { $0.pixelsWide > 0 ? NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) : nil } ?? image.size
    let size = NSSize(width: pixels.width / perPoint, height: pixels.height / perPoint)
    guard size != image.size, let copy = image.copy() as? NSImage else { return image }
    copy.size = size
    return copy
}
#endif

/// How the app sized a picture, done again with SwiftUI's own modifiers: as it
/// is, `.resizable()`, and that `.scaledToFit()` or `.scaledToFill()`.
struct PictureScaling {
    let resizable: Bool, fit: Bool, stretch: Bool
    /// The picture's pixels to a point.
    let perPoint: CGFloat

    func scaled(_ image: TreePlatformImage) -> TreePlatformImage {
        guard perPoint > 0 else { return image }
        #if canImport(UIKit)
        guard perPoint != 1 else { return image }
        return image.cgImage.map { UIImage(cgImage: $0, scale: perPoint, orientation: image.imageOrientation) } ?? image
        #else
        return sizedByPixels(image, perPoint: perPoint)
        #endif
    }

    @ViewBuilder func apply(_ image: Image, pixelated: Bool) -> some View {
        let smoothed = image.interpolation(pixelated ? .none : .medium)
        if !resizable {
            smoothed
        } else if stretch {
            smoothed.resizable()
        } else {
            smoothed.resizable().aspectRatio(contentMode: fit ? .fit : .fill)
        }
    }
}

/// A remote image node: cached bytes render immediately; otherwise the
/// placeholder shows while the shared store loads (surviving re-creation).
struct RemoteImageView: View {
    let url: URL
    /// (Its own size is its pixels over their scale, as `AsyncImage`'s is.)
    let scaling: PictureScaling
    var pixelated = false
    @State private var loaded: TreePlatformImage?

    private var image: TreePlatformImage? { loaded ?? RemoteImageStore.shared.cached(url) }

    var body: some View {
        Group {
            if let image {
                #if canImport(UIKit)
                let picture = Image(uiImage: scaling.scaled(image))
                #else
                let picture = Image(nsImage: scaling.scaled(image))
                #endif
                scaling.apply(picture, pixelated: pixelated)
            } else {
                Color(white: 0.5, opacity: 0.08)
            }
        }
        // Keyed on the URL so a node whose source changes (an AsyncImage
        // swapped to another picture) reloads instead of keeping its first
        // image; the cache answers repeats without a flash.
        .task(id: url) {
            if let hit = RemoteImageStore.shared.cached(url) {
                loaded = hit
                return
            }
            loaded = nil
            loaded = await RemoteImageStore.shared.image(for: url)
        }
    }
}


// MARK: - Text-input and scroll helpers

private func hostScrollTo(_ request: String?, proxy: ScrollViewProxy) {
    hostScrollTo(request, proxy: proxy) { $0 }
}

private func hostScrollTo<ID: Hashable>(_ request: String?, proxy: ScrollViewProxy, named id: (String) -> ID) {
    guard let request else { return }
    let parts = request.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
    guard let target = parts.first, !target.isEmpty else { return }
    let row = id(target)
    let anchor: UnitPoint?
    switch parts.count > 2 ? parts[2] : "auto" {
    case "top": anchor = .top
    case "bottom": anchor = .bottom
    case "center": anchor = .center
    default: anchor = nil
    }
    // Eased only when the app scrolled inside `withAnimation` ("a").
    if parts.count > 3, parts[3] == "a" {
        withAnimation { proxy.scrollTo(row, anchor: anchor) }
    } else {
        proxy.scrollTo(row, anchor: anchor)
    }
}

#if os(iOS)
private func hostKeyboardType(_ name: String) -> UIKeyboardType {
    switch name {
    case "asciiCapable": return .asciiCapable
    case "numbersAndPunctuation": return .numbersAndPunctuation
    case "URL": return .URL
    case "numberPad": return .numberPad
    case "phonePad": return .phonePad
    case "namePhonePad": return .namePhonePad
    case "emailAddress": return .emailAddress
    case "decimalPad": return .decimalPad
    case "twitter": return .twitter
    case "webSearch": return .webSearch
    case "asciiCapableNumberPad": return .asciiCapableNumberPad
    default: return .default
    }
}

private func hostAutocapitalization(_ name: String) -> TextInputAutocapitalization {
    switch name {
    case "never": return .never
    case "words": return .words
    case "characters": return .characters
    default: return .sentences
    }
}
#endif


// MARK: - Row actions

/// One row action on the wire: index, title, symbol, "d" when destructive,
/// tint ("#rrggbbaa"), "1" when disabled, the line under its title; fields record-separated, items
/// unit-separated.
struct RowAction: Identifiable {
    let index: String
    let title: String
    let subtitle: String
    let symbol: String
    let role: ButtonRole?
    let tint: Color?
    let disabled: Bool
    var id: String { index }
    @ViewBuilder var label: some View {
        MenuGroup.label(title, symbol)
        if !subtitle.isEmpty { Text(subtitle) }
    }

    static func parse(_ value: String?) -> [RowAction] {
        guard let value, !value.isEmpty else { return [] }
        return value.split(separator: "\u{1F}", omittingEmptySubsequences: false).map { item in
            let fields = item.split(separator: "\u{1E}", omittingEmptySubsequences: false).map(String.init)
            func field(_ i: Int) -> String { i < fields.count ? fields[i] : "" }
            return RowAction(index: field(0), title: field(1), subtitle: field(6), symbol: field(2), role: field(3) == "d" ? .destructive : nil,
                             tint: hostSystemColor(field(7)) ?? colorFromHex(field(4)), disabled: field(5) == "1")
        }
    }

    /// The action as the system's button: a `Label` when it has a symbol.
    func button(_ action: @escaping () -> Void) -> some View {
        tinted(Button(role: role, action: action) { label })
    }

    /// The control with the action's tint, if it has one, and disabled if it is.
    @ViewBuilder func tinted(_ control: some View) -> some View {
        if let tint {
            control.tint(tint).disabled(disabled)
        } else {
            control.disabled(disabled)
        }
    }
}

/// `.swipeActions` on a row, from both edges.
struct SwipeActionsModifier: ViewModifier {
    let id: String
    let leading: [RowAction]
    let trailing: [RowAction]
    let full: Bool
    let send: (String, String) -> Void

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading, allowsFullSwipe: full) {
                ForEach(leading) { item in item.button { send(id, item.index) } }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: full) {
                ForEach(trailing) { item in item.button { send(id, item.index) } }
            }
    }
}

// MARK: - Bottom bar

/// A screen's `.bottomBar` toolbar (the guest's column with a `bottomBar`
/// param: [content, the drawn bar]) as the system's own bottom toolbar —
/// on iOS 26 glass items floating over the content, the `.searchable` field
/// among them (`DefaultToolbarItem(kind: .search, placement: .bottomBar)`).
/// The drawn bar is the description: each item's tap, symbol and title (a
/// button), or its field (the search).
struct BottomBarBody: View {
    let pnode: PatchedNode
    let send: (String, String) -> Void

    var body: some View {
        let content = pnode.children.first.map { NodeView(pnode: $0, send: send) }
        #if os(iOS)
        if #available(iOS 26.0, *) {
            content.modifier(BottomToolbar(items: items, send: send))
        } else {
            content.modifier(LegacyBottomToolbar(items: items, send: send))
        }
        #else
        // No bottom toolbar here: the drawn bar, under the content.
        VStack(spacing: 0) {
            ForEach(0..<pnode.children.count, id: \.self) { index in
                NodeView(pnode: pnode.children[index], send: send)
            }
        }
        #endif
    }

    private var items: [BottomBarItem] {
        let kinds = (pnode.flat.params.first { $0.key == "bottomBar" }?.value ?? "").split(separator: "\n").map(String.init)
        // bar box → its row → the item views (none for a fixed spacer).
        let views = pnode.children.count > 1 ? (pnode.children[1].children.first?.children ?? []) : []
        var out: [BottomBarItem] = []
        var next = 0
        for kind in kinds {
            if kind == "fixed" { out.append(.fixedSpacer); continue }
            guard next < views.count else { break }
            let view = views[next]
            next += 1
            switch kind {
            case "flex": out.append(.flexibleSpacer)
            case "search":
                if let field = Self.first(in: view, where: { $0.flat.kind == .textfield }) {
                    out.append(.search(edit: field.flat.edit, value: field.flat.v ?? "", prompt: field.flat.placeholder ?? ""))
                }
            case "button":
                let tap = Self.first(in: view) { $0.flat.tap != nil }?.flat.tap
                let symbol = Self.first(in: view) { Self.param($0, "symbol") != nil }.flatMap { Self.param($0, "symbol") }
                let label = Self.first(in: view) { Self.param($0, "a11yLabel") != nil }.flatMap { Self.param($0, "a11yLabel") }
                let title = Self.first(in: view) { $0.flat.kind == .text && Self.param($0, "symbol") == nil }?.flat.v
                out.append(.button(tap: tap, title: label ?? title ?? "", symbol: symbol))
            default:
                out.append(.view(view))
            }
        }
        return out
    }

    static func param(_ node: PatchedNode, _ key: String) -> String? {
        for kv in node.flat.params where kv.key == key { return kv.value }
        return nil
    }

    static func first(in node: PatchedNode, where test: (PatchedNode) -> Bool) -> PatchedNode? {
        if test(node) { return node }
        for child in node.children {
            if let found = first(in: child, where: test) { return found }
        }
        return nil
    }
}

enum BottomBarItem {
    case search(edit: String?, value: String, prompt: String)
    case fixedSpacer
    case flexibleSpacer
    case button(tap: String?, title: String, symbol: String?)
    case view(PatchedNode)

    var search: (edit: String?, value: String, prompt: String)? {
        if case let .search(edit, value, prompt) = self { return (edit, value, prompt) }
        return nil
    }
}

#if os(iOS)
/// `.searchable` for the bar's field, when it has one.
struct BarSearchable: ViewModifier {
    let search: (edit: String?, value: String, prompt: String)?
    let send: (String, String) -> Void

    func body(content: Content) -> some View {
        if let search {
            EchoedText(value: search.value, send: { value in if let edit = search.edit { send(edit, value) } }) { text in
                content.searchable(text: text, prompt: search.prompt)
            }
        } else {
            content
        }
    }
}

@available(iOS 26.0, *)
struct BottomToolbar: ViewModifier {
    let items: [BottomBarItem]
    let send: (String, String) -> Void

    func body(content: Content) -> some View {
        content
            .modifier(BarSearchable(search: items.lazy.compactMap(\.search).first, send: send))
            .toolbar {
                item(0)
                item(1)
                item(2)
                item(3)
                item(4)
                item(5)
                item(6)
                item(7)
            }
    }

    @ToolbarContentBuilder private func item(_ index: Int) -> some ToolbarContent {
        if index < items.count {
            switch items[index] {
            case .search:
                DefaultToolbarItem(kind: .search, placement: .bottomBar)
            case .fixedSpacer:
                ToolbarSpacer(.fixed, placement: .bottomBar)
            case .flexibleSpacer:
                ToolbarSpacer(.flexible, placement: .bottomBar)
            case let .button(tap, title, symbol):
                ToolbarItem(placement: .bottomBar) {
                    BarButton(tap: tap, title: title, symbol: symbol, send: send)
                }
            case let .view(node):
                ToolbarItem(placement: .bottomBar) {
                    NodeView(pnode: node, send: send)
                }
            }
        }
    }
}

/// Before iOS 26: the search field in the navigation bar, the buttons in
/// the bottom toolbar.
struct LegacyBottomToolbar: ViewModifier {
    let items: [BottomBarItem]
    let send: (String, String) -> Void

    func body(content: Content) -> some View {
        content
            .modifier(BarSearchable(search: items.lazy.compactMap(\.search).first, send: send))
            .toolbar {
                ToolbarItemGroup(placement: .bottomBar) {
                    ForEach(0..<items.count, id: \.self) { index in
                        switch items[index] {
                        case .flexibleSpacer: Spacer()
                        case let .button(tap, title, symbol): BarButton(tap: tap, title: title, symbol: symbol, send: send)
                        case let .view(node): NodeView(pnode: node, send: send)
                        default: EmptyView()
                        }
                    }
                }
            }
    }
}

/// A bar button: the symbol (its title read out), or the title.
struct BarButton: View {
    let tap: String?
    let title: String
    let symbol: String?
    let send: (String, String) -> Void

    var body: some View {
        Button {
            if let tap { send(tap, "") }
        } label: {
            if let symbol, symbolExists(symbol) {
                Image(systemName: symbol)
            } else {
                Text(title)
            }
        }
        .accessibilityLabel(title)
    }
}
#endif


// MARK: - Buttons and text styles

/// A `Button` as the system's: its label (the box's content, without the
/// guest's drawing of the style), its style, size, shape and role; the
/// action is the node's tap.
struct NativeButtonBody: View {
    let pnode: PatchedNode
    let send: (String, String) -> Void

    private func param(_ key: String) -> String? {
        for kv in pnode.flat.params where kv.key == key { return kv.value }
        return nil
    }

    private var role: ButtonRole? {
        switch param("role") {
        case "destructive": return .destructive
        case "cancel": return .cancel
        default: return nil
        }
    }

    var body: some View {
        let label = pnode.children.filter { child in !child.flat.params.contains { $0.key == "layer" } }
        let contents = ForEach(0..<label.count, id: \.self) { index in
            NodeView(pnode: label[index], send: send)
        }
        Group {
            if let value = param("buttonToggle") {
                Toggle(isOn: Binding(
                    get: { value == "1" },
                    set: { next in
                        if next != (value == "1"), let tap = pnode.flat.tap { send(tap, "") }
                    }
                )) { contents }
                .toggleStyle(.button)
                .modifier(HostButtonStyle(name: param("toggleButtonStyle")))
            } else {
                Button(role: role) {
                    if let tap = pnode.flat.tap { send(tap, "") }
                } label: { contents }
                .modifier(HostButtonStyle(name: param("button")))
            }
        }
        .modifier(HostControlSize(name: param("controlSize")))
        .modifier(HostBorderShape(name: param("borderShape")))
        .disabled(param("disabled") == "1")
    }
}

struct HostButtonStyle: ViewModifier {
    let name: String?

    func body(content: Content) -> some View {
        switch name {
        case "plain": content.buttonStyle(.plain)
        case "borderless": content.buttonStyle(.borderless)
        case "bordered": content.buttonStyle(.bordered)
        case "borderedProminent": content.buttonStyle(.borderedProminent)
        case "glass":
            if #available(iOS 26.0, macOS 26.0, *) { content.buttonStyle(.glass) } else { content.buttonStyle(.bordered) }
        case "glassProminent":
            if #available(iOS 26.0, macOS 26.0, *) { content.buttonStyle(.glassProminent) } else { content.buttonStyle(.borderedProminent) }
        default: content
        }
    }
}

struct HostControlSize: ViewModifier {
    let name: String?

    func body(content: Content) -> some View {
        switch name {
        case "mini": content.controlSize(.mini)
        case "small": content.controlSize(.small)
        case "large": content.controlSize(.large)
        case "extraLarge":
            if #available(iOS 17.0, macOS 14.0, *) { content.controlSize(.extraLarge) } else { content.controlSize(.large) }
        default: content
        }
    }
}

struct HostBorderShape: ViewModifier {
    let name: String?

    func body(content: Content) -> some View {
        if #available(iOS 15.0, macOS 14.0, *) {
            switch name {
            case "capsule": content.buttonBorderShape(.capsule)
            case "circle":
                if #available(iOS 17.0, macOS 14.0, *) { content.buttonBorderShape(.circle) } else { content.buttonBorderShape(.capsule) }
            case let name? where name.hasPrefix("roundedRectangle"):
                if let radius = name.split(separator: ":").last.flatMap({ Double($0) }) {
                    content.buttonBorderShape(.roundedRectangle(radius: CGFloat(radius)))
                } else {
                    content.buttonBorderShape(.roundedRectangle)
                }
            default: content
            }
        } else {
            content
        }
    }
}

/// A text style's name on the wire as SwiftUI's.
func hostTextStyle(_ name: String) -> Font.TextStyle? {
    switch name {
    case "largeTitle": return .largeTitle
    case "title": return .title
    case "title2": return .title2
    case "title3": return .title3
    case "headline": return .headline
    case "body": return .body
    case "callout": return .callout
    case "subheadline": return .subheadline
    case "footnote": return .footnote
    case "caption": return .caption
    case "caption2": return .caption2
    default: return nil
    }
}

// MARK: - Pictures the app decoded

/// A picture the app made, for the tree's image nodes that name its source:
/// how a head over a session hands on its `image` messages (the bytes ride
/// beside the tree there, not in it).
public enum IsomerTreeImages {
    public static func register(source: String, data: Data) {
        HostImages.shared.remember(source, data: data)
    }
}

/// The pictures a guest's ImageIO decoded (`isomer-image://` sources),
/// from the bytes that rode the tree with the node that first showed one.
final class HostImages: @unchecked Sendable {
    static let shared = HostImages()
    private let cache = NSCache<NSString, TreePlatformImage>()
    /// Bytes taken from patches, not drawn yet.
    private var pending: [String: Data] = [:]
    private let lock = NSLock()

    init() { cache.countLimit = 200 }

    /// A picture's bytes as a patch brings them.
    func remember(_ source: String, base64: String) {
        guard let data = Data(base64Encoded: base64) else { return }
        remember(source, data: data)
    }

    /// A picture's bytes as a session's `image` message brings them.
    func remember(_ source: String, data: Data) {
        lock.lock()
        pending[source] = data
        lock.unlock()
    }

    func image(for source: String, base64: String?) -> TreePlatformImage? {
        if let hit = cache.object(forKey: source as NSString) { return hit }
        lock.lock()
        let kept = pending.removeValue(forKey: source)
        lock.unlock()
        guard let data = kept ?? base64.flatMap({ Data(base64Encoded: $0) }), let image = TreePlatformImage(data: data) else { return nil }
        cache.setObject(image, forKey: source as NSString)
        return image
    }
}

// MARK: - Materials and glass

/// A material or Liquid Glass from the guest's paint JSON ("material", and
/// for `.glassEffect` "glass", "glassTint", "interactive").
struct MaterialFill {
    let material: String
    let glass: String?
    let tint: Color?
    let interactive: Bool

    init?(json: String) {
        guard json.contains("\"material\""), let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let material = object["material"] as? String else { return nil }
        self.material = material
        glass = object["glass"] as? String
        if let c = object["glassTint"] as? [Double], c.count == 4 {
            tint = Color(red: c[0], green: c[1], blue: c[2], opacity: c[3])
        } else {
            tint = nil
        }
        interactive = (object["interactive"] as? Int) == 1
    }

    @ViewBuilder func view<S: Shape>(in shape: S) -> some View {
        if let glass, #available(iOS 26.0, macOS 26.0, *) {
            Color.clear.glassEffect(glassValue(glass), in: shape)
        } else {
            shape.fill(swiftMaterial)
        }
    }

    @available(iOS 26.0, macOS 26.0, *)
    func glassValue(_ variant: String) -> Glass {
        var value: Glass = variant == "clear" ? .clear : variant == "identity" ? .identity : .regular
        if let tint { value = value.tint(tint) }
        if interactive { value = value.interactive() }
        return value
    }

    var swiftMaterialFill: Material { swiftMaterial }

    private var swiftMaterial: Material {
        switch material {
        case "ultraThin", "glass": return .ultraThinMaterial
        case "thin": return .thinMaterial
        case "thick": return .thickMaterial
        case "ultraThick": return .ultraThickMaterial
        case "bar": return .bar
        default: return .regularMaterial
        }
    }
}

/// Content over a material: its text takes the material's vibrancy, as
/// under SwiftUI's own `.background(_:)`. Without one the environment stays
/// as it is, which another material further out may have set.
struct OverMaterial: ViewModifier {
    let material: Material?

    func body(content: Content) -> some View {
        content.transformEnvironment(\.backgroundMaterial) { if let material { $0 = material } }
    }
}

/// `.glassEffect(_:in:)` on a view: on iOS 26 the system's glass, its
/// content in it; before, the material behind it.
struct GlassEffectModifier: ViewModifier {
    let fill: MaterialFill?
    let shape: NodeShape?

    func body(content: Content) -> some View {
        if let fill, let shape {
            fill.applied(to: content, in: shape)
        } else {
            content
        }
    }
}

extension MaterialFill {
    @ViewBuilder func applied<V: View, S: Shape>(to content: V, in shape: S) -> some View {
        if let glass, #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffect(glassValue(glass), in: shape)
        } else {
            content.background(shape.fill(swiftMaterialFill))
        }
    }
}

/// A system colour by the name the guest gave it ("green", "green@0.5"):
/// SwiftUI's own, dynamic and treated by glass and vibrancy as the
/// system's are.
func hostSystemColor(_ spec: String) -> Color? {
    let parts = spec.split(separator: "@")
    let color: Color
    switch parts.first.map(String.init) ?? "" {
    case "red": color = .red
    case "orange": color = .orange
    case "yellow": color = .yellow
    case "green": color = .green
    case "mint": color = .mint
    case "teal": color = .teal
    case "cyan": color = .cyan
    case "blue": color = .blue
    case "indigo": color = .indigo
    case "purple": color = .purple
    case "pink": color = .pink
    case "brown": color = .brown
    case "gray": color = .gray
    case "black": color = .black
    case "white": color = .white
    case "clear": color = .clear
    case "primary": color = .primary
    case "secondary": color = .secondary
    case "accentColor": color = .accentColor
    default: return nil
    }
    if parts.count > 1, let opacity = Double(parts[1]) { return color.opacity(opacity) }
    return color
}

/// `.presentationDetents`, `.presentationDragIndicator` and
/// `.interactiveDismissDisabled` from the sheet's params.
struct SheetTraits: ViewModifier {
    let sheet: PatchedNode

    private func param(_ key: String) -> String? {
        for kv in sheet.flat.params where kv.key == key { return kv.value }
        return nil
    }

    func body(content: Content) -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            let names = (param("detents") ?? "").split(separator: ",")
            let detents: Set<PresentationDetent> = Set(names.compactMap { $0 == "medium" ? .medium : $0 == "large" ? .large : nil })
            let grabber: Visibility = param("grabber") == "0" ? .hidden : param("grabber") == "1" ? .visible : .automatic
            content
                .presentationDetents(detents.isEmpty ? [.large] : detents)
                .presentationDragIndicator(grabber)
                .interactiveDismissDisabled(param("nodismiss") == "1")
                .modifier(SheetSizing(name: param("sizing")))
        } else {
            content.interactiveDismissDisabled(param("nodismiss") == "1")
        }
    }
}

/// `.presentationSizing` from the sheet's params ("sizing"), where the
/// system has it.
struct SheetSizing: ViewModifier {
    let name: String?

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, visionOS 2.0, *) {
            switch name {
            case "form": content.presentationSizing(.form)
            case "page": content.presentationSizing(.page)
            case "fitted": content.presentationSizing(.fitted)
            default: content
            }
        } else {
            content
        }
    }
}

// MARK: - Form

/// A drawn Form (its parts marked "form": the form, its sections, their
/// header, card, rows and footer) as SwiftUI's Form: the system's grouped
/// rows, section headers and footers. Rows outside any section share an
/// implicit one, as SwiftUI's do.
struct FormBody: View {
    let pnode: PatchedNode
    let send: (String, String) -> Void

    struct Part: Identifiable {
        let id: Int
        let header: PatchedNode?
        /// Its rows: the cells, each around a row's content.
        let cells: [PatchedNode]
        let footer: PatchedNode?
    }

    var body: some View {
        let parts = Self.parts(of: pnode)
        Form {
            ForEach(parts) { part in
                FormSectionView(part: part, send: send)
            }
        }
    }

    static func role(_ node: PatchedNode) -> String? {
        for kv in node.flat.params where kv.key == "form" { return kv.value }
        return nil
    }

    /// The section a wrapper box holds (`Section {…}.id(…)` and the like).
    static func sectionWithin(_ node: PatchedNode) -> PatchedNode? {
        var current = node
        while role(current) != "section" {
            guard current.flat.kind == .box, current.children.count == 1 else { return nil }
            current = current.children[0]
        }
        return current
    }

    /// A view with nothing in it (an `if` that is false, an EmptyView): a
    /// header or footer of nothing is none, as SwiftUI's is.
    static func isEmpty(_ node: PatchedNode) -> Bool {
        switch node.flat.kind {
        case .box, .stack: return node.children.allSatisfy(isEmpty)
        case .text: return (node.flat.v ?? "").isEmpty
        default: return false
        }
    }

    static func parts(of form: PatchedNode) -> [Part] {
        guard let scroll = form.children.first(where: { $0.flat.kind == .scroll }),
              let column = scroll.children.first else { return [] }
        var out: [Part] = []
        var loose: [PatchedNode] = []
        func flushLoose() {
            if !loose.isEmpty { out.append(Part(id: out.count, header: nil, cells: loose, footer: nil)) }
            loose = []
        }
        for wrapped in column.children {
            // A section behind modifiers (a box around it) is that section;
            // an empty view between sections is nothing.
            let child = sectionWithin(wrapped) ?? wrapped
            if role(child) != "section" {
                if !isEmpty(child) { loose.append(child) }
                continue
            }
            flushLoose()
            var header: PatchedNode?
            var footer: PatchedNode?
            var cells: [PatchedNode] = []
            for piece in child.children {
                switch role(piece) {
                case "header": header = piece.children.first.flatMap { isEmpty($0) ? nil : $0 }
                case "footer": footer = piece.children.first.flatMap { isEmpty($0) ? nil : $0 }
                case "card":
                    cells = (piece.children.first?.children ?? []).filter { role($0) == "row" && !$0.children.isEmpty }
                default: break
                }
            }
            out.append(Part(id: out.count, header: header, cells: cells, footer: footer))
        }
        flushLoose()
        return out
    }
}

struct FormSectionView: View {
    let part: FormBody.Part
    let send: (String, String) -> Void

    @ViewBuilder private var rows: some View {
        if part.cells.contains(where: { OutlineItem.param($0, "outline") != nil }) {
            OutlineRows(items: OutlineItem.nested(part.cells.enumerated().map { ($0.offset, $0.element) }), send: send) { item in
                content(item.cell)
            } label: { item in
                OutlineLabel(item: item, send: send)
            }
        } else {
            ForEach(0..<part.cells.count, id: \.self) { index in
                content(part.cells[index])
            }
        }
    }

    /// A row's content (a row outside any section is its own).
    private func content(_ cell: PatchedNode) -> some View {
        NodeView(pnode: FormBody.role(cell) == "row" ? cell.children[0] : cell, send: send)
    }

    var body: some View {
        switch (part.header, part.footer) {
        case let (header?, footer?):
            Section { rows } header: { NodeView(pnode: header, send: send) } footer: { NodeView(pnode: footer, send: send) }
        case let (header?, nil):
            Section { rows } header: { NodeView(pnode: header, send: send) }
        case let (nil, footer?):
            Section { rows } footer: { NodeView(pnode: footer, send: send) }
        default:
            Section { rows }
        }
    }
}

/// `.pickerStyle` from the guest ("" for the platform's automatic one).
struct HostPickerStyle: ViewModifier {
    let name: String?

    func body(content: Content) -> some View {
        switch name {
        case "segmented": content.pickerStyle(.segmented)
        case "menu": content.pickerStyle(.menu)
        case "inline": content.pickerStyle(.inline)
        #if os(iOS)
        case "wheel": content.pickerStyle(.wheel)
        #endif
        default: content
        }
    }
}

/// `.datePickerStyle` from the guest (none for the platform's automatic one).
struct HostDatePickerStyle: ViewModifier {
    let name: String?

    func body(content: Content) -> some View {
        switch name {
        case "graphical": content.datePickerStyle(.graphical)
        case "compact": content.datePickerStyle(.compact)
        #if os(iOS)
        case "wheel": content.datePickerStyle(.wheel)
        #endif
        default: content
        }
    }
}

/// `.labelsHidden()` from the guest.
struct LabelsHiddenModifier: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        if hidden { content.labelsHidden() } else { content }
    }
}

/// `.defaultScrollAnchor(.bottom)` from the guest ("anchor", with its role
/// in "anchorFor": "initialOffset", "sizeChanges"; none for every role) and
/// `.defaultScrollAnchor(.bottom, for: .alignment)` ("anchorAlign"): a chat
/// opens at its end and stays there as rows come in above or below, as the
/// app's own would.
struct ScrollAnchorModifier: ViewModifier {
    let anchor: String?
    let role: String?
    let align: String?

    // One structure whatever the values: a branch for each would make the
    // scroll another view, back at its top, whenever the app moves its
    // anchor (a chat lets go of its bottom while a reply comes in).
    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            let bottom = anchor == "bottom"
            content
                .defaultScrollAnchor(bottom && role != "sizeChanges" ? .bottom : nil, for: .initialOffset)
                .defaultScrollAnchor(bottom && role != "initialOffset" ? .bottom : nil, for: .sizeChanges)
                .defaultScrollAnchor(align == "bottom" ? .bottom : nil, for: .alignment)
        } else if #available(iOS 17.0, macOS 14.0, *) {
            content.defaultScrollAnchor(anchor == "bottom" ? .bottom : nil)
        } else {
            content
        }
    }
}

/// A list held at its bottom as its content changes size
/// (`.defaultScrollAnchor(.bottom, for: .sizeChanges)`, or for every role):
/// at the bottom before, at the bottom after. The native List lets rows
/// above the reader that change height (built from their placeholders as
/// the build window moves) push what is on screen up.
struct BottomPin: ViewModifier {
    let on: Bool
    let window: RowWindow
    let proxy: ScrollViewProxy

    struct State: Equatable {
        var height: CGFloat
        var atBottom: Bool
    }

    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            content.onScrollGeometryChange(for: State.self) { geometry in
                let bottom = geometry.contentSize.height - geometry.containerSize.height + geometry.contentInsets.bottom
                return State(height: geometry.contentSize.height, atBottom: geometry.contentOffset.y >= bottom - 2)
            } action: { old, new in
                guard on, old.atBottom, !new.atBottom, new.height != old.height,
                      let last = window.keys.last else { return }
                proxy.scrollTo(last, anchor: .bottom)
            }
        } else {
            content
        }
    }
}

/// `.scrollEdgeEffectStyle(_:for:)` from the guest ("soft" / "hard" at the
/// top and bottom edges; none: the scroll's own, a plain List's being hard).
struct ScrollEdgeModifier: ViewModifier {
    let top: String?
    let bottom: String?

    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            content
                .scrollEdgeEffectStyle(Self.style(top), for: .top)
                .scrollEdgeEffectStyle(Self.style(bottom), for: .bottom)
        } else {
            content
        }
    }

    @available(iOS 26.0, macOS 26.0, *)
    static func style(_ name: String?) -> ScrollEdgeEffectStyle? {
        switch name {
        case "soft": return .soft
        case "hard": return .hard
        default: return nil
        }
    }
}

/// A list's selection as its last body had it (the guest's), for the
/// native list's binding, which SwiftUI may read long after the body that
/// made it: a reference, so every copy reads the same, current one.
final class ListSelection {
    /// The guest's selected row's key.
    private(set) var selected: String?
    /// The list's cells, for a chosen row's tap.
    private(set) var cells: [PatchedNode] = []

    func update(_ selected: String?, cells: [PatchedNode]) {
        self.selected = selected
        self.cells = cells
    }
}

/// A list's rows on screen and what was last reported of them; the report
/// waits for a pause in the rows' coming and going.
final class RowWindow {
    var shown: Set<Int> = []
    var reported = ""
    /// Rows' keys, by the `.id` each had when last built.
    var targets: [String: String] = [:]
    /// The rows' keys as of the list's last body.
    var keys: [String] = []
    /// Built rows' content heights, by key, and their running total.
    private var heights: [String: CGFloat] = [:]
    private var heightTotal: CGFloat = 0

    func recordHeight(_ height: CGFloat, for key: String) {
        guard height > 0 else { return }
        heightTotal += height - (heights[key] ?? 0)
        heights[key] = height
    }

    /// What a row not built stands at: its last height, else the average
    /// of the rows measured (44 before any).
    func placeholderHeight(_ key: String) -> CGFloat {
        if let height = heights[key] { return height }
        return heights.isEmpty ? 44 : (heightTotal / CGFloat(heights.count)).rounded()
    }
    private var pending: DispatchWorkItem?

    func schedule(_ report: @escaping () -> Void) {
        pending?.cancel()
        let work = DispatchWorkItem(block: report)
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }
}

/// A native field's text, kept here while the guest's value catches up with
/// what was typed: each keystroke goes to the guest at once, and the guest's
/// value comes back a frame later. Bound to the guest's value alone, the
/// field took an older echo ("s" while "sy" was on screen) and put it back,
/// and keystrokes were lost when typing fast. An echo of a value sent here
/// is taken only once nothing typed after it is outstanding; any other value
/// is the app's own change (a cleared field, a correction) and replaces the
/// text.
struct EchoedText<Content: View>: View {
    let value: String
    let send: (String) -> Void
    @ViewBuilder let content: (Binding<String>) -> Content

    @State private var text = ""
    /// Sent to the guest and not yet seen back, oldest first.
    @State private var outstanding: [String] = []
    /// Typed into since the guest's value was last taken.
    @State private var edited = false
    /// The typing signposts of `outstanding`, in step with it (a box: not
    /// state the view reads).
    @State private var echoes = EchoSignposts()

    var body: some View {
        content(Binding(
            get: { edited ? text : value },
            set: { newValue in
                let input = echoes.began(newValue)
                text = newValue
                edited = true
                outstanding.append(newValue)
                TextEditScope.active = true
                send(newValue)
                TextEditScope.active = false
                os_signpost(.end, log: typingLog, name: "input", signpostID: input)
            }))
            .onChange(of: value) { newValue in
                if let echo = outstanding.firstIndex(of: newValue) {
                    outstanding.removeFirst(echo + 1)
                    // The last is the guest's echo; those before it were
                    // overtaken (the guest took them, but its frame shows
                    // the later value).
                    echoes.ended(count: echo + 1, outcome: .acked)
                    if outstanding.isEmpty { edited = false }
                } else {
                    // The guest's value is none of ours: its own change
                    // replaces the edits not yet seen back.
                    outstanding.removeAll()
                    echoes.ended(count: echoes.pending.count, outcome: .replaced)
                    edited = false
                }
            }
            .onDisappear { echoes.ended(count: echoes.pending.count, outcome: .abandoned) }
    }
}

/// A field whose selection crosses to the guest (`TextField(_:text:selection:)`
/// there): the person's caret and selection go to it as UTF-16 offsets
/// ("start,end", deduplicated), and a selection the app set ("start,end,
/// request") is shown once per request, when the field holds the guest's
/// text of the frame that asked (EchoedText may still show typing the guest
/// hasn't echoed); once the guest's text has moved on, the request is
/// dropped, the person's typing winning over it.
@available(iOS 18.0, macOS 15.0, *)
struct SelectionTextField: View {
    let placeholder: String
    @Binding var text: String
    let vertical: Bool
    let minLines: Int
    let maxLines: Int?
    let request: String?
    let guestText: String
    let report: (String) -> Void
    var editor = false

    struct Waiting: Equatable {
        let start: Int, end: Int, request: Int, text: String
    }

    @State private var selection: TextSelection?
    @State private var reported = ""
    @State private var shown = 0
    @State private var waiting: Waiting?

    var body: some View {
        field
            .onAppear { take(request) }
            .onChange(of: request) { _, request in take(request) }
            .onChange(of: text) { _, _ in apply() }
            .onChange(of: guestText) { _, _ in apply() }
            .onChange(of: selection) { _, selection in
                // (A selection of a text the binding doesn't show yet, as
                // EchoedText catches up, waits for the next change.)
                guard let selection, case .selection(let range) = selection.indices,
                      range.upperBound <= text.endIndex else { return }
                let offsets = "\(range.lowerBound.utf16Offset(in: text)),\(range.upperBound.utf16Offset(in: text))"
                guard offsets != reported else { return }
                reported = offsets
                report(offsets)
            }
    }

    @ViewBuilder private var field: some View {
        if editor {
            TextEditor(text: $text, selection: $selection)
        } else if vertical, let maxLines {
            TextField(placeholder, text: $text, selection: $selection, axis: .vertical).lineLimit(minLines...max(minLines, maxLines))
        } else if vertical {
            TextField(placeholder, text: $text, selection: $selection, axis: .vertical).lineLimit(minLines...)
        } else {
            TextField(placeholder, text: $text, selection: $selection)
        }
    }

    private func take(_ request: String?) {
        let parts = (request ?? "").split(separator: ",").compactMap { Int($0) }
        guard parts.count == 3, parts[2] > shown, waiting?.request != parts[2] else { return }
        waiting = Waiting(start: parts[0], end: parts[1], request: parts[2], text: guestText)
        apply()
    }

    private func apply() {
        guard let wanted = waiting else { return }
        guard guestText == wanted.text else {
            waiting = nil
            shown = wanted.request
            return
        }
        guard text == wanted.text else { return }
        waiting = nil
        shown = wanted.request
        let units = text.utf16.count
        let start = min(max(0, wanted.start), units), end = min(max(start, wanted.end), units)
        let index = { (offset: Int) in String.Index(utf16Offset: offset, in: text) }
        reported = "\(start),\(end)"
        selection = TextSelection(range: index(start) ..< index(end))
    }
}

/// Set while a text field hands an edit to the guest (EchoedText): the
/// host has already changed the field's text itself, so the frame the edit
/// asks for can wait for this run-loop turn's commit, which draws that text
/// (WasmView's scheduling reads it; other events render as before).
@MainActor package enum TextEditScope {
    package static var active = false
}

/// The typing signposts' log (the wasm host's IsomerTypingSignposts: same
/// subsystem and category).
let typingLog = OSLog(subsystem: "dev.isomer.typing", category: "Typing")

/// A text field's typing signposts (IsomerTypingSignposts lists them). Each
/// edit has an input number, unique in the process, in the message of each
/// of its signposts:
///
///   input "input=N len=L"       the native callback (guest-event inside it,
///                               on the same thread: the event that carried
///                               edit N)
///   local-commit "inputs=N…"    to the end of the CA commit that drew the
///                               field's own text
///   echo "input=N"              to the guest's echo reaching the field; it
///                               ends "input=N acked" (the last of a frame's
///                               edits: the others it ends "overtaken"),
///                               "replaced" (the guest's value was none of
///                               them) or "abandoned" (the field went away)
///   ack-commit "inputs=N…"      from the echo to the end of the CA commit
///                               that drew it
final class EchoSignposts {
    enum Outcome: String { case acked, replaced, abandoned }
    struct Edit { let input: Int; let echo: OSSignpostID }
    var pending: [Edit] = []
    @MainActor static var nextInput = 0

    /// An edit begins: its input and echo signposts; the local commit's.
    @MainActor func began(_ value: String) -> OSSignpostID {
        Self.nextInput += 1
        let number = Self.nextInput
        let input = OSSignpostID(log: typingLog)
        os_signpost(.begin, log: typingLog, name: "input", signpostID: input,
                    "input=%{public}d len=%{public}d", number, value.utf16.count)
        let echo = OSSignpostID(log: typingLog)
        os_signpost(.begin, log: typingLog, name: "echo", signpostID: echo, "input=%{public}d", number)
        pending.append(Edit(input: number, echo: echo))
        TypingCommits.shared.local(number)
        return input
    }

    /// The oldest `count` edits end with `outcome` (when "acked", the last
    /// of them alone; those before it were overtaken).
    @MainActor func ended(count: Int, outcome: Outcome) {
        let done = pending.prefix(count)
        for (index, edit) in done.enumerated() {
            let last = index == done.count - 1
            let how = outcome == .acked && !last ? "overtaken" : outcome.rawValue
            os_signpost(.end, log: typingLog, name: "echo", signpostID: edit.echo,
                        "input=%{public}d %{public}s", edit.input, how)
        }
        if outcome == .acked, let last = done.last { TypingCommits.shared.acked(last.input) }
        pending.removeFirst(min(count, pending.count))
    }
}

/// The `local-commit`, `ack-commit` and `swiftui-commit` signposts: from an
/// edit, from its echo, and from a new tree, to the end of the Core
/// Animation commit that draws it, stamped by one run-loop observer ordered
/// after CA's commit observer (2,000,000) in the same before-waiting pass,
/// as the bench's InteractionSignpost. Each such pass has a number,
/// "commit=N", in all three's end messages: the commit that carried an
/// input, its echo and the frame with it.
@MainActor package final class TypingCommits {
    package static let shared = TypingCommits()
    private var local: (id: OSSignpostID, inputs: [Int])?
    private var acked: (id: OSSignpostID, inputs: [Int])?
    private var tree: (id: OSSignpostID, first: Int, last: Int)?
    private var observing = false
    private var commits = 0

    func local(_ input: Int) {
        if local == nil { local = (begin("local-commit"), []) }
        local!.inputs.append(input)
        observe()
    }

    func acked(_ input: Int) {
        if acked == nil { acked = (begin("ack-commit"), []) }
        acked!.inputs.append(input)
        observe()
    }

    /// A patch (numbered `frame`, as the runtime's tree-delivered and the
    /// model's patch-apply) went onto the tree SwiftUI draws.
    package func tree(_ frame: Int) {
        if tree == nil { tree = (begin("swiftui-commit"), frame, frame) }
        tree!.last = frame
        observe()
    }

    private func begin(_ name: StaticString) -> OSSignpostID {
        let id = OSSignpostID(log: typingLog)
        os_signpost(.begin, log: typingLog, name: name, signpostID: id)
        return id
    }

    private func observe() {
        guard !observing else { return }
        observing = true
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 2_500_000
        ) { _, _ in
            MainActor.assumeIsolated { TypingCommits.shared.committed() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    private func committed() {
        observing = false
        commits += 1
        if let local {
            os_signpost(.end, log: typingLog, name: "local-commit", signpostID: local.id,
                        "commit=%{public}d inputs=%{public}s", commits, local.inputs.map(String.init).joined(separator: ","))
        }
        if let acked {
            os_signpost(.end, log: typingLog, name: "ack-commit", signpostID: acked.id,
                        "commit=%{public}d inputs=%{public}s", commits, acked.inputs.map(String.init).joined(separator: ","))
        }
        if let tree {
            os_signpost(.end, log: typingLog, name: "swiftui-commit", signpostID: tree.id,
                        "commit=%{public}d frames=%{public}d-%{public}d", commits, tree.first, tree.last)
        }
        local = nil
        acked = nil
        tree = nil
    }
}

/// The guest's `.safeAreaInset(edge:spacing:)` / `.safeAreaBar(edge:spacing:)`
/// (iOS 26; an inset before).
struct SafeAreaSlot<Inset: View>: ViewModifier {
    let edge: VerticalEdge
    let spacing: CGFloat?
    let bar: Bool
    let inset: Inset

    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *), bar {
            content.safeAreaBar(edge: edge, spacing: spacing) { inset }
        } else {
            content.safeAreaInset(edge: edge, spacing: spacing) { inset }
        }
    }
}

/// A built row's height, kept for when it is a placeholder again.
struct RowHeightRecorder: ViewModifier {
    let window: RowWindow
    let key: String

    func body(content: Content) -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { window.recordHeight($0, for: key) }
        } else {
            content
        }
    }
}

/// `onScrollGeometryChange` in the guest: the scroll's geometry reported on
/// its `geometry` id ("offsetX,offsetY,contentW,contentH,containerW,
/// containerH,insetTop,insetLeading,insetBottom,insetTrailing"). A change of
/// size goes at once (rows laid out, the keyboard); the offset alone, as the
/// reader scrolls, at most every tenth of a second.
struct ScrollGeometryReporter: ViewModifier {
    let id: String?
    let send: (String, String) -> Void
    @State private var throttle = GeometryThrottle()

    func body(content: Content) -> some View {
        if let id, #available(iOS 18.0, macOS 15.0, *) {
            content.onScrollGeometryChange(for: GeometryReport.self) { geometry in
                GeometryReport(geometry)
            } action: { _, report in
                throttle.offer(report) { send(id, $0.wire) }
            }
        } else {
            content
        }
    }
}

/// `.menuIndicator(.hidden)` in the guest: the menu's label alone.
struct MenuIndicatorHidden: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        if hidden { content.menuIndicator(.hidden) } else { content }
    }
}

/// `.menuStyle` by the guest's choice ("menuStyle": "button",
/// "borderlessButton"; none, the platform's).
struct NativeMenuStyle: ViewModifier {
    let name: String?

    @ViewBuilder func body(content: Content) -> some View {
        switch name {
        case "button":
            if #available(iOS 16.0, macOS 12.0, tvOS 17.0, *) { content.menuStyle(.button) } else { content }
        case "borderlessButton":
            #if os(iOS) || os(macOS)
            content.menuStyle(.borderlessButton)
            #else
            content
            #endif
        default:
            content
        }
    }
}

/// `.mask(alignment:_:)` in the guest: SwiftUI's own mask over the box,
/// of its mask layers; none, no mask (an empty one would hide it all).
struct MaskLayers: ViewModifier {
    let masks: [PatchedNode]
    let alignment: Alignment
    let send: (String, String) -> Void

    func body(content: Content) -> some View {
        if masks.isEmpty {
            content
        } else {
            content.mask(alignment: alignment) {
                ZStack { ForEach(keyedNodes(masks)) { child in NodeView(pnode: child.node, send: send) } }
            }
        }
    }
}

/// `onScrollPhaseChange` in the guest: SwiftUI's own phase, sent on the
/// scroll's `phase` id at each change with the geometry and velocity then
/// ("phase;geometry;dx,dy", ScrollPhaseReport's).
struct ScrollPhaseReporter: ViewModifier {
    let id: String?
    let send: (String, String) -> Void

    func body(content: Content) -> some View {
        if let id, #available(iOS 18.0, macOS 15.0, *) {
            content.onScrollPhaseChange { _, phase, context in
                let velocity = context.velocity.map { "\(Double($0.dx)),\(Double($0.dy))" } ?? ""
                send(id, "\(Self.name(phase));\(GeometryReport(context.geometry).wire);\(velocity)")
            }
        } else {
            content
        }
    }

    @available(iOS 18.0, macOS 15.0, *)
    static func name(_ phase: ScrollPhase) -> String {
        switch phase {
        case .idle: "idle"
        case .tracking: "tracking"
        case .interacting: "interacting"
        case .decelerating: "decelerating"
        case .animating: "animating"
        }
    }
}

struct GeometryReport: Equatable {
    var offset: CGPoint
    var size: [CGFloat]

    @available(iOS 18.0, macOS 15.0, *)
    init(_ geometry: ScrollGeometry) {
        offset = CGPoint(x: geometry.contentOffset.x.rounded(), y: geometry.contentOffset.y.rounded())
        size = [geometry.contentSize.width, geometry.contentSize.height, geometry.containerSize.width,
                geometry.containerSize.height, geometry.contentInsets.top, geometry.contentInsets.leading,
                geometry.contentInsets.bottom, geometry.contentInsets.trailing].map { $0.rounded() }
    }

    var wire: String {
        ([offset.x, offset.y] + size).map { String(Double($0)) }.joined(separator: ",")
    }
}

final class GeometryThrottle {
    private var lastSize: [CGFloat] = []
    private var pending: GeometryReport?
    private var waiting = false

    func offer(_ report: GeometryReport, send: @escaping (GeometryReport) -> Void) {
        if report.size != lastSize {
            lastSize = report.size
            pending = nil
            send(report)
            return
        }
        pending = report
        guard !waiting else { return }
        waiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            self.waiting = false
            if let report = self.pending {
                self.pending = nil
                send(report)
            }
        }
    }
}

private struct IsomerInScrollKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Inside a scroll (a ScrollView, a List), where a geometry reader's
    /// place in the window changes with every frame of a scroll: it reports
    /// its size alone there.
    var isomerInScroll: Bool {
        get { self[IsomerInScrollKey.self] }
        set { self[IsomerInScrollKey.self] = newValue }
    }
}

// MARK: - Popovers

/// The popover layers of this frame, by id (IsomerTreeView's root).
private struct IsoPopoversKey: EnvironmentKey {
    static var defaultValue: [String: PatchedNode] { [:] }
}

extension EnvironmentValues {
    var isoPopovers: [String: PatchedNode] {
        get { self[IsoPopoversKey.self] }
        set { self[IsoPopoversKey.self] = newValue }
    }
}

/// The guest's `.popover(isPresented:attachmentAnchor:arrowEdge:)` on the
/// view it hangs from: SwiftUI's own, its content the popover layer the
/// frame brought, shown while there is one. Dismissed by the system (a tap
/// outside), it tells the guest, which takes the layer away.
struct AnchoredPopover: ViewModifier {
    let id: String
    let send: (String, String) -> Void
    @Environment(\.isoPopovers) private var popovers

    func body(content: Content) -> some View {
        let layer = popovers[id]
        content.popover(
            isPresented: Binding(
                get: { layer != nil },
                set: { if !$0, let dismiss = layer?.flat.dismiss { send(dismiss, "") } }),
            attachmentAnchor: Self.attachment(layer),
            arrowEdge: Self.edge(layer)
        ) {
            if let layer, let inner = layer.children.first {
                NodeView(pnode: inner, send: send)
                    .modifier(CompactAdaptation(spec: Self.param(layer, "compact")))
            }
        }
    }

    static func param(_ layer: PatchedNode?, _ key: String) -> String? {
        layer?.flat.params.first(where: { $0.key == key })?.value
    }

    static func attachment(_ layer: PatchedNode?) -> PopoverAttachmentAnchor {
        guard let spec = param(layer, "attach"), spec.hasPrefix("point:") else { return .rect(.bounds) }
        let parts = spec.dropFirst("point:".count).split(separator: ",").compactMap { Double($0) }
        return parts.count == 2 ? .point(UnitPoint(x: parts[0], y: parts[1])) : .rect(.bounds)
    }

    static func edge(_ layer: PatchedNode?) -> Edge {
        switch param(layer, "arrowEdge") {
        case "leading": .leading
        case "bottom": .bottom
        case "trailing": .trailing
        default: .top
        }
    }
}

/// `.presentationCompactAdaptation(horizontal:vertical:)` from the guest
/// ("popover,popover"): a popover that stays a popover on a phone.
struct CompactAdaptation: ViewModifier {
    let spec: String?

    func body(content: Content) -> some View {
        #if os(iOS)
        if let spec, #available(iOS 16.4, *) {
            let parts = spec.split(separator: ",").map(String.init)
            content.presentationCompactAdaptation(
                horizontal: Self.adaptation(parts.first),
                vertical: Self.adaptation(parts.count > 1 ? parts[1] : parts.first))
        } else {
            content
        }
        #else
        content
        #endif
    }

    #if os(iOS)
    @available(iOS 16.4, *)
    static func adaptation(_ name: String?) -> PresentationAdaptation {
        switch name {
        case "popover": .popover
        case "sheet": .sheet
        case "fullScreenCover": .fullScreenCover
        case "none": .none
        default: .automatic
        }
    }
    #endif
}
