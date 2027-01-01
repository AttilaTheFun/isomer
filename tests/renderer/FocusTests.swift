// The keyboard's focus on any view: `.focusable()`, `.focused` and the
// `.onKeyPress` handlers around it, as SwiftUI has them on macOS 27: for a
// host that draws from the tree (its focus is the host's own, and it reports
// it), and where the runtime draws the page and moves the focus itself.

import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

private enum Part: Hashable { case name, wave, volume }

/// A player's waveform worked by the keyboard, beside a field.
private struct Player: View {
    @FocusState var part: Part?
    @State var hidden = false
    @State var name = ""
    let model: PlayerModel

    var body: some View {
        let _ = model.record(part)
        let _ = (model.move = { part = $0 })
        VStack(spacing: 0) {
            TextField("Name", text: $name).focused($part, equals: .name).frame(width: 100, height: 40)
            if !hidden {
                Color.blue.frame(width: 100, height: 40)
                    .onKeyPress { _ in model.heard.append("inside"); return .ignored }
                    .focusable()
                    .onKeyPress(.space) { model.heard.append("space"); return .handled }
                    .onKeyPress(.escape) { model.heard.append("escape"); hidden = true; return .handled }
                    .onKeyPress(phases: .all) { press in model.hear("wave", press) }
                    .focused($part, equals: .wave)
            }
            Color.red.frame(width: 100, height: 40)
                .focusable().focusEffectDisabled().focused($part, equals: .volume)
            Color.green.frame(width: 100, height: 40).focusable(false).onKeyPress { _ in model.heard.append("never"); return .handled }
        }
        .onKeyPress(phases: .all) { press in model.hear("around", press) }
    }
}

@MainActor
private final class PlayerModel {
    var heard: [String] = []
    var parts: [Part?] = []
    var move: (Part?) -> Void = { _ in }
    func record(_ part: Part?) { if parts.last != .some(part) { parts.append(part) } }
    func hear(_ who: String, _ press: KeyPress) -> KeyPress.Result {
        let phase = press.phase == .down ? "down" : press.phase == .up ? "up" : "repeat"
        heard.append("\(who) \(phase)\(press.modifiers.contains(.shift) ? " shift" : "")")
        return .ignored
    }
    func take() -> [String] { defer { heard = [] }; return heard }
}

private let unit = "\u{1F}"
private func key(_ character: String, _ mods: String = "d") -> String { "\(mods)\(unit)\(character)\(unit)\(character)" }

@MainActor
func checkFocus(_ mock: MockRenderer) {
    checkTreeFocus(mock)
    checkDrawnFocus(mock)
    checkNestedFocus(mock)
    checkWhoIsAsked(mock)
}

/// What a host that draws the tree is told, and what it reports.
@MainActor
private func checkTreeFocus(_ mock: MockRenderer) {
    let runtime = Runtime.shared, model = PlayerModel()
    runtime.installRootView { Player(model: model) }
    runtime.start(host: StubHost(), width: 390, height: 844)
    // As a renderer does: each frame's tree sent, with its handlers.
    let encoder = FlatTreeEncoder()
    var sent: [IsoFlat_Node] = []
    func settle() {
        var n = 0
        while runtime.wantsFrame && n < 20 { runtime.renderFrame(); n += 1 }
        sent = flatNodes(lastFlatTree(mock, encoder)) { param($0, "focusStop") != nil }
        runtime.installTreeHandlers(encoder.handlers)
    }
    func stops() -> [IsoFlat_Node] { sent }
    settle()
    expect(stops().map { param($0, "focusStop") } == ["ring", "1"], "two views can have the focus, one without a ring")
    guard let wave = stops().first, let keys = param(wave, "keys"), let told = param(wave, "focusId") else {
        return expect(false, "a focusable view tells its host where its keys and its focus go")
    }
    expect(param(wave, "focus") == "0" && param(wave, "keyUp") == "1", "not focused yet, and its releases are wanted")
    expect(param(stops()[1], "keys") != nil, "what is around it hears its keys")

    runtime.hostViewEvent(id: told, value: "1")
    settle()
    expect(model.parts.last == .wave && param(stops()[0], "focus") == "1", "focused by the host, the state says so")
    expect(runtime.keyPressEvent(id: keys, value: key(" ")), "Space is taken")
    expect(model.take() == ["around down", "wave down", "space"], "asked from the outside in, and none inside .focusable()")
    expect(!runtime.keyPressEvent(id: keys, value: key("\u{F703}", "ds")), "an arrow nobody takes is the host's")
    expect(!runtime.keyPressEvent(id: keys, value: key("\t")), "and so is Tab")
    expect(runtime.keyPressEvent(id: keys, value: key(" ", "rs")) && !runtime.keyPressEvent(id: keys, value: key(" ", "u")), "held, and let go")
    expect(model.take() == ["around down shift", "wave down shift", "around down", "wave down",
                            "around repeat shift", "wave repeat shift", "space", "around up", "wave up"], "each with its phase and modifiers")

    model.move(.volume)
    settle()
    expect(stops().map { param($0, "focus") } == ["0", "1"], "the app moves the focus")
    model.move(.wave)
    settle()
    runtime.hostViewEvent(id: told, value: "1")
    settle()
    expect(runtime.keyPressEvent(id: keys, value: key("\u{1B}")), "Escape is taken, and hides the view")
    settle()
    settle()
    _ = model.take()
    expect(stops().count == 1 && model.parts.last == .some(nil), "gone, the state names nothing: \(model.parts)")
    expect(!runtime.keyPressEvent(id: keys, value: key(" ")) && model.take() == [], "and its handlers hear nothing more")
}

/// The same where the runtime draws the page, as in Linux's window.
@MainActor
private func checkDrawnFocus(_ mock: MockRenderer) {
    let runtime = Runtime.shared, model = PlayerModel(), host = StubHost()
    (host.showsTextInput, host.hearsKeys) = (false, true)
    runtime.installRootView { Player(model: model).id("drawn") }
    runtime.start(host: host, width: 100, height: 160)
    func draw() {
        for _ in 0 ..< 3 {
            runtime.setNeedsRender()
            runtime.renderFrame()
            runtime.drawTree(root: mock.lastTree!)
        }
    }
    func press(_ y: Double) {
        runtime.pointerEvent(kind: 4, x: 50, y: y)
        runtime.pointerEvent(kind: 1, x: 50, y: y)
        stubHostNow += 1
        draw()
    }
    /// As the window sends a key: the handlers' first, then Tab or the field's.
    @discardableResult
    func send(_ character: String, _ mods: String = "d") -> Bool {
        defer { draw() }
        if runtime.focusedKeyPress(key(character, mods)) { return true }
        if character == "\t" { runtime.fieldKey("tab", shift: mods.contains("s"), control: false) }
        else if mods.hasPrefix("d") { runtime.insertText(character) }
        return false
    }
    draw()
    expect(!send(" ") && model.take() == [] && model.parts == [nil], "nothing has the focus at first")
    expect(!runtime.windowKeyPress(key("\t", "dc")) && !runtime.windowKeyPress(key("\t", "u")) && runtime.windowKeyPress(key("\t")),
           "Tab alone moves the focus")
    draw()
    expect(model.parts == [nil, .name] && !runtime.windowKeyPress(key("x")), "to the first, and a letter is its own")
    model.move(nil)
    draw()
    _ = model.take()
    model.parts = [nil]
    press(60)
    expect(model.parts == [nil, .wave], "a press on a view focuses it: \(model.parts)")
    expect(send(" ") && !send("\u{F702}", "ds"), "its handler takes Space, and leaves an arrow")
    expect(model.take() == ["around down", "wave down", "space", "around down shift", "wave down shift"], "as from a host")
    press(20)
    expect(model.parts == [nil, .wave, .name], "a field pressed takes the focus, in one step: \(model.parts)")
    send(" ")
    send("a")
    expect(model.take() == ["around down", "around down"], "a field's keys don't reach the view beside it")
    expect(runtime.fieldHasFocus, "and are typed")
    send("\t")
    expect(model.parts.last == .wave, "Tab goes on to the view: \(model.parts)")
    send("\t")
    expect(model.parts.last == .volume, "and the next")
    send("\t")
    expect(model.parts.last == .name && runtime.fieldHasFocus, "and around to the field")
    send("\t", "ds")
    expect(model.parts.last == .volume && !runtime.fieldHasFocus, "Shift-Tab goes back")
    _ = model.take()
    press(140)
    expect(model.parts.last == .volume, "a press on what can't be focused leaves it")
    model.move(.wave)
    draw()
    expect(send(" ") && model.take().last == "space", "focused by the app")
    model.move(.name)
    draw()
    expect(runtime.fieldHasFocus, "a field too")
    model.move(nil)
    draw()
    expect(!runtime.fieldHasFocus && !send(" ") && model.take() == [], "and nothing")
    model.move(.wave)
    draw()
    send("\u{1B}")
    _ = model.take()
    expect(model.parts.last == .some(nil) && !send(" ") && model.take() == [], "a view that is gone has no focus and hears nothing")
}

private struct Nested: View {
    @FocusState var inner: Bool
    @FocusState var outer: Bool
    let model: PlayerModel
    var body: some View {
        Color.blue.frame(width: 40, height: 40)
            .focusable().focused($inner).onKeyPress(phases: .all) { model.hear("inner", $0) }
            .padding(30)
            .focusable().focused($outer).onKeyPress(phases: .all) { model.hear("outer", $0) }
            .onChange(of: [inner, outer]) { _, now in model.heard.append("\(now)") }
    }
}

/// One focusable view in another: a press focuses the inner one, and the
/// outer one's handlers, around both, are asked first.
@MainActor
private func checkNestedFocus(_ mock: MockRenderer) {
    let runtime = Runtime.shared, model = PlayerModel(), host = StubHost()
    (host.showsTextInput, host.hearsKeys) = (false, true)
    runtime.installRootView { Nested(model: model) }
    runtime.start(host: host, width: 100, height: 100)
    func draw() {
        for _ in 0 ..< 3 {
            runtime.setNeedsRender()
            runtime.renderFrame()
            runtime.drawTree(root: mock.lastTree!)
        }
    }
    func press(_ at: Double) {
        runtime.pointerEvent(kind: 4, x: at, y: at)
        runtime.pointerEvent(kind: 1, x: at, y: at)
        draw()
    }
    draw()
    press(50)
    _ = runtime.focusedKeyPress(key("x"))
    expect(model.take() == ["[true, false]", "outer down", "inner down"], "the inner one, asked from the outside in")
    press(10)
    _ = runtime.focusedKeyPress(key("x"))
    expect(model.take() == ["[false, true]", "outer down"], "the outer one beside it")
}

/// A field and a view, each with handlers around it: `Asked.take` says who
/// takes what.
@MainActor
private final class Asked {
    var take: Set<String> = []
    var heard: [String] = []
    var move: (String?) -> Void = { _ in }
    func ask(_ who: String, _ press: KeyPress) -> KeyPress.Result {
        let phase = press.phase == .down ? "down" : press.phase == .up ? "up" : "repeat"
        heard.append("\(who) \(phase)")
        return take.contains("\(who) \(phase)") ? .handled : .ignored
    }
    func heardNow() -> [String] { defer { heard = [] }; return heard }
}

private struct Asking: View {
    @FocusState var on: String?
    @State var text = ""
    let asked: Asked
    var body: some View {
        let _ = (asked.move = { on = $0 })
        VStack(spacing: 0) {
            TextField("Text", text: $text).focused($on, equals: "field").frame(width: 100, height: 40)
                .onKeyPress(phases: .all) { asked.ask("field", $0) }
            Color.blue.frame(width: 100, height: 40).focusable().focused($on, equals: "view")
                .onKeyPress(phases: .all) { asked.ask("view", $0) }
            Text("typed \(text)")
        }
        .onKeyPress(phases: .all) { asked.ask("inner", $0) }
        .onKeyPress(phases: .all) { asked.ask("outer", $0) }
    }
}

/// Who is asked about a key, and about each of its phases, as on macOS 27:
/// the outermost handler first; one that takes the press says nothing about
/// the repeats and the release; and a key held while the focus moves goes on
/// with the view that has the focus now.
@MainActor
private func checkWhoIsAsked(_ mock: MockRenderer) {
    let runtime = Runtime.shared, asked = Asked(), host = StubHost()
    (host.showsTextInput, host.hearsKeys) = (false, true)
    runtime.installRootView { Asking(asked: asked) }
    runtime.start(host: host, width: 100, height: 160)
    func draw() {
        for _ in 0 ..< 3 {
            runtime.setNeedsRender()
            runtime.renderFrame()
            runtime.drawTree(root: mock.lastTree!)
        }
    }
    func move(_ to: String?) { asked.move(to); draw() }
    /// One key event as the window sends it, typed where nobody takes it.
    func send(_ phase: String, _ character: String = "x") -> [String] {
        if !runtime.focusedKeyPress(key(character, phase)), phase != "u" { runtime.insertText(character) }
        draw()
        return asked.heardNow()
    }
    func typed(_ text: String) -> Bool { countTexts(mock.lastTree!, "typed \(text)") == 1 }
    draw()
    move("field")
    expect(send("d") == ["outer down", "inner down", "field down"] && typed("x"), "all are asked about a field's key, which is then typed")
    asked.take = ["field down"]
    expect(send("d") == ["outer down", "inner down", "field down"] && typed("x"), "taken beside the field, it isn't typed")
    asked.take = ["outer down", "field down"]
    expect(send("d") == ["outer down"] && typed("x"), "taken at the outside, those further in aren't asked")

    move("view")
    asked.take = ["view down"]
    expect([send("d"), send("r"), send("u")] == [["outer down", "inner down", "view down"], ["outer repeat", "inner repeat", "view repeat"],
                                                ["outer up", "inner up", "view up"]], "a handler that takes the press is asked about the rest")
    asked.take = ["inner up"]
    expect([send("d"), send("u")] == [["outer down", "inner down", "view down"], ["outer up", "inner up"]], "one that takes only the release")

    asked.take = []
    _ = send("d")
    move("field")
    expect([send("r"), send("u")] == [["outer repeat", "inner repeat", "field repeat"], ["outer up", "inner up", "field up"]] && typed("xx"),
           "a key held while the focus moves goes on where the focus is")
    _ = send("d")
    move("view")
    expect([send("r"), send("u")] == [["outer repeat", "inner repeat", "view repeat"], ["outer up", "inner up", "view up"]], "and back")
    _ = send("d")
    move(nil)
    expect([send("r"), send("u")] == [[], []], "with nothing focused nobody hears the rest")
}
