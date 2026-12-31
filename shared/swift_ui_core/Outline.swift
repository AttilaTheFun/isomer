// DisclosureGroup (an expandable row) and OutlineGroup (a recursive tree built
// from DisclosureGroups) — SwiftUI's hierarchical "outline" surface. Real
// SwiftUI is used on Apple; this is the reimplementation.

public struct DisclosureGroup<Label: View, Content: View> {
    let label: Label
    let content: Content
    let isExpanded: Binding<Bool>?

    public init(
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder label: () -> Label
    ) {
        self.content = content()
        self.label = label()
        self.isExpanded = nil
    }

    public init(
        isExpanded: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder label: () -> Label
    ) {
        self.content = content()
        self.label = label()
        self.isExpanded = isExpanded
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension DisclosureGroup where Label == Text {
    @_disfavoredOverload
    public init<S: StringProtocol>(_ titleKey: S, @ViewBuilder content: @escaping () -> Content) {
        let titleKey = String(titleKey)
        self.content = content()
        self.label = Text(titleKey)
        self.isExpanded = nil
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(
        _ titleKey: S,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content
    ) {
        let titleKey = String(titleKey)
        self.content = content()
        self.label = Text(titleKey)
        self.isExpanded = isExpanded
    }
}

extension DisclosureGroup: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let path = ctx.path
        let expanded = isExpanded?.wrappedValue ?? Runtime.shared.disclosureExpanded[path] ?? false

        let chevron = RenderNode(kind: .text(expanded ? "\u{25BE}" : "\u{25B8}"))
        chevron.font = .footnote
        // The secondary label colour, legible in either appearance.
        chevron.color = .secondary
        let chevronBox = RenderNode.box(child: chevron)
        chevronBox.fixedWidth = 16

        var lsub = ctx.descend("dglabel")
        let labelNode = buildNode(view: label, ctx: &lsub)

        let header = RenderNode(kind: .stack(.horizontal))
        header.stackSpacing = 4
        header.stackAlignment = .center
        let gap = RenderNode(kind: .spacer(nil))
        gap.spacerAxis = .horizontal
        header.children = [chevronBox, labelNode, gap]
        // The row's width, so its spacer puts the label at the leading edge
        // (the box would otherwise center a content-wide stack).
        header.expandsWidth = true
        // The parts hosts with the system's DisclosureGroup draw it from
        // (host hint "native" "disclosure"): the label, the header whose tap
        // expands it, the content.
        labelNode.hostHints.append(("part", "label"))
        let headerBox = RenderNode.box(child: header)
        headerBox.hostHints.append(("part", "header"))
        headerBox.expandsWidth = true
        headerBox.padding = EdgeInsets(top: 7, leading: 0, bottom: 7, trailing: 0)
        let binding = isExpanded
        let toggle: () -> Void = {
            if let binding {
                binding.wrappedValue.toggle()
            } else {
                Runtime.shared.disclosureExpanded[path] = !expanded
            }
        }
        headerBox.tapAction = ctx.env.isEnabled ? toggle : nil
        headerBox.pressFeedback = .highlight

        let column = RenderNode(kind: .stack(.vertical))
        column.stackAlignment = Alignment(horizontal: .leading, vertical: .center)
        column.stackSpacing = 0
        column.expandsWidth = true
        column.children = [headerBox]
        column.hostHints.append(("native", "disclosure"))
        column.hostHints.append(("expanded", expanded ? "1" : "0"))

        var rows: [RenderNode] = [], widened: [RenderNode] = []
        if expanded {
            var csub = ctx.descend("dgcontent")
            let kids = buildChildren(of: content, ctx: &csub)
            let contentStack = RenderNode(kind: .stack(.vertical))
            contentStack.stackAlignment = Alignment(horizontal: .leading, vertical: .center)
            contentStack.stackSpacing = 2
            contentStack.expandsWidth = true
            // Each row fills the group's width, as a list's rows do. Left to
            // itself a leading-aligned child takes its content's width and
            // runs past the group — a long single-line title was cut off at
            // the pane's edge instead of ending in an ellipsis.
            for kid in kids where kid.fixedWidth == nil && !kid.expandsWidth {
                kid.expandsWidth = true
                widened.append(kid)
            }
            rows = kids
            contentStack.children = kids
            let indented = RenderNode.box(child: contentStack)
            indented.padding = EdgeInsets(top: 0, leading: 20, bottom: 2, trailing: 0)
            indented.expandsWidth = true
            indented.hostHints.append(("part", "content"))
            column.children.append(indented)
        }
        // (A row of a Form is several of its section's: Form.swift.)
        if ctx.env.formRow {
            column.disclosure = _DisclosureParts(
                label: labelNode, rows: rows, widened: widened, isExpanded: expanded, toggle: toggle, ctx: ctx)
        }
        return column
    }
}

// MARK: - Rows of a List or a Form

/// How much further in each level of an outline's rows starts (measured on
/// iOS 27.2: 20 points a level, the line under the row too).
let outlineIndent: CGFloat = 20

/// A disclosure group as a List sees it: its own row, and its content's.
protocol _DisclosureRows {
    @MainActor var _rowLabel: any View { get }
    @MainActor var _rowContent: any View { get }
    @MainActor func _expansion(at path: String) -> _Expansion
}

/// Whether a group is open, and what opens and closes it.
struct _Expansion {
    let isExpanded: Bool
    let toggle: () -> Void
}

/// The app's binding, else what the group at `path` was last set to.
@MainActor
func _disclosureExpansion(_ binding: Binding<Bool>?, at path: String) -> _Expansion {
    if let binding {
        return _Expansion(isExpanded: binding.wrappedValue, toggle: { binding.wrappedValue.toggle() })
    }
    let expanded = Runtime.shared.disclosureExpanded[path] ?? false
    // (The whole list is built again: the rows under it are the list's.)
    let list = Runtime.shared.listBuilding
    return _Expansion(isExpanded: expanded, toggle: {
        Runtime.shared.disclosureExpanded[path] = !expanded
        Runtime.shared.stateDidChange(key: (list ?? path) + "#outline")
        Runtime.shared.requestFrame()
    })
}

extension DisclosureGroup: _DisclosureRows {
    var _rowLabel: any View { label }
    var _rowContent: any View { content }
    func _expansion(at path: String) -> _Expansion { _disclosureExpansion(isExpanded, at: path) }
}

/// A disclosure group's own row: its label, and at the trailing edge a
/// chevron, down while it is open, in the label's colour (as measured on
/// iOS 27.2). `ownTap`: a tap on the row chooses it, so the chevron takes
/// its own.
@MainActor
func disclosureHeader(
    _ labelNode: RenderNode, expanded: Bool, toggle: @escaping () -> Void, ownTap: Bool, ctx: BuildContext
) -> RenderNode {
    if !labelNode.hostHints.contains(where: { $0.0 == "part" }) { labelNode.hostHints.append(("part", "label")) }

    var csub = ctx.descend("dgchevron")
    csub.env.outlineLevel = 0
    let symbol = buildNode(
        view: Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 13, weight: .semibold)), ctx: &csub)
    let chevron = RenderNode.box(child: symbol)
    chevron.padding = EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 0)
    chevron.hostHints.append(("part", "chevron"))

    let gap = RenderNode(kind: .spacer(nil))
    gap.spacerAxis = .horizontal
    let row = RenderNode(kind: .stack(.horizontal))
    row.stackSpacing = 0
    row.stackAlignment = .center
    row.expandsWidth = true
    row.children = [labelNode, gap, chevron]
    guard ctx.env.isEnabled else { return row }
    row.outlineToggle = toggle
    if ownTap {
        chevron.tapAction = toggle
        chevron.pressFeedback = .highlight
    }
    return row
}

/// A disclosure group as built outside a List, for a Form's section to take
/// its rows from: its label, its content's rows while it is open.
struct _DisclosureParts {
    let label: RenderNode
    let rows: [RenderNode]
    /// The rows given the group's width, which a section's rows aren't.
    let widened: [RenderNode]
    let isExpanded: Bool
    let toggle: () -> Void
    let ctx: BuildContext
}

/// The rows a Form's section shows for `rows`: a disclosure group among them
/// is its own row and, while it is open, its content's, a level further in.
@MainActor
func outlinedRows(_ rows: [RenderNode], level: Int = 0) -> [RenderNode] {
    rows.flatMap { row -> [RenderNode] in
        guard let group = row.disclosure else {
            row.outlineLevel = level
            return [row]
        }
        for row in group.widened { row.expandsWidth = false }
        let header = disclosureHeader(
            group.label, expanded: group.isExpanded, toggle: group.toggle, ownTap: false, ctx: group.ctx)
        header.outlineLevel = level
        header.outlineExpanded = group.isExpanded
        return [header] + outlinedRows(group.rows, level: level + 1)
    }
}

// MARK: - OutlineGroup (recursive)

/// An outline as a List sees it: its rows, and theirs.
protocol _OutlineRows {
    @MainActor func _eachRow(_ body: (_OutlineElement) -> Void)
}

struct _OutlineElement {
    let id: String
    let tag: AnyHashable?
    let view: () -> any View
    /// The rows under it (none in it yet, too: it opens to nothing); nil for
    /// a row that doesn't open.
    let children: (any _OutlineRows)?
}

extension OutlineGroup: _OutlineRows {
    func _eachRow(_ body: (_OutlineElement) -> Void) {
        for element in data {
            let id = element[keyPath: idKey]
            body(_OutlineElement(
                id: "\(id)", tag: tagsRows ? AnyHashable(id) : nil, view: { leaf(element) },
                children: element[keyPath: childrenKey].map {
                    OutlineGroup(element: $0, idKey: idKey, childrenKey: childrenKey, leaf: leaf, tagsRows: tagsRows)
                }))
        }
    }
}

public struct OutlineGroup<Data: RandomAccessCollection, ID: Hashable, Leaf: View> {
    let data: Data
    let idKey: KeyPath<Data.Element, ID>
    let childrenKey: KeyPath<Data.Element, Data?>
    let leaf: (Data.Element) -> Leaf
    /// Its rows are chosen by their ids (`List(_:children:selection:)`).
    var tagsRows = false

    public init(
        _ data: Data,
        id: KeyPath<Data.Element, ID>,
        children: KeyPath<Data.Element, Data?>,
        @ViewBuilder content: @escaping (Data.Element) -> Leaf
    ) {
        self.data = data
        self.idKey = id
        self.childrenKey = children
        self.leaf = content
    }

    public var body: some View {
        // A row an element, as Apple's: in a List each is a row of its own
        // (a VStack made the whole outline one row), and in a stack or a
        // DisclosureGroup's content the rows stack as its children do.
        ForEach(data, id: idKey) { element in
            _OutlineRow(
                element: element,
                idKey: idKey,
                childrenKey: childrenKey,
                leaf: leaf
            )
        }
    }
}

extension OutlineGroup where Data.Element: Identifiable, ID == Data.Element.ID {
    public init(
        _ data: Data,
        children: KeyPath<Data.Element, Data?>,
        @ViewBuilder content: @escaping (Data.Element) -> Leaf
    ) {
        self.init(data, id: \.id, children: children, content: content)
    }
}

struct _OutlineRow<Data: RandomAccessCollection, ID: Hashable, Leaf: View> {
    let element: Data.Element
    let idKey: KeyPath<Data.Element, ID>
    let childrenKey: KeyPath<Data.Element, Data?>
    let leaf: (Data.Element) -> Leaf

    @ViewBuilder
    var body: some View {
        if let children = element[keyPath: childrenKey] {
            DisclosureGroup {
                OutlineGroup(element: children, idKey: idKey, childrenKey: childrenKey, leaf: leaf)
            } label: {
                leaf(element)
            }
        } else {
            leaf(element)
        }
    }
}

extension OutlineGroup {
    /// Internal recursion helper mirroring the public initializer.
    init(element data: Data, idKey: KeyPath<Data.Element, ID>, childrenKey: KeyPath<Data.Element, Data?>, leaf: @escaping (Data.Element) -> Leaf, tagsRows: Bool = false) {
        self.data = data
        self.idKey = idKey
        self.childrenKey = childrenKey
        self.leaf = leaf
        self.tagsRows = tagsRows
    }
}


// The view conformances, in extensions: declared on the type itself they
// would make the whole type main-actor isolated (see `View`).
extension DisclosureGroup: View {}
extension OutlineGroup: View {}
extension _OutlineRow: View {}
