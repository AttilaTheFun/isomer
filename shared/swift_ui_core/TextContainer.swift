// TextKit's text container and line-fragment model for the drawing path.
// Use the entire line band for exclusions, not just the baseline. In
// particular, the first line near a circle must clear its widest chord
// anywhere between the ascenders and descenders.
import Foundation

package struct TextContainer {
    package enum Exclusion {
        case rectangle(CGRect)
        case ellipse(CGRect)

        func interval(top: CGFloat, bottom: CGFloat) -> Range<CGFloat>? {
            switch self {
            case .rectangle(let bounds):
                guard top < bounds.maxY, bottom > bounds.minY else { return nil }
                return bounds.minX..<bounds.maxX
            case .ellipse(let bounds):
                guard top < bounds.maxY, bottom > bounds.minY, bounds.height > 0, bounds.width > 0 else { return nil }
                let distance = max(0, max(bounds.midY - bottom, top - bounds.midY))
                let q = 2 * distance / bounds.height
                let radius = bounds.width * 0.5 * max(0, 1 - q * q).squareRoot()
                return (bounds.midX - radius)..<(bounds.midX + radius)
            }
        }
    }

    package var columns: [CGRect]
    package var exclusions: [Exclusion]
    package var lineHeight: CGFloat
    package var minimumWidth: CGFloat

    package init(columns: [CGRect], lineHeight: CGFloat, exclusions: [Exclusion] = [], minimumWidth: CGFloat = 1) {
        self.columns = columns
        self.lineHeight = lineHeight
        self.exclusions = exclusions
        self.minimumWidth = minimumWidth
    }

    func intervals(in column: CGRect, at y: CGFloat) -> [Range<CGFloat>] {
        var result: [Range<CGFloat>] = []
        var left = column.minX
        let holes = exclusions.compactMap { $0.interval(top: y, bottom: y + lineHeight) }
            .sorted { $0.lowerBound < $1.lowerBound }
        for hole in holes where hole.upperBound > left && hole.lowerBound < column.maxX {
            if hole.lowerBound - left >= minimumWidth { result.append(left..<hole.lowerBound) }
            left = max(left, hole.upperBound)
        }
        if column.maxX - left >= minimumWidth { result.append(left..<column.maxX) }
        return result
    }
}

package struct TextLayoutManager {
    package struct Fragment {
        package let frame: CGRect
        package let range: Range<Int>
        package let runs: [TextTypesetter.Run]
    }
    package let storage: TextTypesetter
    package private(set) var fragments: [Fragment] = []
    package private(set) var start = 0
    package private(set) var end = 0
    package private(set) var hasMore = false

    // A retained cursor lets the next frame resume at a page boundary,
    // even when that boundary splits an overlong word.
    private(set) var first = TextTypesetter.Cursor()
    private(set) var next = TextTypesetter.Cursor()
    private(set) var preceding: [TextTypesetter.Cursor] = []

    package init(storage: TextTypesetter, container: TextContainer,
                 containing offset: Int = 0, measure: TextTypesetter.Measure) {
        self.init(storage: storage, container: container, startingAt: .init(), containing: offset, measure: measure)
    }

    init(storage: TextTypesetter, container: TextContainer, startingAt cursor: TextTypesetter.Cursor,
         containing offset: Int, measure: TextTypesetter.Measure) {
        self.storage = storage
        var position = cursor
        let lineHeight = container.lineHeight
        // Page by consuming whole fragments. An exclusion can cover the
        // entire viewport; advancing to another identical page then cannot
        // make progress. At a wrap the caret belongs to the following page.
        repeat {
            if position.offset > cursor.offset { preceding.append(first) }
            first = position
            start = position.offset
            end = start
            // A collapsed container consumes no text but keeps the page's source offset.
            guard lineHeight >= 1, lineHeight.isFinite, container.minimumWidth > 0 else { break }
            fragments.removeAll(keepingCapacity: true)
            for column in container.columns where column.height.isFinite && column.height + 0.01 >= lineHeight {
                var y = column.minY
                while y + lineHeight <= column.maxY + 0.01 && y + lineHeight > y {
                    for band in container.intervals(in: column, at: y) {
                        let begin = position.offset
                        let width = band.upperBound - band.lowerBound
                        if storage.skipsBand(position, width: width, column: column.width) { continue }
                        guard let runs = storage.line(&position, width: width, measure: measure) else { return }
                        let frame = CGRect(x: band.lowerBound, y: y, width: width, height: lineHeight)
                        end = position.offset
                        fragments.append(Fragment(frame: frame, range: begin..<end, runs: runs))
                        if runs.last?.newline == true { break }
                    }
                    y += lineHeight
                }
            }
            if start == position.offset { break }
        } while (position.offset < storage.length || position.needsEmptyLine) && position.offset <= offset
        next = position
        hasMore = end < storage.length || position.needsEmptyLine
    }

    /// Map a point in the gutter, outside the text or inside an exclusion to
    /// the nearest visible fragment. Within the fragment prefer a caret stop
    /// to either edge of its glyph cluster, never an interior UTF-16 unit.
    package func index(at point: CGPoint, measure: TextTypesetter.Measure) -> Int? {
        func squaredDistance(_ rect: CGRect) -> CGFloat {
            let x = max(0, max(rect.minX - point.x, point.x - rect.maxX))
            let y = max(0, max(rect.minY - point.y, point.y - rect.maxY))
            return x * x + y * y
        }
        guard let fragment = fragments.min(by: { squaredDistance($0.frame) < squaredDistance($1.frame) }) else {
            return nil
        }
        var x = fragment.frame.minX
        for run in fragment.runs {
            if run.newline { return run.range.lowerBound }
            if point.x <= x + run.width {
                return storage.stops(run, measure: measure).min {
                    abs($0.x + x - point.x) < abs($1.x + x - point.x)
                }?.offset
            }
            x += run.width
        }
        return fragment.range.upperBound
    }

    private func x(_ index: Int, in fragment: Fragment, measure: TextTypesetter.Measure) -> CGFloat {
        var x = fragment.frame.minX
        for run in fragment.runs {
            if index < run.range.upperBound || (index == run.range.upperBound && run.reversed) {
                let stops = storage.stops(run, measure: measure)
                let position = stops.last(where: { $0.offset <= index })?.x ?? 0
                return min(fragment.frame.maxX, x + position)
            }
            x += run.width
        }
        return min(fragment.frame.maxX, x)
    }

    /// Prefer the downstream fragment at a soft break. At a hard newline,
    /// the insertion point just before the newline stays on its own line.
    package func caret(at index: Int, measure: TextTypesetter.Measure) -> CGRect? {
        guard index >= start, index <= end, let fragment = fragments.last(where: {
            $0.range.lowerBound <= index && index <= $0.range.upperBound
        }) else { return nil }
        return CGRect(x: min(fragment.frame.maxX - 1, x(index, in: fragment, measure: measure)),
                      y: fragment.frame.minY, width: 1, height: fragment.frame.height)
    }

    /// Selection does not paint across the gap between fragments on
    /// either side of a hole. Merge adjacent pieces within each fragment.
    package func selectionRects(_ selection: Range<Int>, measure: TextTypesetter.Measure) -> [CGRect] {
        guard !selection.isEmpty else { return [] }
        var result: [CGRect] = []
        for fragment in fragments where fragment.range.overlaps(selection) {
            let rect = fragment.frame
            let first = result.count
            var origin = rect.minX
            for run in fragment.runs {
                defer { origin += run.width }
                guard run.range.overlaps(selection) else { continue }
                let start = max(run.range.lowerBound, selection.lowerBound)
                let end = min(run.range.upperBound, selection.upperBound)
                var left = origin
                var right = origin + run.width
                if run.newline {
                    right = left + 2
                } else if start > run.range.lowerBound || end < run.range.upperBound {
                    let stops = storage.stops(run, measure: measure)
                    let a = stops.last(where: { $0.offset <= start })?.x ?? 0
                    let b = stops.first(where: { $0.offset >= end })?.x ?? run.width
                    left += min(a,b)
                    right = origin + max(a,b)
                }
                right = min(right, rect.maxX)
                guard right > left else { continue }
                if result.count > first, let prior = result.last, abs(prior.maxX - left) < 0.01 {
                    result[result.count - 1].size.width = right - prior.minX
                } else {
                    result.append(CGRect(x: left, y: rect.minY, width: right - left, height: rect.height))
                }
            }
        }
        return result
    }
}
