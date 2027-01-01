public struct VStack<Content: View> {
    let alignment: HorizontalAlignment
    let spacing: CGFloat?
    let content: Content

    public init(
        alignment: HorizontalAlignment = .center,
        spacing: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.alignment = alignment
        self.spacing = spacing
        self.content = content()
    }

    public typealias Body = Never
}

extension VStack: _PrimitiveView {
    /// Built as a primitive, statically, as Apple's says it is through its
    /// own `_makeView` (View.swift).
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let node = RenderNode(kind: .stack(.vertical))
        node.stackAlignment = Alignment(horizontal: alignment, vertical: .center)
        node.stackSpacing = spacing
        var sub = ctx.descend("V")
        sub.env.containerAlignment = ContainerAlignment(horizontal: alignment)
        node.children = buildChildren(of: content, ctx: &sub)
        for child in node.children { child.orient(along: .vertical) }
        return node
    }
}

public struct HStack<Content: View> {
    let alignment: VerticalAlignment
    let spacing: CGFloat?
    let content: Content

    public init(
        alignment: VerticalAlignment = .center,
        spacing: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.alignment = alignment
        self.spacing = spacing
        self.content = content()
    }

    public typealias Body = Never
}

extension HStack: _PrimitiveView {
    /// Built as a primitive, statically, as Apple's says it is through its
    /// own `_makeView` (View.swift).
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let node = RenderNode(kind: .stack(.horizontal))
        node.stackAlignment = Alignment(horizontal: .center, vertical: alignment)
        node.stackSpacing = spacing
        var sub = ctx.descend("H")
        sub.env.containerAlignment = ContainerAlignment(vertical: alignment)
        node.children = buildChildren(of: content, ctx: &sub)
        for child in node.children { child.orient(along: .horizontal) }
        return node
    }
}

public struct ZStack<Content: View> {
    let alignment: Alignment
    let content: Content

    public init(alignment: Alignment = .center, @ViewBuilder content: () -> Content) {
        self.alignment = alignment
        self.content = content()
    }

    public typealias Body = Never
}

extension ZStack: _PrimitiveView {
    /// Built as a primitive, statically, as Apple's says it is through its
    /// own `_makeView` (View.swift).
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let node = RenderNode(kind: .stack(.depth))
        node.stackAlignment = alignment
        var sub = ctx.descend("Z")
        sub.env.containerAlignment = ContainerAlignment(alignment)
        node.children = buildChildren(of: content, ctx: &sub)
        return node
    }
}

public struct Spacer {
    let minLength: CGFloat?

    public init(minLength: CGFloat? = nil) {
        self.minLength = minLength
    }

    public typealias Body = Never
}

extension Spacer: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        RenderNode(kind: .spacer(minLength))
    }
}

extension RenderNode {
    /// Told the axis of the stack it is in: a spacer, which grows along it,
    /// and a divider, in modifiers or not, which lies across it.
    func orient(along axis: StackAxis) {
        if case .spacer = kind {
            pinRebuildSite()
            spacerAxis = axis
            return
        }
        guard let line else { return }
        var node = self
        while node !== line {
            node.pinRebuildSite()
            node = node.children[0]
        }
        line.pinRebuildSite()
        line.spacerAxis = axis
    }

    /// The divider this node is, or its modifiers are around.
    var line: RenderNode? {
        var node = self
        while true {
            switch node.kind {
            case .divider: return node
            case .box where node.children.count == 1: node = node.children[0]
            default: return nil
            }
        }
    }
}

public struct Divider {
    public init() {}

    public typealias Body = Never
}

extension Divider: _PrimitiveView {
    /// Built as a primitive, statically, as Apple's says it is through its
    /// own `_makeView` (View.swift).
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let node = RenderNode(kind: .divider)
        node.color = Color(white: 0, opacity: 0.15)
        return node
    }
}


// The view conformances, in extensions: declared on the type itself they
// would make the whole type main-actor isolated (see `View`).
extension VStack: View {}
extension HStack: View {}
extension ZStack: View {}
extension Spacer: View {}
extension Divider: View {}
