// An Apple app's animations held still for a picture (a driver's `freeze`,
// docs/drive.md, "Pictures"), so the picture is the same whenever it is
// taken. First what is under way finishes (a sheet's presentation, its
// material's fade-in: Core Animation's animations that end, waited for up
// to `settleLimit`, the run loop turning meanwhile); then what never ends
// is removed (a repeating animation: a spinner's turn, a shimmer), the
// windows' layers are stopped (speed 0) so nothing starts, UIKit's view
// animations are off, and spinners (UIActivityIndicatorView,
// NSProgressIndicator) are stopped where they stand. What UIKit keeps
// running for good (a material's or Liquid Glass's match-move animations,
// which keep a backdrop on its view) is never removed: without it a sheet
// is drawn with no glass behind it. `thaw` lets them run again. Used by
// both of Isomer's drivers on Apple's platforms (IsomerDriver for an app on
// Isomer's SwiftUI, IsomerAppleDriver for one on Apple's); elsewhere it
// does nothing (the runtime's animations are frozen by Isomer's own
// Animator, the host's by its launcher).

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
#if canImport(QuartzCore)
import QuartzCore
#endif

@MainActor
enum AnimationFreeze {
    #if canImport(UIKit)
    private static var stoppedSpinners: [UIActivityIndicatorView] = []
    #elseif canImport(AppKit)
    private static var stoppedSpinners: [NSProgressIndicator] = []
    #endif

    /// How long what is under way may take to finish before the picture
    /// stops it where it is, in seconds.
    static let settleLimit: Double = 2

    /// Holds the app's windows still.
    static func freeze() {
        #if canImport(UIKit)
        settle { windows.map(\.layer) }
        UIView.setAnimationsEnabled(false)
        for window in windows {
            stop(window)
            window.layer.speed = 0
        }
        #elseif canImport(AppKit)
        settle {
            NSApp.windows.filter(\.isVisible).compactMap { ($0.contentView?.superview ?? $0.contentView)?.layer }
        }
        for window in NSApp.windows where window.isVisible {
            guard let view = window.contentView?.superview ?? window.contentView else { continue }
            stop(view)
            view.layer?.speed = 0
        }
        #endif
    }

    /// Lets the app's windows animate again.
    static func thaw() {
        #if canImport(UIKit)
        for window in windows { window.layer.speed = 1 }
        UIView.setAnimationsEnabled(true)
        for spinner in stoppedSpinners { spinner.startAnimating() }
        #elseif canImport(AppKit)
        for window in NSApp.windows {
            (window.contentView?.superview ?? window.contentView)?.layer?.speed = 1
        }
        for spinner in stoppedSpinners { spinner.startAnimation(nil) }
        #endif
        #if canImport(UIKit) || canImport(AppKit)
        stoppedSpinners = []
        #endif
    }

    #if canImport(UIKit)
    private static var windows: [UIWindow] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
    }

    private static func stop(_ view: UIView) {
        if let spinner = view as? UIActivityIndicatorView, spinner.isAnimating {
            // Stopped but shown, unturned.
            spinner.hidesWhenStopped = false
            spinner.stopAnimating()
            stoppedSpinners.append(spinner)
        }
        removeAnimations(view.layer)
        for subview in view.subviews { stop(subview) }
    }
    #elseif canImport(AppKit)
    private static func stop(_ view: NSView) {
        if let spinner = view as? NSProgressIndicator, spinner.isIndeterminate, !spinner.isHidden {
            // Stopped but shown (a spinner stays drawn when stopped).
            spinner.isDisplayedWhenStopped = true
            spinner.stopAnimation(nil)
            stoppedSpinners.append(spinner)
        }
        if let layer = view.layer { removeAnimations(layer) }
        for subview in view.subviews { stop(subview) }
    }
    #endif

    #if canImport(UIKit) || canImport(AppKit)
    /// Turns the run loop until no layer under `roots` has an animation
    /// that ends still running, or `settleLimit` passes.
    private static func settle(_ roots: () -> [CALayer]) {
        let deadline = Date(timeIntervalSinceNow: settleLimit)
        while Date() < deadline, roots().contains(where: hasRunningAnimation) {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
        }
    }

    private static func hasRunningAnimation(_ layer: CALayer) -> Bool {
        for key in layer.animationKeys() ?? [] {
            if let animation = layer.animation(forKey: key), ends(animation), isRunning(animation, in: layer) {
                return true
            }
        }
        return (layer.sublayers ?? []).contains(where: hasRunningAnimation)
    }

    /// One of UIKit's that runs for good: a match-move or portal animation
    /// (a material's, Liquid Glass's backdrop kept on its view), or any
    /// that lasts forever without repeating.
    private static func isPersistent(_ animation: CAAnimation) -> Bool {
        let kind = NSStringFromClass(type(of: animation))
        if kind.contains("Match") || kind.contains("Portal") { return true }
        return animation.duration.isInfinite && animation.repeatCount == 0 && animation.repeatDuration == 0
    }

    /// One that repeats forever: a spinner's turn, a shimmer.
    private static func repeatsForever(_ animation: CAAnimation) -> Bool {
        animation.repeatCount == .infinity || animation.repeatDuration == .infinity
    }

    /// One that ends on its own: a transition, a fade.
    private static func ends(_ animation: CAAnimation) -> Bool {
        !isPersistent(animation) && !repeatsForever(animation) && animation.duration.isFinite
    }

    /// Whether `animation` (one that ends) hasn't ended yet, in `layer`'s
    /// time (one kept after its end, its fill mode holding its last value,
    /// has).
    private static func isRunning(_ animation: CAAnimation, in layer: CALayer) -> Bool {
        var active = animation.repeatDuration > 0
            ? animation.repeatDuration
            : animation.duration * Double(max(animation.repeatCount, 1))
        if animation.autoreverses { active *= 2 }
        // Not yet committed: Core Animation gives it its start then.
        if animation.beginTime == 0 { return true }
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        return now < animation.beginTime + animation.timeOffset + active
    }

    /// What never ends goes, and what still runs after the wait (it shows
    /// its end, as its layer's model has it); what UIKit keeps running for
    /// good stays.
    private static func removeAnimations(_ layer: CALayer) {
        for key in layer.animationKeys() ?? [] {
            guard let animation = layer.animation(forKey: key), !isPersistent(animation) else { continue }
            if repeatsForever(animation) || isRunning(animation, in: layer) {
                layer.removeAnimation(forKey: key)
            }
        }
        for sublayer in layer.sublayers ?? [] { removeAnimations(sublayer) }
    }
    #endif
}
