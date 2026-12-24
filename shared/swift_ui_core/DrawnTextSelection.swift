// Selection of SwiftUI Text on the drawn path. Keep character offsets, not
// rectangles, across redraws. Resolve geometry from the current fragments so
// scrolling and reflow move both handles with the text.
import Foundation
internal import IsomerSwiftUI

struct SelectableText {
    let text: String
    let font: Font
    let frame: CGRect
    let hitRect: CGRect

    func layout(_ storage: TextTypesetter, host: HostBridge, measure: TextTypesetter.Measure) -> TextLayoutManager {
        let spacing = host.textLineHeight(fontSize: font.size, weight: font.weight.value,
                                          family: font.family, design: font.hostDesign)
        // Match the half-point of wrap slack used by Layout.measureContent.
        var column = frame
        column.size.width += 0.5
        let box = TextContainer(columns: [column], lineHeight: min(frame.height, spacing))
        return TextLayoutManager(storage: storage, container: box, measure: measure)
    }
}

final class DrawnTextSelection {
    private final class Document {
        // Only cache pieces visited in this selection. Their positions can
        // move on every frame while the underlying text stays the same.
        private var shaped: [Int: TextTypesetter] = [:]
        var text = ""
        var pieces: [(region: SelectableText, start: Int)] = []

        init(_ regions: [SelectableText], reusing previous: Document? = nil) {
            var end = 0
            for region in regions {
                if !text.isEmpty {
                    text.append(" ")
                    end += 1
                }
                if let prior = previous?.shaped[end], let span = prior.spans.first,
                   span.font == region.font, span.text.utf16.elementsEqual(region.text.utf16) {
                    shaped[end] = prior
                }
                pieces.append((region, end))
                text += region.text
                end += region.text.utf16.count
            }
        }

        func layout(_ region: SelectableText, at start: Int, measure: TextTypesetter.Measure,
                    host: HostBridge) -> TextLayoutManager {
            if let storage = shaped[start] { return region.layout(storage, host: host, measure: measure) }
            let storage = TextTypesetter([.init(region.text, font: region.font)], measure: measure)
            storage.caretPositions = host.caretPositions
            shaped[start] = storage
            return region.layout(storage, host: host, measure: measure)
        }

        func index(at point: CGPoint, measure: TextTypesetter.Measure, host: HostBridge) -> Int? {
            func distance(_ rect: CGRect) -> CGFloat {
                let dx = max(0, max(rect.minX - point.x, point.x - rect.maxX))
                let dy = max(0, max(rect.minY - point.y, point.y - rect.maxY))
                return dx * dx + dy * dy
            }
            let piece = pieces.reversed().lazy.filter {
                $0.region.hitRect.width > 0 && $0.region.hitRect.height > 0
            }.min { distance($0.region.hitRect) < distance($1.region.hitRect) }
            guard let piece else { return nil }
            let manager = layout(piece.region, at: piece.start, measure: measure, host: host)
            guard let local = manager.index(at: point, measure: measure) else { return nil }
            return piece.start + local
        }
    }

    private var regions: [SelectableText] = []
    private var document: Document?
    private var range: Range<Int>?
    private var anchor: Int?
    private var downTime = 0.0
    private var adjusting = false
    private var copying = false
    private var initial: Range<Int>?
    private var handles: (CGPoint, CGPoint)?
    private(set) var copyButton: CGRect?

    private func metrics(_ host: HostBridge) -> TextTypesetter.Measure {
        { text, font in
            host.textAdvance(text, fontSize: font.size, weight: font.weight.value,
                             family: font.family, design: font.hostDesign)
        }
    }

    func clear() {
        range = nil
        anchor = nil
        handles = nil
        copying = false
        adjusting = false
        document = nil
        copyButton = nil
    }

    // A quick vertical gesture inside a scroller still scrolls. Waiting
    // before moving, or starting on a handle, selects in either direction.
    func begin(at point: CGPoint, host: HostBridge, enabled: Bool) -> Bool {
        downTime = host.now()
        initial = range
        copying = copyButton?.contains(point) == true
        if copying { return true }
        if let handles, let range {
            if let endpoint = selectionAnchor(at: point, handles: handles, range: range) {
                anchor = endpoint
                adjusting = true
                return true
            }
        }
        clear()
        guard enabled, regions.contains(where: { $0.hitRect.width > 0 && $0.hitRect.height > 0 && $0.hitRect.contains(point) }) else { return false }
        let doc = Document(regions)
        document = doc
        initial = nil
        anchor = doc.index(at: point, measure: metrics(host), host: host)
        return false
    }

    func move(from start: CGPoint, to point: CGPoint, host: HostBridge, inScroll: Bool) -> Bool {
        if copying { return true }
        guard let anchor, let document else { return false }
        let dx = abs(point.x - start.x), dy = abs(point.y - start.y)
        if !adjusting {
            guard max(dx, dy) > 3 else { return false }
            if inScroll && dy > dx && host.now() - downTime < 0.35 {
                clear()
                return false
            }
            adjusting = true
        }
        if let end = document.index(at: point, measure: metrics(host), host: host) {
            range = min(anchor, end)..<max(anchor, end)
        }
        return true
    }

    func finish(at point: CGPoint, host: HostBridge, cancelled: Bool) -> Bool {
        defer { anchor = nil; adjusting = false; copying = false }
        if copying {
            if !cancelled, copyButton?.contains(point) == true, let range, let text = document?.text {
                host.platformCommand("copy", String(text[text.utf16Index(range.lowerBound)..<text.utf16Index(range.upperBound)]))
                clear()
            }
            return true
        }
        guard let anchor, let text = document?.text else { return false }
        if cancelled {
            range = initial
            return adjusting
        }
        if adjusting { return true }
        guard host.now() - downTime >= 0.35 else { clear(); return false }
        range = wordRange(in: text, at: anchor)
        return true
    }

    func draw(_ regions: [SelectableText], in screen: CGRect, host: HostBridge) {
        self.regions = regions
        handles = nil
        copyButton = nil
        guard let old = document else { return }
        let current = Document(regions, reusing: old)
        guard current.text.utf16.elementsEqual(old.text.utf16) else { clear(); return }
        document = current
        guard let range, !range.isEmpty else { return }
        let measure = metrics(host)
        var first: CGRect?, last: CGRect?
        for (region, start) in current.pieces {
            let end = start + region.text.utf16.count
            guard start < range.upperBound, end > range.lowerBound else { continue }
            let local = (max(start, range.lowerBound) - start)..<(min(end, range.upperBound) - start)
            let layout = current.layout(region, at: start, measure: measure, host: host)
            for box in layout.selectionRects(local, measure: measure) {
                let clipped = box.clipped(to: region.hitRect)
                guard clipped.width > 0 && clipped.height > 0 else { continue }
                host.fillRect(clipped, cornerRadius: 0, color: Color.accentColor.opacity(0.24))
                if first == nil { first = clipped }
                last = clipped
            }
        }
        guard let first, let last else { return }
        handles = drawSelectionHandles(first: first, last: last, host: host)
        guard !adjusting else { return }
        let top = first.minY - 44
        let y = top < screen.minY ? min(last.maxY + 8, screen.maxY - 36) : top
        let button = CGRect(x: max(screen.minX, min(screen.maxX - 76, first.midX - 38)), y: y, width: 76, height: 36)
        copyButton = button
        host.fillRect(button, cornerRadius: 9, color: Color.black)
        host.drawText("Copy", in: button.insetBy(dx: 19, dy: 8), fontSize: 15, weight: 500, color: Color.white)
    }
}

func wordRange(in text: String, at anchor: Int) -> Range<Int> {
    let index = text.utf16Index(anchor)
    var a = index, b = index
    while a > text.startIndex, !text[text.index(before: a)].isWhitespace { text.formIndex(before: &a) }
    while b < text.endIndex, !text[b].isWhitespace { text.formIndex(after: &b) }
    return a.utf16Offset(in: text)..<b.utf16Offset(in: text)
}

// Hold the opposite endpoint fixed when moving a handle. The two hit
// targets can overlap on a short selection, so choose the nearest.
func selectionAnchor(at point: CGPoint, handles: (CGPoint, CGPoint), range: Range<Int>) -> Int? {
    func distance(_ end: CGPoint) -> CGFloat {
        let dx = point.x - end.x, dy = point.y - end.y
        return dx * dx + dy * dy
    }
    let a = distance(handles.0), b = distance(handles.1)
    guard min(a, b) <= 14 * 14 else { return nil }
    return a <= b ? range.upperBound : range.lowerBound
}

func drawSelectionHandles(first: CGRect, last: CGRect, host: HostBridge) -> (CGPoint, CGPoint) {
    let a = CGPoint(x: first.minX, y: first.minY)
    let b = CGPoint(x: last.maxX, y: last.maxY)
    for point in [a, b] {
        host.fillRect(CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8),
                      cornerRadius: 4, color: Color.accentColor)
    }
    return (a, b)
}
