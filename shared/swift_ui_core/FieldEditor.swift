// A field's text while it is edited, on a host with no native text field to
// lay over it (`HostBridge.showsTextInput` false: Linux's window). The text
// is the binding's own, read at every key and every frame, so there is no
// second copy to go stale or to cut short; this holds what the text itself
// doesn't: the selection, how far it is scrolled, and what to undo.
import Foundation
internal import IsomerSwiftUI

final class FieldEditor {
    /// The end of the selection that stays, and the one that moves, in
    /// UTF-16 units of the text.
    private(set) var anchor = 0
    private(set) var head = 0
    var selection: Range<Int> { min(anchor, head)..<max(anchor, head) }

    /// How far the text is scrolled, up and to the left.
    private(set) var scroll = CGPoint.zero
    private var followsCaret = false
    /// Where Up and Down aim, kept over a short line.
    private var goal: CGFloat?

    private var layout: TextLayoutManager?
    private var layoutWidth: CGFloat = 0
    private var lineHeight: CGFloat = 0
    /// How the field was last drawn: its text's place, font and kind.
    private var area = CGRect.zero
    private var font: Font?
    private var secure = false
    private var multiline = false
    /// The text as it was last seen here, to know one the app changed.
    private var known = ""
    private var length = 0

    private struct Step {
        let text: String
        let anchor: Int
        let head: Int
    }
    private var undone: [Step] = []
    private var done: [Step] = []
    private var typing = false

    func select(_ range: Range<Int>, headFirst: Bool = false) {
        anchor = headFirst ? range.upperBound : range.lowerBound
        head = headFirst ? range.lowerBound : range.upperBound
        followsCaret = true
        goal = nil
        typing = false
    }

    private func move(to index: Int, extending: Bool, keepingGoal: Bool = false) {
        head = index
        if !extending { anchor = index }
        followsCaret = true
        if !keepingGoal { goal = nil }
        typing = false
    }

    /// The selection within `text`, which the app may have changed: a caret
    /// that was at the end stays there, and what was undoable no longer is
    /// (an undo would bring back a text the app has replaced).
    private func settle(in text: String) {
        guard !known.utf8.elementsEqual(text.utf8) else { return }
        known = text
        done = []
        undone = []
        typing = false  // what is typed next is a step back to this text
        let count = text.utf16.count
        if count != length, anchor == length, head == length { anchor = count; head = count }
        length = count
        anchor = text.utf16Index(anchor).utf16Offset(in: text)
        head = text.utf16Index(head).utf16Offset(in: text)
    }

    // MARK: Layout

    private static func shown(_ text: String, secure: Bool) -> String {
        secure ? String(repeating: "\u{2022}", count: text.count) : text
    }

    /// A place in a password's text as one in its dots, and back.
    private static func shown(_ offset: Int, in text: String, secure: Bool) -> Int {
        secure ? text[..<text.utf16Index(offset)].count : offset
    }

    private static func source(_ offset: Int, in text: String, secure: Bool) -> Int {
        secure ? text.index(text.startIndex, offsetBy: min(max(0, offset), text.count)).utf16Offset(in: text) : offset
    }

    private func measure(_ host: HostBridge) -> TextTypesetter.Measure {
        { string, font in
            // A tab is as wide as four spaces: fonts have no glyph for it.
            host.textAdvance(string == "\t" ? "    " : string, fontSize: font.size, weight: font.weight.value,
                             family: font.family, design: font.hostDesign)
        }
    }

    /// The text in lines, as the field was last drawn: made again where the
    /// text is another one, as after a key pressed before the next frame.
    private func arrange(_ text: String, host: HostBridge) -> TextLayoutManager? {
        guard let font, area.width > 0 else { return nil }
        let shown = Self.shown(text, secure: secure), width = multiline ? area.width : 1e9
        let previous = layout?.storage
        let changed = previous?.spans.first.map { $0.font != font || !$0.text.utf8.elementsEqual(shown.utf8) } ?? true
        if !changed, layoutWidth == width { return layout }
        let measure = measure(host)
        let storage: TextTypesetter
        if !changed, let previous {
            storage = previous
        } else {
            storage = TextTypesetter([.init(shown, font: font)], reusing: previous, measure: measure)
            storage.caretPositions = host.caretPositions
        }
        layout = TextLayoutManager(
            storage: storage,
            container: TextContainer(columns: [CGRect(x: 0, y: 0, width: width, height: 1e9)], lineHeight: lineHeight),
            measure: measure)
        layoutWidth = width
        return layout
    }

    /// The text, its selection and its caret, in `node`'s frame.
    func draw(node: RenderNode, text: String, multiline: Bool, focused: Bool, host: HostBridge) {
        settle(in: text)
        let font = node.font, secure = node.secureEntry
        let measure = measure(host)
        if self.font != font {
            // The host's own line pitch, so the text doesn't move when it
            // is first edited.
            let one = host.measureText("Ag", fontSize: font.size, weight: font.weight.value, wrapWidth: nil).height
            let two = host.measureText("Ag\nAg", fontSize: font.size, weight: font.weight.value, wrapWidth: nil).height
            lineHeight = max(1, two - one > one / 2 ? two - one : one)
        }
        self.font = font
        self.secure = secure
        self.multiline = multiline
        area = multiline
            ? CGRect(x: node.frame.minX + 8, y: node.frame.minY + 7, width: max(0, node.frame.width - 16), height: max(0, node.frame.height - 14))
            : CGRect(x: node.frame.minX + 8, y: node.frame.midY - lineHeight / 2, width: max(0, node.frame.width - 16), height: lineHeight)
        guard area.width > 0, area.height > 0 else { return }
        guard let layout = arrange(text, host: host) else { return }

        let range = Self.shown(selection.lowerBound, in: text, secure: secure)..<Self.shown(selection.upperBound, in: text, secure: secure)
        let caret = layout.caret(at: Self.shown(head, in: text, secure: secure), measure: measure)
        let height = layout.fragments.last?.frame.maxY ?? 0
        let end = multiline ? 0 : layout.fragments.first.map { $0.runs.reduce(0) { $0 + $1.width } } ?? 0
        if focused, followsCaret, let caret {
            scroll.y = min(max(scroll.y, caret.maxY - area.height), caret.minY)
            scroll.x = min(max(scroll.x, caret.maxX + 1 - area.width), caret.minX)
        }
        if !focused, !multiline { scroll.x = 0 }
        followsCaret = false
        scroll.y = min(max(0, scroll.y), max(0, height - area.height))
        scroll.x = multiline ? 0 : min(max(0, scroll.x), max(0, end + 2 - area.width))

        // The caret's own width past the text's edge, at either end.
        host.pushClip(area.insetBy(dx: -1, dy: 0), cornerRadius: 0)
        defer { host.popClip() }
        let x = area.minX - scroll.x, y = area.minY - scroll.y
        let first = max(0, Int(scroll.y / lineHeight))
        let visible = layout.fragments.dropFirst(first).prefix(Int(area.height / lineHeight) + 2)
        if focused, !range.isEmpty {
            for mark in layout.selectionRects(range, measure: measure) where mark.maxY > scroll.y && mark.minY < scroll.y + area.height {
                host.fillRect(mark.offsetBy(dx: x, dy: y), cornerRadius: 0, color: Color.accentColor.opacity(0.26 * node.opacity))
            }
        }
        let color = Color.primary.opacity(node.opacity)
        for fragment in visible {
            var left = fragment.frame.minX
            for run in fragment.runs {
                defer { left += run.width }
                guard !run.whitespace, !run.newline, run.width > 0,
                      left + run.width > scroll.x, left < scroll.x + area.width else { continue }
                host.drawText(run.text, in: CGRect(x: x + left, y: y + fragment.frame.minY, width: run.width.rounded(.up) + 1, height: lineHeight),
                              fontSize: font.size, weight: font.weight.value,
                              family: font.family, design: font.hostDesign, color: color.hostColor)
            }
        }
        if focused, range.isEmpty, let caret {
            host.fillRect(CGRect(x: x + caret.minX, y: y + caret.minY, width: 1.5, height: caret.height),
                          cornerRadius: 0, color: Color.accentColor.opacity(node.opacity))
        }
    }

    /// The place in the text under a point in the window.
    func index(at point: CGPoint, in text: String, host: HostBridge) -> Int {
        guard let layout = arrange(text, host: host) else { return text.utf16.count }
        return Self.source(place(CGPoint(x: point.x - area.minX + scroll.x, y: point.y - area.minY + scroll.y), in: layout, host: host),
                           in: text, secure: secure)
    }

    private func place(_ point: CGPoint, in layout: TextLayoutManager, host: HostBridge) -> Int {
        guard !layout.fragments.isEmpty else { return 0 }
        let line = min(max(0, Int(max(0, point.y) / lineHeight)), layout.fragments.count - 1)
        let found = layout.index(at: CGPoint(x: point.x, y: (CGFloat(line) + 0.5) * lineHeight), measure: measure(host)) ?? 0
        return found == layout.fragments[line].range.upperBound ? end(of: line, in: layout) : found
    }

    /// The last place on a line: before its line break, or before the space
    /// it was wrapped at (after it is the next line's start).
    private func end(of line: Int, in layout: TextLayoutManager) -> Int {
        let fragment = layout.fragments[line]
        guard line < layout.fragments.count - 1, let last = fragment.runs.last, last.newline || last.whitespace else {
            return fragment.range.upperBound
        }
        return last.newline ? last.range.lowerBound : max(fragment.range.lowerBound, last.range.upperBound - 1)
    }

    /// Scrolls by a wheel's movement; false where there is no more that way.
    func scroll(by delta: CGFloat) -> Bool {
        let limit = max(0, (layout?.fragments.last?.frame.maxY ?? 0) - area.height)
        let next = min(max(0, scroll.y + delta), limit)
        guard next != scroll.y else { return false }
        scroll.y = next
        return true
    }

    // MARK: Keys

    /// The text with `words` in place of the selection.
    func insert(_ words: String, into text: String) -> String {
        settle(in: text)
        // One step back undoes a word typed, not a letter; a paste is a step.
        let typed = words.count == 1
        let continues = typing && typed && selection.isEmpty && !words.contains(where: \.isWhitespace)
        let result = replace(selection, with: words, in: text, keeping: !continues)
        typing = typed
        return result
    }

    private func replace(_ range: Range<Int>, with words: String, in text: String, keeping: Bool = true) -> String {
        if keeping {
            done.append(Step(text: text, anchor: anchor, head: head))
            if done.count > 200 { done.removeFirst() }
        }
        undone = []
        var result = text
        result.replaceSubrange(text.utf16Index(range.lowerBound)..<text.utf16Index(range.upperBound), with: words)
        known = result
        length = result.utf16.count
        move(to: range.lowerBound + words.utf16.count, extending: false)
        return result
    }

    private func undo(_ text: String, from steps: inout [Step], to other: inout [Step]) -> String? {
        guard let step = steps.popLast() else { return nil }
        other.append(Step(text: text, anchor: anchor, head: head))
        known = step.text
        length = step.text.utf16.count
        select(min(step.anchor, step.head)..<max(step.anchor, step.head), headFirst: step.head < step.anchor)
        return step.text
    }

    /// Handles an editing key: the text it leaves (the same where it only
    /// moved the caret), or nil for a key that isn't one of these.
    func key(_ key: String, shift: Bool, control: Bool, text: String, host: HostBridge) -> String? {
        settle(in: text)
        lazy var layout = arrange(text, host: host)
        let here = text.utf16Index(head)
        func offset(_ index: String.Index) -> Int { index.utf16Offset(in: text) }
        func before(_ index: String.Index) -> String.Index { index > text.startIndex ? text.index(before: index) : index }
        func after(_ index: String.Index) -> String.Index { index < text.endIndex ? text.index(after: index) : index }
        // A password's words aren't told apart: its ends are.
        func wordBefore(_ index: String.Index) -> String.Index {
            if secure { return text.startIndex }
            var at = index
            while at > text.startIndex, !Self.isWord(text[text.index(before: at)]) { text.formIndex(before: &at) }
            while at > text.startIndex, Self.isWord(text[text.index(before: at)]) { text.formIndex(before: &at) }
            return at
        }
        func wordAfter(_ index: String.Index) -> String.Index {
            if secure { return text.endIndex }
            var at = index
            while at < text.endIndex, !Self.isWord(text[at]) { text.formIndex(after: &at) }
            while at < text.endIndex, Self.isWord(text[at]) { text.formIndex(after: &at) }
            return at
        }
        func line() -> Int? {
            let shown = Self.shown(head, in: text, secure: secure)
            return layout?.fragments.lastIndex { $0.range.lowerBound <= shown && shown <= $0.range.upperBound }
        }
        func vertically(by lines: Int) {
            guard let layout, let line = line(),
                  let caret = layout.caret(at: Self.shown(head, in: text, secure: secure), measure: measure(host)) else { return }
            let aim = goal ?? caret.minX
            let target = line + lines
            if target < 0 {
                move(to: 0, extending: shift, keepingGoal: true)
            } else if target >= layout.fragments.count {
                move(to: text.utf16.count, extending: shift, keepingGoal: true)
            } else {
                let found = place(CGPoint(x: aim, y: (CGFloat(target) + 0.5) * lineHeight), in: layout, host: host)
                move(to: Self.source(found, in: text, secure: secure), extending: shift, keepingGoal: true)
            }
            goal = aim
        }
        switch key {
        case "left":
            if !shift, !control, !selection.isEmpty { move(to: selection.lowerBound, extending: false); break }
            move(to: offset(control ? wordBefore(here) : before(here)), extending: shift)
        case "right":
            if !shift, !control, !selection.isEmpty { move(to: selection.upperBound, extending: false); break }
            move(to: offset(control ? wordAfter(here) : after(here)), extending: shift)
        case "up": vertically(by: -1)
        case "down": vertically(by: 1)
        case "pageup", "pagedown":
            let lines = max(1, Int(area.height / max(1, lineHeight)) - 1)
            vertically(by: key == "pageup" ? -lines : lines)
        case "home", "end":
            guard !control, let layout, let line = line() else {
                move(to: key == "home" ? 0 : text.utf16.count, extending: shift)
                break
            }
            let place = key == "home" ? layout.fragments[line].range.lowerBound : end(of: line, in: layout)
            move(to: Self.source(place, in: text, secure: secure), extending: shift)
        case "backspace", "delete":
            if !selection.isEmpty { return replace(selection, with: "", in: text) }
            let range = key == "backspace"
                ? offset(control ? wordBefore(here) : before(here))..<head
                : head..<offset(control ? wordAfter(here) : after(here))
            return range.isEmpty ? text : replace(range, with: "", in: text)
        case "a" where control: select(0..<text.utf16.count)
        case "c" where control, "x" where control:
            guard !selection.isEmpty, !secure else { return text }
            host.platformCommand("copy", String(text[text.utf16Index(selection.lowerBound)..<text.utf16Index(selection.upperBound)]))
            if key == "x" { return replace(selection, with: "", in: text) }
        case "z" where control:
            return (shift ? undo(text, from: &undone, to: &done) : undo(text, from: &done, to: &undone)) ?? text
        case "y" where control: return undo(text, from: &undone, to: &done) ?? text
        default: return nil
        }
        return text
    }

    private static func isWord(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }
}

// MARK: - The focused field's keys

extension Runtime {
    /// Whether the focused field is edited here: its host has no text field
    /// of its own to show.
    var editsFields: Bool { host.map { !$0.showsTextInput } ?? false }

    private var focusedField: TextFieldRegion? {
        guard let path = focusedFieldPath else { return nil }
        return textFieldRegions.last { $0.path == path }
    }

    func fieldEditor(_ path: String) -> FieldEditor {
        if let editor = fieldEditors[path] { return editor }
        let editor = FieldEditor()
        fieldEditors[path] = editor
        return editor
    }

    /// Text typed into the focused field, or pasted.
    public func insertText(_ words: String) {
        guard editsFields, let field = focusedField, !words.isEmpty else { return }
        edit(field) { editor, text in
            // One line has no line breaks in it.
            editor.insert(field.multiline ? words.replacingOccurrences(of: "\r\n", with: "\n")
                            : String(words.map { $0.isNewline ? " " : $0 }), into: text)
        }
    }

    /// A key pressed while a field is focused, by name ("left", "home",
    /// "backspace", "return", or a letter pressed with Control); false where
    /// it means nothing to a field.
    @discardableResult
    public func fieldKey(_ key: String, shift: Bool, control: Bool) -> Bool {
        guard editsFields, let host, let field = focusedField else { return false }
        switch key {
        case "return":
            // A TextEditor's text, a vertical field's with Shift held; a
            // vertical field's own Return submits and keeps it focused.
            if field.textEditor || (field.multiline && shift) {
                insertText("\n")
            } else if field.multiline {
                _ = submitVerticalField()
            } else {
                textSubmitted(endEditing: true)
            }
        case "escape": blurTextInput()
        case "tab":
            if field.textEditor, !shift { insertText("\t"); return true }
            let fields = textFieldRegions.filter(\.hittable)
            guard fields.count > 1, let at = fields.firstIndex(where: { $0.path == field.path }) else { return true }
            let next = fields[(at + (shift ? fields.count - 1 : 1)) % fields.count]
            focusTextField(next)
            fieldEditor(next.path).select(0..<next.get().utf16.count)
            reportSelection(next)
        case "v" where control:
            if let words = host.hostValue("pasteboard") { insertText(words) }
        default:
            var handled = true
            edit(field) { editor, text in
                let result = editor.key(key, shift: shift, control: control, text: text, host: host)
                handled = result != nil
                return result ?? text
            }
            return handled
        }
        return true
    }

    /// The text a field holds: the app's, or what was typed since the last
    /// frame where its binding still gives the text from before it. It may
    /// give the one the view was built with, and two keys can come before the
    /// next one is.
    private func held(_ field: TextFieldRegion) -> String {
        let text = field.get()
        if let typed, typed.path == field.path, typed.over.utf8.elementsEqual(text.utf8) { return typed.text }
        return text
    }

    private func edit(_ field: TextFieldRegion, _ change: (FieldEditor, String) -> String) {
        let editor = fieldEditor(field.path), text = held(field)
        if let document = field.document?.selection { editor.select(document) }
        let result = change(editor, text)
        if !result.utf8.elementsEqual(text.utf8) {
            typed = (field.path, result, over: field.get())
            textChanged(result)
        }
        reportSelection(field)
        setNeedsRender()
    }

    private func reportSelection(_ field: TextFieldRegion) {
        let editor = fieldEditor(field.path)
        field.document?.select(editor.selection, draggingStart: editor.head < editor.anchor)
        field.selectionSet?(editor.selection.lowerBound, editor.selection.upperBound)
    }

    // MARK: The mouse

    /// A press in a field this runtime edits: focused at once, the caret
    /// under the pointer; pressed twice, the word there. False where the
    /// press is something else's.
    func pressField(at point: CGPoint) -> Bool {
        guard editsFields, let host,
              let field = textFieldRegions.last(where: { $0.hittable && $0.rect.contains(point) }), field.document == nil else { return false }
        focusTextField(field)
        let editor = fieldEditor(field.path), text = held(field)
        let index = editor.index(at: point, in: text, host: host)
        let now = host.now()
        if let last = lastFieldPress, last.path == field.path, last.index == index, now - last.time < 0.4, !field.secure {
            editor.select(wordRange(in: text, at: index))
        } else {
            editor.select(index..<index)
            fieldDrag = (field.path, index)
        }
        lastFieldPress = (field.path, index, now)
        reportSelection(field)
        setNeedsRender()
        return true
    }

    /// The pointer moved with a field pressed: its text selected up to it.
    func dragField(to point: CGPoint) {
        guard let host, let drag = fieldDrag, let field = textFieldRegions.last(where: { $0.path == drag.path }) else { return }
        let editor = fieldEditor(field.path)
        let index = editor.index(at: point, in: held(field), host: host)
        guard index != editor.head else { return }
        editor.select(min(drag.anchor, index)..<max(drag.anchor, index), headFirst: index < drag.anchor)
        reportSelection(field)
        setNeedsRender()
    }

    /// A wheel over a TextEditor's text scrolls it, until its end.
    func scrollField(at point: CGPoint, by delta: CGFloat) -> Bool {
        guard editsFields, let field = textFieldRegions.last(where: { $0.hittable && $0.rect.contains(point) }),
              field.multiline, let editor = fieldEditors[field.path], editor.scroll(by: delta) else { return false }
        setNeedsRender()
        return true
    }
}

extension String {
    /// The text as it can be shown: a NUL has no glyph and no width, and ends
    /// a C string, so whatever follows it would be lost. The app's own text
    /// keeps its NULs.
    package var withoutNULs: String {
        guard utf8.contains(0) else { return self }
        return String(decoding: utf8.lazy.filter { $0 != 0 }, as: UTF8.self)
    }
}
