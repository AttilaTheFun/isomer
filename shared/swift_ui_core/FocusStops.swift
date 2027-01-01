// The keyboard's focus where Isomer draws the page itself (Linux, Windows, the
// GPU renderers): on a text field or a `.focusable()` view. Where the host
// draws it from a tree, the host keeps the focus (TreeEncoder's `focusStop`).
import Foundation

/// A field or a view the focus can be on, as drawn.
struct FocusStopRegion {
    var hittable = true
    let rect: CGRect
    let path: String
    let isField: Bool
    let ring: Bool
    /// `.onKeyPress` handlers around it, outermost first.
    let keyPress: [KeyPressHandler]
    /// `.focused($state)`, if it has one.
    let wanted: (() -> Bool)?
    let set: ((Bool) -> Void)?
}

extension RenderPass {
    func noteFocusStop(_ node: RenderNode, path: String, field: Bool) {
        guard field || host.hearsKeys else { return }
        focusStops.append(FocusStopRegion(
            rect: currentClip.map { node.frame.clipped(to: $0) } ?? node.frame, path: path, isField: field,
            ring: node.focusStop?.ring ?? false, keyPress: node.keyPress, wanted: node.focusGet, set: node.focusSet))
    }
}

extension Runtime {
    /// Whether a text field the runtime draws has the keyboard.
    package var fieldHasFocus: Bool { focusedFieldPath != nil }
    /// The focused `.focusable()` view.
    var focusedStop: FocusStopRegion? { focusedStopPath.flatMap { path in focusStops.last { $0.path == path } } }

    /// The focus to a field or a view, or to nothing.
    func focus(on stop: FocusStopRegion?) {
        if let stop, stop.isField, let field = textFieldRegions.last(where: { $0.path == stop.path }) {
            focusTextField(field)
        } else {
            // First the new one: a state that names one of several goes
            // straight from the one to the other.
            focusedStopPath = stop?.path
            blurTextInput()
        }
        setNeedsRender()
    }

    /// Tells the states the focus moved: first where it is now.
    func focusMoved() {
        if focusedFieldPath != nil, focusedStopPath != nil {
            // One of them alone has it: the one that got it last.
            if focusTold?.path == focusedStopPath { focusedStopPath = nil } else { blurTextInput() }
            return
        }
        let path = focusedFieldPath ?? focusedStopPath, before = focusTold
        guard path != before?.path else { return }
        let stop = path.flatMap { path in focusStops.last { $0.path == path } }
        focusTold = path.map { ($0, stop?.set) }
        if let path { focusWished[path] = true }
        if let before { focusWished[before.path] = false }
        stop?.set?(true)
        before?.set?(false)
    }

    /// After a frame: the focus where the app asked for it, and off a view
    /// that is gone or behind a sheet.
    func moveFocusAsAsked() {
        if let path = focusedStopPath, !focusStops.contains(where: { $0.path == path && $0.hittable }) { focusedStopPath = nil }
        guard !focusStops.isEmpty || !focusWished.isEmpty else { return }
        var wished: [String: Bool] = [:], asked: FocusStopRegion?, left = false
        for stop in focusStops {
            guard let wanted = stop.wanted?() else { continue }
            wished[stop.path] = wanted
            guard wanted != focusWished[stop.path] ?? false else { continue }
            if wanted { asked = stop } else if stop.path == focusTold?.path { left = true }
        }
        focusWished = wished
        if let asked { focus(on: asked) } else if left { focus(on: nil) }
    }

    /// A press in a `.focusable()` view, the innermost one there.
    func pressFocusStop(at point: CGPoint) {
        guard let stop = focusStops.last(where: { $0.hittable && $0.rect.contains(point) }), !stop.isField else { return }
        focus(on: stop)
    }

    /// A key as a window whose fields are the system's own sends it
    /// (`KeyPress(hostValue:)`), true when it is taken: by a handler, or, for
    /// Tab, by the focus moving on.
    public func windowKeyPress(_ value: String) -> Bool {
        if focusedKeyPress(value) { return true }
        guard let press = KeyPress(hostValue: value), press.key == .tab, press.phase != .up,
              press.modifiers.isDisjoint(with: [.control, .option, .command]) else { return false }
        return fieldKey("tab", shift: press.modifiers.contains(.shift), control: false)
    }

    /// Tab, in the tree's order and around; with nothing focused, the first.
    func tabFocus(backward: Bool) -> Bool {
        let stops = focusStops.filter(\.hittable)
        guard !stops.isEmpty else { return false }
        let path = focusedFieldPath ?? focusedStopPath
        let at = path.flatMap { path in stops.firstIndex { $0.path == path } }
        let next = stops[at.map { ($0 + (backward ? stops.count - 1 : 1)) % stops.count } ?? (backward ? stops.count - 1 : 0)]
        guard next.path != path else { return true }
        focus(on: next)
        if next.isField, editsFields, let field = textFieldRegions.last(where: { $0.path == next.path }) {
            fieldEditor(next.path).select(0..<field.get().utf16.count)
            reportSelection(field)
        }
        return true
    }

    /// The Mac's ring around the focused view.
    func drawFocusRing(_ stops: [FocusStopRegion]) {
        guard let host, let path = focusedStopPath,
              let stop = stops.last(where: { $0.path == path }), stop.ring, stop.hittable else { return }
        host.strokeRect(stop.rect.insetBy(dx: -3, dy: -3), cornerRadius: 3, lineWidth: 4,
                        color: Color(red: 0, green: 0.404, blue: 0.957).opacity(0.5))
    }
}
