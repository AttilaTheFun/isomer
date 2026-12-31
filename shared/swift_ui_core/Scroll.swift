// Scrolling containers. Scroll offsets persist across renders keyed by the
// node's structural identity; the host clips via pushClip/popClip and routes
// wheel/drag input through the runtime.

public enum Axis: Int8, CaseIterable, Sendable {
    case horizontal, vertical

    public struct Set: OptionSet, Sendable {
        public let rawValue: Int8
        public init(rawValue: Int8) { self.rawValue = rawValue }

        public static let horizontal = Set(rawValue: 1 << 0)
        public static let vertical = Set(rawValue: 1 << 1)
    }
}

public struct ScrollView<Content: View> {
    let axes: Axis.Set
    let showsIndicators: Bool
    let content: Content

    public init(
        _ axes: Axis.Set = .vertical,
        showsIndicators: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.axes = axes
        self.showsIndicators = showsIndicators
        self.content = content()
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension ScrollView: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let axis: StackAxis = axes.contains(.horizontal) && !axes.contains(.vertical)
            ? .horizontal
            : .vertical
        let node = RenderNode(kind: .scroll(axis))
        node.dismissesKeyboard = ctx.env.scrollDismissesKeyboard
        node.scrollBounce = ctx.env.scrollBounceBehavior
        node.scrollDisabled = !ctx.env._isScrollEnabled
        node.scrollEdgeTop = ctx.env.scrollEdgeTop
        node.scrollEdgeBottom = ctx.env.scrollEdgeBottom
        node.identityPath = ctx.path
        node.showsIndicators = showsIndicators && !ctx.env.scrollIndicatorsHidden
        var sub = ctx.descend("scroll")
        node.children = [buildNode(view: content, ctx: &sub)]
        return node
    }
}

// MARK: - Lazy stacks (eager equivalents; laziness is an optimization the
// flat draw-list renderer does not need yet).

public struct LazyVStack<Content: View> {
    let alignment: HorizontalAlignment
    let spacing: CGFloat?
    let content: Content

    public init(
        alignment: HorizontalAlignment = .center,
        spacing: CGFloat? = nil,
        pinnedViews: PinnedScrollableViews = .init(),
        @ViewBuilder content: () -> Content
    ) {
        self.alignment = alignment
        self.spacing = spacing
        self.content = content()
    }

    public typealias Body = Never
}

extension LazyVStack: _PrimitiveView {
    /// Built as a primitive, statically, as Apple's says it is through its
    /// own `_makeView` (View.swift).
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        VStack(alignment: alignment, spacing: spacing, content: { content }).makeNode(&ctx)
    }
}

public struct LazyHStack<Content: View> {
    let alignment: VerticalAlignment
    let spacing: CGFloat?
    let content: Content

    public init(
        alignment: VerticalAlignment = .center,
        spacing: CGFloat? = nil,
        pinnedViews: PinnedScrollableViews = .init(),
        @ViewBuilder content: () -> Content
    ) {
        self.alignment = alignment
        self.spacing = spacing
        self.content = content()
    }

    public typealias Body = Never
}

extension LazyHStack: _PrimitiveView {
    /// Built as a primitive, statically, as Apple's says it is through its
    /// own `_makeView` (View.swift).
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        HStack(alignment: alignment, spacing: spacing, content: { content }).makeNode(&ctx)
    }
}

// MARK: - List

/// A plain-style list: a vertical scroll view of full-width rows with
/// standard insets and separators.
public struct List<Content: View> {
    let content: Content
    /// Selection plumbing (set by the `selection:` initializer). `onSelect`
    /// fires with a tapped row's `.tag(_:)` value; `isSelected` highlights the
    /// current one.
    var onSelect: ((AnyHashable) -> Void)?
    var isSelected: ((AnyHashable) -> Bool)?
    /// Whether a tag is of the selection's type: one of another chooses
    /// nothing.
    var acceptsTag: ((AnyHashable) -> Bool)?
    /// The current selection (for a split view column to notice selection
    /// changes; see Runtime.splitSelection).
    var currentSelection: (() -> AnyHashable?)?
    /// Sets the selection to none (a compact split returning to this list).
    var clearSelection: (() -> Void)?

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension List {
    /// Single-selection list. Rows carry their selection value via `.tag(_:)`.
    public init<SelectionValue: Hashable>(
        selection: Binding<SelectionValue?>?,
        @ViewBuilder content: () -> Content
    ) {
        self.content = content()
        guard let selection else { return }
        self.onSelect = { tag in
            guard let value = tag as? SelectionValue else { return }
            if value == selection.wrappedValue {
                // Tapping the already-selected row: a compact split view
                // still advances to that row's detail (as on a phone).
                Runtime.shared.splitReselectRequested = true
                // The split views read it as they build: built again now.
                for split in Runtime.shared.splitViewPaths { Runtime.shared.stateDidChange(key: split + "#reselect") }
                Runtime.shared.requestFrame()
            }
            selection.wrappedValue = value
        }
        self.isSelected = { tag in (tag as? SelectionValue) == selection.wrappedValue }
        self.acceptsTag = { $0.base is SelectionValue }
        self.currentSelection = { selection.wrappedValue.map { AnyHashable($0) } }
        self.clearSelection = { selection.wrappedValue = nil }
    }
}


extension List {
    public init<Data: RandomAccessCollection, RowContent: View>(
        _ data: Data,
        @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent
    ) where Data.Element: Identifiable, Content == ForEach<Data, Data.Element.ID, RowContent> {
        self.init { ForEach(data, content: rowContent) }
    }

    /// `List(items, selection: $selected) { row }`: rows select by their id
    /// (a ForEach's are its rows' tags: `collectRowSlots`).
    public init<Data: RandomAccessCollection, RowContent: View, SelectionValue: Hashable>(
        _ data: Data,
        selection: Binding<SelectionValue?>?,
        @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent
    ) where Data.Element: Identifiable, Content == ForEach<Data, Data.Element.ID, RowContent> {
        self.init(selection: selection) {
            ForEach(data, content: rowContent)
        }
    }

    public init<Data: RandomAccessCollection, ID: Hashable, RowContent: View>(
        _ data: Data,
        id: KeyPath<Data.Element, ID>,
        @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent
    ) where Content == ForEach<Data, ID, RowContent> {
        self.init { ForEach(data, id: id, content: rowContent) }
    }

    /// `List(tree, children: \.children) { row }`: an outline, its elements
    /// with children opening to show them (`OutlineGroup`).
    public init<Data: RandomAccessCollection, RowContent: View>(
        _ data: Data,
        children: KeyPath<Data.Element, Data?>,
        @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent
    ) where Data.Element: Identifiable, Content == OutlineGroup<Data, Data.Element.ID, RowContent> {
        self.init { OutlineGroup(data, children: children, content: rowContent) }
    }

    public init<Data: RandomAccessCollection, ID: Hashable, RowContent: View>(
        _ data: Data,
        id: KeyPath<Data.Element, ID>,
        children: KeyPath<Data.Element, Data?>,
        @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent
    ) where Content == OutlineGroup<Data, ID, RowContent> {
        self.init { OutlineGroup(data, id: id, children: children, content: rowContent) }
    }

    /// The same with a selection: a tap chooses a row by its id, and the
    /// chevron opens one with children.
    public init<Data: RandomAccessCollection, RowContent: View, SelectionValue: Hashable>(
        _ data: Data,
        children: KeyPath<Data.Element, Data?>,
        selection: Binding<SelectionValue?>?,
        @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent
    ) where Data.Element: Identifiable, Content == OutlineGroup<Data, Data.Element.ID, RowContent> {
        self.init(data, id: \.id, children: children, selection: selection, rowContent: rowContent)
    }

    public init<Data: RandomAccessCollection, ID: Hashable, RowContent: View, SelectionValue: Hashable>(
        _ data: Data,
        id: KeyPath<Data.Element, ID>,
        children: KeyPath<Data.Element, Data?>,
        selection: Binding<SelectionValue?>?,
        @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent
    ) where Content == OutlineGroup<Data, ID, RowContent> {
        self.init(selection: selection) {
            OutlineGroup(data, id: id, children: children, content: rowContent)
        }
    }

    /// `List(names, id: \.self, selection: $selected) { row }`: rows select
    /// by the id the key path gives.
    public init<Data: RandomAccessCollection, ID: Hashable, RowContent: View, SelectionValue: Hashable>(
        _ data: Data,
        id: KeyPath<Data.Element, ID>,
        selection: Binding<SelectionValue?>?,
        @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent
    ) where Content == ForEach<Data, ID, RowContent> {
        self.init(selection: selection) {
            ForEach(data, id: id, content: rowContent)
        }
    }

    /// `List($items) { $item in … }`: each row with a binding to its element.
    public init<C: MutableCollection & RandomAccessCollection, RowContent: View>(
        _ data: Binding<C>,
        @ViewBuilder rowContent: @escaping (Binding<C.Element>) -> RowContent
    ) where C.Element: Identifiable, Content == ForEach<C, C.Element.ID, RowContent> {
        self.init { ForEach(data, content: rowContent) }
    }
}

extension List: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        // A sidebar's selection, for its split view to follow (made again
        // when a view around the list is reused).
        if let currentSelection, Runtime.shared.splitColumnBuilding != nil {
            let clear = clearSelection ?? {}
            Runtime.shared.registerFrameEffect(chrome: true) {
                guard Runtime.shared.splitColumnBuilding != nil else { return }
                Runtime.shared.splitSelection = .init(current: currentSelection, clear: clear)
            }
        }
        let scroll = RenderNode(kind: .scroll(.vertical))
        scroll.identityPath = ctx.path
        scroll.dismissesKeyboard = ctx.env.scrollDismissesKeyboard
        scroll.scrollBounce = ctx.env.scrollBounceBehavior
        scroll.scrollDisabled = !ctx.env._isScrollEnabled
        scroll.scrollEdgeTop = ctx.env.scrollEdgeTop
        scroll.scrollEdgeBottom = ctx.env.scrollEdgeBottom
        scroll.showsIndicators = !ctx.env.scrollIndicatorsHidden
        scroll.contentBackgroundHidden = ctx.env.scrollContentBackgroundHidden
        scroll.expandsWidth = true
        scroll.isList = true
        scroll.listStyle = ctx.env.listStyle
        scroll.listRowSeparators = ctx.env.listRowSeparators
        if ctx.env.defaultMinListRowHeight != 44 { scroll.minListRowHeight = ctx.env.defaultMinListRowHeight }

        // Semantic hosts (native list components / cell-styled hosts) own
        // the row chrome: cells carry a `cell` marker instead of baked-in
        // padding/height/dividers, and each host applies its platform's row
        // metrics and separators. They also lay rows out lazily, so only
        // the rows near what they show are built (as SwiftUI's List builds
        // rows as they come on screen); the rest go as keyed placeholders.
        let semantic = Renderer.hostRendersNavigation
        // The implicit sidebar style belongs only to the regular split.
        // Explicit sidebar style applies at any width. Plain rows stay edge-to-edge.
        let sidebar = !semantic && (scroll.listStyle == "sidebar"
            || ((scroll.listStyle ?? "automatic") == "automatic"
                && Runtime.shared.splitColumnBuilding == "sidebar" && !Runtime.shared.compactWidth))
        var sub = ctx.descend("list")
        sub.env.formRow = true
        sub.env.outlineLevel = 0
        let around = (Runtime.shared.listBuilding, Runtime.shared.listAcceptsTag, Runtime.shared.rowTagAround)
        Runtime.shared.listBuilding = ctx.path
        Runtime.shared.listAcceptsTag = acceptsTag
        Runtime.shared.rowTagAround = nil
        defer { (Runtime.shared.listBuilding, Runtime.shared.listAcceptsTag, Runtime.shared.rowTagAround) = around }
        var slots: [_RowSlot] = []
        collectRowSlots(of: content, ctx: &sub, into: &slots)
        let window = semantic ? Runtime.shared.listBuildWindow(list: ctx.path, rowPaths: slots.map(\.ctx.path)) : nil
        if semantic { scroll.lazyRows = true }
        // Its rows off screen keep their state, as SwiftUI's List's do.
        if window != nil { Runtime.shared.keepStateOfRows(of: ctx.path) }
        var rows: [(node: RenderNode, tag: AnyHashable?, isHeader: Bool, path: String)] = []
        rows.reserveCapacity(slots.count)
        // Off screen: last frame's placeholder cell when it had one (nothing
        // to make), else a new placeholder.
        func placeholder(_ slot: _RowSlot) {
            if !slot.isHeader, let cached = Runtime.shared.listCells[slot.ctx.path], cached.placeholder,
               cached.hidesSeparator == !slot.ctx.env.listRowSeparators,
               cached.cell.outlineLevel == slot.ctx.env.outlineLevel, cached.cell.outlineExpanded == slot.outlineExpanded {
                rows.append((cached.cell, nil, false, slot.ctx.path))
            } else {
                rows.append((slot.placeholder(), nil, slot.isHeader, slot.ctx.path))
            }
        }
        // A host that takes spans: the rows off screen between those built
        // (and the section headers and footers, always cells of their own)
        // go as a few spans, not a placeholder each.
        let spans = window != nil && Renderer.hostRendersRowSpans && !Runtime.shared.listsWithRepeatedRows.contains(ctx.path)
        var run: [_RowSlot] = []
        func flushRun() {
            guard !run.isEmpty else { return }
            for chunk in _rowSpanChunks(run) {
                if chunk.count == 1 {
                    placeholder(run[chunk.lowerBound])
                } else {
                    let span = _rowSpanCell(run[chunk])
                    rows.append((span.cell, nil, false, span.key))
                }
            }
            run.removeAll(keepingCapacity: true)
        }
        for (index, slot) in slots.enumerated() {
            if let window, !window.contains(index) {
                if spans, slot.spannable {
                    run.append(slot)
                    continue
                }
                flushRun()
                placeholder(slot)
            } else {
                flushRun()
                let before = rows.count
                slot.build(into: &rows, sidebarSelection: sidebar ? isSelected : nil)
                // Where a row's `.id` is, for scroll requests to build it
                // again when it is off screen.
                for row in rows[before...] {
                    if let target = scrollTargetNear(row.node) {
                        Runtime.shared.listRowTargets[ctx.path, default: [:]][target] = row.path
                    }
                }
            }
        }
        flushRun()
        // Rows that all hide their separators (`.listRowSeparator(.hidden)`
        // on the rows, as SwiftUI allows) make a list without lines.
        let bodyRows = rows.filter { !$0.isHeader }
        if !bodyRows.isEmpty, bodyRows.allSatisfy({ $0.node.hidesRowSeparator }) { scroll.listRowSeparators = false }

        let column = RenderNode(kind: .stack(.vertical))
        column.stackAlignment = Alignment(horizontal: .leading, vertical: .center)
        column.stackSpacing = 0
        column.expandsWidth = true

        // An iOS List with no explicit sections is a single
        // inset group. Its margins scroll with the rows and count toward
        // the inner viewport's scroll range. Keep explicit styles and
        // hosts without a horizontal size class on their own layout.
        let grouped = !semantic && !sidebar && Runtime.shared.hostHorizontalSizeClass != nil
            && (scroll.listStyle ?? "automatic") == "automatic"
            && !rows.isEmpty && !rows.contains(where: { $0.isHeader })

        for (index, row) in rows.enumerated() {
            // A span of rows off screen: the cell as made (or kept) above.
            if row.node.rowSpan != nil {
                column.children.append(row.node)
                continue
            }
            if row.isHeader, row.path.hasSuffix("/" + _sectionFooterComponent) {
                // A section's footer: under its group, in line with its rows.
                let footer = RenderNode.box(child: row.node)
                footer.padding = EdgeInsets(top: 6, leading: 16, bottom: 4, trailing: 16)
                footer.expandsWidth = true
                footer.alignment = .leading
                footer.buildPath = row.path + "~footer"
                if semantic { footer.listCell = "footer" }
                column.children.append(footer)
                continue
            }
            if row.isHeader {
                let header = sectionHeaderCell(row.node)
                if sidebar {
                    if row.node.fontAuto { row.node.font = .body }
                    header.padding = EdgeInsets(top: index == 0 ? 20 : 34, leading: 32, bottom: 12, trailing: 32)
                }
                header.buildPath = row.path + "~header"
                header.isRowPlaceholder = row.node.isRowPlaceholder
                if semantic { header.listCell = "header" }
                column.children.append(header)
                continue
            }
            // The cell is the row's: it keys on the row's identity (its
            // place in the list's content, the same built or not). On a
            // semantic host an unchanged row keeps last frame's cell, which
            // renderers keep what they derived from (Reuse.swift).
            let link = row.node.isRowPlaceholder ? nil : rowLink(row.node)
            // What a tap chooses: the value of the link the row is, where it
            // is of the selection's type (it is chosen then, not opened),
            // else the row's tag. A tag of another type chooses nothing.
            // (Measured on iOS 27.2, as is a row whose tag is chosen and
            // whose link's value isn't: its tap does both.)
            let linkValue = link?.rowLinkValue.flatMap { acceptsTag?($0) == true ? $0 : nil }
            let tag = linkValue ?? row.tag.flatMap { acceptsTag?($0) == true ? $0 : nil }
            let selectable = tag != nil
            let selected = tag.map { isSelected?($0) == true } ?? false
            let choose: (() -> Void)? = tag.flatMap { tag in
                guard let onSelect else { return nil }
                guard linkValue == nil, let link else { return { onSelect(tag) } }
                return { onSelect(tag); link.rowLinkTap?.action() }
            }
            if semantic, let cached = Runtime.shared.listCells[row.path], cached.link === link,
               cached.placeholder == row.node.isRowPlaceholder,
               cached.placeholder ? cached.cell === row.node || row.node.children.isEmpty : cached.content === row.node,
               cached.selectable == selectable, cached.selected == selected,
               cached.hidesSeparator == row.node.hidesRowSeparator,
               cached.cell.outlineLevel == row.node.outlineLevel, cached.cell.outlineExpanded == row.node.outlineExpanded,
               cached.cell.listRowInsets == row.node.listRowInsets, cached.cell.listRowBackground == row.node.listRowBackground,
               cached.cell.listRowBackgroundNode == nil, row.node.listRowBackgroundNode == nil {
                if let choose { cached.select?.action = choose }
                Runtime.shared.listCellsTouched.insert(row.path)
                column.children.append(cached.cell)
                continue
            }
            let cell = row.node.isRowPlaceholder ? row.node : RenderNode.box(child: row.node)
            cell.buildPath = row.path + "~cell"
            if semantic {
                cell.isReusedSubtreeRoot = true
                Runtime.shared.listCells[row.path] = _ListCell(
                    content: row.node.isRowPlaceholder ? nil : row.node, placeholder: row.node.isRowPlaceholder,
                    selectable: selectable, selected: selected, hidesSeparator: row.node.hidesRowSeparator, cell: cell, link: link)
                Runtime.shared.listCellsTouched.insert(row.path)
            }
            // `.listRowInsets` / `.listRowBackground` on the row: semantic
            // hosts apply them to their cell; here they are the cell's.
            cell.listRowInsets = row.node.listRowInsets
            cell.listRowBackground = row.node.listRowBackground
            cell.outlineLevel = row.node.outlineLevel
            cell.outlineExpanded = row.node.outlineExpanded
            // A view behind the row (`.listRowBackground(view)`): the cell's
            // background layer, on every host, in place of its own fill
            // and selection.
            cell.listRowBackgroundNode = row.node.listRowBackgroundNode
            if let background = row.node.listRowBackgroundNode { cell.background = [background] }
            if semantic {
                cell.listCell = "row"
                // `.listRowSeparator(.hidden)` on the row: the host draws no
                // line under this cell.
                cell.hidesRowSeparator = row.node.hidesRowSeparator
            } else {
                let inset: CGFloat = sidebar ? 32 : grouped ? 20 : 16
                let standard = EdgeInsets(top: 11, leading: inset, bottom: 11, trailing: inset)
                cell.padding = row.node.listRowInsets?.resolvingListDefaults(standard) ?? standard
                cell.padding.leading += CGFloat(row.node.outlineLevel) * outlineIndent
                // An explicitly supplied 44 is indistinguishable from the
                // default, so both use the taller sidebar minimum.
                cell.minHeight = (sidebar || grouped) && ctx.env.defaultMinListRowHeight == 44 ? 52 : ctx.env.defaultMinListRowHeight
                if let background = row.node.listRowBackground, row.node.listRowBackgroundNode == nil { cell.background = [filledSelection(background)] }
            }
            cell.expandsWidth = true
            cell.alignment = .leading
            // A row that is a NavigationLink opens from anywhere in the row
            // (its insets too), as SwiftUI's does: its tap is the cell's.
            // A link kept from the last frame gave its action to that
            // frame's cell already, and still has it for this one.
            if let link, let tap = takeRowLinkTap(of: link, in: row.node) {
                cell.tapAction = { tap.action() }
                cell.pressFeedback = .ripple
            }
            // A disclosure group's own row opens and closes it from anywhere
            // in the row, unless a tap chooses the row (its chevron does then).
            if let toggle = row.node.outlineToggle, !selectable {
                cell.tapAction = toggle
                cell.pressFeedback = .ripple
            }
            // Selection: tap sets the binding; the current row is highlighted.
            if let choose {
                let tap = _RowTap(choose)
                cell.tapAction = { tap.action() }
                if semantic { Runtime.shared.listCells[row.path]?.select = tap }
                cell.pressFeedback = .ripple
                if selected {
                    cell.listSelected = true
                    // (A row with a view behind it draws its own selection.)
                    if sidebar, row.node.listRowBackgroundNode == nil {
                        // Inset only the paint. The whole row remains tappable.
                        let shape = RenderNode(kind: .shape(.capsule, fill: Color.accentColor, stroke: nil))
                        let inset = RenderNode.box(child: shape)
                        inset.padding = EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
                        cell.background = [inset]
                    } else if !semantic, row.node.listRowBackgroundNode == nil {
                        cell.background = [filledSelection(Color.accentColor.opacity(0.18))]
                    }
                }
            }
            if grouped, (index == 0 || index == rows.count - 1),
               let background = cell.background.first,
               case .shape(.rectangle, let color?, nil) = background.kind {
                // Round only the outside corners. Push the opposite two
                // past the row boundary and clip the fill to the row.
                let fill = RenderNode(kind: .shape(.roundedRectangle(24), fill: color, stroke: nil))
                let visible = RenderNode.box(child: fill)
                visible.padding = EdgeInsets(top: index == 0 ? 0 : -24, leading: 0,
                                             bottom: index == rows.count - 1 ? 0 : -24, trailing: 0)
                visible.mask = [filledSelection(.black)]
                cell.background = [visible]
            }
            column.children.append(cell)
            // A divider after a row, except before a section header or at the
            // end — only for hosts that draw their own chrome (semantic
            // hosts add native separators).
            let nextIsHeader = index + 1 < rows.count && rows[index + 1].isHeader
            if !semantic, !sidebar, ctx.env.listRowSeparators, !row.node.hidesRowSeparator, index < rows.count - 1, !nextIsHeader {
                let inset: RenderNode
                if grouped {
                    // A divider does not carry its color through the tree.
                    // Use a one-point fill to preserve the hairline's tint.
                    let tint = Color.dynamic(light: (0, 0, 0, 0.12), dark: (1, 1, 1, 0.18))
                    inset = RenderNode.box(child: filledSelection(tint))
                    inset.fixedHeight = 1
                } else {
                    let separator = RenderNode(kind: .divider)
                    separator.color = Color.separator
                    inset = RenderNode.box(child: separator)
                }
                let margin: CGFloat = grouped ? 20 : 16
                inset.padding = EdgeInsets(top: 0, leading: margin + CGFloat(row.node.outlineLevel) * outlineIndent, bottom: 0, trailing: margin)
                inset.expandsWidth = true
                inset.buildPath = row.path + "~separator"
                if grouped {
                    // Separators occupy the last point of a row.
                    cell.overlayAlignment = .bottom
                    cell.overlay = [inset]
                } else {
                    column.children.append(inset)
                }
            }
        }

        if grouped {
            let card = RenderNode.box(child: column)
            card.expandsWidth = true
            card.background = [filledSelection(ctx.env.inSheet ? .elevatedSecondaryBackground : .secondaryBackground)]
            card.cornerRadius = 24
            let margins = RenderNode.box(child: card)
            margins.expandsWidth = true
            let side: CGFloat = ctx.inRegularDetailColumn ? 8 : Runtime.shared.compactWidth ? 16 : 20
            margins.padding = EdgeInsets(top: 35, leading: side, bottom: 20, trailing: side)
            scroll.children = [margins]
        } else {
            scroll.children = [column]
        }
        // Its cells stay cached while a view around the list is reused.
        let touched = rows.map(\.path)
        let list = ctx.path
        let lazy = window != nil
        Runtime.shared.registerFrameEffect(local: true) {
            Runtime.shared.listCellsTouched.formUnion(touched)
            // A lazy list in the tree this frame: what it built still is.
            if lazy { Runtime.shared.lazyListsInTree.insert(list) }
        }
        if grouped, !scroll.contentBackgroundHidden {
            // Only boxes paint decorations. Keep the ground fixed behind
            // the moving card, and leave an empty list on the page ground.
            let ground = RenderNode.box(child: scroll)
            ground.background = [filledSelection(ctx.env.inSheet ? .elevatedGroupedBackground : .groupedBackground)]
            return ground
        }
        return scroll
    }
}

/// The path component a section's footer slot is built under.
let _sectionFooterComponent = "sectionfooter"

/// A non-selectable section-header cell (iOS plain-list style: inset, extra top
/// space).
private func sectionHeaderCell(_ headerNode: RenderNode) -> RenderNode {
    let cell = RenderNode.box(child: headerNode)
    cell.padding = EdgeInsets(top: 18, leading: 16, bottom: 6, trailing: 16)
    cell.expandsWidth = true
    cell.alignment = .leading
    return cell
}

/// One row of a List as found in its content, not yet built: where it is,
/// what builds it, and whether it is a section header.
struct _RowSlot {
    enum Kind {
        case header(any View)
        case emptyHeader
        /// A section's footer, after its rows (`Section { } footer: { }`).
        case footer(any View)
        case tagged(_AnyTaggedView)
        case row(any View, tag: AnyHashable?)
        case composite(any View)
        /// A ForEach row whose view is made only if the row is built: the
        /// ForEach's view for its index (no closure made a row: a list
        /// collects every row of its ForEach each build).
        case deferred((Int) -> any View, Int)
        /// A disclosure group's own row: what it says, whether it is open,
        /// what opens and closes it, and the tag it is chosen by.
        case disclosure(() -> any View, expanded: Bool, toggle: () -> Void, tag: AnyHashable?)
        /// A row of an outline without rows under it: its view made only if
        /// the row is built, and the tag it is chosen by.
        case leaf(() -> any View, tag: AnyHashable?)
    }
    let kind: Kind
    let ctx: BuildContext
    /// The id of the ForEach's element it is a row of, where the list can
    /// choose by it: its tag, if it has none of its own.
    var elementTag: AnyHashable? = nil
    /// On a disclosure group's own row: the modifiers around the group,
    /// innermost first, which the whole row takes, its chevron included.
    /// (Any other row's are around its view.)
    var around: [_ModifiedView] = []

    /// A section's header or footer: always built (not a row of the
    /// window), and where a group of rows ends.
    var isHeader: Bool {
        switch kind {
        case .header, .emptyHeader, .footer: return true
        default: return false
        }
    }

    /// Whether the row may go in a span while it is off screen: a row (not
    /// a section's header or footer) with no view behind it, whose place
    /// can be written in a span's list of places.
    var spannable: Bool {
        !isHeader && outlineExpanded == nil && ctx.env.listRowBackgroundView == nil && !ctx.path.utf8.contains(_rowSpanSeparator)
    }

    /// Whether the disclosure group this is the row of is open.
    var outlineExpanded: Bool? {
        if case .disclosure(_, let expanded, _, _) = kind { return expanded }
        return nil
    }

    /// What stands in for the row while it is off screen: an empty cell
    /// with the row's identity (hosts give it the row's last height).
    @MainActor
    func placeholder() -> RenderNode {
        let node = RenderNode(kind: .box)
        node.isRowPlaceholder = true
        node.takeRowEnvironment(ctx)
        node.outlineExpanded = outlineExpanded
        return node
    }

    /// Builds the row (several, for an app view whose body turns out to be
    /// several rows). Those without a tag have their element's id, but the
    /// ones in a disclosure group in the row.
    @MainActor
    func build(into rows: inout [(node: RenderNode, tag: AnyHashable?, isHeader: Bool, path: String)],
               sidebarSelection: ((AnyHashable) -> Bool)? = nil) {
        guard let elementTag else { return buildRows(into: &rows, sidebarSelection: sidebarSelection) }
        let around = Runtime.shared.rowTagAround
        Runtime.shared.rowTagAround = elementTag
        defer { Runtime.shared.rowTagAround = around }
        let before = rows.count
        buildRows(into: &rows, sidebarSelection: sidebarSelection)
        for index in before ..< rows.count
        where rows[index].tag == nil && !rows[index].isHeader && rows[index].node.outlineLevel == ctx.env.outlineLevel {
            rows[index].tag = elementTag
        }
    }

    @MainActor
    private func buildRows(into rows: inout [(node: RenderNode, tag: AnyHashable?, isHeader: Bool, path: String)],
               sidebarSelection: ((AnyHashable) -> Bool)? = nil) {
        var ctx = self.ctx
        // Supply a contrasting default through the environment. Explicit
        // label colours still win and a reused row keeps no stale tint.
        if let sidebarSelection, ctx.env.listRowBackgroundView == nil, !ctx.env.foregroundColorSet {
            let tag: AnyHashable?
            switch kind {
            case .tagged(let tagged): tag = tagged.tagValue
            case .row(_, let value), .leaf(_, let value), .disclosure(_, _, _, let value): tag = value ?? Runtime.shared.rowTagAround
            case .deferred: tag = nil
            default: tag = Runtime.shared.rowTagAround
            }
            if let tag, sidebarSelection(tag) { ctx.env.foregroundColor = .white }
        }
        switch kind {
        case .header(let header):
            var hsub = ctx.descend("sectionheader")
            // A section's header is secondary unless it says otherwise, as
            // SwiftUI's are on every platform.
            hsub.env.foregroundColor = Color.secondary
            rows.append((buildNode(view: header, ctx: &hsub), nil, true, ctx.path))
        case .emptyHeader:
            rows.append((RenderNode(kind: .box), nil, true, ctx.path))
        case .footer(let footer):
            // Footnote, secondary, as SwiftUI's section footers are.
            var fsub = ctx
            fsub.env.font = .footnote
            fsub.env.foregroundColor = Color.secondary
            rows.append((buildNode(view: footer, ctx: &fsub), nil, true, ctx.path))
        case .tagged(let tagged):
            var sub = ctx.descend("tagged")
            let node = buildNode(view: tagged.content, ctx: &sub)
            node.takeRowEnvironment(sub)
            rows.append((node, tagged.tagValue, false, ctx.path))
        case .row(let view, let tag):
            let node = buildNode(view: view, ctx: &ctx)
            node.takeRowEnvironment(ctx)
            rows.append((node, tag, false, ctx.path))
        case .deferred(let make, let index):
            // The row's view, made now: found and built like any content.
            var inner: [_RowSlot] = []
            let met = Runtime.shared.outlineGroupsMet
            collectRowSlots(of: make(index), ctx: &ctx, into: &inner)
            for slot in inner { slot.build(into: &rows, sidebarSelection: sidebarSelection) }
            if Runtime.shared.outlineGroupsMet != met { Runtime.shared.outlineRowPaths.insert(ctx.path) }
        case .disclosure(let label, let expanded, let toggle, let tag):
            var lsub = ctx.descend("dglabel")
            let labelNode = buildNode(view: label(), ctx: &lsub)
            var node = disclosureHeader(labelNode, expanded: expanded, toggle: toggle, ownTap: tag != nil, ctx: ctx)
            let opens = node.outlineToggle
            for (index, modified) in around.enumerated() {
                var outer = ctx.descend("around\(index)")
                node = modified.configure(node, &outer)
            }
            node.outlineToggle = opens
            node.takeRowEnvironment(ctx)
            node.outlineExpanded = expanded
            rows.append((node, tag, false, ctx.path))
        case .leaf(let make, let tag):
            let node = buildNode(view: make(), ctx: &ctx)
            node.takeRowEnvironment(ctx)
            rows.append((node, tag, false, ctx.path))
        case .composite(let view):
            // A view whose body is one row is that row, built (and reused
            // while its inputs are unchanged) like any view.
            if let node = reusedSubtree(for: view, ctx: ctx) {
                node.takeRowEnvironment(ctx)
                rows.append((node, nil, false, ctx.path))
                return
            }
            _frameLogBuilt(view, ctx: ctx)
            let build = beginCompositeBuild(ctx: ctx)
            _trackingObservation(at: ctx.path) {
                let body = _connectedBody(of: view, ctx: ctx)
                var sub = ctx.descend(typeName(view))
                if contributesRows(body) {
                    // Several rows after all: remembered, so the list finds
                    // them without building next time; these build now.
                    abandonCompositeBuild(build)
                    Runtime.shared.multiRowViewPaths.insert(ctx.path)
                    // Collected after the rows already built, as the next
                    // frame will collect them: a header-less Section in it
                    // starts its own group then (an empty header, which the
                    // first slot stands for here and is not built).
                    var inner: [_RowSlot] = rows.isEmpty ? [] : [_RowSlot(kind: .emptyHeader, ctx: sub)]
                    let marked = inner.count
                    collectRowSlots(of: body, ctx: &sub, into: &inner)
                    for slot in inner.dropFirst(marked) { slot.build(into: &rows, sidebarSelection: sidebarSelection) }
                    return
                }
                let node = buildNode(view: body, ctx: &sub)
                if node.buildPath == nil { node.buildPath = sub.path }
                finishCompositeBuild(build, view: view, ctx: ctx, node: node)
                node.takeRowEnvironment(ctx)
                rows.append((node, nil, false, ctx.path))
            }
        }
    }
}

/// What separates the rows' keys in a span's "spanKeys" (U+001E, which no
/// row's place holds: those that do go as placeholders of their own).
let _rowSpanSeparator = UInt8(0x1E)

/// The longest span: a span is sent again whole when one of its rows is
/// built or goes, so it stays short enough for that to be cheap.
private let _rowSpanLimit = 256

/// What a row off screen looks like in a span: its cell's row chrome from
/// its environment (a placeholder's has nothing else).
private struct _RowSpanLook: Equatable {
    let hidesSeparator: Bool
    let insets: EdgeInsets?
    let background: Color?
    let level: Int

    init(_ env: EnvironmentValues) {
        hidesSeparator = !env.listRowSeparators
        insets = env.listRowInsets
        background = env.listRowBackground
        level = env.outlineLevel
    }
}

/// Where a run of rows off screen is cut into spans (ranges of `run`): where
/// a row looks different from the one before, at the longest span, and
/// before each row whose place hashes to a cut (one in 32 on average). The
/// cuts follow the rows, not where the run starts: as the rows built around
/// a run move (the reader scrolls), or rows come and go elsewhere, every
/// span but the one at each edge keeps its rows, and the patch sends only
/// those that changed.
@MainActor
func _rowSpanChunks(_ run: [_RowSlot]) -> [Range<Int>] {
    var chunks: [Range<Int>] = []
    var start = 0
    var look = _RowSpanLook(run[0].ctx.env)
    for index in 1..<max(1, run.count) {
        let next = _RowSpanLook(run[index].ctx.env)
        if next != look || index - start >= _rowSpanLimit || _rowSpanCutsBefore(run[index].ctx.path) {
            chunks.append(start..<index)
            start = index
            look = next
        }
    }
    chunks.append(start..<run.count)
    return chunks
}

/// Whether a span is cut before the row at `path`: an FNV-1a hash of its
/// last component (its `ForEach` id, most often), one in 32.
func _rowSpanCutsBefore(_ path: String) -> Bool {
    var path = path
    return path.withUTF8 { bytes -> Bool in
        var start = bytes.count
        while start > 0, bytes[start - 1] != UInt8(ascii: "/") { start -= 1 }
        var hash: UInt32 = 0x811c_9dc5
        for index in start..<bytes.count {
            hash ^= UInt32(bytes[index])
            hash = hash &* 0x0100_0193
        }
        return hash & 31 == 0
    }
}

/// The cell for a span of rows off screen (more than one): last frame's
/// when it had the same rows and looks the same, else a new one. Keyed by
/// its first row's place, apart from that row's own cell.
@MainActor
func _rowSpanCell(_ slots: ArraySlice<_RowSlot>) -> (cell: RenderNode, key: String) {
    let paths = slots.map(\.ctx.path)
    let key = paths[0] + "~span"
    let look = _RowSpanLook(slots[slots.startIndex].ctx.env)
    if let cached = Runtime.shared.listCells[key], cached.spanPaths == paths, cached.hidesSeparator == look.hidesSeparator,
       cached.cell.listRowInsets == look.insets, cached.cell.listRowBackground == look.background,
       cached.cell.outlineLevel == look.level {
        Runtime.shared.listCellsTouched.insert(key)
        return (cached.cell, key)
    }
    let cell = RenderNode(kind: .box)
    cell.isRowPlaceholder = true
    cell.rowSpan = paths
    cell.buildPath = key
    cell.isReusedSubtreeRoot = true
    cell.listCell = "row"
    cell.hidesRowSeparator = look.hidesSeparator
    cell.listRowInsets = look.insets
    cell.listRowBackground = look.background
    cell.outlineLevel = look.level
    cell.expandsWidth = true
    cell.alignment = .leading
    Runtime.shared.listCells[key] = _ListCell(
        content: nil, placeholder: true, selectable: false, selected: false,
        hidesSeparator: look.hidesSeparator, cell: cell, link: nil, spanPaths: paths)
    Runtime.shared.listCellsTouched.insert(key)
    return (cell, key)
}

/// Finds a List's rows in its content without building them, pulling each
/// row's `.tag(_:)` value (for selection). `around`: the modifiers around the
/// content, innermost first, each of them every row's: a modifier over a
/// ForEach, a Group, a Section or a disclosure group modifies the rows, not
/// one view of them all (measured on iOS 27.2: `.padding`, `.frame`,
/// `.background`, `.opacity`, `.overlay`; a section's header and footer and a
/// group's own row, its chevron included, are among them).
@MainActor
private func collectRowSlots(
    of view: any View, around: [_ModifiedView] = [], ctx: inout BuildContext, into slots: inout [_RowSlot]
) {
    // A row of the app's own cannot be one of the views below
    // (FieldRecords.swift), and asking scans every conformance.
    let ours = _mayConformInternally(type(of: view))
    if ours, let modified = view as? _ModifiedView, coversRows(modified.child) {
        var sub = ctx.descend(modified.descend)
        collectRowSlots(of: modified.child, around: [modified] + around, ctx: &sub, into: &slots)
        return
    }
    if ours, let section = view as? _SectionView {
        if let header = section._sectionHeader {
            slots.append(_RowSlot(kind: .header(around.apply(to: header)), ctx: ctx))
        } else if !slots.isEmpty {
            // A header-less section after another still starts its own
            // group: an empty header cell is the gap between them.
            slots.append(_RowSlot(kind: .emptyHeader, ctx: ctx))
        }
        var csub = ctx.descend("sectioncontent")
        collectRowSlots(of: section._sectionContent, around: around, ctx: &csub, into: &slots)
        if let footer = section._sectionFooter {
            slots.append(_RowSlot(kind: .footer(around.apply(to: footer)), ctx: ctx.descend(_sectionFooterComponent)))
        }
        return
    }
    // A ForEach: its rows by id, their views made only for the rows built.
    if ours, let indexed = view as? _IndexedRows {
        let rows = indexed.indexedRows()
        let view = around.isEmpty ? rows.view : { around.apply(to: rows.view($0)) }
        slots.reserveCapacity(slots.count + rows.count)
        // (The places' start made once.)
        let base = ctx.path + "/fe-"
        var sub = ctx
        let outlines = Runtime.shared.outlineRowPaths
        for index in 0..<rows.count {
            sub.path = base + _pathSegment(rows.id(index))
            // A row that holds a disclosure group is several of the list's.
            let tag = _acceptedRowTag(rows.tag, index)
            if !outlines.isEmpty, outlines.contains(sub.path) {
                let tagAround = Runtime.shared.rowTagAround
                if let tag { Runtime.shared.rowTagAround = tag }
                let before = slots.count
                collectRowSlots(of: view(index), ctx: &sub, into: &slots)
                Runtime.shared.rowTagAround = tagAround
                for at in before ..< slots.count
                where slots[at].elementTag == nil && slots[at].ctx.env.outlineLevel == sub.env.outlineLevel {
                    slots[at].elementTag = tag
                }
                continue
            }
            slots.append(_RowSlot(kind: .deferred(view, index), ctx: sub, elementTag: tag))
        }
        return
    }
    if ours, let multi = view as? _MultiView {
        for entry in multi.childViews() {
            var sub = ctx.descend(entry.suffix)
            collectRowSlots(of: entry.view, around: around, ctx: &sub, into: &slots)
        }
        return
    }
    // `.listRowSeparator(.hidden)` and the like on a Group of rows: each
    // row takes the environment and stays its own row.
    if ours, let trait = view as? _ListRowTrait {
        var sub = ctx.descend(trait.descend)
        trait.transform(&sub.env)
        collectRowSlots(of: trait.child, around: around, ctx: &sub, into: &slots)
        return
    }
    if ours, let environment = view as? _EnvironmentModifier {
        var sub = ctx.descend(environment.descend)
        environment.transform(&sub.env)
        collectRowSlots(of: environment.child, around: around, ctx: &sub, into: &slots)
        return
    }
    // A disclosure group: its own row, then while it is open its content's
    // rows, a level further in. A tag on the group is its own row's.
    if ours, let group = view as? _DisclosureRows {
        collectDisclosure(group, tag: nil, around: around, ctx: ctx, into: &slots)
        return
    }
    if ours, let outline = view as? _OutlineRows {
        collectOutline(outline, around: around, ctx: ctx, into: &slots)
        return
    }
    if ours, let tagged = view as? _AnyTaggedView {
        if let group = tagged.content as? _DisclosureRows {
            collectDisclosure(group, tag: tagged.tagValue, around: around, ctx: ctx, into: &slots)
            return
        }
        slots.append(_RowSlot(kind: around.isEmpty ? .tagged(tagged) : .row(around.apply(to: view), tag: tagged.tagValue), ctx: ctx))
        return
    }
    // What an app's own modifier modifies, where that is several rows.
    if ours, let content = (view as? _AnyModifierContent)?._modified, coversRows(content) {
        var sub = ctx.descend("content")
        collectRowSlots(of: content, around: around, ctx: &sub, into: &slots)
        return
    }
    // A tagged row behind modifiers (a context menu, swipe actions, padding).
    if let tag = rowTag(of: view) {
        slots.append(_RowSlot(kind: .row(around.apply(to: view), tag: tag), ctx: ctx))
        return
    }
    // A composite view (an app's own `struct: View`) whose body is a
    // Section, a ForEach or several rows contributes those rows, the way
    // SwiftUI evaluates it: its body is what the list sees. One seen to do
    // so is looked into now; any other is taken to be one row until built.
    if _viewKind(view).isComposite, !_viewKind(view).contains(.modified) {
        if Runtime.shared.multiRowViewPaths.contains(ctx.path) || !around.isEmpty && coversRows(view) {
            let body = _trackingObservation(at: ctx.path) { _connectedBody(of: view, ctx: ctx) }
            var sub = ctx.descend(typeName(view))
            collectRowSlots(of: body, around: around, ctx: &sub, into: &slots)
            return
        }
        slots.append(_RowSlot(kind: around.isEmpty ? .composite(view) : .row(around.apply(to: view), tag: nil), ctx: ctx))
        return
    }
    slots.append(_RowSlot(kind: .row(around.apply(to: view), tag: nil), ctx: ctx))
}

extension [_ModifiedView] {
    /// `view` in these modifiers, the first innermost.
    fileprivate func apply(to view: any View) -> any View {
        reduce(view) { _ModifiedView(child: $0, descend: $1.descend, pure: $1.pure, configure: $1.configure) }
    }
}

/// Whether a modifier's content is (or may be) several rows of a list, each
/// of which takes the modifier.
@MainActor
private func coversRows(_ view: any View) -> Bool {
    guard _mayConformInternally(type(of: view)) else { return _bodyMayBeRows(type(of: view)) }
    if view is _SectionView || view is _MultiView || view is _DisclosureRows || view is _OutlineRows { return true }
    if let modified = view as? _ModifiedView { return coversRows(modified.child) }
    if let environment = view as? _EnvironmentModifier { return coversRows(environment.child) }
    if let trait = view as? _ListRowTrait { return coversRows(trait.child) }
    if let tagged = view as? _AnyTaggedView { return tagged.content is _DisclosureRows }
    if let content = (view as? _AnyModifierContent)?._modified { return coversRows(content) }
    // An app's own modifier around several: its body says.
    if let modified = view as? _AnyModifiedContent { return coversRows(modified._contentView) }
    return false
}

/// Whether a view of the app's own may be several rows, by what its body is:
/// a ForEach, a Section, an `if`, several views, or another such view.
/// (Known by its type, once: a row's body isn't made to find out.)
@MainActor
private func _bodyMayBeRows(_ type: any View.Type) -> Bool {
    func ask<V: View>(_ type: V.Type) -> Bool {
        let body: Any.Type = V.Body.self
        if body == Never.self { return false }
        if body is any (_MultiView & View).Type || body is any (_SectionView & View).Type || body is any (_DisclosureRows & View).Type
            || body is any (_OutlineRows & View).Type { return true }
        return _bodyMayBeRows(V.Body.self)
    }
    let id = ObjectIdentifier(type)
    if let known = _bodiesOfRows[id] { return known }
    let several = ask(type)
    _bodiesOfRows[id] = several
    return several
}

@MainActor private var _bodiesOfRows: [ObjectIdentifier: Bool] = [:]

/// The id of a ForEach's element at `index`, where the list being built can
/// choose a row by it.
@MainActor
private func _acceptedRowTag(_ tag: ((Int) -> AnyHashable)?, _ index: Int) -> AnyHashable? {
    guard let accepts = Runtime.shared.listAcceptsTag, let tag = tag?(index), accepts(tag) else { return nil }
    return tag
}

@MainActor
private func collectDisclosure(
    _ group: any _DisclosureRows, tag: AnyHashable?, around: [_ModifiedView], ctx: BuildContext, into slots: inout [_RowSlot]
) {
    let expansion = group._expansion(at: ctx.path)
    Runtime.shared.outlineGroupsMet += 1
    let label = group._rowLabel
    let tag = tag ?? Runtime.shared.rowTagAround
    let tagAround = Runtime.shared.rowTagAround
    Runtime.shared.rowTagAround = nil
    defer { Runtime.shared.rowTagAround = tagAround }
    slots.append(_RowSlot(kind: .disclosure({ label }, expanded: expansion.isExpanded, toggle: expansion.toggle, tag: tag), ctx: ctx, around: around))
    guard expansion.isExpanded else { return }
    var sub = ctx.descend("dgcontent")
    sub.env.outlineLevel += 1
    collectRowSlots(of: group._rowContent, around: around, ctx: &sub, into: &slots)
}

/// An outline's rows, each at its element's id (as a `ForEach`'s are: a
/// scroll finds it by that), their views made only for the rows built.
@MainActor
private func collectOutline(
    _ outline: any _OutlineRows, around: [_ModifiedView], ctx: BuildContext, into slots: inout [_RowSlot]
) {
    let base = ctx.path + "/fe-"
    outline._eachRow { row in
        var sub = ctx
        sub.path = base + _pathSegment(row.id)
        let tag = Runtime.shared.listAcceptsTag?(row.tag) == true ? row.tag : nil
        guard let children = row.children else {
            slots.append(_RowSlot(kind: .leaf({ around.apply(to: row.view()) }, tag: tag), ctx: sub))
            return
        }
        let expansion = _disclosureExpansion(nil, at: sub.path)
        Runtime.shared.outlineGroupsMet += 1
        slots.append(_RowSlot(kind: .disclosure(row.view, expanded: expansion.isExpanded, toggle: expansion.toggle, tag: tag), ctx: sub, around: around))
        guard expansion.isExpanded else { return }
        sub.env.outlineLevel += 1
        collectOutline(children, around: around, ctx: sub, into: &slots)
    }
}

/// The `.listRowInsets` / `.listRowBackground` / `.listRowSeparator` applied
/// in a row's content: on the row's node or the ones just inside it, the
/// outermost of each.
private func _rowTraits(of node: RenderNode) -> (
    insets: EdgeInsets??, background: (color: Color?, node: RenderNode?)?, separator: Bool?
) {
    var insets: EdgeInsets?? = nil
    var background: (color: Color?, node: RenderNode?)? = nil
    var separator: Bool? = nil
    var current: RenderNode? = node
    for _ in 0..<8 {
        guard let n = current else { break }
        if insets == nil, let found = n.rowTraitInsets { insets = .some(found) }
        if background == nil, let found = n.rowTraitBackground { background = found }
        if separator == nil, let found = n.rowTraitSeparator { separator = found }
        current = n.children.count == 1 ? n.children[0] : nil
    }
    return (insets, background, separator)
}

/// The `.id` a row carries, on its node or the wrappers just inside it.
private func scrollTargetNear(_ node: RenderNode) -> String? {
    var current: RenderNode? = node
    for _ in 0..<4 {
        guard let n = current else { return nil }
        if let target = n.scrollTarget { return target }
        current = n.children.count == 1 ? n.children[0] : nil
    }
    return nil
}

private func filledSelection(_ color: Color) -> RenderNode {
    RenderNode(kind: .shape(.rectangle, fill: color, stroke: nil))
}

/// Whether a view's body is (or may be) several list rows or carries a row's
/// tag, so the list looks inside it rather than building it as one row.
@MainActor
private func contributesRows(_ view: any View) -> Bool {
    if view is _SectionView || view is _MultiView || view is _EnvironmentModifier || view is _ListRowTrait || view is _AnyTaggedView
        || view is _DisclosureRows || view is _OutlineRows { return true }
    if rowTag(of: view) != nil { return true }
    if let modified = view as? _ModifiedView, coversRows(modified.child) { return true }
    // An app's own view: its body decides.
    return _viewKind(view).isComposite
}


// The view conformances, in extensions: declared on the type itself they
// would make the whole type main-actor isolated (see `View`).
extension ScrollView: View {}
extension LazyVStack: View {}
extension LazyHStack: View {}
extension List: View {}

extension RenderNode {
    /// A list row's chrome from the environment it was built in: its
    /// separator, insets and background (`.listRowSeparator`,
    /// `.listRowInsets`, `.listRowBackground` in it or around its rows).
    @MainActor
    func takeRowEnvironment(_ ctx: BuildContext) {
        let env = ctx.env
        pinRebuildSite()
        outlineLevel = env.outlineLevel
        // Traits set in the row's own content come first (they were made on
        // top of the environment around it).
        let traits = _rowTraits(of: self)
        hidesRowSeparator = !(traits.separator ?? env.listRowSeparators)
        listRowInsets = traits.insets ?? env.listRowInsets
        if let background = traits.background {
            listRowBackground = background.color
            listRowBackgroundNode = background.node
            return
        }
        listRowBackground = env.listRowBackground
        if let view = env.listRowBackgroundView {
            var sub = ctx.descend("rowbackground")
            sub.env.listRowBackgroundView = nil
            let node = buildNode(view: view, ctx: &sub)
            node.expandsWidth = true
            node.expandsHeight = true
            listRowBackgroundNode = node
        } else {
            listRowBackgroundNode = nil
        }
    }
}

/// The NavigationLink a list row is, under any boxes its modifiers wrapped
/// it in (`.padding`, `.frame`) that take no tap of their own; nil for a row
/// that is something else, or holds a link beside other views.
func rowLink(_ node: RenderNode) -> RenderNode? {
    var node = node
    while !node.isRowLink {
        guard case .box = node.kind, node.tapAction == nil, node.children.count == 1 else { return nil }
        node = node.children[0]
    }
    return node
}

/// The link's tap, for the cell of the row it is in: taken from the link,
/// or from the cell it had before. Nil for a link with none (disabled).
@MainActor
private func takeRowLinkTap(of link: RenderNode, in row: RenderNode) -> _RowTap? {
    if let open = link.tapAction {
        link.rowLinkTap = _RowTap(open)
        link.tapAction = nil
        link.pressFeedback = .none
        noteRowLinkChanged(link, in: row)
    }
    return link.rowLinkTap
}

/// The nodes from the row to its link, changed for an encoder that kept them.
@MainActor
private func noteRowLinkChanged(_ link: RenderNode, in row: RenderNode) {
    var node = row
    while true {
        node.contentEpoch &+= 1
        if node === link { return }
        node = node.children[0]
    }
}

/// A row's link built again in place, its list not (InPlace.swift): the
/// row's cell opens what the new one does. False when that can't be made
/// here: the row gained or lost its tap, which its cell shows.
@MainActor
func moveRowLinkTap(from old: RenderNode, to new: RenderNode) -> Bool {
    guard let was = rowLink(old) else { return rowLink(new) == nil }
    guard let link = rowLink(new), link.rowLinkValue == was.rowLinkValue else { return false }
    guard let tap = was.rowLinkTap else { return (was.tapAction == nil) == (link.tapAction == nil) }
    guard let open = link.tapAction else { return false }
    tap.action = open
    link.rowLinkTap = tap
    link.tapAction = nil
    link.pressFeedback = .none
    return true
}
