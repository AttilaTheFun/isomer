// Pointer and wheel input on a host's surface, for code that draws outside
// SwiftUI. A platform's host delivers events on the main thread, before the
// frame they precede (a browser dispatches input before
// requestAnimationFrame's callbacks); moves come coalesced, one a display
// frame with how many it stands for, as Apple coalesces touches.

/// What a pointer is.
public enum IsomerPointerKind: Int32, Sendable {
    case mouse = 0
    case touch = 1
    case pen = 2
}

public enum IsomerPointerPhase: Int32, Sendable {
    case began = 0
    case moved = 1
    case ended = 2
    case cancelled = 3
}

/// Keys held with an event.
public struct IsomerInputModifiers: OptionSet, Sendable {
    public let rawValue: Int32
    public init(rawValue: Int32) { self.rawValue = rawValue }
    public static let shift = IsomerInputModifiers(rawValue: 1)
    public static let control = IsomerInputModifiers(rawValue: 2)
    public static let option = IsomerInputModifiers(rawValue: 4)
    public static let command = IsomerInputModifiers(rawValue: 8)
}

/// One input event on a surface. Locations are in points from the surface's
/// top left (its layer's `bounds`; times `contentsScale` for pixels).
public enum IsomerSurfaceEvent: Equatable, Sendable {
    /// A pointer: `id` the same from began to ended; `buttons` a mouse's
    /// held buttons (1 primary, 2 secondary, 4 middle); `pressure` 0 to 1
    /// (0.5 where the device reports none while down); `coalesced` how many
    /// moves this one stands for.
    case pointer(
        phase: IsomerPointerPhase, id: Int32, x: Double, y: Double, kind: IsomerPointerKind,
        buttons: Int32, pressure: Double, modifiers: IsomerInputModifiers, coalesced: Int32)
    /// A wheel or a trackpad's scroll, in points. A trackpad's pinch comes as
    /// a wheel with `.control` held (as browsers send it).
    case wheel(deltaX: Double, deltaY: Double, x: Double, y: Double, modifiers: IsomerInputModifiers)
}

/// The handlers of the host's surfaces.
public enum IsomerSurfaceInput {
    nonisolated(unsafe) private static var handlers: [Int32: (IsomerSurfaceEvent) -> Void] = [:]

    /// Sets the handler of `surface`'s events (nil: none), on the main thread.
    /// The host listens for a surface's input only while it has one (a
    /// browser's canvas then takes its touches, rather than scroll the page).
    public static func setHandler(surface: Int32, _ handler: ((IsomerSurfaceEvent) -> Void)?) {
        let had = handlers[surface] != nil
        handlers[surface] = handler
        if had != (handler != nil) { hostWatch?(surface, handler != nil) }
    }

    /// The host's: told when a surface starts or stops wanting input.
    nonisolated(unsafe) package static var hostWatch: ((Int32, Bool) -> Void)? {
        didSet { for surface in handlers.keys { hostWatch?(surface, true) } }
    }

    /// A disconnected host's surface numbers may be reused by the next
    /// one. Do not carry handlers across, or call back into the old host.
    package static func uninstall() {
        hostWatch = nil
        handlers.removeAll()
    }

    /// Whether `surface` has a handler.
    public static func hasHandler(surface: Int32) -> Bool {
        handlers[surface] != nil
    }

    /// A host's event for `surface`: to its handler, if any (main thread).
    public static func deliver(_ event: IsomerSurfaceEvent, surface: Int32) {
        // Held for the call: a handler may replace or remove itself.
        guard let handler = handlers[surface] else { return }
        handler(event)
    }
}
