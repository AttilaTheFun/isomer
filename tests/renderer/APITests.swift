// Checks for SwiftUI API Isomer gained from the API audit
// (docs/swiftui_api_audit.md): each builds a screen with the mock renderer
// and asserts on the tree, the serialized form, or what a host event does.

import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

/// An embedded root chooses its own style even when the two roots
/// use identical navigation and rendering policies.
@MainActor
func checkComponentStyleBinding() {
    final class Drawing: TreeRenderer {
        let componentStyle: ComponentStyle
        init(_ style: ComponentStyle) { componentStyle = style }
        @MainActor func render(tree: RenderNode) {}
    }
    let first = Runtime(), second = Runtime()
    let initial = Renderer.current
    Runtime.run(in: first) {
        Renderer.bind(Drawing(.jetpackCompose))
        Runtime.run(in: second) {
            Renderer.bind(Drawing(.swiftUI))
            expect(Renderer.current.componentStyle == .swiftUI, "second root chooses SwiftUI")
        }
        expect(Renderer.current.componentStyle == .jetpackCompose, "nested root preserves Compose")
        Renderer.bind(Drawing(.swiftUI))
        expect(Renderer.current.componentStyle == .swiftUI, "style can change without changing the backend")
    }
    expect(Renderer.current === initial, "style binding is scoped to the drawing root")
    expect(ComponentStyle(rawValue: "swiftUI") == .swiftUI &&
           ComponentStyle(rawValue: "jetpackCompose") == .jetpackCompose &&
           ComponentStyle(rawValue: "unknown") == nil, "renderer launch styles")
}

/// The flat tree of the mock's last frame.
@MainActor
func lastFlatTree(_ mock: MockRenderer, _ encoder: FlatTreeEncoder = FlatTreeEncoder()) -> IsoFlat_Node {
    var buffer = ByteBuffer(bytes: encoder.encode(root: mock.lastTree!))
    return getRoot(byteBuffer: &buffer) as IsoFlat_Node
}

/// Every node of a flat tree that passes the test.
func flatNodes(_ node: IsoFlat_Node, where test: (IsoFlat_Node) -> Bool) -> [IsoFlat_Node] {
    var found: [IsoFlat_Node] = []
    func walk(_ n: IsoFlat_Node) {
        if test(n) { found.append(n) }
        for i in 0..<n.ch.count { walk(n.ch[i]) }
    }
    walk(node)
    return found
}

func param(_ node: IsoFlat_Node, _ key: String) -> String? {
    node.params.first { $0.key == key }?.value
}

// MARK: SecureField

nonisolated(unsafe) var password = ""

struct SecureScreen: View {
    var body: some View {
        Form {
            TextField("Name", text: .constant(""))
            SecureField("Password", text: Binding(get: { password }, set: { password = $0 }))
        }
    }
}

@MainActor
func checkSecureField(_ mock: MockRenderer) {
    Runtime.shared.installRootView { SecureScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let encoder = FlatTreeEncoder()
    let fields = flatNodes(lastFlatTree(mock, encoder)) { $0.kind == .textfield }
    expect(fields.count == 2, "both fields are text fields (got \(fields.count))")
    expect(fields.map { param($0, "secure") } == [nil, "1"], "only the SecureField is secure")
    Runtime.shared.installTreeHandlers(encoder.handlers)
    if let edit = fields.last?.edit { Runtime.shared.hostViewEvent(id: edit, value: "hunter2") }
    expect(password == "hunter2", "typing into the SecureField sets its binding (got \(password))")
}

// MARK: Disabled text fields

private struct DisabledFieldsScreen: View {
    var body: some View {
        VStack {
            Group {
                TextField("Name", text: .constant("Ada"))
                SecureField("Password", text: .constant("secret"))
                TextEditor(text: .constant("notes")).frame(height: 80)
            }
            .disabled(true)
            TextField("City", text: .constant("Paris")).disabled(false)
        }
    }
}

/// A disabled field shows its text, as SwiftUI's does, and takes no typing.
@MainActor
func checkDisabledFields(_ mock: MockRenderer) {
    Runtime.shared.installRootView { DisabledFieldsScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let fields = flatNodes(lastFlatTree(mock, FlatTreeEncoder())) { $0.kind == .textfield }
    expect(fields.map(\.v) == ["Ada", "secret", "notes", "Paris"], "disabled fields keep their text (got \(fields.map(\.v)))")
    expect(fields.map { param($0, "disabled") } == ["1", "1", "1", nil], "the host is told which are disabled")
    expect(fields.map { $0.edit == nil } == [true, true, true, false], "a disabled field takes no typing")
    expect(fields.map { param($0, "secure") } == [nil, "1", nil, nil], "the host is told which hides its text")
    expect(fields.allSatisfy { ($0.opacity ?? 1) == 1 }, "a disabled field's look is its host's to draw (got \(fields.map(\.opacity)))")
}

// MARK: .keyboardType

struct KeyboardScreen: View {
    var body: some View {
        Form {
            TextField("Name", text: .constant(""))
            TextField("Amount", text: .constant("")).keyboardType(.decimalPad)
            TextField("Plain", text: .constant("")).keyboardType(.default)
            SecureField("PIN", text: .constant("")).keyboardType(.numberPad)
            Section { TextField("Email", text: .constant("")) }.keyboardType(.emailAddress)
        }
    }
}

@MainActor
func checkKeyboardType(_ mock: MockRenderer) {
    Runtime.shared.installRootView { KeyboardScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let fields = flatNodes(lastFlatTree(mock, FlatTreeEncoder())) { $0.kind == .textfield }
    let keyboards = fields.map { param($0, "keyboard") }
    expect(keyboards == [nil, "decimalPad", nil, "numberPad", "emailAddress"],
           "each field asks for its own keyboard, a container's for those in it (got \(keyboards))")
    expect(UIKeyboardType.decimalPad.rawValue == 8 && UIKeyboardType(rawValue: 11) == .asciiCapableNumberPad,
           "the raw values are UIKit's")
}

// MARK: Slider's step

nonisolated(unsafe) var flowers = 0.0, rating = 1.0, uneven = 0.0

struct SliderScreen: View {
    var body: some View {
        VStack {
            Slider(value: Binding(get: { flowers }, set: { flowers = $0 }), in: 0 ... 2000)
            Slider(value: Binding(get: { rating }, set: { rating = $0 }), in: 1 ... 5, step: 1).tint(.orange)
            Slider(value: Binding(get: { uneven }, set: { uneven = $0 }), in: 0 ... 1, step: 0.3) { Text("Uneven") }
            Slider(value: .constant(3), in: 1 ... 5, step: 1).disabled(true)
        }
    }
}

@MainActor
func checkSliderStep(_ mock: MockRenderer) {
    Runtime.shared.installRootView { SliderScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let encoder = FlatTreeEncoder()
    let sliders = flatNodes(lastFlatTree(mock, encoder)) { $0.kind == .slider }
    expect(sliders.count == 4, "four sliders (got \(sliders.count))")
    guard sliders.count == 4 else { return }
    expect(sliders.map { param($0, "steps").flatMap(Double.init).map { ($0 * 100).rounded() / 100 } } == [nil, 4, 3.33, 4],
           "each says how many steps long it is")
    Runtime.shared.installTreeHandlers(encoder.handlers)
    func move(_ slider: Int, _ fraction: String) { Runtime.shared.hostViewEvent(id: sliders[slider].edit ?? "", value: fraction) }
    move(0, "0.0625")
    expect(flowers == 125, "a slider with no step takes any value (got \(flowers))")
    move(1, "0.6")
    expect(rating == 3, "one with a step takes the nearest whole step (got \(rating))")
    move(1, "1")
    expect(rating == 5, "up to the end (got \(rating))")
    move(2, "1")
    expect(abs(uneven - 0.9) < 1e-9, "or the last whole step in the range (got \(uneven))")
    expect((sliders[3].edit ?? "").isEmpty, "a disabled one takes none")
    expect(sliders.map { param($0, "disabled") } == [nil, nil, nil, "1"], "and says so")
    expect(sliders[3].opacity ?? 1 == 1, "for the host to draw it so: it isn't faded as well (got \(String(describing: sliders[3].opacity)))")
    expect(sliders.map { param($0, "tint") != nil } == [false, true, false, false], "a tint reaches its slider")
}

nonisolated(unsafe) var speed = 0.0, speedLog: [String] = []

struct SliderEditingScreen: View {
    var body: some View {
        Slider(value: Binding(get: { speed }, set: { speed = $0; speedLog.append("\($0)") }), in: 0 ... 10,
               onEditingChanged: { speedLog.append($0 ? "began" : "ended") })
    }
}

/// `onEditingChanged`, from a host's own slider and from the drawn one: true
/// before a drag's first value, false after its last.
@MainActor
func checkSliderEditing(_ mock: MockRenderer) {
    Runtime.shared.installRootView { SliderEditingScreen() }
    Runtime.shared.start(host: StubHost(), width: 200, height: 40)
    let encoder = FlatTreeEncoder()
    guard let slider = flatNodes(lastFlatTree(mock, encoder), where: { $0.kind == .slider }).first else {
        expect(false, "a slider")
        return
    }
    expect(param(slider, "editing") == "1", "the host is asked to say when an edit begins and ends")
    Runtime.shared.installTreeHandlers(encoder.handlers)
    speedLog = []
    for value in ["begin", "0.25", "0.5", "end"] { Runtime.shared.hostViewEvent(id: slider.edit ?? "", value: value) }
    expect(speedLog == ["began", "2.5", "5.0", "ended"], "a host's slider says so (got \(speedLog))")

    let drawn = Runtime()
    let decoder = FlatTreeDecoder { id, value in encoder.handlers[id]?(value) }
    let tree = decoder.decode(bytes: encoder.encode(root: mock.lastTree!))
    speedLog = []
    Runtime.run(in: drawn) {
        Renderer.bind(MockRenderer())
        drawn.start(host: StubHost(), width: 200, height: 40)
        drawn.drawTree(root: decoder.prepareForDrawing(tree))
        drawn.pointerEvent(kind: 0, x: 100, y: 20)
        drawn.pointerEvent(kind: 2, x: 150, y: 20)
        drawn.pointerEvent(kind: 1, x: 150, y: 20)
        drawn.pointerEvent(kind: 0, x: 50, y: 20)
        drawn.pointerEvent(kind: 3, x: 50, y: 20)
    }
    expect(speedLog.filter { !$0.contains(".") } == ["began", "ended", "began", "ended"], "the drawn one too, a cancelled one as well (got \(speedLog))")
    expect(speedLog.first == "began" && speedLog.last == "ended" && speedLog.count == 7, "with the values between (got \(speedLog))")

    // One nobody can move asks for nothing.
    Runtime.shared.installRootView { SliderEditingScreen().disabled(true) }
    Runtime.shared.start(host: StubHost(), width: 200, height: 40)
    let disabled = flatNodes(lastFlatTree(mock, FlatTreeEncoder())) { $0.kind == .slider }
    expect(disabled.count == 1 && param(disabled[0], "editing") == nil, "a disabled slider asks for nothing")
}

nonisolated(unsafe) var guests = 1, guestsLog: [String] = []

struct StepperEditingScreen: View {
    var body: some View {
        Stepper("Guests", value: Binding(get: { guests }, set: { guests = $0; guestsLog.append("\($0)") }), in: 1 ... 4,
                onEditingChanged: { guestsLog.append($0 ? "began" : "ended") })
    }
}

@MainActor
func checkStepperEditing(_ mock: MockRenderer) {
    Runtime.shared.installRootView { StepperEditingScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let encoder = FlatTreeEncoder()
    let buttons = flatNodes(lastFlatTree(mock, encoder)) { $0.tap != nil }
    Runtime.shared.installTreeHandlers(encoder.handlers)
    guestsLog = []
    Runtime.shared.hostViewEvent(id: buttons.last?.tap ?? "", value: "")
    expect(guestsLog == ["began", "2", "ended"], "each press of a stepper is an edit (got \(guestsLog))")
}

// MARK: .contentShape on a button

struct ContentShapeScreen: View {
    var body: some View {
        VStack {
            Button("Outside") {}.contentShape(Capsule())
            Button {} label: { Text("Label").padding().contentShape(RoundedRectangle(cornerRadius: 12)) }
            Button("Rectangle") {}.contentShape(Rectangle())
            Button("None") {}
        }
    }
}

@MainActor
func checkContentShape(_ mock: MockRenderer) {
    Runtime.shared.installRootView { ContentShapeScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let taps = flatNodes(lastFlatTree(mock)) { ($0.tap ?? "").isEmpty == false }
    expect(taps.count == 4, "four buttons (got \(taps.count))")
    expect(taps.map { param($0, "contentShape") } == ["capsule", "rr:12.0", nil, nil],
           "the shape on the button, from outside or its label; a rectangle is the bounds (got \(taps.map { param($0, "contentShape") ?? "-" }))")
}

// MARK: .clipped()

/// The edge is where the view was laid out, whatever moved its content.
@MainActor
func checkClipped(_ mock: MockRenderer) {
    let whole = CGRect(x: 0, y: 0, width: 300, height: 200), middle = CGRect(x: 100, y: 50, width: 100, height: 100)
    func clips(_ view: some View) -> (drawn: [CGRect], nodes: [IsoFlat_Node]) {
        Runtime.shared.installRootView { view.frame(width: 300, height: 200) }
        let host = StubHost()
        Runtime.shared.start(host: host, width: 300, height: 200)
        var drawn: [CGRect] = []
        host.onClip = { drawn.append($0) }
        Runtime.shared.drawTree(root: FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!)))
        return (drawn.filter { $0 != whole }, flatNodes(lastFlatTree(mock)) { param($0, "clip") == "1" })
    }
    let square = Color.blue.frame(width: 100, height: 100)
    for (name, result) in [
        ("a frame", clips(square.clipped())),
        ("a stack", clips(ZStack { square.scaleEffect(2) }.clipped())),
        ("a scaled view", clips(square.scaleEffect(2).clipped())),
        ("an offset view", clips(square.offset(x: 40, y: 10).clipped())),
        ("a turned view", clips(square.rotationEffect(.degrees(30)).clipped())),
    ] {
        expect(result.drawn == [middle], "\(name) is cut at its own edges (got \(result.drawn))")
        expect(result.nodes.count == 1 && param(result.nodes[0], "fx") == nil && (result.nodes.first?.offsetX ?? 0) == 0,
               "\(name)'s clip is on a node that doesn't move (\(result.nodes.count))")
    }
    let placed = clips(square.position(x: 20, y: 30).frame(width: 100, height: 100).clipped())
    expect(placed.drawn == [middle], "a positioned view is cut at the frame it was placed in (got \(placed.drawn))")
}

// MARK: A field's font

struct FieldFontScreen: View {
    var body: some View {
        VStack {
            TextField("Name", text: .constant(""))
            TextEditor(text: .constant("let x = 1"))
                .font(.system(size: 13, design: .monospaced))
        }
    }
}

@MainActor
func checkFieldAppFont(_ mock: MockRenderer) {
    Runtime.shared.installRootView { FieldFontScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let fields = flatNodes(lastFlatTree(mock)) { $0.kind == .textfield }
    expect(fields.count == 2, "a field and an editor (got \(fields.count))")
    expect(fields.map { param($0, "appFont") } == [nil, "1"], "only the editor's font is the app's")
    expect(param(fields[1], "mono") == "1" && fields[1].size == 13, "the editor's font is 13-point monospaced (got \(String(describing: fields[1].size)))")
}

/// A Metal host receives the same field traits and event routes as a
/// component host, including when the feature runs in another runtime.
@MainActor
func checkDecodedFields(_ mock: MockRenderer) {
    var submitted = 0
    Runtime.shared.installRootView {
        VStack {
            SecureField("Key", text: .constant("")).onSubmit { submitted += 1 }
            TextField("Message", text: .constant(""), axis: .vertical).lineLimit(2 ... 4)
            TextEditor(text: .constant("let x = 1")).font(.system(size: 13, design: .monospaced))
        }
    }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let source = FlatTreeEncoder()
    let decoder = FlatTreeDecoder { id, value in source.handlers[id]?(value) }
    let tree = decoder.applyPatch(bytes: source.encodePatch(root: mock.lastTree!), to: nil)
    let host = FlatTreeEncoder()
    var buffer = ByteBuffer(bytes: host.encode(root: tree))
    let fields = flatNodes(getRoot(byteBuffer: &buffer) as IsoFlat_Node) { $0.kind == .textfield }
    guard fields.count == 3 else {
        expect(false, "all three fields survived decoding")
        return
    }
    expect(fields.map { param($0, "secure") } == ["1", nil, nil], "only the first field masks its text")
    expect(param(fields[1], "axis") == "v" && param(fields[1], "minLines") == "2"
        && param(fields[1], "maxLines") == "4", "the message keeps its vertical line range")
    expect(param(fields[2], "editor") == "1" && param(fields[2], "mono") == "1",
           "the editor keeps its multiline and monospaced traits")
    if let id = param(fields[0], "submit") { host.handlers[id]?("") }
    expect(submitted == 1, "Return on a decoded field reaches the original submit action once")
}

@MainActor
func checkDrawnInput(_ mock: MockRenderer) {
    let host = StubHost()
    var observed: [String] = []
    host.onInput = { secure, multiline, mono in
        observed.append("\(secure)/\(multiline)/\(mono)")
    }
    var events: [String] = []
    host.onEndInput = { events.append("end") }
    let runtime = Runtime.shared
    runtime.installRootView {
        VStack(spacing: 0) {
            SecureField("Key", text: .constant("example")).onSubmit { events.append("submit") }
            TextEditor(text: .constant("code")).font(.system(size: 13, design: .monospaced))
        }
    }
    runtime.start(host: host, width: 200, height: 160)
    let source = FlatTreeEncoder()
    let decoder = FlatTreeDecoder { id, value in source.handlers[id]?(value) }
    let tree = decoder.applyPatch(bytes: source.encodePatch(root: mock.lastTree!), to: nil)
    runtime.drawTree(root: tree)
    func tap(_ y: Double) {
        runtime.pointerEvent(kind: 0, x: 50, y: y)
        runtime.pointerEvent(kind: 1, x: 50, y: y)
    }
    tap(15)
    tap(100)
    expect(events == ["end"], "moving focus never submits the old field")
    tap(15)
    events.removeAll()
    runtime.textSubmitted()
    expect(events == ["submit"], "desktop Return keeps the editor focused")
    runtime.textSubmitted(endEditing: true)
    runtime.textSubmitted()
    expect(events == ["submit", "submit", "end"], "Done submits before ending focus and a stale Return does nothing")
    expect(observed == ["true/false/false", "false/true/true", "true/false/false"],
           "secure and multiline traits follow focus (\(observed))")

    runtime.installRootView {
        VStack(spacing: 0) {
            TextField("Send", text: .constant("a"), axis: .vertical)
                .onSubmit { events.append("send") }.frame(height: 40)
            TextField("Message", text: .constant("b"), axis: .vertical).frame(height: 40)
            TextEditor(text: .constant("notes")).frame(height: 80)
        }
    }
    runtime.start(host: host, width: 200, height: 160)
    let fields = FlatTreeEncoder()
    let reader = FlatTreeDecoder { id, value in fields.handlers[id]?(value) }
    runtime.drawTree(root: reader.applyPatch(bytes: fields.encodePatch(root: mock.lastTree!), to: nil))
    tap(20)
    events.removeAll()
    let handled = runtime.submitVerticalField()
    expect(handled && events == ["send"], "vertical Return submits once and keeps focus")
    tap(60)
    events.removeAll()
    let consumed = runtime.submitVerticalField()
    expect(consumed && events.isEmpty, "a vertical field without a handler consumes Return")
    tap(120)
    let inserted = !runtime.submitVerticalField()
    expect(inserted, "TextEditor leaves newline insertion to its host")
    runtime.textInputEnded()
}

// MARK: TextField(_:text:selection:)

nonisolated(unsafe) var composerText = ""
nonisolated(unsafe) var composerSelection: Any?
/// What the app does as an edit is set (a completion).
nonisolated(unsafe) var composerEdited: (() -> Void)?

@available(macOS 15.0, *)
struct SelectionScreen: View {
    var body: some View {
        TextField("Message", text: Binding(get: { composerText }, set: { composerText = $0; composerEdited?() }),
                  selection: Binding(get: { composerSelection as? TextSelection }, set: { composerSelection = $0 }))
    }
}

/// The selection as UTF-16 offsets, for comparing.
@available(macOS 15.0, *)
func selectionOffsets() -> String {
    guard let selection = composerSelection as? TextSelection, case .selection(let range) = selection.indices else { return "none" }
    guard range.upperBound <= composerText.endIndex else { return "past the end" }
    return "\(range.lowerBound.utf16Offset(in: composerText)),\(range.upperBound.utf16Offset(in: composerText))"
}

@MainActor
func checkTextFieldSelection(_ mock: MockRenderer) {
    guard #available(macOS 15.0, *) else { return }
    composerText = "/go"
    composerSelection = nil
    Runtime.shared.fieldSelections = [:]
    Runtime.shared.installRootView { SelectionScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let encoder = FlatTreeEncoder()
    func field() -> IsoFlat_Node? {
        var buffer = ByteBuffer(bytes: encoder.encode(root: mock.lastTree!))
        Runtime.shared.installTreeHandlers(encoder.handlers)
        return flatNodes(getRoot(byteBuffer: &buffer) as IsoFlat_Node) { $0.kind == .textfield }.first
    }
    func frame() {
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
    }
    func report(_ value: String) {
        guard let id = field().flatMap({ param($0, "selId") }) else { return }
        Runtime.shared.hostViewEvent(id: id, value: value)
        frame()
    }
    expect(field().flatMap { param($0, "selId") } != nil, "a field with a selection binding says where to report it")
    expect(field().flatMap { param($0, "sel") } == nil, "and asks for none until the app sets one")

    report("1,3")
    expect(selectionOffsets() == "1,3", "a report sets the binding (\(selectionOffsets()))")
    expect(field().flatMap { param($0, "sel") } == nil, "and is not sent back as a request")

    // A completion: the command and a space, the insertion point after them.
    composerText = "/goal "
    composerSelection = TextSelection(insertionPoint: composerText.endIndex)
    frame()
    expect(field().flatMap { param($0, "sel") } == "6,6,1", "the app's selection is request 1 (\(field().flatMap { param($0, "sel") } ?? "none"))")

    report("6,6")
    expect(field().flatMap { param($0, "sel") } == "6,6,1", "the host showing it asks for nothing new")
    report("2,2")
    expect(selectionOffsets() == "2,2", "the person moving the caret sets the binding")
    expect(field().flatMap { param($0, "sel") } == "6,6,1", "and is no new request (an old one isn't shown again)")

    composerSelection = TextSelection(insertionPoint: composerText.endIndex)
    frame()
    expect(field().flatMap { param($0, "sel") } == "6,6,2", "the same selection asked for again is a new request")

    // An input method's edit that keeps the caret's offset: the host has
    // nothing new to report, and the old text's index is inside a character
    // of the new one.
    func edit(_ value: String) {
        guard let id = field()?.edit else { return }
        Runtime.shared.hostViewEvent(id: id, value: value)
        frame()
    }
    edit("にほn")
    report("3,3")
    edit("にほん")
    expect(selectionOffsets() == "3,3", "an edit that keeps the offset keeps the caret (\(selectionOffsets()))")
    expect(field().flatMap { param($0, "sel") } == "6,6,2", "and is not a request for the host to move it")
    edit("日本")
    expect(selectionOffsets() == "2,2", "a shorter text holds the caret at its end (\(selectionOffsets()))")
    expect(field().flatMap { param($0, "sel") } == "6,6,2", "which is no request either")
    report("1,2")
    edit("é本")
    expect(selectionOffsets() == "1,2", "both ends of a selection stay where the host has them (\(selectionOffsets()))")

    // The insertion point the app asked for, shown without a report.
    composerSelection = TextSelection(insertionPoint: composerText.startIndex)
    frame()
    expect(field().flatMap { param($0, "sel") } == "0,0,3", "the app asks for the start")
    composerSelection = TextSelection(insertionPoint: composerText.index(after: composerText.startIndex))
    frame()
    expect(field().flatMap { param($0, "sel") } == "1,1,4", "then for after the first character")
    edit("e本")
    expect(selectionOffsets() == "1,1", "an edit after a request keeps the place asked for (\(selectionOffsets()))")
    expect(field().flatMap { param($0, "sel") } == "1,1,4", "and asks for nothing new")

    // A completion the app makes while the edit is being set wins.
    report("1,1")
    composerEdited = {
        composerText = "/goal "
        composerSelection = TextSelection(insertionPoint: composerText.endIndex)
    }
    edit("/g")
    composerEdited = nil
    expect(selectionOffsets() == "6,6", "a selection set during the edit stays (\(selectionOffsets()))")
    expect(field().flatMap { param($0, "sel") } == "6,6,5", "and is a request")

    // A host that reports nothing: the binding follows the end as it types.
    Runtime.shared.fieldSelections = [:]
    composerSelection = nil
    Runtime.shared.installRootView { SelectionScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    if let edit = field()?.edit { Runtime.shared.hostViewEvent(id: edit, value: "/goal x") }
    frame()
    expect(selectionOffsets() == "7,7", "without reports the caret follows the text's end (\(selectionOffsets()))")
    expect(field().flatMap { param($0, "sel") } == nil, "which is not a request")

    // A multiline selection spans an emoji and a newline. Offsets on the
    // wire count UTF-16 units, not bytes or extended grapheme clusters.
    Runtime.shared.fieldSelections = [:]
    composerSelection = nil
    composerText = "a🌐\ne\u{301}z"
    Runtime.shared.installRootView {
        TextEditor(text: Binding(get: { composerText }, set: { composerText = $0 }),
                   selection: Binding(get: { composerSelection as? TextSelection }, set: { composerSelection = $0 }))
    }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    report("1,4")
    expect(selectionOffsets() == "1,4", "editor selection crosses a newline")
    expect(field().flatMap { param($0, "sel") } == nil, "no echo of the editor's selection")
    composerSelection = TextSelection(insertionPoint: composerText.index(before: composerText.endIndex))
    frame()
    expect(field().flatMap { param($0, "sel") } == "6,6,1", "caret follows the composed character")
    report("6,6")
    expect(field().flatMap { param($0, "sel") } == "6,6,1", "acknowledging a caret move sends no new request")

    let drawn = StubHost()
    var requests: [String] = []
    drawn.onSelection = { requests.append("\($0)|\($1),\($2)") }
    let runtime = Runtime.shared
    let source = FlatTreeEncoder()
    let reader = FlatTreeDecoder { id, value in source.handlers[id]?(value) }
    runtime.start(host: drawn, width: 390, height: 844)
    var tree = reader.applyPatch(bytes: source.encodePatch(root: mock.lastTree!), to: nil)
    runtime.drawTree(root: tree)
    expect(requests.isEmpty, "inactive editor cannot move the system caret")
    runtime.pointerEvent(kind: 0, x: 20, y: 24)
    runtime.pointerEvent(kind: 1, x: 20, y: 24)
    expect(requests == [composerText + "|6,6"], "focus applies the editor request once")
    runtime.textSelectionChanged(start: 4, end: 1)
    expect(selectionOffsets() == "1,4", "decoded editor reports a backwards selection in document order")
    runtime.drawTree(root: tree)
    expect(requests.count == 1, "redraw preserves a native selection")
    // A composing edit can change Swift indices without changing the
    // native selection. The host then has no movement to report.
    runtime.textChanged("にほn")
    runtime.textSelectionChanged(start: 3, end: 3)
    runtime.textChanged("にほん")
    expect(selectionOffsets() == "3,3", "an editor can replace marked text without a caret report")
    frame()
    tree = reader.applyPatch(bytes: source.encodePatch(root: mock.lastTree!), to: tree)
    runtime.drawTree(root: tree)
    expect(requests.count == 1, "replacing marked text never asks the IME to move")
    composerText = "completion 🌐"
    composerSelection = TextSelection(insertionPoint: composerText.endIndex)
    frame()
    tree = reader.applyPatch(bytes: source.encodePatch(root: mock.lastTree!), to: tree)
    runtime.drawTree(root: tree)
    expect(requests.count == 2 && requests.last == composerText + "|13,13", "completion and caret cross the patch together")
    runtime.textInputEnded()
    runtime.textSelectionChanged(start: 0, end: 0)
    expect(selectionOffsets() == "13,13", "a late selection after blur has no recipient")
}

// MARK: sheet(item:onDismiss:)

struct SheetItem: Identifiable { let id: Int }
nonisolated(unsafe) var sheetItem: SheetItem? = nil
nonisolated(unsafe) var sheetDismissals = 0

struct ItemSheetScreen: View {
    var body: some View {
        Text("Home")
            .sheet(item: Binding(get: { sheetItem }, set: { sheetItem = $0 }), onDismiss: { sheetDismissals += 1 }) { item in
                Text("Item \(item.id)")
            }
    }
}

@MainActor
func checkItemSheet(_ mock: MockRenderer) {
    sheetItem = nil
    sheetDismissals = 0
    Runtime.shared.installRootView { ItemSheetScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    expect(!findTextInTree(mock.lastTree!, "Item 7"), "no item, no sheet")
    sheetItem = SheetItem(id: 7)
    Runtime.shared.setNeedsRender(); Runtime.shared.renderFrame()
    expect(findTextInTree(mock.lastTree!, "Item 7"), "the sheet shows the item's content")
    expect(sheetDismissals == 0, "onDismiss waits for the dismissal")
    sheetItem = nil
    Runtime.shared.setNeedsRender(); Runtime.shared.renderFrame()
    Runtime.shared.setNeedsRender(); Runtime.shared.renderFrame()
    expect(!findTextInTree(mock.lastTree!, "Item 7"), "clearing the item dismisses the sheet")
    expect(sheetDismissals == 1, "onDismiss runs once when the sheet goes (got \(sheetDismissals))")
}

// MARK: ForEach($items), onDelete

struct Pet: Identifiable { let id: Int; var name: String }
nonisolated(unsafe) var pets = [Pet(id: 1, name: "Ada"), Pet(id: 2, name: "Bo"), Pet(id: 3, name: "Cy")]

struct PetsScreen: View {
    var body: some View {
        List {
            ForEach(Binding(get: { pets }, set: { pets = $0 })) { $pet in
                TextField("Name", text: $pet.name)
            }
            .onDelete { offsets in pets.remove(atOffsets: offsets) }
        }
    }
}

@MainActor
func checkBindingForEach(_ mock: MockRenderer) {
    pets = [Pet(id: 1, name: "Ada"), Pet(id: 2, name: "Bo"), Pet(id: 3, name: "Cy")]
    Runtime.shared.installRootView { PetsScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let encoder = FlatTreeEncoder()
    let tree = lastFlatTree(mock, encoder)
    let fields = flatNodes(tree) { $0.kind == .textfield }
    expect(fields.map { $0.v ?? "" } == ["Ada", "Bo", "Cy"], "each row's field shows its element (got \(fields.map { $0.v ?? "" }))")
    Runtime.shared.installTreeHandlers(encoder.handlers)
    if fields.count == 3, let edit = fields[1].edit { Runtime.shared.hostViewEvent(id: edit, value: "Bea") }
    expect(pets.map(\.name) == ["Ada", "Bea", "Cy"], "editing a row's field edits its element (got \(pets.map(\.name)))")
    // `.onDelete`: each row offers Delete as its trailing swipe.
    let swipes = flatNodes(tree) { param($0, "swipeTrailing") != nil }
    expect(swipes.count == 3, "each row can be swiped to delete (got \(swipes.count))")
    if let first = swipes.first, let id = param(first, "swipe") {
        Runtime.shared.hostViewEvent(id: id, value: "0")
    }
    expect(pets.map(\.id) == [2, 3], "a row's Delete removes its element (got \(pets.map(\.id)))")
}

// MARK: Row traits under an app's own modifier (visor's SidebarRow)

nonisolated(unsafe) var sidebarSelection: Int? = 2

struct HighlightRow: ViewModifier {
    let selected: Bool
    func body(content: Content) -> some View {
        content
            .foregroundStyle(selected ? Color.white : Color.primary)
            .listRowInsets(.horizontal, 24)
            .listRowBackground(ZStack {
                Color(white: 0.96)
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Color.accentColor : Color.clear)
                    .padding(.horizontal, 12)
            })
    }
}

struct HighlightScreen: View {
    var body: some View {
        List(selection: Binding(get: { sidebarSelection }, set: { sidebarSelection = $0 })) {
            ForEach(1..<4, id: \.self) { index in
                Text("Row \(index)").tag(index).modifier(HighlightRow(selected: sidebarSelection == index))
            }
        }
    }
}

@MainActor
func checkRowTraitsInModifier(_ mock: MockRenderer) {
    sidebarSelection = 2
    Runtime.shared.installRootView { HighlightScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let encoder = FlatTreeEncoder()
    let tree = lastFlatTree(mock, encoder)
    let rows = flatNodes(tree) { param($0, "cell") == "row" }
    expect(rows.count == 3, "three rows (got \(rows.count))")
    expect(rows.allSatisfy { param($0, "rowOwnBg") == "1" }, "each row draws its own background")
    expect(rows.allSatisfy { param($0, "rowInsets") == "-,24,-,24" },
           "the horizontal insets are the row's, top and bottom the list's (got \(rows.map { param($0, "rowInsets") ?? "nil" }))")
    expect(rows.map { param($0, "selected") } == [nil, "1", nil], "the tag under the modifier selects the row")
    // A tap selects through the tag under the modifier.
    Runtime.shared.installTreeHandlers(encoder.handlers)
    if let tap = rows.first?.tap { Runtime.shared.hostViewEvent(id: tap, value: "") }
    expect(sidebarSelection == 1, "tapping a row selects its tag (got \(String(describing: sidebarSelection)))")
}

// MARK: Environment

nonisolated(unsafe) var seenPresented: [Bool] = []
nonisolated(unsafe) var seenSearching: [Bool] = []
nonisolated(unsafe) var query = ""

struct EnvironmentProbe: View {
    @Environment(\.isPresented) var isPresented
    @Environment(\.isSearching) var isSearching
    let record: (Bool, Bool) -> Void
    var body: some View {
        record(isPresented, isSearching)
        return Text("Probe")
    }
}

struct EnvironmentScreen: View {
    var body: some View {
        NavigationStack {
            EnvironmentProbe { _, searching in seenSearching.append(searching) }
                .searchable(text: Binding(get: { query }, set: { query = $0 }))
                .sheet(isPresented: .constant(true)) {
                    EnvironmentProbe { presented, _ in seenPresented.append(presented) }
                }
        }
    }
}

@MainActor
func checkEnvironmentValues(_ mock: MockRenderer) {
    seenPresented = []; seenSearching = []; query = ""
    Runtime.shared.installRootView { EnvironmentScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    expect(seenPresented.last == true, "\\.isPresented is true in a sheet's content")
    expect(seenSearching.last == false, "\\.isSearching is false with no query")
    query = "a"
    Runtime.shared.setNeedsRender(); Runtime.shared.renderFrame()
    expect(seenSearching.last == true, "\\.isSearching is true with a query")
}

// MARK: Host modifiers, paths, fonts

struct HalfDisc: Shape {
    // (Isomer's geometry types: Foundation's share the names.)
    func path(in rect: SwiftUI.CGRect) -> Path {
        var path = Path()
        path.addArc(center: SwiftUI.CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2,
                    startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
        path.addQuadCurve(to: SwiftUI.CGPoint(x: rect.maxX, y: rect.midY), control: SwiftUI.CGPoint(x: rect.midX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

struct HostModifierScreen: View {
    var body: some View {
        ZStack {
            Text("Over").zIndex(1)
            Text("Through").allowsHitTesting(false)
            Text("Soft").blur(radius: 2).help("A tip")
            Button("New") {}.keyboardShortcut("n")
            HalfDisc().fill(Color.blue)
            Ellipse().stroke(lineWidth: 2)
            VStack { Text("Slanted") }.italic().fontDesign(.serif)
            Text("Named").font(.custom("Avenir", size: 14))
        }
    }
}

@MainActor
func checkHostModifiers(_ mock: MockRenderer) {
    Runtime.shared.installRootView { HostModifierScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let tree = lastFlatTree(mock)
    func has(_ key: String, _ value: String) -> Bool { !flatNodes(tree) { param($0, key) == value }.isEmpty }
    expect(has("z", "1"), "zIndex rides its view")
    expect(has("nohit", "1"), "allowsHitTesting(false) rides its view")
    expect(has("blur", "2.0") && has("help", "A tip"), "blur and help ride their view")
    expect(has("shortcut", "cmd+n"), "a keyboard shortcut is named for the hosts")
    let paths = flatNodes(tree) { param($0, "path") != nil }.compactMap { param($0, "path") }
    let arc = paths.first { $0.split(separator: " ").filter { $0 == "L" }.count > 40 }
    expect(arc != nil, "an arc and a curve are drawn as runs of lines (got \(paths.map { $0.prefix(40) }))")
    expect(paths.contains { $0.hasPrefix("E 0 0 1 1") }, "an Ellipse is the ellipse in its frame")
    let slanted = flatNodes(tree) { $0.kind == .text && $0.v == "Slanted" }.first
    expect(slanted.map { param($0, "design") == "serif" && (param($0, "runs") ?? "").contains("i") } == true,
           ".italic() and .fontDesign on a container reach its text")
    expect(has("family", "Avenir"), "Font.custom names its typeface")

    let bytes = FlatTreeEncoder().encode(root: mock.lastTree!)
    let decoded = FlatTreeDecoder { _, _ in }.decode(bytes: bytes)
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: decoded))
    let again = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    expect(flatNodes(again) { $0.v == "Slanted" && param($0, "design") == "serif" }.count == 1,
           "decoded text keeps its serif design")
    expect(flatNodes(again) { $0.v == "Named" && param($0, "family") == "Avenir" }.count == 1,
           "decoded text keeps its named family")
}

// MARK: A disabled button

nonisolated(unsafe) var disabledPresses = 0

struct DisabledButtonScreen: View {
    var body: some View {
        Form {
            Button("Connect") { disabledPresses += 1 }.disabled(true)
        }
    }
}

@MainActor
func checkDisabledButton(_ mock: MockRenderer) {
    disabledPresses = 0
    Runtime.shared.installRootView { DisabledButtonScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let encoder = FlatTreeEncoder()
    let tree = lastFlatTree(mock, encoder)
    Runtime.shared.installTreeHandlers(encoder.handlers)
    for node in flatNodes(tree, where: { $0.tap != nil }) { Runtime.shared.hostViewEvent(id: node.tap!, value: "") }
    expect(disabledPresses == 0, "a disabled button does nothing when pressed (pressed \(disabledPresses))")
    expect(!flatNodes(tree) { param($0, "disabled") == "1" }.isEmpty, "a disabled button says so to the host")
}

/// An app's style that makes its button from a Button of its own, as Apple's
/// documentation does: that one is drawn by the style around, not by the
/// same style again, without end.
@MainActor
func checkButtonInItsOwnStyle(_ mock: MockRenderer) {
    struct Framed: PrimitiveButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack {
                Text("framed")
                Button { configuration.trigger() } label: { configuration.label }
            }
        }
    }
    struct Bold: PrimitiveButtonStyle {
        func makeBody(configuration: Configuration) -> some View { Button(configuration).bold() }
    }
    struct Screen: View {
        @State private var presses = 0
        var body: some View {
            VStack {
                Button("Alone \(presses)") { presses += 1 }.buttonStyle(Framed())
                Button("Inside") { presses += 1 }.buttonStyle(Framed()).buttonStyle(.bordered)
                Button("Twice") { presses += 1 }.buttonStyle(Framed()).buttonStyle(Framed())
                Button("Bold", role: .destructive) { presses += 1 }.buttonStyle(Bold())
                Button("After") { presses += 1 }.buttonStyle(.bordered)
            }
        }
    }
    Runtime.shared.installRootView { Screen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    func frame() -> HostFrame { HostFrame(mock.lastTree!) }
    expect(countFlatTexts(frame().root, "framed") == 4, "a style draws each button once, and twice where it is set twice")
    let bordered = flatNodes(frame().root) { param($0, "button") == "bordered" }
    expect(bordered.count == 2 && findText(bordered[0], "Inside") && findText(bordered[1], "After"),
           "the button in a style takes the style around it, and the next button has its own")
    expect(frame().tap("Inside") && findText(frame().root, "Alone 1"), "the button in a style presses once")
    expect(frame().tap("Twice") && findText(frame().root, "Alone 2"), "so does one two styles deep")
    expect(frame().tap("Bold") && findText(frame().root, "Alone 3"), "so does one made from the configuration")

    // A view kept from the last frame, whose button takes the style around
    // its own: a change of that one reaches it.
    struct Kept: View {
        var body: some View { Button("Kept") {} }
    }
    struct Changing: View {
        @State private var prominent = false
        var body: some View {
            VStack {
                Button("Change") { prominent.toggle() }
                if prominent {
                    Text("changed")
                }
                Kept().buttonStyle(Framed()).buttonStyle(Outer(prominent: prominent))
            }
        }
    }
    struct Outer: PrimitiveButtonStyle {
        let prominent: Bool
        func makeBody(configuration: Configuration) -> some View {
            HStack {
                Text(prominent ? "outer on" : "outer off")
                configuration.label
            }
        }
    }
    Runtime.shared.installRootView { Changing() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    expect(findText(frame().root, "outer off"), "the style around draws the kept view's button")
    expect(frame().tap("Change") && findText(frame().root, "changed") && findText(frame().root, "outer on"),
           "a change of the style around reaches a kept view's button")
}

// MARK: Styles made from styles

struct DerivedStyleScreen: View {
    var body: some View {
        VStack {
            Rectangle().fill(.secondary)
            Rectangle().fill(.secondary.opacity(0.5))
            Rectangle().fill(Color.red.secondary)
            Circle().foregroundStyle(.secondary.opacity(0.5))
        }
    }
}

@MainActor
func checkDerivedStyles(_ mock: MockRenderer) {
    Runtime.shared.installRootView { DerivedStyleScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let alphas = flatNodes(lastFlatTree(mock)) { $0.fill != nil }.map { Double($0.fill!.a) }
    guard alphas.count == 4 else {
        expect(false, "four filled shapes (found \(alphas.count))")
        return
    }
    func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.01 }
    expect(near(alphas[1], alphas[0] * 0.5), ".secondary.opacity(0.5) fills at half .secondary (\(alphas[1]) vs \(alphas[0]))")
    expect(near(alphas[2], 0.6), "Color.red.secondary is red at the secondary level (\(alphas[2]))")
    expect(near(alphas[3], alphas[0] * 0.5), ".foregroundStyle(.secondary.opacity(0.5)) fills a bare shape (\(alphas[3]))")
}

// MARK: The public host interface (IsomerSwiftUI)

struct ConnectionScreen: View {
    var body: some View { Text("connected") }
}

@MainActor
func checkRuntimeConnection(_ mock: MockRenderer) {
    Runtime.shared.installRootView { ConnectionScreen() }
    guard let connection = IsomerRuntime.connection else {
        expect(false, "the runtime connects itself to IsomerRuntime")
        return
    }
    var sent: [UInt8] = []
    connection.bindTreeRenderer { sent = $0 }
    connection.start(host: StubHost(), width: 390, height: 844)
    expect(!sent.isEmpty, "a tree renderer bound through the connection gets the frame's encoded tree")
    var buffer = ByteBuffer(bytes: sent)
    let patch: IsoFlat_Patch = getRoot(byteBuffer: &buffer)
    expect(patch.ops.count > 0, "the encoded frame is a tree.proto patch (\(patch.ops.count) ops)")
    // Back to the mock for the checks after this one.
    Renderer.bind(mock)
}

// MARK: Text(AttributedString)

/// AgentUI's inline markdown: links grey, semibold and underlined.
struct AttributedScreen: View {
    var body: some View {
        Text(Self.markdown)
    }

    static var markdown: AttributedString {
        // The runs Apple's parser makes of "See [the notes](…) for the
        // rules.", built by hand: the toolchain's Foundation on Linux
        // parses no markdown.
        var notes = AttributedString("the notes")
        notes.link = URL(string: "https://example.com/notes")
        var attributed = AttributedString("See ") + notes + AttributedString(" for the rules.")
        for run in attributed.runs where run.link != nil {
            attributed[run.range].foregroundColor = .secondary
            attributed[run.range].underlineStyle = .single
            attributed[run.range].font = .body.weight(.semibold)
        }
        return attributed
    }
}

@MainActor
func checkAttributedText(_ mock: MockRenderer) {
    Runtime.shared.installRootView { AttributedScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let texts = flatNodes(lastFlatTree(mock)) { param($0, "runs") != nil }
    guard let text = texts.first, let runs = param(text, "runs") else {
        expect(false, "the attributed string is a text of runs")
        return
    }
    let parts = runs.split(separator: ";").map(String.init)
    expect(parts.count == 3, "a run for each side of the link and one for it (\(runs))")
    let link = parts.count == 3 ? parts[1].split(separator: ":", omittingEmptySubsequences: false) : []
    // length, flags, RGBA, and (a system colour's) its name.
    expect(link.count >= 3, "the link's run has a colour of its own (\(runs))")
    expect(link.count == 4 && link[3] == "secondary", "named as the system's colour it is (\(runs))")
    expect(link.count > 1 && link[1].contains("l") && link[1].contains("u") && link[1].contains("w600"),
           "the link's run is a link, underlined, semibold (\(runs))")
    expect(param(text, "runLinks") == "https://example.com/notes", "the link's URL goes with it")
}

// MARK: .listRowSeparator in a row's content

/// Visor's phone sidebar: a section's header as its first row, its separator
/// hidden from inside the row.
struct InlineHeaderScreen: View {
    var body: some View {
        List {
            Section {
                Text("Snapshot Mac")
                    .font(.headline)
                    .listRowSeparator(.hidden)
                Text("Offline sync")
                Text("Widget layout")
            }
        }
    }
}

/// A section of Visor's phone sidebar: a view whose body is a header-less
/// Section, its header the first row.
struct InlineSection: View {
    let title: String
    let rows: [String]

    var body: some View {
        Section {
            Text(title).listRowSeparator(.hidden)
            ForEach(rows, id: \.self) { Text($0) }
        }
    }
}

struct TwoInlineSectionsScreen: View {
    var body: some View {
        List {
            InlineSection(title: "Snapshot Mac", rows: ["Offline sync", "Computer Settings"])
            InlineSection(title: "Messages", rows: ["Rows now sync"])
        }
    }
}

@MainActor
func checkRowSeparatorTrait(_ mock: MockRenderer) {
    Runtime.shared.installRootView { InlineHeaderScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let rows = flatNodes(lastFlatTree(mock)) { param($0, "listRow") != nil || param($0, "row") != nil }
    let hidden = flatNodes(lastFlatTree(mock)) { param($0, "noSeparator") == "1" }
    expect(hidden.count == 1, "only the header row hides its separator (\(hidden.count) of \(rows.count) rows)")

    // Two views whose bodies are header-less Sections: two groups from the
    // first frame (a semantic host's two sections), not one.
    Runtime.shared.installRootView { TwoInlineSectionsScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let tree = lastFlatTree(mock)
    let texts = flatNodes(tree) { $0.kind == .text }.compactMap(\.v)
    let gaps = flatNodes(tree) { param($0, "cell") == "header" }.count
    expect(texts.firstIndex(of: "Messages") != nil, "both sections' rows are built")
    expect(gaps == 1, "the second section starts its own group (\(gaps) section breaks)")
}

// MARK: Transforms through a reactor's tree (the desktop wasm hosts)

/// A board of cells each `.offset` into place, as 2048 draws it.
struct OffsetBoard: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(0..<4, id: \.self) { index in
                Color.gray
                    .frame(width: 40, height: 40)
                    .offset(x: CGFloat(index % 2) * 48, y: CGFloat(index / 2) * 48)
            }
            Color.blue.frame(width: 10, height: 10).scaleEffect(2)
        }
        .frame(width: 96, height: 96)
    }
}

/// The desktop hosts decode the reactor's flat tree back into render nodes
/// (FlatTreeDecoder): its transforms must survive, or every `.offset` cell
/// draws at its origin (2048's board, one tile on Linux and Windows).
@MainActor
func checkDecodedTransforms(_ mock: MockRenderer) {
    Runtime.shared.installRootView { OffsetBoard() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let bytes = FlatTreeEncoder().encode(root: mock.lastTree!)
    let decoded = FlatTreeDecoder { _, _ in }.decode(bytes: bytes)
    // What the decoded nodes carry, read back through the encoder.
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: decoded))
    let again = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    let offsets = flatNodes(again) { $0.offsetX != nil || $0.offsetY != nil }
        .map { "\(Int($0.offsetX ?? 0)),\(Int($0.offsetY ?? 0))" }
    let scales = flatNodes(again) { $0.scale != nil }.compactMap(\.scale)
    expect(offsets.sorted() == ["0,48", "48,0", "48,48"], "the decoded cells keep their offsets (\(offsets))")
    expect(scales == [2], "and a scaleEffect survives (\(scales))")
}

@MainActor
func checkSheetFocus(_ mock: MockRenderer) {
    let host = StubHost()
    let runtime = Runtime.shared
    var shown = false
    var began = 0
    var ended = 0
    host.onInput = { _, _, _ in began += 1 }
    host.onEndInput = { ended += 1 }
    runtime.installRootView {
        TextField("Name", text: .constant("Ada"))
            .sheet(isPresented: .constant(shown)) { Text("Settings") }
    }
    runtime.start(host: host, width: 390, height: 760)
    func draw() {
        let tree = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
        runtime.drawTree(root: tree)
    }
    draw()
    runtime.pointerEvent(kind: 0, x: 150, y: 380)
    runtime.pointerEvent(kind: 1, x: 150, y: 380)
    expect(began == 1 && ended == 0, "the underlying field starts editing")
    shown = true
    runtime.setNeedsRender()
    runtime.renderFrame()
    draw()
    draw()
    expect(ended == 1, "presenting a sheet retires the native input behind it once")
}

/// The decoded host owns the animation clock and hit regions. The encoder's
/// pending presentations belong to a different Runtime.
@MainActor
func checkDecodedSheet(_ mock: MockRenderer) {
    let encoder = FlatTreeEncoder()
    let savedTime = stubHostNow
    defer { stubHostNow = savedTime }
    var shown = true
    var title = "First"
    Runtime.shared.installRootView {
        Text("Background")
            .sheet(isPresented: .constant(shown)) {
                Text(verbatim: title)
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.hidden)
                    .interactiveDismissDisabled(title == "Locked")
            }
            .fileImporter(isPresented: .constant(title == "Request"), allowedContentTypes: []) { _ in }
    }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    var events: [String] = []
    let decoder = FlatTreeDecoder { id, _ in events.append(id) }
    let drawn = Runtime()
    let host = StubHost()
    Runtime.run(in: drawn) {
        Renderer.bind(MockRenderer())
        drawn.start(host: host, width: 390, height: 760)
    }
    var retained: RenderNode?
    for label in ["First", "Updated", "Locked", "Closed", "Request"] {
        title = label
        shown = label != "Closed" && label != "Request"
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        let wire = encoder.encodePatch(root: mock.lastTree!)
        let tree = decoder.applyPatch(bytes: wire, to: retained)
        retained = tree
        Runtime.run(in: drawn) {
            drawn.drawTree(root: decoder.prepareForDrawing(tree))
            stubHostNow += 1
            let before = host.scheduledRenders
            var texts: [String] = []
            var panelLeft: Double?
            var titleCenter: (Double, Double)?
            host.onPanelLeft = { panelLeft = $0 }
            host.onTextCenter = { text, x, y in
                texts.append(text)
                if text == label { titleCenter = (x, y) }
            }
            drawn.drawTree(root: decoder.prepareForDrawing(tree))
            host.onTextCenter = nil
            host.onPanelLeft = nil
            expect(host.scheduledRenders == before, "decoded sheet animation settles")
            expect(texts.contains("Background"), "the decoded base remains visible")
            expect(texts.filter { $0 == "First" || $0 == "Updated" || $0 == "Locked" } == (shown ? [label] : []),
                   "sheet content follows retained patches and disappears on dismissal")
            events.removeAll()
            @MainActor func tap(_ x: Double, _ y: Double) {
                drawn.pointerEvent(kind: 0, x: x, y: y)
                drawn.pointerEvent(kind: 1, x: x, y: y)
            }
            if label == "Request" {
                expect(panelLeft == nil, "a file request draws no sheet panel")
                tap(8, 10)
                expect(events.count == 1 && events[0].hasPrefix("presentation.") && !events[0].hasSuffix(".result"),
                       "the drawn host can cancel a request without returning a file")
                return
            }
            if shown {
                guard let panelLeft, let (x, y) = titleCenter else {
                    return expect(false, "the decoded sheet draws a panel and title")
                }
                tap(x, y)
                expect(events.isEmpty, "the title does not dismiss a decoded sheet")
                tap(panelLeft + 5, y)
                expect(events.isEmpty, "panel padding does not dismiss a decoded sheet")
            }
            tap(8, 10)
            expect(shown && label != "Locked" ? events.count == 1 && events[0].hasPrefix("presentation.") : events.isEmpty,
                   "only a dismissible live sheet routes the outside tap to its dismissal")
        }
    }
}

/// A horizontal spacer in a composer must not make the row compete
/// with the transcript for half the height of its enclosing VStack.
@MainActor
func checkDecodedSpacerAxis(_ mock: MockRenderer) {
    let host = StubHost()
    Runtime.shared.installRootView {
        VStack(spacing: 0) {
            ScrollView { Text("Transcript") }
            HStack {
                Spacer()
                Text("Send")
            }
        }
    }
    Runtime.shared.start(host: host, width: 390, height: 760)
    let bytes = FlatTreeEncoder().encode(root: mock.lastTree!)
    let tree = FlatTreeDecoder { _, _ in }.decode(bytes: bytes)
    var button: (Double, Double)?
    host.onTextCenter = { text, x, y in if text == "Send" { button = (x, y) } }
    Runtime.shared.drawTree(root: tree)
    expect(button.map { $0.0 > 350 && $0.1 > 720 } == true,
           "a decoded composer stays at the bottom trailing edge: \(String(describing: button))")
}

/// Keep the symbol identity through the wire, including the distinction
/// between a standalone Image and text containing a fallback glyph.
@MainActor
func checkDecodedSymbol(_ mock: MockRenderer) {
    Runtime.shared.installRootView {
        Label("Counter", systemImage: "app.dashed")
    }
    Runtime.shared.start(host: StubHost(), width: 390, height: 760)
    let bytes = FlatTreeEncoder().encode(root: mock.lastTree!)
    let decoded = FlatTreeDecoder { _, _ in }.decode(bytes: bytes)
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: decoded))
    let again = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    let symbols = flatNodes(again) { param($0, "symbol") == "app.dashed" }
    expect(symbols.count == 1 && symbols.first.map { param($0, "symbolImage") == "1" } == true,
           "a decoded project label preserves its standalone symbol")
}

/// The drawing host must distinguish a plain Label from one with scaled
/// artwork or tabular digits, including after a retained patch removes them.
@MainActor
func checkDecodedLabelStyles(_ mock: MockRenderer) {
    let encoder = FlatTreeEncoder()
    let decoder = FlatTreeDecoder { _, _ in }
    var retained: RenderNode?
    let cases: [(Image.Scale?, String?, Bool)] = [
        (.small, "small", true), (.large, "large", false),
        (.medium, "medium", true), (nil, nil, false)
    ]
    for (scale, encodedScale, tabular) in cases {
        Runtime.shared.installRootView {
            Label {
                Text("42").font(tabular ? Font.body.monospacedDigit() : .body)
            } icon: {
                let image = Image(systemName: "antenna.radiowaves.left.and.right")
                if let scale { image.imageScale(scale) } else { image }
            }
        }
        Runtime.shared.start(host: StubHost(), width: 390, height: 760)
        let root = mock.lastTree!
        func check(_ bytes: [UInt8], _ phase: String) {
            var buffer = ByteBuffer(bytes: bytes)
            let flat = getRoot(byteBuffer: &buffer) as IsoFlat_Node
            let images = flatNodes(flat) { param($0, "symbolImage") == "1" }
            let titles = flatNodes(flat) { $0.kind == .text && $0.v == "42" }
            expect(images.count == 1 && titles.count == 1, "label parts survive \(phase)")
            expect(images.first.map { param($0, "imageScale") == encodedScale } == true,
                   "label image scale survives \(phase) at \(encodedScale ?? "none")")
            expect(titles.first.map { param($0, "tnum") == (tabular ? "1" : nil) } == true,
                   "label tabular digits survive \(phase) at \(encodedScale ?? "none")")
        }
        let bytes = FlatTreeEncoder().encode(root: root)
        check(bytes, "encoding")
        check(FlatTreeEncoder().encode(root: decoder.decode(bytes: bytes)), "full decode")
        let patch = encoder.encodePatch(root: root)
        if retained != nil {
            let decoded = try? IsoFlat_Patch(patchBytes: patch)
            expect(decoded?.ops.contains { $0.path?.hasPrefix("n.") == true } == true,
                   "a later style change patches a descendant")
        }
        let next = decoder.applyPatch(bytes: patch, to: retained)
        check(FlatTreeEncoder().encode(root: next), "patch decode")
        retained = next
    }
}

/// Fixed and semantic fonts can have the same point size. Check the label
/// children and field even when the new style is absent from the wire.
@MainActor
func checkDecodedFontStyles(_ mock: MockRenderer) {
    let encoder = FlatTreeEncoder()
    let decoder = FlatTreeDecoder { _, _ in }
    var retained: RenderNode?
    let cases: [(Font, String?)] = [
        (.system(size: 15), nil), (.subheadline, "subheadline"),
        (.system(size: 15), nil), (.body, "body"),
        (.custom("Courier", size: 17, relativeTo: .body), nil)
    ]
    for (font, style) in cases {
        Runtime.shared.installRootView {
            VStack {
                Label("Network", systemImage: "antenna.radiowaves.left.and.right").font(font)
                TextField("Name", text: .constant("Ada")).font(font)
            }
        }
        Runtime.shared.start(host: StubHost(), width: 390, height: 760)
        let root = mock.lastTree!
        func check(_ tree: RenderNode, _ phase: String) {
            var buf = ByteBuffer(bytes: FlatTreeEncoder().encode(root: tree))
            let flat = getRoot(byteBuffer: &buf) as IsoFlat_Node
            let parts = flatNodes(flat) {
                $0.kind == .text && ($0.v == "Network" || param($0, "symbolImage") == "1")
            }
            let fields = flatNodes(flat) { $0.kind == .textfield }
            expect(parts.count == 2 && parts.allSatisfy { param($0, "textStyle") == style },
                   "label text styles survive \(phase) at \(style ?? "fixed")")
            expect(fields.count == 1 && fields.allSatisfy { param($0, "textStyle") == style },
                   "field text style survives \(phase) at \(style ?? "fixed")")
        }
        check(root, "encoding")
        check(decoder.decode(bytes: FlatTreeEncoder().encode(root: root)), "full decode")
        let patch = encoder.encodePatch(root: root)
        if retained != nil {
            let delta = try? IsoFlat_Patch(patchBytes: patch)
            expect(delta?.ops.contains { $0.path?.hasPrefix("n.") == true } == true,
                   "font style updates a descendant")
        }
        let next = decoder.applyPatch(bytes: patch, to: retained)
        check(next, "patch decode")
        retained = next
    }
}

/// A segmented button and a page heading ask the host for different type.
@MainActor
func checkDecodedMaterialStyles() {
    final class Drawing: TreeRenderer {
        let componentStyle: ComponentStyle = .jetpackCompose
        let semanticNavigation = false
        var lastTree: RenderNode?
        @MainActor func render(tree: RenderNode) {
            Runtime.shared.drawTree(root: tree)
            lastTree = tree
        }
    }
    let runtime = Runtime()
    let host = StubHost()
    let drawing = Drawing()
    Runtime.run(in: runtime) {
        Renderer.bind(drawing)
        var styles: [String: String] = [:]
        host.onTextDesign = { label, design in styles[label] = design }
        runtime.installRootView {
            NavigationStack {
                ScrollView {
                    Picker("Sky", selection: .constant(0)) {
                        Text("Sun").tag(0)
                        Text("Moon").tag(1)
                    }.pickerStyle(.segmented)
                }.navigationTitle("Weather")
            }
        }
        runtime.start(host: host, width: 390, height: 844)
        func check(_ phase: String) {
            expect(styles["Sun"] == "materialLabelLarge", "Material button design at \(phase)")
            expect(styles["Weather"] == "materialHeadlineMedium", "Material headline design at \(phase)")
        }
        check("source")
        let source = drawing.lastTree!
        let decoder = FlatTreeDecoder { _, _ in }
        styles.removeAll()
        runtime.drawTree(root: decoder.decode(bytes: FlatTreeEncoder().encode(root: source)))
        check("full decode")
        styles.removeAll()
        runtime.drawTree(root: decoder.applyPatch(bytes: FlatTreeEncoder().encodePatch(root: source), to: nil))
        check("patch decode")
    }
}

/// A mixed listing stays one text. The wire counts Characters and the
/// rasterizer indexes UTF-16, including an unstyled span between tokens.
@MainActor
func checkDecodedTextColors(_ mock: MockRenderer) {
    let red = Color(red: 1, green: 0, blue: 0)
    let blue = Color(red: 0, green: 0, blue: 1)
    Runtime.shared.installRootView {
        Text("let").foregroundColor(red) + Text(" 🐦 ") + Text("42").foregroundColor(blue)
    }
    Runtime.shared.start(host: StubHost(), width: 400, height: 240)
    let decoder = FlatTreeDecoder { _, _ in }
    let tree = decoder.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    let drawn = Runtime()
    let host = StubHost()
    var spans: [HostTextColor] = []
    host.onTextColors = { text, runs in
        if text == "let 🐦 42" { spans = runs }
    }
    Runtime.run(in: drawn) {
        Renderer.bind(MockRenderer())
        drawn.start(host: host, width: 400, height: 240)
        drawn.drawTree(root: decoder.prepareForDrawing(tree))
    }
    expect(spans.map(\.range) == [0..<3, 7..<9] && spans.first?.color.red == 1 && spans.last?.color.blue == 1,
           "a listing retains token colours around an uncoloured emoji: \(spans)")
}

/// A long text drawn in blocks keeps its colours on the same characters,
/// wherever its lines were broken.
func checkTextBlockColors() {
    let text = "let caf\u{E9} = \"\u{1F600} ok\"\n\nreturn caf\u{E9} // twice"
    let utf8 = Array(text.utf8)
    // Broken at its line breaks, and at the space before the comment.
    var lines: [Range<Int>] = []
    var start = 0
    for end in utf8.indices where utf8[end] == 10 || (utf8[end] == 32 && utf8[end + 1] == 47) {
        lines.append(start..<end)
        start = end + 1
    }
    lines.append(start..<utf8.count)
    func offset(_ index: String.Index) -> Int { text.utf16.distance(from: text.startIndex, to: index) }
    func run(_ from: String, _ to: String, _ red: Double) -> HostTextColor {
        HostTextColor(range: offset(text.range(of: from)!.lowerBound)..<offset(text.range(of: to)!.upperBound),
                      color: HostColor(red: red, green: 0, blue: 0, opacity: 1))
    }
    // The second goes on over two line breaks, the third over the wrap.
    let runs = [run("let", "let", 0.1), run("\"\u{1F600}", "return", 0.2), run("// twice", "twice", 0.3)]
    for count in 1...5 {
        let blocks = HostTextBlock.blocks(of: utf8, lines: lines, count: count, advance: 10, height: 12)
        let colored = blocks.flatMap { block in
            block.colors(runs).map { run in
                let units = Array(block.text.utf16)[run.range]
                return "\(run.color.red):" + String(decoding: units, as: UTF16.self)
            }
        }
        expect(colored == ["0.1:let", "0.2:\"\u{1F600} ok\"", "0.2:return", "0.3:// twice"],
               "blocks of \(count) lines keep the text's colours: \(colored)")
        expect(blocks.map(\.text).joined() == "let caf\u{E9} = \"\u{1F600} ok\"\n\nreturn caf\u{E9}\n// twice\n"
               && blocks.last.map { $0.y + $0.height } == 42,
               "blocks of \(count) lines are the whole text: \(blocks)")
        expect(blocks.allSatisfy { $0.colors([]).isEmpty }, "no colours, none in a block")
    }
}

/// Each side of a `+` keeps its own colour and gives it to nobody: words with
/// none beside a red one take the text's, as SwiftUI's do.
@MainActor
func checkJoinedTextColors(_ mock: MockRenderer) {
    let red = Color(red: 1, green: 0, blue: 0)
    Runtime.shared.installRootView {
        VStack {
            Text("@State").foregroundColor(red) + Text(" count")
            (Text("a") + Text("b")).foregroundColor(red).italic() + Text("c")
            Text("d").foregroundColor(red) + Text("e").foregroundColor(red)
            Text("\(Text("f").foregroundColor(red)) g")
        }
    }
    Runtime.shared.start(host: StubHost(), width: 400, height: 240)
    let tree = lastFlatTree(mock)
    func text(_ words: String) -> (runs: [String], hostColor: Bool) {
        let node = flatNodes(tree) { $0.kind == .text && $0.v == words }.first
        return ((node.flatMap { param($0, "runs") } ?? "").split(separator: ";").map(String.init),
                node.flatMap { param($0, "autoColor") } == "1")
    }
    for words in ["@State count", "f g"] {
        let joined = text(words)
        expect(joined.hostColor && joined.runs.count == 2 && joined.runs[0].hasSuffix(":1,0,0,1") && !joined.runs[1].contains(","),
               "a coloured text joined to a plain one colours itself alone: \(words) \(joined)")
    }
    let whole = text("abc")
    expect(whole.hostColor && whole.runs == ["1:i:1,0,0,1", "1:i:1,0,0,1", "1:"],
           "what is set on a joined text stays on it when it is joined again: \(whole)")
    expect(!text("de").hostColor, "two texts of one colour make a text of that colour: \(text("de"))")
}

/// The draft scroller measures both the draft and a hidden line of text
/// with background readers. Untold, the feature uses the window height.
@MainActor
func checkDecodedLayerGeometry(_ mock: MockRenderer) {
    let host = StubHost()
    Runtime.shared.installRootView {
        Text("M").frame(width: 90, height: 24).hidden()
            .background(GeometryReader { _ in Color.clear })
            .overlay(GeometryReader { _ in Color.clear })
    }
    Runtime.shared.start(host: host, width: 390, height: 760)
    let bytes = FlatTreeEncoder().encode(root: mock.lastTree!)
    var reports: [String: String] = [:]
    let decoder = FlatTreeDecoder { id, value in
        if id.hasSuffix(".geo") { reports[id] = value }
    }
    let tree = decoder.decode(bytes: bytes)
    Runtime.shared.drawTree(root: tree)
    expect(reports.count == 2 && reports.values.allSatisfy { $0.hasPrefix("90.0x24.0@") },
           "both decoration readers report the measured frame: \(reports)")
    reports.removeAll()
    Runtime.shared.drawTree(root: tree)
    expect(reports.isEmpty, "unchanged layer geometry does not schedule more work")
}

private func near(_ actual: Double?, _ expected: Double) -> Bool {
    guard let actual else { return false }
    return abs(actual - expected) < 0.01
}

/// The iPad sidebar and detail can have very different scroll ranges. The
/// host must keep their positions separately even when a patch rebuilds them.
@MainActor
func checkDecodedScrollPanes(_ mock: MockRenderer) {
    var label = "Detail"
    Runtime.shared.installRootView {
        HStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    Text("First").frame(height: 40).onTapGesture {}
                    Color.clear.frame(height: 720)
                    Text("Last").frame(height: 40)
                }
            }.frame(width: 200)
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 80)
                    Text(verbatim: label).frame(height: 40)
                    Color.clear.frame(height: 280)
                }
            }.frame(width: 200)
        }
    }
    Runtime.shared.start(host: StubHost(), width: 400, height: 240)
    let encoder = FlatTreeEncoder()
    var taps = 0
    let decoder = FlatTreeDecoder { _, _ in taps += 1 }
    let drawn = Runtime()
    let host = StubHost()
    var centers: [String: Double] = [:]
    host.onTextCenter = { text, _, y in centers[text] = y }
    var tree = decoder.applyPatch(bytes: encoder.encodePatch(root: mock.lastTree!), to: nil)
    Runtime.run(in: drawn) {
        Renderer.bind(MockRenderer())
        drawn.start(host: host, width: 400, height: 240)
        @MainActor func frame() {
            centers.removeAll()
            drawn.drawTree(root: decoder.prepareForDrawing(tree))
        }
        frame()
        expect(near(centers["First"], 20) && near(centers[label], 100), "split panes start at the top: \(centers)")
        drawn.pointerEvent(kind: 0, x: 100, y: 20)
        drawn.pointerEvent(kind: 2, x: 100, y: -60)
        drawn.pointerEvent(kind: 1, x: 100, y: -60)
        frame()
        expect(taps == 0 && near(centers[label], 100), "a row drag leaves the detail still: \(centers)")
        drawn.wheelEvent(x: 100, y: 120, deltaX: 0, deltaY: 1000)
        frame()
        frame()
        expect(near(centers["Last"], 220) && near(centers[label], 100), "the last sidebar row stays reachable: \(centers)")
        drawn.wheelEvent(x: 300, y: 120, deltaX: 0, deltaY: 60)
        frame()
        expect(near(centers["Last"], 220) && near(centers[label], 40), "detail scroll leaves the sidebar still: \(centers)")
    }
    label = "Updated"
    Runtime.shared.setNeedsRender()
    Runtime.shared.renderFrame()
    tree = decoder.applyPatch(bytes: encoder.encodePatch(root: mock.lastTree!), to: tree)
    Runtime.run(in: drawn) {
        drawn.resize(width: 400, height: 300)
        centers.removeAll()
        drawn.drawTree(root: decoder.prepareForDrawing(tree))
        expect(near(centers["Last"], 280) && near(centers[label], 40), "resize clamps only the longer pane after a patch: \(centers)")
    }
}

/// A nested scroller can extend below its parent's clip. That invisible
/// portion must not steal a drag from the next pane.
@MainActor
func checkDecodedNestedScroll(_ mock: MockRenderer) {
    Runtime.shared.installRootView {
        VStack(spacing: 0) {
            ScrollView {
                ScrollView {
                    VStack(spacing: 0) {
                        Text("Inner").frame(height: 100)
                        Color.clear.frame(height: 400)
                    }
                }.frame(height: 240)
            }.frame(height: 120)
            ScrollView {
                VStack(spacing: 0) {
                    Text("Lower").frame(height: 100)
                    Color.clear.frame(height: 200)
                }
            }.frame(height: 120)
        }
    }
    Runtime.shared.start(host: StubHost(), width: 320, height: 240)
    let decoder = FlatTreeDecoder { _, _ in }
    let tree = decoder.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    let drawn = Runtime()
    let host = StubHost()
    var centers: [String: Double] = [:]
    host.onTextCenter = { text, _, y in centers[text] = y }
    Runtime.run(in: drawn) {
        Renderer.bind(MockRenderer())
        drawn.start(host: host, width: 320, height: 240)
        drawn.drawTree(root: tree)
        drawn.wheelEvent(x: 160, y: 160, deltaX: 0, deltaY: 30)
        centers.removeAll()
        drawn.drawTree(root: tree)
        expect(near(centers["Inner"], 50) && near(centers["Lower"], 140),
               "a clipped inner scroll cannot intercept the pane below: \(centers)")
        drawn.wheelEvent(x: 160, y: 60, deltaX: 0, deltaY: 20)
        centers.removeAll()
        drawn.drawTree(root: tree)
        expect(near(centers["Inner"], 30) && near(centers["Lower"], 140),
               "the visible inner scroll still handles scrolling: \(centers)")
    }
}

/// The five rows in Storybook's Row actions overflow their 300-point
/// viewport on a regular iPad. A drag on them must leave the page still.
@MainActor
private func checkNestedListScroll(_ mock: MockRenderer) {
    let runtime = Runtime.shared
    let drawing = DrawingMockRenderer()
    let oldWidth = runtime.hostHorizontalSizeClass
    let oldHeight = runtime.hostVerticalSizeClass
    Renderer.bind(drawing)
    runtime.setHostSizeClasses(horizontal: .regular, vertical: .regular)
    defer {
        runtime.setHostSizeClasses(horizontal: oldWidth, vertical: oldHeight)
        Renderer.bind(mock)
    }
    for plain in [false, true] {
        runtime.installRootView {
            ScrollView {
                VStack(spacing: 0) {
                    Text("Page").frame(height: 60)
                    let rows = List { ForEach(0..<5, id: \.self) { i in Text("Row \(i)") } }
                    if plain {
                        rows.listStyle(.plain).frame(height: 300)
                    } else {
                        rows.frame(height: 300)
                    }
                    Color.clear.frame(height: 400)
                }
            }
        }
        runtime.start(host: StubHost(), width: 800, height: 420)
        let tree = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: drawing.lastTree!))
        let host = StubHost()
        let drawn = Runtime()
        Runtime.run(in: drawn) {
            Renderer.bind(MockRenderer())
            drawn.start(host: host, width: 800, height: 420)
            var centers: [String: Double] = [:]
            host.onTextCenter = { text, _, y in centers[text] = y }
            drawn.drawTree(root: tree)
            let first = centers
            drawn.wheelEvent(x: 160, y: 160, deltaX: 0, deltaY: 10)
            centers.removeAll()
            drawn.drawTree(root: tree)
            guard let page = first["Page"], let row = first["Row 0"] else {
                expect(false, "the nested list has no visible first row")
                return
            }
            expect(near(centers["Page"], plain ? page - 10 : page), "wrong scroll owner, plain=\(plain): \(first) to \(centers)")
            expect(near(centers["Row 0"], row - 10), "first row follows the drag")
            if !plain {
                // Finish the inner list with the wheel. A fresh upward drag
                // moves the page. A fresh downward drag returns to the list.
                drawn.wheelEvent(x: 160, y: 160, deltaX: 0, deltaY: 100)
                drawn.drawTree(root: tree)
                let end = centers["Row 0"] ?? row
                expect(end < row - 10 && near(centers["Page"], page), "inner list reached its end")
                @MainActor func drag(_ y: Double) {
                    drawn.pointerEvent(kind: 0, x: 160, y: 160)
                    drawn.pointerEvent(kind: 2, x: 160, y: y)
                    drawn.pointerEvent(kind: 3, x: 160, y: y)
                    centers.removeAll()
                    drawn.drawTree(root: tree)
                }
                drag(150)
                expect(near(centers["Page"], page - 10) && near(centers["Row 0"], end - 10),
                       "the page takes a new drag beyond the end of its inner list")
                drag(170)
                expect(near(centers["Page"], page - 10) && near(centers["Row 0"], end),
                       "the inner list takes a fresh drag back toward its start")
            }
        }
    }
}

// The front sibling has 15.25 pt of travel. A new drag after a
// 15 pt wheel movement may move its parent, never its sibling.
private enum FrontScroll { case fractional, fitting, horizontal }

@MainActor
private func checkOverlappingScrollEdges(_ mock: MockRenderer, _ frontKind: FrontScroll) {
    let runtime = Runtime.shared
    let drawing = DrawingMockRenderer()
    Renderer.bind(drawing)
    defer { Renderer.bind(mock) }
    runtime.installRootView {
        ScrollView {
            VStack(spacing: 0) {
                Text("Outside").frame(height: 60)
                ZStack {
                    ScrollView {
                        VStack(spacing: 0) {
                            Text("Behind").frame(height: 120)
                            Color.clear.frame(height: 500)
                        }
                    }
                    if frontKind == .horizontal {
                        ScrollView(.horizontal) {
                            HStack(spacing: 0) {
                                Text("Front").frame(width: 200, height: 300)
                                Color.clear.frame(width: 1000, height: 300)
                            }
                        }
                    } else {
                        ScrollView {
                            VStack(spacing: 0) {
                                Text("Front").frame(height: 120)
                                Color.clear.frame(height: frontKind == .fitting ? 145 : 195.25)
                            }
                        }
                    }
                }.frame(height: 300)
                Color.clear.frame(height: 400)
            }
        }
    }
    runtime.start(host: StubHost(), width: 800, height: 420)
    let tree = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: drawing.lastTree!))
    let host = StubHost()
    let drawn = Runtime()
    Runtime.run(in: drawn) {
        Renderer.bind(MockRenderer())
        drawn.start(host: host, width: 800, height: 420)
        var centers: [String: Double] = [:]
        host.onTextCenter = { text, _, y in centers[text] = y }
        drawn.drawTree(root: tree)
        guard let page = centers["Outside"], let front = centers["Front"], let behind = centers["Behind"] else {
            expect(false, "overlapping scroll fixture missing its row labels")
            return
        }
        @MainActor func draw() {
            centers.removeAll()
            drawn.drawTree(root: tree)
        }
        @MainActor func drag(_ y: Double) {
            drawn.pointerEvent(kind: 0, x: 160, y: 160)
            drawn.pointerEvent(kind: 2, x: 160, y: y)
            drawn.pointerEvent(kind: 3, x: 160, y: y)
            draw()
        }
        if frontKind != .fractional {
            drag(150)
            expect(near(centers["Outside"], page - 10) && near(centers["Behind"], behind - 10)
                   && near(centers["Front"], front - 10),
                   "a vertical drag on a \(frontKind) scroll reaches the parent, never the sibling behind")
            return
        }
        drawn.wheelEvent(x: 160, y: 160, deltaX: 0, deltaY: 15)
        draw()
        expect(near(centers["Front"], front - 15) && near(centers["Behind"], behind),
               "wheel reaches front scroll first")
        drag(150)
        expect(near(centers["Outside"], page - 10) && near(centers["Behind"], behind - 10)
               && near(centers["Front"], front - 25),
               "at the fractional end only the enclosing page should scroll")
        drawn.wheelEvent(x: 160, y: 160, deltaX: 0, deltaY: -14.75)
        draw()
        drag(170)
        expect(near(centers["Outside"], page) && near(centers["Behind"], behind)
               && near(centers["Front"], front - 0.25),
               "a new downward drag near the leading edge belongs to the parent")
    }
}

/// Native iOS 27.2 measurements from a standalone automatic List on
/// iPhone 17 and iPad Pro 13-inch. Measure the decoded output as drawn.
@MainActor
private func checkAutomaticListMetrics(_ mock: MockRenderer) {
    let runtime = Runtime.shared
    let oldWidth = runtime.hostHorizontalSizeClass
    let oldHeight = runtime.hostVerticalSizeClass
    defer {
        runtime.setHostSizeClasses(horizontal: oldWidth, vertical: oldHeight)
        Renderer.bind(mock)
    }
    for compact in [true, false] {
        let width: Double = compact ? 402 : 1032
        let side: Double = compact ? 16 : 20
        let drawing = DrawingMockRenderer()
        Renderer.bind(drawing)
        runtime.setHostSizeClasses(horizontal: compact ? .compact : .regular, vertical: .regular)
        runtime.installRootView {
            List { ForEach(0..<5, id: \.self) { i in Text("Entry \(i)") } }
        }
        runtime.start(host: StubHost(), width: width, height: 300)
        let tree = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: drawing.lastTree!))
        let host = StubHost()
        let drawn = Runtime()
        Runtime.run(in: drawn) {
            Renderer.bind(MockRenderer())
            drawn.start(host: host, width: width, height: 300)
            var centers: [String: Double] = [:]
            var groupedGround = false
            var hairlines = 0
            var rectangles: [(x: Double, y: Double, width: Double, height: Double)] = []
            host.onTextCenter = { text, _, y in centers[text] = y }
            host.onRect = { r, color in
                if r.width == width && r.height == 300 && color.red < 1 { groupedGround = true }
                if near(r.height, 1) && near(color.opacity, 0.12) { hairlines += 1 }
                rectangles.append((r.minX, r.minY, r.width, r.height))
            }
            drawn.drawTree(root: tree)
            expect(groupedGround, "populated list paints its ground around the card")
            let first = centers["Entry 0"] ?? -100
            let second = centers["Entry 1"] ?? -100
            expect(near(second - first, 52), "52 point row pitch including separator")
            expect(near(first - 26, 35), "35 points before the first row")
            let card = rectangles.first { near($0.height, 260) }
            expect(near(card?.x, side) && near(card?.width, width - 2 * side),
                   "automatic list inset on each side is \(side)")
            let separators = rectangles.filter { near($0.height, 1) }
            expect(hairlines == 4, "all four hairlines retain their tint after decoding")
            expect(separators.count == 4, "five rows have four separators")
            expect(separators.allSatisfy { near($0.x, side + 20) && near($0.width, width - 2 * (side + 20)) },
                   "separator starts and ends 20 points inside the card")
            expect(near(separators.first?.y, 86), "first separator overlaps the last point of its row")
            drawn.wheelEvent(x: 160, y: 160, deltaX: 0, deltaY: 200)
            centers.removeAll()
            drawn.drawTree(root: tree)
            let last = centers["Entry 4"] ?? -100
            expect(near(300 - (last + 26), 20), "20 points after the last row at the limit")
        }

        Renderer.bind(drawing)
        runtime.installRootView {
            List {
                Text("First").listRowBackground(Color.orange)
                Text("Second")
                Text("Last").listRowBackground(Color.blue)
            }.scrollContentBackground(.hidden)
        }
        runtime.start(host: StubHost(), width: width, height: 300)
        let hidden = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: drawing.lastTree!))
        Runtime.run(in: drawn) {
            Renderer.bind(MockRenderer())
            var ground = false
            var rows = 0
            var clips = 0
            host.onRect = { r, color in
                if r.width == width && r.height == 300 && color.red < 1 { ground = true }
                if near(r.width, width - 2 * side) && near(r.height, 76) { rows += 1 }
            }
            host.onClip = { r in if near(r.height, 52) { clips += 1 } }
            drawn.drawTree(root: hidden)
            expect(!ground, "hidden content background leaves the margins clear")
            expect(rows == 2 && clips == 2, "two edge fills rounded and clipped to their rows")
            host.onClip = nil
        }

        if !compact {
            Renderer.bind(drawing)
            runtime.installRootView {
                NavigationSplitView {
                    Text("Sidebar")
                } detail: {
                    NavigationStack {
                        List { Text("One"); Text("Two") }.frame(width: 500, height: 200)
                    }
                }
            }
            runtime.start(host: StubHost(), width: width, height: 600)
            let split = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: drawing.lastTree!))
            Runtime.run(in: drawn) {
                Renderer.bind(MockRenderer())
                var cardWidth: Double?
                host.onRect = { r, _ in if near(r.height, 104) { cardWidth = r.width } }
                drawn.start(host: host, width: width, height: 600)
                drawn.drawTree(root: split)
                expect(near(cardWidth, 484), "8 point detail insets inside a navigation stack, got \(String(describing: cardWidth))")
            }
        }

        // Deleting the last row leaves the light window white, including
        // the space formerly occupied by the card and its margins.
        Renderer.bind(drawing)
        runtime.installRootView { List { EmptyView() } }
        runtime.start(host: StubHost(), width: width, height: 300)
        let empty = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: drawing.lastTree!))
        Runtime.run(in: drawn) {
            Renderer.bind(MockRenderer())
            var white = false
            host.onRect = { r, color in
                if r.width > 0 && r.height > 0 && color.opacity > 0 {
                    white = color.red == 1 && color.green == 1 && color.blue == 1
                }
            }
            drawn.drawTree(root: empty)
            expect(white, "empty automatic list leaves its white ground, inset \(side)")
        }
    }
}

private struct UpdatingDrag: View {
    @GestureState private var moving = false
    let ended: () -> Void

    var body: some View {
        Text(moving ? "Moving" : "Idle").frame(width: 200, height: 200)
            .gesture(DragGesture().updating($moving) { _, state, _ in state = true }
                .onEnded { _ in ended() })
    }
}

private struct UpdatingMagnify: View {
    @GestureState private var pinching = false
    let ended: () -> Void

    var body: some View {
        Text(pinching ? "Pinching" : "Still").frame(width: 200, height: 200)
            .gesture(MagnifyGesture().updating($pinching) { _, state, _ in state = true }
                .onEnded { _ in ended() })
    }
}

/// A decoded host's pinch (Compose's guestGestures) ends by "ended:<m>" or,
/// when the system takes the touch, "cancelled": both reset the gesture's
/// state, and only the first calls onEnded.
@MainActor
func checkMagnifyReset(_ mock: MockRenderer) {
    var ends = 0
    Runtime.shared.installRootView { UpdatingMagnify(ended: { ends += 1 }) }
    Runtime.shared.start(host: StubHost(), width: 200, height: 200)
    let encoder = FlatTreeEncoder()
    _ = encoder.encode(root: mock.lastTree!)
    guard let id = encoder.handlers.keys.first(where: { $0.hasSuffix(".magnify") }) else {
        expect(false, "a pinch registers a magnify handler")
        return
    }
    @MainActor func send(_ value: String) {
        encoder.handlers[id]?(value)
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
    }
    for end in ["cancelled", "ended:1.5"] {
        send("changed:1.5")
        expect(findTextInTree(mock.lastTree!, "Pinching"), "a pinch updates gesture state before \(end)")
        send(end)
        expect(findTextInTree(mock.lastTree!, "Still"), "\(end) resets the pinch's gesture state")
        expect(ends == (end == "cancelled" ? 0 : 1), "only a completed pinch calls onEnded (\(end))")
    }
}

/// Where a drag and a tap are: in the view or in the window, drawn from the
/// tree itself or from a decoded one.
@MainActor
func checkGesturePlaces(_ mock: MockRenderer) {
    var drags: [String: [DragGesture.Value]] = [:]
    var taps: [String: [CGPoint]] = [:]
    func board(_ name: String, _ space: CoordinateSpace) -> some View {
        Rectangle().frame(width: 100, height: 40)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: space)
                .onChanged { drags[name, default: []].append($0) }
                .onEnded { drags[name + " end", default: []].append($0) })
    }
    Runtime.shared.installRootView {
        VStack(spacing: 0) {
            Color.clear.frame(width: 100, height: 20)
            board("local", .local)
            board("window", .global)
            Rectangle().frame(width: 100, height: 40).onTapGesture { (at: CGPoint) in taps["local", default: []].append(at) }
            Rectangle().frame(width: 100, height: 40)
                .gesture(SpatialTapGesture(coordinateSpace: .global).onEnded { taps["window", default: []].append($0.location) })
            Rectangle().frame(width: 100, height: 40).onTapGesture(count: 2) { (_: CGPoint) in }
        }
        .frame(width: 100, height: 220)
    }
    Runtime.shared.start(host: StubHost(), width: 100, height: 220)
    for decoded in [false, true] {
        let encoder = FlatTreeEncoder()
        var events: [(String, String)] = []
        let decoder = FlatTreeDecoder { events.append(($0, $1)) }
        let drawn = Runtime()
        let tree = decoded ? decoder.decode(bytes: encoder.encode(root: mock.lastTree!)) : mock.lastTree!
        // Written only of more taps than one.
        expect(String(decoding: FlatTreeEncoder().encode(root: tree), as: UTF8.self).contains("tapCount"),
               "a double tap with a place is still one (decoded: \(decoded))")
        Runtime.run(in: drawn) {
            Renderer.bind(MockRenderer())
            drawn.start(host: StubHost(), width: 100, height: 220)
            drawn.drawTree(root: tree)
        }
        @MainActor func send(_ kind: Int, _ x: Double, _ y: Double) {
            Runtime.run(in: drawn) { drawn.pointerEvent(kind: kind, x: x, y: y) }
            for (id, value) in events { encoder.handlers[id]?(value) }
            events.removeAll()
        }
        for (name, top, start) in [("local", 20.0, CGPoint(x: 30, y: 5)), ("window", 60.0, CGPoint(x: 30, y: 65))] {
            drags = [:]
            send(0, 30, top + 5)
            expect(drags[name]?.count == 1 && drags[name]?[0].startLocation == start && drags[name]?[0].location == start,
                   "a press begins a drag with no least distance, at its place (\(name), decoded: \(decoded)): \(drags)")
            send(1, 30, top + 5)
            expect(drags[name + " end"]?.count == 1 && drags[name + " end"]?[0].translation == .zero,
                   "a still press ends its drag (\(name), decoded: \(decoded))")
            send(0, 30, top + 5)
            send(2, 50, top + 15)
            let last = drags[name]?.last
            expect(last?.startLocation == start && last?.location == CGPoint(x: start.x + 20, y: start.y + 10)
                       && last?.translation == CGSize(width: 20, height: 10),
                   "a drag says where it is (\(name), decoded: \(decoded)): \(String(describing: last))")
            send(1, 50, top + 15)
        }
        taps = [:]
        for y in [105.0, 150.0] { send(0, 12, y); send(1, 12, y) }
        expect(taps["local"] == [CGPoint(x: 12, y: 5)] && taps["window"] == [CGPoint(x: 12, y: 150)],
               "a tap says where it was (decoded: \(decoded)): \(taps)")
    }

    // A host from before that sends the travel alone, and a press with no place.
    let encoder = FlatTreeEncoder()
    _ = encoder.encode(root: mock.lastTree!)
    drags = [:]
    taps = [:]
    for id in encoder.handlers.keys where id.hasSuffix(".drag") { encoder.handlers[id]?("changed:3,4") }
    expect(drags["local"]?.last?.location == CGPoint(x: 3, y: 4), "an older host's drag still arrives")
    for id in encoder.handlers.keys where id.hasSuffix(".tap") { encoder.handlers[id]?("") }
    expect(taps["local"] == [.zero] && taps["window"] == [.zero], "a press with no place still taps")
}

@MainActor
func checkDrawnDragRecognition(_ mock: MockRenderer) {
    var changes: [DragGesture.Value] = []
    var ends: [DragGesture.Value] = []
    var taps: [CGPoint] = []
    func drag(_ distance: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: distance)
            .onChanged { changes.append($0) }
            .onEnded { ends.append($0) }
    }
    Runtime.shared.installRootView {
        VStack(spacing: 0) {
            Rectangle().frame(width: 180, height: 40)
                .gesture(drag(12.5))
                .onTapGesture { (point: CGPoint) in taps.append(point) }
            HStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    Rectangle().frame(width: 200, height: 40)
                        .gesture(drag(0))
                        .offset(x: -30)
                }
                .frame(width: 100, height: 40)
                Rectangle().frame(width: 80, height: 40)
                    .onTapGesture { (point: CGPoint) in taps.append(point) }
            }
        }
        .frame(width: 180, height: 80)
    }
    Runtime.shared.start(host: StubHost(), width: 180, height: 80)
    for decoded in [false, true] {
        changes = []
        ends = []
        taps = []
        let encoder = FlatTreeEncoder()
        var events: [(String, String)] = []
        let decoder = FlatTreeDecoder { events.append(($0, $1)) }
        let drawn = Runtime()
        let tree = decoded ? decoder.decode(bytes: encoder.encode(root: mock.lastTree!)) : mock.lastTree!
        Runtime.run(in: drawn) {
            Renderer.bind(MockRenderer())
            drawn.start(host: StubHost(), width: 180, height: 80)
            drawn.drawTree(root: tree)
        }
        @MainActor func send(_ kind: Int, _ x: Double, _ y: Double) {
            Runtime.run(in: drawn) { drawn.pointerEvent(kind: kind, x: x, y: y) }
            for (id, value) in events { encoder.handlers[id]?(value) }
            events.removeAll()
        }
        send(0, 20, 10)
        send(1, 20, 10)
        expect(changes.isEmpty && ends.isEmpty && taps == [CGPoint(x: 20, y: 10)],
               "a still press taps without ending an unrecognized drag")
        send(0, 20, 10)
        send(2, 30, 14)
        expect(changes.isEmpty, "a fractional minimum uses distance from the original press")
        send(2, 27.5, 20)
        send(1, 32, 24)
        expect(changes.count == 1 && changes.first?.startLocation == CGPoint(x: 20, y: 10)
               && changes.first?.translation == CGSize(width: 7.5, height: 10)
               && ends.first?.location == CGPoint(x: 32, y: 24) && taps.count == 1,
               "crossing the minimum delivers the full movement and supersedes the tap")
        send(0, 20, 10)
        send(2, 24, 12)
        send(3, 24, 12)
        send(0, 125, 55)
        send(1, 125, 55)
        expect(changes.count == 1 && ends.count == 1 && taps.count == 2
               && taps.last == CGPoint(x: 25, y: 15),
               "a cancelled press and the clipped part of a scroll cannot take the neighboring tap")
        send(0, 5, 55)
        send(2, 110, 55)
        send(1, 142, 55)
        expect(ends.count == 2 && ends.last?.startLocation == CGPoint(x: 35, y: 15)
               && ends.last?.location == CGPoint(x: 172, y: 15) && taps.count == 2,
               "capture keeps the full local frame outside the initial scroll viewport")

        changes = []
        ends = []
        taps = []
        let saved = stubHostNow
        defer { stubHostNow = saved }
        stubHostNow = 1
        for terminal in [3, 1] {
            send(0, 20, 10)
            stubHostNow += 0.25 // Let the press age out of the 100 ms velocity window.
            send(2, 30, 14)
            stubHostNow += 0.0625
            send(terminal, 32, 24)
            if terminal == 3 {
                expect(changes.isEmpty && ends.isEmpty && taps.isEmpty,
                       "cancellation past the threshold cannot start a drag")
            }
        }
        expect(taps.isEmpty && changes.count == 1 && ends.count == 1
               && changes.first?.translation == CGSize(width: 12, height: 14)
               && ends.first?.location == changes.first?.location,
               "crossing the minimum on release changes and ends the drag instead of tapping")
        if !decoded {
            // The last (2, 10) points in 1/16 s project another (8, 40) points.
            let prediction = CGSize(width: 20, height: 54)
            expect(changes.first?.predictedEndTranslation == prediction && ends.first?.predictedEndTranslation == prediction,
                   "the release flick predicts from the movement before recognition")
        }
    }
}

@MainActor
func checkDragReset(_ mock: MockRenderer) {
    Runtime.shared.installRootView {
        VStack {
            Text("Local").gesture(DragGesture())
            Text("Global").gesture(DragGesture(coordinateSpace: .global))
            Text("Named").gesture(DragGesture(coordinateSpace: .named("board")))
        }
    }
    Runtime.shared.start(host: StubHost(), width: 200, height: 200)
    let drags = flatNodes(lastFlatTree(mock)) { $0.drag != nil }
    expect(drags.count == 3 && param(drags[0], "dragSpace") == nil &&
           param(drags[1], "dragSpace") == "global" && param(drags[2], "dragSpace") == "global",
           "global and named drags use screen coordinates, local drags stay local")

    for decoded in [false, true] {
        var ends = 0
        Runtime.shared.installRootView { UpdatingDrag(ended: { ends += 1 }) }
        Runtime.shared.start(host: StubHost(), width: 200, height: 200)
        let encoder = FlatTreeEncoder()
        var events: [(String, String)] = []
        let decoder = FlatTreeDecoder { events.append(($0, $1)) }
        let drawn = Runtime()
        let tree = decoded ? decoder.decode(bytes: encoder.encode(root: mock.lastTree!)) : mock.lastTree!
        Runtime.run(in: drawn) {
            Renderer.bind(MockRenderer())
            drawn.start(host: StubHost(), width: 200, height: 200)
            drawn.drawTree(root: tree)
        }
        @MainActor func send(_ kind: Int, _ x: Double) {
            Runtime.run(in: drawn) { drawn.pointerEvent(kind: kind, x: x, y: 100) }
            for (id, value) in events { encoder.handlers[id]?(value) }
            events.removeAll()
            Runtime.shared.setNeedsRender()
            Runtime.shared.renderFrame()
        }
        for end in [3, 1] {
            send(0, 60)
            send(2, 100)
            expect(findTextInTree(mock.lastTree!, "Moving"), "drag updates gesture state (decoded: \(decoded))")
            send(end, 100)
            expect(findTextInTree(mock.lastTree!, "Idle"), "drag resets gesture state on \(end) (decoded: \(decoded))")
            expect(ends == (end == 3 ? 0 : 1), "only a completed drag calls onEnded (decoded: \(decoded))")
        }
    }
}

/// Exercise the placed text, not just the scroll model. The logical offset
/// stays in bounds while a finger or a returning spring displaces the content.
@MainActor
func checkScrollEdges(_ mock: MockRenderer) {
    let saved = stubHostNow
    defer { stubHostNow = saved }
    for horizontal in [false, true] {
        stubHostNow = 1
        Runtime.shared.installRootView {
            ScrollView(horizontal ? .horizontal : .vertical) {
                if horizontal {
                    HStack(spacing: 0) {
                        Text("First").frame(width: 120)
                        Color.clear.frame(width: 240)
                        Text("Last").frame(width: 120)
                    }
                } else {
                    VStack(spacing: 0) {
                        Text("First").frame(height: 120)
                        Color.clear.frame(height: 240)
                        Text("Last").frame(height: 120)
                    }
                }
            }
            .onScrollPhaseChange { _, _, _ in }
        }
        Runtime.shared.start(host: StubHost(), width: 240, height: 240)
        var idle: [[Double]] = []
        let decoder = FlatTreeDecoder { _, value in
            let parts = value.split(separator: ";")
            if parts.count > 1, parts[0] == "idle" {
                idle.append(parts[1].split(separator: ",").compactMap { Double($0) })
            }
        }
        let tree = decoder.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
        let drawn = Runtime()
        let host = StubHost()
        var centers: [String: Double] = [:]
        host.onTextCenter = { text, x, y in centers[text] = horizontal ? x : y }
        Runtime.run(in: drawn) {
            Renderer.bind(MockRenderer())
            drawn.start(host: host, width: 240, height: 240)
            @MainActor func frame(_ elapsed: Double = 0) {
                stubHostNow += elapsed
                centers.removeAll()
                drawn.drawTree(root: decoder.prepareForDrawing(tree))
            }
            @MainActor func pointer(_ kind: Int, _ value: Double) {
                drawn.pointerEvent(kind: kind, x: horizontal ? value : 80, y: horizontal ? 80 : value)
            }
            frame()
            expect(near(centers["First"], 60), "starts at leading edge: \(centers)")
            pointer(0, 60)
            stubHostNow += 0.04
            pointer(2, 140)
            frame()
            let pulled = centers["First"] ?? 0
            expect(pulled > 60 && pulled < 140, "resisted leading pull (horizontal: \(horizontal)): \(centers)")
            pointer(2, 100)
            frame()
            let halfway = centers["First"] ?? 0
            expect(halfway > 60 && halfway < pulled, "reversal unwinds resistance before scrolling")
            pointer(2, 40)
            frame()
            expect(near(centers["First"], 40), "crossing the edge preserves the leftover drag")
            pointer(2, 140)
            frame()
            expect(near(centers["First"], pulled), "same pull at any event cadence")
            pointer(3, 140)
            frame(0.04)
            let returning = centers["First"] ?? 0
            expect(returning > 60 && returning < pulled, "cancel starts a spring back")
            pointer(0, 100)
            frame(0.25)
            expect(near(centers["First"], returning), "a stationary touch holds the return at its visible position")
            pointer(1, 100)
            frame(0.8)
            expect(near(centers["First"], 60), "lifting without a move lets the spring settle")

            @MainActor func fling(hz: Int) -> Double {
                drawn.wheelEvent(x: 80, y: 80, deltaX: horizontal ? 220 : 0, deltaY: horizontal ? 0 : 220)
                frame()
                expect(near(centers["Last"], 200), "wheel scrolls normally: \(centers)")
                pointer(0, 200)
                let interval = 1 / Double(hz)
                for i in 1...(hz / 30) {
                    stubHostNow += interval
                    pointer(2, 200 - 450 * interval * Double(i))
                }
                pointer(1, 185)
                for _ in 0..<(hz / 20) { frame(interval) }
                let end = centers["Last"] ?? 180
                expect(end < 180 && end > 120, "fling carries momentum through the edge at \(hz) Hz: \(centers)")
                return end
            }
            let end60 = fling(hz: 60)
            frame(0.8)
            expect(near(centers["Last"], 180), "the last item returns fully into view")
            drawn.wheelEvent(x: 80, y: 80, deltaX: horizontal ? -240 : 0, deltaY: horizontal ? 0 : -240)
            let end120 = fling(hz: 120)
            expect(near(end60, end120), "same displacement at 60 and 120 Hz: \(end60) vs \(end120)")
            let axis = horizontal ? 0 : 1
            idle.removeAll()
            let fractional = 240.0 - 0.000_000_1
            drawn.resize(width: horizontal ? fractional : 240, height: horizontal ? 240 : fractional)
            frame()
            expect(near(centers["Last"], end120) && idle.isEmpty,
                   "fractional edge rounding preserves the spring on either axis")
            drawn.resize(width: horizontal ? 210 : 240, height: horizontal ? 240 : 210)
            frame()
            expect(near(centers["Last"], 180), "a former edge in the interior loses its spring")
            expect(idle.count == 1 && idle[0].count == 10 && idle[0][axis] == 240 && idle[0][axis + 4] == 210,
                   "idle uses this frame's smaller viewport: \(idle)")
            drawn.resize(width: 240, height: 240)
            frame()
            drawn.wheelEvent(x: 80, y: 80, deltaX: horizontal ? 60 : 0, deltaY: horizontal ? 0 : 60)
            frame()
            expect(near(centers["Last"], 180), "wheel events don't add touch elasticity")

            pointer(0, 160)
            pointer(2, 90)
            pointer(1, 90)
            idle.removeAll()
            drawn.resize(width: horizontal ? 300 : 240, height: horizontal ? 240 : 300)
            frame()
            expect(idle.count == 1 && idle[0].count == 10 && idle[0][axis] == 180 && idle[0][axis + 4] == 300,
                   "resize reports idle immediately with the clamped offset and new viewport: \(idle)")
            frame(0.8)
            expect(idle.count == 1, "the cancelled spring does not report idle twice")
        }
    }
}

/// A short vertical view must not steal its parent's drags unless explicitly
/// told to bounce on the vertical axis. The host needs the modifier too.
@MainActor
func checkBouncePolicy(_ mock: MockRenderer) {
    let saved = stubHostNow
    defer { stubHostNow = saved }
    for mode in 0...3 {
        Runtime.shared.installRootView {
            ScrollView {
                Text("Short").frame(height: 60)
            }
            .scrollBounceBehavior(mode == 0 ? .basedOnSize : .always,
                                  axes: mode == 1 ? .horizontal : .vertical)
            .scrollDisabled(mode == 3)
        }
        Runtime.shared.start(host: StubHost(), width: 240, height: 240)
        let root = mock.lastTree!
        let decoder = FlatTreeDecoder { _, _ in }
        for tree in [root, decoder.decode(bytes: FlatTreeEncoder().encode(root: root))] {
            let runtime = Runtime()
            let host = StubHost()
            var y = 0.0
            host.onTextCenter = { _, _, center in y = center }
            Runtime.run(in: runtime) {
                Renderer.bind(MockRenderer())
                runtime.start(host: host, width: 240, height: 240)
                @MainActor func draw() { runtime.drawTree(root: decoder.prepareForDrawing(tree)) }
                draw()
                let rest = y
                runtime.pointerEvent(kind: 0, x: 60, y: 30)
                runtime.pointerEvent(kind: 2, x: 60, y: 90)
                draw()
                expect(mode == 2 ? y > rest : near(y, rest), "short scroll bounce policy \(mode): \(rest) -> \(y)")
                runtime.pointerEvent(kind: 1, x: 60, y: 90)
                stubHostNow += 1
                draw()
                expect(near(y, rest), "a released short scroll settles")
            }
        }
    }
}

/// A touch arrests inertia in its own pane. A pause or cancellation ends
/// the gesture without reviving the previous motion or activating the row.
@MainActor
func checkScrollRelease(_ mock: MockRenderer) {
    let saved = stubHostNow
    defer { stubHostNow = saved }
    stubHostNow = 1
    Runtime.shared.installRootView {
        HStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    Text("Moving").frame(height: 160)
                    Color.clear.frame(height: 600)
                }
            }.frame(width: 200)
            ScrollView {
                VStack(spacing: 0) {
                    Text("Tap").frame(height: 160).onTapGesture {}
                    Color.clear.frame(height: 600)
                }
            }.frame(width: 200)
        }
    }
    Runtime.shared.start(host: StubHost(), width: 400, height: 240)
    var taps = 0
    let decoder = FlatTreeDecoder { _, _ in taps += 1 }
    let tree = decoder.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    let drawn = Runtime()
    let host = StubHost()
    var centers: [String: Double] = [:]
    host.onTextCenter = { text, _, y in centers[text] = y }
    Runtime.run(in: drawn) {
        Renderer.bind(MockRenderer())
        drawn.start(host: host, width: 400, height: 240)
        @MainActor func frame() {
            centers.removeAll()
            drawn.drawTree(root: decoder.prepareForDrawing(tree))
        }
        frame()
        drawn.pointerEvent(kind: 0, x: 300, y: 80)
        drawn.pointerEvent(kind: 1, x: 300, y: 80)
        expect(taps == 1, "a completed tap activates the row")
        taps = 0
        drawn.pointerEvent(kind: 0, x: 100, y: 100)
        stubHostNow += 0.04
        drawn.pointerEvent(kind: 2, x: 100, y: 80)
        drawn.pointerEvent(kind: 1, x: 100, y: 80)
        frame()
        drawn.pointerEvent(kind: 0, x: 300, y: 80)
        stubHostNow += 0.04
        frame()
        expect((centers["Moving"] ?? 60) < 60, "a touch in the other pane leaves momentum alone")
        drawn.pointerEvent(kind: 3, x: 300, y: 80)
        drawn.pointerEvent(kind: 1, x: 300, y: 80)
        expect(taps == 0, "cancelled press cannot activate a row on a late up")
        drawn.pointerEvent(kind: 0, x: 100, y: 100)
        let stopped = centers["Moving"]
        stubHostNow += 0.04
        frame()
        expect(centers["Moving"] == stopped, "a touch in the moving pane stops it")
        drawn.pointerEvent(kind: 1, x: 100, y: 100)
        for end in [3, 1] {
            drawn.pointerEvent(kind: 0, x: 300, y: 80)
            stubHostNow += 0.04
            drawn.pointerEvent(kind: 2, x: 300, y: 60)
            if end == 1 { stubHostNow += 0.4 }
            drawn.pointerEvent(kind: end, x: 300, y: 60)
            stubHostNow += 0.04
            frame()
            expect(near(centers["Tap"], end == 3 ? 60 : 40), "cancel or paused release does not fling: \(centers)")
        }
    }
}

/// Shaker's composer bounds a flexible scroll view. Losing the cap
/// lets it take the whole window and pushes the toolbar off the top.
@MainActor
func checkDecodedFrameLimits(_ mock: MockRenderer) {
    let host = StubHost()
    Runtime.shared.installRootView {
        VStack(spacing: 0) {
            Text("Before")
            ScrollView { Text("Draft") }
                .frame(minWidth: 100, maxWidth: 240, minHeight: 36, maxHeight: 92)
            Text("After")
        }
    }
    Runtime.shared.start(host: host, width: 390, height: 760)
    let bytes = FlatTreeEncoder().encode(root: mock.lastTree!)
    let decoded = FlatTreeDecoder { _, _ in }.decode(bytes: bytes)
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: decoded))
    let again = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    let limited = flatNodes(again) {
        param($0, "minW") == "100" && param($0, "maxW") == "240"
            && param($0, "minH") == "36" && param($0, "maxH") == "92"
    }
    expect(limited.count == 1, "all four finite frame limits survive decoding")
    var centers: [String: Double] = [:]
    host.onTextCenter = { text, _, y in centers[text] = y }
    Runtime.shared.drawTree(root: decoded)
    guard let before = centers["Before"], let after = centers["After"] else {
        return expect(false, "both siblings of a capped scroll view remain visible")
    }
    expect(after - before > 36 && after - before < 130, "the bounded scroll view leaves room for its siblings")
}

/// Decorations have child indices in patches, but must not displace a
/// box's content in layout. Exercise all three paths on the retained root.
@MainActor
func checkDecodedLayers(_ mock: MockRenderer) {
    let host = StubHost()
    let encoder = FlatTreeEncoder()
    let decoder = FlatTreeDecoder { _, _ in }
    var suffix = "A"
    var showFront = true
    Runtime.shared.installRootView {
        VStack {
            Text(verbatim: "Body " + suffix)
                .frame(width: 260, height: 120)
                .background(Text(verbatim: "Back " + suffix), alignment: .topLeading)
                .overlay(alignment: .bottomTrailing) {
                    if showFront { Text(verbatim: "Front " + suffix) }
                }
        }
    }
    Runtime.shared.start(host: host, width: 390, height: 760)
    var retained: RenderNode?
    var centers: [String: (Double, Double)] = [:]
    host.onTextCenter = { centers[$0] = ($1, $2) }
    var inserted = false
    var removed = false
    for (value, visible) in [("A", true), ("B", true), ("B", false), ("B", true), ("A", true)] {
        showFront = visible
        suffix = value
        Runtime.shared.setNeedsRender()
        Runtime.shared.renderFrame()
        let bytes = encoder.encodePatch(root: mock.lastTree!)
        let stats = patchStats(bytes)
        if stats.reorders > 0 {
            if visible && stats.inserts > 0 { inserted = true }
            if !visible && stats.inserts == 0 { removed = true }
        }
        let tree = decoder.applyPatch(bytes: bytes, to: retained)
        if let retained { expect(tree === retained, "decoration updates use retained paths") }
        retained = tree
        centers.removeAll()
        Runtime.shared.drawTree(root: tree)
        guard let back = centers["Back " + value], let body = centers["Body " + value] else {
            return expect(false, "the background, content and overlay all draw after a patch")
        }
        expect(back.0 < body.0 && back.1 < body.1, "decoded background stays at the top leading edge")
        if let front = centers["Front " + value] {
            expect(visible && front.0 > body.0 && front.1 > body.1, "overlay stays at the bottom trailing edge")
        } else {
            expect(!visible, "reinserted overlay draws")
        }
    }
    expect(inserted && removed, "the fixture exercises both layer insertion and removal patches")
}

/// Keep the drawn tree between frames, as the desktop and Apple GPU hosts
/// do. Checking the wire alone misses a replacement with a zero-sized frame.
@MainActor
func checkDecodedPatchLayout(_ mock: MockRenderer) {
    let host = StubHost()
    let encoder = FlatTreeEncoder()
    let decoder = FlatTreeDecoder { _, _ in }
    var value = "Off"
    Runtime.shared.installRootView {
        VStack {
            Text("Unchanged")
            HStack {
                Text("Status")
                Text(verbatim: value)
            }
        }
    }
    Runtime.shared.start(host: host, width: 390, height: 844)
    var retained: RenderNode?
    var visible: [String] = []
    host.onVisibleText = { visible.append($0) }
    for next in ["Off", "Bluetooth on", "Off"] {
        if retained != nil {
            value = next
            Runtime.shared.setNeedsRender()
            Runtime.shared.renderFrame()
        }
        let patch = encoder.encodePatch(root: mock.lastTree!)
        let tree = decoder.applyPatch(bytes: patch, to: retained)
        if let retained {
            expect(tree === retained, "the patch keeps the existing root")
        }
        retained = tree
        visible.removeAll()
        Runtime.shared.drawTree(root: tree)
        expect(visible.contains("Unchanged") && visible.contains(next),
               "the retained and replaced labels both draw after a patch (\(visible))")
    }
}

/// Text interpolated with system colours (the Storybook's highlighted code):
/// each run names its colour, so a host with the system's draws its own.
struct NamedRunScreen: View {
    var body: some View {
        let inner = Text("\(Text(verbatim: "plain ").foregroundColor(.primary))\(Text(verbatim: "red").foregroundColor(.red))")
        // Nested, as the Storybook builds a line token by token.
        Text("\(inner)\(Text(verbatim: " more").foregroundColor(.primary))")
    }
}

@MainActor
func checkNamedRuns(_ mock: MockRenderer) {
    Runtime.shared.installRootView { NamedRunScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let text = flatNodes(lastFlatTree(mock)) { $0.kind == .text }.first
    let runs = text.flatMap { param($0, "runs") } ?? "none"
    let named = runs.split(separator: ";").filter { $0.hasSuffix(":primary") }.count
    expect(named == 2 && runs.contains(":red"), "interpolated runs name their system colours, nested too (\(runs))")
}

/// Highlighted Swift on a pane with a background of its own: the plain pieces
/// take the colour given, the others keep their theme's.
@MainActor
func checkHighlighterPlainColor(_ mock: MockRenderer) {
    func runs(_ text: Text) -> [String] {
        Runtime.shared.installRootView { text }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        let node = flatNodes(lastFlatTree(mock)) { $0.kind == .text }.first
        return (node.flatMap { param($0, "runs") } ?? "").split(separator: ";").map(String.init)
    }
    let source = "let speed = 4"
    let usual = runs(SwiftHighlighter.text(source, dark: true))
    let own = runs(SwiftHighlighter.text(source, dark: true, plainColor: .red))
    let plain = usual.indices.filter { usual[$0].hasSuffix(":primary") }
    expect(!plain.isEmpty && plain.count < usual.count, "the listing has plain and coloured pieces (\(usual))")
    expect(own.count == usual.count && usual.indices.allSatisfy { plain.contains($0) ? own[$0].hasSuffix(":red") : own[$0] == usual[$0] },
           "only the plain pieces take the colour given (\(own))")
}

// MARK: onScrollPhaseChange

nonisolated(unsafe) var phaseChanges: [String] = []

struct PhaseScreen: View {
    var body: some View {
        ScrollView {
            VStack {
                ForEach(0..<40, id: \.self) { Text("Row \($0)") }
            }
        }
        .onScrollPhaseChange { old, new, context in
            phaseChanges.append("\(old.debugDescription)>\(new.debugDescription)@\(Int(context.geometry.contentOffset.y))"
                + (context.velocity.map { ",\(Int($0.dy))" } ?? ""))
        }
    }
}

@MainActor
func checkScrollPhases(_ mock: MockRenderer) {
    Runtime.shared.installRootView { PhaseScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let encoder = FlatTreeEncoder()
    let scroll = flatNodes(lastFlatTree(mock, encoder)) { $0.kind == .scroll }.first
    guard let phase = scroll.flatMap({ param($0, "phase") }), let geometry = scroll.flatMap({ param($0, "geometry") }) else {
        expect(false, "a scroll with onScrollPhaseChange asks its host for its phases and geometry")
        return
    }
    Runtime.shared.installTreeHandlers(encoder.handlers)
    // The phase with its geometry, the same phase again (no change), the
    // geometry alone then a phase without it (the last one reported), a
    // velocity, and a name no host sends.
    Runtime.shared.hostViewEvent(id: phase, value: "interacting;0,120,390,1600,390,844,0,0,0,0;")
    Runtime.shared.hostViewEvent(id: phase, value: "interacting")
    Runtime.shared.hostViewEvent(id: geometry, value: "0,300,390,1600,390,844,0,0,0,0")
    Runtime.shared.hostViewEvent(id: phase, value: "decelerating;;0,-900")
    Runtime.shared.hostViewEvent(id: phase, value: "sideways")
    Runtime.shared.hostViewEvent(id: phase, value: "idle")
    let expected = ["idle>interacting@120", "interacting>decelerating@300,-900", "decelerating>idle@300"]
    expect(phaseChanges == expected, "onScrollPhaseChange runs at each change of the host's phase (got \(phaseChanges))")
    expect(ScrollPhase.idle.isScrolling == false && ScrollPhase.tracking.isScrolling && ScrollPhase.animating.isScrolling,
           "every phase but idle is scrolling")
}

// MARK: What Reviews uses: tabular digits, fitting, masks, menus

struct ReviewsAPIScreen: View {
    var body: some View {
        VStack {
            Text("Score: ") + Text("42").monospacedDigit()
            Text("1,234").monospacedDigit()
            Text("A long title").lineLimit(1).minimumScaleFactor(0.5)
            Rectangle().frame(width: 100, height: 50).mask(alignment: .leading) { Circle().frame(width: 50) }
            Menu("Sort") { Button("By name") {} }.menuIndicator(.hidden)
        }
    }
}

/// Someone else's screens as they came (examples/isomer/conformance_screens):
/// what they showed Isomer drew otherwise than an iPhone.
struct FillsAndJoinedFontsScreen: View {
    @State var level = 0.5
    @State var on = true

    var body: some View {
        VStack(alignment: .leading) {
            VStack(alignment: .leading) { Slider(value: $level) }
                .accessibilityIdentifier("slider")
            VStack(alignment: .leading) { ProgressView(value: 0.5) }
                .accessibilityIdentifier("bar")
            VStack(alignment: .leading) { ProgressView() }
                .accessibilityIdentifier("spinner")
            ProgressView("Labelled bar", value: 0.5)
            ProgressView("Labelled spinner")
            Image(systemName: "heart.fill").symbolRenderingMode(.multicolor)
            Image(systemName: "folder").symbolRenderingMode(.hierarchical)
            Toggle("Tinted", isOn: $on).tint(.orange)
            Text("Bold ").font(.system(size: 16, weight: .bold))
                + Text("semibold ").font(.system(size: 16, weight: .semibold))
                + Text("regular ").font(.system(size: 16, weight: .regular))
                + Text("larger ").font(.system(size: 32, weight: .light))
                + Text("around")
            VStack {
                Text("72").font(.system(size: 36)) + Text(" km/h").font(.system(size: 17)) + Text(" on average")
            }
            .font(.body)
        }
        .font(.system(size: 12))
    }
}

@MainActor
func checkFillsAndJoinedFonts(_ mock: MockRenderer) {
    Runtime.shared.installRootView { FillsAndJoinedFontsScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let tree = lastFlatTree(mock)
    func fills(_ id: String) -> Bool? { flatNodes(tree) { param($0, "a11yId") == id }.first?.growW }
    expect(fills("slider") == true, "a stack holding a slider takes the width it is offered")
    expect(fills("bar") == true, "a stack holding a progress bar takes the width it is offered")
    expect(fills("spinner") == false, "a stack holding a spinner is its size")
    func label(_ words: String) -> String? { flatNodes(tree) { $0.v == words }.first.flatMap { param($0, "colorName") } }
    expect(label("Labelled bar") == "primary" && label("Labelled spinner") == "secondary",
           "a bar's label is the text's colour, a spinner's secondary")
    func symbol(_ name: String) -> [String?] {
        flatNodes(tree) { param($0, "symbol") == name }.first.map { [param($0, "symbolMode"), param($0, "colorName")] } ?? []
    }
    expect(symbol("heart.fill") == ["multicolor", "red"] && symbol("folder") == ["hierarchical", "primary"],
           "a symbol's rendering mode goes with it, a multicolour one's own colour too")
    let toggle = flatNodes(tree) { $0.view == "toggle" }.first
    expect(toggle.flatMap { param($0, "tint") } != nil, "a toggle's switch has its tint")
    let runs = flatNodes(tree) { ($0.v ?? "").hasPrefix("Bold ") }.first.flatMap { param($0, "runs") } ?? "none"
    let flags = runs.split(separator: ";").map { String($0.split(separator: ":", omittingEmptySubsequences: false).dropFirst().first ?? "") }
    expect(flags == ["", "bw600", "w400", "w300z32", "w400z12"], "each part of a joined text keeps its own font (\(runs))")
    let styles = flatNodes(tree) { ($0.v ?? "").hasPrefix("72") }.first.flatMap { param($0, "runStyles") }
    expect(styles == ";;body", "a part with no font of its own has its surroundings' text style (\(styles ?? "none"))")
}

@MainActor
func checkReviewsAPIs(_ mock: MockRenderer) {
    Runtime.shared.installRootView { ReviewsAPIScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let tree = lastFlatTree(mock)
    let joined = flatNodes(tree) { $0.kind == .text && $0.v == "Score: 42" }.first.flatMap { param($0, "runs") } ?? "none"
    let joinedRuns = joined.split(separator: ";").map { $0.split(separator: ":").dropFirst().first ?? "" }
    expect(joinedRuns.count == 2 && !joinedRuns[0].contains("t") && joinedRuns[1].contains("t"),
           "monospacedDigit() on one side of a + reaches its run alone (\(joined))")
    expect(flatNodes(tree) { $0.v == "1,234" && param($0, "tnum") == "1" }.count == 1, "a Text's monospacedDigit() is tabular")
    expect(flatNodes(tree) { $0.v == "A long title" && param($0, "minScale") == "0.5" }.count == 1, "minimumScaleFactor rides its text")
    let masks = flatNodes(tree) { param($0, "layer") == "mask" }
    expect(masks.count == 1 && masks.first.flatMap { param($0, "layerAlign") }?.hasPrefix("start") == true,
           "a mask is a layer of its view, at its alignment (\(masks.compactMap { param($0, "layerAlign") }))")
    expect(flatNodes(tree) { param($0, "indicator") == "hidden" }.count == 1, "menuIndicator(.hidden) rides its menu")
}

@MainActor
func checkAPIAdditions(_ mock: MockRenderer) {
    checkReviewsAPIs(mock)
    checkFillsAndJoinedFonts(mock)
    checkNamedRuns(mock)
    checkScrollPhases(mock)
    checkDecodedTransforms(mock)
    checkDecodedPatchLayout(mock)
    checkDecodedSpacerAxis(mock)
    checkDecodedSymbol(mock)
    checkDecodedLabelStyles(mock)
    checkDecodedFontStyles(mock)
    checkDecodedMaterialStyles()
    checkDecodedTextColors(mock)
    checkJoinedTextColors(mock)
    checkTextBlockColors()
    checkDecodedLayerGeometry(mock)
    checkDecodedFrameLimits(mock)
    checkDecodedScrollPanes(mock)
    checkDecodedNestedScroll(mock)
    checkNestedListScroll(mock)
    checkAutomaticListMetrics(mock)
    checkOverlappingScrollEdges(mock, .fractional)
    checkOverlappingScrollEdges(mock, .fitting)
    checkOverlappingScrollEdges(mock, .horizontal)
    checkScrollRelease(mock)
    checkScrollEdges(mock)
    checkBouncePolicy(mock)
    checkDragReset(mock)
    checkGesturePlaces(mock)
    checkDrawnDragRecognition(mock)
    checkMagnifyReset(mock)
    checkDecodedLayers(mock)
    checkDecodedSheet(mock)
    checkSheetFocus(mock)
    checkRuntimeConnection(mock)
    checkDerivedStyles(mock)
    checkDisabledButton(mock)
    checkButtonInItsOwnStyle(mock)
    checkHostModifiers(mock)
    checkSecureField(mock)
    checkDisabledFields(mock)
    checkKeyboardType(mock)
    checkSliderStep(mock)
    checkSliderEditing(mock)
    checkStepperEditing(mock)
    checkContentShape(mock)
    checkClipped(mock)
    checkFieldAppFont(mock)
    checkDecodedFields(mock)
    checkDrawnInput(mock)
    checkItemSheet(mock)
    checkBindingForEach(mock)
    checkRowTraitsInModifier(mock)
    checkEnvironmentValues(mock)
    checkAttributedText(mock)
    checkRowSeparatorTrait(mock)
    checkTextFieldSelection(mock)
    checkDocumentLayout()
    checkFlowEditor(mock)
    checkContainerInput(mock)
    checkReadingPages(mock)
    checkPageCommands(mock)
    checkDrawnSelection(mock)
    checkComponentStyleBinding()
    checkToggleStyles(mock)
    checkGroupBoxes(mock)
    checkControlGroups(mock)
    checkOutlineRows(mock)
    checkAroundViews(mock)
    checkAroundWholeContent(mock)
    checkViewsOfSeveralGone(mock)
    checkViewsThatShowThemselves(mock)
    checkKeysBetweenFrames(mock)
    checkReaderPresentations(mock)
    checkDrawnReaderPresentations(mock)
    checkFrameWork(mock)
    checkOutdatedBuilds(mock)
    checkToolbarViews(mock)
    checkPictureSizes(mock)
    checkRowBaselines(mock)
    checkRowsChosenByID(mock)
    checkComponentStyles()
    checkNamedTextOpacity()
    checkSymbolSizing()
    checkSymbolOutlines()
    checkHighlighterPlainColor(mock)
    checkDisabledSegmentHitTesting()
    checkSwiftButtons()
    checkSwiftSegments()
    checkComposeControls()
    checkWebPage(mock)
    checkAccessibilityText(mock)
    checkReduceMotion(mock)
    checkDisplayScale(mock)
    checkScaleMeasurementCache()
    checkTemplateImages(mock)
    checkPathArcs()
    checkDragPrediction()
    checkBackButtonHidden(mock)
    checkComposePageHeader(scale: 2.75, rtl: false)
    checkComposePageHeader(scale: 2.625, rtl: true)
    checkComposePageHeader(scale: 2.5625, rtl: false)
    checkScaledMaterialHeadline()
    checkRetainedMaterialHeadline()
    checkToolbarVisibility(mock)
    checkDividers(mock)
    checkTabBadges(mock)
    checkFieldEditor(mock)
    checkFieldKeyPresses(mock)
    checkFieldsLeft()
    checkGeometryReaderPlacement(mock)
    checkGeometryControlPlacement()
    checkPrincipalTitleView(mock)
    checkPlacedBarItems(mock)
    checkIconFontBarItem(mock)
    checkToolbarBackground(mock)
    checkNavigationLevelKeys(mock)
    checkPathInFrame(mock)
    checkGesturePriorities(mock)
}

// MARK: GroupBox

@MainActor
func checkGroupBoxes(_ mock: MockRenderer) {
    struct Ruled: GroupBoxStyle {
        func makeBody(configuration: Configuration) -> some View {
            VStack { configuration.label; Text("ruled"); configuration.content }
        }
    }
    struct Captioned: GroupBoxStyle {
        func makeBody(configuration: Configuration) -> some View {
            VStack { Text("caption"); GroupBox(configuration) }
        }
    }
    struct Screen: View {
        @State private var agreed = false
        var body: some View {
            VStack {
                GroupBox("Terms") {
                    Toggle("Agree", isOn: $agreed)
                    Text(agreed ? "agreed" : "not yet")
                }
                GroupBox { Text("no title") }
                GroupBox { GroupBox("Inner") { Text("deep") } } label: { Label("Outer", systemImage: "star") }
            }
        }
    }
    func show(_ view: some View) -> HostFrame {
        Runtime.shared.installRootView { view }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        return HostFrame(mock.lastTree!)
    }
    func boxes(_ frame: HostFrame) -> [IsoFlat_Node] { flatNodes(frame.root) { param($0, "native") == "groupbox" } }
    func part(_ name: String, _ box: IsoFlat_Node) -> [IsoFlat_Node] { flatNodes(box) { param($0, "part") == name } }

    var frame = show(Screen())
    let all = boxes(frame)
    expect(all.count == 4, "four boxes, one inside another: \(all.count)")
    if all.count == 4 {
        expect(part("label", all[0]).count == 1 && findText(part("label", all[0])[0], "Terms")
                   && findText(part("content", all[0])[0], "not yet"), "a box has its label and its content")
        expect(part("label", all[1]).isEmpty && findText(part("content", all[1])[0], "no title"), "a box without a label has none")
        expect(findText(part("label", all[2])[0], "Outer") && findText(part("label", all[3])[0], "Inner")
                   && findText(all[3], "deep"), "a box inside a box keeps its own label")
        expect(flatNodes(all[1]) { $0.expandW }.isEmpty && !flatNodes(all[3]) { $0.expandW }.isEmpty,
               "only a box with a label takes the width")
        expect(param(all[2], "bgName") == "groupBoxBackground" && param(all[3], "bgName") == "groupBoxInner",
               "a box in a box has a ground of its own: \(param(all[3], "bgName") ?? "none")")
    }
    frame.send(frame.hostViews("toggle").first?.edit, "1")
    frame = HostFrame(mock.lastTree!)
    expect(frame.shows("agreed"), "a control in a box works")

    // The depth is the box's own, whatever style is set on the way, and
    // stays through a rebuild of the inner box alone.
    struct Counter: View {
        @State private var on = false
        var body: some View { GroupBox("Inner") { Toggle("On", isOn: $on); Text(on ? "yes" : "no") } }
    }
    func grounds(_ frame: HostFrame) -> [String] { boxes(frame).map { param($0, "bgName") ?? "none" } }
    frame = show(GroupBox { GroupBox { Counter() }.groupBoxStyle(.automatic) })
    let three = ["groupBoxBackground", "groupBoxInner", "groupBoxInnermost"]
    expect(grounds(frame) == three, "three boxes deep: \(grounds(frame))")
    frame.send(frame.hostViews("toggle").first?.edit, "1")
    frame = HostFrame(mock.lastTree!)
    expect(frame.shows("yes") && grounds(frame) == three, "a rebuilt inner box keeps its ground: \(grounds(frame))")

    // An app's style makes the box; the style around draws one inside it.
    frame = show(VStack {
        GroupBox("One") { Text("first") }.groupBoxStyle(Ruled())
        GroupBox("Two") { Text("second") }.groupBoxStyle(Captioned())
        VStack { GroupBox("Three") { Text("third") }.groupBoxStyle(Captioned()) }.groupBoxStyle(Ruled())
        GroupBox("Four") { Text("fourth") }.groupBoxStyle(.automatic).groupBoxStyle(Ruled())
    })
    expect(boxes(frame).count == 2 && countFlatTexts(frame.root, "ruled") == 2 && countFlatTexts(frame.root, "caption") == 2,
           "styles draw boxes and nest: \(boxes(frame).count)")
    for text in ["One", "first", "Two", "second", "Three", "third", "Four", "fourth"] {
        expect(countFlatTexts(frame.root, text) == 1, "\(text) is shown once")
    }
}

// MARK: ToggleStyle

/// An app's style that keeps the switch and adds a caption beside it.
struct CaptionedSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            Text(configuration.isOn ? "caption on" : "caption off")
            Toggle(configuration)
        }
    }
}

/// An app's style with no switch at all: a button that flips the value.
struct TapToFlipStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack {
                configuration.label
                Text(configuration.isOn ? "is ON" : "is OFF")
            }
        }
    }
}

struct ToggleStyleScreen: View {
    @State private var alpha = false
    @State private var beta = true
    var body: some View {
        VStack {
            Toggle("Alpha", isOn: $alpha).toggleStyle(CaptionedSwitchStyle())
            Toggle("Beta", isOn: $beta).toggleStyle(TapToFlipStyle())
            Toggle("Gamma", isOn: .constant(true)).toggleStyle(.switch)
            Toggle("Delta", isOn: .constant(false))
            // Styles compose: the captioned style's inner Toggle is drawn
            // by the style around it.
            VStack {
                Toggle("Epsilon", isOn: .constant(false)).toggleStyle(CaptionedSwitchStyle())
            }
            .toggleStyle(TapToFlipStyle())
        }
    }
}

@MainActor
func checkToggleStyles(_ mock: MockRenderer) {
    let verifying = Runtime.shared.verifyPartialFrames
    Runtime.shared.verifyPartialFrames = true
    defer { Runtime.shared.verifyPartialFrames = verifying }
    let mismatches = Runtime.shared.partialMismatches
    Runtime.shared.installRootView { ToggleStyleScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    var frame = HostFrame(mock.lastTree!)
    let switches = frame.hostViews("toggle")
    expect(switches.count == 3, "the captioned style's inner Toggle, .switch and the default draw switches; the button styles none (got \(switches.count))")
    expect(countFlatTexts(frame.root, "caption off") == 2 && frame.shows("Alpha"), "a custom style's body replaces the toggle, its inner Toggle keeping the label")
    expect(frame.shows("Beta") && frame.shows("is ON"), "the button style shows its label and state")
    expect(frame.tapTarget("Epsilon") != nil && frame.shows("is OFF"), "a style's inner Toggle takes the style around it")
    // The inner switch flips the style's binding.
    frame.send(switches.first?.edit, "1")
    frame = HostFrame(mock.lastTree!)
    expect(frame.shows("caption on"), "the inner switch writes through the configuration's binding")
    // The button style flips its own.
    frame.tap("is ON")
    frame = HostFrame(mock.lastTree!)
    expect(frame.shows("is OFF"), "a custom style's button flips $isOn")
    // A custom outer button style should build the same marker around
    // the toggle as around an ordinary button.
    struct Marked: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack { configuration.label; Text("style marker") }
        }
    }
    Runtime.shared.installRootView {
        VStack {
            Button("Reference") {}.buttonStyle(Marked())
            Toggle("Styled", isOn: .constant(false)).toggleStyle(.button).buttonStyle(Marked())
        }
    }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    frame = HostFrame(mock.lastTree!)
    let reference = flatNodes(frame.root) { $0.tap != nil && findText($0, "Reference") }
    expect(reference.count == 1 && countFlatTexts(reference[0], "style marker") == 1,
           "the ordinary button builds its custom style")
    let styled = flatNodes(frame.root) { param($0, "buttonToggle") != nil }
    expect(styled.count == 1 && findText(styled[0], "Styled") && styled[0].tap != nil,
           "the button-style toggle keeps its label and tap")
    expect(styled.first.map { countFlatTexts($0, "style marker") } == 1,
           "the button-style toggle builds its enclosing ButtonStyle once")
    checkAppStyledToggles(mock)
    checkNestedPrimitiveToggleStyles(mock)
    checkStyledTogglePress(mock)
    checkKeptToggleStyles(mock)
    checkKeptControlStyles(mock)
    checkButtonPresses(mock)
    checkStyleProperties(mock)
    checkStylePropertiesReadLater()
    // Host evidence must distinguish a button-style toggle from an
    // ordinary button of the same appearance, even after a partial update.
    struct Buttons: View {
        @State private var active = false
        var body: some View {
            VStack {
                Toggle("Bold", isOn: $active).toggleStyle(.button)
                Button("Ordinary") {}.buttonStyle(.bordered)
                Toggle("Fixed", isOn: .constant(false)).toggleStyle(.button).buttonStyle(.bordered)
                Toggle("Disabled", isOn: .constant(true)).toggleStyle(.button).disabled(true)
            }
        }
    }
    Runtime.shared.installRootView { Buttons() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let initialButtons = flatNodes(HostFrame(mock.lastTree!).root) { param($0, "button") != nil }
    let initialKeys = initialButtons.map(\.key)
    let initialTaps = initialButtons.map(\.tap)
    for value in ["0", "1", "0"] {
        frame = HostFrame(mock.lastTree!)
        let items = flatNodes(frame.root) { param($0, "button") != nil }
        expect(items.map(\.key) == initialKeys && items.map(\.tap) == initialTaps,
               "selection keeps the same button keys and tap targets")
        expect(items.map { param($0, "buttonToggle") } == [value, nil, "0", "1"],
               "only button-style toggles carry their current selection")
        expect(items.map { param($0, "button") } == [value == "1" ? "borderedProminent" : "bordered",
                                                     "bordered", "bordered", "borderedProminent"],
               "button fallback still works on a host without toggle support")
        expect(items.last.map { param($0, "disabled") == "1" } == true, "disabled selection stays disabled")
        expect(items.map { param($0, "toggleButtonStyle") } == [nil, nil, "bordered", nil],
               "explicit outer style stays separate from the fallback")
        frame.tap("Fixed")
        frame = HostFrame(mock.lastTree!)
        expect(flatNodes(frame.root) { param($0, "buttonToggle") != nil }.map { param($0, "buttonToggle") }
               == [value, "0", "1"], "refused writes leave the app in charge of selection")
        if let tap = frame.tapTarget("Bold") {
            Runtime.shared.installTreeHandlers(frame.encoder.handlers)
            Runtime.shared.hostViewEvent(id: tap, value: "")
            Runtime.shared.hostViewEvent(id: tap, value: "")
            Runtime.shared.renderFrame()
            frame = HostFrame(mock.lastTree!)
            expect(flatNodes(frame.root) { param($0, "buttonToggle") != nil }.first.map {
                param($0, "buttonToggle") == value
            } == true, "two taps before the next frame cancel out")
        } else {
            expect(false, "active button-style toggle has a tap")
        }
        frame.tap("Bold")
    }
    expect(Runtime.shared.partialMismatches == mismatches, "frames built in place match whole builds")
}

@MainActor
private func checkNestedPrimitiveToggleStyles(_ mock: MockRenderer) {
    // Each of the two controls should visit both styles exactly once.
    // Cap the number of forwards even when a style sees itself again.
    final class Probe {
        var entries = [String]()
        var writes = [Bool]()
        var actions = [String]()
        func enter(_ name: String) -> Bool {
            entries.append(name)
            return entries.count <= 4
        }
    }
    struct Forward: PrimitiveButtonStyle {
        let name: String
        let probe: Probe
        func makeBody(configuration: Configuration) -> some View {
            if probe.enter(name) {
                Button(configuration)
            } else {
                Text("Reentered " + name)
            }
        }
    }
    let probe = Probe()
    let selected = Binding<Bool>(get: { probe.writes.last ?? false }, set: { probe.writes.append($0) })
    Runtime.shared.installRootView {
        VStack {
            VStack {
                Toggle("Target", isOn: selected).toggleStyle(.button)
                Button("Sibling") { probe.actions.append("sibling") }
            }
            .buttonStyle(Forward(name: "Inner", probe: probe))
            .buttonStyle(Forward(name: "Outer", probe: probe))
            .buttonStyle(.plain)
            Button("Outside") { probe.actions.append("outside") }
        }
        .buttonStyle(.borderless)
    }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let frame = HostFrame(mock.lastTree!)
    expect(probe.entries == ["Inner", "Outer", "Inner", "Outer"],
           "the Toggle consumes both styles once and restores them for its sibling, got \(probe.entries)")
    let taps = flatNodes(frame.root) { $0.tap != nil }
    expect(taps.count == 3 && taps.compactMap { param($0, "button") } == ["plain", "plain", "borderless"],
           "the Toggle delegates to the next style and leaves the outside button unchanged")
    let keys = ["Target", "Sibling", "Outside"].compactMap { frame.tapTarget($0) }
    guard keys.count == 3 && Set(keys).count == 3 else {
        return expect(false, "the Toggle and its siblings need distinct taps")
    }
    Runtime.shared.installTreeHandlers(frame.encoder.handlers)
    Runtime.shared.hostViewEvent(id: keys[0], value: "")
    expect(probe.writes == [true] && probe.actions.isEmpty, "the Toggle fires its own action once")
    Runtime.shared.hostViewEvent(id: keys[1], value: "")
    Runtime.shared.hostViewEvent(id: keys[2], value: "")
    expect(probe.writes == [true] && probe.actions == ["sibling", "outside"],
           "the Toggle leaves sibling actions independent")
}

@MainActor
private func checkAppStyledToggles(_ mock: MockRenderer) {
    struct Painted: ButtonStyle {
        let marker: String
        func makeBody(configuration: Configuration) -> some View {
            HStack { configuration.label; Text(marker) }
        }
    }
    struct Delegate: PrimitiveButtonStyle {
        let trigger: String
        func makeBody(configuration: Configuration) -> some View {
            HStack { configuration.label; Button(trigger) { configuration.trigger() } }
        }
    }
    struct Inert: PrimitiveButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label }
    }
    struct Samples: View {
        @State private var selected = false
        var body: some View {
            VStack {
                VStack {
                    Toggle("Custom", isOn: $selected).toggleStyle(.button)
                    Toggle("Inner", isOn: $selected).toggleStyle(.button).buttonStyle(.plain)
                    Button("Sibling") {}
                }
                .buttonStyle(Painted(marker: selected ? "paint on" : "paint off"))
                Toggle("Primitive", isOn: $selected).toggleStyle(.button)
                    .buttonStyle(Delegate(trigger: "Trigger")).buttonStyle(.borderless)
                Toggle("Inert", isOn: $selected).toggleStyle(.button).buttonStyle(Inert())
                Toggle("Locked", isOn: $selected).toggleStyle(.button)
                    .buttonStyle(Painted(marker: "locked style")).disabled(true)
                Toggle("Locked primitive", isOn: $selected).toggleStyle(.button)
                    .buttonStyle(Delegate(trigger: "Locked trigger")).disabled(true)
                Toggle("Fixed", isOn: .constant(false)).toggleStyle(.button)
                    .buttonStyle(Painted(marker: "fixed style"))
            }
        }
    }
    Runtime.shared.installRootView { Samples() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    func frame() -> HostFrame { HostFrame(mock.lastTree!) }
    func toggles(_ frame: HostFrame) -> [IsoFlat_Node] { flatNodes(frame.root) { param($0, "buttonToggle") != nil } }
    let initial = frame()
    let items = toggles(initial)
    expect(items.count == 7 && items.compactMap { param($0, "toggleButtonStyle") } == ["plain"] &&
           items.compactMap { param($0, "button") } == ["bordered"],
           "an explicit inner style wins and only the built-in toggle uses native chrome")
    expect(flatNodes(initial.root) { param($0, "button") == "borderless" && findText($0, "Trigger") }.count == 1,
           "a primitive's nested Button takes the next enclosing style")
    expect(initial.tapTarget("Primitive") == nil && initial.tapTarget("Trigger") != nil &&
           initial.tapTarget("Inert") == nil, "only the primitive's own trigger activates it")
    expect(items.filter { param($0, "pressable") == "1" }.count == 3 &&
           items.contains { param($0, "disabled") == "1" && findText($0, "locked style") },
           "app-styled buttons keep a single tap and disabled state")
    func checkSelection(_ selected: Bool) {
        let now = frame()
        let current = toggles(now)
        let marker = selected ? "paint on" : "paint off"
        expect(countFlatTexts(now.root, marker) == 2 && now.tapTarget("Sibling") == initial.tapTarget("Sibling"),
               "the custom toggle and its ordinary sibling each build the current style")
        expect(current.map(\.key) == items.map(\.key) && current.map(\.tap) == items.map(\.tap) &&
               now.tapTarget("Trigger") == initial.tapTarget("Trigger"), "selection preserves keys and tap targets")
        expect(current.compactMap { param($0, "buttonToggle") } == Array(repeating: selected ? "1" : "0", count: 6) + ["0"],
               "only writable bindings change selection")
    }
    checkSelection(false)
    for label in ["Locked", "Locked trigger", "Fixed"] {
        expect(frame().tap(label), "disabled and fixed controls have testable actions")
        checkSelection(false)
    }
    for label in ["Custom", "Trigger"] {
        let before = frame()
        guard let tap = before.tapTarget(label) else { return expect(false, "missing custom action") }
        Runtime.shared.installTreeHandlers(before.encoder.handlers)
        Runtime.shared.hostViewEvent(id: tap, value: "")
        Runtime.shared.hostViewEvent(id: tap, value: "")
        Runtime.shared.renderFrame()
        checkSelection(false)
        frame().tap(label)
        checkSelection(true)
        frame().tap(label)
        checkSelection(false)
    }

    struct Inherited: View {
        @State private var locked = true
        @State private var selected = false
        var body: some View {
            VStack {
                Button("Change lock") { locked.toggle() }
                VStack {
                    Toggle("Inherited", isOn: $selected)
                        .toggleStyle(.button)
                        .buttonStyle(Painted(marker: "inherited style"))
                }
                .disabled(locked)
            }
        }
    }
    Runtime.shared.installRootView { Inherited() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    func checkInherited(locked: Bool, selected: Bool) {
        let nodes = toggles(frame())
        expect(nodes.count == 1 && nodes.contains { node in
            param(node, "pressable") == "1" && findText(node, "inherited style") &&
                (param(node, "disabled") == "1") == locked &&
                param(node, "buttonToggle") == (selected ? "1" : "0")
        }, "a custom toggle inherits the container's disabled state and keeps its selection")
    }
    checkInherited(locked: true, selected: false)
    expect(frame().tap("Inherited"), "a disabled descendant has a testable action")
    checkInherited(locked: true, selected: false)
    frame().tap("Change lock")
    checkInherited(locked: false, selected: false)
    frame().tap("Inherited")
    checkInherited(locked: false, selected: true)
    frame().tap("Change lock")
    checkInherited(locked: true, selected: true)
    frame().tap("Inherited")
    checkInherited(locked: true, selected: true)
}

/// The style sees the press on this Toggle alone. A release off the control
/// leaves the binding alone. A release with an action changes it once.
@MainActor
private func checkStyledTogglePress(_ mock: MockRenderer) {
    struct ShowsPress: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack { configuration.label; Text(configuration.isPressed ? "holding" : "resting") }
        }
    }
    let runtime = Runtime.shared
    var writes: [Bool] = []
    let selection = Binding(get: { writes.last ?? false }, set: { writes.append($0) })
    runtime.installRootView {
        VStack {
            Toggle("First", isOn: selection).toggleStyle(.button)
            Toggle("Other", isOn: .constant(false)).toggleStyle(.button)
        }.buttonStyle(ShowsPress())
    }
    runtime.start(host: StubHost(), width: 390, height: 844)
    var frame = HostFrame(mock.lastTree!)
    func target(_ label: String) -> IsoFlat_Node? {
        flatNodes(frame.root) { param($0, "buttonToggle") != nil && findText($0, label) }.first
    }
    guard let first = target("First"), let press = param(first, "press"), let tap = first.tap else {
        return expect(false, "a styled button toggle sends its press and activation separately")
    }
    func event(_ key: String, _ value: String) {
        runtime.installTreeHandlers(frame.encoder.handlers)
        runtime.hostViewEvent(id: key, value: value)
        runtime.renderFrame()
        frame = HostFrame(mock.lastTree!)
    }
    func verify(_ down: Bool, _ changes: [Bool]) {
        let selected = changes.last ?? false
        expect(writes == changes && target("First").map {
            param($0, "press") == press && param($0, "buttonToggle") == (selected ? "1" : "0") &&
                findText($0, down ? "holding" : "resting")
        } == true, "a style observes press changes independently of selection")
        expect(target("Other").map { findText($0, "resting") } == true, "the other Toggle stays up")
    }
    verify(false, [])
    event(press, "1")
    verify(true, [])
    event(press, "0")
    verify(false, [])
    event(press, "1")
    verify(true, [])
    event(tap, "")
    verify(true, [true])
    event(press, "0")
    verify(false, [true])
}

/// `configuration.isPressed`: read by a style or by a view it makes, true
/// from the host's "1" to its "0", in that button alone; and by the renderers
/// that draw themselves, as the pointer goes off the button and back.
@MainActor
private func checkButtonPresses(_ mock: MockRenderer) {
    struct Shows: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack { configuration.label; Text(configuration.isPressed ? "down" : "up") }
        }
    }
    struct ShowsInside: ButtonStyle {
        struct Inside: View {
            @Environment(\.isEnabled) var enabled
            let configuration: Configuration
            var body: some View {
                HStack { configuration.label; Text(enabled ? (configuration.isPressed ? "down inside" : "up inside") : "off inside") }
            }
        }
        func makeBody(configuration: Configuration) -> some View { Inside(configuration: configuration) }
    }
    struct Reads: ButtonStyle {
        @Environment(\.isEnabled) var enabled
        func makeBody(configuration: Configuration) -> some View { Text(enabled && configuration.isPressed ? "down reading" : "up reading") }
    }
    struct Plain: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label.padding(4) }
    }
    var actions: [String] = []
    var locked = false
    var builds = 0
    let runtime = Runtime.shared
    runtime.installRootView {
        builds += 1
        return VStack(spacing: 0) {
            Button("First") { actions.append("First") }.buttonStyle(Shows()).frame(width: 200, height: 40)
            Button("Second") { actions.append("Second") }.buttonStyle(Shows()).frame(width: 200, height: 40)
            Button("Third") { actions.append("Third") }.buttonStyle(ShowsInside()).disabled(locked).frame(width: 200, height: 40)
            Button("Fourth") {}.buttonStyle(Reads()).frame(width: 200, height: 40)
            Button("Fifth") {}.buttonStyle(Plain()).frame(width: 200, height: 40)
        }
    }
    runtime.start(host: StubHost(), width: 200, height: 200)
    var frame = HostFrame(mock.lastTree!)
    func buttons() -> [IsoFlat_Node] { flatNodes(frame.root) { param($0, "pressable") == "1" } }
    func says(_ words: String...) -> [Int] { words.map { countFlatTexts(frame.root, $0) } }
    expect(buttons().map { param($0, "press") != nil } == [true, true, true, true, false],
           "the host is asked about the press where the style shows it")
    func press(_ index: Int, _ value: String) {
        runtime.installTreeHandlers(frame.encoder.handlers)
        runtime.hostViewEvent(id: param(buttons()[index], "press") ?? "", value: value)
        runtime.renderFrame()
        frame = HostFrame(mock.lastTree!)
    }
    expect(says("down", "up", "down inside", "up inside", "up reading") == [0, 2, 0, 1, 1], "at rest")
    // (The check of a partial frame builds a whole one.)
    let verify = runtime.verifyPartialFrames
    runtime.verifyPartialFrames = false
    let before = builds
    press(0, "1")
    expect(says("down", "up") == [1, 1], "the button held down, not the other of its style")
    press(0, "0")
    expect(says("down", "up") == [0, 2], "and let go")
    press(2, "1")
    expect(says("down inside", "up inside") == [1, 0], "a view the style makes reads it")
    press(3, "1")
    expect(says("down reading") == [1], "a style with properties of its own too")
    press(3, "0")
    expect(builds == before, "nothing around the button is built for its press")
    runtime.verifyPartialFrames = verify
    // Disabled while it is held: it isn't pressed, and its release counts.
    locked = true
    runtime.setNeedsRender(); runtime.renderFrame(); frame = HostFrame(mock.lastTree!)
    expect(says("off inside") == [1], "disabled while it is held")
    press(2, "0")
    locked = false
    runtime.setNeedsRender(); runtime.renderFrame(); frame = HostFrame(mock.lastTree!)
    expect(says("down inside", "up inside") == [0, 1], "enabled again, it is up")

    // Drawn by Isomer: from the pointer, off the button and back on it.
    let tree = mock.lastTree!
    let drawn = Runtime()
    for decoded in [false, true] {
        let encoder = FlatTreeEncoder()
        var events: [(String, String)] = []
        let decoder = FlatTreeDecoder { events.append(($0, $1)) }
        let shown = decoded ? decoder.decode(bytes: encoder.encode(root: tree)) : tree
        func pointer(_ kind: Int, _ y: Double) -> Bool {
            Runtime.run(in: drawn) { drawn.pointerEvent(kind: kind, x: 100, y: y) }
            for (id, value) in events { encoder.handlers[id]?(value) }
            events.removeAll()
            runtime.renderFrame()
            return findTextInTree(mock.lastTree!, "down")
        }
        Runtime.run(in: drawn) {
            Renderer.bind(MockRenderer())
            drawn.start(host: StubHost(), width: 200, height: 200)
            drawn.drawTree(root: decoded ? decoder.prepareForDrawing(shown) : shown)
        }
        actions = []
        expect([pointer(0, 20), pointer(2, 25), pointer(2, 90), pointer(2, 22), pointer(1, 22)] == [true, true, false, true, false],
               "the pointer's way over a drawn button (decoded: \(decoded))")
        expect(actions == ["First"], "and its action, once: \(actions)")
        expect([pointer(0, 20), pointer(3, 20)] == [true, false], "a press the system takes ends (decoded: \(decoded))")
        expect(actions == ["First"], "without its action")
    }
    drawn.shutdown()
}

/// What an app's style reads and keeps is the control's it makes: the
/// environment there, as a view in the same place reads it, and a state of
/// its own.
@MainActor
private func checkStyleProperties(_ mock: MockRenderer) {
    struct Said: View {
        let name: String
        let enabled: Bool
        var body: some View { Text(name + (enabled ? " on" : " off")) }
    }
    struct Plain: ButtonStyle {
        @Environment(\.isEnabled) var enabled
        func makeBody(configuration: Configuration) -> some View { Said(name: "button", enabled: enabled) }
    }
    struct Primitive: PrimitiveButtonStyle {
        @Environment(\.isEnabled) var enabled
        func makeBody(configuration: Configuration) -> some View { Said(name: "primitive", enabled: enabled) }
    }
    struct Switch: ToggleStyle {
        @Environment(\.isEnabled) var enabled
        func makeBody(configuration: Configuration) -> some View { Said(name: "toggle", enabled: enabled) }
    }
    struct Words: LabelStyle {
        @Environment(\.isEnabled) var enabled
        func makeBody(configuration: Configuration) -> some View { Said(name: "label", enabled: enabled) }
    }
    struct Box: GroupBoxStyle {
        @Environment(\.isEnabled) var enabled
        func makeBody(configuration: Configuration) -> some View { Said(name: "box", enabled: enabled) }
    }
    struct Bar: ProgressViewStyle {
        @Environment(\.isEnabled) var enabled
        func makeBody(configuration: Configuration) -> some View { Said(name: "progress", enabled: enabled) }
    }
    struct Row: ControlGroupStyle {
        @Environment(\.isEnabled) var enabled
        func makeBody(configuration: Configuration) -> some View { Said(name: "group", enabled: enabled) }
    }
    struct Opens: GroupBoxStyle {
        @State var open = false
        func makeBody(configuration: Configuration) -> some View {
            VStack {
                Button("Turn") { open.toggle() }
                if open { configuration.content }
            }
        }
    }
    struct Screen: View {
        @State var locked = true
        var body: some View {
            VStack {
                Button("Lock") { locked.toggle() }
                VStack {
                    Button("b") {}.buttonStyle(Plain())
                    Button("p") {}.buttonStyle(Primitive())
                    Toggle("t", isOn: .constant(true)).toggleStyle(Switch())
                    Label("l", systemImage: "star").labelStyle(Words())
                    GroupBox { Text("g") }.groupBoxStyle(Box())
                    ProgressView(value: 0.5).progressViewStyle(Bar())
                    ControlGroup { Button("c") {} }.controlGroupStyle(Row())
                }
                .disabled(locked)
                // One style, two controls: each keeps its own state.
                VStack {
                    GroupBox { Text("first inside") }
                    GroupBox { Text("second inside") }
                }
                .groupBoxStyle(Opens())
            }
        }
    }
    Runtime.shared.installRootView { Screen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    var frame = HostFrame(mock.lastTree!)
    for word in [" off", " on", " off"] {
        for name in ["button", "primitive", "toggle", "label", "box", "progress", "group"] {
            expect(findText(frame.root, name + word), "the \(name)'s style reads isEnabled at its control (\(name + word))")
        }
        _ = frame.tap("Lock")
        frame = HostFrame(mock.lastTree!)
    }
    expect(!findText(frame.root, "first inside") && !findText(frame.root, "second inside"), "a style's state starts as it says")
    _ = frame.tap("Turn")
    frame = HostFrame(mock.lastTree!)
    expect(findText(frame.root, "first inside") && !findText(frame.root, "second inside"), "a style's state is its control's own")
}

/// One style for two controls, one of them disabled: what each reads when it
/// appears, after both were built, is what it read while it was built.
@MainActor
private func checkStylePropertiesReadLater() {
    struct Probe: ButtonStyle {
        @Environment(\.isEnabled) private var enabled
        let record: (ButtonRole?, Bool, Bool) -> Void
        func makeBody(configuration: Configuration) -> some View {
            let built = enabled
            configuration.label.onAppear { record(configuration.role, built, enabled) }
        }
    }
    for disabledFirst in [true, false] {
        let root = Runtime(), mock = MockRenderer()
        Runtime.run(in: root) {
            defer { root.shutdown() }
            Renderer.bind(mock)
            var enabled = [Bool](), disabled = [Bool]()
            let style = Probe { role, built, appeared in
                if role == .cancel { enabled += [built, appeared] } else { disabled += [built, appeared] }
            }
            root.installRootView {
                VStack {
                    if disabledFirst { Button("Off") {}.disabled(true) }
                    Button("On", role: .cancel) {}
                    if !disabledFirst { Button("Off") {}.disabled(true) }
                }
                .buttonStyle(style)
            }
            root.start(host: StubHost(), width: 390, height: 844)
            root.fireTreeAppearances(HostFrame(mock.lastTree!).encoder.appearances)
            expect(enabled == [true, true], "the enabled button's style reads \(enabled), disabled first \(disabledFirst)")
            expect(disabled == [false, false], "the disabled button's style reads \(disabled), disabled first \(disabledFirst)")
        }
    }
}

/// An app's label, group box, progress view and control group styles, given another value: a
/// control on screen, one behind a style that passes it on, and one that a
/// kept view shows only later.
@MainActor
private func checkKeptControlStyles(_ mock: MockRenderer) {
    struct MarkLabel: LabelStyle {
        let marker: String
        func makeBody(configuration: Configuration) -> some View { HStack { Text(marker); configuration.title } }
    }
    struct MarkBox: GroupBoxStyle {
        let marker: String
        func makeBody(configuration: Configuration) -> some View { VStack { Text(marker); configuration.content } }
    }
    struct ForwardBox: GroupBoxStyle {
        func makeBody(configuration: Configuration) -> some View { GroupBox { configuration.content } }
    }
    struct MarkProgress: ProgressViewStyle {
        let marker: String
        func makeBody(configuration: Configuration) -> some View { Text(marker) }
    }
    struct MarkGroup: ControlGroupStyle {
        let marker: String
        func makeBody(configuration: Configuration) -> some View { HStack { Text(marker); configuration.content } }
    }
    enum Kind { case label, box, progress, group }
    struct Child: View {
        @MainActor static var shown = [String: Binding<Bool>]()
        @MainActor static var builds = 0
        let name: String
        let kind: Kind
        @State var shows: Bool
        var body: some View {
            let _ = (Self.shown[name] = $shows, Self.builds += 1)
            VStack {
                if shows {
                    switch kind {
                    case .label: Label("Title", systemImage: "star")
                    case .box: GroupBox { Text("Inside") }
                    case .progress: ProgressView(value: 0.5)
                    case .group: ControlGroup { Button("Press") {} }
                    }
                } else {
                    Text("nothing yet")
                }
            }
        }
    }
    struct Styled: View {
        let marker: String
        let shows: Bool
        var body: some View {
            VStack {
                Child(name: "label", kind: .label, shows: shows).labelStyle(MarkLabel(marker: "L" + marker))
                Child(name: "box", kind: .box, shows: shows).groupBoxStyle(MarkBox(marker: "B" + marker))
                Child(name: "behind", kind: .box, shows: shows)
                    .groupBoxStyle(ForwardBox()).groupBoxStyle(MarkBox(marker: "F" + marker))
                Child(name: "progress", kind: .progress, shows: shows)
                    .progressViewStyle(MarkProgress(marker: "P" + marker))
                Child(name: "group", kind: .group, shows: shows).controlGroupStyle(MarkGroup(marker: "G" + marker))
            }
        }
    }
    var marker = "1"
    let runtime = Runtime.shared
    let reuse = runtime.subtreeReuseEnabled
    let verify = runtime.verifyPartialFrames
    defer {
        Child.shown.removeAll()
        runtime.subtreeReuseEnabled = reuse
        runtime.verifyPartialFrames = verify
    }
    // The frames as they are drawn: the check builds a changed one afresh.
    runtime.verifyPartialFrames = false
    runtime.subtreeReuseEnabled = true
    for shows in [true, false] {
        marker = "1"
        runtime.installRootView { Styled(marker: marker, shows: shows).id(shows) }
        runtime.start(host: StubHost(), width: 390, height: 844)
        for value in ["1", "2", "2"] {
            let equal = marker == value
            marker = value
            Child.builds = 0
            runtime.setNeedsRender()
            runtime.renderFrame()
            if equal { expect(shows || Child.builds == 0, "equal styles keep the views under them (\(Child.builds) built)") }
        }
        if !shows {
            for name in ["label", "box", "behind", "progress", "group"] { Child.shown[name]?.wrappedValue = true }
            runtime.renderFrame()
        }
        let root = HostFrame(mock.lastTree!).root
        for letter in ["L", "B", "F", "P", "G"] {
            expect(findText(root, letter + "2") && !findText(root, letter + "1"),
                   "\(letter): the style's new value is drawn (\(shows ? "on screen" : "shown later"))")
        }
    }
}

@MainActor
private func checkKeptToggleStyles(_ mock: MockRenderer) {
    struct Forward: ToggleStyle {
        @MainActor static var calls = 0
        func makeBody(configuration: Configuration) -> some View {
            let _ = (Self.calls += 1)
            Toggle(configuration)
        }
    }
    struct Mark: ToggleStyle {
        let marker: String
        func makeBody(configuration: Configuration) -> some View {
            HStack { configuration.label; Text(marker) }
        }
    }
    // A child can be kept while its Toggle is absent. When the child enters
    // edit mode in place it uses the style stack saved at its last build.
    struct Child: View {
        @MainActor static var edits = [String: Binding<Bool>]()
        @MainActor static var builds = [String]()
        let title: String
        @State var editing = false
        @State var isOn = true
        var body: some View {
            let _ = observe()
            VStack {
                if editing { Toggle(title, isOn: $isOn) }
                else { Text(title) }
            }
        }
        @MainActor func observe() {
            guard !Runtime.shared.verifyingNavigationLevel else { return }
            Self.edits[title] = $editing
            Self.builds.append(title)
        }
    }
    var marker = "First"
    let runtime = Runtime.shared
    let reuse = runtime.subtreeReuseEnabled
    let verify = runtime.verifyPartialFrames
    defer {
        Child.edits.removeAll()
        Child.builds.removeAll()
        runtime.subtreeReuseEnabled = reuse
        runtime.verifyPartialFrames = verify
    }
    // Observe the actual partial frame, then compare it with a separate fresh build.
    runtime.verifyPartialFrames = false
    runtime.subtreeReuseEnabled = true
    runtime.installRootView {
        VStack {
            Child(title: "Nested").toggleStyle(Forward()).toggleStyle(Mark(marker: marker))
            Child(title: "Direct").toggleStyle(Mark(marker: marker))
        }
    }
    runtime.start(host: StubHost(), width: 390, height: 844)
    for value in ["First", "Second", "Second"] {
        let equal = marker == value
        let reused = runtime.reusedSubtrees
        marker = value
        Child.builds = []
        Forward.calls = 0
        runtime.setNeedsRender()
        runtime.renderFrame()
        if equal {
            expect(Child.builds.isEmpty && Forward.calls == 0 && runtime.reusedSubtrees >= reused + 2,
                   "equal styles keep both children without forwarding again")
        } else {
            expect(Child.builds.sorted() == ["Direct", "Nested"], "changing the style refreshes both saved stacks")
        }
    }
    let partial = runtime.partialFrameCount
    Child.edits["Nested"]?.wrappedValue = true
    Child.edits["Direct"]?.wrappedValue = true
    runtime.renderFrame()
    let kept = HostFrame(mock.lastTree!).root
    expect(runtime.partialFrameCount == partial + 1 && Forward.calls == 1, "the kept children enter edit mode in place")
    expect(countFlatTexts(kept, "Second") == 2 && countFlatTexts(kept, "First") == 0,
           "the changed outer style reaches the newly visible Toggles")
    runtime.subtreeReuseEnabled = false
    runtime.setNeedsRender()
    runtime.renderFrame()
    expect(kept == HostFrame(mock.lastTree!).root, "the kept Toggle wire matches a fresh build")

    // A visible Toggle makes its build volatile. Exercise the same two
    // styles without reuse once both children have entered edit mode.
    for value in ["First", "Second", "Second", "First", "First"] {
        marker = value
        Forward.calls = 0
        runtime.setNeedsRender()
        runtime.renderFrame()
        let root = HostFrame(mock.lastTree!).root
        expect(Forward.calls == 1, "the uncached inner style forwards once")
        expect(countFlatTexts(root, marker) == 2, "nested and direct styles refresh to \(marker)")
    }

    // The path itself selects the outer style. A path change can keep
    // levels even though a change to other surrounding state cannot.
    struct Levels: View {
        @State var path: [Int] = []
        let expose: @MainActor (Binding<[Int]>) -> Void
        var body: some View {
            let _ = expose($path)
            NavigationStack(path: $path) {
                Child(title: "Level")
                    .navigationDestination(for: Int.self) { Text("Detail \($0)") }
            }
            .toggleStyle(Forward())
            .toggleStyle(Mark(marker: path.count == 2 ? "Second" : "First"))
        }
    }
    let root = Runtime()
    Runtime.run(in: root) {
        defer { root.shutdown() }
        root.verifyNavigationLevels = true
        root.verifyPartialFrames = false
        root.subtreeReuseEnabled = true
        Renderer.bind(levelsRenderer(keeps: true, SentPatches()))
        var path: Binding<[Int]>?
        root.installRootView { Levels { path = $0 } }
        root.start(host: StubHost(), width: 390, height: 844)
        settleLevels()
        guard let path, let initial = _navigationStackLevels(in: root.retainedTree!)?.top else {
            return expect(false, "expected an editable navigation root")
        }
        let reused = root.navigationLevelsReused
        Child.builds = []
        path.wrappedValue = [1]
        settleLevels()
        let first = _navigationStackLevels(in: root.retainedTree!)?.hidden.first
        expect(first === initial && Child.builds.isEmpty &&
               root.navigationLevelsReused > reused, "an equal outer ToggleStyle keeps the hidden root")
        path.wrappedValue = [1, 2]
        settleLevels()
        let changed = _navigationStackLevels(in: root.retainedTree!)?.hidden.first
        expect(changed !== initial && Child.builds == ["Level"] && changed.map { findTextInTree($0, "Level") } == true,
               "a changed outer style rebuilds the retained root while hidden")
        let partial = root.partialFrameCount
        Child.edits["Level"]?.wrappedValue = true
        root.renderFrame()
        let hidden = _navigationStackLevels(in: root.retainedTree!)?.hidden.first
        expect(root.partialFrameCount == partial + 1, "the hidden child enters edit mode in place")
        expect(hidden.map { findTextInTree($0, "Level") && findTextInTree($0, "Second") } == true,
               "the changed outer ToggleStyle reaches the hidden root")
        path.wrappedValue = []
        settleLevels()
        guard let returned = _navigationStackLevels(in: root.retainedTree!) else {
            return expect(false, "expected a navigation root on return")
        }
        let top = HostFrame(returned.top)
        expect(returned.hidden.isEmpty && top.shows("Level") && top.shows("First") && !top.shows("Second")
               && root.navigationLevelMismatches == 0, "the root is visible again, still editing under the original style")
    }
}

// MARK: accessibility

/// The reader is inside a view of its own, whose build would be reused.
struct ReduceMotionScreen: View {
    struct Reader: View {
        @Environment(\.accessibilityReduceMotion) var still
        var body: some View { Text(still ? "still" : "moving") }
    }
    var body: some View { VStack { Text("Title"); Reader() } }
}

@MainActor
func checkReduceMotion(_ mock: MockRenderer) {
    let runtime = Runtime.shared, host = StubHost()
    defer { runtime.setReduceMotion(false) }
    func shows(_ text: String) -> Bool { countFlatTexts(HostFrame(mock.lastTree!).root, text) == 1 }
    runtime.installRootView { ReduceMotionScreen() }
    host.values["reduceMotion"] = "1"
    runtime.start(host: host, width: 390, height: 844)
    expect(shows("still"), "accessibilityReduceMotion is the host's setting from the first frame")
    host.values["reduceMotion"] = "0"
    runtime.setScenePhase(.background)
    runtime.setScenePhase(.active)
    runtime.renderFrame()
    expect(shows("moving"), "and read again when the app comes to the front")
    host.values = [:]
    runtime.setReduceMotion(true)
    runtime.setScenePhase(.background)
    runtime.setScenePhase(.active)
    runtime.renderFrame()
    expect(shows("still"), "a host that tells of changes itself is not overruled")
}

/// Identical proposals can have different text bounds after a change of screen.
@MainActor
private func checkScaleMeasurementCache() {
    let root = Runtime(), host = StubHost(), mock = MockRenderer()
    Runtime.run(in: root) {
        Renderer.bind(mock)
        var calls = 0
        var height: Double?
        host.textHeight = { _, _ in
            calls += 1
            let scale = Double(Runtime.shared.displayScale)
            return (15.2 * scale).rounded(.up) / scale
        }
        // A line limit exposes the text's frame as a clip.
        host.onClip = { height = Double($0.height) }
        root.installRootView { Text(verbatim: "Bluetooth").lineLimit(1) }
        root.start(host: host, width: 390, height: 844)
        guard let source = mock.lastTree else { return expect(false, "missing text tree") }
        let bytes = FlatTreeEncoder().encode(root: source)
        let decoder = FlatTreeDecoder { _, _ in }
        let retained = decoder.decode(bytes: bytes)
        @MainActor func check(_ tree: RenderNode, _ expected: Double, _ count: Int) {
            height = nil
            root.drawTree(root: tree)
            expect(height == expected && calls == count,
                   "scale \(root.displayScale) expected height \(expected) after \(count) measurements,"
                    + " got \(height ?? -1) after \(calls)")
        }
        root.displayScale = 2
        check(retained, 15.5, 1)
        // Fresh nodes bypass the layout retained on the first tree.
        root.displayScale = 2
        check(decoder.decode(bytes: bytes), 15.5, 1)
        root.setDisplayScale(1)
        check(retained, 16, 2)
        root.displayScale = 2
        check(retained, 15.5, 3)
        check(decoder.decode(bytes: bytes), 15.5, 3)
    }
}

/// As above, for the screen's scale.
struct DisplayScaleScreen: View {
    struct Reader: View {
        @Environment(\.displayScale) var scale
        var body: some View { Text("scale \(Int(scale))") }
    }
    var body: some View { VStack { Text("Title"); Reader() } }
}

@MainActor
func checkDisplayScale(_ mock: MockRenderer) {
    let runtime = Runtime.shared, before = runtime.displayScale
    defer { runtime.setDisplayScale(Double(before)) }
    func shows(_ text: String) -> Bool { countFlatTexts(HostFrame(mock.lastTree!).root, text) == 1 }
    runtime.installRootView { DisplayScaleScreen() }
    runtime.setDisplayScale(2)
    runtime.start(host: StubHost(), width: 390, height: 844)
    expect(shows("scale 2"), "displayScale is the host's from the first frame")
    runtime.setDisplayScale(3)
    runtime.renderFrame()
    expect(shows("scale 3"), "and a view of its own reads a new one")
}

struct AccessibilityTextScreen: View {
    var body: some View {
        VStack {
            Image(systemName: "star").accessibilityLabel(Text("Favourite")).accessibilityHint(Text("Adds it"))
                .accessibilityValue(Text("3 stars"))
            Rectangle().frame(width: 20, height: 20)
                .accessibilityRepresentation { Toggle("Represented", isOn: .constant(true)) }
        }
    }
}

@MainActor
func checkAccessibilityText(_ mock: MockRenderer) {
    Runtime.shared.installRootView { AccessibilityTextScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let root = lastFlatTree(mock)
    let labels = allParams(root, key: "a11yLabel")
    func has(_ text: String) -> Bool { flatNodes(root) { node in node.params.contains { $0.value == text } }.count > 0 }
    expect(has("Favourite") && has("Adds it") && has("3 stars"), "Text label, hint and value cross as words (\(labels))")
    expect(has("Represented"), "a representation's label crosses over")
}

// MARK: Image.renderingMode

struct TemplateImageScreen: View {
    var body: some View {
        VStack {
            Image("icon").renderingMode(.template).foregroundStyle(Color.red)
            Image("icon").renderingMode(.original)
            Image("icon")
        }
    }
}

@MainActor
func checkTemplateImages(_ mock: MockRenderer) {
    Runtime.shared.installRootView { TemplateImageScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let images = flatNodes(lastFlatTree(mock)) { $0.kind == .image }
    expect(images.count == 3 && param(images[0], "template")?.hasPrefix("#ff") == true
           && param(images[1], "template") == nil && param(images[2], "template") == nil,
           "only the template image carries its colour (got \(images.map { param($0, "template") }))")
}

// MARK: Path arcs and curves

@MainActor
func checkPathArcs() {
    func close(_ a: CGPoint?, _ b: CGPoint, _ tolerance: CGFloat = 0.01) -> Bool {
        guard let a else { return false }
        return abs(a.x - b.x) < tolerance && abs(a.y - b.y) < tolerance
    }
    // A quarter turn from the x axis toward +y ends at (0, r).
    var arc = Path()
    arc.addArc(center: .zero, radius: 10, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
    expect(close(arc.currentPoint, CGPoint(x: 0, y: 10)), "addArc ends at its end angle (\(String(describing: arc.currentPoint)))")
    var relative = Path()
    relative.addRelativeArc(center: .zero, radius: 10, startAngle: .degrees(0), delta: .degrees(-90))
    expect(close(relative.currentPoint, CGPoint(x: 0, y: -10)), "addRelativeArc turns by its delta")
    // A rounded corner: from (0,0) toward (10,0), turning down to (10,10).
    var corner = Path()
    corner.move(to: .zero)
    corner.addArc(tangent1End: CGPoint(x: 10, y: 0), tangent2End: CGPoint(x: 10, y: 10), radius: 4)
    expect(close(corner.currentPoint, CGPoint(x: 10, y: 4)), "the tangent arc ends where it meets the second line")
    expect(corner.boundingRect.maxX <= 10.01 && corner.boundingRect.minY >= -0.01, "the tangent arc stays inside the corner")
    var curves = Path()
    curves.move(to: .zero)
    curves.addQuadCurve(to: CGPoint(x: 10, y: 0), control: CGPoint(x: 5, y: 10))
    curves.addCurve(to: CGPoint(x: 20, y: 0), control1: CGPoint(x: 12, y: -10), control2: CGPoint(x: 18, y: -10))
    expect(close(curves.currentPoint, CGPoint(x: 20, y: 0)), "curves end at their ends")
    expect(abs(curves.boundingRect.maxY - 5) < 0.1, "the quadratic peaks halfway to its control (\(curves.boundingRect))")
    // A Core Graphics capsule: two arcs and two lines.
    let capsule = CGMutablePath()
    capsule.addArc(center: CGPoint(x: 10, y: 10), radius: 10, startAngle: .pi / 2, endAngle: 3 * .pi / 2, clockwise: false)
    capsule.addArc(center: CGPoint(x: 30, y: 10), radius: 10, startAngle: 3 * .pi / 2, endAngle: .pi / 2, clockwise: false)
    capsule.closeSubpath()
    let fromCG = Path(capsule)
    let box = fromCG.boundingRect
    expect(abs(box.minX) < 0.05 && abs(box.maxX - 40) < 0.05 && abs(box.minY) < 0.05 && abs(box.maxY - 20) < 0.05,
           "Path(CGPath) keeps a capsule's bounds (\(box))")
    expect(fromCG.cgPath.boundingBoxOfPath.width > 39.9, "and goes back to a CGPath")
    // An ellipse stays one, wherever it starts; what only looks like one doesn't.
    let oval = CGRect(x: 3, y: 15, width: 60, height: 30)
    expect(Path(CGPath(ellipseIn: oval, transform: nil)) == Path(ellipseIn: oval), "Path(CGPath) keeps an ellipse")
    var quarterTurn = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
    expect(Path(CGPath(ellipseIn: oval, transform: &quarterTurn)) == Path(ellipseIn: CGRect(x: 15, y: 3, width: 30, height: 60)),
           "and one that starts elsewhere and goes the other way")
    for (name, transform) in [("a turned one", CGAffineTransform(rotationAngle: 0.5)), ("a skewed one", CGAffineTransform(a: 1, b: 0.3, c: 0, d: 1, tx: 0, ty: 0))] {
        var transform = transform
        let turned = Path(CGPath(ellipseIn: oval, transform: &transform))
        expect(turned != Path(ellipseIn: turned.boundingRect), "\(name) isn't an ellipse of its box")
    }
    let drop = CGMutablePath()
    drop.move(to: CGPoint(x: 10, y: 0))
    for (to, c1, c2) in [((0, 10), (10, 5.522847498), (5.522847498, 10)), ((-10, 0), (-5.522847498, 10), (-10, 5.522847498)),
                         ((0, -10), (-10, -2), (-2, -10)), ((10, 0), (5.522847498, -10), (10, -5.522847498))] as [((CGFloat, CGFloat), (CGFloat, CGFloat), (CGFloat, CGFloat))] {
        drop.addCurve(to: CGPoint(x: to.0, y: to.1), control1: CGPoint(x: c1.0, y: c1.1), control2: CGPoint(x: c2.0, y: c2.1))
    }
    drop.closeSubpath()
    expect(Path(drop) != Path(ellipseIn: CGRect(x: -10, y: -10, width: 20, height: 20)), "nor is one flatter in a quarter")
}

// MARK: DragGesture's prediction

@MainActor
func checkDragPrediction() {
    var tracker = DragGesture.VelocityTracker()
    _ = tracker.add(CGPoint(x: 0, y: 0), at: 1.0)
    _ = tracker.add(CGPoint(x: 10, y: 0), at: 1.05)
    let velocity = tracker.add(CGPoint(x: 20, y: 0), at: 1.1)
    expect(abs(velocity.width - 200) < 0.5 && velocity.height == 0, "200 pt/s across (got \(velocity))")
    let value = DragGesture.Value(startLocation: .zero, location: CGPoint(x: 20, y: 0), velocity: velocity)
    expect(abs(value.predictedEndTranslation.width - 70) < 0.5, "the prediction runs on a quarter second (\(value.predictedEndTranslation))")
    expect(abs(value.velocity.width - 200) < 0.5, "and gives the velocity back")
    // A finger held still before letting go flings nothing.
    let still = tracker.add(CGPoint(x: 20, y: 0), at: 1.5)
    expect(still == .zero, "a pause brings the velocity to rest (\(still))")
}

@MainActor
func checkComposePageHeader(scale: Double, rtl: Bool) {
    final class Drawing: TreeRenderer {
        let componentStyle: ComponentStyle = .jetpackCompose
        let semanticNavigation = false
        @MainActor func render(tree: RenderNode) { Runtime.shared.drawTree(root: tree) }
    }
    let saved = stubHostNow
    defer { stubHostNow = saved }
    let root = Runtime()
    let host = StubHost()
    var levels = [1]
    var centers = [String: Double]()
    var titleX: Double?
    var rowX: Double?
    var design: String?
    var weight: Int?
    var coveredBar = false
    var detailDraws = 0
    let line = (36 * scale).rounded(.up) / scale
    // Simulate a wrapped headline in one variant and a shorter natural
    // line in the other. The host's measured text may exceed the minimum.
    let titleHeight = rtl ? line * 2 : 33
    host.textHeight = { text, size in text == "Detail" ? titleHeight : (text == "Home" ? 33 : size * 1.3) }
    host.onRect = { rect, color in
        if near(rect.minY, 0), near(rect.width, 390), near(rect.height, 64), color.opacity > 0 {
            coveredBar = true
        }
    }
    host.onTextDesign = { text, value in if text == "Detail" { design = value } }
    host.onInk = { text, value, _ in if text == "Detail" { weight = value } }
    host.onTextCenter = { text, x, y in
        centers[text] = y
        if text == "Detail" { titleX = x; detailDraws += 1 }
        if text == "Row" { rowX = x }
    }
    Runtime.run(in: root) {
        Renderer.bind(Drawing())
        root.displayScale = scale
        root.installRootView {
            NavigationStack(path: Binding(get: { levels }, set: { levels = $0 })) {
                ScrollView { Text("Root").frame(height: 100) }.navigationTitle("Home")
                    .navigationDestination(for: Int.self) { _ in
                        ScrollView {
                            VStack(spacing: 0) {
                                Text("Row").frame(height: 100)
                                Color.clear.frame(height: 900)
                            }
                        }
                        .navigationTitle("Detail")
                    }
            }
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
        }
        stubHostNow = 1
        root.start(host: host, width: 390, height: 844)
        stubHostNow = 1.16
        root.renderFrame()
        let movingTitle = titleX, movingRow = rowX
        stubHostNow = 2
        root.renderFrame()
        if let movingTitle, let movingRow, let titleX, let rowX {
            expect(movingTitle > titleX && near(movingTitle - titleX, movingRow - rowX),
                   "the headline slides in with the pushed page")
        } else {
            expect(false, "the push draws a headline and row")
        }
        let detailHeight = max(line, titleHeight)
        let bottom = (12 * scale).rounded() / scale
        let above = 64 + (8 * scale).rounded() / scale
        let top = above + detailHeight + bottom
        let inset = 16 + 6 * 28 * 0.6 / 2
        expect(!coveredBar, "the Material top app bar leaves the screen background visible")
        expect(near(centers["Row"], top + 50), "the viewport begins below the headline")
        expect(near(titleX, rtl ? 390 - inset : inset) && weight == 400 && design == "materialHeadlineMedium",
               "the leading headline requests regular Material type and line height")
        centers.removeAll()
        detailDraws = 0
        root.wheelEvent(x: 100, y: 300, deltaX: 0, deltaY: 30)
        root.renderFrame()
        expect(detailDraws == 1 && near(centers["Detail"], above + detailHeight / 2) && near(centers["Row"], top + 20),
               "the row scrolls below one fixed headline")
        levels.removeAll()
        root.setNeedsRender()
        root.renderFrame()
        stubHostNow = 3
        root.renderFrame()
        let rootTop = (28 * scale).rounded() / scale
        expect(near(centers["Root"], rootTop + line + bottom + 50),
               "the root headline has more top padding and no empty app bar")
    }
}

@MainActor
func checkScaledMaterialHeadline() {
    final class Drawing: TreeRenderer {
        let componentStyle: ComponentStyle = .jetpackCompose
        let semanticNavigation = false
        @MainActor func render(tree: RenderNode) { Runtime.shared.drawTree(root: tree) }
    }
    // The Android host applies its nonlinear font conversion first. Its
    // reported size and line height can both shrink as well as grow.
    for (size, pixels) in [(28.8, 102.0), (23.8, 85.0)] {
        let root = Runtime()
        let host = StubHost()
        host.values["materialHeadlineSize"] = String(size)
        var measured: Double?
        var row: Double?
        host.textHeight = { label, value in
            if label != "Scale" { return 20 }
            measured = value
            return 20 // shorter than either requested line
        }
        host.onTextCenter = { label, _, y in if label == "Row" { row = y } }
        Runtime.run(in: root) {
            Renderer.bind(Drawing())
            root.displayScale = 2.75
            root.installRootView {
                NavigationStack {
                    ScrollView { Text("Row").frame(height: 100) }.navigationTitle("Scale")
                }
            }
            root.start(host: host, width: 390, height: 844)
            expect(near(measured, size) && near(row, 28 + pixels / 2.75 + 12 + 50),
                   "a scaled Material headline uses its host line height and dp insets")
        }
    }
}

// Its modifiers change outside the body. Reusing this scroll is what
// lets an injected heading from an earlier screen configuration survive.
@MainActor
private struct RetainedHeadlineScroll: View {
    static var builds = 0
    var body: some View {
        Self.builds += 1
        return ScrollView { Text("Row").frame(height: 100) }
    }
}

@MainActor
func checkRetainedMaterialHeadline() {
    guard #available(iOS 16, macOS 13, tvOS 16, watchOS 9, *) else { return }
    final class Drawing: TreeRenderer {
        let componentStyle: ComponentStyle
        let semanticNavigation = false
        var scroll: RenderNode?
        init(_ style: ComponentStyle) { componentStyle = style }
        @MainActor func render(tree: RenderNode) {
            scroll = firstVerticalScroll(tree)
            Runtime.shared.drawTree(root: tree)
        }
    }
    enum Mode { case fixed, items, legacy, scrolling, inline, hidden }
    var mode = Mode.fixed
    var title = "Inbox"
    var titles: [Int] = []
    var labels: [String: CGPoint] = [:]
    var taps = 0
    let root = Runtime()
    let host = StubHost()
    host.onInk = { text, weight, color in
        if text == title && color.opacity > 0 { titles.append(weight) }
    }
    host.onTextCenter = { text, x, y in labels[text] = CGPoint(x: x, y: y) }
    Runtime.run(in: root) {
        let drawing = Drawing(.jetpackCompose)
        Renderer.bind(drawing)
        root.installRootView {
            NavigationStack {
                RetainedHeadlineScroll()
                    .navigationTitle(title)
                    .navigationBarTitleDisplayMode(mode == .inline ? .inline : .large)
                    .toolbarBackground(mode == .scrolling ? .hidden : .automatic, for: .navigationBar)
                    .toolbar(mode == .hidden ? .hidden : .automatic, for: .navigationBar)
                    .toolbar {
                        if mode == .items {
                            ToolbarItem(placement: .topBarLeading) { Button("Sort") { taps += 1 } }
                            ToolbarItem(placement: .topBarTrailing) { Button("Edit") { taps += 1 } }
                        }
                    }
                    .toolbar { if mode == .legacy { Button("Save") { taps += 1 } } }
            }
        }
        root.start(host: host, width: 390, height: 844)
        let builds = RetainedHeadlineScroll.builds
        expect(titles == [400], "the root starts with one fixed title")
        guard let original = drawing.scroll else { return expect(false, "missing scroll") }
        @MainActor func show(_ next: Mode, _ expected: [Int], changed: Bool = false) {
            let epoch = original.contentEpoch
            titles.removeAll()
            labels.removeAll()
            mode = next
            root.setNeedsRender()
            root.renderFrame()
            expect(titles == expected && labels["Row"] != nil, "exactly the requested titles in \(next), got \(titles)")
            expect(RetainedHeadlineScroll.builds == builds && drawing.scroll === original,
                   "the original scroll survives the change to \(next)")
            expect(original.contentEpoch == epoch + (changed ? 1 : 0),
                   "only a changed scrolling header invalidates the scroll in \(next)")
        }
        @MainActor func tap(_ label: String) {
            guard let p = labels[label] else { return expect(false, "missing toolbar button " + label) }
            root.pointerEvent(kind: 0, x: p.x, y: p.y)
            root.pointerEvent(kind: 1, x: p.x, y: p.y)
        }
        show(.items, [400])
        tap("Sort")
        tap("Edit")
        show(.legacy, [400])
        tap("Save")
        expect(taps == 3 && labels["Sort"] == nil && labels["Edit"] == nil,
               "changing the toolbar replaces its actions while the headline stays fixed")
        show(.scrolling, [700], changed: true)
        show(.scrolling, [700])
        title = "Archive"
        show(.scrolling, [700], changed: true)
        show(.scrolling, [700])
        show(.inline, [600], changed: true)
        show(.scrolling, [700], changed: true)
        show(.hidden, [], changed: true)
        show(.hidden, [])
        show(.fixed, [400])
        title = "Inbox"
        show(.fixed, [400])
        show(.scrolling, [700], changed: true)
        show(.items, [400], changed: true)
    }

    let swiftRoot = Runtime()
    Runtime.run(in: swiftRoot) {
        let drawing = Drawing(.swiftUI)
        Renderer.bind(drawing)
        swiftRoot.installRootView {
            NavigationStack { RetainedHeadlineScroll().navigationTitle(title) }
        }
        swiftRoot.start(host: StubHost(), width: 390, height: 844)
        guard let original = drawing.scroll else { return expect(false, "missing SwiftUI scroll") }
        let epoch = original.contentEpoch
        swiftRoot.setNeedsRender()
        swiftRoot.renderFrame()
        expect(drawing.scroll === original && original.contentEpoch == epoch,
               "rebuilding a stable SwiftUI title keeps the original scroll and cache")
        title = "Archive"
        swiftRoot.setNeedsRender()
        swiftRoot.renderFrame()
        expect(drawing.scroll === original && original.contentEpoch == epoch + 1,
               "a changed SwiftUI title invalidates the reused scroll once")
    }
}

// MARK: navigationBarBackButtonHidden

struct BackHiddenScreen: View {
    var body: some View {
        NavigationStack(path: .constant([1])) {
            Text("Root")
                .navigationDestination(for: Int.self) { number in
                    Text("Screen \(number)").navigationTitle("Pushed").navigationBarBackButtonHidden()
                }
        }
    }
}

@MainActor
func checkBackButtonHidden(_ previous: MockRenderer) {
    Runtime.shared.installRootView { BackHiddenScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let semantic = lastFlatTree(previous)
    expect(findParam(semantic, key: "backHidden") == "1", "a host's own stack hears the Back is hidden")
    let drawing = DrawingMockRenderer()
    Renderer.bind(drawing)
    defer { Renderer.bind(previous) }
    Runtime.shared.installRootView { BackHiddenScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let drawn = HostFrame(drawing.lastTree!)
    expect(drawn.shows("Screen 1"), "the pushed screen shows")
    expect(flatNavbarParam(drawn.root, "back") == "0", "the drawn bar has no Back")
}

// MARK: Navigation level keys

/// A stack bound to a path of values.
struct LevelKeysScreen: View {
    let path: [Int]

    var body: some View {
        NavigationStack(path: .constant(path)) {
            Text("Root body")
                .navigationDestination(for: Int.self) { value in Text("Screen \(value)") }
        }
    }
}

/// The keys a host keys each level's saved state by: the path to it, so a
/// screen replaced at the same depth has a key of its own, and the same
/// path the same keys.
@MainActor
func checkNavigationLevelKeys(_ previous: MockRenderer) {
    func keys(_ path: [Int]) -> [String] {
        Runtime.shared.installRootView { LevelKeysScreen(path: path) }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        return (findParam(lastFlatTree(previous), key: "levelKeys") ?? "").split(separator: "\u{1E}").map(String.init)
    }
    let root = keys([])
    expect(root == ["root"], "a root alone is one level (got \(root))")
    let one = keys([1])
    let two = keys([2])
    expect(one.count == 2 && two.count == 2 && one[0] == "root", "a pushed screen adds a level (got \(one))")
    expect(one[1] != two[1], "a screen replaced at the same depth has a key of its own")
    expect(keys([1]) == one, "the same path, the same keys")
    let deeper = keys([1, 3])
    expect(deeper.count == 3 && Array(deeper.prefix(2)) == one, "a deeper level keeps the keys above it (got \(deeper))")
}

// MARK: A `.principal` item that isn't a button

/// A root whose bar has only a principal view: a styled title, nothing to tap.
struct PrincipalTitleScreen: View {
    var body: some View {
        NavigationStack {
            List { Text("Row") }
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Text("Brand").font(.headline)
                    }
                }
        }
    }
}

@MainActor
func checkPrincipalTitleView(_ previous: MockRenderer) {
    Runtime.shared.installRootView { PrincipalTitleScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    expect(findParam(lastFlatTree(previous), key: "principalContent") == "1",
           "a principal item with nothing to tap is the stack's principal view (got \(findParam(lastFlatTree(previous), key: "principalContent") ?? "none"))")

    let drawing = DrawingMockRenderer()
    Renderer.bind(drawing)
    defer { Renderer.bind(previous) }
    Runtime.shared.installRootView { PrincipalTitleScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let drawn = HostFrame(drawing.lastTree!)
    expect(flatHasNavbar(drawn.root), "a root whose bar has only a principal view has a bar")
    expect(drawn.shows("Brand"), "and the principal view is in it")
}

// MARK: A bar item's offset, padding and colour

/// A leading item moved in from where the bar puts it (`.offset` outside its
/// button and inside it, `.padding` on its leading edge) and drawn white;
/// trailing items left as the bar draws them, but for a padded, tinted symbol
/// (a bordered button's own padding is its look, not the app's).
struct PlacedBarItemScreen: View {
    var body: some View {
        NavigationStack {
            List { Text("Row") }
                .navigationTitle("Inbox")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {} label: {
                            Text("\u{E900}").font(.custom("SomeIconFont", size: 20))
                                .foregroundStyle(.white)
                                .offset(x: 1)
                        }
                        .padding(.leading, 6)
                        .offset(x: 2, y: -2)
                    }
                    ToolbarItem(placement: .topBarTrailing) { Button("Edit") {} }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {} label: {
                            Image(systemName: "gear").foregroundStyle(Color(red: 1, green: 0, blue: 0, opacity: 0.5))
                        }
                        .padding(EdgeInsets(top: 1, leading: 2, bottom: 3, trailing: 4.5))
                    }
                    ToolbarItem(placement: .topBarTrailing) { Button {} label: { Image(systemName: "plus") } }
                    ToolbarItem(placement: .confirmationAction) { Button("Done") {}.buttonStyle(.borderedProminent) }
                }
        }
    }
}

@MainActor
func checkPlacedBarItems(_ previous: MockRenderer) {
    Runtime.shared.installRootView { PlacedBarItemScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let stacks = flatNodes(lastFlatTree(previous)) { $0.kind == .hostview && $0.view == "navstack" }
    expect(stacks.count == 1, "one stack (got \(stacks.count))")
    guard let stack = stacks.first else { return }
    func check(_ key: String, _ expected: String, _ what: String) {
        let got = param(stack, key) ?? ""
        expect(got == expected, "\(what) (\(key): \(got.debugDescription), not \(expected.debugDescription))")
    }
    check("leadingOffsets", "3,-2", "a bar item's `.offset`s, outside its button and inside it, move it")
    check("leadingPaddings", "0,6,0,0", "a bar item's padding goes with it")
    check("leadingColors", "1,1,1,1", "a bar item's label's colour goes with it")
    check("trailingOffsets", "", "items with no `.offset` add nothing")
    check("trailingPaddings", "\n1,2,3,4.5\n\n", "an item without padding has none in its place, nor has a bordered button for its own")
    check("trailingColors", "\n1,0,0,0.5\n\n", "an item whose colour is automatic has none, a symbol's is its colour")

    // The bar the core draws itself takes them back per item.
    let styles = _BarItemStyle.parse(["leadingOffsets": "3,-2", "leadingPaddings": "0,6,0,0", "leadingColors": "1,1,1,1"],
                                     side: "leading", count: 1)
    expect(styles.count == 1 && styles[0].offset == CGSize(width: 3, height: -2)
           && styles[0].padding == EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 0)
           && styles[0].color.map { $0.red == 1 && $0.alpha == 1 } == true,
           "a drawn bar reads an item's place and colour back")
    let plain = _BarItemStyle.parse([:], side: "trailing", count: 2)
    expect(plain.count == 2 && plain.allSatisfy { $0.offset == .zero && $0.padding == EdgeInsets() && $0.color == nil },
           "and nothing for items without them")
}

// MARK: An icon font's glyph as a bar item

/// An icon-only bar item: a private-use glyph in an icon font, in a stack.
struct IconFontBarItemScreen: View {
    var body: some View {
        NavigationStack {
            List { Text("Row") }
                .navigationTitle("Inbox")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {} label: { Text("\u{E900}").font(.custom("SomeIconFont", size: 20)) }
                            .accessibilityLabel("Back")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {} label: { Text("\u{E901}").font(.custom("SomeIconFont", size: 20)) }
                    }
                }
        }
    }
}

/// The glyph's font reaches the bar through the stack's params (they were
/// once listed by hand there, and the fonts weren't among them).
@MainActor
func checkIconFontBarItem(_ previous: MockRenderer) {
    Runtime.shared.installRootView { IconFontBarItemScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let stacks = flatNodes(lastFlatTree(previous)) { $0.kind == .hostview && $0.view == "navstack" }
    expect(stacks.count == 1, "one stack (got \(stacks.count))")
    guard let stack = stacks.first else { return }
    expect(param(stack, "leading") == "\u{E900}" && param(stack, "trailingItems") == "\u{E901}",
           "an icon-font item's title is its glyph (leading \(param(stack, "leading")?.unicodeScalars.map { String($0.value, radix: 16) } ?? []))")
    expect(param(stack, "leadingFonts") == "SomeIconFont\t20.0" && param(stack, "trailingFonts") == "SomeIconFont\t20.0",
           "an icon-font item's font reaches the stack's bar (leadingFonts \(param(stack, "leadingFonts")?.debugDescription ?? "none"), "
           + "trailingFonts \(param(stack, "trailingFonts")?.debugDescription ?? "none"))")
    expect(param(stack, "leadingLabels") == "Back", "and its accessibility label names it")
    expect((param(stack, "leadingSymbols") ?? "") == "", "it isn't a symbol")
}

// MARK: toolbarBackground

/// A root whose navigation bar's background is hidden (or left alone).
struct BarBackgroundScreen: View {
    let hidden: Bool

    var body: some View {
        NavigationStack {
            if hidden {
                List { Text("Row") }.navigationTitle("Inbox").toolbarBackground(.hidden, for: .navigationBar)
            } else {
                List { Text("Row") }.navigationTitle("Inbox")
            }
        }
    }
}

@MainActor
func checkToolbarBackground(_ previous: MockRenderer) {
    Runtime.shared.installRootView { BarBackgroundScreen(hidden: true) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    expect(findParam(lastFlatTree(previous), key: "barBackground") == "hidden", "a host's own stack hears its bar's background is hidden")
    Runtime.shared.installRootView { BarBackgroundScreen(hidden: false) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    expect((findParam(lastFlatTree(previous), key: "barBackground") ?? "") == "", "and nothing when the screen says nothing")
}

// MARK: A GeometryReader's content at its top leading corner

struct GeometryPlacementScreen: View {
    var body: some View {
        GeometryReader { proxy in
            Text("Empty").frame(height: proxy.size.height * 0.8)
        }
    }
}

@MainActor
func checkGeometryReaderPlacement(_ mock: MockRenderer) {
    Runtime.shared.installRootView { GeometryPlacementScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let readers = flatNodes(lastFlatTree(mock)) { param($0, "geo") != nil }
    expect(readers.count == 1, "one reader (got \(readers.count))")
    expect(readers.first.map { $0.alignH == .start && $0.alignV == .start } == true,
           "a host places the reader's content at its top leading corner, as SwiftUI does")
}

/// A control built during placement can be replaced by its drawing subtree.
@MainActor
private func checkGeometryControlPlacement() {
    final class Drawing: TreeRenderer {
        let componentStyle: ComponentStyle
        let semanticNavigation = false
        init(_ style: ComponentStyle) { componentStyle = style }
        private(set) var lastTree: RenderNode?
        @MainActor func render(tree: RenderNode) { lastTree = tree }
    }
    for style in [ComponentStyle.swiftUI, .jetpackCompose] {
        let runtime = Runtime(), host = StubHost(), drawing = Drawing(style)
        Runtime.run(in: runtime) {
            Renderer.bind(drawing)
            var edits: [Int] = []
            runtime.installRootView {
                GeometryReader { _ in
                    Picker("Choice", selection: Binding(get: { 11 }, set: { edits.append($0) })) {
                        Text("Left").tag(11)
                        Text("Right").tag(37)
                    }.pickerStyle(.segmented)
                }
            }
            runtime.start(host: host, width: 390, height: 844)
            guard let tree = drawing.lastTree else { return expect(false, "missing reader") }
            for width in [390.0, 414.0] {
                if width != 390 { runtime.resize(width: width, height: 844) }
                expect(drawing.lastTree === tree, "the reader is retained across a resize")
                runtime.drawTree(root: tree)
                let labels = laidOutViews(tree).filter { $0.kind == "text" && !$0.frame.isEmpty }
                expect(labels.map { $0.label } == ["Left", "Right"],
                       "\(style) places both segments inside a reader at width \(width)")
                if width == 414, let right = labels.first(where: { $0.label == "Right" }) {
                    let x = Double(right.frame.midX), y = Double(right.frame.midY)
                    runtime.pointerEvent(kind: 0, x: x, y: y)
                    runtime.pointerEvent(kind: 1, x: x, y: y)
                }
            }
            expect(edits == [37], "\(style) reader selects the tapped tag once after resize")
        }
    }
}

// MARK: toolbarVisibility

/// A root with a title and a toolbar item, its bar hidden; or a bare root
/// (no title, nothing in the bar), its bar made visible.
struct BarVisibilityScreen: View {
    let hidden: Bool

    var body: some View {
        NavigationStack {
            if hidden {
                List { Text("Row") }
                    .navigationTitle("Inbox")
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Edit") {} } }
                    .toolbarVisibility(.hidden, for: .navigationBar)
            } else {
                List { Text("Row") }
                    .toolbar(.visible, for: .navigationBar)
            }
        }
    }
}

/// A root whose bar is hidden, with a screen pushed over it (or not); the
/// pushed screen says nothing of its bar.
struct BarVisibilityPushScreen: View {
    let pushed: Bool

    var body: some View {
        NavigationStack(path: .constant(pushed ? [1] : [Int]())) {
            List { Text("Row") }
                .navigationTitle("Inbox")
                .toolbarVisibility(.hidden, for: .navigationBar)
                .navigationDestination(for: Int.self) { _ in
                    Text("Detail body").navigationTitle("Detail")
                }
        }
    }
}

/// A titled root, its bar `.automatic` or left alone.
struct BarAutomaticScreen: View {
    let automatic: Bool

    var body: some View {
        NavigationStack {
            if automatic {
                List { Text("Row") }.navigationTitle("Inbox").toolbarVisibility(.automatic, for: .navigationBar)
            } else {
                List { Text("Row") }.navigationTitle("Inbox")
            }
        }
    }
}

/// A screen with a `.bottomBar` item, the bottom bar hidden or not.
struct BottomBarVisibilityScreen: View {
    let hidden: Bool

    var body: some View {
        NavigationStack {
            List { Text("Row") }
                .navigationTitle("Inbox")
                .toolbar { ToolbarItem(placement: .bottomBar) { Button("Compose") {} } }
                .toolbarVisibility(hidden ? .hidden : .automatic, for: .bottomBar)
        }
    }
}

/// A search field placed in the bottom bar, the bar hidden or not.
struct BottomBarSearchVisibilityScreen: View {
    let hidden: Bool
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List { Text("Row") }
                .navigationTitle("Inbox")
                .searchable(text: $query, prompt: "Find mail")
                .toolbar {
                    DefaultToolbarItem(kind: .search, placement: .bottomBar)
                    ToolbarSpacer(.fixed, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) {
                        Button("New", systemImage: "square.and.pencil") {}
                    }
                }
                .toolbarVisibility(hidden ? .hidden : .automatic, for: .bottomBar)
        }
    }
}

/// Two tabs; the first hides the tab bar while it is shown.
struct TabBarVisibilityScreen: View {
    let selected: Int

    var body: some View {
        TabView(selection: .constant(selected)) {
            Text("Mail body")
                .toolbarVisibility(.hidden, for: .tabBar)
                .tabItem { Text("Mail") }
                .tag(0)
            Text("Notes body")
                .tabItem { Text("Notes") }
                .tag(1)
        }
    }
}

/// Tabs with badges: a number, none for 0, words, a literal's words without
/// their marks, and none for a nil Text; two modifiers on one tab both hold.
struct TabBadgeScreen: View {
    let unread: Int
    let words: String

    var body: some View {
        TabView {
            Tab("Inbox", systemImage: "tray") { Text("a") }
                .badge(unread)
            Tab("Drafts", systemImage: "pencil") { Text("b") }
                .badge(words)
            Tab("News", systemImage: "bell") { Text("c") }
                .badge("**New**")
                .customizationID("news")
            Tab("Plain", systemImage: "gear") { Text("d") }
                .badge(Text?.none)
            Tab("Pinned", systemImage: "pin") { Text("e") }
                .customizationID("pinned")
                .customizationBehavior(.disabled, for: .sidebar)
                .badge(Text("7"))
        }
        .tabViewCustomization(.constant(TabViewCustomization()))
    }
}

@MainActor
func checkTabBadges(_ mock: MockRenderer) {
    func params(_ unread: Int, _ words: String) -> [String?] {
        Runtime.shared.installRootView { TabBadgeScreen(unread: unread, words: words) }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        let tree = lastFlatTree(mock)
        return (0..<5).map { findParam(tree, key: "badge\($0)") }
    }
    expect(params(3, "*new*") == ["3", "*new*", "New", nil, "7"], "a tab's badge: a number, words as they are, a literal's without its marks")
    expect(params(0, "") == [nil, nil, "New", nil, "7"], "no badge for 0, for no words, or for a nil Text")
    let tree = lastFlatTree(mock)
    expect(findParam(tree, key: "cid2") == "news" && findParam(tree, key: "cid4") == "pinned" && findParam(tree, key: "fixed4") == "1",
           "a tab keeps its customization beside its badge, and each of two modifiers on it")
}

func flatHasNavbar(_ node: IsoFlat_Node) -> Bool {
    node.view == "navbar" || node.ch.contains(where: flatHasNavbar)
}

/// The drawn navigation bar's title, if there is a bar.
func flatNavbarTitle(_ node: IsoFlat_Node) -> String? {
    if node.view == "navbar" { return node.params.first { $0.key == "title" }?.value }
    for child in node.ch {
        if let title = flatNavbarTitle(child) { return title }
    }
    return nil
}

func flatHasTabbar(_ node: IsoFlat_Node) -> Bool {
    node.view == "tabbar" || node.ch.contains(where: flatHasTabbar)
}

@MainActor
func checkToolbarVisibility(_ previous: MockRenderer) {
    Runtime.shared.installRootView { BarVisibilityScreen(hidden: true) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    expect(findParam(lastFlatTree(previous), key: "barVisibility") == "hidden", "a host's own stack hears its bar is hidden")
    Runtime.shared.installRootView { BarVisibilityScreen(hidden: false) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    expect(findParam(lastFlatTree(previous), key: "barVisibility") == "visible", "and that it is visible")

    // A search field placed in a hidden bottom bar is hidden with it; it
    // doesn't move to the navigation bar (the navstack's searchPrompt).
    Runtime.shared.installRootView { BottomBarSearchVisibilityScreen(hidden: false) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    var tree = lastFlatTree(previous)
    expect(findParam(tree, key: "bottomBar") == "search\nfixed\nbutton" && findParam(tree, key: "searchPrompt") == nil,
           "a bottom bar's search field is the bar's (bottomBar \(findParam(tree, key: "bottomBar") ?? "none"), "
               + "navigation bar's \(findParam(tree, key: "searchPrompt") ?? "none"))")
    Runtime.shared.installRootView { BottomBarSearchVisibilityScreen(hidden: true) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    tree = lastFlatTree(previous)
    expect(findParam(tree, key: "bottomBar") == nil && findParam(tree, key: "searchPrompt") == nil,
           "hidden with its bar, in no bar (navigation bar's \(findParam(tree, key: "searchPrompt") ?? "none"))")

    let drawing = DrawingMockRenderer()
    Renderer.bind(drawing)
    defer { Renderer.bind(previous) }
    Runtime.shared.installRootView { BarVisibilityScreen(hidden: true) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    var drawn = HostFrame(drawing.lastTree!)
    expect(drawn.shows("Row"), "the hidden bar's screen shows")
    expect(!flatHasNavbar(drawn.root), "the drawn stack has no bar")
    expect(!drawn.shows("Inbox"), "nor the title, large or inline")
    Runtime.shared.installRootView { BarVisibilityScreen(hidden: false) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    drawn = HostFrame(drawing.lastTree!)
    expect(flatHasNavbar(drawn.root), "a bare root's bar, made visible, is drawn")

    // A screen pushed over a root whose bar is hidden has its bar back; back
    // at the root, the bar is hidden again.
    Runtime.shared.installRootView { BarVisibilityPushScreen(pushed: true) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    drawn = HostFrame(drawing.lastTree!)
    expect(drawn.shows("Detail body"), "the pushed screen shows")
    expect(flatHasNavbar(drawn.root), "with its bar")
    expect(flatNavbarTitle(drawn.root) == "Detail", "and its title")
    Runtime.shared.installRootView { BarVisibilityPushScreen(pushed: false) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    drawn = HostFrame(drawing.lastTree!)
    expect(drawn.shows("Row") && !flatHasNavbar(drawn.root), "the root's bar is hidden again")

    // `.automatic` is as if nothing were said.
    Runtime.shared.installRootView { BarAutomaticScreen(automatic: false) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let plain = HostFrame(drawing.lastTree!)
    Runtime.shared.installRootView { BarAutomaticScreen(automatic: true) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    drawn = HostFrame(drawing.lastTree!)
    expect(drawn.shows("Inbox") == plain.shows("Inbox"), "automatic keeps the title as it was")
    expect(flatHasNavbar(drawn.root) == flatHasNavbar(plain.root), "and the bar")

    // `.bottomBar`: hidden, the screen's bottom-bar items are left out.
    Runtime.shared.installRootView { BottomBarVisibilityScreen(hidden: false) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    expect(HostFrame(drawing.lastTree!).shows("Compose"), "a bottom bar's item shows")
    Runtime.shared.installRootView { BottomBarVisibilityScreen(hidden: true) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    drawn = HostFrame(drawing.lastTree!)
    expect(drawn.shows("Row") && !drawn.shows("Compose"), "hidden, it doesn't")

    // `.tabBar`: hidden while the tab that says so is shown.
    Runtime.shared.installRootView { TabBarVisibilityScreen(selected: 0) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    drawn = HostFrame(drawing.lastTree!)
    expect(drawn.shows("Mail body") && !flatHasTabbar(drawn.root), "the tab that hides the bar shows without it")
    Runtime.shared.installRootView { TabBarVisibilityScreen(selected: 1) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    drawn = HostFrame(drawing.lastTree!)
    expect(drawn.shows("Notes body") && flatHasTabbar(drawn.root), "another tab has the bar")

    // A host's own tab view hears it too.
    Renderer.bind(previous)
    Runtime.shared.installRootView { TabBarVisibilityScreen(selected: 0) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    expect(findParam(lastFlatTree(previous), key: "barHidden") == "1", "a host's own tabs hear the bar is hidden")
    Runtime.shared.installRootView { TabBarVisibilityScreen(selected: 1) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    expect(findParam(lastFlatTree(previous), key: "barHidden") == nil, "and not on another tab")
}

// MARK: a shape asked for its path in its own size

/// A pill from Core Graphics arcs, its radius half the height it is given.
struct CGPillShape: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = rect.height / 2
        let pill = CGMutablePath()
        pill.addArc(center: CGPoint(x: rect.minX + radius, y: rect.midY), radius: radius,
                    startAngle: .pi / 2, endAngle: 3 * .pi / 2, clockwise: false)
        pill.addArc(center: CGPoint(x: rect.maxX - radius, y: rect.midY), radius: radius,
                    startAngle: 3 * .pi / 2, endAngle: .pi / 2, clockwise: false)
        pill.closeSubpath()
        return Path(pill)
    }
}

struct PillScreen: View {
    var body: some View {
        CGPillShape().fill(Color.blue).frame(width: 100, height: 20)
    }
}

@MainActor
func checkPathInFrame(_ mock: MockRenderer) {
    Runtime.shared.installRootView { PillScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let shapes = flatNodes(lastFlatTree(mock)) { $0.kind == .shape }
    guard let text = shapes.first.flatMap({ param($0, "path") }) else { return expect(false, "the pill carries a path") }
    // Its top edge: the points on y = 0 run from one end's radius to the other's.
    let numbers = text.split(separator: " ").compactMap { Double($0) }
    var top: [Double] = []
    var i = 0
    while i + 1 < numbers.count {
        if abs(numbers[i + 1]) < 0.001 { top.append(numbers[i]) }
        i += 2
    }
    expect(abs((top.min() ?? 0) - 0.1) < 0.01 && abs((top.max() ?? 0) - 0.9) < 0.01,
           "the pill's ends are as round as it is tall in its 100 x 20 frame (top edge \(top.min() ?? -1)...\(top.max() ?? -1))")
}

// MARK: Gesture priorities, springs and accessibility actions

struct GesturePrioritiesScreen: View {
    var body: some View {
        VStack {
            Rectangle().frame(height: 100).highPriorityGesture(DragGesture())
            Rectangle().frame(height: 100).simultaneousGesture(DragGesture(), isEnabled: false)
            Rectangle().frame(height: 100)
                .accessibilityAction { }
                .accessibilityAction(.escape) { }
                .accessibilityAction(named: "Archive") { }
                .accessibilityAction(named: Text("Delete")) { }
        }
        // `.spring()` resolves (Apple's response spring is disfavoured), as do
        // the interactive springs.
        .animation(.spring(), value: 1)
        .animation(.interactiveSpring, value: 2)
        .animation(.interactiveSpring(response: 0.2), value: 3)
    }
}

@MainActor
func checkGesturePriorities(_ mock: MockRenderer) {
    Runtime.shared.installRootView { GesturePrioritiesScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let encoder = FlatTreeEncoder()
    _ = lastFlatTree(mock, encoder)
    let drags = encoder.handlers.keys.filter { $0.hasSuffix(".drag") }.count
    expect(drags == 1, "a high-priority gesture recognizes and a disabled simultaneous one doesn't (\(drags) drag handlers)")
    expect(AccessibilityActionKind(named: Text("Archive")) != .default, "a named action kind is its own")
}

/// An elliptical gradient travels as a radial one with its radii fractions
/// ("ell"), and the desktop hosts' decoder keeps them; `Color.gradient`
/// fills top to bottom, lighter at the top.
struct EllipticalScreen: View {
    var body: some View {
        VStack {
            Rectangle().fill(.ellipticalGradient(colors: [.white, .blue], startRadiusFraction: 0.1, endRadiusFraction: 0.6))
                .frame(width: 100, height: 50)
            Rectangle().fill(Color.green.gradient).frame(width: 100, height: 50)
        }
    }
}

@MainActor
func checkEllipticalGradient(_ mock: MockRenderer) {
    checkAngularGradientAngles(mock)
    Runtime.shared.installRootView { EllipticalScreen() }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    let gradients = flatNodes(lastFlatTree(mock)) { $0.gradient != nil }.compactMap(\.gradient)
    expect(gradients.contains { $0.contains("\"kind\":\"radial\"") && $0.contains("\"ell\":[0.1,0.6]") },
           "an elliptical gradient's fractions travel (\(gradients))")
    expect(gradients.contains { $0.contains("\"kind\":\"linear\"") && $0.contains("\"p0\":[0.5,0]") },
           "Color.gradient fills top to bottom (\(gradients))")
    let decoded = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: decoded))
    let again = getRoot(byteBuffer: &buffer) as IsoFlat_Node
    let kept = flatNodes(again) { $0.gradient?.contains("\"ell\":[0.1,0.6]") == true }
    expect(!kept.isEmpty, "and the decoder keeps them")
}

/// Rounding an angular gradient's angles to four decimals stretches even
/// one full turn. Check the numbers the native host reads, then change
/// the turn slightly and carry the edit through the retained decoder.
@MainActor
private func checkAngularGradientAngles(_ mock: MockRenderer) {
    let encoder = FlatTreeEncoder()
    let decoder = FlatTreeDecoder { _, _ in }
    var retained: RenderNode?
    func check(_ root: IsoFlat_Node, start: Double, end: Double, _ label: String) {
        let fills = flatNodes(root) { $0.gradient != nil }.compactMap(\.gradient)
        guard fills.count == 1, let paint = parseJSON(fills[0]) else {
            expect(false, "\(label) has one readable angular fill")
            return
        }
        expect(paint["a0"].double == start, "\(label) keeps the start angle \(start)")
        expect(paint["a1"].double == end, "\(label) keeps the end angle \(end)")
    }
    for (start, end) in [(0.0, 2 * Double.pi), (-Double.pi / 7, Double.pi / 3),
                         (-Double.pi / 7, Double.pi / 3 + 0.000001)] {
        Runtime.shared.installRootView {
            Circle().fill(AngularGradient(colors: [.orange, .yellow, .orange], center: .center,
                                          startAngle: .radians(start), endAngle: .radians(end)))
        }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        check(lastFlatTree(mock), start: start, end: end, "host gradient")
        let bytes = encoder.encodePatch(root: mock.lastTree!)
        let updated = decoder.applyPatch(bytes: bytes, to: retained)
        retained = updated
        var buffer = ByteBuffer(bytes: FlatTreeEncoder().encode(root: updated))
        check(getRoot(byteBuffer: &buffer), start: start, end: end, "retained gradient")
    }
}

/// A DatePicker's value in the user's calendar: its date and time sent to
/// the host as parts, and a host's change to one keeping the other.
@MainActor
func checkDatePickerValue(_ mock: MockRenderer) {
    var parts = DateComponents()
    parts.year = 2026
    parts.month = 11
    parts.day = 1
    parts.hour = 7
    parts.minute = 30
    let start = Calendar.current.date(from: parts)!
    let value = DatePickerValue(start)
    expect(value.date == "2026-11-01" && value.time == "07:30", "the date and time sent (\(value.date) \(value.time))")
    let newDay = DatePickerValue.date(start, changedBy: "2026-12-25").map(DatePickerValue.init)
    expect(newDay?.date == "2026-12-25" && newDay?.time == "07:30", "a new date keeps the time")
    let newTime = DatePickerValue.date(start, changedBy: "time:18:05").map(DatePickerValue.init)
    expect(newTime?.date == "2026-11-01" && newTime?.time == "18:05", "a new time keeps the date")
    let both = DatePickerValue.date(start, changedBy: "2027-01-02T09:15").map(DatePickerValue.init)
    expect(both?.date == "2027-01-02" && both?.time == "09:15", "both at once")
    expect(DatePickerValue.date(start, changedBy: "nonsense") == nil, "a value of neither form is refused")
    // Stepped a part at a time, as a drawn picker does.
    for (day, component, count, expected) in [
        ("2026-01-31", Calendar.Component.month, 1, "2026-02-28"), ("2028-01-31", .month, 1, "2028-02-29"),
        ("2028-02-29", .year, 1, "2029-02-28"), ("2026-12-31", .day, 1, "2027-01-01"), ("2026-01-15", .month, -1, "2025-12-15"),
    ] {
        let stepped = DatePickerValue.day(day, stepping: component, by: count)
        expect(stepped == expected, "\(day) and \(count) \(component) is \(expected) (\(stepped))")
    }
    expect(DatePickerValue.time("23:59", hours: 1) == "00:59" && DatePickerValue.time("00:00", hours: -1) == "23:00", "hours go round")
    expect(DatePickerValue.time("07:59", minutes: 1) == "07:00" && DatePickerValue.time("07:00", minutes: -1) == "07:59", "minutes go round alone")
}

private var pickedDate = Date(timeIntervalSince1970: 0)

/// A DatePicker's range: what is shown and picked is never outside it, and the
/// hosts are told its limits.
@MainActor
func checkDatePickerRange(_ mock: MockRenderer) {
    func date(_ text: String) -> Date { DatePickerValue.date(Date(timeIntervalSince1970: 0), changedBy: text)! }
    let binding = Binding(get: { pickedDate }, set: { pickedDate = $0 })
    /// What the host is told, and what it does with a pick.
    func built<Label: View>(_ picker: DatePicker<Label>) -> (told: IsoFlat_Node?, pick: (String) -> Void) {
        Runtime.shared.installRootView { VStack { picker } }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        let encoder = FlatTreeEncoder()
        let node = flatNodes(lastFlatTree(mock, encoder)) { $0.view == "datepicker" }.first
        return (node, { value in
            Runtime.shared.installTreeHandlers(encoder.handlers)
            if let edit = node?.edit { Runtime.shared.hostViewEvent(id: edit, value: value) }
        })
    }
    func shown(_ picker: (told: IsoFlat_Node?, pick: (String) -> Void)) -> [String] {
        guard let node = picker.told else { return [] }
        return [node.v ?? ""] + ["time", "minDate", "minTime", "maxDate", "maxTime"].map { param(node, $0) ?? "" }
    }
    let first = date("2026-03-10T09:15"), last = date("2026-03-20T17:45")
    pickedDate = date("2026-03-12T12:00")
    let both = built(DatePicker("Due", selection: binding, in: first...last))
    expect(shown(both) == ["2026-03-12", "12:00", "2026-03-10", "", "2026-03-20", ""], "a day between them has every time: \(shown(both))")
    // A picked day keeps the time, unless that is before the range on that day.
    both.pick("2026-03-10")
    expect(pickedDate == date("2026-03-10T12:00"), "the first day is in it")
    let onFirst = built(DatePicker("Due", selection: binding, in: first...last))
    expect(shown(onFirst) == ["2026-03-10", "12:00", "2026-03-10", "09:15", "2026-03-20", ""], "whose times start at its own: \(shown(onFirst))")
    onFirst.pick("time:08:00")
    expect(pickedDate == first, "an earlier one is the first there is")
    onFirst.pick("2026-04-01")
    expect(pickedDate == last, "and a later day the last")
    // A date outside it is shown inside it, and the app's left alone until one is picked.
    pickedDate = date("2020-01-01T00:00")
    var after = built(DatePicker("Due", selection: binding, in: first...))
    expect(shown(after) == ["2026-03-10", "09:15", "2026-03-10", "09:15", "", ""], "from a date on: \(shown(after))")
    expect(pickedDate == date("2020-01-01T00:00"), "showing it writes nothing")
    after.pick("2030-01-01")
    expect(pickedDate == date("2030-01-01T09:15"), "a pick starts from the date shown: \(pickedDate)")
    after = built(DatePicker("Due", selection: binding, in: ...last))
    expect(shown(after) == ["2026-03-20", "17:45", "", "", "2026-03-20", "17:45"], "up to a date: \(shown(after))")
    expect(shown(built(DatePicker("Due", selection: binding))) == ["2030-01-01", "09:15", "", "", "", ""], "and without a range, any")
}

/// `.datePickerStyle`: a month in place, and an app's own style.
@MainActor
func checkDatePickerStyle(_ previous: MockRenderer) {
    // A month's days, against Foundation's calendar.
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = TimeZone(secondsFromGMT: 0)!
    var wrong: [String] = []
    for count in stride(from: 1899 * 12, to: 2101 * 12, by: 1) {
        let month = CalendarMonth(of: "2026-01-31")!.stepped(by: count - 2026 * 12)
        let first = gregorian.date(from: DateComponents(year: month.year, month: month.month, day: 1))!
        let length = gregorian.range(of: .day, in: .month, for: first)!.count, weekday = gregorian.component(.weekday, from: first) - 1
        if month.length != length || month.firstWeekday != weekday { wrong.append(month.title) }
    }
    expect(wrong.isEmpty, "every month from 1899 to 2100 has its days: \(wrong.prefix(3))")
    expect(CalendarMonth(of: "2026-01-31")?.stepped(by: -1).title == "December 2025" && CalendarMonth(of: "nonsense") == nil, "a month steps over a year")

    let drawing = LayingOutMockRenderer()
    Renderer.bind(drawing)
    defer { Renderer.bind(previous) }
    func settle() { var n = 0; while Runtime.shared.wantsFrame && n < 40 { Runtime.shared.renderFrame(); n += 1 } }
    func at(_ text: String) -> Date { DatePickerValue.date(Date(timeIntervalSince1970: 0), changedBy: text)! }
    let binding = Binding(get: { pickedDate }, set: { pickedDate = $0; Runtime.shared.setNeedsRender() })
    var round = 0
    func show<V: View>(@ViewBuilder _ view: @escaping () -> V) {
        round += 1
        let id = round
        Runtime.shared.installRootView { VStack { view() }.id(id) }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        settle()
    }
    func frame() -> HostFrame { HostFrame(drawing.lastTree!) }
    func tap(_ words: String) { expect(frame().tap(words), "\(words) can be tapped"); settle() }

    pickedDate = at("2026-03-12T08:00")
    show { DatePicker("Due", selection: binding, in: at("2026-03-10T09:15")...at("2026-04-20T17:45")).datePickerStyle(.graphical) }
    expect(["March 2026", "SUN", "1", "31", "Time", "08:00"].allSatisfy(frame().shows) && !frame().shows("2026-03-12"), "the month in place, and the time")
    tap("15")
    expect(pickedDate == at("2026-03-15T08:00"), "a day keeps the time")
    tap("9")
    expect(pickedDate == at("2026-03-15T08:00"), "one before the range does nothing")
    tap("10")
    expect(pickedDate == at("2026-03-10T09:15"), "on the first day the time is the range's")
    // The months beside it, as far as the range goes; a date the app sets shows its own month.
    tap("March 2026")
    expect(frame().shows("2026") && frame().shows("Apr") && !frame().shows("31"), "its name opens the year's months")
    tap("Apr")
    expect(frame().shows("April 2026") && !frame().shows("31") && pickedDate == at("2026-03-10T09:15"), "turning picks nothing")
    tap("20")
    expect(pickedDate == at("2026-04-20T09:15") && frame().shows("April 2026"), "a day of the month turned to")
    pickedDate = at("2026-03-11T10:00")
    Runtime.shared.setNeedsRender()
    settle()
    expect(frame().shows("March 2026"), "the app's date shows its month")

    // With the year's months open the arrows go year by year, to the nearest
    // month there is to pick in where the same one isn't.
    func press(_ name: String) -> Bool {
        let button = flatNodes(frame().root) { param($0, "a11yLabel") == name }.first { $0.tap != nil && param($0, "disabled") != "1" }
        if let button { frame().send(button.tap, ""); settle() }
        return button != nil
    }
    pickedDate = at("2027-03-15T08:00")
    show { DatePicker("Due", selection: binding, in: at("2026-06-10")...at("2028-02-20"), displayedComponents: .date).datePickerStyle(.graphical) }
    tap("March 2027")
    expect(press("Previous Year") && frame().shows("2026"), "a year that begins later has an arrow to it")
    expect(!press("Previous Year"), "the year before it none")
    tap("2026")
    expect(frame().shows("June 2026"), "and shows its first month")
    tap("June 2026")
    expect(press("Next Year") && press("Next Year") && !press("Next Year"), "forwards as far as the range")
    tap("2028")
    expect(frame().shows("February 2028"), "to its last month")
    expect(!press("Next Month") && press("Previous Month") && frame().shows("January 2028"), "the days' arrows go month by month")
    pickedDate = at("2026-03-11T10:00")

    // The chosen day is on black, today on the tint: pale while another is chosen.
    func inks(today: String) -> [[Double]] {
        show { MonthCalendar(day: "2026-03-11", first: nil, last: nil, today: today, tint: Color(red: 1, green: 0, blue: 0), pick: { _ in }) }
        func ink(_ color: IsoFlat_ColorRGBA?) -> [Double] {
            color.map { [$0.r, $0.g, $0.b, $0.a].map { (Double($0) * 100).rounded() / 100 } } ?? []
        }
        let root = frame().root, day = String(today.suffix(2))
        return flatNodes(root) { $0.fill.map { $0.a > 0 } ?? false }.map { ink($0.fill) } + ["11", day].map { words in ink(flatNodes(root) { $0.v == words }.first?.color) }
    }
    let another = inks(today: "2026-03-20"), same = inks(today: "2026-03-11")
    expect(another == [[0, 0, 0, 1], [1, 0, 0, 0.12], [1, 1, 1, 1], [1, 0, 0, 1]], "the chosen day and today: \(another)")
    expect(same == [[1, 0, 0, 1], [1, 1, 1, 1], [1, 1, 1, 1]], "today chosen: \(same)")

    show { DatePicker("Due", selection: binding, displayedComponents: .hourAndMinute).datePickerStyle(.graphical) }
    expect(frame().shows("10:00") && !frame().shows("March 2026"), "a time alone has no month")
    show { DatePicker("Due", selection: binding, displayedComponents: .date).datePickerStyle(.compact) }
    expect(frame().shows("2026-03-11") && !frame().shows("March 2026"), "the compact one its field")

    // An app's own, which makes the platform's from what it is given.
    struct Framed: DatePickerStyle {
        func makeBody(configuration: Configuration) -> some View {
            VStack {
                configuration.label
                Text(configuration.minimumDate == nil ? "any" : "from")
                Text(configuration.displayedComponents == .date ? "a date" : "both")
                Button("Next") { configuration.selection += 86_400 }
                GraphicalDatePickerStyle().makeBody(configuration: configuration)
            }
        }
    }
    show { DatePicker("Due", selection: binding, in: at("2026-03-01")..., displayedComponents: .date).datePickerStyle(Framed()) }
    expect(["Due", "from", "a date", "March 2026"].allSatisfy(frame().shows), "an app's style has the picker's parts")
    tap("Next")
    expect(pickedDate == at("2026-03-12T10:00"), "and its date")
}

/// Where a control's label is more than words it is the app's own, beside the
/// control, which has its words for a screen reader alone.
@MainActor
func checkControlLabels(_ previous: MockRenderer) {
    let drawing = LayingOutMockRenderer()
    Renderer.bind(drawing)
    defer { Renderer.bind(previous) }
    let day = DatePickerValue.date(Date(timeIntervalSince1970: 0), changedBy: "2026-03-12T12:00")!
    struct Seen: Equatable { var words: Int, symbol: Bool, expands: Bool }
    func seen<V: View>(_ words: String, @ViewBuilder _ view: @escaping () -> V) -> Seen? {
        Runtime.shared.installRootView(view)
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        return drawing.lastTree.map(HostFrame.init).map { frame in
            let nodes = flatNodes(frame.root) { _ in true }
            return Seen(words: nodes.filter { $0.v == words }.count,
                        symbol: nodes.contains { param($0, "symbol") == "calendar" },
                        expands: nodes.contains { $0.expandW || $0.kind == .spacer })
        }
    }
    func picker<L: View>(@ViewBuilder _ label: () -> L) -> DatePicker<L> {
        DatePicker(selection: .constant(day), in: day..., displayedComponents: .date, label: label)
    }
    expect(seen("When") { VStack { picker { Label("When", systemImage: "calendar") } } } == Seen(words: 1, symbol: true, expands: true),
           "a date's label with a symbol: \(String(describing: seen("When") { VStack { picker { Label("When", systemImage: "calendar") } } }))")
    expect(seen("When") { VStack { picker { Text("When") } } } == Seen(words: 1, symbol: false, expands: true), "one of words")
    expect(seen("When") { VStack { picker { Label("When", systemImage: "calendar") }.labelsHidden() } }
           == Seen(words: 0, symbol: false, expands: false), "hidden, neither")
    let choice = Picker("Sky", systemImage: "calendar", selection: .constant(0)) { Text("Clear").tag(0); Text("Rain").tag(1) }
    expect(seen("Sky") { Form { choice } } == Seen(words: 1, symbol: true, expands: true), "a picker's, in a Form's row")
    expect(seen("Sky") { Form { Picker("Sky", selection: .constant(0)) { Text("Clear").tag(0) } } }
           == Seen(words: 1, symbol: false, expands: true), "and one of words there")
    expect(seen("Sky") { VStack { choice } }?.words == 0, "elsewhere a picker shows its value alone")
}

/// A drawn switch has its tint while it is on.
@MainActor
func checkDrawnSwitchTint(_ previous: MockRenderer) {
    let drawing = LayingOutMockRenderer()
    Renderer.bind(drawing)
    defer { Renderer.bind(previous) }
    /// Whether anything drawn is filled with red, the tint.
    func tinted(_ on: Bool, disabled: Bool = false) -> Bool {
        let tint = Color(red: 1, green: 0, blue: 0)
        Runtime.shared.installRootView { VStack { Toggle("Lamp", isOn: .constant(on)).tint(tint).disabled(disabled) } }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        guard let tree = drawing.lastTree else { return false }
        return !flatNodes(HostFrame(tree).root) { $0.fill.map { $0.r == 1 && $0.g == 0 && $0.b == 0 } ?? false }.isEmpty
    }
    expect(tinted(true) && tinted(true, disabled: true), "a switch that is on has its tint")
    expect(!tinted(false), "one that is off doesn't")

    /// Whether its label is drawn, and whether anything fills the width.
    func shown(labelsHidden: Bool) -> [Bool]? {
        Runtime.shared.installRootView {
            let toggle = Toggle("Lamp", isOn: .constant(true))
            return VStack { if labelsHidden { toggle.labelsHidden() } else { toggle } }
        }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        return drawing.lastTree.map(HostFrame.init).map { [$0.shows("Lamp"), !flatNodes($0.root) { $0.expandW }.isEmpty] }
    }
    expect(shown(labelsHidden: false) == [true, true], "a Toggle is a row with its label")
    expect(shown(labelsHidden: true) == [false, false], "with .labelsHidden() it is the switch alone")
}

/// A drawn DatePicker shows and changes the parts it was asked for.
@MainActor
func checkDrawnDatePicker(_ previous: MockRenderer) {
    let drawing = LayingOutMockRenderer()
    Renderer.bind(drawing)
    defer { Renderer.bind(previous) }
    func settle() { var n = 0; while Runtime.shared.wantsFrame && n < 40 { Runtime.shared.renderFrame(); n += 1 } }
    // Each a view of its own: no pop-up of the one before stays open.
    var round = 0
    var days: ClosedRange<Date>?
    func show(_ components: DatePickerComponents, labelsHidden: Bool = false, disabled: Bool = false) -> HostFrame? {
        round += 1
        let days = days
        pickedDate = DatePickerValue.date(Date(timeIntervalSince1970: 0), changedBy: "2026-01-31T07:59")!
        Runtime.shared.installRootView {
            let binding = Binding(get: { pickedDate }, set: { pickedDate = $0 })
            let picker = days.map { DatePicker("When", selection: binding, in: $0, displayedComponents: components) }
                ?? DatePicker("When", selection: binding, displayedComponents: components)
            return VStack { if labelsHidden { picker.labelsHidden() } else { picker } }.disabled(disabled).id(round)
        }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        settle()
        return drawing.lastTree.map(HostFrame.init)
    }
    let day = show(.date), time = show(.hourAndMinute), both = show([.date, .hourAndMinute])
    expect(day?.shows("2026-01-31") == true && day?.shows("07:59") == false && day?.shows("When") == true, "the date alone")
    expect(time?.shows("07:59") == true && time?.shows("2026-01-31") == false && time?.shows("When") == true, "the time alone")
    expect(both?.shows("2026-01-31") == true && both?.shows("07:59") == true, "both")
    expect(show(.date, labelsHidden: true)?.shows("When") == false, "a hidden label isn't drawn")
    let off = show(.date, disabled: true)
    let layers = drawing.layers.count
    _ = off?.tap("2026-01-31")
    settle()
    expect(off?.shows("2026-01-31") == true && drawing.layers.count == layers, "a disabled one shows its date and doesn't open")

    // The time's own pop-up: its first + is the hour's; then the date's year.
    func step(_ face: String) -> DatePickerValue {
        _ = show([.date, .hourAndMinute])
        guard let tree = drawing.lastTree, HostFrame(tree).tap(face) else { expect(false, "\(face) opens"); return DatePickerValue(pickedDate) }
        settle()
        expect(drawing.layers.last.map { HostFrame($0).tap("+") } == true, "\(face) has its steps")
        settle()
        return DatePickerValue(pickedDate)
    }
    let hour = step("07:59"), year = step("2026-01-31")
    expect(hour.time == "08:59" && hour.date == "2026-01-31", "an hour on, the date kept (\(hour.date) \(hour.time))")
    expect(year.time == "07:59" && year.date == "2027-01-31", "a year on, the time kept (\(year.date) \(year.time))")

    // In a range the steps stop at its ends.
    let start = pickedDate
    func at(_ text: String) -> Date { DatePickerValue.date(start, changedBy: text)! }
    days = at("2026-01-10")...at("2026-06-30")
    let within = step("2026-01-31")
    expect(within.date == "2026-06-30", "a year on, the last day there is (\(within.date))")
    days = at("2026-01-31T07:00")...at("2026-01-31T08:20")
    let late = step("07:59")
    expect(late.time == "08:20", "an hour on, the last time there is (\(late.time))")
    days = at("2026-01-31T07:00")...at("2026-01-31T07:59")
    let stays = step("07:59")
    expect(stays.time == "07:59", "at the end already, nowhere (\(stays.time))")
}

/// A month in place as a renderer that draws it itself has it, and as a test
/// reads it (the headless head, a driver): the picker, and its days in it.
@MainActor
func checkDescribedMonth(_ previous: MockRenderer) {
    defer { Renderer.bind(previous) }
    func show(_ page: @escaping @MainActor () -> some View) {
        Runtime.shared.installRootView(page)
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        var n = 0
        while Runtime.shared.wantsFrame && n < 40 { Runtime.shared.renderFrame(); n += 1 }
    }
    let day = DatePickerValue.date(Date(timeIntervalSince1970: 0), changedBy: "2026-11-08T12:00")!
    final class Due { var day: Date; init(_ day: Date) { self.day = day } }
    func picker(_ due: Due) -> some View {
        VStack { DatePicker("Due", selection: Binding(get: { due.day }, set: { due.day = $0 })).datePickerStyle(.graphical) }.id("described")
    }

    // Drawn, its page goes with what it shows when another comes.
    Renderer.bind(LayingOutMockRenderer())
    weak var shown: Due?
    do {
        let due = Due(day)
        shown = due
        show { picker(due) }
    }
    expect(shown != nil, "a month is on the page")
    show { Text("one") }
    show { Text("two") }
    expect(shown == nil, "and goes with it")

    let describing = HeadlessLikeRenderer()
    Renderer.bind(describing)
    show { picker(Due(day)) }
    let described = FlatTreeEncoder()
    described.semantic = true
    let flat = describing.lastTree.flatMap { try? IsoFlat_Node(treeBytes: described.encode(root: $0)) }
    let pickers = flat.map { flatNodes($0) { $0.kind == .hostview && $0.view == "datepicker" && param($0, "style") == "graphical" } } ?? []
    expect(pickers.count == 1, "described as one picker (\(pickers.count))")
    let days = pickers.first.map { flatNodes($0) { (param($0, "a11yLabel") ?? "").contains(", November ") } } ?? []
    expect(days.count == 30, "with the month's days in it (\(days.count))")
}

@MainActor
func checkDocumentLayout() {
    var calls = 0
    let measure: TextTypesetter.Measure = { text, font in
        calls += 1
        return text == "fi" ? 15 : CGFloat(text.count) * font.size
    }
    let font = Font.system(size: 10)
    let storage = TextTypesetter([.init("ab cd ", font: font), .init("ef gh", font: font, color: .red)], measure: measure)
    let measured = calls
    var misses: [String] = []
    _ = TextTypesetter([.init("ab cd ef gh new", font: font)], reusing: storage) { text, font in
        misses.append(text)
        return measure(text, font)
    }
    expect(misses == ["new"], "an edit only measures words missing from the previous text: \(misses)")
    let page = CGRect(x: 0, y: 0, width: 100, height: 72)
    var box = TextContainer(columns: [page], lineHeight: 12,
                            exclusions: [.ellipse(CGRect(x: 30, y: 0, width: 40, height: 24))])
    var layout = TextLayoutManager(storage: storage, container: box, measure: measure)
    expect(layout.fragments.map(\.range) == [0..<3, 3..<6, 6..<9, 9..<11], "two fragments fit on each side of the exclusion")
    expect(layout.index(at: CGPoint(x: 73, y: 2), measure: measure) == 3, "hit on the far side of the exclusion")
    let selection = layout.selectionRects(1..<5, measure: measure)
    expect(selection.count == 2 && selection.first?.maxX == 30 && selection.last?.minX == 70, "selection skips the sphere")
    expect(layout.caret(at: 3, measure: measure)?.minX == 70, "soft break belongs to the following fragment")
    let afterSelection = calls
    box.exclusions = []
    layout = TextLayoutManager(storage: storage, container: box, measure: measure)
    expect(calls == afterSelection && measured > 0, "moving the exclusion reuses shaped advances")
    expect(layout.caret(at: 3, measure: measure)?.minX == 30, "caret follows the same word through reflow")
    expect(layout.selectionRects(1..<5, measure: measure).count == 1, "the two pieces of a selection join again")
    let string = "a🌐e\u{301}\nfi\n"
    let complex = TextTypesetter([.init(string, font: font)], measure: measure)
    layout = TextLayoutManager(storage: complex, container: box, measure: measure)
    expect(layout.end == string.utf16.count && !layout.hasMore, "all UTF-16 units accounted for")
    expect(layout.index(at: CGPoint(x: 18, y: 5), measure: measure) == 3, "caret skips a surrogate pair")
    expect(layout.index(at: CGPoint(x: 27, y: 5), measure: measure) == 5, "caret skips the combining accent")
    expect(layout.caret(at: 8, measure: measure)?.minX == 15, "whole ligature width governs placement")
    expect(layout.caret(at: 9, measure: measure)?.minY == 24, "a terminal newline leaves an insertion line")
    let tiny = TextContainer(columns: [CGRect(x: 0, y: 0, width: 3, height: 24),
                                       CGRect(x: 20, y: 0, width: 3, height: 12)], lineHeight: 12)
    layout = TextLayoutManager(storage: complex, container: tiny, measure: measure)
    expect(layout.fragments.map(\.range) == [0..<1, 1..<3, 3..<5] && layout.hasMore,
           "an unbreakable word wraps by cluster across columns")
    let twoLines = TextContainer(columns: [CGRect(x: 0, y: 0, width: 100, height: 24)], lineHeight: 12)
    layout = TextLayoutManager(storage: complex, container: twoLines, containing: 9, measure: measure)
    expect(layout.start == 9 && layout.caret(at: 9, measure: measure)?.minY == 0 && !layout.hasMore,
           "typing a final newline at the page boundary opens an empty line")
    var requests = 0
    let shaped = TextTypesetter([.init("AV", font: font)], measure: measure)
    shaped.caretPositions = { _, _, _, _, _ in requests += 1; return [0, 7, 20] }
    let pair = TextLayoutManager(storage: shaped, container: twoLines, measure: measure)
    expect(pair.caret(at: 1, measure: measure)?.minX == 7 &&
           pair.index(at: CGPoint(x: 4, y: 6), measure: measure) == 1 && requests == 1,
           "placement and hit testing share the shaped caret positions across kerning")
    let rtl = TextTypesetter([.init("אבג", font: font)], measure: measure)
    layout = TextLayoutManager(storage: rtl, container: box, measure: measure)
    expect(layout.index(at: CGPoint(x: 1, y: 6), measure: measure) == 3 &&
           layout.caret(at: 0, measure: measure)?.minX == 30, "visual order of a right-to-left run")
    box.exclusions = [.rectangle(page)]
    layout = TextLayoutManager(storage: storage, container: box, measure: measure)
    expect(layout.hasMore && layout.fragments.isEmpty, "fully excluded lines consume no text")
    let small = TextTypesetter([.init("one\ntwo\nthree", font: .system(size: 13))], measure: measure)
    let tight = TextContainer(columns: [CGRect(x: 5, y: 20, width: 180, height: 3 * 16.9)], lineHeight: 13 * 1.3)
    let full = TextLayoutManager(storage: small, container: tight, measure: measure)
    expect(full.fragments.count == 3 && full.end == small.length, "fractional height retains the third line")
    expect(full.selectionRects(0..<small.length, measure: measure).count == 3, "select through the last fractional line")

    // Each edit must agree with a fresh layout, including UTF-16 offsets
    // after the replaced paragraph, soft wraps, and empty terminal lines.
    var prior: TextTypesetter?
    var values = ["a\nb", "a\nx\nb", "a\nb", "abc\nbee 🌐\nend", "abc\nbeet\nend", "abc\n\nend", "go\nabc\n\nend",
                  "go\nabc\n\nend!", "go\r\nA\nend!", "go\r\nA\nend!\n", "日本\n", "", "e\u{301}", "é"]
    // Fixed-seed edits spanning soft and hard breaks, Unicode clusters and
    // insertion/deletion at the buffer boundaries. Keep the sequence small
    // enough to run in the mock suite on every host.
    var seed: UInt32 = 0x42c0ffee
    func pick(_ limit: Int) -> Int {
        seed = seed &* 1664525 &+ 1013904223
        return Int(seed >> 8) % limit
    }
    let pieces = ["", "x", " ", "\r", "\n", "\r\n", "🌐", "日本語", "fi", "e\u{301}", "🧑🏽‍💻"]
    var buffer = Array("one two\r\nthree four\nfive")
    for _ in 0..<300 {
        let start = pick(buffer.count + 1)
        let end = start + pick(min(3, buffer.count - start) + 1)
        buffer.replaceSubrange(start..<end, with: pieces[pick(pieces.count)])
        values.append(String(buffer))
    }
    for (step, value) in values.enumerated() {
        let next = TextTypesetter([.init(value, font: font)], reusing: prior, measure: measure)
        let whole = TextTypesetter([.init(value, font: font)], measure: measure)
        let height: CGFloat = step.isMultiple(of: 2) ? 42 : 800
        let space = TextContainer(columns: [CGRect(x: 0, y: 0, width: 48, height: height)], lineHeight: 14)
        let edited = TextLayoutManager(storage: next, container: space, measure: measure)
        let fresh = TextLayoutManager(storage: whole, container: space, measure: measure)
        let actual = edited.fragments.flatMap(\.runs)
        let reference = fresh.fragments.flatMap(\.runs)
        expect(next.length == value.utf16.count && edited.hasMore == fresh.hasMore &&
               edited.end == fresh.end && edited.fragments.map(\.range) == fresh.fragments.map(\.range) &&
               actual.map(\.width) == reference.map(\.width) && actual.map(\.range) == reference.map(\.range) &&
               actual.map(\.text) == reference.map(\.text),
               "edited and fresh layouts agree at step \(step)")
        prior = next
    }

}

@MainActor
func checkDrawnSelection(_ mock: MockRenderer) {
    let host = StubHost()
    var shaped = 0
    host.caretPositions = { word, size, _, _, _ in
        if word == "alpha" { shaped += 1 }
        return (0...word.count).map { Double($0) * size * 0.6 }
    }
    let runtime = Runtime.shared
    var start = CGPoint.zero
    var copy: CGPoint?
    host.onTextCenter = { [weak host] value, x, y in
        if value == "alpha beta" { start = CGPoint(x: x - 60, y: y) }
        if value == "Copy" && host?.drawing == true { copy = CGPoint(x: x, y: y) }
    }
    runtime.installRootView {
        Text("alpha beta").font(.system(size: 20)).textSelection(.enabled)
    }
    runtime.start(host: host, width: 300, height: 200)
    let source = FlatTreeEncoder()
    let reader = FlatTreeDecoder { _, _ in }
    let tree = reader.applyPatch(bytes: source.encodePatch(root: mock.lastTree!), to: nil)
    func draw() { copy = nil; runtime.drawTree(root: tree) }
    func pointer(_ kind: Int, _ point: CGPoint) {
        runtime.pointerEvent(kind: kind, x: point.x, y: point.y)
    }
    draw()
    let from = CGPoint(x: start.x + 1, y: start.y)
    let to = CGPoint(x: start.x + 60, y: start.y)
    pointer(0, from)
    pointer(2, to)
    pointer(3, to)
    draw()
    expect(copy == nil, "pointer cancellation drops a pending text selection")
    shaped = 0
    pointer(0, from)
    pointer(2, CGPoint(x: from.x + 24, y: from.y))
    draw()
    draw()
    expect(shaped == 1, "drawn selection reuses shaped stops across pointer moves and frames (got \(shaped))")
    pointer(2, to)
    pointer(1, to)
    draw()
    if let copy {
        pointer(0, copy)
        draw()
        pointer(1, copy)
    }
    expect(host.copied == "alpha", "select and copy a decoded Text range (got \(host.copied ?? "nil"))")
    draw()
    expect(copy == nil, "copy closes the menu")
    let paragraph = "alpha beta gamma"
    var line = CGPoint.zero
    host.onTextCenter = { value, x, y in
        if value == paragraph { line = CGPoint(x: x, y: y) }
        if value == "Copy" { copy = CGPoint(x: x, y: y) }
    }
    runtime.installRootView {
        ScrollView {
            VStack(spacing: 0) {
                Text("above").frame(height: 24)
                Text(paragraph).font(.system(size: 13)).frame(height: 60)
                Color.clear.frame(height: 400)
            }.textSelection(.enabled)
        }
    }
    runtime.start(host: host, width: 300, height: 180)
    let doc = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    func redraw() { copy = nil; runtime.drawTree(root: doc) }
    func selectLine() {
        let left = CGPoint(x: line.x - 62, y: line.y)
        let right = CGPoint(x: line.x + 62, y: line.y)
        pointer(4, left)
        pointer(2, right)
        pointer(1, right)
        redraw()
    }
    redraw()
    selectLine()
    if let copy { pointer(0, copy); pointer(1, copy) }
    expect(host.copied == paragraph, "a precisely fitted line includes its last word")
    redraw()
    selectLine()
    expect(copy != nil, "select a visible line in a scroll view")
    runtime.wheelEvent(x: 12, y: 64, deltaX: 0, deltaY: 31)
    redraw()
    expect(copy != nil, "clipping an earlier Text preserves the visible selection")
    if let copy { pointer(0, copy); pointer(1, copy) }
    expect(host.copied == paragraph, "the retained range still maps to the same text")

}

@MainActor
func checkPageCommands(_ mock: MockRenderer) {
    let host = StubHost()
    let runtime = Runtime.shared
    var reports: [(Range<Int>, Bool, Bool, Int)] = []
    var command = 0
    runtime.installRootView {
        TextEditor(text: .constant("one\ntwo\nthree\nfour\nfive"))
            .withTextContainer(columns: 1, spacing: 0, lineHeight: 24, excluding: [])
            .withPageControl("reader", request: command) { range, back, forward, request in
                expect(!host.drawing, "report page state after the draw")
                reports.append((range, back, forward, request))
            }
            .font(.system(size: 12))
    }
    runtime.start(host: host, width: 120, height: 48)
    let source = FlatTreeEncoder()
    let reader = FlatTreeDecoder { id, value in source.handlers[id]?(value) }
    func show(_ request: Int) {
        command = request
        runtime.setNeedsRender()
        runtime.renderFrame()
        let tree = reader.decode(bytes: source.encode(root: mock.lastTree!))
        runtime.drawTree(root: tree)
        runtime.drawTree(root: tree)
    }
    show(0)
    expect(reports.count == 1 && reports.last?.0.lowerBound == 0 && reports.last?.1 == false &&
           reports.last?.2 == true, "first page reports forward only")
    show(1)
    let second = reports.last?.0
    show(1)
    expect(reports.count == 2 && second?.lowerBound == 8 && reports.last?.1 == true &&
           reports.last?.2 == true, "repeated request advances only once")
    show(2)
    expect(reports.count == 3 && reports.last?.2 == false, "last page reports back only")
    show(-3)
    expect(reports.count == 4 && reports.last?.0 == second && reports.last?.3 == -3,
           "numbered back request returns to the same source range")

    show(-4) // Return to the first page before attaching the public controller.
    // Exercise the public binding through the real encoder. Keep the tree
    // carrying the last request, as a guest that redraws more slowly would.
    let pages = TextContainerController()
    var text = "one\ntwo\nthree\nfour\nfive"
    runtime.installRootView {
        TextEditor(text: .constant(text))
            .textContainer(lineHeight: 24, controller: pages)
            .font(.system(size: 12))
    }
    func currentTree() -> RenderNode {
        runtime.setNeedsRender()
        runtime.renderFrame()
        return reader.decode(bytes: source.encode(root: mock.lastTree!))
    }
    runtime.drawTree(root: currentTree())
    expect(pages.visibleRange == 0..<8 && pages.canGoForward, "controller receives first page")
    pages.goForward()
    let retained = currentTree()
    runtime.drawTree(root: retained)
    expect(pages.visibleRange == second, "controller acknowledges the page turn")
    runtime.resize(width: 120, height: 24)
    runtime.drawTree(root: retained)
    expect(pages.visibleRange == 8..<14, "controller takes a resize from the acknowledged tree")
    pages.goBack()
    runtime.resize(width: 120, height: 48)
    runtime.drawTree(root: retained)
    expect(pages.visibleRange == 8..<14, "an older resize cannot acknowledge the next request")
    runtime.drawTree(root: currentTree())
    expect(pages.visibleRange == 0..<8 && !pages.canGoBack, "the pending back request still works")

    // The spellings compare equal as Swift strings, but have different
    // source lengths. The same editor must update its UTF-16 offsets.
    text = "e\u{301}"
    runtime.drawTree(root: currentTree())
    expect(pages.visibleRange == 0..<2, "decomposed accent occupies two UTF-16 units")
    text = "é"
    runtime.drawTree(root: currentTree())
    expect(pages.visibleRange == 0..<1, "composed replacement updates the visible range")

    // Follow the caret across empty frames unless a later page request wins.
    func caret(_ mode: String, patch: Bool, inserting: Bool) {
        let guest = Runtime()
        Runtime.run(in: guest) {
            Renderer.bind(mock)
            let controller = TextContainerController()
            let host = StubHost()
            var covered = false
            var text = "one\ntwo\nthree\nfour"
            guest.installRootView {
                TextEditor(text: inserting ? Binding(get: { text }, set: { text = $0 })
                                           : .constant(text + "\nfive"))
                    .textContainer(lineHeight: 24, excluding: covered
                        ? [.rectangle(CGRect(x: 0, y: 0, width: 120, height: 48))] : [],
                        controller: controller)
                    .font(.system(size: 12))
            }
            guest.start(host: host, width: 120, height: 48)
            let encoder = FlatTreeEncoder()
            let decoder = FlatTreeDecoder { id, value in encoder.handlers[id]?(value) }
            var tree: RenderNode?
            @MainActor func draw() {
                guest.setNeedsRender()
                guest.renderFrame()
                let root = mock.lastTree!
                tree = patch ? decoder.applyPatch(bytes: encoder.encodePatch(root: root), to: tree)
                             : decoder.decode(bytes: encoder.encode(root: root))
                guest.drawTree(root: tree!)
            }
            @MainActor func drawAfterMove(whileEmpty check: () -> Void) {
                covered = mode == "covered"
                if mode == "collapsed" || mode == "turn" { guest.resize(width: 0, height: 48) }
                draw()
                guard mode != "visible" else { return }
                check()
                covered = false
                guest.resize(width: 120, height: 48)
                draw()
            }
            let label = mode + (patch ? " (patch)" : " (full tree)")
            draw()
            if inserting {
                controller.goForward()
                draw()
                expect(controller.visibleRange == 8..<18 && !controller.canGoForward, "second page " + label)
                guest.pointerEvent(kind: 0, x: 5, y: 33)
                guest.pointerEvent(kind: 1, x: 5, y: 33)
                guest.textSelectionChanged(start: 18, end: 18)
                draw()
                expect(controller.visibleRange == 8..<18, "end on second page " + label)
                let longer = text + "\nfive"
                guest.textChanged(longer)
                guest.textSelectionChanged(start: 23, end: 23)
                expect(text == longer, "text reaches the binding " + label)
                drawAfterMove {
                    // Empty frames must keep both the page start and the real Back step.
                    for _ in 0..<2 {
                        expect(controller.visibleRange == 8..<8 && !controller.canGoForward && controller.canGoBack,
                               "second page retained while empty " + label)
                        draw()
                    }
                }
                expect(controller.visibleRange == 19..<23 && controller.canGoBack && !controller.canGoForward,
                       "editor follows insertion " + label)
                for (range, back) in [(8..<19, true), (0..<8, false)] {
                    controller.goBack()
                    draw()
                    expect(controller.visibleRange == range && controller.canGoBack == back,
                           "real Back to offset \(range.lowerBound) " + label)
                }
            } else {
                guest.pointerEvent(kind: 0, x: 4, y: 12)
                guest.pointerEvent(kind: 1, x: 4, y: 12)
                guest.textSelectionChanged(start: 0, end: 0)
                draw()
                expect(controller.visibleRange == 0..<8 && controller.canGoForward, "first page " + label)
                guest.textSelectionChanged(start: 21, end: 21)
                if mode == "turn" { controller.goForward() }
                drawAfterMove {
                    let anchor = mode == "turn" ? 8 : 0
                    expect(controller.visibleRange == anchor..<anchor && !controller.canGoForward, "no lines " + label)
                }
                let page = mode == "turn" ? 8..<19 : 19..<23
                expect(controller.visibleRange == page && controller.canGoBack, "caret on restored page " + label)
                draw()
                expect(controller.visibleRange == page, "stable after restore " + label)
            }
        }
    }
    for patch in [false, true] {
        for mode in ["visible", "collapsed", "covered"] {
            caret(mode, patch: patch, inserting: true)
        }
    }
    for patch in [false, true] {
        for mode in ["visible", "collapsed", "covered", "turn"] {
            caret(mode, patch: patch, inserting: false)
        }
    }

    // Page requests and font changes can arrive in the same guest update.
    // Start each case with its own controller and history.
    func turn(_ action: String, from initial: Font, to updated: Font,
              after advances: Int, back: Bool = false, edit: ((inout String) -> Void)? = nil,
              collapse: Bool = false, expectRange: Range<Int>, canGoBack: Bool, canGoForward: Bool) {
        for patch in [false, true] {
            let guest = Runtime()
            Runtime.run(in: guest) {
                Renderer.bind(mock)
                let host = StubHost()
                let controller = TextContainerController()
                var font = initial
                var text = "one\ntwo\nthree\nfour\nfive"
                guest.installRootView {
                    TextEditor(text: .constant(text))
                        .textContainer(lineHeight: 24, controller: controller)
                        .font(font)
                }
                guest.start(host: host, width: 120, height: 48)
                let encoder = FlatTreeEncoder()
                let decoder = FlatTreeDecoder { id, value in encoder.handlers[id]?(value) }
                var tree: RenderNode?
                @MainActor func draw() {
                    guest.setNeedsRender()
                    guest.renderFrame()
                    let root = mock.lastTree!
                    tree = patch ? decoder.applyPatch(bytes: encoder.encodePatch(root: root), to: tree)
                                 : decoder.decode(bytes: encoder.encode(root: root))
                    guest.drawTree(root: tree!)
                }
                draw()
                for _ in 0..<advances {
                    controller.goForward()
                    draw()
                }
                expect(back ? controller.canGoBack : controller.canGoForward, "can request " + action)
                if back { controller.goBack() } else { controller.goForward() }
                font = updated
                edit?(&text)
                let label = action + (patch ? " (patch)" : " (full tree)")
                if collapse {
                    guest.resize(width: 0, height: 48)
                    draw()
                    let start = expectRange.lowerBound
                    expect(controller.visibleRange == start..<start && controller.canGoBack && !controller.canGoForward,
                           "Empty range at the requested offset during " + label)
                    guest.resize(width: 120, height: 48)
                }
                draw()
                expect(controller.visibleRange == expectRange && controller.canGoBack == canGoBack &&
                       controller.canGoForward == canGoForward, label)
                if collapse || (back && edit != nil) {
                    // These cases should leave exactly one Back step available.
                    controller.goBack()
                    draw()
                    expect(controller.visibleRange == 0..<8 && !controller.canGoBack && controller.canGoForward,
                           "Back returns to page one after " + label)
                }
            }
        }
    }
    let fixed = Font.system(size: 12)
    turn("Next with a semantic style", from: fixed, to: .caption, after: 0,
         expectRange: 8..<19, canGoBack: true, canGoForward: true)
    turn("Back with a fixed size", from: .caption, to: fixed, after: 1, back: true,
         expectRange: 0..<8, canGoBack: false, canGoForward: true)
    turn("editing the prefix cancels Next", from: fixed, to: .caption, after: 1, edit: { $0 = "zero\n" + $0 },
         expectRange: 0..<9, canGoBack: false, canGoForward: true)
    // A suffix edit cancels the request but preserves all prior page starts.
    turn("cancelled Next does not invent history", from: fixed, to: fixed, after: 0, edit: { $0 += "!" },
         expectRange: 0..<8, canGoBack: false, canGoForward: true)
    turn("cancelled Back preserves history", from: fixed, to: fixed, after: 1, back: true, edit: { $0 += "!" },
         expectRange: 8..<19, canGoBack: true, canGoForward: true)
    // Both turns land on page two while the editor has no width.
    turn("Next across a zero-width frame", from: fixed, to: fixed, after: 0, collapse: true,
         expectRange: 8..<19, canGoBack: true, canGoForward: true)
    turn("Back across a zero-width frame", from: fixed, to: fixed, after: 2, back: true, collapse: true,
         expectRange: 8..<19, canGoBack: true, canGoForward: true)
    // At 20 pt the page holds one line. After shrinking, the remaining
    // two lines fit together. Start at the next word, not the page number.
    turn("Next when five pages become three", from: .system(size: 20), to: fixed, after: 2,
         expectRange: 14..<23, canGoBack: true, canGoForward: false)

}

@MainActor
func checkReadingPages(_ mock: MockRenderer) {
    let host = StubHost()
    let runtime = Runtime.shared
    let saved = stubHostNow
    defer { stubHostNow = saved }
    var words: [String] = []
    host.onTextCenter = { value, _, _ in words.append(value) }
    var text = "one\ntwo\nthree\nfour\nfive"
    var size: CGFloat = 12
    var covered = false
    runtime.installRootView {
        TextEditor(text: .constant(text))
            .withTextContainer(columns: 1, spacing: 0, lineHeight: 24, excluding: covered
                ? [.rectangle(CGRect(x: 0, y: 0, width: 120, height: 24))] : [])
            .font(.system(size: size))
    }
    runtime.start(host: host, width: 120, height: 48)
    var tree = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    func coverFirstLine(_ value: Bool) {
        covered = value
        runtime.setNeedsRender()
        runtime.renderFrame()
        tree = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    }
    func page() -> String {
        words.removeAll()
        runtime.drawTree(root: tree)
        return words.joined(separator: " ")
    }
    func swipe(cancel: Bool = false) {
        runtime.pointerEvent(kind: 0, x: 40, y: 42)
        stubHostNow += 0.04
        runtime.pointerEvent(kind: 2, x: 40, y: 8)
        runtime.pointerEvent(kind: cancel ? 3 : 1, x: 40, y: 8)
    }
    _ = page()
    runtime.pointerEvent(kind: 0, x: 2, y: 6)
    stubHostNow += 0.02
    runtime.pointerEvent(kind: 2, x: 18, y: 42)
    runtime.pointerEvent(kind: 1, x: 18, y: 42)
    expect(host.drawsInput == nil, "a fast swipe past the first page does not select or focus")
    expect(page() == "one two", "a reader starts at the beginning")
    let document = text
    text = "single"
    coverFirstLine(false)
    expect(page() == "single", "a standalone editor with no overflow")
    swipe()
    expect(page() == "single" && host.drawsInput == nil,
           "swiping a single page does not select or open the keyboard")
    text = document
    coverFirstLine(false)
    _ = page()
    swipe(cancel: true)
    expect(page() == "one two", "a cancelled swipe keeps the page")
    swipe()
    expect(page() == "three four" && host.drawsInput == nil, "read the next page without editing")
    // Read three pages, then move the exclusion. With only one line per
    // page, recomputing from zero would return "four" instead of "three".
    swipe()
    expect(page() == "five", "a second swipe reaches page three")
    swipe()
    expect(page() == "five" && host.drawsInput == nil,
           "swiping beyond the last page leaves the editor unfocused")
    coverFirstLine(true)
    expect(page() == "five", "an exclusion cannot turn the page while reading")
    runtime.wheelEvent(x: 20, y: 30, deltaX: 0, deltaY: -55)
    expect(page() == "three", "back restores the exact previous page start after reflow")
    stubHostNow += 0.05
    runtime.wheelEvent(x: 20, y: 30, deltaX: 0, deltaY: -55)
    expect(page() == "three", "momentum does not turn another page")
    coverFirstLine(false)
    expect(page() == "three four", "removing the exclusion keeps the same start")
    stubHostNow += 0.4
    runtime.wheelEvent(x: 20, y: 30, deltaX: 0, deltaY: -55)
    expect(page() == "one two", "a reverse wheel step returns to the first page")
    runtime.pointerEvent(kind: 0, x: 4, y: 12)
    runtime.pointerEvent(kind: 1, x: 4, y: 12)
    runtime.textSelectionChanged(start: 0, end: text.utf16.count)
    expect(page() == "one two", "select all keeps the current page")
    runtime.textSelectionChanged(start: 0, end: 8)
    expect(page() == "one two", "selecting through the last character keeps the current page")
    runtime.textSelectionChanged(start: 8, end: 8)
    expect(page() == "three four", "a caret at the same boundary follows the next line")
    runtime.textSelectionChanged(start: 15, end: 15)
    expect(page() == "three four", "the caret is on the second line of page two")
    coverFirstLine(true)
    expect(page() == "three", "moving a shape cannot turn the page to follow an unmoved caret")
    runtime.textSelectionChanged(start: 16, end: 16)
    expect(page() == "four", "the next caret move follows the new insertion point")
    // The caret jumped after the exclusion changed the page size.
    // Reading backwards must now include line two on its own page.
    for word in ["three", "two"] {
        stubHostNow += 0.4
        runtime.wheelEvent(x: 20, y: 30, deltaX: 0, deltaY: -55)
        expect(page() == word, "rebuild page history before \(word) after a caret jump")
    }
    for word in ["three", "four"] {
        stubHostNow += 0.4
        runtime.wheelEvent(x: 20, y: 30, deltaX: 0, deltaY: 55)
        expect(page() == word, "return to \(word) after a caret jump")
    }
    coverFirstLine(false)
    expect(page() == "four five", "removing a shape keeps the first visible offset")
    // The previous page started at four. Rebreaking from the beginning
    // with two visible lines would start at three.
    size = 13
    coverFirstLine(false)
    expect(page() == "four five", "a style change keeps the first word on the page")
    text = "one\ntwo\nthree\nfouXr\nfive"
    runtime.textSelectionChanged(start: 18, end: 18)
    coverFirstLine(false)
    expect(page() == "fouXr five", "typing on this page preserves its start when an exclusion moves")
    text = "one\ntwo\nthree\nfour\nfive"
    size = 12
    coverFirstLine(false)
    runtime.textSelectionChanged(start: 20, end: 20)
    _ = page()
    // UIKit, AppKit and a browser normally report an ordered range.
    runtime.textSelectionChanged(start: 9, end: 20)
    expect(page() == "three four", "shift-left follows the moving lower endpoint")
    runtime.textSelectionChanged(start: 20, end: 9)
    expect(page() == "three four", "a backwards selection follows its lower endpoint")
    runtime.textSelectionChanged(start: 16, end: 16)
    _ = page()
    coverFirstLine(true)
    runtime.textSelectionChanged(start: 17, end: 17)
    expect(page() == "four", "a later caret chooses the visible page")
    runtime.textInputEnded()
    coverFirstLine(false)
    expect(page() == "four five", "without focus the last page stays in view")

    // A soft break after the first 32 characters. Deleting the suffix
    // leaves no word or newline on the second page to anchor a caret.
    text = String(repeating: "a", count: 40)
    coverFirstLine(false)
    _ = page()
    runtime.pointerEvent(kind: 0, x: 4, y: 12)
    runtime.pointerEvent(kind: 1, x: 4, y: 12)
    runtime.textSelectionChanged(start: 40, end: 40)
    expect(page() == String(repeating: "a", count: 8), "caret follows soft wrap onto second page")
    text = String(text.prefix(32))
    runtime.textSelectionChanged(start: 32, end: 32)
    coverFirstLine(false)
    expect(page().filter { $0 == "a" }.count == 32, "deleting the last soft-wrapped page leaves visible text")
    runtime.textInputEnded()
    host.drawsInput = nil

    // Keep this same controller, but install an editor with three pages
    // inside a taller scroll. Page boundaries hand off to the parent.
    let article = "one\ntwo\nthree\nfour\nfive\nsix"
    var firstY: Double?
    host.onTextCenter = { word, _, y in
        if firstY == nil { firstY = y }
        words.append(word)
    }
    runtime.installRootView {
        ScrollView {
            VStack(spacing: 0) {
                TextEditor(text: .constant(article))
                    .withTextContainer(columns: 1, spacing: 0, lineHeight: 24, excluding: [])
                    .font(.system(size: 12))
                    .frame(width: 120, height: 48)
                Color.clear.frame(height: 300)
            }
        }
    }
    runtime.start(host: host, width: 120, height: 96)
    tree = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: mock.lastTree!))
    _ = page()
    // Other scroll tests use the same runtime. Reset its parent offset
    // with a wheel step below the editor.
    runtime.wheelEvent(x: 20, y: 80, deltaX: 0, deltaY: -200)
    firstY = nil
    expect(page() == "one two", "first nested page")
    let initialY = firstY
    stubHostNow += 0.4
    runtime.wheelEvent(x: 20, y: 80, deltaX: 0, deltaY: 2)
    _ = page()
    stubHostNow += 0.04
    runtime.wheelEvent(x: 20, y: 18, deltaX: 0, deltaY: 26)
    expect(page() == "two", "a parent wheel gesture stays with the parent on entering the editor")
    stubHostNow += 0.4
    runtime.wheelEvent(x: 20, y: 80, deltaX: 0, deltaY: -200)
    _ = page()
    swipe()
    firstY = nil
    expect(page() == "three four" && firstY == initialY, "nested editor takes the swipe before its parent")
    stubHostNow += 0.4
    runtime.wheelEvent(x: 20, y: 30, deltaX: 0, deltaY: 12)
    runtime.wheelEvent(x: 20, y: 30, deltaX: 0, deltaY: 20)
    firstY = nil
    expect(page() == "five six" && firstY == initialY, "wheel pages before scrolling its parent")
    runtime.wheelEvent(x: 20, y: 30, deltaX: 0, deltaY: 25)
    firstY = nil
    expect(page() == "five six" && firstY == initialY, "inertia stays with the editor at the boundary")
    stubHostNow += 0.35
    runtime.wheelEvent(x: 20, y: 30, deltaX: 0, deltaY: 7)
    firstY = nil
    _ = page()
    expect((firstY ?? 100) < (initialY ?? 0), "next wheel at the end scrolls the parent")
    runtime.wheelEvent(x: 20, y: 80, deltaX: 0, deltaY: -200)
    _ = page()
    runtime.pointerEvent(kind: 0, x: 20, y: 36)
    stubHostNow += 0.04
    runtime.pointerEvent(kind: 2, x: 20, y: 21)
    runtime.pointerEvent(kind: 3, x: 20, y: 21)
    firstY = nil
    _ = page()
    expect((firstY ?? 100) < (initialY ?? 0), "swiping past the last page scrolls the parent")
    runtime.wheelEvent(x: 20, y: 80, deltaX: 0, deltaY: -200)
    _ = page()
    stubHostNow += 0.4  // a new gesture starts over the editor
    runtime.wheelEvent(x: 20, y: 30, deltaX: 0, deltaY: -60)
    expect(page() == "three four", "reverse wheel goes back one page")
    stubHostNow += 0.4
    runtime.wheelEvent(x: 20, y: 30, deltaX: 0, deltaY: -60)
    expect(page() == "one two", "two reverse gestures go back to the beginning")
    var selected = 0
    host.onSelection = { _, start, end in selected = end - start }
    host.drawsInput = nil
    runtime.pointerEvent(kind: 4, x: 2, y: 4)
    stubHostNow += 0.02
    runtime.pointerEvent(kind: 2, x: 18, y: 35)
    runtime.pointerEvent(kind: 1, x: 18, y: 35)
    expect(page() == "one two" && host.drawsInput == true && selected > 0,
           "a quick downward mouse drag selects text in a nested editor")
    runtime.textInputEnded()
    host.onTextCenter = nil
}

@MainActor
func checkContainerInput(_ mock: MockRenderer) {
    let host = StubHost()
    let runtime = Runtime.shared
    let saved = stubHostNow
    defer { stubHostNow = saved }
    var text = "one two three four five six seven"
    var positions: [Double] = []
    host.onTextCenter = { word, _, y in if word == "one" { positions.append(y) } }
    runtime.installRootView {
        ScrollView {
            VStack(spacing: 0) {
                TextEditor(text: Binding(get: { text }, set: { text = $0 }))
                    .withTextContainer(columns: 1, spacing: 0, lineHeight: nil, excluding: [])
                    .font(.system(size: 12))
                    .frame(width: 160, height: 100)
                Color.clear.frame(height: 400)
            }
        }
    }
    runtime.start(host: host, width: 160, height: 120)
    let source = FlatTreeEncoder()
    let reader = FlatTreeDecoder { id, value in source.handlers[id]?(value) }
    let tree = reader.applyPatch(bytes: source.encodePatch(root: mock.lastTree!), to: nil)
    runtime.drawTree(root: tree)
    runtime.pointerEvent(kind: 0, x: 20, y: 54)
    stubHostNow += 0.04
    runtime.pointerEvent(kind: 2, x: 20, y: 48)
    runtime.pointerEvent(kind: 2, x: 20, y: 44)
    runtime.pointerEvent(kind: 3, x: 20, y: 44)
    runtime.drawTree(root: tree)
    expect(host.drawsInput == nil && positions.count >= 2 && positions.last! < positions.first!,
           "a quick vertical editor drag scrolls the page without starting input: \(positions)")
    runtime.pointerEvent(kind: 0, x: 18, y: 22)
    runtime.pointerEvent(kind: 1, x: 18, y: 22)
    expect(host.drawsInput == true, "begin input hides the native field even without a selection binding")
    runtime.textChanged("入力中")
    runtime.textSelectionChanged(start: 3, end: 3)
    expect(text == "入力中", "editing an unbound selection still updates the document")
    runtime.textInputEnded()
    host.onTextCenter = nil
}

@MainActor
func checkFlowEditor(_ mock: MockRenderer) {
    guard #available(macOS 15.0, *) else { return }
    let runtime = Runtime.shared
    let host = StubHost()
    var applied: [String] = []
    host.onSelection = { _, start, end in applied.append("\(start),\(end)") }
    runtime.fieldSelections = [:]
    composerSelection = nil
    composerText = "ab cd ef gh"
    var left = 20.0
    runtime.installRootView {
        TextEditor(text: Binding(get: { composerText }, set: { composerText = $0 }),
                   selection: Binding(get: { composerSelection as? TextSelection }, set: { composerSelection = $0 }))
            .withTextContainer(columns: 1, spacing: 0, lineHeight: 20,
                               excluding: [.rectangle(CGRect(x: 0, y: 0, width: CGFloat.nan, height: 20)),
                                           .ellipse(CGRect(x: left, y: 0, width: 40, height: 20)),
                                           .rectangle(CGRect(x: 0, y: 40, width: 20, height: 20))])
            .font(.system(size: 10))
    }
    runtime.start(host: host, width: 120, height: 80)
    let bytes = FlatTreeEncoder().encode(root: mock.lastTree!)
    func containerValue(_ data: [UInt8]) -> String? {
        var buffer = ByteBuffer(bytes: data)
        let root: IsoFlat_Node = getRoot(byteBuffer: &buffer)
        return flatNodes(root) { $0.kind == .textfield }.first.flatMap { param($0, "container") }
    }
    func roundTrip(_ data: [UInt8]) -> String? {
        let decoded = FlatTreeDecoder { _, _ in }.decode(bytes: data)
        return containerValue(FlatTreeEncoder().encode(root: decoded))
    }
    if let encoded = containerValue(bytes), encoded.contains(",e,"), encoded.contains(",r,"),
       let range = Data(bytes).range(of: Data(encoded.utf8)) {
        expect(roundTrip(bytes) == encoded, "both exclusions survive a wire round trip")
        for (part, replacement) in [(",e,", "x"), (",r,", "q"), ("20.0", "n")] {
            guard let start = encoded.range(of: part)?.lowerBound else { continue }
            var bad = bytes
            let offset = encoded.distance(from: encoded.startIndex, to: start) + (part.first == "," ? 1 : 0)
            bad[range.lowerBound + offset] = replacement.utf8.first!
            expect(roundTrip(bad) == nil, "bad geometry or unknown shape drops just the container")
        }
    } else {
        expect(false, "both exclusion shapes must be encoded")
    }
    let source = FlatTreeEncoder()
    let reader = FlatTreeDecoder { id, value in source.handlers[id]?(value) }
    var tree = reader.applyPatch(bytes: source.encodePatch(root: mock.lastTree!), to: nil)
    // The word measures 12 pt and gets a 1 pt raster margin.
    var wordX: Double?
    host.onTextCenter = { value, x, _ in if value == "cd" { wordX = x } }
    runtime.drawTree(root: tree)
    expect(wordX == 66.5, "the second word starts after the widest chord of the exclusion")
    runtime.pointerEvent(kind: 0, x: 60, y: 10)
    runtime.pointerEvent(kind: 2, x: 72, y: 10)
    runtime.pointerEvent(kind: 1, x: 72, y: 10)
    expect(selectionOffsets() == "3,5" && applied.last == "3,5", "dragging over cd selects the underlying range")
    expect(runtime.showDocumentMenu, "release offers actions on the selected word")
    left = 70
    runtime.setNeedsRender()
    runtime.renderFrame()
    tree = reader.applyPatch(bytes: source.encodePatch(root: mock.lastTree!), to: tree)
    runtime.drawTree(root: tree)
    expect(wordX == 24.5 && selectionOffsets() == "3,5", "moving an exclusion moves the same selected word")
    runtime.pointerEvent(kind: 0, x: 30, y: 20)
    runtime.pointerEvent(kind: 2, x: 48, y: 10)
    expect(selectionOffsets() == "3,8", "dragging the trailing handle extends the selection")
    expect(!runtime.showDocumentMenu, "handles move without opening the menu")
    runtime.pointerEvent(kind: 3, x: 48, y: 10)
    expect(selectionOffsets() == "3,5", "a cancelled handle drag restores both endpoints")
    expect(!runtime.showDocumentMenu, "cancellation does not offer an edit")
    let time = stubHostNow
    runtime.pointerEvent(kind: 0, x: 55, y: 10)
    stubHostNow += 0.5
    runtime.pointerEvent(kind: 1, x: 55, y: 10)
    expect(selectionOffsets() == "9,11", "a long press selects the word at the insertion point")
    expect(runtime.showDocumentMenu, "a long press offers the edit menu")
    stubHostNow = time
    runtime.textChanged("ab 🌐 ef gh")
    runtime.textSelectionChanged(start: 5, end: 5)
    expect(composerText == "ab 🌐 ef gh" && selectionOffsets() == "5,5", "replacement and caret after emoji")
    runtime.textInputEnded()
    host.onTextCenter = nil
}

/// Keep the component host's native switches semantic. Only a drawing
/// pass chooses a track, and rebinding must invalidate the old geometry.
@MainActor
func checkComponentStyles() {
    final class Drawing: TreeRenderer {
        let componentStyle: ComponentStyle
        let semanticNavigation = false
        init(_ style: ComponentStyle) { componentStyle = style }
        @MainActor func render(tree: RenderNode) { Runtime.shared.drawTree(root: tree) }
    }
    let host = StubHost()
    let original = Renderer.current
    let root = Runtime()
    var shapes: [(Double, Double)] = []
    host.onRect = { rect, _ in shapes.append((Double(rect.width), Double(rect.height))) }
    Runtime.run(in: root) {
        Renderer.bind(Drawing(.swiftUI))
        root.installRootView {
            VStack {
                Toggle("Power", isOn: .constant(true))
                Toggle("Radio", isOn: .constant(false)).disabled(true)
            }
        }
        root.start(host: host, width: 390, height: 844)
        func count(_ width: Double, _ height: Double) -> Int {
            shapes.filter { $0.0 == width && $0.1 == height }.count
        }
        expect(count(63, 28) >= 2, "SwiftUI tracks use their own dimensions")
        shapes.removeAll()
        Renderer.bind(Drawing(.jetpackCompose))
        root.setNeedsRender()
        root.renderFrame()
        expect(count(52, 32) >= 2 && count(63, 28) == 0, "rebinding replaces the cached switches")
        expect(count(16, 16) > 0 && count(24, 24) > 0, "Compose checked and unchecked thumb sizes")
        shapes.removeAll()
        Renderer.bind(Drawing(.swiftUI))
        root.setNeedsRender()
        root.renderFrame()
        expect(count(63, 28) >= 2 && count(52, 32) == 0, "switching back restores SwiftUI geometry")
    }
    expect(Renderer.current === original, "renderer style stays local to the drawing root")
}

@MainActor
func checkDisabledSegmentHitTesting() {
    final class Drawing: TreeRenderer {
        let componentStyle: ComponentStyle
        let semanticNavigation = false
        init(_ style: ComponentStyle) { componentStyle = style }
        @MainActor func render(tree: RenderNode) { Runtime.shared.drawTree(root: tree) }
    }
    for style in ComponentStyle.allCases {
        for allowsHits in [true, false] {
            let root = Runtime()
            let host = StubHost()
            var target: CGPoint?
            var taps = 0
            var edits = 0
            host.onTextCenter = { text, x, y in
                if text == "Second" { target = CGPoint(x: x, y: y) }
            }
            Runtime.run(in: root) {
                Renderer.bind(Drawing(style))
                root.installRootView {
                    ZStack {
                        Button { taps += 1 } label: { Text("Behind").frame(width: 320, height: 64) }
                        Picker("Locked", selection: Binding(get: { 0 }, set: { _ in edits += 1 })) {
                            Text("First").tag(0)
                            Text("Second").tag(1)
                        }
                        .pickerStyle(.segmented)
                        .disabled(true)
                        .allowsHitTesting(allowsHits)
                    }
                }
                root.start(host: host, width: 320, height: 180)
                guard let target else { return expect(false, "missing \(style) segment") }
                root.pointerEvent(kind: 0, x: target.x, y: target.y)
                root.pointerEvent(kind: 1, x: target.x, y: target.y)
                expect(edits == 0, "\(style) disabled segment never edits the binding")
                expect(taps == (allowsHits ? 0 : 1),
                       "\(style) disabled segment blocks the button behind it unless hit testing is off")
            }
        }
    }
}

/// Exercise the same custom ToggleStyle as the controls catalogue. Its checked
/// symbol falls back to a text checkmark in the Compose renderer.
private struct ComposeCheckboxFixture: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .foregroundStyle(configuration.isOn ? Color.accentColor : Color.secondary)
                configuration.label
            }
        }
        .buttonStyle(.plain)
    }
}

@MainActor
func checkComposeControls() {
    final class Drawing: TreeRenderer {
        let componentStyle: ComponentStyle = .jetpackCompose
        let semanticNavigation = false
        @MainActor func render(tree: RenderNode) { Runtime.shared.drawTree(root: tree) }
    }
    final class Host: HostBridge, ControlRasterDrawing {
        var layers: [CapsuleLayer] = []
        var hostKinds: [String] = []
        var hostID: String?
        var syncedViews = ""
        func drawHostView(
            id: String, kind: String, value: String, params: [String: String], in rect: CGRect
        ) -> Bool {
            hostKinds.append(kind)
            hostID = id
            return false
        }
        var opaqueLabels: [String: HostColor] = [:]
        var symbols: [String: CGRect] = [:]
        var squareTints: [Double] = []
        var squareOpacities: [Double] = []
        var strokeTints: [Double] = []
        var ink: [String: HostColor] = [:]
        var frames: [String: CGRect] = [:]
        var fallbackRadii: [Double] = []
        var squareStroke: Double?
        var acceptRaster = true
        func beginFrame(width: Double, height: Double) {
            layers.removeAll()
            hostKinds.removeAll()
            hostID = nil
            syncedViews = ""
            opaqueLabels.removeAll()
            symbols.removeAll()
            squareTints.removeAll()
            squareOpacities.removeAll()
            strokeTints.removeAll()
            ink.removeAll()
            frames.removeAll()
            fallbackRadii.removeAll()
            squareStroke = nil
        }
        func drawCapsules(in rect: CGRect, layers: [CapsuleLayer], opacity: Double) -> Bool {
            self.layers.append(contentsOf: layers)
            return acceptRaster
        }
        func drawControlText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, design: String?,
                             color: HostColor, background: HostColor?) -> Bool {
            opaqueLabels[text] = background
            // Decline so the ordinary text fallback also runs.
            return false
        }
        func drawSymbol(_ name: String, in rect: CGRect, fontSize: Double, color: HostColor, opacity: Double) -> Bool {
            symbols[name] = rect
            if name == "square" {
                squareTints.append(color.opacity)
                squareOpacities.append(opacity)
            }
            return name == "square" && acceptRaster
        }
        func fillRect(_ rect: CGRect, cornerRadius: Double, color: HostColor) {
            if cornerRadius > 0 { fallbackRadii.append(cornerRadius) }
        }
        func strokeRect(_ rect: CGRect, cornerRadius: Double, lineWidth: Double, color: HostColor) {
            squareStroke = lineWidth
            strokeTints.append(color.opacity)
        }
        func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, color: HostColor) {
            ink[text] = color
            frames[text] = rect
        }
        func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize {
            CGSize(width: 40, height: 20)
        }
        func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus { .failed }
        func syncHostViews(_ viewsJSON: String) { syncedViews = viewsJSON }
        func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double) {}
        func endTextInput() {}
        func scheduleRender() {}
        func log(_ message: String) {}
    }
    let host = Host()
    let root = Runtime()
    var taps = 0
    var checked = false
    Runtime.run(in: root) {
        root.displayScale = 2.75
        Renderer.bind(Drawing())
        root.installRootView {
            VStack(alignment: .leading, spacing: 12) {
                Button("Move") { taps += 1 }.buttonStyle(.bordered)
                Button("Save") {}.buttonStyle(.borderedProminent).tint(.green)
                Button("Locked") { taps += 10 }.buttonStyle(.bordered).disabled(true)
                Button("Shape") {}.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 5))
                Toggle("Sounds", isOn: Binding(get: { checked }, set: { checked = $0 }))
                    .toggleStyle(ComposeCheckboxFixture())
                Toggle("Alerts", isOn: .constant(false))
                    .toggleStyle(ComposeCheckboxFixture()).disabled(true)
            }
        }
        root.start(host: host, width: 390, height: 844)
        guard host.layers.count == 3 else { return expect(false, "three regular rounded fills") }
        let first = host.layers[0]
        expect(near(first.width * 2.75, 110 + 78) && near(first.height * 2.75, 55 + 38),
               "Compose rounds both horizontal and both vertical insets independently")
        expect(first.cornerRadius == 8 && near(first.fill.opacity, 0.15), "regular tinted fill")
        expect(host.layers[1].fill.name == "green" && host.layers[1].fill.opacity == 1,
               "prominent fill preserves explicit tint")
        expect(host.ink["Save"]?.red == 1 && host.ink["Save"]?.blue == 1, "white prominent label")
        expect(host.layers[2].fill == first.fill && near(host.ink["Locked"]?.opacity, 0.6 * 0.45),
               "only the disabled secondary label dims")
        expect(host.fallbackRadii == [5], "explicit shape retains its own corner radius")
        expect(near(host.symbols["square"].map { Double($0.width) * 2.75 }, 54),
               "the unchecked vector takes a 1.15 em square in device pixels")
        expect(host.squareTints == [0.6, 0.6] && host.squareOpacities == [1, 0.45],
               "the disabled checkbox dims its tinted image in a separate layer")
        expect(host.opaqueLabels.isEmpty, "other button and checkbox labels retain ordinary text drawing")

        host.acceptRaster = false
        root.setSystemColorScheme(dark: true)
        root.renderFrame()
        expect(host.fallbackRadii == [8, 8, 8, 5], "declined rounded rasters keep the original fills")
        expect(near(host.squareStroke, 54 / 2.75 * 2 / 24), "square stroke scales with the symbol")
        expect(host.strokeTints.count == 2 && near(host.strokeTints.first, 0.6) && near(host.strokeTints.last, 0.27),
               "the fallback folds the disabled opacity into the stroke once")
        expect(near(host.ink["Locked"]?.red, 0.92) && near(host.ink["Locked"]?.opacity, 0.27),
               "disabled secondary label adapts to dark appearance")
        @MainActor func tap(_ label: String) {
            guard let frame = host.frames[label] else { return expect(false, "missing label " + label) }
            root.pointerEvent(kind: 0, x: frame.midX, y: frame.midY)
            root.pointerEvent(kind: 1, x: frame.midX, y: frame.midY)
            root.renderFrame()
        }
        tap("Locked")
        expect(taps == 0, "disabled button ignores a tap")
        tap("Move")
        expect(taps == 1, "regular button triggers once")
        tap("Sounds")
        expect(checked && host.ink["\u{2713}"] != nil, "custom style changes to the checked glyph")
        tap("Sounds")
        expect(!checked && host.squareTints.count == 2, "custom style restores the unchecked vector")

        var choice = 1
        var lockedChoice = 0
        host.acceptRaster = true
        root.installRootView {
            VStack(spacing: 16) {
                Picker("Choice", selection: Binding(get: { choice }, set: { choice = $0 })) {
                    Text("First").tag(0)
                    Text("Second").tag(1)
                    Text("Third").tag(2)
                }.pickerStyle(.segmented)
                Picker("Fixed", selection: Binding(get: { lockedChoice }, set: { lockedChoice = $0 })) {
                    Text("One").tag(0)
                    Text("Two").tag(1)
                }.pickerStyle(.segmented).disabled(true)
            }
        }
        root.renderFrame()
        let segments = host.layers.filter { $0.outline != nil }
        expect(segments.count == 5 && segments.filter { $0.cornerRadius == 0 }.count == 3
               && segments.filter { $0.endRadius == 0 }.count == 3,
               "the outer corners of a segmented row are rounded")
        expect(host.symbols["material.check"] != nil, "selection has a check icon")
        expect(host.opaqueLabels["First"]?.opacity == 1 && host.opaqueLabels["Second"]?.opacity == 1
               && host.opaqueLabels["First"] != host.opaqueLabels["Second"] && host.ink["Second"] != nil,
               "a contained label receives its segment fill and falls back if the host declines")
        tap("First")
        expect(choice == 0, "first segment selects its tag")
        tap("Third")
        expect(choice == 2, "last segment selects its tag")
        tap("Two")
        expect(lockedChoice == 0, "disabled Material segments ignore taps")
        host.acceptRaster = false
        root.setNeedsRender()
        root.renderFrame()
        expect(host.opaqueLabels.isEmpty && host.ink["Third"] != nil,
               "a fallback background keeps all text on the standard path")
        host.acceptRaster = true
        root.installRootView {
            Picker("Narrow", selection: .constant(0)) {
                Text("First").tag(0)
                Text("Second").tag(1)
            }.pickerStyle(.segmented).frame(width: 96)
        }
        root.renderFrame()
        expect(host.opaqueLabels.isEmpty, "a label touching the rounded edge stays on the standard path")

        // A semantic host view can be the whole feature. Keep the root bare
        // in one pass so a parent cannot expand the control on its behalf.
        @MainActor func draw<V: View>(standalone: Bool, _ make: @escaping () -> V) {
            if standalone {
                root.installRootView { make() }
            } else {
                root.installRootView { VStack { make() } }
            }
            root.renderFrame()
        }
        for standalone in [false, true] {
            let path = standalone ? "standalone" : "nested"
            var choice = 37
            var writes = 0
            draw(standalone: standalone) {
                Picker("Choice", selection: Binding(get: { choice }, set: { choice = $0; writes += 1 })) {
                    Text("Sun").tag(11)
                    Text("Moon").tag(37)
                }.pickerStyle(.segmented)
            }
            let count = host.layers.filter { $0.outline != nil }.count
            let moonCheck = host.symbols["material.check"]
            expect(count == 2 && host.frames["Sun"] != nil && host.frames["Moon"] != nil && moonCheck != nil,
                   path + " draws both Picker segments and a selection")
            expect(host.hostKinds.isEmpty && host.syncedViews == "[]", path + " draws Picker without a native widget")
            if host.frames["Sun"] != nil {
                tap("Sun")
                expect(choice == 11 && writes == 1, path + " Picker writes the first tag once")
                if let before = moonCheck, let after = host.symbols["material.check"] {
                    expect(after.midX < before.midX, path + " Picker moves the check to the first segment")
                } else {
                    expect(false, path + " Picker keeps its check after selection")
                }
            }

            draw(standalone: standalone) {
                Picker("Fixed", selection: Binding(get: { choice }, set: { _ in writes += 1 })) {
                    Text("Sun").tag(11)
                    Text("Moon").tag(37)
                }.pickerStyle(.segmented).disabled(true)
            }
            let before = writes
            tap("Moon")
            expect(before == writes && host.hostKinds.isEmpty, path + " disabled Picker ignores input")

            var edits: [String] = []
            draw(standalone: standalone) {
                HostViewPrimitive(kind: "custom-dial", parameters: [:], value: "low") { edits.append($0) }
            }
            expect(host.hostKinds == ["custom-dial"] && host.syncedViews.contains("\"kind\":\"custom-dial\"")
                   && host.syncedViews.contains("\"value\":\"low\""),
                   path + " leaves an unknown widget to the native host")
            if let id = host.hostID { root.hostViewEvent(id: id, value: "high") }
            expect(edits == ["high"], path + " routes the native widget's edit once")
        }

        root.installRootView {
            VStack(spacing: 16) {
                Picker("Short", selection: .constant(0)) {
                    Text("A").tag(0)
                    Text("B").tag(1)
                }.pickerStyle(.segmented)
                Section {
                    Picker("Row", selection: .constant(0)) {
                        Text("A").tag(0)
                        Text("B").tag(1)
                    }.pickerStyle(.segmented)
                }
            }
        }
        root.renderFrame()
        let cells = host.layers.filter { $0.outline != nil }
        expect(cells.count == 4 && cells[0].width < cells[2].width
               && abs(2 * cells[2].width - 3 / 2.75 - (390 - 32)) < 0.5,
               "a segmented picker expands to the section row and otherwise hugs its labels")
    }
}

@MainActor
func checkSwiftSegments() {
    final class Drawing: TreeRenderer {
        let componentStyle: ComponentStyle = .swiftUI
        let semanticNavigation = false
        @MainActor func render(tree: RenderNode) { Runtime.shared.drawTree(root: tree) }
    }
    guard #available(iOS 26, *) else { return }
    // A host without capsule rasterization exercises the drawing fallback.
    let root = Runtime()
    let host = StubHost()
    var fills = [CGRect]()
    var labels = [String: (Int, HostColor)]()
    var centers = [String: CGPoint]()
    host.onRect = { rect, _ in
        if rect.height == 32 || rect.height == 28 { fills.append(rect) }
    }
    host.onInk = { labels[$0] = ($1, $2) }
    host.onTextCenter = { centers[$0] = CGPoint(x: $1, y: $2) }
    var choice = 1
    var locked = 0
    Runtime.run(in: root) {
        root.displayScale = 3
        Renderer.bind(Drawing())
        root.installRootView {
            VStack(spacing: 16) {
                Picker("Open", selection: Binding(get: { choice }, set: { choice = $0 })) {
                    Text("A").tag(0)
                    Text("Beta").tag(1)
                    Text("C").tag(2)
                }.pickerStyle(.segmented)
                Picker("Locked", selection: Binding(get: { locked }, set: { locked = $0 })) {
                    Text("D").tag(0)
                    Text("E").tag(1)
                }.pickerStyle(.segmented).disabled(true)
            }
        }
        root.start(host: host, width: 370, height: 620)
        guard fills.count == 4 else { return expect(false, "each fallback picker draws a track and highlight") }
        expect(near(fills[2].minY - fills[0].minY, 47) && fills[0].height == 32,
               "the painted height extends one point below the layout")
        expect(fills[1] == CGRect(x: fills[0].minX + 125, y: fills[0].minY + 2, width: 119, height: 28),
               "the highlight fits the middle cell with a two-point inset")
        expect(labels["A"]?.0 == 400 && labels["Beta"]?.0 == 500 && labels["D"]?.1.opacity == 0.5,
               "selection changes weight and disabled text fades once")
        // A 31.2 pt title leaves 45.9 pt on either side, or 137.7 pixels.
        let betaOrigin = (centers["Beta"]?.x ?? 0) - 15.6 - fills[0].minX - 123
        expect(near(betaOrigin * 3, 138), "segment titles snap once after centering in points")
        @MainActor func choose(_ name: String) {
            guard let p = centers[name] else { return expect(false, "missing segment " + name) }
            fills.removeAll()
            root.pointerEvent(kind: 0, x: p.x, y: p.y)
            root.pointerEvent(kind: 1, x: p.x, y: p.y)
            root.renderFrame()
        }
        choose("C")
        expect(choice == 2 && fills.count == 4 && fills[1].width == 120,
               "the final option gets the remaining point")
        choose("E")
        expect(locked == 0, "disabled segmented rows ignore input")
        fills.removeAll()
        centers.removeAll()
        root.installRootView {
            ScrollView(.horizontal) {
                Picker("Scrolling", selection: Binding(get: { choice }, set: { choice = $0 })) {
                    Text("First").tag(0)
                    Text("Long label").tag(1)
                    Text("Last").tag(2)
                }.pickerStyle(.segmented)
            }
        }
        root.renderFrame()
        guard let track = fills.first, let title = centers["Long label"] else {
            return expect(false, "unbounded proposals still produce a visible segmented picker")
        }
        expect(track.width >= 3 * 13 * 0.6 * 10 && abs(track.midX - title.x) <= 1,
               "unbounded segments reserve equal space for the widest label")
        choose("First")
        expect(choice == 0 && fills.first?.width == track.width, "selection preserves the intrinsic width")
    }
}

@MainActor
func checkSwiftButtons() {
    final class Drawing: TreeRenderer {
        let componentStyle: ComponentStyle = .swiftUI
        let semanticNavigation = false
        @MainActor func render(tree: RenderNode) { Runtime.shared.drawTree(root: tree) }
    }
    guard #available(iOS 26, *) else { return }
    let root = Runtime()
    let host = StubHost()
    var labels = [String: HostColor]()
    var fills = [(Double, HostColor)]()
    host.onInk = { text, _, color in labels[text] = color }
    host.onRect = { rect, color in
        if rect.width < 180 { fills.append((Double(rect.width), color)) }
    }
    Runtime.run(in: root) {
        Renderer.bind(Drawing())
        root.installRootView {
            VStack(alignment: .leading, spacing: 20) {
                Button("Open") {}.buttonStyle(.bordered)
                Button("Save") {}.buttonStyle(.borderedProminent)
                Button("Edit") {}.buttonStyle(.borderedProminent).tint(.green)
                Button("Stop", role: .destructive) {}
                Button("Wait") {}.buttonStyle(.bordered).disabled(true)
                Button("Busy") {}.buttonStyle(.borderedProminent).disabled(true)
                Button {} label: { Text("Nested").padding(2) }
                    .buttonStyle(.borderedProminent).tint(.green).disabled(true)
            }
        }
        root.start(host: host, width: 390, height: 844)
        for dark in [false, true] {
            fills.removeAll()
            labels.removeAll()
            root.setSystemColorScheme(dark: dark)
            root.setNeedsRender()
            root.renderFrame()
            guard fills.count == 6 else { return expect(false, "only bordered buttons receive a fill") }
            expect(near(fills[0].0, 4 * 17 * 0.6 + 24), "regular insets add 24 points")
            expect(near(fills[0].1.opacity, dark ? 0.32 : 0.16), "bordered surface follows appearance")
            expect(near(labels["Open"]?.green, (dark ? 145.0 : 136.0) / 255.0),
                   "bordered label uses the SwiftUI accent")
            expect(fills[1].1 == labels["Open"], "prominent surface matches the accent")
            expect(labels["Save"]?.red == 1 && labels["Save"]?.green == 1, "white prominent label")
            expect(fills[2].1.name == "green" && labels["Stop"]?.name == "red",
                   "app tint and destructive role survive")
            expect(labels["Wait"]?.name == "secondary", "disabled button uses secondary ink")
            expect(fills[4].1 == fills[3].1 && near(labels["Busy"]?.opacity, 0.225),
                   "disabled prominent text receives the neutral fill and tertiary ink together")
            expect(fills[5].1 == fills[2].1 && labels["Nested"]?.red == 1,
                   "the nested white title keeps its original prominent tint")
        }

        // A linked Storybook feature builds the tree for a component
        // renderer. Only the host knows it will draw this tree with Metal.
        let guest = MockRenderer()
        Renderer.bind(guest)
        root.setSystemColorScheme(dark: false)
        root.installRootView {
            VStack {
                Button("Open") {}.buttonStyle(.bordered)
                Button("Save") {}.buttonStyle(.borderedProminent)
                Button("Wait") {}.buttonStyle(.bordered).disabled(true)
                Button("Tint") {}.buttonStyle(.borderedProminent).tint(.red)
                Button("Busy") {}.buttonStyle(.borderedProminent).disabled(true)
                Button {} label: { Text("Nested").padding(2) }
                    .buttonStyle(.borderedProminent).tint(.red).disabled(true)
                Button("Enabled") {}.buttonStyle(.plain)
                Button("Plain") {}.buttonStyle(.plain).disabled(true)
                Button("Faded") {}.buttonStyle(.plain).disabled(true).opacity(0.5)
            }
        }
        root.setNeedsRender()
        root.renderFrame()
        guard let source = guest.lastTree else { return expect(false, "missing guest button tree") }
        let bytes = FlatTreeEncoder().encode(root: source)
        let tree = FlatTreeDecoder { _, _ in }.decode(bytes: bytes)
        Renderer.bind(Drawing())
        fills.removeAll()
        labels.removeAll()
        root.drawTree(root: tree)
        guard fills.count == 6 else { return expect(false, "six serialized button fills") }
        expect(near(fills[0].0, 4 * 17 * 0.6 + 24) && near(fills[0].1.opacity, 0.16),
               "guest button uses the drawing host's regular insets and fill")
        expect(near(labels["Open"]?.green, 136.0 / 255.0) && fills[1].1 == labels["Open"],
               "guest button label and prominent fill use the host accent")
        expect(near(labels["Wait"]?.opacity, 0.225), "guest disabled label keeps tertiary ink")
        expect(fills[3].1.red > 0.9 && fills[3].1.green < 0.5, "guest explicit tint survives")
        expect(fills[4].1 == fills[2].1 && near(labels["Busy"]?.opacity, 0.225),
               "guest disabled prominent text receives the neutral fill and tertiary ink together")
        expect(fills[5].1 == fills[3].1 && labels["Nested"]?.red == 1,
               "guest nested white title retains the original prominent tint")
        #if os(iOS)
        let dim = 0.5
        #else
        let dim = 0.45
        #endif
        let base = labels["Enabled"]?.opacity ?? -1
        expect(base > 0 && near(labels["Plain"]?.opacity, base * dim)
               && near(labels["Faded"]?.opacity, base * dim / 2),
               "plain button dims once and preserves the application's opacity, got \(labels)")

        Renderer.bind(guest)
        root.installRootView {
            VStack {
                RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(0.08)).frame(width: 120, height: 40)
                Text("Sample").background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.12)))
            }
        }
        root.setNeedsRender()
        root.renderFrame()
        guard let sample = guest.lastTree else { return expect(false, "missing background sample") }
        let decoded = FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: sample))
        Renderer.bind(Drawing())
        fills.removeAll()
        root.drawTree(root: decoded)
        expect(fills.count == 2 && near(fills.first?.1.opacity, 0.6 * 0.08)
               && near(fills.last?.1.opacity, 0.6 * 0.12),
               "standalone and background fills preserve the secondary color's opacity through the wire")
    }
}

@MainActor
func checkNamedTextOpacity() {
    for guestDark in [false, true] {
        let root = Runtime()
        let guest = MockRenderer()
        let host = StubHost()
        var ink = [String: HostColor]()
        host.onInk = { text, _, color in ink[text] = color }
        Runtime.run(in: root) {
            Renderer.bind(guest)
            root.setSystemColorScheme(dark: guestDark)
            root.installRootView {
                VStack {
                    Text("primary").foregroundStyle(Color.primary.opacity(0.125))
                    Text("secondary").foregroundStyle(Color.secondary.opacity(0.125))
                    Text("accentColor").foregroundStyle(Color.accentColor.opacity(0.125))
                    Text("literal").foregroundStyle(Color(white: 0, opacity: 0.125))
                }
            }
            root.start(host: host, width: 320, height: 480)
            guard let source = guest.lastTree else { return expect(false, "missing text tree") }
            let bytes = FlatTreeEncoder().encode(root: source)
            let decoded = FlatTreeDecoder { _, _ in }.decode(bytes: bytes)
            for hostDark in [false, true] {
                root.setSystemColorScheme(dark: hostDark)
                ink.removeAll()
                root.drawTree(root: source)
                let direct = ink
                ink.removeAll()
                root.drawTree(root: decoded)
                for text in ["primary", "secondary", "accentColor", "literal"] {
                    guard let expected = direct[text], let actual = ink[text] else {
                        return expect(false, "missing ink for " + text)
                    }
                    expect(actual.name == expected.name && actual.red == expected.red
                           && actual.green == expected.green && actual.blue == expected.blue,
                           text + " keeps its name and resolves in the host appearance")
                    // The wire carries Float32 alpha. The name rounds 0.125 to 0.13.
                    expect(Float(actual.opacity) == Float(expected.opacity),
                           text + " preserves fractional opacity through serialization")
                }
            }
        }
    }
}

/// A permissive raster host must never receive a vector in text-glyph bounds.
@MainActor
func checkSymbolSizing() {
    final class Drawing: TreeRenderer {
        let componentStyle: ComponentStyle
        init(_ style: ComponentStyle) { componentStyle = style }
        @MainActor func render(tree: RenderNode) { Runtime.shared.drawTree(root: tree) }
    }
    final class Host: HostBridge, ControlRasterDrawing, SymbolMeasuring {
        var images: [String: CGRect] = [:]
        var glyphs: [String: CGRect] = [:]
        func symbolSize(_ name: String, fontSize: Double) -> CGSize? {
            if name == "checkmark.square.fill" && fontSize == 13 { return nil }
            return CGSize(width: fontSize + 3, height: fontSize)
        }
        func drawSymbol(_ name: String, in rect: CGRect, fontSize: Double, color: HostColor, opacity: Double) -> Bool {
            images[name] = rect
            return true
        }
        func drawCapsules(in rect: CGRect, layers: [CapsuleLayer], opacity: Double) -> Bool { false }
        func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize {
            CGSize(width: fontSize / 2, height: fontSize + 5)
        }
        func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, color: HostColor) {
            glyphs[text] = rect
        }
        func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus { .failed }
        func syncHostViews(_ viewsJSON: String) {}
        func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double) {}
        func endTextInput() {}
        func scheduleRender() {}
        func log(_ message: String) {}
    }
    for style in [ComponentStyle.swiftUI, .jetpackCompose] {
        for size in [13.0, 24.0] {
            let root = Runtime(), host = Host()
            Runtime.run(in: root) {
                Renderer.bind(Drawing(style))
                root.installRootView {
                    HStack {
                        Image(systemName: "plus")
                        Image(systemName: "unlisted.symbol")
                        Image(systemName: "folder")
                        Image(systemName: "square")
                        Image(systemName: "checkmark.square.fill")
                    }.font(.system(size: size))
                }
                root.start(host: host, width: 390, height: 200)
                expect(host.images["plus"] == nil && host.images["unlisted.symbol"] == nil,
                       "text-sized symbols bypass the vector host")
                for glyph in ["+", "\u{FFFD}"] {
                    expect(host.glyphs[glyph]?.size == CGSize(width: size / 2, height: size + 5),
                           "the fallback glyph keeps its measured bounds")
                }
                expect(host.images["folder"] != nil, "catalogue images keep the vector path")
                let side = (size * 1.15).rounded()
                let square = style == .swiftUI ? CGSize(width: size + 3, height: size) : CGSize(width: side, height: side)
                expect(host.images["square"]?.size == square, "checkbox vectors keep the style's image metrics")
                let checked = style == .swiftUI && size == 24
                expect((host.images["checkmark.square.fill"] != nil) == checked &&
                       (host.glyphs["\u{2713}"] != nil) != checked, "checked images require native metrics")
            }
        }
    }
}

/// A renderer with baseline metrics can place the children of an HStack
/// itself. Hosts without those metrics still get the centered row.
@MainActor
private func checkRowBaselines(_ mock: MockRenderer) {
    let runtime = Runtime.shared
    func root(_ alignment: VerticalAlignment) -> RenderNode {
        runtime.installRootView {
            HStack(alignment: alignment, spacing: 4) {
                Text("Title").font(.title)
                Text("A\nB")
            }
        }
        runtime.start(host: StubHost(), width: 320, height: 180)
        return mock.lastTree!
    }

    let encoder = FlatTreeEncoder()
    encoder.incrementalEnabled = true
    encoder.verifyIncremental = true
    let decoder = FlatTreeDecoder { _, _ in }
    var retained: RenderNode?
    let alignments: [(VerticalAlignment, String?, IsoFlat_Align?)] = [
        (.center, nil, nil), (.firstTextBaseline, "first", nil), (.lastTextBaseline, "last", nil),
        (.bottom, nil, .end), (.firstTextBaseline, "first", nil), (.center, nil, nil), (.top, nil, .start)
    ]
    for (alignment, expected, old) in alignments {
        let row = root(alignment)
        let wire = HostFrame(row).root
        let horizontal = flatNodes(wire) { $0.kind == .stack && $0.axis == .horizontal }
        guard let h = horizontal.first, horizontal.count == 1 else {
            expect(false, "one horizontal row")
            continue
        }
        let hints = flatNodes(wire) { param($0, "alignBaseline") != nil }
        expect(hints.count == (expected == nil ? 0 : 1) && param(h, "alignBaseline") == expected,
               "HStack alignment \(alignment) on its own row")
        expect(h.alignV == old, "ordinary alignV is unchanged for \(alignment)")
        let next = decoder.applyPatch(bytes: encoder.encodePatch(root: row), to: retained)
        retained = next
        let fallback = flatNodes(HostFrame(next).root) { $0.kind == .stack && $0.axis == .horizontal }
        expect(fallback.count == 1 && fallback[0].alignV == old, "the drawing host keeps its fallback")
    }
    expect(encoder.incrementalMismatches == 0, "baseline patches match a new encoding")

    runtime.installRootView {
        VStack {
            ZStack(alignment: Alignment(horizontal: .center, vertical: .firstTextBaseline)) { Text("Z") }
            Text("Box").frame(width: 80, alignment: Alignment(horizontal: .center, vertical: .lastTextBaseline))
            Grid {
                GridRow(alignment: .firstTextBaseline) {
                    Text("One")
                    Text("Two")
                }
            }
        }
    }
    runtime.start(host: StubHost(), width: 320, height: 180)
    let other = HostFrame(mock.lastTree!).root
    expect(flatNodes(other) { param($0, "alignBaseline") != nil }.isEmpty,
           "frames, overlapping views and grid rows keep their existing layout")
}
