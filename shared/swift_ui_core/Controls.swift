/// Button roles: `.destructive` tints the label red; `.confirm` (iOS 26)
/// renders prominent when the button is a `.confirmationAction` bar item.
public struct ButtonRole: Sendable, Equatable {
    enum Kind: Hashable, Sendable { case destructive, cancel, confirm, close }
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }
    public static let destructive = ButtonRole(.destructive)
    public static let cancel = ButtonRole(.cancel)
    public static let confirm = ButtonRole(.confirm)
    public static let close = ButtonRole(.close)

    /// Its name on the wire (a node's `role` param, a menu's `roles`):
    /// "destructive", "cancel", "confirm" or "close", what the hosts read.
    var wireName: String {
        switch kind {
        case .destructive: "destructive"
        case .cancel: "cancel"
        case .confirm: "confirm"
        case .close: "close"
        }
    }
}


public struct Button<Label: View> {
    let action: () -> Void
    let label: Label
    let role: ButtonRole?
    /// A `Link`'s address, where this button is one.
    var linkDestination: String? = nil

    // Its action runs on the main actor, as Apple's Button's does: an app may
    // hand it a `@MainActor` closure. The runtime calls it on the main
    // thread, where it asserts it is.
    public init(action: @escaping @MainActor () -> Void, @ViewBuilder label: () -> Label) {
        self.action = { MainActor.assumeIsolated(action) }
        self.label = label()
        self.role = nil
    }

    public init(role: ButtonRole?, action: @escaping @MainActor () -> Void, @ViewBuilder label: () -> Label) {
        self.action = { MainActor.assumeIsolated(action) }
        self.label = label()
        self.role = role
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension Button where Label == PrimitiveButtonStyleConfiguration.Label {
    /// The button a style was given, for the style to change and draw: the
    /// style around this one draws it.
    nonisolated public init(_ configuration: PrimitiveButtonStyleConfiguration) {
        action = configuration.action
        label = configuration.label
        role = configuration.role
    }
}

extension Button where Label == Text {
    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, action: @escaping @MainActor () -> Void) {
        let title = String(title)
        self.init(action: action) { Text(title) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, role: ButtonRole?, action: @escaping @MainActor () -> Void) {
        let title = String(title)
        self.init(role: role, action: action) { Text(title) }
    }
}

// With the label's type in brackets: in a `where` clause, `Label` would be
// `Button`'s own parameter.
extension Button<Label<Text, Image>> {
    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, systemImage: String, action: @escaping @MainActor () -> Void) {
        let title = String(title)
        self.init(action: action) { Label(title, systemImage: systemImage) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, systemImage: String, role: ButtonRole?, action: @escaping @MainActor () -> Void) {
        let title = String(title)
        self.init(role: role, action: action) { Label(title, systemImage: systemImage) }
    }
}

extension Button: _AnyButton {
    var _action: () -> Void { action }
    var _labelView: any View { label }
    var _role: ButtonRole? { role }
}

extension Button: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let style = Runtime.shared.buttonStyleStack.last ?? .automatic
        let size = Runtime.shared.controlSizeStack.last ?? .regular
        let shape = Runtime.shared.buttonBorderShapeStack.last ?? .automatic
        let tint: Color = role == .destructive ? .red : (ctx.env.tint ?? .accentColor)
        var sub = ctx.descend("button")
        #if os(iOS)
        // SwiftUI dims an entire plain button when it receives .disabled.
        // Strip only the inherited dimming, leaving the author's opacity.
        let nativeDimming = !ctx.env.isEnabled && style.name == "plain" &&
            sub.env.disabledDimming > 0 && Renderer.current.componentStyle == .swiftUI
        if nativeDimming {
            sub.env.opacity /= sub.env.disabledDimming
            sub.env.disabledDimming = 1
        }
        #endif
        // `.plain` keeps the label's own colour (SwiftUI's plain buttons
        // inherit `.primary`); the other styles tint it.
        sub.env.foregroundColor = style.prominent ? .white : (style.name == "plain" && role != .destructive ? ctx.env.foregroundColor : tint)
        // Disabled, a tinted label goes grey rather than a faded tint (with
        // `.disabled`'s dimming, the tertiary label colour iOS draws it in).
        if !ctx.env.isEnabled && !style.prominent && style.name != "plain" { sub.env.foregroundColor = .secondary }
        if let font = size.font { sub.env.font = font }
        if let custom = style.custom {
            // An app's style makes the button from its label.
            let enabled = ctx.env.isEnabled
            let press = _ButtonPress(enabled: enabled)
            let make = { custom(AnyView(label), role, enabled ? action : {}, press) }
            // With the style taken off the stack, so a Button inside it is
            // drawn by the style around, as a Toggle in a ToggleStyle is.
            let enclosing = Runtime.shared.buttonStyleStack
            Runtime.shared.buttonStyleStack.removeLast()
            defer { Runtime.shared.buttonStyleStack = enclosing }
            var child = buildNode(view: make(), ctx: &sub)
            if press.isRead, press.change == nil, let type = style.customType {
                // The first button of a style that shows its press: found out
                // by a view the style made, too late to give it a state.
                _ButtonPress.stylesReading.insert(type)
                child = buildNode(view: make(), ctx: &sub)
            }
            let node = RenderNode.box(child: child)
            if !style.customTriggers {
                node.holdsGestureOnly = true
                // (Also while a disabled button's style doesn't look: its release counts.)
                if press.change != nil { node.pressChanged = { press.change?($0) } }
                node.tapAction = enabled ? action : {}
                node.buttonDisabled = !enabled
                node.hostHints.append(("pressable", "1")) // a button, though its style shows the press
                node.buttonRole = role
                node.linkDestination = linkDestination
            }
            return node
        }
        let child = buildNode(view: label, ctx: &sub)
        let node = RenderNode.box(child: child)
        // Disabled (`.disabled(true)` around it), a press does nothing; it is
        // still a button, and says it is disabled (param "disabled").
        node.tapAction = ctx.env.isEnabled ? action : {}
        node.buttonDisabled = !ctx.env.isEnabled
        node.pressFeedback = ctx.env.isEnabled ? .ripple : .none
        node.buttonRole = role
        node.linkDestination = linkDestination
        node.buttonStyleName = style.name
        node.holdsGestureOnly = style.name == "plain"
        #if os(iOS)
        if nativeDimming { node.hostHints.append(("undimmedLabel", "1")) }
        #endif
        // Native controls supply their own disabled ink. Preserve the
        // resolved color for drawn hosts and mark inherited text as such.
        if !ctx.env.isEnabled, ctx.env.opacity == ctx.env.disabledDimming,
           !ctx.env.foregroundColorSet, case .text = child.kind,
           child.color == sub.env.foregroundColor.opacity(ctx.env.opacity) {
            child.colorAuto = true
        }
        if size != .regular { node.buttonControlSize = size.name }
        if shape != .automatic { node.buttonBorderShape = shape.wireName }
        if let tint = ctx.env.tint { node.tint = tint }
        // Bordered families draw a capsule/rounded fill sized by the
        // control size; plain/borderless/automatic keep the bare label —
        // identical on every renderer since the fill is part of the tree.
        if style.bordered {
            node.padding = size.buttonPadding
            node.background = [RenderNode(kind: .shape(
                .rectangle,
                fill: style.prominent ? tint : tint.opacity(style.glassy ? 0.12 : 0.15),
                stroke: nil))]
            node.cornerRadius = shape.cornerRadius(for: size)
        }
        return node
    }
}

// Rebuild the style at the drawing host. A linked feature sends the same
// button as it sends to native SwiftUI, even when the host draws with Metal.
enum DrawnButton {
    static let disabledTitleOpacity = 0.75

    static func configure(_ node: RenderNode) {
        guard let style = node.buttonStyleName else { return }
        if Renderer.current.componentStyle == .jetpackCompose {
            ComposeButton.configure(node, scale: Runtime.shared.displayScale)
            return
        }
        guard #available(iOS 26, *), node.buttonControlSize == nil,
              style == "bordered" || style == "borderedProminent",
              let background = node.background.first, case .shape(_, let color?, nil) = background.kind else { return }
        node.padding = EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
        if node.buttonBorderShape == nil { node.cornerRadius = 9999 }
        let implicit = node.tint == nil && node.buttonRole != .destructive
        let prominent = style == "borderedProminent"
        let disabled = node.buttonDisabled
        // The pale disabled fill needs a matching foreground. A composed
        // or explicitly styled label may still use white over the tint.
        if prominent && disabled {
            guard let label = node.children.first, label.colorAuto, case .text = label.kind else { return }
        }
        let fill: Color
        if disabled || (!prominent && implicit) {
            fill = .dynamic(light: (120 / 255, 120 / 255, 128 / 255, 0.16),
                            dark: (120 / 255, 120 / 255, 128 / 255, 0.32))
        } else {
            fill = implicit ? .swiftControlAccent : color
        }
        background.kind = .shape(.rectangle, fill: fill, stroke: nil)
        if node.buttonBorderShape == nil, let label = node.children.first, case .text = label.kind {
            label.isControlTitle = true
        }
        if let label = node.children.first, label.colorAuto, case .text = label.kind {
            if disabled { label.color = .secondary.opacity(0.5 * disabledTitleOpacity) }
            else if !prominent && implicit { label.color = .swiftControlAccent }
        }
    }
}

extension Color {
    static let swiftControlAccent = Color.dynamic(
        light: (0, 136 / 255, 1, 1), dark: (0, 145 / 255, 1, 1))
}

/// The button style in effect. The bordered family (`.bordered`,
/// `.borderedProminent`, `.glass`, `.glassProminent` — the iOS 26 glass
/// styles render as their bordered counterparts) draws a tinted fill;
/// `.plain`, `.borderless` and `.automatic` are the bare accent-colored
/// label. An app's own style makes the button from its label.
struct ButtonStyleOption: Equatable {
    let name: String
    /// An app's style: the button made from (label, role, action, press).
    var custom: (@MainActor (AnyView, ButtonRole?, @escaping () -> Void, _ButtonPress) -> AnyView)? = nil
    /// A `PrimitiveButtonStyle` of the app's: it decides when the action
    /// runs (the button itself takes no tap).
    var customTriggers = false
    var customType: ObjectIdentifier? = nil
    /// The app's style itself: its inputs (a tint it was given) are part of
    /// what a button built under it is made from, so a view reused under
    /// it must have been built under an equal one (Reuse.swift).
    var customValue: Any? = nil

    static let automatic = ButtonStyleOption(name: "automatic")
    static let plain = ButtonStyleOption(name: "plain")
    static let borderless = ButtonStyleOption(name: "borderless")
    static let bordered = ButtonStyleOption(name: "bordered")
    static let borderedProminent = ButtonStyleOption(name: "borderedProminent")
    static let glass = ButtonStyleOption(name: "glass")
    static let glassProminent = ButtonStyleOption(name: "glassProminent")

    var bordered: Bool { name == "bordered" || name == "borderedProminent" || glassy }
    var prominent: Bool { name == "borderedProminent" || name == "glassProminent" }
    var glassy: Bool { name == "glass" || name == "glassProminent" }

    static func == (a: ButtonStyleOption, b: ButtonStyleOption) -> Bool {
        a.name == b.name && a.customType == b.customType && _sameAppStyle(a.customValue, b.customValue)
    }
}

/// A button's look and its interaction: Apple's protocol. Isomer draws its
/// own styles itself; an app's makes the button, calling `trigger()` when
/// it should act.
@MainActor @preconcurrency
public protocol PrimitiveButtonStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = PrimitiveButtonStyleConfiguration
}

/// A button's look: Apple's protocol. An app's style makes the button's
/// appearance from its label; the button keeps the tap.
@MainActor @preconcurrency
public protocol ButtonStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = ButtonStyleConfiguration
}

public struct ButtonStyleConfiguration {
    public struct Label: View {
        let content: AnyView
        public typealias Body = Never
    }

    public let label: ButtonStyleConfiguration.Label
    /// Whether the button is held down. A style that reads it shows the press
    /// itself: the host reports it (param "press") and draws none of its own.
    public var isPressed: Bool {
        press.isRead = true
        return pressed && press.enabled
    }
    let pressed: Bool
    let press: _ButtonPress
    public let role: ButtonRole?
}

/// A button's press, between the host that reports it and the style that
/// shows it.
final class _ButtonPress {
    /// The style, or a view it made, reads `isPressed`.
    var isRead = false
    let enabled: Bool
    /// The press began or ended: set by the view that keeps it.
    var change: ((Bool) -> Void)?

    /// The app's styles met that read `isPressed`: their buttons keep a state
    /// for it, the other styles' none.
    @MainActor static var stylesReading: Set<ObjectIdentifier> = []

    init(enabled: Bool) { self.enabled = enabled }
}

/// A button in an app's style that reads `isPressed`: a view of its own, so
/// that a press builds this button again and nothing around it.
struct _PressedButtonBody<Style: ButtonStyle>: View {
    var held: _AppStyle<Style>
    let label: AnyView
    let role: ButtonRole?
    let press: _ButtonPress
    // (Not `@State`: the macro writes `SwiftUI.State`, and as a Swift package
    // this module has another name.)
    private let isPressed = State(initialValue: false)

    var body: some View {
        let pressed = isPressed.projectedValue
        let _ = (press.change = { pressed.wrappedValue = $0 })
        held.style.makeBody(configuration: ButtonStyleConfiguration(
            label: .init(content: label), pressed: isPressed.wrappedValue, press: press, role: role))
    }
}

public struct PrimitiveButtonStyleConfiguration {
    public struct Label: View {
        let content: AnyView
        public typealias Body = Never
    }

    public let label: PrimitiveButtonStyleConfiguration.Label
    public let role: ButtonRole?
    let action: () -> Void

    /// Runs the button's action.
    public func trigger() { action() }
}

extension ButtonStyleConfiguration.Label: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode { content.makeNode(&ctx) }
}

extension PrimitiveButtonStyleConfiguration.Label: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode { content.makeNode(&ctx) }
}

/// The styles Isomer draws itself, by name.
protocol _BuiltInButtonStyle {
    var _option: ButtonStyleOption { get }
}

public struct DefaultButtonStyle: PrimitiveButtonStyle, _BuiltInButtonStyle {
    nonisolated public init() {}
    nonisolated public func makeBody(configuration: Configuration) -> some View { configuration.label }
    var _option: ButtonStyleOption { .automatic }
}

public struct PlainButtonStyle: PrimitiveButtonStyle, _BuiltInButtonStyle {
    nonisolated public init() {}
    nonisolated public func makeBody(configuration: Configuration) -> some View { configuration.label }
    var _option: ButtonStyleOption { .plain }
}

public struct BorderlessButtonStyle: PrimitiveButtonStyle, _BuiltInButtonStyle {
    nonisolated public init() {}
    nonisolated public func makeBody(configuration: Configuration) -> some View { configuration.label }
    var _option: ButtonStyleOption { .borderless }
}

public struct BorderedButtonStyle: PrimitiveButtonStyle, _BuiltInButtonStyle {
    nonisolated public init() {}
    nonisolated public func makeBody(configuration: Configuration) -> some View { configuration.label }
    var _option: ButtonStyleOption { .bordered }
}

public struct BorderedProminentButtonStyle: PrimitiveButtonStyle, _BuiltInButtonStyle {
    nonisolated public init() {}
    nonisolated public func makeBody(configuration: Configuration) -> some View { configuration.label }
    var _option: ButtonStyleOption { .borderedProminent }
}

public struct GlassButtonStyle: PrimitiveButtonStyle, _BuiltInButtonStyle {
    nonisolated public init() {}
    nonisolated public init(_ glass: Glass) {}
    nonisolated public func makeBody(configuration: Configuration) -> some View { configuration.label }
    var _option: ButtonStyleOption { .glass }
}

public struct GlassProminentButtonStyle: PrimitiveButtonStyle, _BuiltInButtonStyle {
    nonisolated public init() {}
    nonisolated public func makeBody(configuration: Configuration) -> some View { configuration.label }
    var _option: ButtonStyleOption { .glassProminent }
}

extension PrimitiveButtonStyle where Self == DefaultButtonStyle {
    nonisolated public static var automatic: DefaultButtonStyle { DefaultButtonStyle() }
}

extension PrimitiveButtonStyle where Self == PlainButtonStyle {
    public static var plain: PlainButtonStyle { PlainButtonStyle() }
}

extension PrimitiveButtonStyle where Self == BorderlessButtonStyle {
    nonisolated public static var borderless: BorderlessButtonStyle { BorderlessButtonStyle() }
}

extension PrimitiveButtonStyle where Self == BorderedButtonStyle {
    nonisolated public static var bordered: BorderedButtonStyle { BorderedButtonStyle() }
}

extension PrimitiveButtonStyle where Self == BorderedProminentButtonStyle {
    nonisolated public static var borderedProminent: BorderedProminentButtonStyle { BorderedProminentButtonStyle() }
}

extension PrimitiveButtonStyle where Self == GlassButtonStyle {
    nonisolated public static var glass: GlassButtonStyle { GlassButtonStyle() }
    nonisolated public static func glass(_ glass: Glass) -> Self { GlassButtonStyle(glass) }
}

extension PrimitiveButtonStyle where Self == GlassProminentButtonStyle {
    public static var glassProminent: GlassProminentButtonStyle { GlassProminentButtonStyle() }
}

extension View {
    /// Style for every Button in the subtree (innermost wins).
    nonisolated public func buttonStyle<S: PrimitiveButtonStyle>(_ style: S) -> some View {
        let option = (style as? _BuiltInButtonStyle)?._option ?? ButtonStyleOption(
            name: "plain",
            custom: { label, role, action, _ in
                _styled(by: style) {
                    $0.makeBody(configuration: PrimitiveButtonStyleConfiguration(
                        label: .init(content: label), role: role, action: action))
                }
            },
            customTriggers: true,
            customType: ObjectIdentifier(S.self),
            customValue: style)
        return _StackScopedView(content: self, keyPath: \.buttonStyleStack, value: option)
    }

    /// An app's `ButtonStyle` for every Button in the subtree.
    nonisolated public func buttonStyle<S: ButtonStyle>(_ style: S) -> some View {
        let option = ButtonStyleOption(
            name: "plain",
            custom: { label, role, _, press in
                if !_ButtonPress.stylesReading.contains(ObjectIdentifier(S.self)) {
                    let made = _styled(by: style) {
                        $0.makeBody(configuration: ButtonStyleConfiguration(
                            label: .init(content: label), pressed: false, press: press, role: role))
                    }
                    if !press.isRead { return made }
                    _ButtonPress.stylesReading.insert(ObjectIdentifier(S.self))
                }
                return AnyView(_PressedButtonBody(held: _AppStyle(style: style), label: label, role: role, press: press))
            },
            customTriggers: false,
            customType: ObjectIdentifier(S.self),
            customValue: style)
        return _StackScopedView(content: self, keyPath: \.buttonStyleStack, value: option)
    }

    /// `.controlSize`: scales bordered buttons' padding and label font.
    nonisolated public func controlSize(_ size: ControlSize) -> some View {
        _StackScopedView(content: self, keyPath: \.controlSizeStack, value: size)
    }

    /// `.buttonBorderShape`: corner treatment of bordered buttons.
    nonisolated public func buttonBorderShape(_ shape: ButtonBorderShape) -> some View {
        _StackScopedView(content: self, keyPath: \.buttonBorderShapeStack, value: shape)
    }
}

public enum ControlSize: Sendable, Equatable, CaseIterable {
    case mini
    case small
    case regular
    case large
    case extraLarge

    /// The case's name, for the host ("small"): a description made by
    /// reflection, each build of a control.
    var name: String {
        switch self {
        case .mini: return "mini"
        case .small: return "small"
        case .regular: return "regular"
        case .large: return "large"
        case .extraLarge: return "extraLarge"
        }
    }

    var font: Font? {
        switch self {
        case .mini: return .caption2
        case .small: return .footnote
        case .regular: return nil
        case .large: return .headline
        case .extraLarge: return .title3
        }
    }

    var buttonPadding: EdgeInsets {
        switch self {
        case .mini: return EdgeInsets(top: 3, leading: 8, bottom: 3, trailing: 8)
        case .small: return EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        case .regular: return EdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 14)
        case .large: return EdgeInsets(top: 11, leading: 20, bottom: 11, trailing: 20)
        case .extraLarge: return EdgeInsets(top: 14, leading: 26, bottom: 14, trailing: 26)
        }
    }
}

public struct ButtonBorderShape: Sendable, Equatable {
    enum Kind: Equatable { case automatic, capsule, circle, roundedRectangle }
    let kind: Kind
    let radius: CGFloat?

    public static let automatic = ButtonBorderShape(kind: .automatic, radius: nil)
    public static let capsule = ButtonBorderShape(kind: .capsule, radius: nil)
    public static let circle = ButtonBorderShape(kind: .circle, radius: nil)
    public static let roundedRectangle = ButtonBorderShape(kind: .roundedRectangle, radius: nil)
    public static func roundedRectangle(radius: CGFloat) -> ButtonBorderShape {
        ButtonBorderShape(kind: .roundedRectangle, radius: radius)
    }

    /// On the wire: "capsule", "circle", "roundedRectangle" or
    /// "roundedRectangle:<radius>".
    var wireName: String {
        switch kind {
        case .automatic: return "automatic"
        case .capsule: return "capsule"
        case .circle: return "circle"
        case .roundedRectangle: return radius.map { "roundedRectangle:\(Int($0))" } ?? "roundedRectangle"
        }
    }

    func cornerRadius(for size: ControlSize) -> CGFloat {
        switch kind {
        case .capsule, .circle: return 9999
        case .roundedRectangle: return radius ?? 8
        case .automatic: return size == .large || size == .extraLarge ? 12 : 8
        }
    }
}

/// Pushes `value` onto a Runtime stack for the duration of the subtree's
/// build (the pattern behind `.tabViewStyle`, `.pickerStyle`, …).
struct _StackScopedView<Content: View, Value> {
    let content: Content
    let keyPath: ReferenceWritableKeyPath<Runtime, [Value]>
    let value: Value

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _StackScopedView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        Runtime.shared[keyPath: keyPath].append(value)
        defer { Runtime.shared[keyPath: keyPath].removeLast() }
        var sub = ctx.descend("scoped")
        return buildNode(view: content, ctx: &sub)
    }
}

public struct Toggle<Label: View> {
    let isOn: Binding<Bool>
    let label: Label

    public init(isOn: Binding<Bool>, @ViewBuilder label: () -> Label) {
        self.isOn = isOn
        self.label = label()
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension Toggle where Label == Text {
    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, isOn: Binding<Bool>) {
        let title = String(title)
        self.init(isOn: isOn) { Text(title) }
    }
}

extension Toggle where Label == _SymbolLabel {
    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, systemImage: String, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { _SymbolLabel(title, systemImage: systemImage) }
    }
}

extension Toggle: _AnyToggle {
    var _toggleLabel: any View { label }
    var _toggleIsOn: Binding<Bool> { isOn }
}

extension Toggle: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        // An app's `ToggleStyle` (or `.button`) makes the toggle itself
        // (ToggleStyle.swift); the built-in styles are the switch below.
        if let custom = Runtime.shared.toggleStyleStack.last?.custom {
            return makeStyledNode(custom, ctx: &ctx)
        }
        var sub = ctx.descend("toggle")
        // Disabled, Apple's Toggle keeps its label's colour and draws the
        // switch disabled: the label gets back what `.disabled` dimmed, and
        // the switch is told (each renderer's own disabled switch).
        let enabled = ctx.env.isEnabled
        if !enabled, sub.env.disabledDimming > 0 {
            sub.env.opacity /= sub.env.disabledDimming
            sub.env.disabledDimming = 1
        }
        let labelNode = buildNode(view: label, ctx: &sub)

        // Canonical semantic node: component systems render the platform's
        // real switch; the self-drawing path swaps in the drawn switch via
        // chrome expansion (ChromeExpansion.swift).
        let binding = isOn
        let spec = HostViewSpec(
            id: ctx.path, kind: "toggle", params: enabled ? [:] : ["disabled": "1"],
            value: binding.wrappedValue ? "1" : "0", options: [],
            onChange: { binding.wrappedValue = $0 == "1" })
        let toggle = RenderNode(kind: .hostView(spec))
        toggle.identityPath = ctx.path
        // `.tint`: the switch's colour while it is on.
        toggle.tint = ctx.env.tint
        // `.labelsHidden()`: the switch alone, its label read out.
        if ctx.env.labelsHidden {
            toggle.accessibilityLabel = (label as? Text)?.content
            return toggle
        }
        // Label leading, switch trailing (the row fills its width, as in
        // SwiftUI); a spacer between keeps the switch at the trailing edge.
        let row = RenderNode(kind: .stack(.horizontal))
        row.stackAlignment = .center
        row.stackSpacing = 10
        row.expandsWidth = true
        let gap = RenderNode(kind: .spacer(nil))
        // Along the row alone, or a drawn row takes height from a Spacer below.
        gap.spacerAxis = .horizontal
        row.children = [labelNode, gap, toggle]
        // Hosts with the system's Toggle draw it with the label (host hint
        // "native"): in a List its switch takes no height from the row.
        row.hostHints.append(("native", "toggle"))
        return row
    }
}


// The view conformances, in extensions: declared on the type itself they
// would make the whole type main-actor isolated (see `View`).
extension Button: View {}
extension _StackScopedView: View {}
extension Toggle: View {}
