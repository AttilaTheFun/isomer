// An Apple app's animations held still for a picture (a driver's `freeze`,
// docs/drive.md, "Pictures"), so the picture is the same whenever it is
// taken: every running Core Animation animation removed from the app's
// windows (each layer shown as its model has it: a transition at its end,
// a spinner unturned), the windows' layers stopped (speed 0) so none starts,
// UIKit's view animations off, and spinners (UIActivityIndicatorView,
// NSProgressIndicator) stopped where they stand. `thaw` lets them run
// again. Used by both of Isomer's drivers on Apple's platforms (IsomerDriver
// for an app on Isomer's SwiftUI, IsomerAppleDriver for one on Apple's);
// elsewhere it does nothing (the runtime's animations are frozen by
// Isomer's own Animator, the host's by its launcher).

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
enum AnimationFreeze {
    #if canImport(UIKit)
    private static var stoppedSpinners: [UIActivityIndicatorView] = []
    #elseif canImport(AppKit)
    private static var stoppedSpinners: [NSProgressIndicator] = []
    #endif

    /// Holds the app's windows still.
    static func freeze() {
        #if canImport(UIKit)
        UIView.setAnimationsEnabled(false)
        for window in windows {
            stop(window)
            window.layer.speed = 0
        }
        #elseif canImport(AppKit)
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
    private static func removeAnimations(_ layer: CALayer) {
        layer.removeAllAnimations()
        for sublayer in layer.sublayers ?? [] { removeAnimations(sublayer) }
    }
    #endif
}
