// `GroupBox`: a box around content that belongs together, with a title.
// Apple's tree host shows the system's own box, made from the parts marked
// here; every other renderer draws this one from a stack on a filled ground.
//
// The style in effect is a stack scope (`Runtime.groupBoxStyleStack`, like
// the toggle styles').

/// A box with an optional label around a group of content.
public struct GroupBox<Label: View, Content: View> {
    let label: Label
    let content: Content

    nonisolated public init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.content = content()
        self.label = label()
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension GroupBox where Label == EmptyView {
    nonisolated public init(@ViewBuilder content: () -> Content) {
        self.init(content: content) { EmptyView() }
    }
}

extension GroupBox where Label == Text {
    @_disfavoredOverload
    nonisolated public init<S: StringProtocol>(_ title: S, @ViewBuilder content: () -> Content) {
        self.init(content: content) { Text(String(title)) }
    }
}

extension GroupBox where Label == GroupBoxStyleConfiguration.Label, Content == GroupBoxStyleConfiguration.Content {
    /// A box from a style's configuration: inside a style's body, the box
    /// the style around it draws.
    nonisolated public init(_ configuration: GroupBoxStyleConfiguration) {
        self.init { configuration.content } label: { configuration.label }
    }
}

// MARK: Styles

/// How a group box looks: Apple's protocol. An app's style makes the box
/// from `configuration` (its label and its content).
@MainActor @preconcurrency
public protocol GroupBoxStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = GroupBoxStyleConfiguration
}

/// What a `GroupBoxStyle` makes a box from.
public struct GroupBoxStyleConfiguration {
    /// The box's label, as the GroupBox was given it.
    public struct Label: View {
        let content: AnyView
        public typealias Body = Never
    }

    /// The box's content, as the GroupBox was given it.
    public struct Content: View {
        let content: AnyView
        public typealias Body = Never
    }

    public let label: GroupBoxStyleConfiguration.Label
    public let content: GroupBoxStyleConfiguration.Content
}

extension GroupBoxStyleConfiguration.Label: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode { content.makeNode(&ctx) }
}

extension GroupBoxStyleConfiguration.Content: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode { content.makeNode(&ctx) }
}

/// The platform's box.
public struct DefaultGroupBoxStyle: GroupBoxStyle {
    nonisolated public init() {}
    nonisolated public func makeBody(configuration: Configuration) -> some View {
        GroupBox(configuration).groupBoxStyle(DefaultGroupBoxStyle())
    }
}

extension GroupBoxStyle where Self == DefaultGroupBoxStyle {
    public static var automatic: DefaultGroupBoxStyle { DefaultGroupBoxStyle() }
}

/// The group box style in effect: the platform's box, or an app's style.
struct GroupBoxStyleOption: Equatable, CustomStringConvertible {
    /// An app's style: the box made from its configuration.
    var custom: (@MainActor (GroupBoxStyleConfiguration) -> AnyView)? = nil
    var customType: ObjectIdentifier? = nil
    /// Not a style of the app's: pushed round the platform's box's parts, so
    /// that a box in it knows how deep it is.
    var inBox = false

    static func == (a: GroupBoxStyleOption, b: GroupBoxStyleOption) -> Bool {
        a.customType == b.customType && a.inBox == b.inBox
    }
    var description: String { customType.map { "custom\($0.hashValue)" } ?? "automatic" }
}

extension View {
    /// The style of every GroupBox in the subtree (innermost wins).
    nonisolated public func groupBoxStyle<S: GroupBoxStyle>(_ style: S) -> some View {
        let option = style is DefaultGroupBoxStyle ? GroupBoxStyleOption() : GroupBoxStyleOption(
            custom: { configuration in AnyView(style.makeBody(configuration: configuration)) },
            customType: ObjectIdentifier(S.self))
        return _StackScopedView(content: self, keyPath: \.groupBoxStyleStack, value: option)
    }
}

extension View {
    fileprivate func _inGroupBox() -> some View {
        _StackScopedView(content: self, keyPath: \.groupBoxStyleStack, value: GroupBoxStyleOption(inBox: true))
    }
}

// MARK: Building

/// The drawn box's measures, iOS 27.2's own.
private enum GroupBoxMetrics {
    static let padding: Double = 16
    static let radius: Double = 8

    /// The ground of a box inside `depth` others: it differs from the one
    /// around it. (Apple's was measured three deep.)
    static func ground(depth: Int) -> Color {
        if depth == 0 { return .groupBoxBackground }
        return depth % 2 == 1 ? .groupBoxInner : .groupBoxInnermost
    }
}

extension Runtime {
    /// How many of the platform's boxes the view being built is in.
    var groupBoxDepth: Int { groupBoxStyleStack.reduce(0) { $0 + ($1.inBox ? 1 : 0) } }
}

extension GroupBox: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        // An app's style: its body is built with the style taken off the
        // stack, so a GroupBox inside it is drawn by the style around.
        if let custom = Runtime.shared.groupBoxStyleStack.last?.custom {
            let enclosing = Runtime.shared.groupBoxStyleStack
            Runtime.shared.groupBoxStyleStack.removeLast()
            defer { Runtime.shared.groupBoxStyleStack = enclosing }
            let made = custom(GroupBoxStyleConfiguration(
                label: .init(content: AnyView(label)), content: .init(content: AnyView(content))))
            var sub = ctx.descend("groupboxstyle")
            return buildNode(view: made, ctx: &sub)
        }
        var sub = ctx.descend("groupbox")
        // The label takes the width it is offered, so a box with one does; a
        // box without is as wide as its content. The content is centred.
        return buildNode(view: VStack {
            if Label.self != EmptyView.self {
                label.font(.headline)._hostPart("label").frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack { content }._hostPart("content")
        }
        ._inGroupBox()
        .padding(GroupBoxMetrics.padding)
        .background(GroupBoxMetrics.ground(depth: Runtime.shared.groupBoxDepth), in: RoundedRectangle(cornerRadius: GroupBoxMetrics.radius, style: .continuous))
        ._hostRole("groupbox"), ctx: &sub)
    }
}

// The view conformance, in an extension: declared on the type itself it
// would make the whole type main-actor isolated (see `View`).
extension GroupBox: View {}
