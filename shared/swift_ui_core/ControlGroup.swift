// `ControlGroup`: controls that belong together. On a page it is one
// segmented control, a segment a button; in a menu its buttons stand side by
// side (RowActions.swift); in a toolbar they are bar items beside each other.
// Apple's tree host shows the system's own, made from the parts marked here;
// every other renderer draws this one.
//
// The style in effect is a stack scope (`Runtime.controlGroupStyleStack`,
// like the group boxes' styles).

/// Controls shown together, with an optional label.
public struct ControlGroup<Content: View> {
    let content: Content

    nonisolated public init(@ViewBuilder content: () -> Content) { self.content = content() }

    /// The label names the group where a style has room for it: over its
    /// buttons in a menu, on the button that opens it as a menu.
    nonisolated public init<C: View, L: View>(@ViewBuilder content: () -> C, @ViewBuilder label: () -> L)
    where Content == LabeledControlGroupContent<C, L> {
        self.content = LabeledControlGroupContent(content: content(), label: label())
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension ControlGroup {
    @_disfavoredOverload
    nonisolated public init<C: View, S: StringProtocol>(_ title: S, @ViewBuilder content: () -> C)
    where Content == LabeledControlGroupContent<C, Text> {
        self.init(content: content) { Text(String(title)) }
    }

    @_disfavoredOverload
    nonisolated public init<C: View, S: StringProtocol>(_ title: S, systemImage: String, @ViewBuilder content: () -> C)
    where Content == LabeledControlGroupContent<C, Label<Text, Image>> {
        self.init(content: content) { Label(title, systemImage: systemImage) }
    }
}

extension ControlGroup where Content == ControlGroupStyleConfiguration.Content {
    /// A group from a style's configuration: inside a style's body, the
    /// group the style around it draws.
    nonisolated public init(_ configuration: ControlGroupStyleConfiguration) { self.init { configuration.content } }
}

/// What a `ControlGroup` with a label holds: its controls and its label.
public struct LabeledControlGroupContent<Content: View, Label: View> {
    let content: Content
    let label: Label

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension LabeledControlGroupContent: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode { buildNode(view: content, ctx: &ctx) }
}

extension LabeledControlGroupContent: View {}

/// A group's content that has the group's label with it.
private protocol _WithGroupLabel {
    var _groupContent: any View { get }
    var _groupLabel: (any View)? { get }
}

extension LabeledControlGroupContent: _WithGroupLabel {
    fileprivate var _groupContent: any View { content }
    fileprivate var _groupLabel: (any View)? { label }
}

// MARK: Styles

/// How a control group looks: Apple's protocol. An app's style makes the
/// group from `configuration` (its label and its content).
@MainActor @preconcurrency
public protocol ControlGroupStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = ControlGroupStyleConfiguration
}

/// What a `ControlGroupStyle` makes a group from.
public struct ControlGroupStyleConfiguration {
    /// The group's controls, as the ControlGroup was given them.
    public struct Content: View {
        let content: AnyView
        /// Kept beside them, for a group made from the configuration.
        let label: AnyView?
        public typealias Body = Never
    }

    /// The group's label, empty when it has none.
    public struct Label: View {
        let content: AnyView
        public typealias Body = Never
    }

    public let content: ControlGroupStyleConfiguration.Content
    public let label: ControlGroupStyleConfiguration.Label
}

extension ControlGroupStyleConfiguration.Content: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode { content.makeNode(&ctx) }
}

extension ControlGroupStyleConfiguration.Content: _WithGroupLabel {
    fileprivate var _groupContent: any View { content }
    fileprivate var _groupLabel: (any View)? { label }
}

extension ControlGroupStyleConfiguration.Content: _AroundOneView { var _oneView: any View { content } }

extension ControlGroupStyleConfiguration.Label: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode { content.makeNode(&ctx) }
}

extension ControlGroupStyleConfiguration.Label: _AroundOneView { var _oneView: any View { content } }

/// The platform's group: a segmented control on a page, a row in a menu, bar
/// items in a toolbar.
public struct AutomaticControlGroupStyle: ControlGroupStyle {
    nonisolated init() {}
    nonisolated public func makeBody(configuration: Configuration) -> some View {
        ControlGroup(configuration)._controlGroupStyle(.init())
    }
}

/// The group's controls side by side, each as it is alone.
public struct NavigationControlGroupStyle: ControlGroupStyle {
    nonisolated public init() {}
    nonisolated public func makeBody(configuration: Configuration) -> some View {
        ControlGroup(configuration)._controlGroupStyle(.init(name: "navigation"))
    }
}

/// A button with the group's label that opens its controls as a menu; in a
/// menu, the platform's row of them.
public struct MenuControlGroupStyle: ControlGroupStyle {
    nonisolated public init() {}
    nonisolated public func makeBody(configuration: Configuration) -> some View {
        ControlGroup(configuration)._controlGroupStyle(.init(name: "menu"))
    }
}

/// As `.menu`, its controls symbols alone in the menu.
public struct CompactMenuControlGroupStyle: ControlGroupStyle {
    nonisolated public init() {}
    nonisolated public func makeBody(configuration: Configuration) -> some View {
        ControlGroup(configuration)._controlGroupStyle(.init(name: "compactMenu"))
    }
}

/// A row of symbols alone in a menu, with no line around it; on a page, a
/// button with the group's label that opens a menu of its controls.
public struct PaletteControlGroupStyle: ControlGroupStyle {
    nonisolated public init() {}
    nonisolated public func makeBody(configuration: Configuration) -> some View {
        ControlGroup(configuration)._controlGroupStyle(.init(name: "palette"))
    }
}

extension ControlGroupStyle where Self == AutomaticControlGroupStyle {
    public static var automatic: AutomaticControlGroupStyle { AutomaticControlGroupStyle() }
}
extension ControlGroupStyle where Self == NavigationControlGroupStyle {
    public static var navigation: NavigationControlGroupStyle { NavigationControlGroupStyle() }
}
extension ControlGroupStyle where Self == MenuControlGroupStyle {
    nonisolated public static var menu: MenuControlGroupStyle { MenuControlGroupStyle() }
}
extension ControlGroupStyle where Self == CompactMenuControlGroupStyle {
    nonisolated public static var compactMenu: CompactMenuControlGroupStyle { CompactMenuControlGroupStyle() }
}
extension ControlGroupStyle where Self == PaletteControlGroupStyle {
    public static var palette: PaletteControlGroupStyle { PaletteControlGroupStyle() }
}

/// The control group style in effect: one of the platform's, by name, or an
/// app's.
struct ControlGroupStyleOption: Equatable {
    var name = "automatic"
    /// An app's style: the group made from its configuration.
    var custom: (@MainActor (ControlGroupStyleConfiguration) -> AnyView)? = nil
    /// The app's style itself, for its inputs (`_sameAppStyle`).
    var customValue: Any? = nil

    static func == (a: ControlGroupStyleOption, b: ControlGroupStyleOption) -> Bool {
        a.name == b.name && _sameAppStyle(a.customValue, b.customValue)
    }
}

extension View {
    /// The style of every ControlGroup in the subtree (innermost wins).
    nonisolated public func controlGroupStyle<S: ControlGroupStyle>(_ style: S) -> some View {
        let option = switch style {
        case is AutomaticControlGroupStyle: ControlGroupStyleOption()
        case is NavigationControlGroupStyle: ControlGroupStyleOption(name: "navigation")
        case is MenuControlGroupStyle: ControlGroupStyleOption(name: "menu")
        case is CompactMenuControlGroupStyle: ControlGroupStyleOption(name: "compactMenu")
        case is PaletteControlGroupStyle: ControlGroupStyleOption(name: "palette")
        default: ControlGroupStyleOption(
            name: "custom",
            custom: { configuration in _styled(by: style) { $0.makeBody(configuration: configuration) } },
            customValue: style)
        }
        return _controlGroupStyle(option)
    }

    nonisolated fileprivate func _controlGroupStyle(_ option: ControlGroupStyleOption) -> some View {
        _ControlGroupStyleView(content: self, option: option)
    }
}

struct _ControlGroupStyleView<Content: View> {
    let content: Content
    let option: ControlGroupStyleOption

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _ControlGroupStyleView: View {}

extension _ControlGroupStyleView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        Runtime.shared.controlGroupStyleStack.append(option)
        defer { Runtime.shared.controlGroupStyleStack.removeLast() }
        var sub = ctx.descend("controlgroupstyle")
        return buildNode(view: content, ctx: &sub)
    }
}

/// The style and the view it is for, whatever that view is: a menu's buttons
/// are looked for with it in effect.
protocol _AnyControlGroupStyleView {
    var _controlGroupStyleOption: ControlGroupStyleOption { get }
    var _styledContent: any View { get }
}

extension _ControlGroupStyleView: _AnyControlGroupStyleView {
    var _controlGroupStyleOption: ControlGroupStyleOption { option }
    var _styledContent: any View { content }
}

/// A control group, whatever it holds.
@MainActor protocol _AnyControlGroup {
    /// The group an app's style makes of this one, and the group's own
    /// controls and label when none does.
    func _controls() -> (controls: any View, label: (any View)?)
    func _styled(by custom: @MainActor (ControlGroupStyleConfiguration) -> AnyView) -> AnyView
}

extension ControlGroup: _AnyControlGroup {
    func _controls() -> (controls: any View, label: (any View)?) {
        guard let both = content as? _WithGroupLabel else { return (content, nil) }
        return (both._groupContent, both._groupLabel)
    }

    func _styled(by custom: @MainActor (ControlGroupStyleConfiguration) -> AnyView) -> AnyView {
        let (controls, label) = _controls()
        let words = label.map { AnyView($0) }
        return custom(ControlGroupStyleConfiguration(
            content: .init(content: AnyView(controls), label: words), label: .init(content: words ?? AnyView(EmptyView()))))
    }
}

// MARK: Building

/// The drawn group's measures, iOS 27.2's own: 31 points of the layout, of
/// which it draws one more under its foot.
private enum ControlGroupMetrics {
    static let height: Double = 31
    static let drawn: Double = 32
    static let fill = Color.dynamic(light: (118 / 255, 118 / 255, 128 / 255, 0.12), dark: (118 / 255, 118 / 255, 128 / 255, 0.24))
    static let on = Color.dynamic(light: (1, 1, 1, 1), dark: (235 / 255, 235 / 255, 245 / 255, 0.3))
    static let ink = Color.dynamic(light: (0, 0, 0, 1), dark: (1, 1, 1, 1))
    /// One control off in a group that is on; a whole group off is drawn at
    /// half its strength.
    static let off: Double = 0.2
}

extension ControlGroup: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let runtime = Runtime.shared
        let style = runtime.controlGroupStyleStack.last ?? ControlGroupStyleOption()
        // An app's style: its body is built with the style taken off the
        // stack, so a ControlGroup inside it is drawn by the style around.
        if let custom = style.custom {
            let enclosing = runtime.controlGroupStyleStack
            runtime.controlGroupStyleStack.removeLast()
            defer { runtime.controlGroupStyleStack = enclosing }
            var sub = ctx.descend("controlgroupstyled")
            return buildNode(view: _styled(by: custom), ctx: &sub)
        }
        let (controls, label) = _controls()
        var sub = ctx.descend("controlgroup")
        switch style.name {
        case "menu", "compactMenu", "palette":
            let name = label.map { AnyView($0) } ?? AnyView(EmptyView())
            return buildNode(view: Menu {
                // (A palette is one only inside a menu: by itself it opens
                // ordinary rows.)
                if style.name == "palette" {
                    AnyView(controls)
                } else {
                    ControlGroup<AnyView> { AnyView(controls) }._controlGroupStyle(style)
                }
            } label: { name }, ctx: &sub)
        case "navigation":
            return buildNode(view: HStack { AnyView(controls) }, ctx: &sub)
        default:
            // In a bar its controls are the bar's items (Navigation.swift).
            if runtime.buildingBarItems {
                let node = buildNode(view: HStack(spacing: 0) { AnyView(controls) }, ctx: &sub)
                node.isBarGroup = true
                return node
            }
        }
        var menu = MenuContents()
        let labels = runtime.labelStyleStack
        runtime.labelStyleStack = []
        collectRowActions(controls, ctx: &sub, into: &menu)
        runtime.labelStyleStack = labels
        let segments = menu.segments
        // One label per segment. A menu contributes its own label, even
        // when it contains several actions or another menu.
        let plain = segments.allSatisfy(\.isButton)
        let faces = plain ? menu.items : segments.map { segment -> RowActionItem in
            switch segment {
            case .button(let index, _): menu.items[index]
            case .menu(let submenu, _):
                RowActionItem(title: submenu.title, symbol: submenu.symbol, role: nil,
                              tint: submenu.tint, disabled: submenu.disabled, action: {})
            }
        }
        // Off, it is dimmed whole, and not its buttons once more.
        let allOff = !ctx.env.isEnabled
        if allOff {
            if sub.env.disabledDimming > 0 { sub.env.opacity /= sub.env.disabledDimming }
            sub.env.disabledDimming = 1
            sub.env.isEnabled = true
        }
        let row = HStack(spacing: 0) {
            ForEach(segments.indices, id: \.self) { at in
                _ControlSegment(menu: menu, part: segments[at], allOff: allOff)
            }
        }
        .frame(height: ControlGroupMetrics.drawn)
        .background(ControlGroupMetrics.fill, in: Capsule())
        .opacity(allOff ? 0.5 : 1)
        .frame(height: ControlGroupMetrics.height, alignment: .top)
        // An older host still draws the row for groups with menus. Its
        // native group only knows how to route taps, not menu choices.
        return buildNode(view: row._hostRole(
            plain ? "controlgroup" : "controlgroupmenu", ("cgItems", encodeRowActions(faces, keepSystemTint: true)),
            ("cgOn", segments.map { $0.isOn.map { $0 ? "1" : "0" } ?? "" }.joined(separator: "\n")),
            ("cgOff", allOff ? "1" : "")), ctx: &sub)
    }
}

// The view conformance, in an extension: declared on the type itself it
// would make the whole type main-actor isolated (see `View`).
extension ControlGroup: View {}

/// A segment of a drawn group: a button by its symbol, or its words when it
/// has none, a toggle on a ground of its own while it is on, or a menu.
private struct _ControlSegment: View {
    let menu: MenuContents
    let part: MenuContents.Segment
    let allOff: Bool

    @ViewBuilder private func face(_ title: String, _ symbol: String?, off: Bool = false) -> some View {
        let ink = ControlGroupMetrics.ink.opacity(off && !allOff ? ControlGroupMetrics.off : 1)
        Group {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 17)).foregroundColor(ink)
            } else {
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).foregroundColor(ink)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: ControlGroupMetrics.drawn)
        .contentShape(Rectangle())
    }

    var body: some View {
        switch part {
        case .button(let index, let on):
            let item = menu.items[index]
            Button(action: item.action) {
                face(item.title, item.symbol, off: item.disabled)
                    .background {
                        if on == true { Capsule().fill(ControlGroupMetrics.on).padding(2) }
                    }
            }
            .buttonStyle(.plain)
            ._switchedOff(item.disabled)
            .accessibilityLabel(item.title)
            ._hostPart("segment")
        case .menu(let submenu, let parts):
            Menu { _MenuParts(menu: menu, parts: parts) } label: {
                face(submenu.title, submenu.symbol, off: submenu.disabled)
            }
            .tint(submenu.tint)
            .disabled(allOff || submenu.disabled)
        }
    }
}

extension View {
    /// A button that says it is disabled and does nothing, its label drawn as
    /// it is (`.disabled` dims it).
    fileprivate func _switchedOff(_ off: Bool) -> some View {
        _ModifiedView(child: self, descend: "off", pure: true) { inner, _ in
            if off {
                inner.tapAction = {}
                inner.buttonDisabled = true
                inner.pressFeedback = .none
            }
            return inner
        }
    }
}

/// A menu's buttons already collected, as views again: a submenu of a menu
/// that stands on the page by itself.
private struct _MenuParts: View {
    let menu: MenuContents
    let parts: [MenuContents.Part]

    var body: some View {
        let top = MenuContents.parts(of: parts)
        ForEach(top.indices, id: \.self) { at in
            switch top[at].part {
            case .item(let index, on: let on?, let switchStyle):
                let toggle = Toggle(isOn: Binding(get: { on }, set: { _ in menu.items[index].action() })) {
                    label(menu.items[index].title, menu.items[index].symbol)
                }.tint(menu.items[index].tint).disabled(menu.items[index].disabled)
                if switchStyle { toggle.toggleStyle(.switch) } else { toggle.toggleStyle(.automatic) }
            case .item(let index, on: nil, _):
                Button(role: menu.items[index].role, action: menu.items[index].action) { label(menu.items[index].title, menu.items[index].symbol) }
                    .tint(menu.items[index].tint)
                    .disabled(menu.items[index].disabled)
            case .open(let submenu):
                AnyView(Menu { _MenuParts(menu: menu, parts: MenuContents.inside(parts, at: top[at].at)) } label: {
                    label(submenu.title, submenu.symbol)
                }.tint(submenu.tint))
            case .line: Divider()
            case .heading(let title): Text(title)
            case .close, .together: EmptyView()
            }
        }
    }

    @ViewBuilder private func label(_ title: String, _ symbol: String?) -> some View {
        if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
    }
}
