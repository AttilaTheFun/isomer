/// Main-actor isolated, as SwiftUI's is: a type that says it is a `View`
/// where it is declared lives on the main actor, `body` and all. (Isomer's
/// own views take the conformance in an extension instead, which leaves
/// their initializers free to be called from anywhere — Apple's are
/// `nonisolated` to the same end — and the modifiers in `extension View`
/// are `nonisolated` for it too.) `@preconcurrency`, as SwiftUI's also is:
/// code in the Swift 5 language mode that makes a view of its own outside
/// the main actor is not refused for it; Swift 6 code is held to it.
///
/// Each view also says what it is, as Apple's do, through `_makeView` (the
/// node it makes) and `_makeViewList` (the views it stands for in a
/// container): Apple's requirements and names (GraphValue.swift). The
/// defaults below build it as the builder always has.
@MainActor @preconcurrency
public protocol View {
    static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs
    static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs
    static func _viewListCount(inputs: _ViewListCountInputs) -> Int?

    associatedtype Body: View

    @ViewBuilder var body: Body { get }
}

extension View {
    /// A view with a body: built through it (Reuse.swift). Every view of
    /// Isomer's with no body says what it is with a `_makeView` of its own;
    /// one that doesn't (`Body` is `Never`) is asked, as before.
    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        if Body.self == Never.self {
            return _ViewOutputs(node: buildNodeByKind(view: view.value, ctx: &inputs.context.pointee))
        }
        return _ViewOutputs(node: buildCompositeReusing(view.value, ctx: &inputs.context.pointee))
    }

    public static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs {
        appendChildrenByKind(of: view.value, ctx: &inputs.context.pointee, into: &inputs.nodes.pointee)
        return _ViewListOutputs()
    }

    public static func _viewListCount(inputs: _ViewListCountInputs) -> Int? { nil }
}

extension Never: View {
    public typealias Body = Never
}

extension View where Body == Never {
    /// A primitive view has no body: the runtime builds its node itself.
    /// (Apple's primitive views keep theirs out of their interface; this
    /// one declaration stands for all of Isomer's.)
    public var body: Never { fatalError("primitive view") }
}

public struct EmptyView {
    public init() {}
    public typealias Body = Never
}

/// A type-erased view.
public struct AnyView {
    let wrapped: any View

    public init<V: View>(_ view: V) {
        wrapped = view
    }

    public typealias Body = Never
}

// MARK: - Internal build protocols

/// Views that translate directly into render nodes rather than via `body`.
protocol _PrimitiveView {
    /// Called while the tree is built, on the main actor.
    @MainActor func makeNode(_ ctx: inout BuildContext) -> RenderNode
    /// Whether the view is a `_ReusableBuild`, and whether this build of it
    /// is pure (`_buildsPurely`): answered through this conformance (the
    /// defaults below), not asked as a cast, whose first answer for each
    /// type, yes or no, scanned every conformance in the program.
    static var _isReusableBuild: Bool { get }
    func _buildIsPure(_ ctx: BuildContext) -> Bool
    /// An impure build of it only registers for the frame (a presentation
    /// open): made afresh by each whole build, kept by a partial frame that
    /// doesn't build it, so it isn't built again every frame (InPlace.swift).
    static var _impureBuildRegistersForFrame: Bool { get }
    /// Whether the view is an `_AroundViews`, answered the same way.
    static var _isAroundViews: Bool { get }
}

extension _PrimitiveView {
    static var _isReusableBuild: Bool { false }
    func _buildIsPure(_ ctx: BuildContext) -> Bool { false }
    static var _impureBuildRegistersForFrame: Bool { false }
    static var _isAroundViews: Bool { false }
}

extension _PrimitiveView where Self: _AroundViews {
    static var _isAroundViews: Bool { true }
}

extension _PrimitiveView where Self: _ReusableBuild {
    static var _isReusableBuild: Bool { true }
    func _buildIsPure(_ ctx: BuildContext) -> Bool { _buildsPurely(ctx) }
}

/// An internal primitive: it says it is one through `_makeView`, statically,
/// with no question asked of its type (View.swift). A public view can't take
/// this default (Swift wants a public requirement's witness public, and an
/// extension constrained to an internal protocol can't declare one), so the
/// public primitives say it each in their own way (docs/frameworks_in_the_sdk.md).
protocol _InternalPrimitiveView: _PrimitiveView {}

extension View where Self: _InternalPrimitiveView {
    static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }
}

/// A primitive's node. Built-in views that don't say they build purely read
/// or register runtime state: nothing around them is reused (Reuse.swift).
@MainActor
func buildPrimitive<P: _PrimitiveView>(_ primitive: P, ctx: inout BuildContext) -> RenderNode {
    if !(P._isReusableBuild && primitive._buildIsPure(ctx)) {
        Runtime.shared.markBuildVolatile(registersForFrame: P._impureBuildRegistersForFrame)
        _frameLogVolatile(primitive)
    }
    return primitive.makeNode(&ctx)
}

/// Views that represent zero or more child views (TupleView, ForEach, if/else
/// content, ...). Containers flatten these when collecting children.
protocol _MultiView {
    func childViews() -> [(suffix: String, view: any View)]
    /// Whether it is several views by its type (a ForEach's count aside);
    /// an `if` is one, or none, or what is in it.
    @MainActor static var _isSeveral: Bool { get }
}

extension _MultiView {
    @MainActor static var _isSeveral: Bool { true }
}

extension EmptyView: _MultiView {
    @MainActor static var _isSeveral: Bool { false }
    /// The views it stands for, built where it is (View.swift's `buildMulti`).
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildMulti(view.value, ctx: &inputs.context.pointee))
    }

    func childViews() -> [(suffix: String, view: any View)] { [] }
}

extension AnyView: _PrimitiveView {
    /// Built as a primitive, statically, as Apple's says it is through its
    /// own `_makeView` (View.swift).
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        var sub = ctx.descend("any")
        return buildNode(view: wrapped, ctx: &sub)
    }
}

public struct TupleView<T> {
    let elements: [any View]

    init(_ elements: [any View]) {
        self.elements = elements
    }

    public typealias Body = Never
}

extension TupleView: _MultiView {
    /// The views it stands for, built where it is (View.swift's `buildMulti`).
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildMulti(view.value, ctx: &inputs.context.pointee))
    }

    func childViews() -> [(suffix: String, view: any View)] {
        elements.enumerated().map { (String($0.offset), $0.element) }
    }
}

/// An `if`/`else` or `switch` of views (or of toolbar content: Apple's
/// is unconstrained, its conformances conditional, and so is this one).
public struct _ConditionalContent<TrueContent, FalseContent> {
    enum Storage {
        case trueContent(TrueContent)
        case falseContent(FalseContent)
    }

    let storage: Storage

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension _ConditionalContent: _MultiView where TrueContent: View, FalseContent: View {
    @MainActor static var _isSeveral: Bool { _standsForSeveral(TrueContent.self) && _standsForSeveral(FalseContent.self) }
    /// The views it stands for, built where it is (View.swift's `buildMulti`).
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildMulti(view.value, ctx: &inputs.context.pointee))
    }

    func childViews() -> [(suffix: String, view: any View)] {
        switch storage {
        case .trueContent(let view): return [("then", view)]
        case .falseContent(let view): return [("else", view)]
        }
    }
}

extension Optional: View where Wrapped: View {
    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension Optional: _MultiView where Wrapped: View {
    @MainActor static var _isSeveral: Bool { false }
    /// The views it stands for, built where it is (View.swift's `buildMulti`).
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildMulti(view.value, ctx: &inputs.context.pointee))
    }

    func childViews() -> [(suffix: String, view: any View)] {
        switch self {
        case .some(let view): return [("some", view)]
        case .none: return []
        }
    }
}

public struct Group<Content: View> {
    let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension Group: _MultiView {
    @MainActor static var _isSeveral: Bool { _standsForSeveral(Content.self) }
    /// The views it stands for, built where it is (View.swift's `buildMulti`).
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildMulti(view.value, ctx: &inputs.context.pointee))
    }

    func childViews() -> [(suffix: String, view: any View)] {
        [("group", content)]
    }
}


// The view conformances, in extensions: declared on the type itself they
// would make the whole type main-actor isolated (see `View`).
extension EmptyView: View {}
extension AnyView: View {}
extension TupleView: View {}
extension _ConditionalContent: View where TrueContent: View, FalseContent: View {}
extension Group: View {}
