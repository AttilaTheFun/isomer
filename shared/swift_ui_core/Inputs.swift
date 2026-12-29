// Interactive input controls: TextField (text entry through the host's
// native input mechanism), Slider (drag), and Stepper (composite).

public struct TextField {
    let placeholder: String
    let text: Binding<String>
    let axis: Axis
    /// A `selection` binding, as UTF-16 offsets into the text (TextSelection.swift).
    var selection: FieldSelectionBinding?

    @_disfavoredOverload
    public init<S: StringProtocol>(_ placeholder: S, text: Binding<String>) {
        let placeholder = String(placeholder)
        self.placeholder = placeholder
        self.text = text
        axis = .horizontal
    }

    /// The growing-input form: `.vertical` renders a multi-line field that
    /// grows with its content, bounded by `.lineLimit(_:)` /
    /// `.lineLimit(1...6)` (mirrors `TextField(_:text:axis:)`).
    /// `prompt:` overrides the placeholder (the title is the accessibility
    /// label in SwiftUI; here the prompt's text becomes the placeholder).
    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, text: Binding<String>, prompt: Text?) {
        let title = String(title)
        self.init(prompt?.content ?? title, text: text)
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ placeholder: S, text: Binding<String>, axis: Axis) {
        let placeholder = String(placeholder)
        self.placeholder = placeholder
        self.text = text
        self.axis = axis
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension TextField: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let node = RenderNode(kind: .textField(placeholder: placeholder))
        node.identityPath = ctx.path
        node.font = ctx.env.font
        node.fontAuto = !ctx.env.fontSet
        node.opacity = fieldOpacity(ctx.env)
        // SwiftUI text fields expand to the width their container offers
        // (the classic composer `HStack { TextField; Button }` gives the
        // field all remaining space).
        node.expandsWidth = true
        node.textFieldStyle = ctx.env.textFieldStyle
        node.keyboardType = ctx.env.keyboardType
        node.autocapitalization = ctx.env.autocapitalization
        node.autocorrectionDisabled = ctx.env.autocorrectionDisabled
        if axis == .vertical {
            node.textAxis = .vertical
            node.lineRange = ctx.env.lineRange
                ?? ctx.env.lineLimit.map { 1 ... max(1, $0) }
        }
        // Its text shows disabled too (`.disabled(true)`): it can't be edited.
        let binding = text
        node.textGet = { binding.wrappedValue }
        node.buttonDisabled = !ctx.env.isEnabled
        if ctx.env.isEnabled {
            node.textSet = { binding.wrappedValue = $0 }
            node.textSubmit = ctx.env.onSubmit
            node.keyPress = ctx.env.keyPressHandlers.reversed()
            if let selection {
                selection.connect(text: text, to: node, at: ctx.path)
            }
        }
        return node
    }
}

/// A field's opacity: the app's own. A disabled one looks as its platform
/// draws it (an iPhone's isn't dimmed at all, a Mac's and Material's grey
/// their text), which the host does; one drawn in Material's style is dimmed
/// here.
private func fieldOpacity(_ env: EnvironmentValues) -> Double {
    if Renderer.current.componentStyle == .jetpackCompose || env.disabledDimming <= 0 { return env.opacity }
    return env.opacity / env.disabledDimming
}

/// `SecureField`: a one-line field whose text is masked (a password): the
/// host's own secure input where it has one, its characters drawn as dots
/// where the field is drawn.
public struct SecureField {
    let field: TextField

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, text: Binding<String>) {
        let title = String(title)
        field = TextField(title, text: text)
    }

    /// `prompt:` is the placeholder (the title is what assistive technology
    /// reads).
    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, text: Binding<String>, prompt: Text?) {
        let title = String(title)
        field = TextField(title, text: text, prompt: prompt)
    }

    public init<Label: View>(text: Binding<String>, prompt: Text? = nil, @ViewBuilder label: () -> Label) {
        field = TextField(prompt?.content ?? _extractText(label()), text: text)
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension SecureField: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let node = field.makeNode(&ctx)
        node.secureEntry = true
        return node
    }
}

extension SecureField: View {}

/// `TextEditor(text:)`: a scrolling multi-line text view that fills the
/// space its container offers (a code editor, a notes field). Typography
/// comes from the environment font (`.font(.system(size:design:))`), the
/// keyboard/autocorrection modifiers apply as on a TextField.
public struct TextEditor {
    var container: DocumentContainer?
    let text: Binding<String>
    var selection: FieldSelectionBinding?

    public init(text: Binding<String>) {
        self.text = text
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension TextEditor: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let node = RenderNode(kind: .textField(placeholder: ""))
        node.identityPath = ctx.path
        node.font = ctx.env.font
        node.fontAuto = !ctx.env.fontSet
        node.opacity = fieldOpacity(ctx.env)
        node.expandsWidth = true
        node.expandsHeight = true
        node.textFieldStyle = "plain"
        node.keyboardType = ctx.env.keyboardType
        node.autocapitalization = ctx.env.autocapitalization
        node.autocorrectionDisabled = ctx.env.autocorrectionDisabled
        node.textAxis = .vertical
        node.textEditor = true
        node.document = container
        node.color = ctx.env.foregroundColor.opacity(node.opacity)
        let binding = text
        node.textGet = { binding.wrappedValue }
        node.buttonDisabled = !ctx.env.isEnabled
        if ctx.env.isEnabled {
            node.textSet = { binding.wrappedValue = $0 }
            selection?.connect(text: text, to: node, at: ctx.path)
            node.keyPress = ctx.env.keyPressHandlers.reversed()
        }
        return node
    }
}

public struct Slider {
    let value: Binding<Double>
    let bounds: ClosedRange<Double>
    /// Between the values it can have, from the lower bound up; nil, any value.
    var step: Double?
    /// Told true as a drag, a click or a run of key presses begins, false as
    /// it ends.
    let onEditingChanged: (Bool) -> Void

    public init<V: BinaryFloatingPoint>(
        value: Binding<V>, in bounds: ClosedRange<V> = 0 ... 1, onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) where V.Stride: BinaryFloatingPoint {
        self.value = Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = V($0) })
        self.bounds = Double(bounds.lowerBound) ... Double(bounds.upperBound)
        self.onEditingChanged = onEditingChanged
    }

    /// With a label, which SwiftUI reads to VoiceOver and does not draw
    /// beside a slider on a phone: the same slider here.
    public init<V: BinaryFloatingPoint, L: View>(
        value: Binding<V>, in bounds: ClosedRange<V> = 0 ... 1,
        @ViewBuilder label: () -> L, onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) where V.Stride: BinaryFloatingPoint {
        self.init(value: value, in: bounds, onEditingChanged: onEditingChanged)
    }

    /// Only the lower bound and the values whole steps above it.
    public init<V: BinaryFloatingPoint>(
        value: Binding<V>, in bounds: ClosedRange<V>, step: V.Stride = 1, onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) where V.Stride: BinaryFloatingPoint {
        self.init(value: value, in: bounds, onEditingChanged: onEditingChanged)
        self.step = Double(step)
    }

    public init<V: BinaryFloatingPoint, L: View>(
        value: Binding<V>, in bounds: ClosedRange<V>, step: V.Stride = 1,
        @ViewBuilder label: () -> L, onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) where V.Stride: BinaryFloatingPoint {
        self.init(value: value, in: bounds, step: step, onEditingChanged: onEditingChanged)
    }

    /// The value at a fraction of the way along.
    func value(at fraction: Double) -> Double {
        let span = bounds.upperBound - bounds.lowerBound, along = min(max(fraction, 0), 1) * span
        guard let step, step > 0 else { return bounds.lowerBound + along }
        // The last whole step, where the range isn't a number of them.
        return bounds.lowerBound + min((along / step).rounded(), (span / step + 1e-9).rounded(.down)) * step
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension Slider: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let node = RenderNode(kind: .slider)
        node.identityPath = ctx.path
        node.tint = ctx.env.tint
        // A host draws its own disabled slider: only the author's opacity.
        node.buttonDisabled = !ctx.env.isEnabled
        node.opacity = ctx.env.disabledDimming > 0 ? ctx.env.opacity / ctx.env.disabledDimming : ctx.env.opacity
        let span = bounds.upperBound - bounds.lowerBound
        let fraction = span > 0 ? (value.wrappedValue - bounds.lowerBound) / span : 0
        node.sliderFraction = min(max(fraction, 0), 1)
        if ctx.env.isEnabled {
            node.sliderSet = { value.wrappedValue = self.value(at: $0) }
            node.sliderEditing = onEditingChanged
        }
        // How many steps its length is, for the hosts' own sliders: a key
        // moves them by one.
        if let step, step > 0, span > 0 {
            let steps = span / step, whole = steps.rounded()
            node.sliderSteps = abs(steps - whole) < 1e-6 ? whole : steps
        }
        return node
    }
}

/// Composite control built from existing primitives.
public struct Stepper {
    let title: String
    let increment: () -> Void
    let decrement: () -> Void
    let canIncrement: Bool
    let canDecrement: Bool

    @_disfavoredOverload
    public init<S: StringProtocol, V: Strideable>(
        _ title: S,
        value: Binding<V>,
        in bounds: ClosedRange<V>,
        step: V.Stride = 1,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.title = String(title)
        // Each press is an edit of its own.
        increment = {
            onEditingChanged(true)
            value.wrappedValue = Swift.min(bounds.upperBound, value.wrappedValue.advanced(by: step))
            onEditingChanged(false)
        }
        decrement = {
            onEditingChanged(true)
            value.wrappedValue = Swift.max(bounds.lowerBound, value.wrappedValue.advanced(by: -step))
            onEditingChanged(false)
        }
        canIncrement = value.wrappedValue < bounds.upperBound
        canDecrement = value.wrappedValue > bounds.lowerBound
    }

    public var body: some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer(minLength: 12)
            HStack(spacing: 1) {
                StepperButton(symbol: "−", action: decrement)
                    .opacity(canDecrement ? 1 : 0.35)
                StepperButton(symbol: "+", action: increment)
                    .opacity(canIncrement ? 1 : 0.35)
            }
            .background(Color(white: 0, opacity: 0.08))
            .cornerRadius(8)
        }
        // Hosts with the system's stepper draw it, its label the title and
        // its halves the two buttons here (host hint "native").
        ._hostRole("stepper", ("stepperTitle", title), ("stepperCan", (canDecrement ? "1" : "0") + (canIncrement ? "1" : "0")))
    }
}

struct StepperButton {
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(symbol)
                .frame(width: 34, height: 28)
        }
    }
}


// The view conformances, in extensions: declared on the type itself they
// would make the whole type main-actor isolated (see `View`).
extension TextField: View {}
extension TextEditor: View {}
extension Slider: View {}
extension Stepper: View {}
extension StepperButton: View {}
