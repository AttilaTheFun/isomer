// Drawn-chrome expansion for the self-drawing path.
//
// The build produces ONE canonical tree for every renderer: framework chrome
// (nav/tab bars, search fields, toggles, pickers, menus, date pickers, media
// surfaces, images) is always emitted as semantic `hostView` nodes — the form
// component systems consume. `Runtime.drawTree` calls `expandDrawnChrome`
// before layout to replace those nodes with their drawn implementations, so
// the display list draws all chrome itself (identically on every GPU
// backend) without the core ever asking the renderer what it is.
//
// Expansion rebuilds each drawn view with a `BuildContext` rooted at the
// spec's stable id, so path-keyed `@State` inside drawn chrome (an open
// popup, a stepper) survives across frames exactly as it did when the chrome
// was built inline.

/// A whole feature can be a control without a parent slot. The drawing
/// root may change, but the driver and guest patches keep the original root.
/// Inline controls and still images need no presentation. Menus register one
/// during a build, and a retained tree can be laid out more than once.
@MainActor
func expandedDrawingRoot(_ source: RenderNode) -> RenderNode {
    if case .hostView(let spec) = source.kind {
        if spec.kind == "image" {
            // Keep the source as the wire root for subsequent guest patches.
            let still = RenderNode(kind: drawnImage(spec))
            still.imageCornerRadius = source.imageCornerRadius
            still.imageInterpolation = source.imageInterpolation
            still.imageTint = source.imageTint
            still.imageHandle = source.imageHandle
            return carryingAttributes(from: source, to: still)
        }
        if let view = inlineControl(for: spec, tint: source.tint) {
            return drawnSubtree(view, spec: spec, replacing: source)
        }
    }
    expandDrawnChrome(source)
    return source
}

private func drawnImage(_ spec: HostViewSpec) -> RenderNode.Kind {
    .image(source: spec.value, isRemote: spec.value.hasPrefix("http"), resizable: true, scaling: .fit)
}

@MainActor
private func inlineControl(for spec: HostViewSpec, tint: Color?) -> (any View)? {
    let value = spec.value
    let onChange = spec.onChange
    switch spec.kind {
    case "toggle":
        return DrawnToggle(on: value == "1", disabled: spec.params["disabled"] == "1", tint: tint,
                           onToggle: { onChange?(value == "1" ? "0" : "1") })
    case "picker" where spec.params["style"] == "segmented":
        return DrawnSegmented(options: spec.options, selectedIndex: Int(value) ?? 0,
                              disabled: spec.params["disabled"] == "1",
                              fillsRow: spec.params["formRow"] == "1",
                              onSelect: { onChange?(String($0)) })
    default:
        return nil
    }
}

@MainActor
func expandDrawnChrome(_ node: RenderNode) {
    // Expanded already, and nothing below it put in since: not walked again
    // (a frame built in place walks the views it built, not the tree).
    if node.chromeExpandedAt == node.contentEpoch { return }
    defer { node.chromeExpandedAt = node.contentEpoch }
    if node.buttonStyleName != nil { DrawnButton.configure(node) }
    if #available(iOS 26, *), node.symbolIsImage, node.color.systemName == "accentColor",
       Renderer.current.componentStyle == .swiftUI {
        node.color = .swiftControlAccent.opacity(node.color.systemOpacity)
    }
    for (index, retained) in node.children.enumerated() {
        var child = retained
        // The guest can replace the content alone, including switching
        // a split column between its static and scrolling large title.
        if let source = retained.semanticNode, case .hostView(let bar) = source.kind,
           bar.kind == "navbar", bar.params["large"] == "1", bar.params["fixedHeadline"] != "1" {
            let path = node.children.last.flatMap(firstVerticalScroll).map { $0.identityPath ?? "" }
            if drawnTitlePath(retained) != path { child = source }
        }
        if case .hostView(let spec) = child.kind {
            switch spec.kind {
            case "image":
                // Straight kind swap: the draw pass decodes SVG/GIF stills at
                // the GPU layer; no native <img> element exists here.
                child.kind = drawnImage(spec)
                continue
            default:
                if let view = drawnChromeView(for: spec, parent: node, replacing: child) {
                    node.children[index] = drawnSubtree(view, spec: spec, replacing: child)
                    // (Its layout kept from before is not its layout now.)
                    node.layoutMutations &+= 1
                    continue
                }
            }
        }
        expandDrawnChrome(child)
    }
}

// Look only in this bar's own content. Re-expanding a changed bar
// recreates the title and any platform background from one scroll path.
private func drawnTitlePath(_ node: RenderNode) -> String? {
    if let path = node.inlineTitleScrollPath { return path }
    for child in node.children where child.semanticNode == nil {
        if let path = drawnTitlePath(child) { return path }
    }
    return nil
}

/// The drawn implementation of a semantic chrome spec, or nil for specs the
/// host owns natively (maps via `drawHostView`, app-authored representables).
@MainActor
private func drawnChromeView(for spec: HostViewSpec, parent: RenderNode, replacing child: RenderNode) -> (any View)? {
    if let control = inlineControl(for: spec, tint: child.tint) { return control }
    let value = spec.value
    let onChange = spec.onChange
    switch spec.kind {
    case "navbar":
        let split = { (key: String) -> [String] in
            (spec.params[key] ?? "").split(separator: "\n").map(String.init)
        }
        let disabled = { (key: String) -> Set<Int> in
            Set((spec.params[key] ?? "").split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                .filter { $0.element == "1" }.map(\.offset))
        }
        let leading = split("leading"), trailing = split("trailingItems")
        // The host may scroll a retained tree without another guest patch.
        // The bar and its content are siblings in the navigation column.
        // A fixed headline below the bar needs no second title as it scrolls.
        let fixedHeadline = spec.params["fixedHeadline"] == "1"
        let large = !fixedHeadline && spec.params["large"] == "1"
        let scroll = large ? parent.children.last.flatMap(firstVerticalScroll) : nil
        let symbols = { (side: String) in
            (spec.params[side + "Symbols"] ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        }
        return DrawnNavBar(
            title: fixedHeadline ? "" : (spec.params["title"] ?? ""),
            inlineAlpha: large ? (Double(spec.params["inlineAlpha"] ?? "") ?? 1) : 1,
            scrollPath: scroll.map { $0.identityPath ?? "" },
            leadingSymbols: symbols("leading"),
            trailingSymbols: symbols("trailing"),
            barBackground: fixedHeadline ? .clear : .barBackground,
            sidebar: spec.params["sidebar"] == "1",
            splitDetail: spec.params["splitDetail"] == "1",
            showsBack: spec.params["back"] == "1",
            leading: leading,
            trailing: trailing,
            leadingDisabled: disabled("leadingDisabled"),
            trailingDisabled: disabled("trailingDisabled"),
            leadingStyles: _BarItemStyle.parse(spec.params, side: "leading", count: leading.count),
            trailingStyles: _BarItemStyle.parse(spec.params, side: "trailing", count: trailing.count),
            onBack: { onChange?("back") },
            onLeading: { onChange?("leading:\($0)") },
            onTrailing: { onChange?("trailingItem:\($0)") }
        )
    case "tabbar":
        var items: [WindowsTabItem] = []
        var index = 0
        while let label = spec.params["label\(index)"] {
            items.append(WindowsTabItem(label: label, icon: spec.params["icon\(index)"] ?? "",
                                        symbol: spec.params["symbol\(index)"] ?? "",
                                        badge: spec.params["badge\(index)"] ?? ""))
            index += 1
        }
        return DrawnTabBar(
            items: items,
            selected: Int(value) ?? 0,
            onSelect: { onChange?(String($0)) }
        )
    case "search":
        return DrawnSearchField(spec: SearchSpec(
            prompt: spec.params["prompt"] ?? "",
            get: { value },
            set: { onChange?($0) }
        ))
    case "picker" where spec.params["style"] == "inline" && spec.params["formRow"] == "1":
        return DrawnInlinePicker(
            title: spec.params["labelsHidden"] == "1" ? "" : spec.params["title"] ?? "",
            options: spec.options, selectedIndex: Int(value) ?? 0, tint: child.tint,
            onSelect: { onChange?(String($0)) }
        ).disabled(spec.params["disabled"] == "1")
    case "picker":
        let selected = Int(value) ?? 0
        let label = spec.options.indices.contains(selected)
            ? spec.options[selected] : (spec.params["title"] ?? "")
        let list = DrawnPopUpList(
            label: label,
            rows: spec.options.map { DrawnPopUpList.Row(title: $0) },
            selectedIndex: selected,
            onSelect: { onChange?(String($0)) }
        ).disabled(spec.params["disabled"] == "1")
        // In a Form's row its title leads and its value trails.
        guard spec.params["formRow"] == "1", spec.params["labelsHidden"] != "1",
              let title = spec.params["title"], !title.isEmpty else { return list }
        return HStack(spacing: 8) {
            Text(title).foregroundColor(.primary)
            Spacer(minLength: 0)
            list
        }
    case "menu":
        // The drawn button reuses the label. Expand its own controls and
        // native image nodes before the button takes the menu's place.
        expandDrawnChrome(child)
        // Options carry the label at index 0; actions are 1-based.
        return DrawnPopUpList(
            label: spec.params["label"] ?? "Menu",
            menuStyle: spec.params["menuStyle"] ?? "automatic",
            menuLabel: child.children.first,
            hideIndicator: spec.params["indicator"] == "hidden",
            rows: menuRows(spec),
            layout: spec.params["layout"].map(MenuContents.decoded),
            selectedIndex: nil,
            onSelect: { onChange?(String($0 + 1)) }
        )
    case "datepicker" where !child.children.isEmpty:
        // A month in place: drawn by what is in it, whose own chrome is
        // expanded before it takes the picker's place. In a box of its own:
        // what is drawn names the picker as what it stands for, and the
        // picker's own child would then be the picker again, without end.
        expandDrawnChrome(child)
        let month = RenderNode(kind: .box)
        month.children = child.children
        return BuiltNode(node: month)
    case "datepicker":
        return DrawnDatePicker(spec: spec).disabled(spec.params["disabled"] == "1")
    case "webview" where Runtime.shared.host?.embedsWebViews == true:
        return nil
    case "webview", "video":
        return DrawnMediaPlaceholder(kind: spec.kind, url: value)
    default:
        return nil
    }
}

/// A menu's buttons, from what its node says of them on the wire: a feature's
/// tree has nothing else.
@MainActor private func menuRows(_ spec: HostViewSpec) -> [DrawnPopUpList.Row] {
    func list(_ key: String) -> [Substring] {
        (spec.params[key] ?? "").split(separator: "\n", omittingEmptySubsequences: false)
    }
    let symbols = list("symbols"), subtitles = list("subtitles"), tints = list("tints")
    let roles = list("roles"), disabled = list("disabledItems")
    func at(_ list: [Substring], _ index: Int) -> String { index < list.count ? String(list[index]) : "" }
    return spec.options.dropFirst().enumerated().map { index, title in
        DrawnPopUpList.Row(
            title: title, subtitle: at(subtitles, index), symbol: at(symbols, index),
            tint: wireColor(at(tints, index)),
            destructive: at(roles, index) == "destructive", disabled: at(disabled, index) == "1")
    }
}

/// Builds the drawn view and carries over the layout the site put on the
/// semantic node (fixed frame, expansion, opacity, identity), so the drawn
/// subtree occupies exactly the slot the host view would have.
@MainActor
private func drawnSubtree(
    _ view: any View, spec: HostViewSpec, replacing node: RenderNode
) -> RenderNode {
    var env = EnvironmentValues()
    env.colorScheme = Runtime.shared.colorScheme
    var ctx = BuildContext(
        path: spec.id + "#drawn", env: env, storage: Runtime.shared.storage)
    let subtree = buildNode(view: AnyView(view), ctx: &ctx)
    return carryingAttributes(from: node, to: subtree)
}

@MainActor
private func carryingAttributes(from node: RenderNode, to subtree: RenderNode) -> RenderNode {
    if let width = node.fixedWidth { subtree.fixedWidth = width }
    if let height = node.fixedHeight { subtree.fixedHeight = height }
    if node.expandsWidth { subtree.expandsWidth = true }
    if node.expandsHeight { subtree.expandsHeight = true }
    if node.opacity != 1 { subtree.opacity *= node.opacity }
    if node.hitTestingDisabled { subtree.hitTestingDisabled = true }
    if let identity = node.identityPath { subtree.identityPath = identity }
    if node.accessibilityHidden { subtree.accessibilityHidden = true }
    if let id = node.accessibilityIdentifier { subtree.accessibilityIdentifier = id }
    if let label = node.accessibilityLabel { subtree.accessibilityLabel = label }
    subtree.semanticNode = node
    return subtree
}

// Material roles from Android's isoColorScheme. Keep them adaptive so the
// cached drawn tree can change appearance without rebuilding the controls.
enum MaterialPalette {
    static func role(_ light: Int, _ dark: Int) -> Color {
        func rgb(_ value: Int) -> Color {
            Color(red: Double(value >> 16) / 255,
                  green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
        }
        return Color.dynamic(light: rgb(light), dark: rgb(dark))
    }

    static let surface = role(0xF8F9FF, 0x111418)
    static let high = role(0xE0E2E8, 0x33353A)
    static let outline = role(0x73777F, 0x8C9199)
    static let onSurface = role(0x191C20, 0xE1E2E8)

    // Mirror ComposeRenderer.MaterialGrounds plus the full-screen surface.
    static func ground(_ name: String) -> Color? {
        switch name {
        case "windowBackground": surface
        case "groupedBackground", "barBackground", "groupBoxBackground": role(0xECEEF4, 0x1D2024)
        case "secondaryBackground", "groupBoxInner": role(0xFFFFFF, 0x282A2F)
        case "groupBoxInnermost": role(0xECEEF4, 0x33353A)
        case "elevatedGroupedBackground": role(0xF2F3FA, 0x191C20)
        case "elevatedSecondaryBackground": role(0xFFFFFF, 0x33353A)
        default: nil
        }
    }
}

/// Expand the same semantic switch for the current drawing root. A custom
/// ToggleStyle has already supplied its own body before this point.
struct DrawnToggle {
    let on: Bool
    var disabled = false
    /// `.tint`: the track's colour while it is on.
    var tint: Color?
    let onToggle: () -> Void

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension DrawnToggle: _InternalPrimitiveView {
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        if Renderer.current.componentStyle == .jetpackCompose {
            return materialSwitch()
        }
        if #available(iOS 26, *) {
            return currentSwiftUISwitch()
        }
        let trackColor: Color = on ? tint ?? .green : Color.dynamic(light: (0, 0, 0, 0.12), dark: (1, 1, 1, 0.20))
        let knobOffset: CGFloat = on ? 20 : 2

        let track = RenderNode(kind: .shape(.capsule, fill: trackColor, stroke: nil))
        track.fixedWidth = 51
        track.fixedHeight = 31

        let knob = RenderNode(kind: .shape(.circle, fill: .white, stroke: nil))
        knob.fixedWidth = 27
        knob.fixedHeight = 27

        let knobBox = RenderNode.box(child: knob)
        knobBox.padding = EdgeInsets(top: 2, leading: knobOffset, bottom: 2, trailing: 0)
        knobBox.alignment = .topLeading

        let zstack = RenderNode(kind: .stack(.depth))
        zstack.stackAlignment = .topLeading
        zstack.children = [track, knobBox]

        let switchBox = RenderNode.box(child: zstack)
        // Disabled: faded, as the system's switch, and untappable.
        if disabled {
            switchBox.opacity = 0.5
        } else {
            switchBox.tapAction = onToggle
        }
        return switchBox
    }

    // The current SwiftUI switch occupies 61 × 28 pt in layout. Its
    // track extends 2 pt past the trailing end. The 37 × 24 thumb travels 22 pt.
    private func currentSwiftUISwitch() -> RenderNode {
        let green = tint ?? MaterialPalette.role(0x34C759, 0x30D158)
        let off = MaterialPalette.role(0x3C3C43, 0xEBEBF5).opacity(76.0 / 255)
        let track = RenderNode(kind: .shape(.capsule, fill: off, stroke: nil))
        track.fixedWidth = 63
        track.fixedHeight = 28
        let thumb = RenderNode(kind: .shape(.capsule, fill: .white, stroke: nil))
        thumb.fixedWidth = 37
        thumb.fixedHeight = 24
        let thumbBox = RenderNode.box(child: thumb)
        thumbBox.padding = EdgeInsets(top: 2, leading: on ? 24 : 2, bottom: 2, trailing: 0)
        thumbBox.alignment = .topLeading
        let stack = RenderNode(kind: .stack(.depth))
        stack.stackAlignment = .topLeading
        stack.isCapsuleGroup = true
        stack.children = [track]
        if on {
            let active = RenderNode(kind: .shape(.capsule, fill: green, stroke: nil))
            active.fixedWidth = track.fixedWidth
            active.fixedHeight = track.fixedHeight
            stack.children.append(active)
        }
        stack.children.append(thumbBox)
        let box = RenderNode.box(child: stack)
        box.padding = EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: -2)
        if disabled { box.opacity = 0.5 } else { box.tapAction = onToggle }
        return box
    }

    // Match the Material 3 Switch roles in Android's isoColorScheme.
    // The track is 32 dp high inside a 48 dp touch target.
    private func materialSwitch() -> RenderNode {
        let outline = MaterialPalette.outline
        let surface = MaterialPalette.surface
        let ink = MaterialPalette.onSurface
        // Material composites the disabled track over the surface before
        // drawing its border and thumb.
        let off = disabled ? MaterialPalette.high.mix(with: surface, by: 0.88, in: .device) : MaterialPalette.high
        let fill = on ? (disabled ? surface.mix(with: ink, by: 0.12, in: .device) : tint ?? MaterialPalette.role(0x0061A4, 0x9ECAFF)) : off
        let thumb = disabled ? (on ? surface : surface.mix(with: ink, by: 0.38, in: .device))
            : (on ? MaterialPalette.role(0xFFFFFF, 0x003258) : outline)
        func layer(_ kind: ShapeKind, _ color: Color, _ w: CGFloat, _ h: CGFloat,
                   _ left: CGFloat, _ top: CGFloat, border: Color? = nil) -> RenderNode {
            let shape = RenderNode(kind: .shape(kind, fill: color, stroke: border.map { ($0, 2) }))
            shape.fixedWidth = w
            shape.fixedHeight = h
            let box = RenderNode.box(child: shape)
            box.padding = EdgeInsets(top: top, leading: left, bottom: 0, trailing: 0)
            box.alignment = .topLeading
            return box
        }
        let stack = RenderNode(kind: .stack(.depth))
        stack.stackAlignment = .topLeading
        stack.isCapsuleGroup = true
        let border = disabled ? surface.mix(with: ink, by: 0.12, in: .device) : outline
        stack.children = [layer(.capsule, fill, 52, 32, 0, 0, border: on ? nil : border)]
        let size: CGFloat = on ? 24 : 16
        stack.children.append(layer(.circle, thumb, size, size, on ? 24 : 8, on ? 4 : 8))
        let target = RenderNode.box(child: stack)
        target.padding = EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)
        if !disabled { target.tapAction = onToggle }
        return target
    }
}


// The view conformances, in extensions: declared on the type itself they
// would make the whole type main-actor isolated (see `View`).
extension DrawnToggle: View {}
