// A field edited by the runtime itself, on a host with no text field of its
// own to show (Linux's window): its text is drawn while it is edited, and
// the keys, the mouse and the clipboard edit the binding's own text, however
// long it is.

import Combine
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

private var editorText = ""
private var fieldText = ""
private var secretText = ""
private var submits = 0
private var writes = 0

private struct EditedFields: View {
    var body: some View {
        VStack(spacing: 0) {
            TextEditor(text: Binding(get: { editorText }, set: { editorText = $0; writes += 1 }))
                .font(.system(size: 10)).frame(width: 116, height: 79)
            TextField("Name", text: Binding(get: { fieldText }, set: { fieldText = $0; writes += 1 }))
                .font(.system(size: 10)).frame(width: 116, height: 40)
                .onSubmit { submits += 1 }
            SecureField("Password", text: Binding(get: { secretText }, set: { secretText = $0 }))
                .font(.system(size: 10)).frame(width: 116, height: 40)
        }
    }
}

private var find = ""
private var selected = 0
private var opened = -1
private var heardKeys: [String] = []

/// A list walked by the arrow keys while its search field is typed in.
private struct FoundRows: View {
    var body: some View {
        VStack(spacing: 0) {
            TextField("Find", text: Binding(get: { find }, set: { find = $0 }))
                .font(.system(size: 10)).frame(width: 116, height: 40)
            Button("Row 3") { selected = 3 }.buttonStyle(.plain).frame(width: 116, height: 40)
            Color.clear.frame(width: 116, height: 40)
        }
        .onKeyPress(.downArrow) { selected += 1; return .handled }
        .onKeyPress(.return) { opened = selected; return .handled }
        .onKeyPress(.leftArrow) {
            guard find.isEmpty else { return .ignored }
            selected = 0
            return .handled
        }
        .onKeyPress(phases: .all) { press in
            heardKeys.append("\(press.phase.rawValue) \(press.key.character) \(press.characters) \(press.modifiers.rawValue)")
            return press.characters == "#" ? .handled : .ignored
        }
    }
}

/// A button that takes the focused field away: to the next page, under a
/// sheet, or out of the page.
private struct FieldLeft: View {
    let by: String
    @State private var path: [Int] = []
    @State private var sheet = false
    @State private var gone = false

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                if !gone {
                    TextField("Find", text: Binding(get: { find }, set: { find = $0 }))
                        .font(.system(size: 10)).frame(width: 300, height: 40)
                }
                Button("Leave") {
                    switch by {
                    case "page": path = [1]
                    case "sheet": sheet = true
                    default: gone = true
                    }
                }
                .buttonStyle(.plain).frame(width: 300, height: 40)
            }
            .navigationDestination(for: Int.self) { Text("Page \($0)") }
            .sheet(isPresented: $sheet) { Text("Sheet") }
        }
    }
}

/// The press leaves the field focused, so what the button does must end it:
/// Windows' field is a control over the page, gone when the host hears so.
@MainActor
func checkFieldsLeft() {
    for by in ["page", "sheet", "gone"] {
        let runtime = Runtime(), renderer = DrawnNavigationMockRenderer(), host = StubHost()
        host.showsTextInput = false
        var places: [String: CGPoint] = [:], ended = 0
        host.onTextCenter = { places[$0] = CGPoint(x: $1, y: $2) }
        host.onEndInput = { ended += 1 }
        find = ""
        Runtime.run(in: runtime) {
            Renderer.bind(renderer)
            runtime.installRootView { FieldLeft(by: by) }
            runtime.start(host: host, width: 390, height: 844)
            @MainActor func draw() {
                runtime.setNeedsRender()
                runtime.renderFrame()
                runtime.drawTree(root: renderer.lastTree!)
            }
            @MainActor func press(_ text: String) {
                guard let at = places[text] else { return expect(false, "\(by): \(text) is drawn: \(places.keys.sorted())") }
                runtime.pointerEvent(kind: 4, x: at.x, y: at.y)
                runtime.pointerEvent(kind: 1, x: at.x, y: at.y)
                stubHostNow += 1
                draw()
                stubHostNow += 1
                draw()
            }
            draw()
            press("Find")
            runtime.insertText("a")
            draw()
            expect(find == "a" && ended == 0, "\(by): typed in: \(find), \(ended)")
            press("Leave")
            runtime.insertText("b")
            expect(find == "a" && ended == 1, "\(by): editing ends and the host hears it: \(find), \(ended)")
            runtime.shutdown()
        }
    }
}

/// `.onKeyPress` where the runtime edits the field: its handlers are asked
/// first, and the field gets what they leave, as Linux's window sends it.
@MainActor
func checkFieldKeyPresses(_ mock: MockRenderer) {
    let runtime = Runtime.shared, host = StubHost()
    host.showsTextInput = false
    (find, selected, opened, heardKeys) = ("", 0, -1, [])
    runtime.installRootView { FoundRows() }
    runtime.start(host: host, width: 116, height: 120)
    func draw() {
        runtime.setNeedsRender()
        runtime.renderFrame()
        runtime.drawTree(root: mock.lastTree!)
    }
    func press(_ y: Double) {
        runtime.pointerEvent(kind: 4, x: 50, y: y)
        runtime.pointerEvent(kind: 1, x: 50, y: y)
        stubHostNow += 1
        draw()
    }
    /// A key as the window sends it: the handlers', else the field's.
    func key(_ character: String, _ name: String? = nil) {
        if !runtime.focusedKeyPress("d\u{1F}\(character)\u{1F}\(character)") {
            if let name { runtime.fieldKey(name, shift: false, control: false) } else { runtime.insertText(character) }
        }
        draw()
    }
    let down = "\u{F701}", left = "\u{F702}"
    draw()
    expect(!runtime.focusedKeyPress("d\u{1F}\(down)\u{1F}\(down)") && selected == 0, "no field focused, no key heard")
    press(20)
    for letter in ["a", "b"] { key(letter) }
    key(down, "down")
    key(down, "down")
    key("\r", "return")
    expect(find == "ab" && selected == 2 && opened == 2, "the arrows walk the list, Return opens: \(find) \(selected) \(opened)")
    key(left, "left")
    key("c")
    expect(find == "acb" && selected == 2, "a key left alone moves the caret, and Return kept the field focused: \(find)")
    key("#")
    expect(find == "acb", "a letter taken isn't typed: \(find)")
    heardKeys = []
    expect(!runtime.focusedKeyPress("rsc\u{1F}a\u{1F}\u{1}") && !runtime.focusedKeyPress("u\u{1F}a\u{1F}a"), "a repeat and a release")
    expect(heardKeys == ["2 a \u{1} 6", "4 a a 0"], "with their modifiers and characters: \(heardKeys.debugDescription)")
    find = ""
    draw()
    key(left, "left")
    expect(selected == 0, "Left in an empty field goes to the first row")
    press(60)
    expect(selected == 3, "a row pressed")
    key(down, "down")
    expect(selected == 4, "keeps the field focused, as Apple's do: \(selected)")
    press(100)
    key(down, "down")
    expect(selected == 4, "a press on nothing ends editing")
    runtime.textInputEnded()
}

@MainActor
func checkFieldEditor(_ mock: MockRenderer) {
    // A letter is 6 pt wide and a line 13 pt high: 100 pt of text a line (16
    // letters), 65 pt of lines (5) in the editor's box, 8 and 7 pt inside it.
    let runtime = Runtime.shared, host = StubHost()
    host.showsTextInput = false
    var drawn: [String] = [], carets: [CGRect] = []
    host.onVisibleText = { drawn.append($0) }
    host.onRect = { rect, _ in if rect.width == 1.5 { carets.append(rect) } }
    editorText = "one two\nthree"
    fieldText = ""
    secretText = ""
    runtime.installRootView { EditedFields() }
    runtime.start(host: host, width: 116, height: 159)
    func draw() -> [String] {
        drawn = []
        carets = []
        runtime.setNeedsRender()
        runtime.renderFrame()
        runtime.drawTree(root: mock.lastTree!)
        return drawn
    }
    func press(_ x: Double, _ y: Double, to: (Double, Double)? = nil) {
        runtime.pointerEvent(kind: 4, x: x, y: y)
        if let to { runtime.pointerEvent(kind: 2, x: to.0, y: to.1) }
        runtime.pointerEvent(kind: 1, x: to?.0 ?? x, y: to?.1 ?? y)
        stubHostNow += 1
    }
    func key(_ name: String, shift: Bool = false, control: Bool = false) { runtime.fieldKey(name, shift: shift, control: control) }

    expect(draw().contains("three") && carets.isEmpty, "a text not being edited is drawn, without a caret")
    // Between the t and the w of "two".
    press(8 + 30.5, 7 + 5)
    expect(draw().filter { ["one", "two", "three"].contains($0) } == ["one", "two", "three"],
           "a focused editor's text stays drawn: \(drawn)")
    expect(carets == [CGRect(x: 8 + 30, y: 7, width: 1.5, height: 13)], "the caret is where it was pressed: \(carets)")
    runtime.insertText("X")
    expect(editorText == "one tXwo\nthree", "typing goes in at the caret")
    key("return")
    expect(editorText == "one tX\nwo\nthree", "Return is a new line in a TextEditor")
    key("backspace")
    key("backspace")
    expect(editorText == "one two\nthree", "Backspace takes the letter before the caret")
    // A file's own line endings stay (utf8: "\r\n" is one character).
    let before = editorText
    editorText = "one\r\ntwo\r\nthree"
    press(8 + 80, 7 + 13 + 5)
    runtime.insertText("x")
    expect(editorText.utf8.elementsEqual("one\r\ntwox\r\nthree".utf8), "typing keeps CRLF line endings: \(editorText.debugDescription)")
    key("home")
    key("backspace")
    expect(editorText.utf8.elementsEqual("onetwox\r\nthree".utf8), "Backspace takes a CRLF whole: \(editorText.debugDescription)")
    editorText = before
    press(8 + 30.5, 7 + 5)
    key("down")
    runtime.insertText("!")
    expect(editorText == "one two\nthree!", "Down stops at the end of a shorter line")
    key("up")
    key("home")
    key("right", control: true)
    key("delete", control: true)
    expect(editorText == "one\nthree!", "Control moves and deletes by words")
    key("z", control: true)
    expect(editorText == "one two\nthree!", "Control-Z takes the last edit back")
    key("y", control: true)
    expect(editorText == "one\nthree!", "and Control-Y makes it again")

    // Selected by the mouse, by a double click and by the keys.
    press(8, 7 + 5, to: (8 + 12, 7 + 18))
    runtime.insertText("T")
    expect(editorText == "Tree!", "a drag over two lines selects them: \(editorText)")
    editorText = "alpha beta"
    _ = draw()
    press(8 + 40, 7 + 5)
    stubHostNow -= 0.9
    press(8 + 40, 7 + 5)
    key("c", control: true)
    expect(host.copied == "beta", "a double click selects a word: \(host.copied ?? "nothing")")
    key("x", control: true)
    expect(editorText == "alpha ", "Control-X takes it out")
    host.values["pasteboard"] = "a\r\nb"
    key("v", control: true)
    expect(editorText == "alpha a\nb", "Control-V puts the clipboard's text in")
    key("a", control: true)
    key("left")
    key("right", shift: true)
    runtime.insertText("👩‍👩‍👧")
    expect(editorText == "👩‍👩‍👧lpha a\nb", "Shift extends the selection")
    key("backspace")
    expect(editorText == "lpha a\nb", "a family of emoji goes as one letter")

    // A text longer than any buffer, scrolled to its caret.
    let long = (0..<2000).map { "line \($0)" }.joined(separator: "\n")
    editorText = long
    _ = draw()
    key("end", control: true)
    runtime.insertText("!")
    expect(editorText == long + "!", "a long text is whole after a key")
    expect(draw().contains("1999!") && !drawn.contains("0"), "and the view is scrolled to the caret: \(drawn)")
    let bottom = carets.first?.minY
    runtime.wheelEvent(x: 50, y: 40, deltaX: 0, deltaY: -13)
    expect(draw().contains("1994") && carets.first?.minY == bottom.map { $0 + 13 }, "a wheel scrolls it")

    // Texts around 1,023 bytes, where they were cut before 0.87.1, and far
    // above: of one-, two-, three- and four-byte letters, so that byte falls
    // inside one; in the editor and in one line.
    for letter in ["a", "é", "語", "🌐"] {
        for bytes in [1022, 1023, 1024, 1027, 200_000] {
            let count = bytes / letter.utf8.count
            let text = String(repeating: letter, count: count - 1) + "|"
            for one in [false, true] {
                // (A line of 200,000 bytes without a space in it is another test's.)
                if one, bytes > 5000 { continue }
                let value = one ? text : text.enumerated().map { $0.offset % 50 == 49 ? "\n" : String($0.element) }.joined()
                let name = "\(value.utf8.count) bytes of \(letter) in \(one ? "one line" : "the editor")"
                if one { fieldText = value } else { editorText = value }
                func now() -> String { one ? fieldText : editorText }
                key("escape")
                _ = draw()
                writes = 0
                press(20, one ? 79 + 20 : 20)
                _ = draw()
                for name in ["left", "down", "home", "end"] { key(name) }
                key("a", control: true)
                key("c", control: true)
                key("escape")
                _ = draw()
                expect(writes == 0 && now() == value, "\(name): untouched by being focused, moved in and copied")
                expect(host.copied == value, "\(name): copied whole")
                press(20, one ? 79 + 20 : 20)
                key("end", control: true)
                runtime.insertText("z")
                expect(now() == value + "z", "\(name): whole after a key")
                host.values["pasteboard"] = text
                key("v", control: true)
                expect(now() == value + "z" + text, "\(name): whole after a paste as long")
                key("z", control: true)
                key("z", control: true)
                expect(now() == value, "\(name): as it was, taken back")
            }
        }
    }

    // Over a megabyte, letters of two and four bytes over the old limit: one
    // key at its end changes nothing before it.
    let file = String(repeating: "a", count: 1019) + "é🌐é\n"
        + String(repeating: "    let name = \"é 🌐\" // a line of a file\n", count: 25_000)
    expect(file.utf8.count > 1_048_576, "the file is over a megabyte: \(file.utf8.count)")
    editorText = file
    key("escape")
    _ = draw()
    press(20, 20)
    key("end", control: true)
    runtime.insertText("z")
    expect(editorText.utf8.elementsEqual((file + "z").utf8), "a file over a megabyte is whole after a key")
    key("home", control: true)
    runtime.insertText("y")
    expect(editorText.utf8.elementsEqual(("y" + file + "z").utf8), "and after one at its start")

    // Undone up to where the app put a text of its own, not past it.
    press(20, 20)
    runtime.insertText("mine")
    editorText = "the app's"
    _ = draw()
    key("z", control: true)
    expect(editorText == "the app's", "Control-Z never brings back a text the app replaced")
    runtime.insertText("a")
    editorText = editorText.uppercased()
    _ = draw()
    runtime.insertText("b")
    key("z", control: true)
    expect(editorText == "THE APP'SA", "and takes back a letter typed after it: \(editorText)")

    // One line.
    fieldText = ""
    _ = draw()
    press(20, 79 + 20)
    expect(draw().contains("Name") && carets.count == 1, "an empty field being edited shows its placeholder and a caret")
    runtime.insertText("two\nlines")
    expect(fieldText == "two lines", "no line break gets into one line")
    fieldText = "changed by the app"
    _ = draw()
    runtime.insertText(".")
    expect(fieldText == "changed by the app.", "typing after the app changed the text adds to the new one")
    expect(draw().contains("app.") && carets.first.map { $0.minX > 100 && $0.maxX <= 109 } == true,
           "a line longer than its field is scrolled to the caret: \(carets)")
    key("return")
    expect(submits == 1 && !runtime.fieldKey("left", shift: false, control: false), "Return submits it")

    // A NUL stays in the text, and hides nothing after it: a host that hands
    // text on as a C string leaves it out of what it shows and copies.
    fieldText = "abc\0def"
    _ = draw()
    press(108, 79 + 20)
    key("end")
    runtime.insertText("z")
    expect(Array(fieldText.utf8) == Array("abc\0defz".utf8), "typing after a NUL keeps it: \(Array(fieldText.utf8))")
    expect(fieldText.withoutNULs == "abcdefz" && "\0".withoutNULs == "" && "\0é\0👍🏽\0".withoutNULs == "é👍🏽"
               && "one\ntwo".withoutNULs == "one\ntwo", "only the NULs are left out")

    // A password.
    press(20, 119 + 20)
    runtime.insertText("pass word")
    expect(draw().contains("\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}") && !drawn.contains("pass"),
           "a password is drawn as dots: \(drawn)")
    host.copied = nil
    key("a", control: true)
    key("c", control: true)
    expect(host.copied == nil, "and can't be copied")
    key("left", control: true)
    runtime.insertText("1")
    expect(secretText == "1pass word", "its words aren't told apart")
    key("tab")
    runtime.insertText("typed")
    expect(editorText == "typed", "Tab goes to the next field, its text selected")
    key("escape")
    expect(!runtime.fieldKey("left", shift: false, control: false), "Escape ends editing")

    // A host that shows a field of its own draws nothing here, as before.
    host.showsTextInput = true
    editorText = "own"
    _ = draw()
    runtime.pointerEvent(kind: 0, x: 20, y: 20)
    runtime.pointerEvent(kind: 1, x: 20, y: 20)
    expect(!draw().contains("own") && !runtime.fieldKey("left", shift: false, control: false),
           "a host with its own text field shows the text itself")
    runtime.textInputEnded()
}

private final class Draft: ObservableObject {
    @Published var text = "12"
    /// Takes digits alone.
    var digits = false
}

/// A field whose binding gives the text the view was built with.
private struct DraftField: View {
    @ObservedObject var draft: Draft
    var body: some View {
        let text = draft.text
        TextField("Width", text: Binding(get: { text }, set: { if !draft.digits || $0.allSatisfy(\.isNumber) { draft.text = $0 } }))
    }
}

/// Keys that come faster than frames: none is lost, and none of the app's
/// answers.
@MainActor
func checkKeysBetweenFrames(_ mock: MockRenderer) {
    let runtime = Runtime.shared, host = StubHost(), draft = Draft()
    host.showsTextInput = false
    runtime.installRootView { DraftField(draft: draft) }
    runtime.start(host: host, width: 116, height: 40)
    func draw() {
        runtime.setNeedsRender()
        runtime.renderFrame()
        runtime.drawTree(root: mock.lastTree!)
    }
    draw()
    runtime.pointerEvent(kind: 4, x: 50, y: 20)
    runtime.pointerEvent(kind: 1, x: 50, y: 20)
    draw()
    runtime.fieldKey("a", shift: false, control: true)
    for digit in ["1", "6", "0"] { runtime.insertText(digit) }
    expect(draft.text == "160", "three digits before a frame: \(draft.text)")
    runtime.fieldKey("backspace", shift: false, control: false)
    runtime.insertText("5")
    expect(draft.text == "165", "and a correction: \(draft.text)")
    draw()
    runtime.fieldKey("left", shift: false, control: false)
    runtime.insertText("7")
    draw()
    expect(draft.text == "1675", "where the caret was moved: \(draft.text)")
    draft.digits = true
    runtime.insertText("x")
    draw()
    expect(draft.text == "1675", "what the app refuses: \(draft.text)")
    runtime.fieldKey("end", shift: false, control: false)
    runtime.insertText("8")
    draw()
    expect(draft.text == "16758", "is gone at the next frame: \(draft.text)")
    // A shortcut, a letter and a key that deletes, all in one frame.
    draft.digits = false
    runtime.fieldKey("a", shift: false, control: true)
    runtime.fieldKey("x", shift: false, control: true)
    for letter in ["a", "b", "c"] { runtime.insertText(letter) }
    runtime.fieldKey("home", shift: false, control: false)
    runtime.fieldKey("delete", shift: false, control: false)
    runtime.insertText("d")
    expect(draft.text == "dbc", "a whole line of work before a frame: \(draft.text)")
    runtime.fieldKey("z", shift: false, control: true)
    draw()
    expect(draft.text != "dbc", "and taken back: \(draft.text)")
    runtime.textInputEnded()
}
