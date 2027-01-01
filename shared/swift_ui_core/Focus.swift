// Text-input details and scroll targeting that chat-style screens reach for:
// `@FocusState` + `.focused`, `.keyboardType`, `.textInputAutocapitalization`,
// `.autocorrectionDisabled`, `.truncationMode`, and `ScrollViewReader` /
// `ScrollViewProxy.scrollTo` with `.id(_:)`. All cross the wire as params
// on the text field / text / scroll nodes; hosts that have the platform
// feature apply it (iOS: focus binding, scrollTo; the software keyboard's
// kind on iOS, Android and the web).

// MARK: - FocusState

/// `@FocusState`: `Bool` (one view) or an optional `Hashable` (which of
/// several), of text fields and `.focusable()` views. Setting it focuses the
/// matching `.focused` view; it is cleared when the focus goes.
@propertyWrapper
public struct FocusState<Value: Hashable>: _DynamicProperty {
    private var state: State<Value>

    public init() where Value == Bool {
        state = State(wrappedValue: false)
    }

    public init<T: Hashable>() where Value == T? {
        state = State(wrappedValue: nil)
    }

    public var wrappedValue: Value {
        get { state.wrappedValue }
        nonmutating set { state.wrappedValue = newValue }
    }

    /// Persisted across builds exactly like `@State` (same storage slot).
    mutating func _connect(storage: StateStorage, key: String, env: EnvironmentValues) {
        state._connect(storage: storage, key: key, env: env)
    }

    public var projectedValue: FocusState<Value>.Binding {
        FocusState<Value>.Binding(get: { self.wrappedValue }, set: { self.wrappedValue = $0 })
    }

    public struct Binding {
        let get: () -> Value
        let set: (Value) -> Void
        public var wrappedValue: Value {
            get { get() }
            nonmutating set { set(newValue) }
        }
    }
}

extension View {
    /// `.focused($isFocused)`: this view's focus follows the Bool.
    nonisolated public func focused(_ binding: FocusState<Bool>.Binding) -> some View {
        _ModifiedView(child: self, descend: "focus", pure: true) { inner, _ in
            inner.focusGet = { binding.wrappedValue }
            inner.focusSet = { binding.wrappedValue = $0 }
            return inner
        }
    }

    /// `.focused($field, equals: .name)`: focused while the state equals `value`.
    nonisolated public func focused<T: Hashable>(_ binding: FocusState<T?>.Binding, equals value: T) -> some View {
        _ModifiedView(child: self, descend: "focus", pure: true) { inner, _ in
            inner.focusGet = { binding.wrappedValue == value }
            inner.focusSet = { focused in
                if focused { binding.wrappedValue = value }
                else if binding.wrappedValue == value { binding.wrappedValue = nil }
            }
            return inner
        }
    }
}

// MARK: - Focus on any view

/// That a view can have the keyboard's focus; `ring`: and shows it.
struct FocusStop {
    var ring = true
}

/// `FocusInteractions`: what having the focus is for. `.edit`: keys meant for
/// it, as a canvas'; `.activate`: a press, as a button's.
public struct FocusInteractions: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let activate = FocusInteractions(rawValue: 1 << 0)
    public static let edit = FocusInteractions(rawValue: 1 << 1)
    /// What the platform gives a view that doesn't say.
    public static let automatic: FocusInteractions = [.activate, .edit]
}

extension View {
    /// `.focusable()`: the view can have the keyboard's focus. A press on it
    /// and Tab give it, and the `.onKeyPress` handlers around it hear its
    /// keys. Those further in, which the view has before `.focusable()`,
    /// hear none, as in SwiftUI.
    nonisolated public func focusable(_ isFocusable: Bool = true) -> some View {
        focusable(isFocusable, interactions: .automatic)
    }

    nonisolated public func focusable(_ isFocusable: Bool = true, interactions: FocusInteractions) -> some View {
        _ModifiedView(child: self, descend: "focusable") { inner, ctx in
            let box = RenderNode.box(child: inner)
            guard isFocusable, !interactions.isEmpty else { return box }
            box.identityPath = ctx.path
            box.focusStop = FocusStop(ring: !ctx.env.focusEffectDisabled)
            box.keyPress = ctx.env.keyPressHandlers
            return box
        }
    }

    /// `.focusEffectDisabled()`: what is focused in it shows no ring.
    nonisolated public func focusEffectDisabled(_ disabled: Bool = true) -> some View {
        _EnvironmentModifier(child: self, descend: "focuseffect") { $0.focusEffectDisabled = disabled }
    }
}

// MARK: - Keyboard

public struct TextInputAutocapitalization: Sendable {
    enum Kind: Hashable, Sendable { case never, words, sentences, characters }
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }

    public static let never = TextInputAutocapitalization(Kind.never)
    public static let words = TextInputAutocapitalization(Kind.words)
    public static let sentences = TextInputAutocapitalization(Kind.sentences)
    public static let characters = TextInputAutocapitalization(Kind.characters)
}

extension View {
    nonisolated public func textInputAutocapitalization(_ autocapitalization: TextInputAutocapitalization?) -> some View {
        _EnvironmentModifier(child: self, descend: "autocap") { env in env.autocapitalization = autocapitalization.map { "\($0.kind)" } }
    }

    nonisolated public func autocorrectionDisabled(_ disable: Bool = true) -> some View {
        _EnvironmentModifier(child: self, descend: "autocorrect") { env in env.autocorrectionDisabled = disable }
    }
}

// MARK: - Truncation

extension Text {
    public enum TruncationMode: Hashable, Sendable { case head, tail, middle }
}

extension View {
    /// `.lineSpacing`: extra space between lines of descendant text.
    nonisolated public func lineSpacing(_ spacing: CGFloat) -> some View {
        _EnvironmentModifier(child: self, descend: "linesp") { env in env.lineSpacing = Double(spacing) }
    }

    /// `.tracking(_:)` on any view: points added between the characters of
    /// its text (a `Text`'s own wins).
    nonisolated public func tracking(_ tracking: CGFloat) -> some View {
        _EnvironmentModifier(child: self, descend: "tracking") { env in env.tracking = Double(tracking) }
    }

    /// `.kerning(_:)` on any view: as `tracking` here (see Text's).
    nonisolated public func kerning(_ kerning: CGFloat) -> some View {
        _EnvironmentModifier(child: self, descend: "kerning") { env in env.tracking = Double(kerning) }
    }

    nonisolated public func truncationMode(_ mode: Text.TruncationMode) -> some View {
        _EnvironmentModifier(child: self, descend: "trunc") { env in env.truncationMode = "\(mode)" }
    }

    /// `.menuIndicator(_:)`: whether menus below show their chevron
    /// (`.automatic` and `.visible` do).
    nonisolated public func menuIndicator(_ visibility: Visibility) -> some View {
        _EnvironmentModifier(child: self, descend: "menuind") { env in env.menuIndicatorHidden = visibility == .hidden }
    }

    /// `.minimumScaleFactor`: descendant text may shrink to this fraction
    /// of its size to fit before it wraps or truncates, where the host can.
    nonisolated public func minimumScaleFactor(_ factor: CGFloat) -> some View {
        _EnvironmentModifier(child: self, descend: "minscale") { env in env.minimumScaleFactor = Double(factor) }
    }

    /// `.textCase`: descendant text in capitals or small letters, or —
    /// `nil` — as written, where a container would otherwise case it (a
    /// list's section header on iOS is in capitals unless told).
    nonisolated public func textCase(_ textCase: Text.Case?) -> some View {
        _EnvironmentModifier(child: self, descend: "tcase") { env in
            switch textCase {
            case .uppercase: env.textCase = "upper"
            case .lowercase: env.textCase = "lower"
            case nil: env.textCase = "none"
            }
        }
    }
}

extension Text {
    /// What `.textCase` sets.
    public enum Case: Sendable, Hashable { case uppercase, lowercase }
}

// MARK: - Scroll targeting

extension View {
    /// `.id(_:)`: names this view for `ScrollViewProxy.scrollTo`, and is
    /// part of its identity, as in SwiftUI: the id is in the path of
    /// everything under it, so another id is another view, whose state
    /// starts afresh while the old one's goes (State.swift). (Identity for
    /// ForEach rows is handled by ForEach itself, in the same way.)
    nonisolated public func id<ID: Hashable>(_ id: ID) -> some View {
        let name = String(describing: id)
        // (In the path escaped, `_pathSegment`; the scroll target is the name.)
        return _ModifiedView(child: self, descend: "vid-" + _pathSegment(name), pure: true) { inner, _ in
            inner.scrollTarget = name
            return inner
        }
    }
}

public struct ScrollViewProxy {
    /// Scrolls the ScrollView containing the view with that `.id` so it sits
    /// at `anchor` (nil = the nearest edge that makes it visible).
    public func scrollTo<ID: Hashable>(_ id: ID, anchor: UnitPoint? = nil) {
        let name: String
        if let anchor {
            switch (anchor.x, anchor.y) {
            case (_, 0): name = "top"
            case (_, 1): name = "bottom"
            case (_, 0.5): name = "center"
            default: name = "bottom"
            }
        } else {
            name = "auto"
        }
        let runtime = Runtime.shared
        runtime.pendingScroll = (String(describing: id), name, (runtime.pendingScroll?.tick ?? 0) + 1,
                                 runtime.transactionAnimation != nil)
        // A list holding the target row unbuilt builds it (Reuse.swift's
        // window): that list is not reused across the request. (A chat's
        // scroll to its bottom row, always built, rebuilds nothing.)
        runtime.listsMissingScrollTarget(String(describing: id)).forEach { runtime.stateDidChange(key: $0 + "#window") }
        runtime.requestFrame()
    }
}

/// `ScrollViewReader { proxy in … }`: the content gets a proxy whose
/// `scrollTo` targets `.id`s inside the ScrollViews it contains.
public struct ScrollViewReader<Content: View> {
    let content: (ScrollViewProxy) -> Content

    public init(@ViewBuilder content: @escaping (ScrollViewProxy) -> Content) {
        self.content = content
    }

    public var body: some View { content(ScrollViewProxy()) }
}


// The view conformances, in extensions: declared on the type itself they
// would make the whole type main-actor isolated (see `View`).
extension ScrollViewReader: View {}

#if os(iOS) && canImport(UIKit)
import UIKit
#else
/// UIKit's keyboard types. On iOS the type is UIKit's own, which SwiftUI
/// brings with it; elsewhere there is no UIKit, so SwiftUI declares it for
/// `keyboardType(_:)`, with Apple's cases and raw values.
public enum UIKeyboardType: Int, Sendable {
    case `default` = 0
    case asciiCapable = 1
    case numbersAndPunctuation = 2
    case URL = 3
    case numberPad = 4
    case phonePad = 5
    case namePhonePad = 6
    case emailAddress = 7
    case decimalPad = 8
    case twitter = 9
    case webSearch = 10
    case asciiCapableNumberPad = 11
}
#endif

extension View {
    /// The keyboard a text field asks for, where there is a software one.
    nonisolated public func keyboardType(_ type: UIKeyboardType) -> some View {
        _EnvironmentModifier(child: self, descend: "keyboard") { env in env.keyboardType = keyboardName(type) }
    }
}

/// A keyboard type as the hosts name it.
private func keyboardName(_ type: UIKeyboardType) -> String {
    switch type {
    case .asciiCapable: return "asciiCapable"
    case .numbersAndPunctuation: return "numbersAndPunctuation"
    case .URL: return "URL"
    case .numberPad: return "numberPad"
    case .phonePad: return "phonePad"
    case .namePhonePad: return "namePhonePad"
    case .emailAddress: return "emailAddress"
    case .decimalPad: return "decimalPad"
    case .twitter: return "twitter"
    case .webSearch: return "webSearch"
    case .asciiCapableNumberPad: return "asciiCapableNumberPad"
    default: return "default"
    }
}
