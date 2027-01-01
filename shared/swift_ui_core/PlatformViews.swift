
// Bridging platform-native components into the view hierarchy.
//
// Host views: native widgets the host materializes over the canvas, keyed by
// structural identity, by a `kind` the host understands, with parameters and
// a value, and a callback when the user changes them (a real DOM element on
// the web, an Android View). Picker and DatePicker are built-in consumers
// backed by `<select>` and `<input type=date>` on web and the native
// equivalents on Android; the Isomer module's `PlatformViewRepresentable`
// (the cross-platform analogue of UIViewRepresentable) is an app's. On Apple
// the real SwiftUI types are used instead.

import Foundation

func hostViewIntrinsicSize(_ spec: HostViewSpec) -> CGSize {
    switch spec.kind {
    case "datepicker":
        return CGSize(width: 160, height: 34)
    case "picker":
        return CGSize(width: 200, height: 34)
    case "menu":
        return CGSize(width: 120, height: 34)
    case "webview", "metal":
        return CGSize(width: 320, height: 240)
    case "video":
        return CGSize(width: 320, height: 200)
    case "image":
        return CGSize(width: 120, height: 120)
    case "navbar":
        return CGSize(width: 320, height: 44)
    case "tabbar":
        return CGSize(width: 320, height: 56)
    default:
        return CGSize(width: 200, height: 34)
    }
}

/// Every host view kind Isomer makes itself, by how it is sized: the one
/// place they are listed. tests/host_view_kinds reads Isomer's sources and
/// fails on a kind made there that isn't here (or one here made nowhere),
/// so a new kind can't change layout unnoticed. A kind that isn't Isomer's
/// (an app's own representable) fills a proposed height, as a
/// UIViewRepresentable does.
package enum IsomerHostViewKinds {
    /// Keep their own height whatever is proposed, as Apple's controls,
    /// bars and presenters do.
    package static let keepHeight: Set<String> = [
        "datepicker", "picker", "menu", "toggle", "search", "navbar", "tabbar", "tabs", "navstack",
        "navsplit", "photos", "files", "export", "camera", "quickLook",
    ]
    /// Fill a proposed height, as their Apple counterparts do.
    package static let fillHeight: Set<String> = ["video", "webview", "image", "map", "metal"]
    /// Families named by a prefix: the platform-flavoured control
    /// representables (an HTML input, an Android widget, a Win32 or Linux
    /// control) keep their height; a bridged native view fills.
    package static let keepHeightPrefixes = ["html:", "android:", "win:", "linux:"]
    package static let fillHeightPrefixes = ["bridge:"]

    /// Whether `kind` is one of Isomer's own.
    package static func isIsomers(_ kind: String) -> Bool {
        keepHeight.contains(kind) || fillHeight.contains(kind)
            || (keepHeightPrefixes + fillHeightPrefixes).contains { kind.hasPrefix($0) }
    }
}

/// Whether a host view keeps its own height whatever is proposed (Isomer's
/// controls); every other one fills a proposed height.
package func hostViewKeepsItsHeight(_ kind: String) -> Bool {
    IsomerHostViewKinds.keepHeight.contains(kind)
        || IsomerHostViewKinds.keepHeightPrefixes.contains { kind.hasPrefix($0) }
}

// MARK: - Host views

/// A native widget the host materializes by `kind`, keyed where it stands:
/// the node the Isomer module's representables build (their protocol,
/// `PlatformViewRepresentable`, is the Isomer module's, not Apple's).
/// Under a self-drawing renderer, embedded platform surfaces (WebView,
/// VideoPlayer) become drawn placeholders, the GPU layer cannot rasterize
/// their contents, while app-authored representables remain the native
/// escape hatch.
package func hostViewNode(
    kind: String, parameters: [String: String], value: String, options: [String] = [],
    onChange: @escaping (String) -> Void, ctx: inout BuildContext
) -> RenderNode {
    let spec = HostViewSpec(
        id: ctx.path,
        kind: kind,
        params: parameters,
        value: value,
        options: options,
        onChange: onChange
    )
    let node = RenderNode(kind: .hostView(spec))
    node.identityPath = ctx.path
    // A Metal view, a map or a web view takes the space it is offered, both
    // ways, as an MTKView and SwiftUI's Map and WebView do (under a component
    // renderer a layer that only hugs its content left the element 0×0, and
    // a web view beside others in a stack as tall as its page).
    if kind == "metal" || kind == "map" || kind == "webview" {
        node.expandsWidth = true
        node.expandsHeight = true
    }
    return node
}

/// A host view as a view: the Isomer module's representables are one.
package struct HostViewPrimitive {
    let kind: String
    let parameters: [String: String]
    let value: String
    let onChange: (String) -> Void

    package init(kind: String, parameters: [String: String], value: String, onChange: @escaping (String) -> Void) {
        self.kind = kind
        self.parameters = parameters
        self.value = value
        self.onChange = onChange
    }
}

extension HostViewPrimitive: _PrimitiveView {
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        hostViewNode(kind: kind, parameters: parameters, value: value, onChange: onChange, ctx: &ctx)
    }
}

/// A host view's node is its inputs (its kind, parameters and value) and
/// its change handler: a view holding one (a full-screen surface behind a
/// screen) is reused like any other, and its build reads no runtime state.
extension HostViewPrimitive: _ReusableBuild {}

extension HostViewPrimitive: View {
    // A `package` type: the internal primitives' default can't answer for
    // it (View.swift), so it says what it is here.
    package static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }
}

// The per-platform refinements (WasmViewRepresentable,
// AndroidViewRepresentable, WindowsViewRepresentable, LinuxViewRepresentable)
// and NativeSlider are the Isomer module's
// (shared/swift_ui_extensions/PlatformViews.swift).

// MARK: - Picker

public struct Picker<Label: View, SelectionValue: Hashable, Content: View> {
    let label: Label
    let selection: Binding<SelectionValue>
    let content: Content

    public init(selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.label = label()
        self.selection = selection
        self.content = content()
    }

    /// SwiftUI's first one, which it no longer recommends.
    public init(selection: Binding<SelectionValue>, label: Label, @ViewBuilder content: () -> Content) {
        self.init(selection: selection, content: content) { label }
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

/// `Label<Text, Image>`, where a type's own `Label` hides the view's name.
public typealias _SymbolLabel = Label<Text, Image>

extension Picker where Label == Text {
    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content) {
        self.init(selection: selection, content: content) { Text(title) }
    }
}

extension Picker where Label == _SymbolLabel {
    @_disfavoredOverload
    public init<S: StringProtocol>(
        _ title: S, systemImage: String, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content
    ) {
        self.init(selection: selection, content: content) { _SymbolLabel(title, systemImage: systemImage) }
    }
}

extension Picker: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        // Collect the tagged options from the content.
        var tags: [PickerOption<SelectionValue>] = []
        collectPickerOptions(content, ctx: &ctx, into: &tags)

        // The hosts' own pickers have words for a label, which they show in a
        // row alone; anything else stands beside the picker there.
        let title = (label as? Text)?.content ?? optionWords(label, ctx: &ctx).title
        let style = Runtime.shared.pickerStyleStack.last ?? ""
        let ownLabel = isMoreThanWords(label) && ctx.env.formRow && !ctx.env.labelsHidden && ["", "menu"].contains(style)

        let selectedKey = "\(selection.wrappedValue)"
        let selectedIndex = tags.firstIndex { $0.key == selectedKey } ?? 0

        let binding = selection
        let captured = tags
        // Canonical semantic node; the self-drawing path swaps in
        // DrawnPopUpList via chrome expansion.
        var spec = HostViewSpec(
            id: ctx.path,
            kind: "picker",
            params: ["title": title, "style": style,
                     "labelsHidden": ctx.env.labelsHidden || ownLabel ? "1" : "", "formRow": ctx.env.formRow ? "1" : ""],
            value: String(selectedIndex),
            options: tags.map { $0.label },
            onChange: { newValue in
                if let index = Int(newValue), index >= 0, index < captured.count {
                    binding.wrappedValue = captured[index].value
                }
            }
        )
        if !ctx.env.isEnabled {
            spec.params["disabled"] = "1"
            spec.onChange = nil
        }
        let node = RenderNode(kind: .hostView(spec))
        node.identityPath = ctx.path
        return ownLabel ? labelledControl(label, node, spread: true, ctx: &ctx) : node
    }
}

extension Picker: _AnyPicker {
    var _pickerLabel: any View { label }

    func _pickerChoices(_ ctx: inout BuildContext) -> [(title: String, symbol: String?, chosen: Bool, choose: () -> Void)] {
        var options: [PickerOption<SelectionValue>] = []
        collectPickerOptions(content, ctx: &ctx, into: &options)
        let selected = "\(selection.wrappedValue)", binding = selection
        return options.map { option in
            (option.label, option.symbol, option.key == selected, { binding.wrappedValue = option.value })
        }
    }
}

/// `.pickerStyle`: `.segmented` renders a segmented control on hosts that
/// have one (web react — inline and in toolbar items); other styles are
/// advisory and keep the host's pop-up list.
public protocol PickerStyle {
}

public struct DefaultPickerStyle: PickerStyle, NamedStyle {
    nonisolated public init() {}
    var styleName: String { "" }
}

public struct MenuPickerStyle: PickerStyle, NamedStyle {
    nonisolated public init() {}
    var styleName: String { "menu" }
}

public struct SegmentedPickerStyle: PickerStyle, NamedStyle {
    nonisolated public init() {}
    var styleName: String { "segmented" }
}

public struct InlinePickerStyle: PickerStyle, NamedStyle {
    nonisolated public init() {}
    var styleName: String { "inline" }
}

public struct WheelPickerStyle: PickerStyle, NamedStyle {
    nonisolated public init() {}
    var styleName: String { "wheel" }
}

public struct NavigationLinkPickerStyle: PickerStyle, NamedStyle {
    nonisolated public init() {}
    var styleName: String { "navigationLink" }
}

public struct PalettePickerStyle: PickerStyle, NamedStyle {
    nonisolated public init() {}
    var styleName: String { "palette" }
}

extension PickerStyle where Self == DefaultPickerStyle {
    nonisolated public static var automatic: DefaultPickerStyle { DefaultPickerStyle() }
}

extension PickerStyle where Self == MenuPickerStyle {
    nonisolated public static var menu: MenuPickerStyle { MenuPickerStyle() }
}

extension PickerStyle where Self == SegmentedPickerStyle {
    nonisolated public static var segmented: SegmentedPickerStyle { SegmentedPickerStyle() }
}

extension PickerStyle where Self == InlinePickerStyle {
    nonisolated public static var inline: InlinePickerStyle { InlinePickerStyle() }
}

extension PickerStyle where Self == WheelPickerStyle {
    nonisolated public static var wheel: WheelPickerStyle { WheelPickerStyle() }
}

extension PickerStyle where Self == NavigationLinkPickerStyle {
    nonisolated public static var navigationLink: NavigationLinkPickerStyle { NavigationLinkPickerStyle() }
}

extension PickerStyle where Self == PalettePickerStyle {
    nonisolated public static var palette: PalettePickerStyle { PalettePickerStyle() }
}

extension View {
    nonisolated public func pickerStyle<S: PickerStyle>(_ style: S) -> some View {
        _PickerStyleView(content: self, style: styleName(style, otherwise: ""))
    }

    /// `.labelsHidden()`: controls leave out their own label (param
    /// "labelsHidden" for hosts whose controls show one, as a Picker in a
    /// Form does).
    nonisolated public func labelsHidden() -> some View {
        _EnvironmentModifier(child: self, descend: "nolabels") { env in env.labelsHidden = true }
    }
}

struct _PickerStyleView<Content: View> {
    let content: Content
    let style: String

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

/// The style and the view it is for, whatever that view is.
protocol _AnyPickerStyleView {
    var _pickerStyle: String { get }
    var _styledContent: any View { get }
}

extension _PickerStyleView: _AnyPickerStyleView {
    var _pickerStyle: String { style }
    var _styledContent: any View { content }
}

extension _PickerStyleView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        Runtime.shared.pickerStyleStack.append(style)
        defer { Runtime.shared.pickerStyleStack.removeLast() }
        var sub = ctx.descend("pickerstyle")
        return buildNode(view: content, ctx: &sub)
    }
}

/// One of a picker's choices.
private struct PickerOption<Value> {
    /// The tag's description, what the selection is compared by.
    let key: String
    let label: String
    let symbol: String?
    let value: Value
}

/// Walks a Picker's content, pulling out each tagged row's (tag, label).
@MainActor
private func collectPickerOptions<SelectionValue: Hashable>(
    _ view: any View,
    ctx: inout BuildContext,
    into tags: inout [PickerOption<SelectionValue>]
) {
    if let tagged = view as? _AnyTaggedView {
        if let value = tagged.tagValue as? SelectionValue {
            let words = optionWords(tagged.content, ctx: &ctx)
            tags.append(PickerOption(key: "\(tagged.tagValue)", label: words.title, symbol: words.symbol, value: value))
        }
        return
    }
    // A ForEach's choices without a tag are chosen by their elements' ids.
    if let indexed = view as? _IndexedRows {
        let rows = indexed.indexedRows()
        for index in 0 ..< rows.count {
            var sub = ctx.descend("fe-" + _pathSegment(rows.id(index)))
            let choice = rows.view(index)
            if let tag = rows.tag?(index), let value = tag as? SelectionValue, !_holdsTags(choice) {
                let words = optionWords(choice, ctx: &sub)
                tags.append(PickerOption(key: "\(tag)", label: words.title, symbol: words.symbol, value: value))
            } else {
                collectPickerOptions(choice, ctx: &sub, into: &tags)
            }
        }
        return
    }
    if let multi = view as? _MultiView {
        for entry in multi.childViews() {
            var sub = ctx.descend(entry.suffix)
            collectPickerOptions(entry.view, ctx: &sub, into: &tags)
        }
        return
    }
    // A non-tagged view (e.g. a plain Text in a ForEach over Hashable data):
    // use its rendered text as both label and tag.
    let words = optionWords(view, ctx: &ctx)
    if let value = words.title as? SelectionValue {
        tags.append(PickerOption(key: words.title, label: words.title, symbol: words.symbol, value: value))
    }
}

/// Whether a choice in a ForEach has tags of its own (or is several).
private func _holdsTags(_ view: any View) -> Bool {
    view is _AnyTaggedView || view is _MultiView
}

/// An option's words (a `Label`'s title, not its symbol's glyph) and its
/// symbol.
@MainActor
private func optionWords(_ view: any View, ctx: inout BuildContext) -> (title: String, symbol: String?) {
    var sub = ctx.descend("opt")
    let node = buildNode(view: view, ctx: &sub)
    return (firstTextIn(node) ?? "", firstSymbolIn(node))
}

// MARK: - tag()

protocol _AnyTaggedView {
    var tagValue: AnyHashable { get }
    var content: any View { get }
}

struct _TaggedView<V: Hashable, Content: View>: _AnyTaggedView {
    let value: V
    let inner: Content

    var tagValue: AnyHashable { AnyHashable(value) }
    var content: any View { inner }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension _TaggedView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        var sub = ctx.descend("tagged")
        return buildNode(view: inner, ctx: &sub)
    }
}

extension View {
    nonisolated public func tag<V: Hashable>(_ tag: V, includeOptional: Bool = true) -> some View {
        _TaggedView(value: tag, inner: self)
    }
}

// MARK: - DatePicker

/// The host shows its own date and time inputs (`<input type=date>` and
/// `type=time` on the web, Material's pickers on Android), for the components
/// asked for. With a range, a date before or after it is shown as its nearest
/// end and can't be picked; the binding itself is left until one is.
public struct DatePicker<Label: View> {
    let label: Label
    let selection: Binding<Date>
    let range: DatePickerRange
    let components: DatePickerComponents

    init(selection: Binding<Date>, range: DatePickerRange, components: DatePickerComponents, label: Label) {
        self.label = label
        self.selection = selection
        self.range = range
        self.components = components
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

/// The dates a picker offers: from one, through one, both or any.
struct DatePickerRange {
    var from: Date?
    var through: Date?

    func nearest(to date: Date) -> Date {
        // (An app's range has its ends in order; a ClosedRange can't be made otherwise.)
        if let from, date < from { return from }
        if let through, date > through { return through }
        return date
    }
}

extension DatePicker {
    public typealias Components = DatePickerComponents

    public init(selection: Binding<Date>, displayedComponents: DatePicker<Label>.Components = [.hourAndMinute, .date], @ViewBuilder label: () -> Label) {
        self.init(selection: selection, range: DatePickerRange(), components: displayedComponents, label: label())
    }

    public init(selection: Binding<Date>, in range: ClosedRange<Date>, displayedComponents: DatePicker<Label>.Components = [.hourAndMinute, .date], @ViewBuilder label: () -> Label) {
        self.init(selection: selection, range: DatePickerRange(from: range.lowerBound, through: range.upperBound), components: displayedComponents, label: label())
    }

    public init(selection: Binding<Date>, in range: PartialRangeFrom<Date>, displayedComponents: DatePicker<Label>.Components = [.hourAndMinute, .date], @ViewBuilder label: () -> Label) {
        self.init(selection: selection, range: DatePickerRange(from: range.lowerBound), components: displayedComponents, label: label())
    }

    public init(selection: Binding<Date>, in range: PartialRangeThrough<Date>, displayedComponents: DatePicker<Label>.Components = [.hourAndMinute, .date], @ViewBuilder label: () -> Label) {
        self.init(selection: selection, range: DatePickerRange(through: range.upperBound), components: displayedComponents, label: label())
    }
}

extension DatePicker where Label == Text {
    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, selection: Binding<Date>, displayedComponents: DatePicker<Label>.Components = [.hourAndMinute, .date]) {
        self.init(selection: selection, displayedComponents: displayedComponents) { Text(title) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, selection: Binding<Date>, in range: ClosedRange<Date>, displayedComponents: DatePicker<Label>.Components = [.hourAndMinute, .date]) {
        self.init(selection: selection, in: range, displayedComponents: displayedComponents) { Text(title) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, selection: Binding<Date>, in range: PartialRangeFrom<Date>, displayedComponents: DatePicker<Label>.Components = [.hourAndMinute, .date]) {
        self.init(selection: selection, in: range, displayedComponents: displayedComponents) { Text(title) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, selection: Binding<Date>, in range: PartialRangeThrough<Date>, displayedComponents: DatePicker<Label>.Components = [.hourAndMinute, .date]) {
        self.init(selection: selection, in: range, displayedComponents: displayedComponents) { Text(title) }
    }
}

/// A control the host draws, beside a label of the app's own views: the hosts'
/// controls have words for a label. The control has the words too, hidden, for
/// a screen reader. The label leads and the value trails, over the width there
/// is, where `spread`; otherwise the value follows it.
@MainActor
private func labelledControl(_ label: any View, _ control: RenderNode, spread: Bool, ctx: inout BuildContext) -> RenderNode {
    var sub = ctx.descend("labelled")
    let row = HStack(spacing: 8) {
        AnyView(label)
        if spread { Spacer(minLength: 0) }
        BuiltNode(node: control)
    }
    return buildNode(view: row, ctx: &sub)
}

/// Whether a control's label is more than the words its host has for one.
private func isMoreThanWords(_ label: any View) -> Bool { !(label is Text || label is EmptyView) }

/// What a date picker shows: the date, the time.
public struct DatePickerComponents: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let hourAndMinute = DatePickerComponents(rawValue: 1 << 0)
    public static let date = DatePickerComponents(rawValue: 1 << 1)
}

extension DatePicker: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let binding = selection
        let styles = ctx.env[_DatePickerStylesKey.self]
        // An app's style: its body is built with the style taken off, so a
        // DatePicker inside it is drawn by the style around.
        if let custom = styles.last?.custom {
            var sub = ctx.descend("datepickerstyled")
            sub.env[_DatePickerStylesKey.self].removeLast()
            return buildNode(view: custom(DatePickerStyleConfiguration(
                label: .init(content: AnyView(label)), selection: binding, minimumDate: range.from, maximumDate: range.through,
                displayedComponents: components)), ctx: &sub)
        }
        // The month in place (DatePickerStyle.swift), if there is a date in it.
        let graphical = styles.last?.name == "graphical" && components.contains(.date)
        // Canonical semantic node; the self-drawing path swaps in
        // DrawnDatePicker via chrome expansion.
        // The value in the user's time zone: the date (yyyy-MM-dd) as `v`,
        // its time (HH:mm) and the components shown as params. A host sends
        // back a date (its time kept), "time:HH:mm" (its date kept), or both
        // ("yyyy-MM-ddTHH:mm"); it formats them for its locale itself.
        // Of a range, the nearest date in it; the limits are those of what is
        // shown: the first and last day, and the first and last time of the
        // day shown, where it is that first or last day.
        let range = range
        let local = DatePickerValue(range.nearest(to: binding.wrappedValue))
        let words = (label as? Text)?.content ?? optionWords(label, ctx: &ctx).title
        // Words the host shows; anything else stands beside it.
        let ownLabel = isMoreThanWords(label) && !ctx.env.labelsHidden && !graphical
        var shown: [String] = []
        if components.contains(.date) { shown.append("date") }
        if components.contains(.hourAndMinute) { shown.append("time") }
        var spec = HostViewSpec(
            id: ctx.path,
            kind: "datepicker",
            params: [
                "title": words, "labelsHidden": ctx.env.labelsHidden || ownLabel ? "1" : "",
                "components": shown.joined(separator: ","), "time": local.time,
            ],
            value: local.date,
            options: [],
            onChange: { value in
                if let date = DatePickerValue.date(range.nearest(to: binding.wrappedValue), changedBy: value) {
                    binding.wrappedValue = range.nearest(to: date)
                }
            }
        )
        if let first = range.from.map(DatePickerValue.init) {
            spec.params["minDate"] = first.date
            if first.date == local.date { spec.params["minTime"] = first.time }
        }
        if let last = range.through.map(DatePickerValue.init) {
            spec.params["maxDate"] = last.date
            if last.date == local.date { spec.params["maxTime"] = last.time }
        }
        if !ctx.env.isEnabled {
            spec.params["disabled"] = "1"
            spec.onChange = nil
        }
        if let style = styles.last?.name, style != "automatic" { spec.params["style"] = style }
        let node = RenderNode(kind: .hostView(spec))
        node.identityPath = ctx.path
        if graphical {
            var sub = ctx.descend("month")
            sub.env[_DatePickerStylesKey.self] = []
            let send = spec.onChange
            let month = MonthCalendar(
                day: local.date, first: spec.params["minDate"], last: spec.params["maxDate"], today: DatePickerValue(Date()).date,
                tint: ctx.env.tint ?? .accentColor, pick: { send?($0) })
            let range = range, both = components.contains(.hourAndMinute)
            node.children = [buildNode(view: VStack(spacing: 0) {
                month
                if both {
                    HStack(spacing: 8) {
                        Text("Time").font(.system(size: 17, weight: .semibold)).foregroundColor(.primary)
                        Spacer(minLength: 0)
                        DatePicker<Text>(selection: binding, range: range, components: .hourAndMinute, label: Text("Time")).labelsHidden()
                    }
                    .padding(.horizontal, 8)
                    .frame(minHeight: 48)
                }
            }
            // No wider than days of 56 points, in the middle of a wider place.
            .frame(maxWidth: 7 * 56)
            .frame(maxWidth: .infinity)
            .padding(.leading, 8)
            .padding(.bottom, both ? 25 : 11), ctx: &sub)]
            node.expandsWidth = true
            return node
        }
        // A phone's label leads and its value trails, over the width there is.
        node.expandsWidth = Runtime.shared.compactWidth && !ctx.env.labelsHidden && !ownLabel && !words.isEmpty
        // As SwiftUI's: over the width on a phone, together elsewhere.
        return ownLabel ? labelledControl(label, node, spread: Runtime.shared.compactWidth, ctx: &ctx) : node
    }
}

/// A date picker's value in the user's calendar and time zone: its date
/// (yyyy-MM-dd) and time (HH:mm), and a host's change applied to a date.
package struct DatePickerValue {
    package let date: String
    package let time: String

    package init(_ value: Date) {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: value)
        date = "\(Self.pad(parts.year, 4))-\(Self.pad(parts.month))-\(Self.pad(parts.day))"
        time = "\(Self.pad(parts.hour)):\(Self.pad(parts.minute))"
    }

    private static func pad(_ number: Int?, _ width: Int = 2) -> String {
        let text = String(number ?? 0)
        return String(repeating: "0", count: max(0, width - text.count)) + text
    }

    /// The day (yyyy-MM-dd) that many years, months or days on, as the
    /// calendar has it: a month after 31 January is February's last day.
    package static func day(_ day: String, stepping component: Calendar.Component, by count: Int) -> String {
        // At noon, which every day has.
        guard let noon = date(Date(timeIntervalSinceReferenceDate: 0), changedBy: day + "T12:00"),
              let stepped = Calendar.current.date(byAdding: component, value: count, to: noon) else { return day }
        return DatePickerValue(stepped).date
    }

    /// The time (HH:mm) with its hour or its minute turned, each round its
    /// own dial: a minute after 07:59 is 07:00.
    package static func time(_ time: String, hours: Int = 0, minutes: Int = 0) -> String {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return time }
        return "\(pad((parts[0] + hours + 24) % 24)):\(pad((parts[1] + minutes + 60) % 60))"
    }

    /// `value` with a host's change: "yyyy-MM-dd" (the time kept),
    /// "time:HH:mm" (the date kept) or "yyyy-MM-ddTHH:mm"; nil for neither.
    package static func date(_ value: Date, changedBy change: String) -> Date? {
        let calendar = Calendar.current
        var parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: value)
        var datePart: Substring?
        var timePart: Substring?
        if change.hasPrefix("time:") {
            timePart = change.dropFirst(5)
        } else if let t = change.firstIndex(of: "T") {
            datePart = change[..<t]
            timePart = change[change.index(after: t)...]
        } else {
            datePart = Substring(change)
        }
        if let datePart {
            let numbers = datePart.split(separator: "-").compactMap { Int($0) }
            guard numbers.count == 3 else { return nil }
            parts.year = numbers[0]
            parts.month = numbers[1]
            parts.day = numbers[2]
        }
        if let timePart {
            let numbers = timePart.split(separator: ":").compactMap { Int($0) }
            guard numbers.count >= 2 else { return nil }
            parts.hour = numbers[0]
            parts.minute = numbers[1]
            parts.second = 0
        }
        return calendar.date(from: parts)
    }
}

// The view conformances, in extensions: declared on the type itself they
// would make the whole type main-actor isolated (see `View`).
extension Picker: View {}
extension _PickerStyleView: View {}
extension _TaggedView: View {}
extension DatePicker: View {}
