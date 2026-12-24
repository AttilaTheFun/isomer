// Native text controls keep the keyboard, marked text, undo and clipboard.
// With a container the drawn view owns line layout, selection and the caret.
import Foundation
internal import IsomerSwiftUI

struct DocumentContainer {
    let columns: Int
    let spacing: CGFloat
    let lineHeight: CGFloat?
    let exclusions: [TextContainer.Exclusion]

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
    private var readingOffset: Int?

    func select(_ range: Range<Int>, draggingStart: Bool = false) {
        if selection != range || activeStart != draggingStart {
            followSelection = true
            readingOffset = nil
        }
        selection = range
        activeStart = draggingStart
    }

    private var lastWheelTime: Double?
    private var wheelDistance: Double = 0

    var canPage: Bool {
        guard let layout else { return false }
        return layout.start > 0 || layout.hasMore
    }

    func turnPage(forward: Bool) -> Bool {
        guard let layout else { return false }
        if forward {
            guard layout.hasMore, layout.end > layout.start else { return false }
            readingOffset = layout.end
        } else {
            guard layout.start > 0 else { return false }
            readingOffset = layout.start - 1
        }
        return true
    }

    func wheel(_ delta: Double, at time: Double) -> Bool {
        // A trackpad gesture can deliver dozens of events with momentum.
        // Advance once until the gesture stops or reverses direction.
        if let lastWheelTime, time - lastWheelTime > 0.2 || delta * wheelDistance < 0 {
            wheelDistance = 0
        }
        lastWheelTime = time
        guard abs(wheelDistance) < 24 else { return false }
        wheelDistance += delta
        return abs(wheelDistance) >= 24 && turnPage(forward: wheelDistance > 0)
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
        if base != span || base?.text.utf16.elementsEqual(text.utf16) != true {
            let textChanged = base?.text.utf16.elementsEqual(text.utf16) != true
            if textChanged, let start = layout?.start, let old = base?.text {
                keepStart = old.utf16.prefix(start).elementsEqual(text.utf16.prefix(start))
            }
            if textChanged && focused { followSelection = true }
            base = span
            storage = TextTypesetter([span], reusing: storage, measure: measure)
            storage?.caretPositions = host.caretPositions
        }
        guard let storage else { return }
        let box = container.layout(in: node.frame, font: font)
        // Reflow this page in place when only an exclusion moves. A
        // navigation gesture, edit or selection move can choose another page.
        let target = readingOffset ?? (focused && followSelection ? visibleOffset : layout?.start ?? 0)
        var first = TextTypesetter.Cursor()
        if let old = layout, keepStart, target >= old.start,
           let anchor = old.storage === storage ? old.first : storage.cursor(at: old.start, measure: measure) {
            first = anchor
        }
        let layout = TextLayoutManager(storage: storage, container: box, startingAt: first,
                                       containing: target, measure: measure)
        self.layout = layout
        readingOffset = nil
        followSelection = false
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
        if focused, let selection, selection.isEmpty,
           let caret = layout.caret(at: selection.lowerBound, measure: measure) {
            host.fillRect(caret, cornerRadius: 0, color: Color.accentColor)
        }
    }
}
