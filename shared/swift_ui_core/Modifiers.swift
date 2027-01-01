// View modifiers. Each modifier wraps its content in a `.box` render node
// carrying the relevant decoration, or adjusts the inherited environment.

import Foundation

/// Walks single-child wrappers (frame/padding boxes) down to an image node and
/// applies a corner radius to it, so the host rounds/clips the image directly.
func propagateImageCornerRadius(_ node: RenderNode, _ radius: CGFloat, force: Bool = false) {
    var current: RenderNode? = node
    while let n = current {
        if case .image = n.kind {
            if force || radius > 0 { n.imageCornerRadius = radius }
            return
        }
        // Padding between them: the clip is around the padding, and the
        // image inside it keeps its own corners, as in SwiftUI.
        if n.padding != EdgeInsets() { return }
        if case .box = n.kind, n.children.count == 1 {
            current = n.children.first
        } else {
            return
        }
    }
}

/// An image (through single-child wrappers) fits or fills what it is offered.
/// Not one with a frame around it already: that frame is then what has the
/// proportions, and the image stays stretched over it.
func propagateImageContentMode(_ node: RenderNode, _ mode: ContentMode) {
    var current: RenderNode? = node
    while let n = current {
        if case .image(let source, let isRemote, let resizable, _) = n.kind {
            n.kind = .image(source: source, isRemote: isRemote, resizable: resizable, scaling: mode == .fill ? .fill : .fit)
            return
        }
        if case .box = n.kind, n.children.count == 1, n.fixedWidth == nil || n.fixedHeight == nil {
            current = n.children.first
        } else {
            return
        }
    }
}

/// Push a `.cornerRadius` down to the box that carries the fill: self-drawing
/// renderers draw a node's background with the node's OWN radius (their
/// scissor clips are axis-aligned and can't round), so a radius held only by
/// an enclosing wrapper box would leave the fill square. Walks through
/// single-child wrapper boxes (padding/frame) and rounds each box's own
/// decorations until it reaches the one with a background.
func propagateBackgroundCornerRadius(_ node: RenderNode, _ radius: CGFloat, circle: Bool = false) {
    var current: RenderNode? = node
    while let n = current {
        guard case .box = n.kind else { return }
        if n.cornerRadius == 0 {
            n.cornerRadius = radius
            // A host which clips the circle on the outer frame must not
            // clip these intermediate frames a second time.
            if circle { n.hostHints.append(("radiusOf", "outer")) }
        }
        if !n.background.isEmpty { return } // reached the fill carrier
        current = n.children.count == 1 ? n.children.first : nil
    }
}

/// `.contentShape`'s shape on the view's tap: the first node with a tap
/// down its single-child wrappers (`Button { }.contentShape(Circle())`), or
/// the view itself, for a tap above it to find (TreeEncoder's
/// `contentShape(under:)`: the shape set on a button's label).
func markContentShape(_ node: RenderNode, _ shape: String) {
    var current: RenderNode? = node
    while let n = current {
        if n.tapAction != nil {
            n.contentShape = shape
            return
        }
        current = n.children.count == 1 ? n.children.first : nil
    }
    node.contentShape = shape
}

/// A clip wrapper (`.cornerRadius`/`.clipShape`/`.clipped`) lays out exactly
/// like its content: when the wrapped child (through box wrappers) carries a
/// fixed `.frame`, the wrapper adopts it. Element-styled hosts (the React
/// renderer) otherwise leave the wrapper content-sized and compressible —
/// flexbox squeezes it below the fixed child, and the clip crops the child to
/// a sliver.
func adoptFixedSize(_ box: RenderNode, from inner: RenderNode) {
    var current: RenderNode? = inner
    // The padding of the wrappers it passes through: the clip's size is
    // the frame's and theirs (`.frame(width: 72).padding(8).clipShape(…)`
    // clips 88 across).
    var padded = EdgeInsets()
    while let n = current {
        if n.fixedWidth != nil || n.fixedHeight != nil {
            if box.fixedWidth == nil { box.fixedWidth = n.fixedWidth.map { $0 + padded.leading + padded.trailing } }
            if box.fixedHeight == nil { box.fixedHeight = n.fixedHeight.map { $0 + padded.top + padded.bottom } }
            return
        }
        if case .box = n.kind, n.children.count == 1 {
            padded.top += n.padding.top
            padded.leading += n.padding.leading
            padded.bottom += n.padding.bottom
            padded.trailing += n.padding.trailing
            current = n.children.first
        } else {
            return
        }
    }
}

/// The name `.hidden()` descends by, which a menu knows a hidden button by.
let _hiddenViewName = "hidden"

/// The building block behind most modifiers: builds `child`, then hands the
/// node to `configure`. SPI for `SwiftUIExtensions` (and other modules that
/// extend the framework): `import SwiftUI`.
package struct _ModifiedView {
    let child: any View
    let descend: String
    /// Run while the tree is built, on the main actor (it builds child views).
    let configure: @MainActor (RenderNode, inout BuildContext) -> RenderNode
    /// The configuration only shapes the node (no runtime state read or
    /// registered): subtrees holding it can be reused (Reuse.swift).
    let pure: Bool
    /// Around one of several views (AroundViews.swift): the place of them all.
    var all: String?

    package init(child: any View, descend: String, pure: Bool = false, configure: @escaping @MainActor (RenderNode, inout BuildContext) -> RenderNode) {
        self.child = child
        self.descend = descend
        self.pure = pure
        self.configure = configure
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension _ModifiedView: _PrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        var sub = ctx.descend(descend)
        let inner = buildNode(view: child, ctx: &sub)
        var outer = ctx
        let node = configure(inner, &outer)
        // One of several that appear together (`.onAppear`, `.onDisappear`).
        if let all, descend == "appear" || descend == "disappear", let path = node.identityPath {
            let (appear, disappear) = (node.onAppear, node.onDisappear)
            node.onAppear = { Runtime.shared.partAppeared(path, of: all, appear) }
            node.onDisappear = { Runtime.shared.partDisappeared(path, of: all, disappear) }
        }
        // Changed in place: made again on the node a view built alone builds
        // (InPlace.swift).
        if node === inner {
            inner.layoutMutations &+= 1
            if let site = inner.rebuildSite { site.mutators.append(_NodeMutator(configure: configure, ctx: ctx)) }
        }
        return node
    }
}

struct _EnvironmentModifier {
    let child: any View
    let descend: String
    /// The app's own scheme, asked for by `.preferredColorScheme`.
    var preferred = false
    let transform: (inout EnvironmentValues) -> Void

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _EnvironmentModifier: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        var sub = ctx.descend(descend)
        transform(&sub.env)
        let node = buildNode(view: child, ctx: &sub)
        noteScheme(sub.env.colorScheme, around: ctx.env.colorScheme, on: [node])
        return node
    }

    /// `.environment(\.colorScheme, …)` other than its surroundings': the
    /// subtree's scheme (host hint "scheme"), for hosts that resolve the
    /// system's colours by name (Apple's, in that scheme). The app's own
    /// (`.preferredColorScheme`) is its surroundings' too, so it counts
    /// when it isn't the system's.
    @MainActor
    func noteScheme(_ scheme: ColorScheme, around: ColorScheme, on nodes: some Sequence<RenderNode>) {
        guard scheme != (preferred ? Runtime.shared.systemColorScheme : around) else { return }
        for node in nodes where !node.hostHints.contains(where: { $0.0 == "scheme" }) {
            node.hostHints.append(("scheme", scheme == .dark ? "dark" : "light"))
        }
    }
}

extension View {
    // MARK: Padding

    nonisolated public func padding(_ insets: EdgeInsets) -> some View {
        _ModifiedView(child: self, descend: "padding", pure: true) { inner, _ in
            let box = RenderNode.box(child: inner)
            box.padding = insets
            return box
        }
    }

    nonisolated public func padding(_ edges: Edge.Set = .all, _ length: CGFloat? = nil) -> some View {
        let amount = length ?? 16
        return padding(EdgeInsets(
            top: edges.contains(.top) ? amount : 0,
            leading: edges.contains(.leading) ? amount : 0,
            bottom: edges.contains(.bottom) ? amount : 0,
            trailing: edges.contains(.trailing) ? amount : 0
        ))
    }

    nonisolated public func padding(_ length: CGFloat) -> some View {
        padding(.all, length)
    }

    // MARK: Frame

    nonisolated public func frame(
        width: CGFloat? = nil,
        height: CGFloat? = nil,
        alignment: Alignment = .center
    ) -> some View {
        _ModifiedView(child: self, descend: "frame", pure: true) { inner, _ in
            // An app's shape framed to a size: its path is asked in it.
            if let width, let height, case .shape(.path, _, _) = inner.kind {
                inner.pathSize = CGSize(width: width, height: height)
            }
            let box = RenderNode.box(child: inner)
            box.fixedWidth = width
            box.fixedHeight = height
            box.alignment = alignment
            return box
        }
    }

    nonisolated public func frame(
        minWidth: CGFloat? = nil,
        idealWidth: CGFloat? = nil,
        maxWidth: CGFloat? = nil,
        minHeight: CGFloat? = nil,
        idealHeight: CGFloat? = nil,
        maxHeight: CGFloat? = nil,
        alignment: Alignment = .center
    ) -> some View {
        _ModifiedView(child: self, descend: "flexframe", pure: true) { inner, _ in
            let box = RenderNode.box(child: inner)
            box.minWidth = minWidth
            box.minHeight = minHeight
            if let maxWidth {
                if maxWidth == .infinity {
                    box.expandsWidth = true
                } else {
                    box.maxWidth = maxWidth
                }
            }
            if let maxHeight {
                if maxHeight == .infinity {
                    box.expandsHeight = true
                } else {
                    box.maxHeight = maxHeight
                }
            }
            box.alignment = alignment
            return box
        }
    }

    // MARK: Decoration

    @_disfavoredOverload
    nonisolated public func background<Background: View>(_ background: Background, alignment: Alignment = .center) -> some View {
        _ModifiedView(child: self, descend: "bg", pure: true) { inner, ctx in
            let box = RenderNode.box(child: inner)
            var sub = ctx.descend("bg-content")
            sub.env.containerAlignment = ContainerAlignment(alignment, layer: true)
            box.background = buildLayers(of: background, ctx: &sub)
            box.backgroundAlignment = alignment
            return box
        }
    }

    nonisolated public func background<Background: View>(
        alignment: Alignment = .center,
        @ViewBuilder content: () -> Background
    ) -> some View {
        background(content(), alignment: alignment)
    }

    /// `.mask(alignment:_:)`: the view shows where `mask` is opaque, the
    /// mask placed over it as an overlay is.
    nonisolated public func mask<Mask: View>(alignment: Alignment = .center, @ViewBuilder _ mask: () -> Mask) -> some View {
        let mask = mask()
        return _ModifiedView(child: self, descend: "mask", pure: true) { inner, ctx in
            let box = RenderNode.box(child: inner)
            var sub = ctx.descend("mask-content")
            sub.env.containerAlignment = ContainerAlignment(alignment, layer: true)
            box.mask = [buildColumn(of: mask, ctx: &sub, whole: true)]
            box.maskAlignment = alignment
            return box
        }
    }

    /// A background of `style` (`.background(.red)`, `.background(.thinMaterial)`).
    /// A style touching a safe edge extends under that system bar by default.
    nonisolated public func background<S: ShapeStyle>(_ style: S, ignoresSafeAreaEdges edges: Edge.Set = .all) -> some View {
        _ModifiedView(child: self, descend: "bg", pure: true) { inner, ctx in
            let box = RenderNode.box(child: inner)
            var sub = ctx.descend("bg-content")
            box.background = buildChildren(of: _styleView(style), ctx: &sub)
            for layer in box.background { layer.fillEdges = edges }
            return box
        }
    }

    /// `.aspectRatio(_:contentMode:)`: keeps the view at `ratio`
    /// (width/height) — fitting inside its proposal or filling it. A nil
    /// ratio is accepted (the view's own ideal ratio is not tracked here).
    nonisolated public func aspectRatio(_ ratio: CGFloat? = nil, contentMode: ContentMode) -> some View {
        _ModifiedView(child: self, descend: "aspect", pure: true) { inner, _ in
            guard let ratio, ratio > 0 else {
                // No ratio: an image keeps its own and fits or fills its
                // frame (`.resizable().scaledToFit()`).
                propagateImageContentMode(inner, contentMode)
                return inner
            }
            let box = RenderNode.box(child: inner)
            box.aspectRatio = ratio
            box.aspectFill = contentMode == .fill
            box.expandsWidth = true
            return box
        }
    }

    nonisolated public func aspectRatio(_ size: CGSize, contentMode: ContentMode) -> some View {
        aspectRatio(size.height > 0 ? size.width / size.height : nil, contentMode: contentMode)
    }

    nonisolated public func scaledToFit() -> some View {
        aspectRatio(nil, contentMode: .fit)
    }

    nonisolated public func scaledToFill() -> some View {
        aspectRatio(nil, contentMode: .fill)
    }

    /// `.scrollDismissesKeyboard`: how scrolling in this subtree dismisses
    /// the soft keyboard (hosts: `.immediately` / `.interactively` blur the
    /// focused field as a scroll starts; `.never` keeps it; `.automatic` is
    /// the host's default).
    nonisolated public func scrollDismissesKeyboard(_ mode: ScrollDismissesKeyboardMode) -> some View {
        _EnvironmentModifier(child: self, descend: "dismisskb") { env in env.scrollDismissesKeyboard = mode.name }
    }

    /// `.scrollDisabled`: scroll views in this subtree don't scroll. As in
    /// SwiftUI, a subtree disabled by an ancestor stays disabled
    /// (`.scrollDisabled(false)` under it changes nothing).
    nonisolated public func scrollDisabled(_ disabled: Bool) -> some View {
        _EnvironmentModifier(child: self, descend: "scrolldisabled") { env in
            if disabled { env._isScrollEnabled = false }
        }
    }

    /// `.scrollBounceBehavior`: whether scroll views in this subtree bounce
    /// at their edges when their content fits (`.basedOnSize` bounces only
    /// content that scrolls). Hosts whose scroll views don't overscroll
    /// content that fits already behave as `.basedOnSize`.
    nonisolated public func scrollBounceBehavior(_ behavior: ScrollBounceBehavior, axes: Axis.Set = [.vertical]) -> some View {
        _EnvironmentModifier(child: self, descend: "bounce") { env in
            let axisNames = (axes.contains(.vertical) ? "v" : "") + (axes.contains(.horizontal) ? "h" : "")
            env.scrollBounceBehavior = behavior.name + ":" + axisNames
        }
    }

    /// `.inspectorColumnWidth`: the inspector pane's width, applied to the
    /// pane's content (Apple's shape).
    nonisolated public func inspectorColumnWidth(_ width: CGFloat) -> some View {
        _ModifiedView(child: self, descend: "inspectorwidth") { inner, _ in
            Runtime.shared.inspectorWidthHint = Double(width)
            return inner
        }
    }

    nonisolated public func inspectorColumnWidth(min: CGFloat? = nil, ideal: CGFloat, max: CGFloat? = nil) -> some View {
        inspectorColumnWidth(ideal)
    }

    /// `.toolbar(removing: .sidebarToggle)`: the enclosing split view keeps
    /// no sidebar collapse control (the sidebar stays put); `.title`
    /// accepted. Apply it to the sidebar column's content, as on Apple.
    nonisolated public func toolbar(removing kind: ToolbarDefaultItemKind?) -> some View {
        _ModifiedView(child: self, descend: "toolbarremoving", pure: true) { inner, _ in
            if kind?.kind == .sidebarToggle {
                Runtime.shared.registerFrameEffect(chrome: true) {
                    if Runtime.shared.splitColumnBuilding == "sidebar" { Runtime.shared.sidebarToggleRemoved = true }
                }
            }
            return inner
        }
    }

    /// Pass the policy in before the split lays out its columns. Semantic
    /// hosts receive the same style parameter on their navsplit node.
    nonisolated public func navigationSplitViewStyle<S: NavigationSplitViewStyle>(_ style: S) -> some View {
        _EnvironmentModifier(child: self, descend: "splitstyle") { env in
            env[SplitStyleKey.self] = styleName(style, otherwise: "automatic")
        }
    }

    /// `.onSubmit`: runs when a text field in this subtree submits (Return;
    /// in a multi-line field Enter submits and Shift/Option+Enter inserts a
    /// newline, the Messages-composer shape).
    nonisolated public func onSubmit(of triggers: SubmitTriggers = .text, _ action: @escaping () -> Void) -> some View {
        _EnvironmentModifier(child: self, descend: "submit") { env in env.onSubmit = action }
    }

    /// `.submitLabel`: the keyboard's return-key label (accepted; hosts keep
    /// their default key).
    nonisolated public func submitLabel(_ label: SubmitLabel) -> some View { self }

    /// `.tint`: the accent color for the controls in this subtree (buttons,
    /// toggles, sliders, progress, links); nil restores the system accent.
    nonisolated public func tint(_ color: Color?) -> some View {
        // The subtree reads the tint from the environment (core controls);
        // the node carries it for component hosts.
        let tinted = _EnvironmentModifier(child: self, descend: "tintenv") { env in env.tint = color }
        return _ModifiedView(child: tinted, descend: "tint", pure: true) { inner, _ in
            inner.tint = color
            return inner
        }
    }

    // MARK: Accessibility

    /// `.accessibilityLabel`: what assistive tech reads for this view (and
    /// what UI tests find it by). Set on the view's own node, so a Button
    /// keeps a single accessibility element. Apple's shape: the accessibility
    /// modifiers return `ModifiedContent<Self, AccessibilityAttachmentModifier>`.
    @_disfavoredOverload
    nonisolated public func accessibilityLabel<S: StringProtocol>(_ label: S) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        let label = String(label)
        return modifier(AccessibilityAttachmentModifier(.label, label) { $0.accessibilityLabel = label })
    }

    /// The label as a `Text` (its words; styling means nothing to assistive
    /// tech) or a key (a literal: its markdown read as words).
    nonisolated public func accessibilityLabel(_ label: Text) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibilityLabel(label.content)
    }

    nonisolated public func accessibilityLabel(_ labelKey: LocalizedStringKey) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibilityLabel(Text(labelKey).content)
    }

    @_disfavoredOverload
    nonisolated public func accessibilityHint<S: StringProtocol>(_ hint: S) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        let hint = String(hint)
        return modifier(AccessibilityAttachmentModifier(.hint, hint) { $0.accessibilityHint = hint })
    }

    nonisolated public func accessibilityHint(_ hint: Text) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibilityHint(hint.content)
    }

    nonisolated public func accessibilityHint(_ hintKey: LocalizedStringKey) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibilityHint(Text(hintKey).content)
    }

    @_disfavoredOverload
    nonisolated public func accessibilityValue<S: StringProtocol>(_ value: S) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        let value = String(value)
        return modifier(AccessibilityAttachmentModifier(.value, value) { $0.accessibilityValue = value })
    }

    nonisolated public func accessibilityValue(_ valueDescription: Text) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibilityValue(valueDescription.content)
    }

    nonisolated public func accessibilityValue(_ valueKey: LocalizedStringKey) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibilityValue(Text(valueKey).content)
    }

    /// `.accessibilityAction`: what assistive tech may do with the view (its
    /// default activation, escape, a named custom action). The node carries
    /// it to the host (param "a11yActions"), which offers what its platform
    /// has: Android a named action as a TalkBack custom action, the default
    /// as the node's click, escape as its dismiss.
    nonisolated public func accessibilityAction(_ actionKind: AccessibilityActionKind = .default,
                                                _ handler: @escaping () -> Void) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        let name = actionKind.name
        return modifier(AccessibilityAttachmentModifier { $0.accessibilityActions.append((name: name, handler: handler)) })
    }

    /// `.accessibilityAdjustableAction`: assistive tech may adjust the view
    /// (a pager, a custom slider), calling `handler` with the direction. The
    /// node carries it to the host (param "a11yAdjust"): on Android TalkBack
    /// offers it as "Increase" and "Decrease" actions.
    nonisolated public func accessibilityAdjustableAction(
        _ handler: @escaping (AccessibilityAdjustmentDirection) -> Void
    ) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { $0.accessibilityAdjust = handler })
    }

    nonisolated public func accessibilityAction(named name: Text,
                                                _ handler: @escaping () -> Void) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibilityAction(AccessibilityActionKind(named: name), handler)
    }

    nonisolated public func accessibilityAction(named nameKey: LocalizedStringKey,
                                                _ handler: @escaping () -> Void) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibilityAction(named: Text(nameKey), handler)
    }

    @_disfavoredOverload
    nonisolated public func accessibilityAction<S>(named name: S,
                                                   _ handler: @escaping () -> Void) -> ModifiedContent<Self, AccessibilityAttachmentModifier>
        where S: StringProtocol {
        accessibilityAction(named: Text(String(name)), handler)
    }

    /// `.accessibilityRepresentation`: assistive tech reads this view as the
    /// representation (a custom control as the `Toggle` or `Button` it acts
    /// like). Hosts derive an element from the drawn node, so what crosses
    /// over is the representation's label (and a toggle's value), when it
    /// is a control with a text label or a `Text`; the view draws as itself.
    nonisolated public func accessibilityRepresentation<V: View>(@ViewBuilder representation: () -> V) -> some View {
        let represented = representation() as? _AccessibilityRepresented
        return _ModifiedView(child: self, descend: "a11yrep", pure: true) { inner, _ in
            // Read as the view builds (a toggle's binding, current).
            if let label = represented?._representedLabel, inner.accessibilityLabel == nil {
                inner.accessibilityLabel = label
            }
            if let value = represented?._representedValue, inner.accessibilityValue == nil {
                inner.accessibilityValue = value
            }
            return inner
        }
    }

    nonisolated public func accessibilityIdentifier(_ identifier: String) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier(.identifier, identifier) { $0.accessibilityIdentifier = identifier })
    }

    /// Makes this view one accessibility element: its children's labels
    /// merged into it (`.combine`), replaced by its own (`.ignore`), or kept
    /// as children of a container (`.contain`).
    nonisolated public func accessibilityElement(children: AccessibilityChildBehavior = .ignore) -> some View {
        _ModifiedView(child: self, descend: "a11y", pure: true) { inner, _ in
            inner.accessibilityChildren = children.name
            return inner
        }
    }

    nonisolated public func accessibilityHidden(_ hidden: Bool) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier(.hidden, hidden ? "yes" : "no") { $0.accessibilityHidden = hidden })
    }

    /// `.accessibilityAddTraits` / `.accessibilityRemoveTraits`: `.isHeader`
    /// makes the view a heading, which assistive tech (and a web page's
    /// readers of its HTML) find it by; the other traits are accepted, the
    /// hosts deriving them from the native element.
    nonisolated public func accessibilityAddTraits(_ traits: AccessibilityTraits) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { node in
            if traits.contains(.isHeader), node.accessibilityHeading == nil { node.accessibilityHeading = 0 }
        })
    }

    nonisolated public func accessibilityRemoveTraits(_ traits: AccessibilityTraits) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { node in
            if traits.contains(.isHeader) { node.accessibilityHeading = nil }
        })
    }

    /// `.accessibilityHeading(_:)`: a heading of this level.
    nonisolated public func accessibilityHeading(_ level: AccessibilityHeadingLevel) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { $0.accessibilityHeading = Int(level.rawValue) })
    }

    /// `.ignoresSafeArea()`: lets this view extend under the host's safe
    /// areas. Drawn hosts extend the requested container edges. The keyboard
    /// region alone never extends a view under the status bar or home indicator.
    nonisolated public func ignoresSafeArea(_ regions: SafeAreaRegions = .all, edges: Edge.Set = .all) -> some View {
        _ModifiedView(child: self, descend: "safearea", pure: true) { inner, ctx in
            let box = RenderNode.box(child: inner)
            box.ignoresSafeArea = true
            box.ignoredContainerEdges = regions.contains(.container) ? edges : []
            box.expandsWidth = true
            box.expandsHeight = true
            return box
        }
    }

    /// The pre-iOS 14 spelling.
    nonisolated public func edgesIgnoringSafeArea(_ edges: Edge.Set) -> some View {
        ignoresSafeArea(.all, edges: edges)
    }

    @_disfavoredOverload
    nonisolated public func overlay<Overlay: View>(_ overlay: Overlay, alignment: Alignment = .center) -> some View {
        _ModifiedView(child: self, descend: "overlay", pure: true) { inner, ctx in
            let box = RenderNode.box(child: inner)
            var sub = ctx.descend("overlay-content")
            sub.env.containerAlignment = ContainerAlignment(alignment, layer: true)
            box.overlay = buildLayers(of: overlay, ctx: &sub)
            box.overlayAlignment = alignment
            return box
        }
    }

    nonisolated public func overlay<Overlay: View>(
        alignment: Alignment = .center,
        @ViewBuilder content: () -> Overlay
    ) -> some View {
        overlay(content(), alignment: alignment)
    }

    /// A style over the view, as large as it: `Divider().overlay(.red)`.
    nonisolated public func overlay<S: ShapeStyle>(_ style: S, ignoresSafeAreaEdges edges: Edge.Set = .all) -> some View {
        _ModifiedView(child: self, descend: "overlay", pure: true) { inner, ctx in
            let box = RenderNode.box(child: inner)
            var sub = ctx.descend("overlay-content")
            box.overlay = buildChildren(of: _styleView(style), ctx: &sub)
            for layer in box.overlay { layer.fillEdges = edges }
            return box
        }
    }

    nonisolated public func cornerRadius(_ radius: CGFloat, antialiased: Bool = true) -> some View {
        _ModifiedView(child: self, descend: "radius", pure: true, configure: _roundCorners(radius))
    }

    /// `.clipShape`: a rounded rect rounds the view's corners (a circle or a
    /// capsule fully, the avatar idiom); any other shape clips to the view's
    /// bounds.
    nonisolated public func clipShape<S: Shape>(_ shape: S, style: FillStyle = FillStyle()) -> some View {
        switch shape.shapeKind {
        case .roundedRectangle(let radius):
            return _ModifiedView(child: self, descend: "radius", pure: true, configure: _roundCorners(radius))
        case .circle:
            return _ModifiedView(child: self, descend: "radius", pure: true, configure: _roundCorners(9999, circle: true))
        case .capsule:
            return _ModifiedView(child: self, descend: "radius", pure: true, configure: _roundCorners(9999))
        default:
            return _ModifiedView(child: self, descend: "clipped", pure: true, configure: _clipToBounds)
        }
    }

    /// Clips content to its bounds. For an image this means cropping any
    /// aspect-fill overflow to the frame (the common `.scaledToFill().frame()`
    /// → `.clipped()` idiom).
    nonisolated public func clipped(antialiased: Bool = false) -> some View {
        _ModifiedView(child: self, descend: "clipped", pure: true, configure: _clipToBounds)
    }
}

/// `.cornerRadius`'s node change.
func _roundCorners(_ radius: CGFloat, circle: Bool = false) -> @MainActor (RenderNode, inout BuildContext) -> RenderNode {
    { view, ctx in
        // A clip changes what is seen, not where a touch lands: SwiftUI takes
        // a tap in the corners it cuts from a view that had the gesture
        // first, and from a button. Hosts don't look for one there, so the clip goes inside the
        // gesture's box, as it stands when the gesture comes after it.
        var gestures: [RenderNode] = [], inner = view
        while inner.holdsGestureOnly, inner.children.count == 1 {
            gestures.append(inner)
            inner = inner.children[0]
        }
        // A reused view's box still holds the last build's clip (and those
        // of the clips around this one, which come again).
        var last = gestures.isEmpty ? nil : inner
        while let clip = last, clip.clipOwner != ctx.path { last = clip.clipOwner == nil ? nil : clip.children.first }
        if let last, let content = last.children.first {
            let same = last.cornerRadius == radius && last.hostHints.contains(where: { $0.0 == "clipShape" }) == circle
            if same, last === inner { return view }
            for gesture in gestures { gesture.contentEpoch &+= 1 }
            if same {
                gestures.last?.children = [last]
                return view
            }
            inner = content
        }
        // If this rounds an image (through `.frame`/padding wrappers), round
        // and clip the image itself — host scissor clips can't round.
        propagateImageCornerRadius(inner, radius)
        // Likewise push the radius down to the background-carrying box so
        // self-drawing renderers round the fill itself (the classic
        // `.background(color).cornerRadius(r)` button).
        propagateBackgroundCornerRadius(inner, radius, circle: circle)
        let box = RenderNode.box(child: inner)
        box.cornerRadius = radius
        // Keep the radius for older hosts. A circle fits the shorter side
        // of a rectangle, while a capsule fills both sides.
        if circle { box.hostHints.append(("clipShape", "circle")) }
        // Keep the clip on the outer frame. An image inside padding
        // cannot express this boundary with a radius of its own.
        box.clipsContent = true
        adoptFixedSize(box, from: inner)
        guard let gesture = gestures.last else { return box }
        box.clipOwner = ctx.path
        gesture.children = [box]
        return view
    }
}

/// `.clipped()`'s node change.
@MainActor func _clipToBounds(_ inner: RenderNode, _ ctx: inout BuildContext) -> RenderNode {
    // Component hosts clip the box (param "clip"); an image inside
    // also crops itself for the self-drawing path.
    propagateImageCornerRadius(inner, 0, force: true)
    let box = RenderNode.box(child: inner)
    // What `.offset`, `.scaleEffect`, `.rotationEffect` or `.position` moves
    // is cut where the view was laid out: the edge doesn't move with it.
    // (Nor does the self-drawing path cut anything but a box's content.)
    var cutsItself = false
    switch inner.kind {
    case .box, .image: cutsItself = inner.visualTransforms.isEmpty && inner.positionX == nil
    default: break
    }
    (cutsItself ? inner : box).clipsContent = true
    adoptFixedSize(box, from: inner)
    return box
}

/// A style as a view to draw behind or in something: a colour as itself,
/// any other style as a rectangle filled with it.
func _styleView<S: ShapeStyle>(_ style: S) -> any View {
    if let color = style as? Color { return color }
    return Rectangle().fill(style)
}

extension View {
    nonisolated public func border<S: ShapeStyle>(_ content: S, width: CGFloat = 1) -> some View {
        overlay(_ShapeView(kind: .rectangle, fill: nil, stroke: (resolveStyleColor(content), width)))
    }

    /// Drops a soft shadow behind the view's frame (rounded to any enclosing
    /// `.cornerRadius`). The reimplementation shadows the frame silhouette
    /// rather than the exact content alpha — accurate for cards/containers.
    nonisolated public func shadow(
        color: Color = Color(white: 0, opacity: 0.33),
        radius: CGFloat = 10,
        x: CGFloat = 0,
        y: CGFloat = 0
    ) -> some View {
        _ModifiedView(child: self, descend: "shadow", pure: true) { inner, _ in
            let box = RenderNode.box(child: inner)
            box.shadow = ShadowSpec(color: color, radius: radius, x: x, y: y)
            // Round the shadow to the content's silhouette: its own corner
            // radius, or the shape it draws / is filled with (a Circle
            // background must cast a round shadow, not a square one). Circles
            // and capsules use a fully-rounded sentinel; renderers clamp it
            // to half the resolved size.
            // (A gesture's box holds the clip, whichever came first.)
            var clip = inner
            while clip.holdsGestureOnly, let held = clip.children.first { clip = held }
            box.cornerRadius = clip.clipsContent ? clip.cornerRadius : inner.cornerRadius
            if box.cornerRadius == 0 {
                var silhouette: ShapeKind?
                if case .shape(let shape, _, _) = inner.kind {
                    silhouette = shape
                } else if case .gradient(let shape, _) = inner.kind {
                    silhouette = shape
                } else if let background = inner.background.first {
                    if case .shape(let shape, _, _) = background.kind {
                        silhouette = shape
                    } else if case .gradient(let shape, _) = background.kind {
                        silhouette = shape
                    }
                }
                switch silhouette {
                case .circle, .capsule: box.cornerRadius = 9999
                case .roundedRectangle(let r): box.cornerRadius = r
                case .rectangle, .path, nil: break
                }
            }
            // The silhouette's: a shadow clips nothing, and a tap in a corner
            // lands.
            if box.cornerRadius != 0 { box.hostHints.append(("radiusOf", "shadow")) }
            return box
        }
    }

    // MARK: Environment

    nonisolated public func foregroundColor(_ color: Color?) -> some View {
        _EnvironmentModifier(child: self, descend: "fg") { env in
            if let color {
                env.foregroundColor = color
                env.foregroundColorSet = true
            }
        }
    }

    /// The one form, as SwiftUI's: a colour, or a hierarchical level —
    /// `.foregroundStyle(.primary)` is the level, not `Color.primary` (a
    /// concrete Color overload would capture it), so it follows the
    /// foreground in effect.
    nonisolated public func foregroundStyle(_ style: some ShapeStyle) -> some View {
        // A hierarchical level is a level of the foreground in effect, as
        // SwiftUI's: `.primary` under `.foregroundColor(.green)` is green,
        // `.secondary` green at its opacity; with none set, the system's
        // label colours.
        let unwrapped: any ShapeStyle = (style as? AnyShapeStyle)?.base ?? style
        return _EnvironmentModifier(child: self, descend: "fg") { env in
            env.foregroundColor = styleColor(unwrapped, foreground: env.foregroundColorSet ? env.foregroundColor : nil)
                ?? resolveStyleColor(unwrapped)
            env.foregroundColorSet = true
        }
    }

    /// Two styles: a symbol's primary layer (its glyph) and secondary layer
    /// (the badge a `.fill` symbol draws it on); other content takes the first.
    nonisolated public func foregroundStyle<S1: ShapeStyle, S2: ShapeStyle>(_ primary: S1, _ secondary: S2) -> some View {
        _EnvironmentModifier(child: self, descend: "fg2") { env in
            env.foregroundColor = resolveStyleColor(primary)
            env.foregroundSecondary = resolveStyleColor(secondary)
            env.foregroundColorSet = true
        }
    }

    nonisolated public func font(_ font: Font?) -> some View {
        _EnvironmentModifier(child: self, descend: "font") { env in
            if let font {
                env.font = font
                env.fontSet = true
            }
        }
    }


    /// `.fontWeight(_:)` on any view: the text in it at this weight.
    nonisolated public func fontWeight(_ weight: Font.Weight?) -> some View {
        _EnvironmentModifier(child: self, descend: "fontweight") { env in
            guard let weight else { return }
            env.font = env.font.weight(weight)
            env.fontSet = true
        }
    }

    /// `.italic(_:)` on any view.
    nonisolated public func italic(_ isActive: Bool = true) -> some View {
        _EnvironmentModifier(child: self, descend: "italic") { env in
            guard isActive else { return }
            env.font = env.font.italic()
            env.fontSet = true
        }
    }

    /// `.monospacedDigit()` on any view: its text's digits of one width.
    nonisolated public func monospacedDigit() -> some View {
        _EnvironmentModifier(child: self, descend: "tnum") { env in
            env.font = env.font.monospacedDigit()
            env.fontSet = true
        }
    }

    /// `.monospaced(_:)` on any view.
    nonisolated public func monospaced(_ isActive: Bool = true) -> some View {
        _EnvironmentModifier(child: self, descend: "monospaced") { env in
            guard isActive else { return }
            env.font = env.font.monospaced()
            env.fontSet = true
        }
    }

    /// `.fontDesign(_:)`: the text in it in this design (serif, rounded,
    /// monospaced; nil keeps it).
    nonisolated public func fontDesign(_ design: Font.Design?) -> some View {
        _EnvironmentModifier(child: self, descend: "fontdesign") { env in
            guard let design else { return }
            var font = env.font
            font.design = design
            env.font = font
            env.fontSet = true
        }
    }

    /// Bold when `isActive`; otherwise unchanged.
    nonisolated public func bold(_ isActive: Bool = true) -> some View {
        _EnvironmentModifier(child: self, descend: "bold") { env in
            if isActive {
                env.font = env.font.weight(.bold)
                env.fontSet = true
            }
        }
    }

    /// The view keeps its place in the layout but is not drawn, and is
    /// left out of accessibility (SwiftUI's `hidden()`): measuring views
    /// rely on that.
    nonisolated public func hidden() -> some View {
        _ModifiedView(child: opacity(0).accessibilityHidden(true), descend: _hiddenViewName, pure: true) { inner, _ in inner }
    }

    /// Sets the color scheme for this view and its descendants.
    nonisolated public func preferredColorScheme(_ colorScheme: ColorScheme?) -> some View {
        _EnvironmentModifier(child: self, descend: "scheme", preferred: colorScheme != nil) { env in
            if let colorScheme {
                env.colorScheme = colorScheme
                Runtime.shared.colorScheme = colorScheme
                Runtime.shared.preferredColorScheme = colorScheme
                Runtime.shared.schemeChoosers.insert(Runtime.shared.compositePathStack.last ?? "root")
                Runtime.shared.markBuildVolatile(registersForFrame: true)
            }
        }
    }

    /// A render effect on the view's node, as SwiftUI's is: the views inside
    /// are not built again when it changes (a card faded as it is dragged
    /// keeps its subtree), and an animation of it moves the node alone
    /// (InPlace.swift). Hosts fade the node's subtree.
    nonisolated public func opacity(_ value: Double) -> some View {
        _AnimatableBoxModifier(child: self, descend: "opacity") { box, env, path, now in
            box.opacity = Runtime.shared.animator.value(
                key: path + "#opacity", target: value, animation: env.animation, now: now)
        }
    }

    /// `.layoutPriority(_:)`: in a stack short of room, views of a higher
    /// priority are offered it first (those of lower priority keep only
    /// their minimum, and truncate); 0 by default.
    nonisolated public func layoutPriority(_ value: Double) -> some View {
        _ModifiedView(child: self, descend: "priority", pure: true) { inner, _ in
            inner.layoutPriority = value
            return inner
        }
    }

    // MARK: Interaction

    nonisolated public func onTapGesture(count: Int = 1, perform action: @escaping () -> Void) -> some View {
        _ModifiedView(child: self, descend: "tap", pure: true) { inner, ctx in
            let box = RenderNode.box(child: inner)
            box.holdsGestureOnly = true
            if ctx.env.isEnabled {
                box.tapAction = action
                box.tapCount = max(1, count)
            }
            return box
        }
    }

    nonisolated public func disabled(_ disabled: Bool) -> some View {
        _EnvironmentModifier(child: self, descend: "disabled") { env in
            if disabled {
                env.isEnabled = false
                env.opacity *= 0.45
                env.disabledDimming *= 0.45
            }
        }
    }

    /// Caps descendant text at `limit` lines (clipping the overflow on the
    /// reimplementation; native truncation with an ellipsis on Apple).
    nonisolated public func lineLimit(_ limit: Int?) -> some View {
        _EnvironmentModifier(child: self, descend: "linelimit") { env in
            env.lineLimit = limit
        }
    }

    /// The ranged form (`.lineLimit(1...6)`): caps descendant text at the
    /// upper bound, and bounds a growing `TextField(_:text:axis: .vertical)`
    /// between the two (it starts at `lowerBound` lines and grows to
    /// `upperBound` before scrolling internally).
    nonisolated public func lineLimit(_ range: ClosedRange<Int>) -> some View {
        _EnvironmentModifier(child: self, descend: "linelimit") { env in
            env.lineLimit = range.upperBound
            env.lineRange = range
        }
    }

    /// At least `limit.lowerBound` lines, as many more as the text needs
    /// (`.lineLimit(1...)`: a growing field with no ceiling). The hosts take
    /// a field's bounds as numbers of lines; a thousand stands for none.
    nonisolated public func lineLimit(_ limit: PartialRangeFrom<Int>) -> some View {
        _EnvironmentModifier(child: self, descend: "linelimit") { env in
            env.lineLimit = nil
            env.lineRange = limit.lowerBound ... max(limit.lowerBound, 1000)
        }
    }

    /// At most `limit.upperBound` lines (`.lineLimit(...3)`).
    nonisolated public func lineLimit(_ limit: PartialRangeThrough<Int>) -> some View {
        lineLimit(1 ... max(1, limit.upperBound))
    }

    /// Where a tap lands and its press shows. Every view's full layout bounds
    /// are already hit-testable on the reimplementation (DOM elements and
    /// the runtime's rect-based tap regions don't distinguish transparent
    /// pixels), which is what `.contentShape(Rectangle())` asks for. A
    /// rounded rectangle, a capsule or a circle goes to the view's tap
    /// (param "contentShape"): Android bounds a button's ripple and its taps
    /// by it. An app's own shape is taken as its bounds.
    nonisolated public func contentShape<S: Shape>(_ shape: S, eoFill: Bool = false) -> some View {
        let value: String?
        switch shape.shapeKind {
        case .roundedRectangle(let radius): value = "rr:\(Double(radius))"
        case .capsule: value = "capsule"
        case .circle: value = "circle"
        default: value = nil
        }
        return _ModifiedView(child: self, descend: "contentshape", pure: true) { inner, _ in
            if let value { markContentShape(inner, value) }
            return inner
        }
    }

    /// Fixes the view at its ideal size on the given axes, whatever its
    /// parent proposes (a `Text` measured in a background, a label that
    /// must not wrap). Only the horizontal axis needs a node: the layout
    /// never compresses text below its natural height (a flex column
    /// doesn't shrink children), so the common
    /// `.fixedSize(horizontal: false, vertical: true)` already holds and
    /// stays the view as it was. The wrapper carries `fixed` ("h" or "hv")
    /// for every renderer: the Swift layout proposes nothing on those axes,
    /// the DOM renderer sizes the box at `max-content`, Compose wraps
    /// the content unbounded.
    nonisolated public func fixedSize(horizontal: Bool = true, vertical: Bool = true) -> some View {
        _ModifiedView(child: self, descend: "fixed", pure: true) { inner, _ in
            // Either axis: a vertical-only one (text as tall as its lines
            // beside something, in a list cell) matters to native hosts.
            guard horizontal || vertical else { return inner }
            let box = RenderNode.box(child: inner)
            box.fixedSize = (horizontal ? "h" : "") + (vertical ? "v" : "")
            return box
        }
    }

    /// Where scroll content rests by default (`.defaultScrollAnchor(.bottom)`
    /// for a chat log): the enclosing scroll starts at the anchor and stays
    /// pinned there while the user is at that edge and content grows. Walks
    /// through wrapper boxes to the first scroll node (like the image-frame
    /// propagation above).
    // Apple shipped this in iOS 17 / macOS 14, so it is spelled that way
    // here too: on Apple the rules must be Apple's, whichever renderer is
    // drawing. The attribute names only Apple's platforms, so the `*` case
    // covers the ones we implement ourselves and it costs them nothing.
    #if !ISOMER_COMPILED_FEATURE
    @available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
    #endif
    nonisolated public func defaultScrollAnchor(_ anchor: UnitPoint?) -> some View {
        _ModifiedView(child: self, descend: "scrollanchor", pure: true) { inner, _ in
            var current: RenderNode? = inner
            while let n = current {
                if case .scroll = n.kind {
                    n.scrollAnchor = anchor
                    n.scrollAlignment = anchor
                    n.noteListAnchor()
                    break
                }
                if case .box = n.kind, n.children.count == 1 {
                    current = n.children.first
                } else {
                    break
                }
            }
            return inner
        }
    }

    /// `.defaultScrollAnchor(_:for:)`: the anchor for one role — where the
    /// scroll starts (`.initialOffset`), where it stays as its content or
    /// size changes (`.sizeChanges`), or how content smaller than it sits
    /// (`.alignment`). The first two are the anchor hosts already keep (open
    /// at it, and hold it as content grows while the reader is there).
    #if !ISOMER_COMPILED_FEATURE
    @available(iOS 18.0, macOS 15.0, tvOS 18.0, watchOS 11.0, *)
    #endif
    nonisolated public func defaultScrollAnchor(_ anchor: UnitPoint?, for role: ScrollAnchorRole) -> some View {
        _ModifiedView(child: self, descend: "scrollanchor-\(role.name)", pure: true) { inner, _ in
            var current: RenderNode? = inner
            while let n = current {
                if case .scroll = n.kind {
                    if role == .alignment {
                        n.scrollAlignment = anchor
                    } else {
                        n.scrollAnchor = anchor
                        // Which role it is, for hosts with the roles (param
                        // anchorFor): opening at it, or holding it.
                        n.scrollAnchorRole = role.name
                        n.noteListAnchor()
                    }
                    break
                }
                if case .box = n.kind, n.children.count == 1 {
                    current = n.children.first
                } else {
                    break
                }
            }
            return inner
        }
    }

    // MARK: Lifecycle

    /// `.task { }`: starts an async task when the view appears and cancels
    /// it when the view disappears, as SwiftUI does. The closure runs as the
    /// actor it is written in (a view's: the main actor).
    nonisolated public func task(name: String? = nil, priority: TaskPriority = .userInitiated,
                                 file: String = #fileID, line: Int = #line,
                     @_inheritActorContext _ action: @escaping @Sendable () async -> Void) -> some View {
        _TaskModifier(child: self, id: nil, priority: priority, action: action)
    }

    /// `.task(id:)`: the same, and when `id` changes the running task is
    /// cancelled and a new one started.
    nonisolated public func task<T: Equatable>(id: T, name: String? = nil, priority: TaskPriority = .userInitiated,
                                               file: String = #fileID, line: Int = #line,
                                   @_inheritActorContext _ action: @escaping @Sendable () async -> Void) -> some View {
        _TaskModifier(child: self, id: AnyEquatableBox(id), priority: priority, action: action)
    }

    nonisolated public func onAppear(perform action: (() -> Void)? = nil) -> some View {
        _ModifiedView(child: self, descend: "appear", pure: true) { inner, ctx in
            let box = RenderNode.box(child: inner)
            box.identityPath = ctx.path + "/appear"
            box.onAppear = action
            return box
        }
    }

    nonisolated public func onDisappear(perform action: (() -> Void)? = nil) -> some View {
        _ModifiedView(child: self, descend: "disappear", pure: true) { inner, ctx in
            let box = RenderNode.box(child: inner)
            box.identityPath = ctx.path + "/disappear"
            box.onDisappear = action
            return box
        }
    }

    /// Runs `action` after the frame whenever `value` differs from its value
    /// in the previous build (not on first appearance, nor when the view
    /// comes back after leaving the tree), matching SwiftUI.
    nonisolated public func onChange<V: Equatable>(
        of value: V,
        perform action: @escaping (V) -> Void
    ) -> some View {
        _OnChangeView(child: self, value: value, initial: false) { _, new in action(new) }
    }

    /// The iOS 17 form: `action` gets the old value and the new one. With
    /// `initial`, it also runs on first appearance (old and new the same).
    nonisolated public func onChange<V: Equatable>(
        of value: V,
        initial: Bool = false,
        _ action: @escaping (_ oldValue: V, _ newValue: V) -> Void
    ) -> some View {
        _OnChangeView(child: self, value: value, initial: initial, action: action)
    }

    /// `action` with what `transform` reads of the view's geometry, when the
    /// view first has a size and whenever that changes: a reader behind the
    /// view, the size it is given the view's.
    nonisolated public func onGeometryChange<T: Equatable & Sendable>(
        for type: T.Type, of transform: @escaping @Sendable (GeometryProxy) -> T, action: @escaping (T) -> Void
    ) -> some View {
        background(GeometryReader { proxy in
            Color.clear.onChange(of: transform(proxy), initial: true) { _, new in action(new) }
        })
    }

    /// The same, with the value before the change.
    nonisolated public func onGeometryChange<T: Equatable & Sendable>(
        for type: T.Type, of transform: @escaping @Sendable (GeometryProxy) -> T, action: @escaping (T, T) -> Void
    ) -> some View {
        background(GeometryReader { proxy in
            Color.clear.onChange(of: transform(proxy), initial: true) { old, new in action(old, new) }
        })
    }

    /// The iOS 17 form that takes no values.
    nonisolated public func onChange<V: Equatable>(
        of value: V,
        initial: Bool = false,
        _ action: @escaping () -> Void
    ) -> some View {
        _OnChangeView(child: self, value: value, initial: initial) { _, _ in action() }
    }
}

/// The value an `.onChange` last saw, and the node that keeps it (the value
/// goes when that node leaves the tree).
struct _OnChangeValue {
    let value: Any
    /// Whether what it is on was there.
    var shown = true
    weak var node: RenderNode?
}

struct _OnChangeView<Child: View, V: Equatable> {
    let child: Child
    let value: V
    let initial: Bool
    let action: (V, V) -> Void
    /// On its own, for several views (AroundViews.swift): whether there is
    /// one. Nil around a view.
    var shown: Bool?

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _OnChangeView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let key = ctx.path + "/onchange"
        let last = Runtime.shared.onChangeStore[key]
        let previous = last?.value as? V
        Runtime.shared.onChangeStore[key] = _OnChangeValue(value: value, shown: shown ?? true)
        // On its own no view of the tree holds its value: it stays as an
        // app view's state does, while its place is built (State.swift).
        if shown != nil {
            Runtime.shared.noteStateOwner(key, type: ObjectIdentifier(_OnChangeValue.self), storage: ctx.storage)
        }
        let action = self.action
        let value = self.value
        // Queued during a frame's build, an action runs in the build passes
        // that follow. Queued as the tree is handed to the renderer (a
        // GeometryReader's content, built as it is encoded), after those
        // passes, it runs with the frame's deferred actions, which then ask
        // for a frame (an `.onGeometryChange` measured once never acted).
        // Outside any frame, a frame is asked for.
        let runtime = Runtime.shared
        var pending: (() -> Void)?
        if let previous, previous != value {
            pending = { action(previous, value) }
        } else if initial, shown != false, previous == nil || last?.shown == false {
            pending = { action(value, value) }
        }
        if let pending {
            if runtime.buildingFrame {
                runtime.onChangeActions.append(pending)
            } else if runtime.renderingTree {
                runtime.deferredActions.append(pending)
            } else {
                runtime.onChangeActions.append(pending)
                runtime.requestFrame()
            }
        }
        var sub = ctx.descend("onchange")
        let inner = buildNode(view: child, ctx: &sub)
        // The value kept is the view's while it is in the tree: its key rides
        // on the child's node, and when that node leaves (a screen popped, a
        // branch no longer taken) the lifecycle that runs onDisappear lets the
        // value go, so a view put back in the same place starts afresh, as
        // SwiftUI's does, rather than reporting a change against the value its
        // predecessor last saw. On the child's node, not a box of its own:
        // a level per `.onChange` deepened the full example app's recursion
        // past the interpreter's stack (WAMR's, the engine before WasmKit).
        // Made again on the node a partial frame builds in place
        // (InPlace.swift), as a modifier's in-place change is.
        let keep: @MainActor (RenderNode, inout BuildContext) -> RenderNode = { node, _ in
            if !node.onChangeKeys.contains(key) { node.onChangeKeys.append(key) }
            Runtime.shared.onChangeStore[key]?.node = node
            return node
        }
        var outer = ctx
        let node = keep(inner, &outer)
        if let site = inner.rebuildSite {
            site.mutators.append(_NodeMutator(configure: keep, ctx: ctx))
        }
        return node
    }
}

// MARK: - Advisory no-ops (API compatibility)

extension View {
    /// How the view comes and goes when it is inserted or removed under an
    /// animation. Accepted so shared source needs no `#if`; the view comes
    /// and goes at once (the hosts do not animate insertions yet). Missing,
    /// a `.transition` in a long modifier chain left the type checker trying
    /// every overload of the rest until it gave up on the expression.
    nonisolated public func transition(_ transition: AnyTransition) -> some View { self }
}

/// SwiftUI's transitions, as values `.transition(_:)` takes.
public struct AnyTransition: Sendable {
    let name: String

    public static let identity = AnyTransition(name: "identity")
    public static let opacity = AnyTransition(name: "opacity")
    public static let scale = AnyTransition(name: "scale")
    public static let slide = AnyTransition(name: "slide")
    public static func scale(scale: CGFloat, anchor: UnitPoint = .center) -> AnyTransition { AnyTransition(name: "scale") }
    public static func move(edge: Edge) -> AnyTransition { AnyTransition(name: "move") }
    public static func push(from edge: Edge) -> AnyTransition { AnyTransition(name: "push") }
    public static func offset(_ offset: CGSize) -> AnyTransition { AnyTransition(name: "offset") }
    public static func offset(x: CGFloat = 0, y: CGFloat = 0) -> AnyTransition { AnyTransition(name: "offset") }
    public static func asymmetric(insertion: AnyTransition, removal: AnyTransition) -> AnyTransition {
        AnyTransition(name: insertion.name + "|" + removal.name)
    }
    public func combined(with other: AnyTransition) -> AnyTransition { AnyTransition(name: name + "+" + other.name) }
    public func animation(_ animation: Animation?) -> AnyTransition { self }
}

/// `Transaction` / `withTransaction`: the reimplementation's animation
/// system keys off `withAnimation`; a transaction with `disablesAnimations`
/// runs the body without an implicit animation, otherwise with its animation.
public struct Transaction: Sendable {
    public var animation: Animation?
    public var disablesAnimations = false

    public init(animation: Animation? = nil) {
        self.animation = animation
    }
}

public func withTransaction<Result>(_ transaction: Transaction, _ body: () throws -> Result) rethrows -> Result {
    let previous = Runtime.shared.transactionAnimation
    Runtime.shared.transactionAnimation = transaction.disablesAnimations ? nil : transaction.animation
    defer {
        Runtime.shared.requestFrame()
        Runtime.shared.transactionAnimation = previous
    }
    return try body()
}


/// `.scrollBounceBehavior` behaviors.
public struct ScrollBounceBehavior: Sendable {
    let name: String
    public static let automatic = ScrollBounceBehavior(name: "automatic")
    public static let always = ScrollBounceBehavior(name: "always")
    public static let basedOnSize = ScrollBounceBehavior(name: "basedOnSize")
}

/// `.scrollDismissesKeyboard` modes.
public struct ScrollDismissesKeyboardMode: Sendable {
    let name: String
    public static let automatic = ScrollDismissesKeyboardMode(name: "automatic")
    public static let immediately = ScrollDismissesKeyboardMode(name: "immediately")
    public static let interactively = ScrollDismissesKeyboardMode(name: "interactively")
    public static let never = ScrollDismissesKeyboardMode(name: "never")
}

/// What submits (`.onSubmit(of:)`): a text field's Return, a search.
public struct SubmitTriggers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let text = SubmitTriggers(rawValue: 1 << 0)
    public static let search = SubmitTriggers(rawValue: 1 << 1)
}

/// SwiftUI's return-key labels (accepted for source compatibility).
public struct SubmitLabel: Sendable {
    enum Kind: Hashable, Sendable { case done, go, send, join, route, search, `return`, next, `continue` }
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }
    public static let done = SubmitLabel(.done)
    public static let go = SubmitLabel(.go)
    public static let send = SubmitLabel(.send)
    public static let join = SubmitLabel(.join)
    public static let route = SubmitLabel(.route)
    public static let search = SubmitLabel(.search)
    public static let `return` = SubmitLabel(.`return`)
    public static let next = SubmitLabel(.next)
    public static let `continue` = SubmitLabel(.`continue`)
}

/// How deep a heading is among a screen's headings.
@frozen public enum AccessibilityHeadingLevel: UInt, Sendable {
    case unspecified = 0, h1, h2, h3, h4, h5, h6
}

/// SwiftUI's accessibility traits (`.isHeader` reaches the hosts; the rest
/// are accepted for source compatibility).
public struct AccessibilityTraits: SetAlgebra, Sendable {
    var bits: UInt64
    init(bits: UInt64) { self.bits = bits }
    public init() { bits = 0 }
    public static let isButton = AccessibilityTraits(bits: 1 << 0)
    public static let isHeader = AccessibilityTraits(bits: 1 << 1)
    public static let isSelected = AccessibilityTraits(bits: 1 << 2)
    public static let isLink = AccessibilityTraits(bits: 1 << 3)
    public static let isSearchField = AccessibilityTraits(bits: 1 << 4)
    public static let isImage = AccessibilityTraits(bits: 1 << 5)
    public static let playsSound = AccessibilityTraits(bits: 1 << 6)
    public static let isKeyboardKey = AccessibilityTraits(bits: 1 << 7)
    public static let isStaticText = AccessibilityTraits(bits: 1 << 8)
    public static let isSummaryElement = AccessibilityTraits(bits: 1 << 9)
    public static let updatesFrequently = AccessibilityTraits(bits: 1 << 10)
    public static let startsMediaSession = AccessibilityTraits(bits: 1 << 11)
    public static let allowsDirectInteraction = AccessibilityTraits(bits: 1 << 12)
    public static let causesPageTurn = AccessibilityTraits(bits: 1 << 13)
    public static let isModal = AccessibilityTraits(bits: 1 << 14)
    public static let isToggle = AccessibilityTraits(bits: 1 << 15)
    public static let isTabBar = AccessibilityTraits(bits: 1 << 16)

    public typealias Element = AccessibilityTraits
    public typealias ArrayLiteralElement = AccessibilityTraits
    public static func == (a: AccessibilityTraits, b: AccessibilityTraits) -> Bool { a.bits == b.bits }
    public func contains(_ member: AccessibilityTraits) -> Bool { bits & member.bits == member.bits }
    public func union(_ other: AccessibilityTraits) -> AccessibilityTraits { AccessibilityTraits(bits: bits | other.bits) }
    public func intersection(_ other: AccessibilityTraits) -> AccessibilityTraits { AccessibilityTraits(bits: bits & other.bits) }
    public func symmetricDifference(_ other: AccessibilityTraits) -> AccessibilityTraits { AccessibilityTraits(bits: bits ^ other.bits) }
    @discardableResult
    public mutating func insert(_ newMember: AccessibilityTraits) -> (inserted: Bool, memberAfterInsert: AccessibilityTraits) {
        let inserted = !contains(newMember)
        bits |= newMember.bits
        return (inserted, newMember)
    }
    @discardableResult
    public mutating func remove(_ member: AccessibilityTraits) -> AccessibilityTraits? {
        guard contains(member) else { return nil }
        bits &= ~member.bits
        return member
    }
    @discardableResult
    public mutating func update(with newMember: AccessibilityTraits) -> AccessibilityTraits? {
        let present = contains(newMember)
        bits |= newMember.bits
        return present ? newMember : nil
    }
    public mutating func formUnion(_ other: AccessibilityTraits) { bits |= other.bits }
    public mutating func formIntersection(_ other: AccessibilityTraits) { bits &= other.bits }
    public mutating func formSymmetricDifference(_ other: AccessibilityTraits) { bits ^= other.bits }
}

/// The safe-area regions `.ignoresSafeArea` can opt out of (accepted for
/// source compatibility; hosts treat every region alike).
public struct SafeAreaRegions: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let container = SafeAreaRegions(rawValue: 1)
    public static let keyboard = SafeAreaRegions(rawValue: 2)
    public static let all: SafeAreaRegions = [.container, .keyboard]
}

/// Type-erased equality for `.task(id:)`.
struct AnyEquatableBox: Equatable {
    let value: Any
    let equals: (Any) -> Bool
    init<T: Equatable>(_ value: T) {
        self.value = value
        self.equals = { ($0 as? T) == value }
    }
    static func == (lhs: AnyEquatableBox, rhs: AnyEquatableBox) -> Bool { lhs.equals(rhs.value) }
}

struct _TaskModifier<Child: View> {
    let child: Child
    let id: AnyEquatableBox?
    let priority: TaskPriority
    let action: @Sendable () async -> Void
    /// Around one of several views (AroundViews.swift): the place of them
    /// all, whose one task it is.
    var all: String?

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _TaskModifier: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        // The task belongs to the view at this build path: started when it
        // appears, cancelled when it disappears, and — with an id — cancelled
        // and started again when the id changes while the view is up.
        let key = (all ?? ctx.path) + "#task"
        var sub = ctx.descend("task")
        let box = RenderNode.box(child: buildNode(view: child, ctx: &sub))
        box.identityPath = ctx.path + "/task"
        let action = self.action
        let priority = self.priority
        let start = { Runtime.shared.startViewTask(key: key, priority: priority, action) }
        let end = {
            Runtime.shared.endViewTask(key: key)
            Runtime.shared.taskIDs[key] = nil
        }
        if let all {
            let path = ctx.path
            box.onAppear = { Runtime.shared.partAppeared(path, of: all, start) }
            box.onDisappear = { Runtime.shared.partDisappeared(path, of: all, end) }
        } else {
            box.onAppear = start
            box.onDisappear = end
        }
        if let id {
            let previous = Runtime.shared.taskIDs[key]
            Runtime.shared.taskIDs[key] = id
            if let previous, previous != id {
                Runtime.shared.deferredActions.append { Runtime.shared.startViewTask(key: key, priority: priority, action) }
            }
        }
        return box
    }
}

/// How an accessibility element treats its children (`.accessibilityElement`).
public struct AccessibilityChildBehavior: Hashable, Sendable {
    let name: String
    public static let ignore = AccessibilityChildBehavior(name: "ignore")
    public static let contain = AccessibilityChildBehavior(name: "contain")
    public static let combine = AccessibilityChildBehavior(name: "combine")
}

/// What a `.defaultScrollAnchor(_:for:)` anchor is for.
public struct ScrollAnchorRole: Hashable, Sendable {
    let name: String
    public static let initialOffset = ScrollAnchorRole(name: "initialOffset")
    public static let sizeChanges = ScrollAnchorRole(name: "sizeChanges")
    public static let alignment = ScrollAnchorRole(name: "alignment")
}


// The view conformances, in extensions: declared on the type itself they
// would make the whole type main-actor isolated (see `View`).
extension _ModifiedView: View {
    // A `package` type: the internal primitives' default can't answer for
    // it (View.swift), so it says what it is here.
    package static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }
}
extension _EnvironmentModifier: View {}
extension _OnChangeView: View {}
extension _TaskModifier: View {}


/// Apple's: what the accessibility modifiers attach to a view. Isomer's sets
/// the attributes on the view's own node (a Button keeps one element).
public struct AccessibilityAttachmentModifier {
    let attachment: _AccessibilityAttachment

    nonisolated init(_ attach: @escaping @MainActor (RenderNode) -> Void) {
        attachment = _AccessibilityAttachment(attribute: nil, value: "", attach: attach)
    }

    nonisolated init(_ attribute: _AccessibilityAttachment.Attribute, _ value: String, _ attach: @escaping @MainActor (RenderNode) -> Void) {
        attachment = _AccessibilityAttachment(attribute: attribute, value: value, attach: attach)
    }
}

/// What a modifier attaches. One that sets an attribute to a value is the
/// same as another that does (a list's rows with identifiers are kept from
/// frame to frame); one with a handler is never the same.
struct _AccessibilityAttachment: Equatable {
    enum Attribute { case label, hint, value, identifier, hidden }
    let attribute: Attribute?
    let value: String
    let attach: @MainActor (RenderNode) -> Void

    static func == (a: Self, b: Self) -> Bool {
        a.attribute != nil && a.attribute == b.attribute && a.value == b.value
    }
}

extension AccessibilityAttachmentModifier: ViewModifier {
    public func body(content: Content) -> some View {
        let attach = attachment.attach
        return _ModifiedView(child: content, descend: "a11y", pure: true) { inner, _ in
            attach(inner)
            return inner
        }
    }
}

/// What an `accessibilityRepresentation` carries over from the view it is
/// given: its words, and a toggle's state.
protocol _AccessibilityRepresented {
    var _representedLabel: String? { get }
    var _representedValue: String? { get }
}

extension _AccessibilityRepresented {
    var _representedValue: String? { nil }
}

extension Text: _AccessibilityRepresented {
    var _representedLabel: String? { content }
}

extension Button: _AccessibilityRepresented {
    var _representedLabel: String? { (label as? Text)?.content }
}

extension Toggle: _AccessibilityRepresented {
    var _representedLabel: String? { (label as? Text)?.content }
    var _representedValue: String? { isOn.wrappedValue ? "1" : "0" }
}

/// The kinds of action `accessibilityAction` names: the view's default
/// activation, escape, the magic tap, delete, showing a menu, or a custom
/// action by its name.
/// Which way assistive tech adjusts a view (`accessibilityAdjustableAction`).
public enum AccessibilityAdjustmentDirection: Sendable {
    case increment
    case decrement
}

public struct AccessibilityActionKind: Equatable, Sendable {
    let name: String

    public static let `default` = AccessibilityActionKind(name: "default")
    public static let escape = AccessibilityActionKind(name: "escape")
    public static let magicTap = AccessibilityActionKind(name: "magicTap")
    public static let delete = AccessibilityActionKind(name: "delete")
    public static let showMenu = AccessibilityActionKind(name: "showMenu")

    init(name: String) { self.name = name }

    public init(named name: Text) { self.name = "named:" + name.content }
}
