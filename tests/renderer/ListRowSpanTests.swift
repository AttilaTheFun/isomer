// A lazy List's rows off screen as spans (Renderer.hostRendersRowSpans): on a
// host that takes them, a run of rows the list does not build goes as a few
// cells, each carrying its rows' keys, which the host expands into the
// placeholder rows it would have had one by one (FlatTree.kt's ListRows,
// dom_renderer.js's RowSpan). What a host draws is the same either way.

import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

/// A long list of rows that each keep state, at its own size.
struct SpanListScreen: View {
    let count: Int
    var body: some View {
        List {
            ForEach(0..<count, id: \.self) { index in
                ReuseRow(message: .init(id: "r\(index)", text: "Line \(index)"))
            }
        }
    }
}

/// Sections with headers and footers, rows in runs that hide their
/// separators and runs that don't.
struct SpanSectionsScreen: View {
    var body: some View {
        List {
            spanSection(0)
            spanSection(1)
            spanSection(2)
            spanSection(3)
            spanSection(4)
            spanSection(5)
        }
    }
}

func spanSection(_ section: Int) -> some View {
    Section {
        ForEach(0..<120, id: \.self) { row in
            Text("S\(section) R\(row)")
                .listRowSeparator(row % 40 < 20 ? .hidden : .automatic)
        }
    } header: {
        Text("Header \(section)")
    } footer: {
        Text("Footer \(section)")
    }
}

/// One row of a list's column as a host draws it: its key, its params
/// (a span's own taken off), and whether it is a placeholder.
struct DrawnRow: Equatable {
    let key: String
    let params: [String]
    let placeholder: Bool
}

/// The list's column (the first lazy list's) in a whole encode of `tree`.
func spanListColumn(_ tree: RenderNode) -> IsoFlat_Node? {
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: tree))
    func find(_ node: IsoFlat_Node) -> IsoFlat_Node? {
        if node.kind == .scroll, node.params.contains(where: { $0.key == "window" }), node.ch.count == 1 { return node.ch[0] }
        for child in node.ch { if let found = find(child) { return found } }
        return nil
    }
    return find(getRoot(byteBuffer: &buffer) as IsoFlat_Node)
}

func spanParam(_ node: IsoFlat_Node, _ key: String) -> String? {
    node.params.first { $0.key == key }?.value
}

/// The column's rows as a host expands them: each span's keys, as
/// `prefix + key + suffix`, a placeholder each with the span's other params.
func drawnRows(_ column: IsoFlat_Node) -> [DrawnRow] {
    var rows: [DrawnRow] = []
    for child in column.ch {
        let own = child.params.filter { !["spanKeys", "spanPrefix", "spanSuffix"].contains($0.key) }
            .map { "\($0.key ?? "")=\($0.value ?? "")" }
        if let keys = spanParam(child, "spanKeys") {
            let prefix = spanParam(child, "spanPrefix") ?? "", suffix = spanParam(child, "spanSuffix") ?? ""
            for middle in keys.split(separator: "\u{1E}", omittingEmptySubsequences: false) {
                rows.append(DrawnRow(key: prefix + middle + suffix, params: own, placeholder: true))
            }
        } else {
            rows.append(DrawnRow(key: child.key ?? "", params: own, placeholder: own.contains("placeholder=1")))
        }
    }
    return rows
}

/// The spans among the column's children, each as its keys.
func spanKeyLists(_ column: IsoFlat_Node) -> [String] {
    column.ch.compactMap { child in spanParam(child, "spanKeys").map { (spanParam(child, "spanPrefix") ?? "") + "|" + $0 } }
}

/// A node's description with its params, for patches applied to be
/// compared with a whole encode param for param.
func spanDescribe(_ n: IsoFlat_Node) -> String {
    ownDescribe(n) + ";params=" + n.params.map { "\($0.key ?? "")=\($0.value ?? "")" }.joined(separator: ",")
}

func spanPatchNode(_ n: IsoFlat_Node) -> PatchNode {
    PatchNode(spanDescribe(n), (0..<n.ch.count).map { spanPatchNode(n.ch[$0]) })
}

func spanFullDescribe(_ tree: RenderNode) -> String {
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: tree))
    func describe(_ n: IsoFlat_Node) -> String { "[" + spanDescribe(n) + n.ch.map(describe).joined() + "]" }
    return describe(getRoot(byteBuffer: &buffer) as IsoFlat_Node)
}

/// `applyPatch`, keeping each node's params (a span's keys are its params).
func applySpanPatch(_ bytes: [UInt8], into root: inout PatchNode?) -> Int {
    var buffer = ByteBuffer(bytes: bytes)
    let patch = getRoot(byteBuffer: &buffer) as IsoFlat_Patch
    for index in 0..<patch.ops.count {
        let op = patch.ops[index]
        guard let path = op.path else { continue }
        let segments = path.split(separator: ".").dropFirst().map { Int($0)! }
        if op.order.count > 0 {
            var target = root!
            for segment in segments { target = target.children[segment] }
            let old = target.children
            var inserted = 0
            target.children = op.order.map { index -> PatchNode in
                if index >= 0 { return old[Int(index)] }
                defer { inserted += 1 }
                return spanPatchNode(op.inserts[inserted])
            }
            continue
        }
        guard let node = op.node else { continue }
        if segments.isEmpty {
            root = op.attrsOnly ? PatchNode(spanDescribe(node), root?.children ?? []) : spanPatchNode(node)
            continue
        }
        var cursor = root!
        for segment in segments.dropLast() { cursor = cursor.children[segment] }
        let last = segments.last!
        cursor.children[last] = op.attrsOnly ? PatchNode(spanDescribe(node), cursor.children[last].children) : spanPatchNode(node)
    }
    return patch.ops.count
}

func spanDescribeTree(_ n: PatchNode) -> String { "[" + n.desc + n.children.map(spanDescribeTree).joined() + "]" }

/// Frames until the list stops asking for more (the far rows of a window
/// come a few a frame).
@MainActor
func settleSpanFrames() {
    var n = 0
    repeat {
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        n += 1
    } while Runtime.shared.wantsFrame && n < 40
}

/// The rows the same screen draws on a host that takes no spans: built
/// afresh under `mock` as it is, the spans' rows drawn one by one.
@MainActor
func rowsWithoutSpans(_ mock: MockRenderer, _ screen: @escaping () -> some View) -> [DrawnRow] {
    rowsAndBytesWithoutSpans(mock, screen).rows
}

/// The same, with the whole tree's encoded size.
@MainActor
func rowsAndBytesWithoutSpans(_ mock: MockRenderer, _ screen: @escaping () -> some View) -> (rows: [DrawnRow], bytes: Int) {
    mock.rowSpans = false
    Renderer.bind(mock)
    defer { mock.rowSpans = true; Renderer.bind(mock) }
    Runtime.shared.installRootView(screen)
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    settleSpanFrames()
    return (spanListColumn(mock.lastTree!).map(drawnRows) ?? [], FlatTreeEncoder().encode(root: mock.lastTree!).count)
}

/// The host reporting the rows it shows.
@MainActor
func reportSpanWindow(_ mock: MockRenderer, _ value: String) {
    let encoder = FlatTreeEncoder()
    var buffer = ByteBuffer(bytes: encoder.encode(root: mock.lastTree!))
    guard let window = findParam(getRoot(byteBuffer: &buffer) as IsoFlat_Node, key: "window") else {
        return expect(false, "a lazy list names where the host reports its window")
    }
    Runtime.shared.installTreeHandlers(encoder.handlers)
    Runtime.shared.hostViewEvent(id: window, value: value)
}

@MainActor
func checkListRowSpans(_ mock: MockRenderer) {
    mock.rowSpans = true
    Renderer.bind(mock)
    defer { mock.rowSpans = false; Renderer.bind(mock) }
    checkRowSpanShape(mock)
    checkRowSpanWindowMoves(mock)
    checkRowSpanSections(mock)
    checkRowSpanScrollTarget(mock)
    checkRowSpanDriverPaging(mock)
    checkListBackInTree(mock)
    // The lists' checks that hold on any host, with spans.
    checkRowAppearance(mock)
    checkListInReusedView(mock)
    checkScrollToUnbuiltRow(mock)
    checkListSectionFooter(mock)
}

/// A list of 1000 rows, its ends built: the rows between go as spans, in
/// order, with the keys and params the rows have one by one; the rows built
/// are cells of their own.
@MainActor
func checkRowSpanShape(_ mock: MockRenderer) {
    Runtime.shared.installRootView { SpanListScreen(count: 1000) }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    settleSpanFrames()
    guard let column = spanListColumn(mock.lastTree!) else { return expect(false, "spans: a lazy list's column") }
    let rows = drawnRows(column)
    let spans = column.ch.filter { spanParam($0, "spanKeys") != nil }
    expect(rows.count == 1000, "spans: the host draws every row (\(rows.count))")
    expect(rows.prefix(30).allSatisfy { !$0.placeholder } && rows.suffix(30).allSatisfy { !$0.placeholder },
           "spans: the ends are built")
    expect(rows[30..<970].allSatisfy(\.placeholder), "spans: the middle is placeholders")
    expect(spans.count >= 10 && spans.count <= 140, "spans: the middle goes as a few spans, cut along it (\(spans.count))")
    expect(column.ch.count == 60 + spans.count, "spans: no row of the middle goes alone (\(column.ch.count) cells)")
    expect(spans.allSatisfy { (spanParam($0, "spanKeys") ?? "").contains("\u{1E}") }, "spans: each span holds more than one row")
    expect(spans.allSatisfy { $0.params.contains { $0.key == "cell" && $0.value == "row" } && $0.params.contains { $0.key == "placeholder" } },
           "spans: a span is a placeholder row cell")
    // The same rows, keys and params as a host that takes no spans draws.
    let spannedBytes = FlatTreeEncoder().encode(root: mock.lastTree!).count
    let (single, singleBytes) = rowsAndBytesWithoutSpans(mock, { SpanListScreen(count: 1000) })
    expect(single.count == 1000 && rows == single, "spans: a span's rows are the rows the list has one by one, in order")
    let keys = rows.map(\.key)
    expect(Set(keys).count == keys.count, "spans: every row's key is its own")
    print("[spans] 1000 rows, 60 built: \(column.ch.count) cells, \(spans.count) spans of \(spans.map { (spanParam($0, "spanKeys") ?? "").split(separator: "\u{1E}", omittingEmptySubsequences: false).count }.min() ?? 0)–\(spans.map { (spanParam($0, "spanKeys") ?? "").split(separator: "\u{1E}", omittingEmptySubsequences: false).count }.max() ?? 0) rows; the tree \(spannedBytes) bytes (one placeholder a row: \(singleBytes))")
}

/// The window moving: patches keep the spans that keep their rows, send
/// those at the window's edges again, split a span where rows are built in
/// it, and apply to the whole encode.
@MainActor
func checkRowSpanWindowMoves(_ mock: MockRenderer) {
    Runtime.shared.installRootView { SpanListScreen(count: 1000) }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    settleSpanFrames()
    let encoder = FlatTreeEncoder()
    var root: PatchNode?
    _ = applySpanPatch(encoder.encodePatch(root: mock.lastTree!), into: &root)
    let whole = FlatTreeEncoder().encode(root: mock.lastTree!).count
    guard let first = spanListColumn(mock.lastTree!) else { return expect(false, "spans: a column") }
    let spansBefore = Set(spanKeyLists(first))

    // Rows in the middle of a span shown: they are built, the span split.
    reportSpanWindow(mock, "500,510,1000")
    var n = 0
    repeat {
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        _ = applySpanPatch(encoder.encodePatch(root: mock.lastTree!), into: &root)
        n += 1
    } while Runtime.shared.wantsFrame && n < 40
    expect(spanDescribeTree(root!) == spanFullDescribe(mock.lastTree!), "spans: rows built in a span's middle: patches applied == whole encode")
    guard let atMiddle = spanListColumn(mock.lastTree!) else { return expect(false, "spans: a column") }
    let middleRows = drawnRows(atMiddle)
    expect(findTextInTree(mock.lastTree!, "Line 505") && !middleRows[505].placeholder, "spans: rows shown in a span's middle are built")
    expect(middleRows.count == 1000 && middleRows[0].placeholder && middleRows[999].placeholder, "spans: the ends, no longer shown, go back to spans")
    let spansMiddle = Set(spanKeyLists(atMiddle))
    // Far from the rows built, spans keep their rows: only those at each
    // edge of what is built differ.
    expect(spansBefore.intersection(spansMiddle).count >= spansMiddle.count - 8,
           "spans: the spans away from the window are the same (\(spansBefore.intersection(spansMiddle).count) of \(spansMiddle.count))")

    // A small scroll: a small patch, applied to the whole encode.
    root = nil
    let tracking = FlatTreeEncoder()
    _ = applySpanPatch(tracking.encodePatch(root: mock.lastTree!), into: &root)
    reportSpanWindow(mock, "520,530,1000")
    var scrolled = 0
    n = 0
    repeat {
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        let bytes = tracking.encodePatch(root: mock.lastTree!)
        scrolled += bytes.count
        _ = applySpanPatch(bytes, into: &root)
        n += 1
    } while Runtime.shared.wantsFrame && n < 40
    expect(spanDescribeTree(root!) == spanFullDescribe(mock.lastTree!), "spans: a scroll's patches applied == whole encode")
    guard let after = spanListColumn(mock.lastTree!) else { return expect(false, "spans: a column") }
    let spansAfter = Set(spanKeyLists(after))
    let changed = spansAfter.subtracting(spansMiddle).count
    expect(changed <= 4, "spans: a small scroll sends only the spans at the window's edges again (\(changed))")
    expect(scrolled < whole / 3, "spans: a small scroll's patches are small (\(scrolled) bytes, the tree \(whole))")
    print("[spans] a scroll of 20 rows: \(scrolled) bytes of patches (the whole tree \(whole)), \(changed) of \(spansAfter.count) spans sent again")
    // Back at the top: the patches still apply.
    reportSpanWindow(mock, "0,10,1000")
    n = 0
    repeat {
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        _ = applySpanPatch(tracking.encodePatch(root: mock.lastTree!), into: &root)
        n += 1
    } while Runtime.shared.wantsFrame && n < 40
    expect(spanDescribeTree(root!) == spanFullDescribe(mock.lastTree!), "spans: back at the top, patches applied == whole encode")
    expect(findTextInTree(mock.lastTree!, "Line 0"), "spans: scrolling back builds the first rows again")
}

/// Sections: their headers and footers stay cells of their own, a span
/// never runs across one, and rows that look different (separators hidden)
/// are never in one span.
@MainActor
func checkRowSpanSections(_ mock: MockRenderer) {
    Runtime.shared.installRootView { SpanSectionsScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    settleSpanFrames()
    guard let column = spanListColumn(mock.lastTree!) else { return expect(false, "spans: a sectioned column") }
    let cells = column.ch.map { spanParam($0, "cell") ?? "" }
    expect(cells.filter { $0 == "header" }.count == 6 && cells.filter { $0 == "footer" }.count == 6,
           "spans: every section's header and footer is a cell of its own (\(cells.filter { $0 == "header" }.count), \(cells.filter { $0 == "footer" }.count))")
    expect(column.ch.contains { spanParam($0, "spanKeys") != nil }, "spans: the sections' rows off screen go as spans")
    let rows = drawnRows(column)
    let single = rowsWithoutSpans(mock, { SpanSectionsScreen() })
    expect(rows == single, "spans: headers, footers and rows in the order and with the params they have one by one")
    // Every span's rows look alike.
    for span in column.ch where spanParam(span, "spanKeys") != nil {
        let prefix = spanParam(span, "spanPrefix") ?? ""
        let firstKey = prefix + (spanParam(span, "spanKeys") ?? "").split(separator: "\u{1E}", omittingEmptySubsequences: false)[0]
        guard let at = single.firstIndex(where: { $0.key == firstKey + (spanParam(span, "spanSuffix") ?? "") }) else { continue }
        let count = (spanParam(span, "spanKeys") ?? "").split(separator: "\u{1E}", omittingEmptySubsequences: false).count
        let looks = Set(single[at..<(at + count)].map(\.params))
        expect(looks.count == 1, "spans: a span's rows look alike")
    }
}

/// `scrollTo` a row in a span: the row is built, and the request handed to
/// the list.
@MainActor
func checkRowSpanScrollTarget(_ mock: MockRenderer) {
    scrollPaneProxy = nil
    replayTick = 0
    Runtime.shared.installRootView { ScrollTargetScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    settleSpanFrames()
    expect(!findTextInTree(mock.lastTree!, "Target 100"), "spans: the middle row is not built at first")
    guard let proxy = scrollPaneProxy else { return expect(false, "spans: the reader hands out its proxy") }
    proxy.scrollTo(100)
    Runtime.shared.renderFrame()
    expect(findTextInTree(mock.lastTree!, "Target 100"), "spans: scrolling to a row in a span builds it")
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    expect(findParam(getRoot(byteBuffer: &buffer) as IsoFlat_Node, key: "scrollTo") != nil, "spans: the list is handed the request")
}

/// A driver paging to rows in a span (`listsWithUnbuiltRows`, `showListRows`).
@MainActor
func checkRowSpanDriverPaging(_ mock: MockRenderer) {
    Runtime.shared.installRootView { SpanListScreen(count: 1000) }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    settleSpanFrames()
    guard let list = Runtime.shared.listsWithUnbuiltRows.first(where: { $0.rows == 1000 }) else { return expect(false, "spans: the list has rows unbuilt") }
    expect(list.rows == 1000, "spans: the driver sees every row (\(list.rows))")
    Runtime.shared.showListRows(list.list, 700...705)
    settleSpanFrames()
    expect(findTextInTree(mock.lastTree!, "Line 702"), "spans: a driver's page builds the rows in a span")
}

/// A list under a navigation stack's pushed screen, popped back to.
nonisolated(unsafe) var spanNavPath: Binding<[Int]>?
struct SpanNavScreen: View {
    @State private var path: [Int] = []
    var body: some View {
        let _ = (spanNavPath = $path)
        NavigationStack(path: $path) {
            List(0..<1000, id: \.self) { index in
                NavigationLink(value: index) { Text("Contact \(index)") }
            }
            .navigationDestination(for: Int.self) { Text("Detail \($0)") }
        }
    }
}

/// A list the frame left out (a pushed screen over it), back in the tree:
/// the rows its host shows and the margin its reports keep are built in
/// the frame that shows it, not the whole overscan, and no more frames
/// follow; the host's same report then builds nothing, and scrolling on
/// builds the rest as before.
@MainActor
func checkListBackInTree(_ mock: MockRenderer) {
    spanNavPath = nil
    Runtime.shared.installRootView { SpanNavScreen() }
    Runtime.shared.start(host: StubHost(), width: 320, height: 480)
    settleSpanFrames()
    reportSpanWindow(mock, "0,10,1000")
    settleSpanFrames()
    func builtRows() -> Int { spanListColumn(mock.lastTree!).map { drawnRows($0).filter { !$0.placeholder }.count } ?? -1 }
    expect(builtRows() == 111, "back in tree: shown and the overscan built before the push (\(builtRows()))")
    guard let path = spanNavPath else { return expect(false, "back in tree: the stack's path") }
    path.wrappedValue = [5]
    settleSpanFrames()
    expect(findTextInTree(mock.lastTree!, "Detail 5") && spanListColumn(mock.lastTree!) == nil, "back in tree: the pushed screen shows alone")
    path.wrappedValue = []
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    expect(builtRows() == 41, "back in tree: the pop builds the rows shown and the margin (\(builtRows()))")
    expect(!Runtime.shared.wantsFrame, "back in tree: no frames follow the pop's")
    let builds = mock.renderCount
    reportSpanWindow(mock, "0,10,1000")
    if Runtime.shared.wantsFrame { Runtime.shared.renderFrame() }
    expect(mock.renderCount == builds && builtRows() == 41, "back in tree: the host's report of the same rows builds nothing")
    reportSpanWindow(mock, "30,40,1000")
    settleSpanFrames()
    expect(builtRows() == 141 && findTextInTree(mock.lastTree!, "Contact 140"), "back in tree: scrolling on builds the overscan (\(builtRows()))")
}
