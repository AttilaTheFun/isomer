// A small implicit-animation system: `withAnimation`, `.animation(_:value:)`,
// and animatable `.opacity` / `.offset`. Animatable values are interpolated per
// view path between their previous and current targets, driving the existing
// continuous-render loop until they settle. Real SwiftUI is used on Apple.

import Foundation

public struct Animation: Equatable, Sendable {
    enum Curve: Equatable, Sendable {
        case linear, easeIn, easeOut, easeInOut
    }

    var duration: Double
    var curve: Curve
    /// `.repeatCount` / `.repeatForever`: 1 = once, n = n cycles, -1 = forever.
    var repeats: Int = 1
    /// Odd cycles run backwards when set (`autoreverses`).
    var autoreverses = false
    /// `.delay`: seconds before the first cycle starts.
    var delay: Double = 0

    public static let `default` = Animation(duration: 0.3, curve: .easeInOut)

    /// Loops the animation until the property is retargeted.
    public func repeatForever(autoreverses: Bool = true) -> Animation {
        var copy = self
        copy.repeats = -1
        copy.autoreverses = autoreverses
        return copy
    }

    public func repeatCount(_ count: Int, autoreverses: Bool = true) -> Animation {
        var copy = self
        copy.repeats = max(1, count)
        copy.autoreverses = autoreverses
        return copy
    }

    public func delay(_ seconds: Double) -> Animation {
        var copy = self
        copy.delay += max(0, seconds)
        return copy
    }

    public func speed(_ factor: Double) -> Animation {
        var copy = self
        copy.duration = duration / max(0.0001, factor)
        return copy
    }

    /// Whether the animation is still running `elapsed` seconds in, and the
    /// eased progress to show (cycle-aware for repeats; reversed on odd
    /// cycles when autoreversing).
    func progress(elapsed: Double) -> (running: Bool, value: Double) {
        let local = elapsed - delay
        if local < 0 { return (true, 0) }
        let cycleLength = max(0.0001, duration)
        let cycles = local / cycleLength
        if repeats > 0, cycles >= Double(repeats) {
            // Finished: end at the target, or back at the start when an even
            // number of reversing cycles ran.
            let endsReversed = autoreverses && repeats % 2 == 0
            return (false, endsReversed ? 0 : 1)
        }
        let whole = cycles.rounded(.down)
        var fraction = cycles - whole
        if autoreverses, Int(whole) % 2 == 1 { fraction = 1 - fraction }
        return (true, eased(fraction))
    }

    public static func linear(duration: Double = 0.3) -> Animation {
        Animation(duration: duration, curve: .linear)
    }
    public static func easeIn(duration: Double = 0.3) -> Animation {
        Animation(duration: duration, curve: .easeIn)
    }
    public static func easeOut(duration: Double = 0.3) -> Animation {
        Animation(duration: duration, curve: .easeOut)
    }
    public static func easeInOut(duration: Double = 0.3) -> Animation {
        Animation(duration: duration, curve: .easeInOut)
    }
    /// Approximated as a slightly longer ease-out (no spring solver here).
    /// Disfavoured, as Apple's is: `.spring()` is the duration-and-bounce one.
    @_disfavoredOverload
    public static func spring(response: Double = 0.5, dampingFraction: Double = 0.825, blendDuration: TimeInterval = 0) -> Animation {
        Animation(duration: response, curve: .easeOut)
    }

    /// The quick spring of interactive changes (a drag's follow), as an
    /// ease-out of its response.
    @_disfavoredOverload
    public static func interactiveSpring(response: Double = 0.15, dampingFraction: Double = 0.86, blendDuration: TimeInterval = 0.25) -> Animation {
        Animation(duration: response, curve: .easeOut)
    }

    public static func interactiveSpring(duration: TimeInterval = 0.15, extraBounce: Double = 0.0, blendDuration: TimeInterval = 0.25) -> Animation {
        Animation(duration: duration, curve: .easeOut)
    }

    public static var interactiveSpring: Animation { interactiveSpring() }

    /// The duration-and-bounce spring (iOS 17): an ease-out of that length.
    public static func spring(duration: Double = 0.5, bounce: Double = 0, blendDuration: Double = 0) -> Animation {
        Animation(duration: duration, curve: .easeOut)
    }
    /// iOS 17's named springs, as ease-outs of their settling time.
    public static var spring: Animation { Animation(duration: 0.5, curve: .easeOut) }
    public static var smooth: Animation { .smooth() }
    public static func smooth(duration: Double = 0.5, extraBounce: Double = 0) -> Animation {
        Animation(duration: duration, curve: .easeOut)
    }
    public static var snappy: Animation { .snappy() }
    public static func snappy(duration: Double = 0.5, extraBounce: Double = 0) -> Animation {
        Animation(duration: duration * 0.8, curve: .easeOut)
    }
    public static var bouncy: Animation { .bouncy() }
    public static func bouncy(duration: Double = 0.5, extraBounce: Double = 0) -> Animation {
        Animation(duration: duration, curve: .easeOut)
    }

    /// Eased progress for `t` in 0...1 (polynomial curves; no `pow`).
    func eased(_ t: Double) -> Double {
        let x = min(1, max(0, t))
        switch curve {
        case .linear: return x
        case .easeIn: return x * x
        case .easeOut: return x * (2 - x)
        case .easeInOut: return x < 0.5 ? 2 * x * x : 1 - 2 * (1 - x) * (1 - x)
        }
    }
}

/// Runs `body` (a state mutation) with an active transaction animation, so the
/// resulting changes to animatable properties interpolate instead of snapping.
public func withAnimation<Result>(_ animation: Animation? = .default, _ body: () throws -> Result) rethrows -> Result {
    Runtime.shared.transactionAnimation = animation
    let result = try body()
    Runtime.shared.requestFrame()
    // Cleared by `renderFrame` after the resulting build consumes it.
    return result
}

/// When `withAnimation`'s completion runs: once the animation has
/// logically completed (its curve done), or once it is removed (here, the
/// same moment: Isomer's animations end when their curve does).
public struct AnimationCompletionCriteria: Hashable, Sendable {
    let name: String

    public static let logicallyComplete = AnimationCompletionCriteria(name: "logicallyComplete")
    public static let removed = AnimationCompletionCriteria(name: "removed")
}

/// `withAnimation` with a completion: `completion` runs on the main actor
/// once the animation is done (its delay and every cycle; never for one
/// repeating forever), or at once without an animation.
public func withAnimation<Result>(
    _ animation: Animation? = .default,
    completionCriteria: AnimationCompletionCriteria = .logicallyComplete,
    _ body: () throws -> Result,
    completion: @escaping () -> Void
) rethrows -> Result {
    let result = try withAnimation(animation, body)
    let seconds = animation.map { $0.delay + max(0, $0.duration) * Double(max(1, $0.repeats)) } ?? 0
    guard animation?.repeats != -1 else { return result }
    nonisolated(unsafe) let done = completion
    Task { @MainActor in
        if seconds > 0 { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        done()
    }
    return result
}

/// Per-path value interpolation. Each animatable property consults this with its
/// current target and the animation in scope; it returns the value to display.
final class Animator {
    private struct Entry {
        var from: Double
        var to: Double
        var start: Double
        var animation: Animation
    }

    private var entries: [String: Entry] = [:]
    private var displayed: [String: Double] = [:]
    /// The keys whose values were asked for since `suspendAnimationsNotAsked`.
    private var asked: Set<String> = []
    /// The animations of views that left the tree, kept to resume if they
    /// come back (`suspendAnimationsNotAsked`).
    private var suspended: [String: Entry] = [:]
    /// The values shown, by the composite whose build first asked for each
    /// (the view whose body holds the modifier), to forget with its state.
    private var keysByOwner: [String: [String]] = [:]

    var isAnimating: Bool { !entries.isEmpty }

    /// Animations held at their ends (`freeze`): every value shows its
    /// target at once, a `repeatForever` included, until `thaw`.
    private(set) var isFrozen = false

    /// The values `freeze` ended, whose views build again in the next frame
    /// (`takeFrozenKeys`): one built mid-animation would otherwise be
    /// reused with the value it had.
    private var frozenKeys: [String] = []

    /// Ends every animation where it was going, and starts none until
    /// `thaw`: what a driver asks for before a picture (docs/drive.md,
    /// "Pictures"), so the picture is the same whenever it is taken, a
    /// spinner's turn included.
    func freeze() {
        isFrozen = true
        frozenKeys += entries.keys
        frozenKeys += suspended.keys
        for (key, entry) in entries { displayed[key] = entry.to }
        for (key, entry) in suspended { displayed[key] = entry.to }
        entries.removeAll()
        suspended.removeAll()
    }

    /// The values `freeze` ended since this was last asked: their views
    /// build again.
    func takeFrozenKeys() -> [String] {
        defer { frozenKeys.removeAll() }
        return frozenKeys
    }

    /// Animates again after `freeze`.
    func thaw() {
        isFrozen = false
    }

    /// Whether a value of the view at `path` (keyed "<path>#<property>") is
    /// animating.
    func isAnimating(at path: String) -> Bool {
        guard !entries.isEmpty else { return false }
        let prefix = path + "#"
        return entries.keys.contains { $0.hasPrefix(prefix) }
    }

    /// The keys of the values animating now.
    var animatingKeys: [String] { Array(entries.keys) }

    /// Forgets what is kept of the values of the view at `owner` and the
    /// views in it ("<owner>#…", "<owner>/…"): its state went with it
    /// (State.swift), and shown again it starts afresh. The values shown are
    /// found by the view that asked for them; those animating or stopped
    /// (few) by their keys.
    func forgetAnimations(of owner: String) {
        if let keys = keysByOwner.removeValue(forKey: owner) {
            for key in keys {
                displayed[key] = nil
                entries[key] = nil
                suspended[key] = nil
            }
        }
        func under(_ key: String) -> Bool {
            let next = _byteAfterPrefix(key, owner)
            return next == UInt8(ascii: "/") || next == UInt8(ascii: "#")
        }
        if !entries.isEmpty, entries.keys.contains(where: under) { entries = entries.filter { !under($0.key) } }
        if !suspended.isEmpty, suspended.keys.contains(where: under) { suspended = suspended.filter { !under($0.key) } }
    }

    /// Stops the animations whose values no build asked for since the last
    /// call, and returns their keys: their views left the tree. Called as
    /// each frame starts, it holds because a frame asks for every live one:
    /// moved in place (its box's `configure`), or built again (its key is
    /// written every frame, so the views above it aren't reused). Without
    /// it a `repeatForever` whose view was replaced (a loading spinner gone
    /// with its loading screen) went on writing its key, and on asking for
    /// frames, for as long as the app ran, each frame built whole.
    ///
    /// Stopped, not ended: a view can leave the tree with its state kept
    /// (an unselected tab, a list's row off screen, a modifier an `if` in
    /// its view's body took away), and comes back with its `.onAppear`'s
    /// value already set, so nothing would start it again; its animation
    /// resumes instead as its value is next asked for. A view whose state
    /// goes takes its animations with it (`forgetAnimations(of:)`), and
    /// shown again its `.onAppear` starts a new one, as in SwiftUI. One that
    /// would have finished by now is let go.
    @discardableResult
    func suspendAnimationsNotAsked(now: Double) -> [String] {
        let gone = entries.keys.filter { !asked.contains($0) }
        for key in gone {
            suspended[key] = entries.removeValue(forKey: key)
        }
        if !suspended.isEmpty {
            suspended = suspended.filter { $0.value.animation.progress(elapsed: now - $0.value.start).running }
        }
        asked.removeAll(keepingCapacity: true)
        return gone
    }

    func value(key: String, target: Double, animation: Animation?, now: Double) -> Double {
        asked.insert(key)
        // A view back in the tree: its animation resumes.
        if !suspended.isEmpty, entries[key] == nil, let entry = suspended.removeValue(forKey: key) {
            entries[key] = entry
        }
        // First time we've seen this property: snap, no animation.
        guard let current = displayed[key] else {
            displayed[key] = target
            if let owner = Runtime.shared.compositePathStack.last { keysByOwner[owner, default: []].append(key) }
            return target
        }

        if isFrozen {
            // Held at its end (`freeze`).
            displayed[key] = target
            return target
        }

        if var entry = entries[key] {
            // Retarget mid-flight if the destination changed.
            if entry.to != target {
                let v = displayed[key] ?? current
                if let animation {
                    entries[key] = Entry(from: v, to: target, start: now, animation: animation)
                } else {
                    entries[key] = nil
                    displayed[key] = target
                    return target
                }
                entry = entries[key]!
            }
            let (running, progress) = entry.animation.progress(elapsed: now - entry.start)
            let v = entry.from + (entry.to - entry.from) * progress
            if !running {
                entries[key] = nil
                displayed[key] = v
                return v
            }
            displayed[key] = v
            return v
        }

        // No interpolation in flight: start one if the target changed under an
        // active animation, else snap.
        if current != target {
            if let animation {
                entries[key] = Entry(from: current, to: target, start: now, animation: animation)
                return current
            }
            displayed[key] = target
        }
        return target
    }
}

// MARK: - Modifiers

extension View {
    /// Animates changes to animatable properties in this subtree. (The classic,
    /// always-on form.)
    nonisolated public func animation(_ animation: Animation?) -> some View {
        _EnvironmentModifier(child: self, descend: "anim") { env in
            env.animation = animation
            env.animationChosen = true
        }
    }

    /// Adjusts the transaction this subtree's changes are made under — most
    /// often `{ $0.animation = nil }`, so the subtree changes without
    /// animating while the rest of the page animates.
    nonisolated public func transaction(_ transform: @escaping (inout Transaction) -> Void) -> some View {
        _EnvironmentModifier(child: self, descend: "transaction") { env in
            var transaction = Transaction(animation: env.animation)
            transform(&transaction)
            env.animation = transaction.disablesAnimations ? nil : transaction.animation
            env.animationChosen = true
        }
    }

    /// Animates this subtree only when `value` changes (matches SwiftUI's
    /// value-scoped `.animation`).
    nonisolated public func animation<V: Equatable>(_ animation: Animation?, value: V) -> some View {
        _AnimationValueModifier(child: self, animation: animation, value: value)
    }

    /// Places the view's CENTER at (x, y) in its parent's coordinate space;
    /// like SwiftUI, the positioned view then claims the whole proposed
    /// area. Animates when an animation is in scope.
    nonisolated public func position(x: CGFloat, y: CGFloat) -> some View {
        _AnimatableBoxModifier(child: self, descend: "position") { box, env, path, now in
            box.positionX = Runtime.shared.animator.value(
                key: path + "#posx", target: x, animation: env.animation, now: now)
            box.positionY = Runtime.shared.animator.value(
                key: path + "#posy", target: y, animation: env.animation, now: now)
            box.expandsWidth = true
            box.expandsHeight = true
        }
    }

    nonisolated public func position(_ point: CGPoint) -> some View {
        position(x: point.x, y: point.y)
    }

    /// Offsets the view (and animates the offset when an animation is in scope).
    nonisolated public func offset(x: CGFloat = 0, y: CGFloat = 0) -> some View {
        _AnimatableBoxModifier(child: self, descend: "offset") { box, env, path, now in
            if !box.visualTransforms.contains("o") { box.visualTransforms += "o" }
            box.offsetX = Runtime.shared.animator.value(
                key: path + "#offx", target: x, animation: env.animation, now: now)
            box.offsetY = Runtime.shared.animator.value(
                key: path + "#offy", target: y, animation: env.animation, now: now)
        }
    }
}

/// Whether two values of `.animation(_:value:)` are the same (Equatable,
/// as Apple's asks: not Hashable).
func _sameValue<V: Equatable>(_ value: V, _ other: any Equatable) -> Bool {
    (other as? V) == value
}

struct _AnimationValueModifier {
    let child: any View
    let animation: Animation?
    let value: any Equatable

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _AnimationValueModifier: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let key = ctx.path + "#animvalue"
        let changed = !(Runtime.shared.animationValues[key].map { _sameValue(value, $0) } ?? false)
        Runtime.shared.animationValues[key] = value
        var sub = ctx.descend("animvalue")
        // Arm the animation only on the build where `value` changed; in-flight
        // interpolations continue on their own afterwards.
        sub.env.animation = changed ? animation : nil
        sub.env.animationChosen = true
        return buildNode(view: child, ctx: &sub)
    }
}

/// Env modifier whose transform can read the view's path + current time (for
/// animatable environment values like opacity).
struct _AnimatableEnvModifier {
    let child: any View
    let descend: String
    let apply: (inout EnvironmentValues, String, Double) -> Void

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _AnimatableEnvModifier: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        var sub = ctx.descend(descend)
        apply(&sub.env, ctx.path, Runtime.shared.animationTime)
        return buildNode(view: child, ctx: &sub)
    }
}

/// Box modifier whose configuration can read the view's path + current time.
struct _AnimatableBoxModifier {
    let child: any View
    let descend: String
    let configure: (RenderNode, EnvironmentValues, String, Double) -> Void

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _AnimatableBoxModifier: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        var sub = ctx.descend(descend)
        let inner = buildNode(view: child, ctx: &sub)
        let box = RenderNode.box(child: inner)
        let runtime = Runtime.shared
        configure(box, ctx.env, ctx.path, runtime.animationTime)
        // Animating: moved where it stands each frame (InPlace.swift).
        if runtime.animator.isAnimating(at: ctx.path) {
            runtime.animatedBoxes[ctx.path] = _AnimatedBox(node: box, env: ctx.env, configure: configure)
        }
        return box
    }
}

/// A transform animating (a rotation, a scale, an offset, a position): its
/// node and what sets its value, to set it again each frame without
/// building the view it is in.
final class _AnimatedBox {
    weak var node: RenderNode?
    let env: EnvironmentValues
    let configure: (RenderNode, EnvironmentValues, String, Double) -> Void

    init(node: RenderNode, env: EnvironmentValues, configure: @escaping (RenderNode, EnvironmentValues, String, Double) -> Void) {
        self.node = node
        self.env = env
        self.configure = configure
    }
}


// The view conformances, in extensions: declared on the type itself they
// would make the whole type main-actor isolated (see `View`).
extension _AnimationValueModifier: View {}
extension _AnimatableEnvModifier: View {}
extension _AnimatableBoxModifier: View {}
