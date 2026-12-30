// Native text controls keep the keyboard, marked text, undo and clipboard.
// With a container the drawn view owns line layout, selection and the caret.
import Foundation
internal import IsomerSwiftUI

struct DocumentContainer {
    let columns: Int
    let spacing: CGFloat
    let lineHeight: CGFloat?
    let exclusions: [TextContainer.Exclusion]
    var pageControl: PageControl?

    struct PageControl {
        let id: String
        // The sign is the direction. Zero means no pending command.
        let request: Int
        let report: (Range<Int>, Bool, Bool, Int) -> Void
    }

    init(columns: Int, spacing: CGFloat, lineHeight: CGFloat?, exclusions: [TextContainer.Exclusion]) {
        self.columns = min(8, max(1, columns))
        self.spacing = spacing.isFinite ? max(0, spacing) : 0
        self.lineHeight = lineHeight.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.exclusions = exclusions.filter { shape in
            switch shape {
            case .rectangle(let r), .ellipse(let r):
                return r.minX.isFinite && r.maxX.isFinite && r.minY.isFinite && r.maxY.isFinite
                    && r.width.isFinite && r.height.isFinite && r.width > 0 && r.height > 0
            }
        }
    }

    // An additive editor parameter. An omitted height uses the font's
    // natural leading. Each subsequent record carries a shape and bounds.
    var encoded: String {
        var values = [String(columns), String(Double(spacing)), lineHeight.map { String(Double($0)) } ?? ""]
        for shape in exclusions {
            let rect: CGRect
            switch shape {
            case .ellipse(let bounds): values.append("e"); rect = bounds
            case .rectangle(let bounds): values.append("r"); rect = bounds
            }
            values += [rect.minX, rect.minY, rect.width, rect.height].map { String(Double($0)) }
        }
        return values.joined(separator: ",")
    }

    init?(_ value: String) {
        let parts = value.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count >= 3, (parts.count - 3) % 5 == 0,
              let columns = Int(parts[0]), (1...8).contains(columns) else { return nil }
        func number(_ index: Int) -> CGFloat? {
            guard let n = Double(parts[index]), n.isFinite else { return nil }
            return CGFloat(n)
        }
        guard let spacing = number(1), spacing >= 0 else { return nil }
        let height = number(2)
        guard parts[2].isEmpty || (height ?? 0) > 0 else { return nil }
        var shapes: [TextContainer.Exclusion] = []
        for i in stride(from: 3, to: parts.count, by: 5) {
            guard let x = number(i + 1), let y = number(i + 2),
                  let w = number(i + 3), let h = number(i + 4),
                  w >= 0, h >= 0, (x + w).isFinite, (y + h).isFinite else { return nil }
            let bounds = CGRect(x: x, y: y, width: w, height: h)
            switch parts[i] {
            case "e": shapes.append(.ellipse(bounds))
            case "r": shapes.append(.rectangle(bounds))
            default: return nil
            }
        }
        self.init(columns: columns, spacing: spacing, lineHeight: height, exclusions: shapes)
    }

    func layout(in frame: CGRect, font: Font) -> TextContainer {
        let count = frame.width < CGFloat(columns) * font.size * 3 + CGFloat(columns - 1) * spacing ? 1 : columns
        let width = (frame.width - CGFloat(count - 1) * spacing) / CGFloat(count)
        let frames = (0..<count).map { i in
            CGRect(x: frame.minX + CGFloat(i) * (width + spacing), y: frame.minY, width: width, height: frame.height)
        }
        let holes: [TextContainer.Exclusion] = exclusions.map { shape in
            switch shape {
            case .rectangle(let r): return .rectangle(r.offsetBy(dx: frame.minX, dy: frame.minY))
            case .ellipse(let r): return .ellipse(r.offsetBy(dx: frame.minX, dy: frame.minY))
            }
        }
        return TextContainer(columns: frames, lineHeight: max(font.size * 1.3, lineHeight ?? 0),
                             exclusions: holes, minimumWidth: min(width, font.size * 2))
    }
}

extension TextEditor {
    package func withPageControl(_ id: String, request: Int,
                                 report: @escaping (Range<Int>, Bool, Bool, Int) -> Void) -> Self {
        var editor = self
        editor.container?.pageControl = .init(id: id, request: request, report: report)
        return editor
    }

    package func withTextContainer(columns: Int, spacing: CGFloat, lineHeight: CGFloat?,
                                   excluding: [TextContainer.Exclusion]) -> Self {
        var result = self
        result.container = DocumentContainer(columns: columns, spacing: spacing, lineHeight: lineHeight,
                                             exclusions: excluding)
        return result
    }
}

final class DocumentEditor {
    private(set) var selection: Range<Int>?
    private var activeStart = false
    private var followSelection = false
    // A previously read page may no longer end at the same word once a
    // shape has moved. Back uses the source offset we left, including word splits.
    private var history: [Int] = []
    private var requestedPage: (offset: Int, forward: Bool)?

    private struct Page: Equatable {
        let id: String
        let range: Range<Int>
        let back: Bool
        let forward: Bool
    }
    private var lastPage: Page?
    private var lastRequest = 0

    func apply(_ control: DocumentContainer.PageControl?) {
        if control?.id != lastPage?.id {
            lastRequest = 0
            lastPage = nil
        }
        guard let command = control?.request, command != 0, command != Int.min,
              abs(command) > abs(lastRequest) else { return }
        lastRequest = command
        awaitingReceipt = true
        _ = turnPage(forward: command > 0)
    }

    func pageReport(_ control: DocumentContainer.PageControl?) -> (() -> Void)? {
        guard let control, let layout else { return nil }
        let page = Page(id: control.id, range: layout.start..<layout.end,
                        back: canTurn(forward: false), forward: canTurn(forward: true))
        guard page != lastPage || awaitingReceipt else { return nil }
        lastPage = page
        awaitingReceipt = false
        return { control.report(page.range, page.back, page.forward, control.request) }
    }
    private var awaitingReceipt = false

    func select(_ range: Range<Int>, draggingStart: Bool = false, keepPage: Bool = false) {
        if selection != range || activeStart != draggingStart {
            followSelection = !keepPage
            requestedPage = nil
        }
        selection = range
        activeStart = draggingStart
    }


    func canTurn(forward: Bool) -> Bool {
        guard let layout else { return false }
        return forward ? layout.hasMore && layout.end > layout.start : !history.isEmpty
    }

    func turnPage(forward: Bool) -> Bool {
        guard let layout, requestedPage == nil, canTurn(forward: forward) else { return false }
        if forward {
            requestedPage = (layout.next.offset, true)
        } else if let start = history.last {
            requestedPage = (start, false)
        }
        return true
    }

    private var visibleOffset: Int {
        guard let selection else { return 0 }
        // A nonempty range ends just before its upper bound. At a page
        // break only an insertion point belongs to the following page.
        return selection.isEmpty || activeStart ? selection.lowerBound : selection.upperBound - 1
    }
    private var handles: (CGPoint, CGPoint)?

    func anchor(at point: CGPoint) -> Int? {
        guard let handles, let selection, !selection.isEmpty else { return nil }
        return selectionAnchor(at: point, handles: handles, range: selection)
    }

    private var storage: TextTypesetter?
    private var base: TextTypesetter.Span?
    private var layout: TextLayoutManager?

    private func measure(_ host: HostBridge) -> TextTypesetter.Measure {
        { string, font in
            host.textAdvance(string, fontSize: font.size, weight: font.weight.value,
                             family: font.family, design: font.hostDesign)
        }
    }

    func index(at point: CGPoint, host: HostBridge) -> Int? {
        layout?.index(at: point, measure: measure(host))
    }

    func draw(node: RenderNode, text: String, container: DocumentContainer, host: HostBridge, focused: Bool) {
        let font = node.font
        let measure = measure(host)
        let span = TextTypesetter.Span(text, font: font, color: node.color)
        var keepStart = true
        // Swift equality can treat two spellings as equivalent even though
        // their selection offsets differ. Compare the exact representation
        // once, without transcoding the document to UTF-16 for every frame.
        let changed = base?.text.utf8.elementsEqual(text.utf8) != true
        if changed || base?.font != font || base?.color != node.color {
            if changed, let start = layout?.start, let old = base?.text {
                keepStart = old.utf16.prefix(start).elementsEqual(text.utf16.prefix(start))
                if !keepStart { history.removeAll(keepingCapacity: true) }
            }
            if changed && focused { followSelection = true }
            // A simultaneous style update reshapes the same source. Keep a
            // pending page turn anchored to that source, as with a resize.
            if changed { requestedPage = nil }
            base = span
            storage = TextTypesetter([span], reusing: storage, measure: measure)
            storage?.caretPositions = host.caretPositions
        }
        guard let storage else { return }
        let box = container.layout(in: node.frame, font: font)
        // Reflow this page in place when only an exclusion moves. A
        // navigation gesture, edit or selection move can choose another page.
        let target = requestedPage?.offset ?? (focused && followSelection ? visibleOffset : layout?.start ?? 0)
        var first: TextTypesetter.Cursor
        if let page = requestedPage, let requested = storage.cursor(at: page.offset, measure: measure) {
            // Record the turn only after it survived any intervening edit or selection change.
            if page.forward, let old = layout { history.append(old.start) }
            if !page.forward { _ = history.popLast() }
            first = requested
        } else if let old = layout, keepStart, target >= old.start,
                  old.storage !== storage || old.fragments.isEmpty || target == old.start
                    || target < old.end || (target == old.end && !old.hasMore),
                  let anchored = old.storage === storage ? old.first : storage.cursor(at: old.start, measure: measure),
                  anchored.offset < storage.length || anchored.needsEmptyLine {
            // A page emptied by deletion at a soft wrap has no caret
            // line left. A real final newline still owns an empty line.
            // Typing below the first visible character or changing style
            // preserves the anchor. Never reuse a suffix shaped in old text.
            first = anchored
        } else {
            history.removeAll(keepingCapacity: true)
            first = TextTypesetter.Cursor()
        }
        let layout = TextLayoutManager(storage: storage, container: box, startingAt: first,
                                       containing: target, measure: measure)
        history.append(contentsOf: layout.preceding.map { $0.offset })
        self.layout = layout
        // No line was available to show the new caret. Retry when space returns.
        // A page turn still takes precedence over an earlier caret move.
        if requestedPage != nil || !layout.fragments.isEmpty { followSelection = false }
        requestedPage = nil
        host.pushClip(node.frame, cornerRadius: 0)
        defer { host.popClip() }
        handles = nil
        if focused, let selection, !selection.isEmpty {
            let marks = layout.selectionRects(selection, measure: measure)
            if let first = marks.first, let last = marks.last {
                handles = drawSelectionHandles(first: first, last: last, host: host)
            }
            for mark in marks {
                host.fillRect(mark, cornerRadius: 0, color: Color.accentColor.opacity(0.26))
            }
        }
        for fragment in layout.fragments {
            var x = fragment.frame.minX
            for run in fragment.runs {
                defer { x += run.width }
                guard !run.whitespace, run.width > 0 else { continue }
                let style = storage.spans[run.span]
                let width = min(fragment.frame.maxX - x, run.width.rounded(.up) + 1)
                guard width > 0 else { break }
                let frame = CGRect(x: x, y: fragment.frame.minY, width: width, height: fragment.frame.height)
                host.drawText(run.text, in: frame, fontSize: style.font.size, weight: style.font.weight.value,
                              family: style.font.family, design: style.font.hostDesign, color: style.color.hostColor)
            }
        }
        if layout.hasMore || !history.isEmpty {
            let track = node.frame.insetBy(dx: 2, dy: 3)
            let length = CGFloat(max(1, storage.length))
            if track.height > 0 && track.width > 2 {
                let height = min(track.height, max(8, track.height * CGFloat(layout.end - layout.start) / length))
                let remaining = max(1, length - CGFloat(layout.end - layout.start))
                let y = track.minY + (track.height - height) * CGFloat(layout.start) / remaining
                host.fillRect(CGRect(x: track.maxX - 2, y: y, width: 2, height: height),
                              cornerRadius: 1, color: node.color.opacity(0.4))
            }
        }
        if focused, let selection, selection.isEmpty,
           let caret = layout.caret(at: selection.lowerBound, measure: measure) {
            host.fillRect(caret, cornerRadius: 0, color: Color.accentColor)
        }
    }
}
