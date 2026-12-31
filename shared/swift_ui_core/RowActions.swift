// Row actions: `.contextMenu` (a long press or secondary click opens a menu
// of the given buttons) and `.swipeActions` (buttons revealed by a
// horizontal swipe on a list row). Both ride the wrapped node as items the
// host draws in its own idiom; the actions stay in the guest.

public enum HorizontalEdge: Sendable, Equatable {
    case leading
    case trailing
}

/// One action of a row or a menu: a button's title, its symbol (a `Label`'s),
/// its role, its `.tint` (a swipe button's colour), whether it is disabled,
/// and what it does.
struct RowActionItem {
    var title: String
    var symbol: String?
    var role: ButtonRole?
    var tint: Color? = nil
    var disabled = false
    var action: () -> Void

    var destructive: Bool { role == .destructive }
}

extension View {
    /// A menu of actions on a long press (or a secondary click).
    nonisolated public func contextMenu<MenuItems: View>(@ViewBuilder menuItems: () -> MenuItems) -> some View {
        let items = menuItems()
        return _ModifiedView(child: self, descend: "ctxmenu", pure: true) { inner, ctx in
            var collected: [RowActionItem] = []
            collectRowActions(items, ctx: &ctx, into: &collected)
            let box = RenderNode(kind: .box)
            box.children = [inner]
            box.contextMenuItems = collected
            return box
        }
    }

    /// Buttons revealed by swiping a list row from `edge`; a full swipe
    /// performs the first one when `allowsFullSwipe`.
    nonisolated public func swipeActions<Content: View>(edge: HorizontalEdge = .trailing, allowsFullSwipe: Bool = true,
                                            @ViewBuilder content: () -> Content) -> some View {
        let actions = content()
        return _ModifiedView(child: self, descend: "swipe", pure: true) { inner, ctx in
            var collected: [RowActionItem] = []
            collectRowActions(actions, ctx: &ctx, into: &collected)
            let box = RenderNode(kind: .box)
            box.children = [inner]
            box.swipeItems.append(contentsOf: collected.map { item in
                (edge: edge, fullSwipe: allowsFullSwipe, item: item)
            })
            // Swipe actions on an already-wrapped row: keep one box (a new
            // one — the inner may be a reused subtree's, never changed in
            // place).
            if case .box = inner.kind, !inner.swipeItems.isEmpty, inner.children.count == 1 {
                let merged = RenderNode(kind: .box)
                merged.children = inner.children
                merged.swipeItems = inner.swipeItems + box.swipeItems
                return merged
            }
            return box
        }
    }
}

/// A view around one other that a menu's button is still found in: what it
/// adds is for a view that is drawn.
protocol _AroundOneView {
    var _oneView: any View { get }
}

extension AnyView: _AroundOneView { var _oneView: any View { wrapped } }
extension _AnimationValueModifier: _AroundOneView { var _oneView: any View { child } }
extension _AnimatableEnvModifier: _AroundOneView { var _oneView: any View { child } }
extension _AnimatableBoxModifier: _AroundOneView { var _oneView: any View { child } }
extension _OnChangeView: _AroundOneView { var _oneView: any View { child } }
extension _TaskModifier: _AroundOneView { var _oneView: any View { child } }
extension _GestureModifier: _AroundOneView { var _oneView: any View { child } }
extension _PresentationModifier: _AroundOneView { var _oneView: any View { child } }
extension _AlignmentGuide: _AroundOneView { var _oneView: any View { content } }
extension _StackScopedView: _AroundOneView { var _oneView: any View { content } }
extension _EquatableContent: _AroundOneView { var _oneView: any View { content } }
extension _TaggedView: _AroundOneView { var _oneView: any View { inner } }
/// (Its buttons; a menu shows neither its header nor the line around it yet.)
extension Section: _AroundOneView { var _oneView: any View { content } }

/// The buttons of a menu, a context menu or a row's swipe actions, in order,
/// through whatever is around them: modifiers (Isomer's and the app's own),
/// `AnyView`, an environment (`.tint(.orange)`), and views of the app's own,
/// whose properties are connected first as a build connects them.
@MainActor
func collectRowActions(_ view: any View, ctx: inout BuildContext, into items: inout [RowActionItem]) {
    // (An app's own view is none of ours: FieldRecords.swift.)
    if _mayConformInternally(type(of: view)) {
        if let button = view as? _AnyButton {
            var sub = ctx.descend("lbl")
            let node = buildNode(view: button._labelView, ctx: &sub)
            // A disabled button does nothing, as a drawn one.
            items.append(RowActionItem(title: firstTextIn(node) ?? "", symbol: firstSymbolIn(node), role: button._role,
                                       tint: ctx.env.tint, disabled: !ctx.env.isEnabled,
                                       action: ctx.env.isEnabled ? button._action : {}))
            return
        }
        if let environment = view as? _EnvironmentModifier {
            var sub = ctx
            environment.transform(&sub.env)
            collectRowActions(environment.child, ctx: &sub, into: &items)
            return
        }
        if let multi = view as? _MultiView {
            for entry in multi.childViews() {
                var sub = ctx.descend(entry.suffix)
                collectRowActions(entry.view, ctx: &sub, into: &items)
            }
            return
        }
        if let modified = view as? _ModifiedView {
            // A hidden button is left out, as SwiftUI's menus leave it out
            // (one that is only transparent stays).
            if modified.descend == _hiddenViewName { return }
            collectRowActions(modified.child, ctx: &ctx, into: &items)
            return
        }
        if let around = view as? _AroundOneView {
            collectRowActions(around._oneView, ctx: &ctx, into: &items)
            return
        }
    }
    if _viewKind(view).isComposite {
        let body = _connectedBody(of: view, ctx: ctx)
        var sub = ctx.descend(typeName(view))
        collectRowActions(body, ctx: &sub, into: &items)
    }
}

func firstSymbolIn(_ node: RenderNode) -> String? {
    if let symbol = node.symbolName { return symbol }
    for child in node.children {
        if let found = firstSymbolIn(child) { return found }
    }
    return nil
}

/// The `.tag(_:)` on a row, through the modifiers around it (a tagged row
/// with a context menu or swipe actions is still that row).
func rowTag(of view: any View) -> AnyHashable? {
    // (An app's own view is neither: FieldRecords.swift.)
    guard _mayConformInternally(type(of: view)) else { return nil }
    if let tagged = view as? _AnyTaggedView { return tagged.tagValue }
    if let modified = view as? _ModifiedView { return rowTag(of: modified.child) }
    // A tag under an app's own modifier (`.tag(x).modifier(Row())`) or in
    // an AnyView is the row's too, as SwiftUI's traits rise.
    if let modified = view as? _AnyModifiedContent { return rowTag(of: modified._contentView) }
    if let any = view as? AnyView { return rowTag(of: any.wrapped) }
    // A row deletable or movable while editing is the row it wraps.
    if let editing = view as? _EditingRow { return rowTag(of: editing.content) }
    return nil
}
