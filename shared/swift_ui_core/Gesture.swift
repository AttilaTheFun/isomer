// Gestures, as SwiftUI spells them: a drag, a pinch (MagnifyGesture, and the
// older MagnificationGesture), and the two together (`.simultaneously`),
// attached with `.gesture(_:)`. The host tracks the pointers and reports
// the running values; the guest's closures run from those reports. Real
// SwiftUI is used on Apple.

/// A gesture a view can carry: what it reports, in the pieces a host tracks.
import Foundation

@MainActor @preconcurrency
public protocol Gesture<Value> {
    /// What the gesture reports as it changes and when it ends.
    associatedtype Value
    /// The gestures it is made of, as Apple's has it: an app's gesture is its
    /// `body`; Isomer's own are primitive (`Body == Never`).
    associatedtype Body: Gesture
    var body: Body { get }
}

extension Never: Gesture {
    public typealias Value = Never
}

/// A gesture the hosts track: its handlers, with `onChanged` and `onEnded`
/// run as well, in the pieces a host reports.
@MainActor
protocol PrimitiveGesture: Gesture {
    func parts(onChanged: ((Value) -> Void)?, onEnded: ((Value) -> Void)?) -> GestureParts
}

/// What a gesture contributes: a primitive one's parts, an app's gesture's
/// body's (the actions run with the body's values that are the gesture's).
@MainActor
func gestureParts<G: Gesture>(
    _ gesture: G, onChanged: ((G.Value) -> Void)?, onEnded: ((G.Value) -> Void)?
) -> GestureParts {
    if let primitive = gesture as? any PrimitiveGesture {
        return primitiveParts(primitive, onChanged: onChanged, onEnded: onEnded)
    }
    if G.Body.self == Never.self { return GestureParts() }
    return gestureParts(
        gesture.body,
        onChanged: onChanged.map { action in { if let value = $0 as? G.Value { action(value) } } },
        onEnded: onEnded.map { action in { if let value = $0 as? G.Value { action(value) } } })
}

/// A primitive gesture's parts, asked for with actions on its own value
/// (`V` is `P.Value`: the gesture was asked for as itself).
@MainActor
private func primitiveParts<P: PrimitiveGesture, V>(
    _ gesture: P, onChanged: ((V) -> Void)?, onEnded: ((V) -> Void)?
) -> GestureParts {
    gesture.parts(
        onChanged: onChanged.map { action in { action($0 as! V) } },
        onEnded: onEnded.map { action in { action($0 as! V) } })
}

extension Gesture where Value: Equatable {
    /// `action` runs as the gesture's value changes.
    nonisolated public func onChanged(_ action: @escaping (Value) -> Void) -> _ChangedGesture<Self> {
        _ChangedGesture(_body: self, action: action)
    }
}

extension Gesture {
    /// `action` runs once, with the gesture's final value, when it ends.
    nonisolated public func onEnded(_ action: @escaping (Value) -> Void) -> _EndedGesture<Self> {
        _EndedGesture(_body: self, action: action)
    }
}

/// A gesture with an `onChanged` action.
public struct _ChangedGesture<Content: Gesture> {
    public typealias Value = Content.Value
    public var _body: Content
    let action: (Value) -> Void

}

extension _ChangedGesture: Gesture, PrimitiveGesture {
    public typealias Body = Never
    public var body: Never { fatalError("primitive gesture") }

    func parts(onChanged: ((Value) -> Void)?, onEnded: ((Value) -> Void)?) -> GestureParts {
        gestureParts(_body, onChanged: _bothActions(action, onChanged), onEnded: onEnded)
    }
}

/// A gesture with an `onEnded` action.
public struct _EndedGesture<Content: Gesture> {
    public typealias Value = Content.Value
    public var _body: Content
    let action: (Value) -> Void

}

extension _EndedGesture: Gesture, PrimitiveGesture {
    public typealias Body = Never
    public var body: Never { fatalError("primitive gesture") }

    func parts(onChanged: ((Value) -> Void)?, onEnded: ((Value) -> Void)?) -> GestureParts {
        gestureParts(_body, onChanged: onChanged, onEnded: _bothActions(action, onEnded))
    }
}

/// Two actions as one (either may be absent).
func _bothActions<V>(_ a: ((V) -> Void)?, _ b: ((V) -> Void)?) -> ((V) -> Void)? {
    guard let a else { return b }
    guard let b else { return a }
    return { a($0); b($0) }
}

/// The handlers a gesture contributes: a drag, and a pinch's running and
/// final magnification.
struct GestureParts {
    var drag: DragGesture?
    var magnifyChanged: ((CGFloat) -> Void)?
    var magnifyEnded: ((CGFloat) -> Void)?
    /// A tap (`TapGesture`): how many, and what it does.
    var tap: (count: Int, action: () -> Void)?
    /// Where that tap was, for a gesture that asks (`SpatialTapGesture`).
    var tapAt: (inWindow: Bool, action: (CGPoint) -> Void)?
    /// A long press (`LongPressGesture`).
    var longPress: LongPressSpec?
    /// Run when the interaction ends, completed or not (a `@GestureState`
    /// going back to its initial value).
    var finished: (() -> Void)?

    /// Both gestures' handlers; each kind runs every handler given for it.
    func merged(with other: GestureParts) -> GestureParts {
        var out = self
        out.tap = other.tap ?? tap
        out.tapAt = other.tap == nil ? tapAt : other.tapAt
        out.longPress = other.longPress ?? longPress
        out.finished = Self.both(finished, other.finished)
        if let theirs = other.drag {
            if let ours = drag {
                var both = ours
                both.onChangedAction = { value in ours.onChangedAction?(value); theirs.onChangedAction?(value) }
                both.onEndedAction = { value in ours.onEndedAction?(value); theirs.onEndedAction?(value) }
                out.drag = both
            } else {
                out.drag = theirs
            }
        }
        out.magnifyChanged = Self.both(magnifyChanged, other.magnifyChanged)
        out.magnifyEnded = Self.both(magnifyEnded, other.magnifyEnded)
        return out
    }

    private static func both(_ a: ((CGFloat) -> Void)?, _ b: ((CGFloat) -> Void)?) -> ((CGFloat) -> Void)? {
        guard let a else { return b }
        guard let b else { return a }
        return { a($0); b($0) }
    }
}

extension GestureParts {
    private static func both(_ a: (() -> Void)?, _ b: (() -> Void)?) -> (() -> Void)? {
        guard let a else { return b }
        guard let b else { return a }
        return { a(); b() }
    }
}

/// A long press, as a node carries it to the host (param "longPress"): the
/// host reports the press going down and up ("press:1", "press:0") and,
/// held for `minimumDuration` within `maximumDistance`, "fire".
struct LongPressSpec {
    var minimumDuration: Double
    var maximumDistance: CGFloat
    var pressing: ((Bool) -> Void)?
    var perform: (() -> Void)?
}

public struct DragGesture {
    public struct Value: Equatable {
        public var startLocation: CGPoint
        public var location: CGPoint
        public var translation: CGSize
        /// Where the drag would come to rest if let go now: a quarter
        /// second further at its current velocity, as SwiftUI predicts
        /// (its `velocity` is four times the way left to go).
        public var predictedEndLocation: CGPoint

        /// `predictedEndLocation` from where the drag began.
        public var predictedEndTranslation: CGSize {
            CGSize(width: predictedEndLocation.x - startLocation.x, height: predictedEndLocation.y - startLocation.y)
        }

        /// Points per second, as Apple's interface defines it.
        public var velocity: CGSize {
            CGSize(width: 4 * (predictedEndLocation.x - location.x), height: 4 * (predictedEndLocation.y - location.y))
        }

        init(startLocation: CGPoint, location: CGPoint, translation: CGSize, predictedEndLocation: CGPoint) {
            self.startLocation = startLocation
            self.location = location
            self.translation = translation
            self.predictedEndLocation = predictedEndLocation
        }

        /// A drag at `velocity` points per second.
        package init(startLocation: CGPoint, location: CGPoint, velocity: CGSize) {
            self.init(
                startLocation: startLocation, location: location,
                translation: CGSize(width: location.x - startLocation.x, height: location.y - startLocation.y),
                predictedEndLocation: CGPoint(x: location.x + velocity.width / 4, y: location.y + velocity.height / 4))
        }
    }

    /// A drag's velocity from the points it has passed: the last
    /// few samples' (points per second), smoothed, gone to rest after a
    /// pause (a finger held still before letting go flings nothing).
    package struct VelocityTracker {
        private var samples: [(time: Double, point: CGPoint)] = []

        package init() {}

        package mutating func reset() { samples = [] }

        /// Adds where the drag is at `time` (seconds) and returns its
        /// velocity there.
        package mutating func add(_ point: CGPoint, at time: Double) -> CGSize {
            samples.append((time, point))
            // What the last 100 ms say (SwiftUI's estimate looks about as far).
            samples.removeAll { time - $0.time > 0.1 }
            guard let first = samples.first, samples.count > 1 else { return .zero }
            let dt = time - first.time
            guard dt > 0.001 else { return .zero }
            return CGSize(width: (point.x - first.point.x) / CGFloat(dt), height: (point.y - first.point.y) / CGFloat(dt))
        }

        /// The drags component hosts report (by their event id), whose
        /// velocity the guest works out from the points as they come.
        nonisolated(unsafe) private static var hostDrags: [String: VelocityTracker] = [:]

        static func cancel(id: String) { hostDrags[id] = nil }

        /// Adds a host-reported point of the drag `id` (dropped once it
        /// ends) and returns its velocity there.
        package static func add(_ point: CGPoint, id: String, ended: Bool) -> CGSize {
            var tracker = hostDrags[id] ?? VelocityTracker()
            let velocity = tracker.add(point, at: Runtime.shared.host?.now() ?? 0)
            hostDrags[id] = ended ? nil : tracker
            return velocity
        }
    }

    let minimumDistance: CGFloat
    let usesGlobalSpace: Bool
    // A decoded drag reports cancellation separately from a successful end.
    var onCancelledAction: (() -> Void)?
    var onChangedAction: ((Value) -> Void)?
    var onEndedAction: ((Value) -> Void)?
    /// A horizontal swipe (see the Isomer module's `View.swipeGesture`): the
    /// runtime defers engaging it until the drag is clearly horizontal, so
    /// vertical drags scroll instead.
    package var isHorizontalSwipe = false

    public init(minimumDistance: CGFloat = 10, coordinateSpace: some CoordinateSpaceProtocol = .local) {
        self.init(minimumDistance: minimumDistance, coordinateSpace: coordinateSpace.coordinateSpace)
    }

    @_disfavoredOverload
    public init(minimumDistance: CGFloat = 10, coordinateSpace: CoordinateSpace = .local) {
        self.minimumDistance = minimumDistance
        // Named spaces use window coordinates, as in GeometryProxy.frame(in:).
        usesGlobalSpace = coordinateSpace.isWindow
    }

    @MainActor
    func parts(onChanged: ((Value) -> Void)?, onEnded: ((Value) -> Void)?) -> GestureParts {
        var copy = self
        copy.onChangedAction = _bothActions(onChangedAction, onChanged)
        copy.onEndedAction = _bothActions(onEndedAction, onEnded)
        return GestureParts(drag: copy)
    }
}

/// A pinch: `magnification` is the scale since it began (1 at the start).
public struct MagnifyGesture {
    public struct Value: Equatable {
        public var magnification: CGFloat
        public var startAnchor: UnitPoint
        public var startLocation: CGPoint
    }

    var onChangedAction: ((Value) -> Void)?
    var onEndedAction: ((Value) -> Void)?

    public init(minimumScaleDelta: CGFloat = 0.01) {}

    @MainActor
    func parts(onChanged: ((Value) -> Void)?, onEnded: ((Value) -> Void)?) -> GestureParts {
        let changed = _bothActions(onChangedAction, onChanged)
        let ended = _bothActions(onEndedAction, onEnded)
        let value = { (m: CGFloat) in Value(magnification: m, startAnchor: .center, startLocation: .zero) }
        return GestureParts(
            magnifyChanged: changed.map { action in { action(value($0)) } },
            magnifyEnded: ended.map { action in { action(value($0)) } })
    }
}

/// The pinch as SwiftUI spelled it before `MagnifyGesture`: the value is the
/// magnification itself.
public struct MagnificationGesture {
    var onChangedAction: ((CGFloat) -> Void)?
    var onEndedAction: ((CGFloat) -> Void)?

    public init(minimumScaleDelta: CGFloat = 0.01) {}

    public typealias Value = CGFloat

    @MainActor
    func parts(onChanged: ((Value) -> Void)?, onEnded: ((Value) -> Void)?) -> GestureParts {
        GestureParts(magnifyChanged: _bothActions(onChangedAction, onChanged),
                      magnifyEnded: _bothActions(onEndedAction, onEnded))
    }
}

/// Two gestures at once: a pinch and a drag each report as the pointers move.
public struct SimultaneousGesture<First: Gesture, Second: Gesture> {
    public var first: First
    public var second: Second

    public init(_ first: First, _ second: Second) {
        self.first = first
        self.second = second
    }

    /// The two gestures' values, each while it is under way.
    public struct Value {
        public var first: First.Value?
        public var second: Second.Value?
    }

    @MainActor
    func parts(onChanged: ((Value) -> Void)?, onEnded: ((Value) -> Void)?) -> GestureParts {
        gestureParts(
            first,
            onChanged: onChanged.map { action in { action(Value(first: $0, second: nil)) } },
            onEnded: onEnded.map { action in { action(Value(first: $0, second: nil)) } }
        ).merged(with: gestureParts(
            second,
            onChanged: onChanged.map { action in { action(Value(first: nil, second: $0)) } },
            onEnded: onEnded.map { action in { action(Value(first: nil, second: $0)) } }))
    }
}

extension SimultaneousGesture.Value: Equatable where First.Value: Equatable, Second.Value: Equatable {}

extension Gesture {
    nonisolated public func simultaneously<Other: Gesture>(with other: Other) -> SimultaneousGesture<Self, Other> {
        SimultaneousGesture(self, other)
    }
}

extension View {
    nonisolated public func gesture<G: Gesture>(_ gesture: G, including mask: GestureMask = .all) -> some View {
        _GestureModifier(child: self, gesture: gesture)
    }

    /// A gesture that takes precedence over the subviews', and one that runs
    /// with them. Isomer's hosts don't arbitrate between a view's gesture
    /// and its subviews' yet: both recognize as `.gesture(_:)`'s does.
    nonisolated public func highPriorityGesture<T>(_ gesture: T, including mask: GestureMask = .all) -> some View where T: Gesture {
        _GestureModifier(child: self, gesture: gesture)
    }

    nonisolated public func highPriorityGesture<T>(_ gesture: T, isEnabled: Bool) -> some View where T: Gesture {
        _GestureModifier(child: self, gesture: gesture, enabled: isEnabled)
    }

    nonisolated public func highPriorityGesture<T>(_ gesture: T, name: String, isEnabled: Bool = true) -> some View where T: Gesture {
        _GestureModifier(child: self, gesture: gesture, enabled: isEnabled)
    }

    nonisolated public func simultaneousGesture<T>(_ gesture: T, including mask: GestureMask = .all) -> some View where T: Gesture {
        _GestureModifier(child: self, gesture: gesture)
    }

    nonisolated public func simultaneousGesture<T>(_ gesture: T, isEnabled: Bool) -> some View where T: Gesture {
        _GestureModifier(child: self, gesture: gesture, enabled: isEnabled)
    }

    nonisolated public func simultaneousGesture<T>(_ gesture: T, name: String, isEnabled: Bool = true) -> some View where T: Gesture {
        _GestureModifier(child: self, gesture: gesture, enabled: isEnabled)
    }
}

/// Which gestures `.gesture(_:including:)` enables (accepted for source
/// compatibility: the view's own and its subviews' gestures both run).
public struct GestureMask: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let none = GestureMask([])
    public static let gesture = GestureMask(rawValue: 1)
    public static let subviews = GestureMask(rawValue: 2)
    public static let all: GestureMask = [.gesture, .subviews]
}

struct _GestureModifier<Child: View, G: Gesture> {
    let child: Child
    let gesture: G
    /// Off: the view as if it had no gesture.
    var enabled = true

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _GestureModifier: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        var sub = ctx.descend("gesture")
        let inner = buildNode(view: child, ctx: &sub)
        let box = RenderNode.box(child: inner)
        box.holdsGestureOnly = true
        guard enabled else { return box }
        let parts = gestureParts(gesture, onChanged: nil, onEnded: nil)
        box.dragGesture = parts.drag
        box.magnifyChanged = parts.magnifyChanged
        box.magnifyEnded = parts.magnifyEnded
        if let tap = parts.tap, ctx.env.isEnabled {
            box.tapAction = tap.action
            box.tapCount = max(1, tap.count)
            box.tapAt = parts.tapAt?.action
            box.tapsInWindow = parts.tapAt?.inWindow ?? false
        }
        box.longPress = parts.longPress
        box.gestureFinished = parts.finished
        return box
    }
}

/// A gesture's node is its handlers alone: rows holding one can be reused.
extension _GestureModifier: _ReusableBuild {}


// The view conformances, in extensions: declared on the type itself they
// would make the whole type main-actor isolated (see `View`).
extension _GestureModifier: View {}
extension DragGesture: Gesture, PrimitiveGesture {
    public typealias Body = Never
    public var body: Never { fatalError("primitive gesture") }
}
extension MagnifyGesture: Gesture, PrimitiveGesture {
    public typealias Body = Never
    public var body: Never { fatalError("primitive gesture") }
}
extension MagnificationGesture: Gesture, PrimitiveGesture {
    public typealias Body = Never
    public var body: Never { fatalError("primitive gesture") }
}
extension SimultaneousGesture: Gesture, PrimitiveGesture {
    public typealias Body = Never
    public var body: Never { fatalError("primitive gesture") }
}
