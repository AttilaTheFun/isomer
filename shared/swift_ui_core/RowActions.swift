// Row actions: `.contextMenu` (a long press or secondary click opens a menu
// of the given buttons) and `.swipeActions` (buttons revealed by a
// horizontal swipe on a list row). Both ride the wrapped node as items the
// host draws in its own idiom; the actions stay in the guest.

public enum HorizontalEdge: Sendable, Equatable {
    case leading
    case trailing
}

/// One action of a row or a menu: a button's title, the line under it (its
/// label's second `Text`), its symbol (a `Label`'s),
/// its role, its `.tint` (a swipe button's colour), whether it is disabled,
/// and what it does.
struct RowActionItem {
    var title: String
    var subtitle: String? = nil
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
            var menu = MenuContents()
            collectRowActions(items, ctx: &ctx, into: &menu)
            let box = RenderNode(kind: .box)
            box.children = [inner]
            box.contextMenuItems = menu.items
            box.contextMenuLayout = menu.layout
            return box
        }
    }

    /// Buttons revealed by swiping a list row from `edge`; a full swipe
    /// performs the first one when `allowsFullSwipe`.
    nonisolated public func swipeActions<Content: View>(edge: HorizontalEdge = .trailing, allowsFullSwipe: Bool = true,
                                            @ViewBuilder content: () -> Content) -> some View {
        let actions = content()
        return _ModifiedView(child: self, descend: "swipe", pure: true) { inner, ctx in
            // (Its buttons alone: a row has no lines, headings or submenus.)
            var menu = MenuContents(buttonsOnly: true)
            collectRowActions(actions, ctx: &ctx, into: &menu)
            let box = RenderNode(kind: .box)
            box.children = [inner]
            box.swipeItems.append(contentsOf: menu.items.map { item in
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

/// What a menu holds: its buttons in one list, whatever they are in (what a
/// host that knows no more shows, and what an event names by index), and how
/// they are laid out: the lines and headings of its sections, its submenus,
/// and what is on (a toggle, a picker's choice).
struct MenuContents {
    /// A submenu in a menu has its own rows. The same declaration in a
    /// ControlGroup also makes a segment with its own tint and enabled state.
    struct Submenu: Equatable {
        var title: String
        var symbol: String?
        var tint: Color?
        var disabled = false
    }

    enum Part: Equatable {
        /// A button, by its index in `items`; on or off, or nil for one that
        /// is neither.
        case item(Int, on: Bool?, switchStyle: Bool = false)
        case line
        case heading(String)
        /// The next `count` buttons and submenus are a `ControlGroup`'s.
        case together(Int, Together)
        /// A submenu, up to its `close`.
        case open(Submenu)
        case close
    }

    /// How a `ControlGroup`'s buttons stand side by side.
    enum Together: String {
        /// The first three, each its symbol over its title; the others are
        /// rows like any.
        case titled = "0"
        /// All of them, symbols alone, of equal width.
        case compact = "1"
        /// As `compact`, with as much room at the ends as between them.
        case palette = "2"

        /// How many stand on a line. (SwiftUI's palette scrolls when it has
        /// more; the ones Isomer draws go on in another line.)
        static let line = 6
    }

    var items: [RowActionItem] = []
    private var parts: [Part] = []
    /// Words that are no button's are left out, which a menu shows dimmed.
    let buttonsOnly: Bool

    init(buttonsOnly: Bool = false) { self.buttonsOnly = buttonsOnly }

    mutating func add(_ item: RowActionItem, on: Bool? = nil, switchStyle: Bool = false) {
        parts.append(.item(items.count, on: on, switchStyle: switchStyle))
        items.append(item)
    }

    mutating func addLine() { parts.append(.line) }

    /// What `fill` adds, between two lines and under a heading if it has one.
    mutating func addGroup(heading: String? = nil, _ fill: (inout MenuContents) -> Void) {
        parts.append(.line)
        if let heading, !heading.isEmpty { parts.append(.heading(heading)) }
        fill(&self)
        parts.append(.line)
    }

    /// A `ControlGroup`'s controls, between two lines (a palette stands with
    /// what is around it) and under its label. Buttons and menus go side by
    /// side; a group with anything more in it (a picker) is rows.
    mutating func addControlGroup(_ style: ControlGroupStyleOption, heading: String?, _ fill: (inout MenuContents) -> Void) {
        let heading = heading ?? ""
        let palette = style.name == "palette"
        if !palette || !heading.isEmpty { parts.append(.line) }
        if !heading.isEmpty { parts.append(.heading(heading)) }
        let start = parts.count
        fill(&self)
        let top = Self.parts(of: Array(parts[start...])).map(\.part)
        if !top.isEmpty, top.allSatisfy({ switch $0 { case .item, .open: true; default: false } }) {
            parts.insert(.together(top.count, palette ? .palette : style.name == "compactMenu" ? .compact : .titled), at: start)
        }
        if !palette { parts.append(.line) }
    }

    mutating func addSubmenu(_ words: MenuWords, tint: Color?, disabled: Bool, _ fill: (inout MenuContents) -> Void) {
        parts.append(.open(Submenu(title: words.title, symbol: words.symbol, tint: tint, disabled: disabled)))
        fill(&self)
        parts.append(.close)
    }

    /// The layout as a host draws it, or nil for buttons in a plain list. A
    /// line stands only between two rows of one menu, and one at a time; the
    /// heading of a section without rows goes with the section.
    var layout: [Part]? {
        let plain = parts.allSatisfy { if case .item(_, on: nil, _) = $0 { true } else { false } }
        guard !plain else { return nil }
        var out: [Part] = []
        // Of each menu being read, the outermost first: whether it has a row
        // yet, and what waits for the next one.
        var menus: [(hasRow: Bool, line: Bool, heading: String?)] = [(false, false, nil)]
        for part in parts {
            let last = menus.count - 1
            switch part {
            case .line:
                menus[last].line = true
                menus[last].heading = nil
            case .heading(let title):
                menus[last].heading = title
            case .close:
                if last > 0 { menus.removeLast() }
                out.append(.close)
            case .item, .open, .together:
                if menus[last].line, menus[last].hasRow { out.append(.line) }
                if let heading = menus[last].heading { out.append(.heading(heading)) }
                menus[last] = (true, false, nil)
                out.append(part)
                if case .open = part { menus.append((false, false, nil)) }
            }
        }
        return out
    }

    /// The parts of one menu of a layout, with their places in it: the
    /// outermost's, or those of the submenu that opens at `menu`. What is in
    /// a submenu of its own is left out.
    static func parts(of layout: [Part], in menu: Int? = nil) -> [(at: Int, part: Part)] {
        var out: [(at: Int, part: Part)] = [], depth = 0
        for at in (menu.map { $0 + 1 } ?? 0)..<layout.count {
            if case .close = layout[at] {
                if depth == 0 { break }
                depth -= 1
                continue
            }
            if depth == 0 { out.append((at, layout[at])) }
            if case .open = layout[at] { depth += 1 }
        }
        return out
    }

    /// The parts of the submenu that opens at `menu`.
    static func inside(_ layout: [Part], at menu: Int) -> [Part] {
        var depth = 0, at = menu + 1
        while at < layout.count {
            if case .open = layout[at] { depth += 1 }
            if case .close = layout[at] {
                if depth == 0 { break }
                depth -= 1
            }
            at += 1
        }
        return Array(layout[(menu + 1)..<max(menu + 1, at)])
    }

    /// The controls of a `ControlGroup` on a page.
    enum Segment {
        /// A button, by its index in `items`; on or off, or neither.
        case button(Int, on: Bool?)
        case menu(Submenu, [Part])

        var isButton: Bool { if case .button = self { true } else { false } }
        var isOn: Bool? { if case .button(_, let on) = self { on } else { nil } }
    }

    var segments: [Segment] {
        let layout = layout ?? parts
        return Self.parts(of: layout).compactMap { at, part in
            switch part {
            case .item(let index, let on, _): .button(index, on: on)
            case .open(let submenu): .menu(submenu, Self.inside(layout, at: at))
            case .line, .heading, .together, .close: nil
            }
        }
    }

    /// The layout on the wire (param "layout" of a menu, "ctxlayout" of a
    /// context menu): parts between unit separators, a part's fields between
    /// record separators.
    static func encoded(_ layout: [Part]) -> String {
        layout.map { part -> [String] in
            switch part {
            case .item(let index, let on, let switchStyle):
                // The first three fields keep their meaning for earlier hosts.
                ["i", String(index)] + (on.map { [$0 ? "1" : "0"] + (switchStyle ? ["switch"] : []) } ?? [])
            case .line: ["l"]
            case .heading(let title): ["h", title]
            case .together(let count, let how): ["t", String(count), how.rawValue]
            case .open(let submenu): ["m", submenu.title, submenu.symbol ?? ""]
            case .close: ["e"]
            }
        }.map { $0.joined(separator: "\u{1E}") }.joined(separator: "\u{1F}")
    }

    static func decoded(_ text: String) -> [Part] {
        text.split(separator: "\u{1F}").compactMap { part in
            let fields = part.split(separator: "\u{1E}", omittingEmptySubsequences: false).map(String.init)
            switch (fields[0], fields.count) {
            case ("i", 2...):
                return Int(fields[1]).map {
                    .item($0, on: fields.count > 2 ? fields[2] == "1" : nil, switchStyle: fields.count > 3 && fields[3] == "switch")
                }
            case ("l", _): return .line
            case ("h", 2...): return .heading(fields[1])
            case ("t", 2...): return Int(fields[1]).map { .together($0, fields.count > 2 ? Together(rawValue: fields[2]) ?? .titled : .titled) }
            case ("m", 3...): return .open(Submenu(title: fields[1], symbol: fields[2].isEmpty ? nil : fields[2]))
            case ("e", _): return .close
            default: return nil
            }
        }
    }
}

/// A menu inside a menu: its label and its content.
protocol _AnyMenu {
    var _menuLabel: any View { get }
    var _menuContent: any View { get }
}

/// A `Label`, whatever its title and icon are.
protocol _AnyLabel {}

/// A toggle inside a menu: a button with a checkmark while it is on.
protocol _AnyToggle {
    var _toggleLabel: any View { get }
    var _toggleIsOn: Binding<Bool> { get }
}

/// A picker inside a menu: its choices, the chosen one with a checkmark.
@MainActor protocol _AnyPicker {
    var _pickerLabel: any View { get }
    func _pickerChoices(_ ctx: inout BuildContext) -> [(title: String, symbol: String?, chosen: Bool, choose: () -> Void)]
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

/// A menu collects its items without building the views around them. Keep
/// the innermost toggle style in effect for the same subtree as a build.
private protocol _MenuToggleStyle: _AroundOneView {
    var _menuToggleStyle: ToggleStyleOption { get }
}

extension _StackScopedView: _MenuToggleStyle where Value == ToggleStyleOption {
    fileprivate var _menuToggleStyle: ToggleStyleOption { value }
}
extension _EquatableContent: _AroundOneView { var _oneView: any View { content } }
extension _TaggedView: _AroundOneView { var _oneView: any View { inner } }
/// The buttons of a menu, a context menu or a row's swipe actions, in order,
/// through whatever is around them: modifiers (Isomer's and the app's own),
/// `AnyView`, an environment (`.tint(.orange)`), and views of the app's own,
/// whose properties are connected first as a build connects them. A menu's
/// sections, dividers, submenus, toggles and pickers too (`MenuContents`).
@MainActor
func collectRowActions(_ view: any View, ctx: inout BuildContext, into menu: inout MenuContents) {
    // (An app's own view is none of ours: FieldRecords.swift.)
    if _mayConformInternally(type(of: view)) {
        let enabled = ctx.env.isEnabled
        if let button = view as? _AnyButton {
            let words = menuWords(button._labelView, ctx: &ctx)
            // A disabled button does nothing, as a drawn one.
            menu.add(RowActionItem(title: words.title, subtitle: words.subtitle, symbol: words.symbol, role: button._role, tint: ctx.env.tint,
                                   disabled: !enabled, action: enabled ? button._action : {}))
            return
        }
        if let toggle = view as? _AnyToggle {
            let words = menuWords(toggle._toggleLabel, ctx: &ctx)
            let isOn = toggle._toggleIsOn
            menu.add(RowActionItem(title: words.title, subtitle: words.subtitle, symbol: words.symbol, role: nil, tint: ctx.env.tint,
                                   disabled: !enabled, action: enabled ? { isOn.wrappedValue.toggle() } : {}),
                     on: isOn.wrappedValue, switchStyle: Runtime.shared.toggleStyleStack.last == .switch)
            return
        }
        if let style = view as? _MenuToggleStyle {
            Runtime.shared.toggleStyleStack.append(style._menuToggleStyle)
            defer { Runtime.shared.toggleStyleStack.removeLast() }
            collectRowActions(style._oneView, ctx: &ctx, into: &menu)
            return
        }
        if let picker = view as? _AnyPicker {
            let choices = picker._pickerChoices(&ctx), tint = ctx.env.tint
            let addChoices = { (menu: inout MenuContents) in
                for choice in choices {
                    menu.add(RowActionItem(title: choice.title, symbol: choice.symbol, role: nil, tint: tint, disabled: !enabled,
                                           action: enabled ? choice.choose : {}), on: choice.chosen)
                }
            }
            // Its choices stand in the menu, without its title, or (style
            // `.menu`) in one of their own.
            if Runtime.shared.pickerStyleStack.last == "menu" {
                menu.addSubmenu(menuWords(picker._pickerLabel, ctx: &ctx), tint: tint, disabled: !enabled, addChoices)
            } else {
                menu.addGroup(addChoices)
            }
            return
        }
        if let styled = view as? _AnyPickerStyleView {
            Runtime.shared.pickerStyleStack.append(styled._pickerStyle)
            defer { Runtime.shared.pickerStyleStack.removeLast() }
            collectRowActions(styled._styledContent, ctx: &ctx, into: &menu)
            return
        }
        if let inner = view as? _AnyMenu {
            let words = menuWords(inner._menuLabel, ctx: &ctx)
            var sub = ctx.descend("submenu")
            // (Disabled, its items are: SwiftUI's opens too.)
            menu.addSubmenu(words, tint: ctx.env.tint, disabled: !enabled) { menu in
                collectRowActions(inner._menuContent, ctx: &sub, into: &menu)
            }
            return
        }
        if let section = view as? _SectionView {
            let heading = section._sectionHeader.map { menuWords($0, ctx: &ctx).title }
            var sub = ctx
            menu.addGroup(heading: heading) { menu in
                collectRowActions(section._sectionContent, ctx: &sub, into: &menu)
            }
            return
        }
        if let styled = view as? _AnyControlGroupStyleView {
            Runtime.shared.controlGroupStyleStack.append(styled._controlGroupStyleOption)
            defer { Runtime.shared.controlGroupStyleStack.removeLast() }
            collectRowActions(styled._styledContent, ctx: &ctx, into: &menu)
            return
        }
        if let group = view as? _AnyControlGroup {
            let style = Runtime.shared.controlGroupStyleStack.last ?? ControlGroupStyleOption()
            var sub = ctx.descend("controlgroup")
            if let custom = style.custom {
                let enclosing = Runtime.shared.controlGroupStyleStack
                Runtime.shared.controlGroupStyleStack.removeLast()
                defer { Runtime.shared.controlGroupStyleStack = enclosing }
                collectRowActions(group._styled(by: custom), ctx: &sub, into: &menu)
                return
            }
            let (controls, label) = group._controls()
            let heading = label.map { menuWords($0, ctx: &ctx).title }
            // (A row's swipe buttons have no layout.)
            if menu.buttonsOnly {
                collectRowActions(controls, ctx: &sub, into: &menu)
            } else {
                menu.addControlGroup(style, heading: heading) { menu in collectRowActions(controls, ctx: &sub, into: &menu) }
            }
            return
        }
        // Words alone are a row that does nothing.
        if view is Text || view is any _AnyLabel {
            guard !menu.buttonsOnly else { return }
            let words = menuWords(view, ctx: &ctx)
            menu.add(RowActionItem(title: words.title, symbol: words.symbol, role: nil, disabled: true, action: {}))
            return
        }
        if view is Divider {
            menu.addLine()
            return
        }
        if let environment = view as? _EnvironmentModifier {
            var sub = ctx
            environment.transform(&sub.env)
            collectRowActions(environment.child, ctx: &sub, into: &menu)
            return
        }
        if let multi = view as? _MultiView {
            for entry in multi.childViews() {
                var sub = ctx.descend(entry.suffix)
                collectRowActions(entry.view, ctx: &sub, into: &menu)
            }
            return
        }
        if let modified = view as? _ModifiedView {
            // A hidden button is left out, as SwiftUI's menus leave it out
            // (one that is only transparent stays).
            if modified.descend == _hiddenViewName { return }
            collectRowActions(modified.child, ctx: &ctx, into: &menu)
            return
        }
        if let around = view as? _AroundOneView {
            collectRowActions(around._oneView, ctx: &ctx, into: &menu)
            return
        }
    }
    if _viewKind(view).isComposite {
        let body = _connectedBody(of: view, ctx: ctx)
        var sub = ctx.descend(typeName(view))
        collectRowActions(body, ctx: &sub, into: &menu)
    }
}

/// What a menu shows of a label: its first `Text`, its second under it, and
/// its symbol.
struct MenuWords {
    var title = ""
    var subtitle: String?
    var symbol: String?
}

@MainActor
func menuWords(_ label: any View, ctx: inout BuildContext) -> MenuWords {
    var sub = ctx.descend("lbl")
    let node = buildNode(view: label, ctx: &sub)
    var texts: [String] = []
    collectTexts(in: node, into: &texts, atMost: 2)
    return MenuWords(title: texts.first ?? "", subtitle: texts.count > 1 ? texts[1] : nil, symbol: firstSymbolIn(node))
}

/// The texts in a node tree in order, without the glyphs of its symbols.
private func collectTexts(in node: RenderNode, into texts: inout [String], atMost count: Int) {
    guard texts.count < count else { return }
    if case .text(let string) = node.kind, node.symbolName == nil { texts.append(string) }
    for child in node.children { collectTexts(in: child, into: &texts, atMost: count) }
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
    if _viewKind(view).contains(.around), let modifier = view as? _AroundViews { return rowTag(of: modifier._oneView) }
    // A tag under an app's own modifier (`.tag(x).modifier(Row())`) or in
    // an AnyView is the row's too, as SwiftUI's traits rise.
    if let modified = view as? _AnyModifiedContent { return rowTag(of: modified._contentView) }
    // A row deletable or movable while editing is the row it wraps.
    if let editing = view as? _EditingRow { return rowTag(of: editing.content) }
    return nil
}
