// A modifier over several views. SwiftUI's rule (measured on iOS 27.2, in a
// List, a Form and in stacks): a Group's, a ForEach's, an `if`'s or a
// Section's views stay the views of what they are in, and
//
// - what draws or places (`.padding`, `.background`, `.opacity`), what takes a
//   gesture and what sets a style is each view's;
// - `.onAppear`, `.onDisappear` and `.task` are once for all of them: they
//   appear with the first of them and disappear with the last;
// - `.onChange`, a title and what presents (a sheet, an alert) are once as
//   well, and nothing of the views: a title or a sheet while there is a view,
//   a change always, its `initial:` as the first view comes. (A sheet is each view's on iOS: they all
//   present it, and none stays up. Here it is shown.) A toolbar's items are
//   there once a view, as on iOS. `.onOpenURL` and
//   `.onReceive` are there without a view too.
//
// What is around all a scroll view, a sheet, a cover, a popover or an overlay
// shows is around that as one: it appears with it, without a view too, and
// stays as views in it come and go (`buildColumn(of:ctx:whole:)`,
// `buildLayers(of:ctx:)`, Node.swift). In a
// window, a navigation stack or a stack it goes by its views, as above.
//
// Stacks and other containers follow it through `_severalViews`, a List as it
// finds its rows (`collectRowSlots`, Scroll.swift).

/// One of our views around another: a modifier.
protocol _AroundViews: _AroundOneView {
    /// The modifier around one of the views its content stands for. `all`:
    /// the place of the whole.
    @MainActor func _around(_ view: any View, all: String) -> any View
    /// A `.once` around no view, to do its work; `shown`: whether there is a
    /// view in its content. Without one most do nothing.
    @MainActor func _alone(shown: Bool) -> (any View)?
    var _rule: _AroundRule { get }
    /// Whether it does something as its view comes or goes, and nothing else.
    var _isLife: Bool { get }
    /// Where a modifier that changes only what its content is built in (the
    /// environment, a style) has it built; nil for any other.
    @MainActor func _within(_ ctx: BuildContext) -> BuildContext?
}

enum _AroundRule {
    /// Each view's.
    case each
    /// Each view's, and what a `.once` shows takes it too: a style or an
    /// environment, in effect while a view in it is built.
    case style
    /// Its work is its own, once, whatever it is around.
    case once
    /// Around one view whatever its content is.
    case one
}

extension _AroundViews {
    var _rule: _AroundRule { .each }
    var _isLife: Bool { false }
    @MainActor func _within(_ ctx: BuildContext) -> BuildContext? { nil }
    @MainActor func _alone(shown: Bool) -> (any View)? { shown ? _around(EmptyView(), all: "") : nil }
}

/// Whether a view is all its container shows, which then is there without a
/// view in it too, and how the container has several.
enum _WholeContent {
    case no
    /// One below the other (a scroll view, a sheet, a cover, a popover).
    case below
    /// Over each other (an overlay, a background).
    case over
}

/// A modifier around several views, and the place of them all.
struct _Around {
    let modifier: any _AroundViews
    let all: String
}

extension [_Around] {
    /// `view` in these modifiers, the first innermost.
    @MainActor
    func apply(to view: any View) -> any View {
        reduce(view) { $1.modifier._around($0, all: $1.all) }
    }

    /// Those a section's header and footer take: a row's menu and its swipe
    /// actions are its rows' alone.
    var ofHeaders: [_Around] {
        filter { !["ctxmenu", "swipe"].contains(($0.modifier as? _ModifiedView)?.descend) }
    }

    /// Those what a sheet shows takes.
    var styles: [_Around] { filter { $0.modifier._rule == .style } }
}

/// The views a modifier's content stands for.
struct _SeveralViews {
    /// Each with its place under the content's.
    var views: [(place: String, view: any View)] = []
    /// The modifiers in it that work once, around nothing.
    var once: [(place: String, view: any View)] = []
    /// Around all a scroll view shows: what appears with that and not with
    /// the views, the innermost first.
    var life: [any _AroundViews] = []
    /// How many modifiers are around them (each has its own place).
    var depth = 0

    /// Those of a view at `place`, too.
    mutating func add(_ other: _SeveralViews, under place: String) {
        views += other.views.map { (place + "/" + $0.place, $0.view) }
        once += other.once.map { (place + "/" + $0.place, $0.view) }
        life += other.life
    }

    /// Each in `modifier`, itself at `path`. `whole`: around all a scroll
    /// view shows.
    @MainActor
    func around(_ modifier: any _AroundViews, at path: String, whole: Bool = false) -> _SeveralViews {
        var out = self
        out.depth += 1
        let place = "around\(depth)"
        if whole, modifier._isLife {
            out.life.append(modifier)
            return out
        }
        switch modifier._rule {
        case .once:
            if let alone = modifier._alone(shown: whole || !views.isEmpty) { out.once.append((place, alone)) }
            return out
        case .style:
            out.once = once.map { ($0.place, modifier._around($0.view, all: path)) }
        case .each, .one:
            break
        }
        out.views = views.map { ($0.place, modifier._around($0.view, all: path + "/" + place)) }
        return out
    }
}

/// Whether `view` may be several views in a container: false, most often, for
/// a modifier over one, found without making anything of it (`_severalViews`
/// makes the place and the environment of each view in it).
@MainActor
func _mayStandForSeveral(_ view: any View) -> Bool {
    var view = view
    while true {
        if type(of: view) == _ModifiedView.self, let modified = view as? _ModifiedView {
            view = modified.child
            continue
        }
        let kind = _viewKind(view)
        if kind.contains(.multi) { return true }
        guard kind.contains(.around), let modifier = view as? _AroundViews else {
            return kind.isComposite && _standsForSeveral(type(of: view))
        }
        if modifier._rule == .one { return false }
        view = modifier._oneView
    }
}

/// The views `view` stands for in a container when it is a TupleView, a Group,
/// an `if` or a ForEach, or modifiers over one, or an app's own view whose
/// body is several; nil for a single view. `ctx`: its place, and what it is in.
/// `whole`: it is all a scroll view shows (a view in it isn't).
@MainActor
func _severalViews(_ view: any View, _ ctx: BuildContext, whole: Bool = false) -> _SeveralViews? {
    // What the view is, known once per type: a cast the type answers no to
    // is a scan of every conformance the first time (a modifier's content
    // is most often an app's own view).
    let kind = _viewKind(view)
    if kind.contains(.multi), let multi = view as? _MultiView {
        var out = _SeveralViews()
        for entry in multi.childViews() {
            if let nested = _severalViews(entry.view, ctx.descend(entry.suffix)) {
                out.add(nested, under: entry.suffix)
            } else {
                out.views.append((entry.suffix, entry.view))
            }
        }
        return out
    }
    if kind.contains(.around), let modifier = view as? _AroundViews, modifier._rule != .one {
        // (An app's view in it reads the environment it sets.)
        var inner = ctx
        if let env = modifier._within(ctx)?.env { inner.env = env }
        return _severalViews(modifier._oneView, inner, whole: whole)?.around(modifier, at: ctx.path, whole: whole)
    }
    // Its body is made here, each time, where its type says that it is
    // several views. One that may be one view (an `if`) is built as one, and
    // kept: a view that reads its state is then built again alone.
    if kind.isComposite, _standsForSeveral(type(of: view)) {
        // The body reads state but has no node of its own to build again:
        // what it reads counts for the view around it. With none, a write
        // builds the whole frame.
        let build = beginCompositeBuild(ctx: ctx)
        let body = _trackingObservation(at: ctx.path) { _connectedBody(of: view, ctx: ctx) }
        abandonCompositeBuild(build)
        let place = typeName(view)
        guard let nested = _severalViews(body, ctx.descend(place), whole: whole) else { return nil }
        var out = _SeveralViews()
        out.add(nested, under: place)
        return out
    }
    return nil
}

/// Whether a view of the type is always several. For a view of the app's own,
/// that is whether its body is.
///
/// A body can lead back to a view already asked about: an outline that shows
/// itself, or two views that show each other. That adds nothing of its own,
/// so such a view is several views if everything else it can be is. One that
/// is not settles it for every view on the way there. A yes is certain only
/// when the view asked first has its answer, and then for all that were seen.
@MainActor
func _standsForSeveral(_ type: any View.Type) -> Bool {
    let id = ObjectIdentifier(type)
    if let known = _alwaysSeveral[id] { return known }
    func body<V: View>(of type: V.Type) -> Bool { V.Body.self != Never.self && _standsForSeveral(V.Body.self) }
    let first = _askedIfSeveral.isEmpty
    guard _askedIfSeveral.insert(id).inserted else { return true }
    let answer = (type as? any (_MultiView & View).Type)?._isSeveral ?? body(of: type)
    if !answer { _alwaysSeveral[id] = false }
    if first {
        if answer { for seen in _askedIfSeveral { _alwaysSeveral[seen] = true } }
        _askedIfSeveral = []
    }
    return answer
}

@MainActor private var _alwaysSeveral: [ObjectIdentifier: Bool] = [:]
/// The types seen while one question is answered.
@MainActor private var _askedIfSeveral: Set<ObjectIdentifier> = []

/// What a scroll view shows, built: for what is around all of it.
struct _BuiltContent {
    let node: RenderNode
    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _BuiltContent: _InternalPrimitiveView {
    @MainActor func makeNode(_ ctx: inout BuildContext) -> RenderNode { node }
}

extension _BuiltContent: View, _ReusableBuild {}

// MARK: - Appearing together

extension Runtime {
    /// A view of those at `all` came on screen, at `path`.
    func partAppeared(_ path: String, of all: String, _ first: (() -> Void)?) {
        let isFirst = appearedParts[all] == nil
        appearedParts[all, default: []].insert(path)
        if isFirst { first?() }
    }

    /// And went.
    func partDisappeared(_ path: String, of all: String, _ last: (() -> Void)?) {
        appearedParts[all]?.remove(path)
        guard appearedParts[all]?.isEmpty == true else { return }
        appearedParts[all] = nil
        last?()
    }
}

// MARK: - The modifiers

extension _ModifiedView: _AroundViews {
    var _oneView: any View { child }
    /// What listens for the app (a URL, a shake) listens once, and while there
    /// is no view yet too: an app may show nothing until its URL has come.
    private var listens: Bool { descend == "openurl" || descend == "shake" }
    var _rule: _AroundRule { listens ? .once : .each }
    var _isLife: Bool { descend == "appear" || descend == "disappear" }
    func _alone(shown: Bool) -> (any View)? { shown || listens ? _around(EmptyView(), all: "") : nil }
    func _around(_ view: any View, all: String) -> any View {
        var one = _ModifiedView(child: view, descend: descend, pure: pure, configure: configure)
        one.all = self.all ?? all
        return one
    }
}

extension _EnvironmentModifier: _AroundViews {
    var _oneView: any View { child }
    var _rule: _AroundRule { .style }
    func _within(_ ctx: BuildContext) -> BuildContext? {
        var sub = ctx.descend(descend)
        transform(&sub.env)
        return sub
    }
    func _around(_ view: any View, all: String) -> any View {
        _EnvironmentModifier(child: view, descend: descend, preferred: preferred, transform: transform)
    }
}

extension _ListRowTrait: _AroundViews {
    var _oneView: any View { child }
    func _around(_ view: any View, all: String) -> any View {
        _ListRowTrait(child: view, descend: descend, trait: trait, transform: transform)
    }
}

extension _TaskModifier: _AroundViews {
    var _isLife: Bool { true }
    func _around(_ view: any View, all: String) -> any View {
        _TaskModifier<AnyView>(child: AnyView(view), id: id, priority: priority, action: action, all: self.all ?? all)
    }
}

extension _AnimationValueModifier: _AroundViews {
    var _rule: _AroundRule { .style }
    func _around(_ view: any View, all: String) -> any View {
        _AnimationValueModifier(child: view, animation: animation, value: value)
    }
}

extension _AnimatableEnvModifier: _AroundViews {
    var _rule: _AroundRule { .style }
    func _around(_ view: any View, all: String) -> any View {
        _AnimatableEnvModifier(child: view, descend: descend, apply: apply)
    }
}

extension _AnimatableBoxModifier: _AroundViews {
    func _around(_ view: any View, all: String) -> any View {
        _AnimatableBoxModifier(child: view, descend: descend, configure: configure)
    }
}

extension _GestureModifier: _AroundViews {
    func _around(_ view: any View, all: String) -> any View {
        _GestureModifier<AnyView, G>(child: AnyView(view), gesture: gesture, enabled: enabled)
    }
}

extension _AlignmentGuide: _AroundViews {
    func _around(_ view: any View, all: String) -> any View {
        _AlignmentGuide<AnyView>(content: AnyView(view), horizontal: horizontal, vertical: vertical, compute: compute)
    }
}

extension _StackScopedView: _AroundViews {
    var _rule: _AroundRule { .style }
    func _around(_ view: any View, all: String) -> any View {
        _StackScopedView<AnyView, Value>(content: AnyView(view), keyPath: keyPath, value: value)
    }
}

extension _PickerStyleView: _AroundViews {
    var _oneView: any View { content }
    var _rule: _AroundRule { .style }
    func _around(_ view: any View, all: String) -> any View { _PickerStyleView<AnyView>(content: AnyView(view), style: style) }
}

extension _ControlGroupStyleView: _AroundViews {
    var _oneView: any View { content }
    var _rule: _AroundRule { .style }
    func _around(_ view: any View, all: String) -> any View {
        _ControlGroupStyleView<AnyView>(content: AnyView(view), option: option)
    }
}

extension AnyView: _AroundViews {
    var _rule: _AroundRule { .style }
    func _within(_ ctx: BuildContext) -> BuildContext? { ctx.descend("any") }
    func _around(_ view: any View, all: String) -> any View { view }
}

/// What an app's own modifier modifies.
/// (Its content is at the place its body has it.)
extension _ViewModifier_Content: _AroundViews {
    var _oneView: any View { view }
    var _rule: _AroundRule { .style }
    func _within(_ ctx: BuildContext) -> BuildContext? { ctx.descend(typeName(self)) }
    func _around(_ view: any View, all: String) -> any View { view }
}

extension _TaggedView: _AroundViews {
    func _around(_ view: any View, all: String) -> any View { _TaggedView<V, AnyView>(value: value, inner: AnyView(view)) }
}

// Once.

extension _OnChangeView: _AroundViews {
    var _rule: _AroundRule { .once }
    func _around(_ view: any View, all: String) -> any View {
        _OnChangeView<AnyView, V>(child: AnyView(view), value: value, initial: initial, action: action)
    }
    func _alone(shown: Bool) -> (any View)? {
        _OnChangeView<EmptyView, V>(child: EmptyView(), value: value, initial: initial, action: action, shown: shown)
    }
}

#if canImport(Combine)
/// (It listens while there is no view too, as `.onOpenURL` does.)
extension _OnReceiveView: _AroundViews {
    var _oneView: any View { child }
    var _rule: _AroundRule { .once }
    func _around(_ view: any View, all: String) -> any View {
        _OnReceiveView<AnyView, P>(child: AnyView(view), publisher: publisher, action: action)
    }
    func _alone(shown: Bool) -> (any View)? { _around(EmptyView(), all: "") }
}
#endif

extension _PresentationModifier: _AroundViews {
    /// (A popover hangs from the view it is around.)
    var _rule: _AroundRule {
        if case .popover = style { return .one }
        return .once
    }
    func _around(_ view: any View, all: String) -> any View {
        _PresentationModifier(
            child: view, isPresented: isPresented, style: style, makeContent: makeContent, onDismiss: onDismiss,
            popoverAttachment: popoverAttachment, popoverArrowEdge: popoverArrowEdge, waits: waits)
    }
}

extension _PickerRequest: _AroundViews {
    var _oneView: any View { child }
    var _rule: _AroundRule { .once }
    func _around(_ view: any View, all: String) -> any View {
        _PickerRequest<AnyView>(child: AnyView(view), isPresented: isPresented, kind: kind, params: params, onResult: onResult)
    }
}

extension _NavigationTitleView: _AroundViews {
    var _oneView: any View { child }
    var _rule: _AroundRule { .once }
    func _around(_ view: any View, all: String) -> any View { _NavigationTitleView(child: view, title: title) }
}

extension _NavigationSubtitleView: _AroundViews {
    var _oneView: any View { child }
    var _rule: _AroundRule { .once }
    func _around(_ view: any View, all: String) -> any View { _NavigationSubtitleView(child: view, subtitle: subtitle) }
}

extension _NavigationDestinationView: _AroundViews {
    var _oneView: any View { child }
    var _rule: _AroundRule { .once }
    func _around(_ view: any View, all: String) -> any View { _NavigationDestinationView(child: view, type: type, make: make) }
}

extension _PresentedDestinationView: _AroundViews {
    var _oneView: any View { child }
    var _rule: _AroundRule { .once }
    func _around(_ view: any View, all: String) -> any View {
        _PresentedDestinationView(child: view, item: item, dismiss: dismiss, make: make)
    }
}

extension _ToolbarView: _AroundViews {
    var _oneView: any View { child }
    func _around(_ view: any View, all: String) -> any View { _ToolbarView(child: view, content: content, itemsPlaceThemselves: itemsPlaceThemselves) }
}

extension _BackButtonHiddenView: _AroundViews {
    var _oneView: any View { child }
    var _rule: _AroundRule { .once }
    func _around(_ view: any View, all: String) -> any View { _BackButtonHiddenView(child: view, hidden: hidden) }
}

extension _ToolbarBackgroundView: _AroundViews {
    var _oneView: any View { child }
    var _rule: _AroundRule { .once }
    func _around(_ view: any View, all: String) -> any View { _ToolbarBackgroundView(child: view, visibility: visibility, bars: bars) }
}

extension _ToolbarVisibilityView: _AroundViews {
    var _oneView: any View { child }
    var _rule: _AroundRule { .once }
    func _around(_ view: any View, all: String) -> any View { _ToolbarVisibilityView(child: view, visibility: visibility, bars: bars) }
}

extension _ToolbarTitleDisplayModeView: _AroundViews {
    var _oneView: any View { child }
    var _rule: _AroundRule { .once }
    func _around(_ view: any View, all: String) -> any View { _ToolbarTitleDisplayModeView(child: view, mode: mode) }
}
