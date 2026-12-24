// A Core Text style typesetter for the drawn renderer. A cluster is a Swift
// Character. All public positions in the document use UTF-16, like native
// input, NSRange and the field selection wire format. Changing the available
// bands (e.g. moving an exclusion) does not reshape the document.
import Foundation
package import IsomerSwiftUI

package final class TextTypesetter {
    package struct Span: Equatable {
        package let text: String
        package let font: Font
        package let color: Color

        package init(_ text: String, font: Font, color: Color = .primary) {
            self.text = text
            self.font = font
            self.color = color
        }
    }

    // The renderer supplies the native advance of a shaped run. Do not
    // add up scalar widths: ligatures, kerning, joining and combining marks
    // mean that even a short run's advance can differ from their sum.
    package typealias Measure = (String, Font) -> CGFloat

    private struct Key: Hashable {
        var text: String
        var font: Font
    }

    package struct Run {
        package let text: String
        package let span: Int
        package let range: Range<Int>
        package let width: CGFloat
        let breakAfter: Bool
        let whitespace: Bool
        let newline: Bool
        let reversed: Bool
    }

    package let spans: [Span]
    package private(set) var length = 0
    private var advances: [Key: CGFloat] = [:]
    private var words: [Run] = []

    // Resolve only runs touched by the pointer or selection. Cache by
    // text and font, independent of placement and absolute document index.
    private var carets: [Key: [CGFloat]] = [:]
    package var caretPositions: HostCaretPositions?

    package init(_ spans: [Span], reusing previous: TextTypesetter? = nil, measure: Measure) {
        self.spans = spans
        if let previous, spans.count == 1, previous.spans.count == 1,
           spans[0].font == previous.spans[0].font {
            update(previous, measure: measure)
        } else {
            for (index, span) in spans.enumerated() {
                append(span.text, index: index, previous: previous, measure: measure)
            }
        }
    }

    // LF is a hard break even in a CRLF pair. Reuse complete paragraphs
    // on both sides of a plain editor change. Compare bytes so equivalent
    // Unicode spellings never reuse indices from another representation.
    private func update(_ old: TextTypesetter, measure: Measure) {
        let a = old.spans[0].text.utf8
        let b = spans[0].text.utf8
        var left = a.startIndex, right = b.startIndex
        var oldFront = left, front = right
        var cut = 0
        while left != a.endIndex && right != b.endIndex && a[left] == b[right] {
            let newline = b[right] == 10
            a.formIndex(after: &left)
            b.formIndex(after: &right)
            if newline {
                oldFront = left
                front = right
                while cut < old.words.count {
                    let run = old.words[cut]
                    cut += 1
                    if run.newline && run.text.utf8.last == 10 { break }
                }
            }
        }
        words.append(contentsOf: old.words[..<cut])
        length = words.last?.range.upperBound ?? 0
        var back = b.endIndex
        var suffix = old.words.count
        var scan = suffix
        left = a.endIndex
        right = b.endIndex
        while left > oldFront && right > front {
            a.formIndex(before: &left)
            b.formIndex(before: &right)
            if a[left] != b[right] { break }
            if b[right] == 10 {
                back = b.index(after: right)
                while scan > cut {
                    scan -= 1
                    if old.words[scan].newline && old.words[scan].text.utf8.last == 10 { break }
                }
                suffix = scan + 1
            }
        }
        append(String(decoding: b[front..<back], as: UTF8.self), index: 0, previous: old, measure: measure)
        for run in old.words[suffix...] {
            let next = length + run.range.count
            words.append(Run(text: run.text, span: 0, range: length..<next, width: run.width,
                             breakAfter: run.breakAfter, whitespace: run.whitespace,
                             newline: run.newline, reversed: run.reversed))
            length = next
        }
    }

    private func append(_ text: String, index: Int, previous: TextTypesetter?, measure: Measure) {
        let span = spans[index]
        var start = text.startIndex
        while start < text.endIndex {
            let first = text[start]
            let rtl = Self.rtl(first)
            var end = text.index(after: start)
            var size = first.utf16.count
            var boundary = Self.canBreak(after: first)
            // Limit a pathological unspaced run (e.g. a pasted URL).
            while end != text.endIndex && !boundary && size < 256 {
                let next = text[end]
                if next.isWhitespace && next != "\u{00a0}" { break }
                if Self.ideograph(next) { boundary = true; break }
                if next.isLetter && Self.rtl(next) != rtl { break }
                size += next.utf16.count
                end = text.index(after: end)
                boundary = Self.canBreak(after: next)
            }
            let slice = String(text[start..<end])
            // Retain advances for unchanged words, without retaining
            // deleted text or a chain of previous typesetters.
            if let previous {
                let key = Key(text: slice, font: span.font)
                if let width = previous.advances[key] { advances[key] = width }
            }
            let advance = first.isNewline ? 0 : width(slice, span: index, measure: measure)
            words.append(Run(text: slice, span: index, range: length..<(length + size),
                             width: advance, breakAfter: boundary,
                             whitespace: first.isWhitespace && first != "\u{00a0}",
                             newline: first.isNewline, reversed: rtl))
            length += size
            start = end
        }
    }

    private static func ideograph(_ character: Character) -> Bool {
        switch character.unicodeScalars.first!.value {
        case 0x3040...0x30ff, 0x3400...0x9fff, 0xac00...0xd7af, 0x20000...0x323af: true
        default: false
        }
    }

    private static func canBreak(after character: Character) -> Bool {
        (character.isWhitespace && character != "\u{00a0}") || character == "-" ||
            character == "\u{2010}" || ideograph(character)
    }

    private static func rtl(_ character: Character) -> Bool {
        switch character.unicodeScalars.first!.value {
        case 0x0590...0x08ff, 0xfb1d...0xfdff, 0xfe70...0xfeff: true
        default: false
        }
    }

    private func width(_ text: String, span: Int, measure: Measure) -> CGFloat {
        let key = Key(text: text, font: spans[span].font)
        if let value = advances[key] { return value }
        let value = measure(text, key.font)
        let safe = value.isFinite ? max(0, value) : 0
        advances[key] = safe
        return safe
    }

    // Position in the run stream. A soft break inside an overlong word
    // leaves a shaped suffix for the next fragment.
    struct Cursor {
        var index = 0
        var suffix: Run?
        var offset = 0
        var needsEmptyLine = true
    }

    private func slice(_ run: Run, _ text: Substring, at index: Int, measure: Measure) -> Run {
        let string = String(text)
        let end = index + string.utf16.count
        return Run(text: string, span: run.span, range: index..<end,
                   width: width(string, span: run.span, measure: measure),
                   breakAfter: end == run.range.upperBound && run.breakAfter,
                   whitespace: run.whitespace, newline: false, reversed: run.reversed)
    }

    // The same UTF-16 position can move to a different run after an edit.
    // Resolve against the new runs, including a soft break inside a word.
    func cursor(at offset: Int, measure: Measure) -> Cursor? {
        guard offset >= 0, offset <= length else { return nil }
        var low = 0, high = words.count
        while low < high {
            let mid = low + (high - low) / 2
            if words[mid].range.upperBound <= offset { low = mid + 1 } else { high = mid }
        }
        var result = Cursor(index: low, offset: offset, needsEmptyLine: low == 0 || words[low - 1].newline)
        if low < words.count {
            let run = words[low]
            if offset > run.range.lowerBound {
                let start = String.Index(utf16Offset: offset - run.range.lowerBound, in: run.text)
                guard start.samePosition(in: run.text) != nil else { return nil }
                result.suffix = slice(run, run.text[start...], at: offset, measure: measure)
            }
        }
        return result
    }

    // Skip a narrow crescent if a wider line can take the next word
    // intact. Only split words that exceed the column itself.
    func skipsBand(_ cursor: Cursor, width: CGFloat, column: CGFloat) -> Bool {
        guard cursor.index < words.count, width < column else { return false }
        let first = cursor.suffix ?? words[cursor.index]
        return first.width > width && first.width <= column
    }

    // Consume one line, preferring a word boundary. A style change alone
    // is never a break opportunity. One oversize cluster still makes progress.
    func line(_ cursor: inout Cursor, width available: CGFloat, measure: Measure) -> [Run]? {
        guard cursor.index < words.count else {
            guard cursor.needsEmptyLine else { return nil }
            cursor.needsEmptyLine = false
            return []
        }
        cursor.needsEmptyLine = false
        var used: CGFloat = 0
        var runs: [Run] = []
        var lastBreak: (Cursor, Int)?
        while cursor.index < words.count {
            let run = cursor.suffix ?? words[cursor.index]
            if !run.whitespace && used + run.width > available {
                if let (saved, count) = lastBreak {
                    cursor = saved
                    return Array(runs.prefix(count))
                }
                // Break the first word on a grapheme boundary. Keep a partial
                // styled word together if nothing more fits in this fragment.
                var low = 0, high = run.text.count
                while high - low > 1 {
                    let middle = (low + high) / 2
                    let prefix = run.text.prefix(middle)
                    if used + width(String(prefix), span: run.span, measure: measure) <= available {
                        low = middle
                    } else { high = middle }
                }
                if low == 0 && !runs.isEmpty { break }
                let split = run.text.index(run.text.startIndex, offsetBy: max(1, low))
                let first = slice(run, run.text[..<split], at: cursor.offset, measure: measure)
                runs.append(first)
                cursor.offset = first.range.upperBound
                if split == run.text.endIndex {
                    cursor.index += 1
                    cursor.suffix = nil
                } else {
                    cursor.suffix = slice(run, run.text[split...], at: cursor.offset, measure: measure)
                }
                break
            }
            runs.append(run)
            cursor.index += 1
            cursor.suffix = nil
            cursor.offset = run.range.upperBound
            if run.newline { cursor.needsEmptyLine = true; break }
            if run.breakAfter { lastBreak = (cursor, runs.count) }
            used += run.width
        }
        return runs
    }

    // Only resolve interior offsets when a selection actually enters
    // this run. Endpoints use the shaped width, including at a soft wrap.
    func stops(_ run: Run, measure: Measure) -> [(offset: Int, x: CGFloat)] {
        let font = spans[run.span].font
        let key = Key(text: run.text, font: font)
        if carets[key] == nil, let positions = caretPositions?(
            run.text, font.size, font.weight.value, font.family, font.hostDesign
        ), positions.count == run.text.count + 1, positions.allSatisfy({ $0.isFinite }) {
            carets[key] = positions.map { min(run.width, max(0, CGFloat($0))) }
        }
        let shaped = carets[key]
        var result: [(Int, CGFloat)] = []
        var index = run.text.startIndex
        var offset = run.range.lowerBound
        while index < run.text.endIndex {
            if let shaped, !result.isEmpty {
                result.append((offset, shaped[result.count]))
            } else {
                let x = index == run.text.startIndex ? 0 :
                    min(run.width, width(String(run.text[..<index]), span: run.span, measure: measure))
                result.append((offset, run.reversed ? run.width - x : x))
            }
            offset += run.text[index].utf16.count
            run.text.formIndex(after: &index)
        }
        result.append((run.range.upperBound, run.reversed ? 0 : run.width))
        return result
    }
}
