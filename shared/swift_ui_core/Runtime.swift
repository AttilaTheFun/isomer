// The runtime drives the render loop: build node tree -> layout -> emit a
// draw list through the platform's `HostBridge`.

/// Implemented once per platform (wasm imports, JNI calls, ...). All
/// coordinates are in logical points; the host applies display scaling.
import Foundation
package import IsomerSwiftUI

// The host's interface is IsomerSwiftUI's (`HostBridge`, `HostColor`,
// `ImageStatus`): a host's, not Apple's. The runtime draws with SwiftUI's
// colours and hands them to the host resolved for the scheme in effect.
extension HostBridge {
    func fillRect(_ rect: CGRect, cornerRadius: Double, color: Color) {
        fillRect(rect, cornerRadius: cornerRadius, color: color.hostColor)
    }

    func strokeRect(_ rect: CGRect, cornerRadius: Double, lineWidth: Double, color: Color) {
        strokeRect(rect, cornerRadius: cornerRadius, lineWidth: lineWidth, color: color.hostColor)
    }

    func drawShadow(_ rect: CGRect, cornerRadius: Double, color: Color, radius: Double, x: Double, y: Double) {
        drawShadow(rect, cornerRadius: cornerRadius, color: color.hostColor, radius: radius, x: x, y: y)
    }

    func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, color: Color) {
        drawText(text, in: rect, fontSize: fontSize, weight: weight, color: color.hostColor)
    }
}

// Convert the wire and Text's Character counts to host offsets in one
// forward pass. Never split the listing into independently laid-out words.
private func textColors(_ runs: [TextRun], in text: String) -> [HostTextColor] {
    guard runs.contains(where: { $0.color != nil }) else { return [] }
    var start = text.startIndex
    var offset = 0
    var colors: [HostTextColor] = []
    for run in runs {
        guard run.length >= 0,
              let end = text.index(start, offsetBy: run.length, limitedBy: text.endIndex) else { return [] }
        let next = offset + text[start..<end].utf16.count
        if let color = run.color, next > offset {
            colors.append(HostTextColor(range: offset..<next, color: color.hostColor))
        }
        start = end
        offset = next
    }
    return start == text.endIndex ? colors : []
}

extension Color {
    /// The colour as a host draws it, in the scheme in effect.
    var hostColor: HostColor {
        #if os(iOS)
        if Renderer.current.componentStyle == .swiftUI {
            if systemName == "primary" {
                let v: Double = Runtime.shared.colorScheme == .dark ? 1 : 0
                return HostColor(red: v, green: v, blue: v, opacity: systemOpacity, name: systemName)
            }
            if systemName == "secondary" {
                let v: Double = Runtime.shared.colorScheme == .dark ? 235 : 60
                let b: Double = Runtime.shared.colorScheme == .dark ? 245 : 67
                return HostColor(red: v / 255, green: v / 255, blue: b / 255, opacity: 0.6 * systemOpacity,
                                 name: systemName)
            }
        }
        #endif
        if let systemName, Renderer.current.componentStyle == .jetpackCompose,
           let ground = MaterialPalette.ground(systemName) {
            return HostColor(red: ground.red, green: ground.green, blue: ground.blue, opacity: alpha, name: systemName)
        }
        if systemName == "windowBackground", Runtime.shared.colorScheme == .dark,
           var ground = Runtime.shared.host?.darkWindowBackground {
            ground.opacity *= alpha
            return ground
        }
        return HostColor(red: red, green: green, blue: blue, opacity: alpha, name: systemName)
    }
}

/// A scrollable area registered during the draw pass (topmost last).
struct ScrollRegion {
    var hittable = true
    let rect: CGRect
    // Restrict input to the visible region without shrinking the viewport
    // reported by onScrollPhaseChange or changing the scroll range.
    let hitRect: CGRect
    let path: String
    let axis: StackAxis
    let contentLength: CGFloat
    let viewportLength: CGFloat
    let alwaysBounces: Bool
    // Scrolls register in postorder. Only regions in this subtree are
    // eligible to pass a new drag up to this scroll at their boundary.
    let firstDescendant: Int
    /// The scroll's `onScrollPhaseChange` handlers.
    var phaseHandlers: [(key: String, handler: @MainActor (ScrollPhase, ScrollGeometry?, CGVector?) -> Void)] = []
}

struct SliderRegion {
    var hittable = true
    let rect: CGRect
    let path: String
    let set: (Double) -> Void
    let editing: ((Bool) -> Void)?
}

struct DragRegion {
    var hittable = true
    // A scroll viewport restricts the initial press. Positions remain
    // relative to the whole view, including the part outside the viewport.
    let hitRect: CGRect
    let rect: CGRect
    let gesture: DragGesture
    let finished: (() -> Void)?

    func reachedMinimum(from start: CGPoint, to point: CGPoint) -> Bool {
        let dx = point.x - start.x
        let dy = point.y - start.y
        return dx * dx + dy * dy >= gesture.minimumDistance * gesture.minimumDistance
    }

    /// The drag at `point`, both of the window: a local one's positions are
    /// in the view as it stood when the drag began, so a view that moves
    /// with the finger doesn't move them.
    func value(from start: CGPoint, to point: CGPoint, velocity: CGSize) -> DragGesture.Value {
        let origin = gesture.usesGlobalSpace ? .zero : rect.origin
        return DragGesture.Value(
            startLocation: CGPoint(x: start.x - origin.x, y: start.y - origin.y),
            location: CGPoint(x: point.x - origin.x, y: point.y - origin.y), velocity: velocity)
    }
}

struct TapRegion {
    var hittable = true
    let rect: CGRect
    let action: () -> Void
    let feedback: PressFeedback
    /// Stable id so the host can reuse one feedback element across frames.
    let id: String
    /// `action` told where the window was tapped (`RenderNode.tapAt`).
    var actionAt: ((CGPoint) -> Void)?
    /// Held down or let go (`RenderNode.pressChanged`).
    var pressed: ((Bool) -> Void)?
}

struct TextFieldRegion {
    var hittable = true
    let rect: CGRect
    let path: String
    let get: () -> String
    let set: (String) -> Void
    let fontSize: Double
    let secure: Bool
    let multiline: Bool
    let textEditor: Bool
    let document: DocumentEditor?
    let selectionGet: (() -> (start: Int, end: Int, request: Int)?)?
    let selectionSet: ((Int, Int) -> Void)?
    let monospaced: Bool
    let submit: (() -> Void)?
    /// `.onKeyPress` handlers around it, innermost first.
    var keyPress: [KeyPressHandler] = []
}

struct SurfaceMargins {
    // Extend only edges touching the safe boundary. Nested scrollers
    // and floating panels must keep their own clips.
    let safe: CGRect
    let screen: CGRect

    // The scrolling axis has no fixed safe edge. Keep the cross-axis
    // margins, including for a nested scroll in the same direction.
    func scrolling(_ axis: StackAxis) -> SurfaceMargins {
        let bounds = axis == .vertical
            ? CGRect(x: screen.minX, y: safe.minY, width: screen.width, height: safe.height)
            : CGRect(x: safe.minX, y: screen.minY, width: safe.width, height: screen.height)
        return SurfaceMargins(safe: safe, screen: bounds)
    }

    func extended(_ rect: CGRect, edges: Edge.Set) -> CGRect {
        guard !edges.isEmpty else { return rect }
        let left = edges.contains(.leading) && abs(rect.minX - safe.minX) < 0.01 ? screen.minX : rect.minX
        let top = edges.contains(.top) && abs(rect.minY - safe.minY) < 0.01 ? screen.minY : rect.minY
        let right = edges.contains(.trailing) && abs(rect.maxX - safe.maxX) < 0.01 ? screen.maxX : rect.maxX
        let bottom = edges.contains(.bottom) && abs(rect.maxY - safe.maxY) < 0.01 ? screen.maxY : rect.maxY
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

/// Mutable per-frame output of the draw pass.
final class RenderPass {
    var symbolSize: ((String, Double) -> CGSize?)?
    /// Valid only while drawing a control's plain label on its opaque fill.
    var controlLabel: (node: RenderNode, fill: HostColor)?
    var pageReports: [() -> Void] = []
    /// The innermost box with rounded corners that cuts what is drawn: where
    /// a picture's own corners are rounded.
    var roundedClip: CGRect?
    /// The host drawn to: the platform's, or it through a `_FadingHost`
    /// while a faded subtree (`.opacity`) is drawn.
    private(set) var host: HostBridge
    private var baseHost: HostBridge
    /// The opacity the subtree being drawn is under (the `.opacity`s above
    /// it multiplied): each primitive in it is drawn faded by it, as
    /// SwiftUI's opacity applies to each view it reaches.
    private(set) var alpha: Double = 1
    func pushOpacity(_ opacity: Double) -> Double {
        let saved = alpha
        alpha *= opacity
        host = alpha == 1 ? baseHost : _FadingHost(base: baseHost, alpha: alpha)
        return saved
    }
    func popOpacity(_ saved: Double) {
        alpha = saved
        host = alpha == 1 ? baseHost : _FadingHost(base: baseHost, alpha: alpha)
    }
    func fill(_ paint: GradientPaint, in rect: CGRect, cornerRadius: Double) {
        // Material and glass carry a single fallback tint. Gradient shaders
        // need multiple stops. The fading host already scales solid colours.
        if case .solid = paint.kind, let tint = paint.stops.first?.color {
            if let material = paint.material, alpha == 1 {
                let radius: Double = switch material {
                case "ultraThin", "glass": 8
                case "thin": 12
                case "thick", "ultraThick": 24
                default: 18
                }
                if host.blurBackdrop(rect, cornerRadius: cornerRadius, radius: radius) {
                    host.fillRect(rect, cornerRadius: cornerRadius, color: tint.opacity(0.65))
                    return
                }
            }
            host.fillRect(rect, cornerRadius: cornerRadius, color: tint)
        } else {
            host.fillGradient(rect, cornerRadius: cornerRadius, gradientJSON: paint.withOpacity(alpha).json())
        }
    }

    /// The images' statuses, asked of the host once a pass.
    private var imageStatuses: [_ImageInfoKey: ImageStatus] = [:]
    func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus {
        let key = _ImageInfoKey(source: source, isRemote: isRemote)
        if let known = imageStatuses[key] { return known }
        let status = host.imageInfo(source, isRemote: isRemote)
        imageStatuses[key] = status
        return status
    }
    var selectable = false
    var selectableText: [SelectableText] = []
    var tapRegions: [TapRegion] = []
    var scrollRegions: [ScrollRegion] = []
    var sliderRegions: [SliderRegion] = []
    var dragRegions: [DragRegion] = []
    var textFieldRegions: [TextFieldRegion] = []
    /// What the keyboard's focus can be on, in the tree's order.
    var focusStops: [FocusStopRegion] = []
    var hostViews: [(spec: HostViewSpec, frame: CGRect)] = []
    var coveredViews: Set<String> = []

    // Focus, scroll physics and events from embedded views outlive hit
    // testing. Leave those registrations in place behind a cover.
    struct RegionStart {
        var taps = 0, drags = 0, sliders = 0, fields = 0, scrolls = 0, views = 0, stops = 0
    }

    var regionStart: RegionStart {
        RegionStart(taps: tapRegions.count, drags: dragRegions.count, sliders: sliderRegions.count,
                    fields: textFieldRegions.count, scrolls: scrollRegions.count, views: hostViews.count, stops: focusStops.count)
    }

    func cover(since start: RegionStart = RegionStart()) {
        for i in start.taps..<tapRegions.count { tapRegions[i].hittable = false }
        for i in start.drags..<dragRegions.count { dragRegions[i].hittable = false }
        for i in start.sliders..<sliderRegions.count { sliderRegions[i].hittable = false }
        for i in start.fields..<textFieldRegions.count { textFieldRegions[i].hittable = false }
        for i in start.scrolls..<scrollRegions.count { scrollRegions[i].hittable = false }
        for i in start.stops..<focusStops.count { focusStops[i].hittable = false }
        for i in start.views..<hostViews.count { coveredViews.insert(hostViews[i].spec.id) }
    }

    /// Ids of host views the renderer drew inline (`drawHostView` returned
    /// true, e.g. SwiftMap tile scenes): kept in `hostViews` for regions and
    /// handlers, but excluded from the native host-view sync — a host that
    /// materializes unknown kinds would otherwise overlay (and swallow
    /// pointer events over) the drawn content.
    var hostDrawnViewIDs: Set<String> = []
    var lifecycle: [String: (appear: (() -> Void)?, disappear: (() -> Void)?)] = [:]
    /// Set when something on screen needs continuous re-rendering (a running
    /// animation, an indeterminate spinner).
    var wantsContinuousRender = false

    /// Effective clip rects (already intersected) for the current draw position,
    /// so tap regions can be clipped to their scroll container (correct
    /// hit-testing + press feedback that doesn't bleed past the viewport).
    var margins: SurfaceMargins?
    func extended(_ rect: CGRect, edges: Edge.Set) -> CGRect {
        margins?.extended(rect, edges: edges) ?? rect
    }

    var clipStack: [CGRect] = []
    var currentClip: CGRect? { clipStack.last }
    func pushClipRect(_ rect: CGRect) {
        clipStack.append(currentClip?.clipped(to: rect) ?? rect)
    }
    func popClipRect() {
        if !clipStack.isEmpty { clipStack.removeLast() }
    }

    init(host: HostBridge, screen: CGRect? = nil) {
        self.host = host
        self.baseHost = host
        if let screen {
            let culling = _CullingHost(base: host, screen: screen)
            culling.pass = self
            self.host = culling
            self.baseHost = culling
        }
    }
}

/// A host that draws only what can be seen: a draw wholly outside the
/// window, or the scroll viewport clipping it, is dropped (a long list's
/// rows off screen). Under a rotation or scale (whose drawing is moved
/// where the rect doesn't say) everything is drawn.
final class _CullingHost: HostBridge, ControlRasterDrawing {
    let base: HostBridge
    let screen: CGRect
    weak var pass: RenderPass?
    private var transforms = 0
    private var blurMargins: [CGFloat] = []
    /// Draws dropped (tests' and benchmarks').
    nonisolated(unsafe) static var culled = 0

    init(base: HostBridge, screen: CGRect) {
        self.base = base
        self.screen = screen
    }

    private func visible(_ rect: CGRect, margin: CGFloat = 0) -> Bool {
        guard transforms == 0 else { return true }
        let area = pass?.currentClip.map { $0.clipped(to: screen) } ?? screen
        // Outside pixels can contribute to a foreground blur inside a scroll.
        let margin = margin + (blurMargins.last ?? 0)
        let shown = rect.maxX + margin >= area.minX && rect.minX - margin <= area.maxX
            && rect.maxY + margin >= area.minY && rect.minY - margin <= area.maxY
        if !shown { _CullingHost.culled &+= 1 }
        return shown
    }

    var caretPositions: HostCaretPositions? { base.caretPositions }
    var showsTextInput: Bool { base.showsTextInput }
    var hearsKeys: Bool { base.hearsKeys }
    var embedsWebViews: Bool { base.embedsWebViews }
    func endWebView(id: String) { base.endWebView(id: id) }
    func textAdvance(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?) -> Double {
        base.textAdvance(text, fontSize: fontSize, weight: weight, family: family, design: design)
    }
    func textLineHeight(fontSize: Double, weight: Int, family: String?, design: String?) -> Double {
        base.textLineHeight(fontSize: fontSize, weight: weight, family: family, design: design)
    }
    func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize {
        base.measureText(text, fontSize: fontSize, weight: weight, wrapWidth: wrapWidth)
    }
    func textBlocks(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?, wrapWidth: Double) -> [HostTextBlock] {
        base.textBlocks(text, fontSize: fontSize, weight: weight, family: family, design: design, wrapWidth: wrapWidth)
    }
    func measureText(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?, wrapWidth: Double?) -> CGSize {
        base.measureText(text, fontSize: fontSize, weight: weight, family: family, design: design, wrapWidth: wrapWidth)
    }
    func measureText(_ text: String, fontSize: Double, weight: Int, family: String?, wrapWidth: Double?) -> CGSize {
        base.measureText(text, fontSize: fontSize, weight: weight, family: family, wrapWidth: wrapWidth)
    }
    func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus { base.imageInfo(source, isRemote: isRemote) }
    func beginFrame(width: Double, height: Double) { base.beginFrame(width: width, height: height) }
    func fillRect(_ rect: CGRect, cornerRadius: Double, color: HostColor) {
        if visible(rect) { base.fillRect(rect, cornerRadius: cornerRadius, color: color) }
    }
    func strokeRect(_ rect: CGRect, cornerRadius: Double, lineWidth: Double, color: HostColor) {
        if visible(rect, margin: CGFloat(lineWidth)) { base.strokeRect(rect, cornerRadius: cornerRadius, lineWidth: lineWidth, color: color) }
    }
    func fillGradient(_ rect: CGRect, cornerRadius: Double, gradientJSON: String) {
        if visible(rect) { base.fillGradient(rect, cornerRadius: cornerRadius, gradientJSON: gradientJSON) }
    }
    func drawShadow(_ rect: CGRect, cornerRadius: Double, color: HostColor, radius: Double, x: Double, y: Double) {
        if visible(rect, margin: CGFloat(radius * 2 + abs(x) + abs(y))) {
            base.drawShadow(rect, cornerRadius: cornerRadius, color: color, radius: radius, x: x, y: y)
        }
    }
    func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, color: HostColor) {
        if visible(rect) { base.drawText(text, in: rect, fontSize: fontSize, weight: weight, color: color) }
    }
    func drawSymbolOutline(_ name: String, in rect: CGRect, bold: Bool, color: HostColor) -> Bool {
        guard visible(rect) else { return true }
        return (base as? ControlRasterDrawing)?.drawSymbolOutline(name, in: rect, bold: bold, color: color) ?? false
    }
    func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, family: String?, design: String?, color: HostColor) {
        if visible(rect) { base.drawText(text, in: rect, fontSize: fontSize, weight: weight, family: family, design: design, color: color) }
    }
    func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, family: String?, design: String?, color: HostColor, colors: [HostTextColor]) {
        if visible(rect) { base.drawText(text, in: rect, fontSize: fontSize, weight: weight, family: family, design: design, color: color, colors: colors) }
    }
    func drawImage(_ source: String, isRemote: Bool, in dest: CGRect, clip: CGRect, cornerRadius: Double, opacity: Double) {
        if visible(dest) { base.drawImage(source, isRemote: isRemote, in: dest, clip: clip, cornerRadius: cornerRadius, opacity: opacity) }
    }
    func drawImage(_ source: String, isRemote: Bool, in dest: CGRect, clip: CGRect, cornerRadius: Double, opacity: Double, tint: HostColor) {
        if visible(dest) { base.drawImage(source, isRemote: isRemote, in: dest, clip: clip, cornerRadius: cornerRadius, opacity: opacity, tint: tint) }
    }
    func drawPath(_ subpaths: [[CGPoint]], closed: [Bool], fill: HostColor?, stroke: HostColor?, lineWidth: Double) {
        base.drawPath(subpaths, closed: closed, fill: fill, stroke: stroke, lineWidth: lineWidth)
    }
    func drawCapsules(in rect: CGRect, layers: [CapsuleLayer], opacity: Double) -> Bool {
        guard visible(rect) else { return true }
        return (base as? ControlRasterDrawing)?.drawCapsules(in: rect, layers: layers, opacity: opacity) ?? false
    }
    func drawControlText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, design: String?,
                         color: HostColor, background: HostColor?) -> Bool {
        guard visible(rect) else { return true }
        return (base as? ControlRasterDrawing)?.drawControlText(
            text, in: rect, fontSize: fontSize, weight: weight, design: design, color: color, background: background) ?? false
    }
    func drawSymbol(_ name: String, in rect: CGRect, fontSize: Double, color: HostColor, opacity: Double) -> Bool {
        guard visible(rect) else { return true }
        return (base as? ControlRasterDrawing)?.drawSymbol(name, in: rect, fontSize: fontSize,
                                                           color: color, opacity: opacity) ?? false
    }
    func pushClip(_ rect: CGRect, cornerRadius: Double) { base.pushClip(rect, cornerRadius: cornerRadius) }
    func popClip() { base.popClip() }
    func beginBlur(_ radius: Double, in rect: CGRect) -> Bool {
        let spread = 3 * radius
        guard visible(rect, margin: spread), base.beginBlur(radius, in: rect) else { return false }
        blurMargins.append((blurMargins.last ?? 0) + spread)
        return true
    }
    func endBlur() {
        blurMargins.removeLast()
        base.endBlur()
    }
    func blurBackdrop(_ rect: CGRect, cornerRadius: Double, radius: Double) -> Bool {
        visible(rect) && base.blurBackdrop(rect, cornerRadius: cornerRadius, radius: radius)
    }
    func pushTransform(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double) {
        transforms += 1
        base.pushTransform(a, b, c, d, e, f)
    }
    func popTransform() {
        transforms -= 1
        base.popTransform()
    }
    func syncHostViews(_ viewsJSON: String) { base.syncHostViews(viewsJSON) }
    func beginHostViewSync() { base.beginHostViewSync() }
    func syncWebView(id: String, url: String, frame: CGRect) { base.syncWebView(id: id, url: url, frame: frame) }
    func syncNativeControl(id: String, kind: String, value: String, options: [String], frame: CGRect) {
        base.syncNativeControl(id: id, kind: kind, value: value, options: options, frame: frame)
    }
    func registerImage(_ source: String, bytes: [UInt8]) { base.registerImage(source, bytes: bytes) }
    func endHostViewSync() { base.endHostViewSync() }
    func endFrame() { base.endFrame() }
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double) { base.beginTextInput(text, in: rect, fontSize: fontSize) }
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                        secure: Bool, multiline: Bool, monospaced: Bool) {
        base.beginTextInput(text, in: rect, fontSize: fontSize, secure: secure,
                            multiline: multiline, monospaced: monospaced)
    }
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                        secure: Bool, multiline: Bool, monospaced: Bool, drawn: Bool) {
        base.beginTextInput(text, in: rect, fontSize: fontSize, secure: secure,
                            multiline: multiline, monospaced: monospaced, drawn: drawn)
    }
    func setTextSelection(_ text: String, start: Int, end: Int) {
        base.setTextSelection(text, start: start, end: end)
    }
    func endTextInput() { base.endTextInput() }
    func rasterize(_ spec: String) -> [UInt8] { base.rasterize(spec) }
    func drawHostView(id: String, kind: String, value: String, params: [String: String], in rect: CGRect) -> Bool {
        base.drawHostView(id: id, kind: kind, value: value, params: params, in: rect)
    }
    func scheduleRender() { base.scheduleRender() }
    var darkWindowBackground: HostColor? { base.darkWindowBackground }
    func now() -> Double { base.now() }
    func wallClock() -> Double { base.wallClock() }
    func setColorScheme(dark: Bool) { base.setColorScheme(dark: dark) }
    func log(_ message: String) { base.log(message) }
    func openURL(_ url: String) { base.openURL(url) }
    func platformCommand(_ key: String, _ value: String) { base.platformCommand(key, value) }
    func hostValue(_ key: String) -> String? { base.hostValue(key) }
    func captureScreenshot() async -> [UInt8]? { await base.captureScreenshot() }
    func hostRequest(_ key: String, _ value: String) async -> String? { await base.hostRequest(key, value) }
}

/// A host whose drawing is faded by `alpha`: every colour and image drawn
/// through it, the rest passed on as it is.
struct _FadingHost: HostBridge, ControlRasterDrawing {
    let base: HostBridge
    let alpha: Double

    private func fade(_ color: HostColor) -> HostColor {
        var faded = color
        faded.opacity *= alpha
        return faded
    }

    var caretPositions: HostCaretPositions? { base.caretPositions }
    var showsTextInput: Bool { base.showsTextInput }
    var hearsKeys: Bool { base.hearsKeys }
    var embedsWebViews: Bool { base.embedsWebViews }
    func endWebView(id: String) { base.endWebView(id: id) }
    func textAdvance(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?) -> Double {
        base.textAdvance(text, fontSize: fontSize, weight: weight, family: family, design: design)
    }
    func textLineHeight(fontSize: Double, weight: Int, family: String?, design: String?) -> Double {
        base.textLineHeight(fontSize: fontSize, weight: weight, family: family, design: design)
    }
    func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize {
        base.measureText(text, fontSize: fontSize, weight: weight, wrapWidth: wrapWidth)
    }
    func textBlocks(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?, wrapWidth: Double) -> [HostTextBlock] {
        base.textBlocks(text, fontSize: fontSize, weight: weight, family: family, design: design, wrapWidth: wrapWidth)
    }
    func measureText(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?, wrapWidth: Double?) -> CGSize {
        base.measureText(text, fontSize: fontSize, weight: weight, family: family, design: design, wrapWidth: wrapWidth)
    }
    func measureText(_ text: String, fontSize: Double, weight: Int, family: String?, wrapWidth: Double?) -> CGSize {
        base.measureText(text, fontSize: fontSize, weight: weight, family: family, wrapWidth: wrapWidth)
    }
    func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus { base.imageInfo(source, isRemote: isRemote) }
    func beginFrame(width: Double, height: Double) { base.beginFrame(width: width, height: height) }
    func fillRect(_ rect: CGRect, cornerRadius: Double, color: HostColor) {
        base.fillRect(rect, cornerRadius: cornerRadius, color: fade(color))
    }
    func strokeRect(_ rect: CGRect, cornerRadius: Double, lineWidth: Double, color: HostColor) {
        base.strokeRect(rect, cornerRadius: cornerRadius, lineWidth: lineWidth, color: fade(color))
    }
    func fillGradient(_ rect: CGRect, cornerRadius: Double, gradientJSON: String) {
        // (Faded by the draw pass, which has the paint: `GradientPaint.withOpacity`.)
        base.fillGradient(rect, cornerRadius: cornerRadius, gradientJSON: gradientJSON)
    }
    func drawShadow(_ rect: CGRect, cornerRadius: Double, color: HostColor, radius: Double, x: Double, y: Double) {
        base.drawShadow(rect, cornerRadius: cornerRadius, color: fade(color), radius: radius, x: x, y: y)
    }
    func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, color: HostColor) {
        base.drawText(text, in: rect, fontSize: fontSize, weight: weight, color: fade(color))
    }
    func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, family: String?, design: String?, color: HostColor) {
        base.drawText(text, in: rect, fontSize: fontSize, weight: weight, family: family, design: design, color: fade(color))
    }
    func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, family: String?, design: String?, color: HostColor, colors: [HostTextColor]) {
        base.drawText(text, in: rect, fontSize: fontSize, weight: weight, family: family, design: design, color: fade(color),
                      colors: colors.map { HostTextColor(range: $0.range, color: fade($0.color)) })
    }
    func drawImage(_ source: String, isRemote: Bool, in dest: CGRect, clip: CGRect, cornerRadius: Double, opacity: Double) {
        base.drawImage(source, isRemote: isRemote, in: dest, clip: clip, cornerRadius: cornerRadius, opacity: opacity * alpha)
    }
    func drawImage(_ source: String, isRemote: Bool, in dest: CGRect, clip: CGRect, cornerRadius: Double, opacity: Double, tint: HostColor) {
        base.drawImage(source, isRemote: isRemote, in: dest, clip: clip, cornerRadius: cornerRadius, opacity: opacity * alpha, tint: tint)
    }
    func drawPath(_ subpaths: [[CGPoint]], closed: [Bool], fill: HostColor?, stroke: HostColor?, lineWidth: Double) {
        base.drawPath(subpaths, closed: closed, fill: fill.map(fade), stroke: stroke.map(fade), lineWidth: lineWidth)
    }
    func drawSymbolOutline(_ name: String, in rect: CGRect, bold: Bool, color: HostColor) -> Bool {
        (base as? ControlRasterDrawing)?.drawSymbolOutline(name, in: rect, bold: bold, color: fade(color)) ?? false
    }
    func drawCapsules(in rect: CGRect, layers: [CapsuleLayer], opacity: Double) -> Bool {
        (base as? ControlRasterDrawing)?.drawCapsules(in: rect, layers: layers, opacity: opacity * alpha) ?? false
    }
    func drawSymbol(_ name: String, in rect: CGRect, fontSize: Double, color: HostColor, opacity: Double) -> Bool {
        #if os(iOS)
        // Keep inherited opacity separate from the symbol's own fill.
        return (base as? ControlRasterDrawing)?.drawSymbol(name, in: rect, fontSize: fontSize,
                                                           color: color, opacity: opacity * alpha) ?? false
        #else
        (base as? ControlRasterDrawing)?.drawSymbol(name, in: rect, fontSize: fontSize,
                                                   color: fade(color), opacity: opacity) ?? false
        #endif
    }
    func pushClip(_ rect: CGRect, cornerRadius: Double) { base.pushClip(rect, cornerRadius: cornerRadius) }
    func popClip() { base.popClip() }
    func beginBlur(_ radius: Double, in rect: CGRect) -> Bool { base.beginBlur(radius, in: rect) }
    func endBlur() { base.endBlur() }
    func blurBackdrop(_ rect: CGRect, cornerRadius: Double, radius: Double) -> Bool {
        base.blurBackdrop(rect, cornerRadius: cornerRadius, radius: radius)
    }
    func pushTransform(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double) {
        base.pushTransform(a, b, c, d, e, f)
    }
    func popTransform() { base.popTransform() }
    func syncHostViews(_ viewsJSON: String) { base.syncHostViews(viewsJSON) }
    func beginHostViewSync() { base.beginHostViewSync() }
    func syncWebView(id: String, url: String, frame: CGRect) { base.syncWebView(id: id, url: url, frame: frame) }
    func syncNativeControl(id: String, kind: String, value: String, options: [String], frame: CGRect) {
        base.syncNativeControl(id: id, kind: kind, value: value, options: options, frame: frame)
    }
    func registerImage(_ source: String, bytes: [UInt8]) { base.registerImage(source, bytes: bytes) }
    func endHostViewSync() { base.endHostViewSync() }
    func endFrame() { base.endFrame() }
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double) { base.beginTextInput(text, in: rect, fontSize: fontSize) }
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                        secure: Bool, multiline: Bool, monospaced: Bool) {
        base.beginTextInput(text, in: rect, fontSize: fontSize, secure: secure,
                            multiline: multiline, monospaced: monospaced)
    }
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                        secure: Bool, multiline: Bool, monospaced: Bool, drawn: Bool) {
        base.beginTextInput(text, in: rect, fontSize: fontSize, secure: secure,
                            multiline: multiline, monospaced: monospaced, drawn: drawn)
    }
    func setTextSelection(_ text: String, start: Int, end: Int) {
        base.setTextSelection(text, start: start, end: end)
    }
    func endTextInput() { base.endTextInput() }
    func rasterize(_ spec: String) -> [UInt8] { base.rasterize(spec) }
    func drawHostView(id: String, kind: String, value: String, params: [String: String], in rect: CGRect) -> Bool {
        base.drawHostView(id: id, kind: kind, value: value, params: params, in: rect)
    }
    func scheduleRender() { base.scheduleRender() }
    var darkWindowBackground: HostColor? { base.darkWindowBackground }
    func now() -> Double { base.now() }
    func wallClock() -> Double { base.wallClock() }
    func setColorScheme(dark: Bool) { base.setColorScheme(dark: dark) }
    func log(_ message: String) { base.log(message) }
    func openURL(_ url: String) { base.openURL(url) }
    func platformCommand(_ key: String, _ value: String) { base.platformCommand(key, value) }
    func hostValue(_ key: String) -> String? { base.hostValue(key) }
    func captureScreenshot() async -> [UInt8]? { await base.captureScreenshot() }
    func hostRequest(_ key: String, _ value: String) async -> String? { await base.hostRequest(key, value) }
}

package final class Runtime {
    /// Root 0: the app's root (a reactor's, a compiled app's), made once.
    /// Another feature's root, sharing the process (a side module's in the
    /// same runtime), is a `Runtime()` of its own, made current by `run(in:)`.
    package static let primary: Runtime = {
        let runtime = Runtime()
        // What a host outside Isomer's SwiftUI drives it through.
        MainActor.assumeIsolated { IsomerRuntime.connection = runtime }
        return runtime
    }()

    /// The root current here: the root a task belongs to (bound for the
    /// tasks a root's code starts), else the root the running call named
    /// (`run(in:)`), else root 0. With one root, always root 0.
    public static var shared: Runtime { taskRoot ?? callRoot ?? primary }

    /// The root the call running now named (`run(in:)`).
    nonisolated(unsafe) private static var callRoot: Runtime?
    /// The root a task belongs to: the root current when it was started.
    @TaskLocal private static var taskRoot: Runtime?

    /// Runs `body` with `root` current, and the tasks it starts bound to
    /// it: how a host's call into one feature (its frame, its event) reaches
    /// that feature's root.
    package static func run<T>(in root: Runtime, _ body: () throws -> T) rethrows -> T {
        let previous = callRoot
        callRoot = root
        defer { callRoot = previous }
        return try $taskRoot.withValue(root) { try body() }
    }

    /// The renderer bound to this root (`Renderer.bind`, `Renderer.current`).
    var renderer: any TreeRenderer = NullRenderer()
    /// How the renderer is integrated (`Renderer.integrationMode`).
    var integrationMode: IntegrationMode = .app
    /// The navigation the trees are built for changed (`Renderer.navigationChanged`).
    var navigationChanged = false
    /// Whether this root's renderer maps navigation natively
    /// (`Renderer.hostRendersNavigation`): per root, as `navigationChanged`
    /// is, so that binding one root's renderer neither changes what another
    /// root's trees are built for nor hides a change from it.
    var hostRendersNavigation = true
    /// Whether this root's renderer takes a lazy List's rows off screen as
    /// spans (`Renderer.hostRendersRowSpans`).
    var hostRendersRowSpans = false
    /// Whether this root's renderer keeps navigation levels alive
    /// (`Renderer.hostKeepsNavigationLevels`, NavigationLevels.swift).
    var hostKeepsNavigationLevels = false
    /// How many levels under a stack's top it keeps (`TreeRenderer.keptNavigationLevels`).
    var hostKeptNavigationLevels = Runtime.keptNavigationLevels
    // Navigation levels kept under a stack's top (NavigationLevels.swift).
    /// Non-zero while a level kept hidden builds or makes its registrations
    /// again: chrome registrations are not made then.
    var hiddenNavigationLevelDepth = 0
    /// The view about to be built is all a scroll view, a sheet or an overlay
    /// shows, until that view has asked.
    var buildingWholeContent = _WholeContent.no
    /// The hidden levels' places: the last whole frame's, those of the
    /// whole frame being built, and those the appearances were last
    /// reconciled with.
    var hiddenNavigationLevelPaths: Set<String> = []
    var hiddenNavigationLevelPathsBuilding: Set<String> = []
    var reconciledHiddenNavigationLevelPaths: Set<String> = []
    /// The levels kept, by place (a view built again alone in one updates it).
    var navigationLevelRefs: [String: _KeptNavigationLevelRef] = [:]
    /// The levels kept, by stack (its storage key) and level key; and the
    /// stacks a whole frame reached, whose levels stay (the others' go).
    var keptNavigationLevelsByStack: [String: [String: _KeptNavigationLevel]] = [:]
    var keptNavigationStacksTouched: Set<String> = []
    /// Moved on when the caches are reset: every level kept before is built again.
    var navigationLevelsEpoch = 0
    /// The frame being built whole was asked for whole (`setNeedsRender`).
    var navigationLevelsWholeAsked = false
    /// Each level taken as kept also built afresh and compared (the tests).
    public var verifyNavigationLevels = false
    /// The fresh build of that check is under way.
    package internal(set) var verifyingNavigationLevel = false
    /// Levels taken as kept that differed from a fresh build.
    public internal(set) var navigationLevelMismatches = 0
    /// Levels taken as kept, and levels built hidden (the tests' counts).
    package internal(set) var navigationLevelsReused = 0
    package internal(set) var navigationLevelsBuiltHidden = 0
    /// The presentations with an `onDismiss` showing when last built (`_presentationsShown`).
    var presentationsShown = Set<String>()
    /// The root's own edit mode (`_WindowEditMode.shared`), made when first asked for.
    var windowEditMode: AnyObject?
    /// The images handed to this root's host (`IsomerImages.register`).
    var registeredImages = Set<String>()

    public var host: HostBridge?
    var makeRootView: (() -> any View)?
    let storage = StateStorage()

    package init() {
        storage.owner = self
    }
    package var width: Double = 0
    package var height: Double = 0
    // Physical edge insets. Embedded and desktop surfaces default to zero.
    package var surfaceInsets = EdgeInsets()
    private var contentBounds: CGRect {
        CGRect(x: surfaceInsets.leading, y: surfaceInsets.top,
               width: max(0, width - surfaceInsets.horizontal),
               height: max(0, height - surfaceInsets.vertical))
    }
    var tapRegions: [TapRegion] = []
    var scrollRegions: [ScrollRegion] = []
    var sliderRegions: [SliderRegion] = []
    var dragRegions: [DragRegion] = []
    var textFieldRegions: [TextFieldRegion] = []
    var scrollOffsets: [String: CGFloat] = [:]
    /// Host-measured GeometryReader container sizes, keyed by the reader's
    /// ".geo" tree id (component-system renderers report them as events;
    /// see TreeEncoder). Sizes persist across frames; stale ids are inert.
    var geometrySizes: [String: CGSize] = [:]
    /// Where each reader is in the window, as its host reports it (with its
    /// size: "<w>x<h>@<x>,<y>"), for `frame(in: .global)`.
    var geometryOrigins: [String: CGPoint] = [:]

    /// Where a host laid out an app's own shape whose path depends on its
    /// size (not `Path.isProportional`): what it reported on the shape's
    /// ".pathsize" id, "<w>x<h>" in points, kept as sent (the host draws the
    /// path only once one asked in that same size comes back).
    package var pathSizes: [String: (size: CGSize, reported: String)] = [:]
    package let pathCacheLimit = 512

    func recordPathSize(id: String, value: String) {
        let parts = value.split(separator: "x")
        guard parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]), w > 0, h > 0 else { return }
        // Bounded: at the limit, the sizes of shapes no longer in the tree
        // (their ids no longer registered) go; those on screen keep theirs,
        // so none of them is drawn a frame late again.
        if pathSizes[id] == nil, pathSizes.count >= pathCacheLimit {
            pathSizes = pathSizes.filter { treeHandlers[$0.key] != nil }
        }
        pathSizes[id] = (CGSize(width: w, height: h), value)
    }

    /// A geometry reader's report, kept by its id: "<w>x<h>", and where its
    /// host knows it the reader's place in the window, "<w>x<h>@<x>,<y>".
    func recordGeometry(id: String, value: String) {
        let halves = value.split(separator: "@", maxSplits: 1)
        let parts = halves[0].split(separator: "x")
        guard parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]), w > 0, h > 0 else { return }
        geometrySizes[id] = CGSize(width: w, height: h)
        if halves.count == 2 {
            let place = halves[1].split(separator: ",")
            if place.count == 2, let x = Double(place[0]), let y = Double(place[1]) {
                geometryOrigins[id] = CGPoint(x: x, y: y)
            }
        }
    }
    /// `.tabViewStyle` values in effect during the build (innermost last);
    /// TabView.makeNode reads the top (TabContent.swift).
    var tabViewStyleStack: [String] = [] { didSet { reuseContextCache = nil } }
    /// `.pickerStyle` names in effect during the build (innermost last).
    var pickerStyleStack: [String] = [] { didSet { reuseContextCache = nil } }
    /// `.buttonStyle` / `.controlSize` / `.buttonBorderShape` scopes.
    var buttonStyleStack: [ButtonStyleOption] = [] { didSet { reuseContextCache = nil } }
    var controlSizeStack: [ControlSize] = [] { didSet { reuseContextCache = nil } }
    var buttonBorderShapeStack: [ButtonBorderShape] = [] { didSet { reuseContextCache = nil } }
    /// `.multilineTextAlignment` / `.labelStyle` scopes.
    var textAlignmentStack: [TextAlignment] = [] { didSet { reuseContextCache = nil } }
    var labelStyleStack: [LabelStyleOption] = [] { didSet { reuseContextCache = nil } }
    /// `.toggleStyle` scopes (ToggleStyle.swift).
    var toggleStyleStack: [ToggleStyleOption] = [] { didSet { reuseContextCache = nil } }
    /// `.groupBoxStyle` scopes (GroupBox.swift).
    var groupBoxStyleStack: [GroupBoxStyleOption] = [] { didSet { reuseContextCache = nil } }
    /// `.controlGroupStyle` scopes (ControlGroup.swift).
    var controlGroupStyleStack: [ControlGroupStyleOption] = [] { didSet { reuseContextCache = nil } }
    /// What is built is a toolbar item's content: a `ControlGroup` in it is
    /// its controls, each a bar item.
    var buildingBarItems = false
    /// `.tabViewCustomization` bindings in effect during the build.
    var tabCustomizationStack: [Binding<TabViewCustomization>?] = [] { didSet { reuseContextCache = nil } }
    /// Where `@AppStorage` keeps what names no store of its own: the
    /// standard suite, as Apple's (a test gives it a suite of its own).
    package var appStorageDefaults: UserDefaults = .standard
    /// `.navigationSplitViewColumnWidth` hint set while a split-view column
    /// builds; the split view resets it per column and reads it after.
    var columnWidthHint: Double?
    /// Its min and max, when it gave them.
    var columnWidthBounds: (min: Double?, max: Double?)?
    /// Which NavigationSplitView column is building ("sidebar" / "content"),
    /// so a `List(selection:)` inside can report its current selection…
    var splitColumnBuilding: String?
    /// …here.
    var splitSelection: CompactSplit.Selection?
    /// A tap on a List row that was already selected (see `List(selection:)`):
    /// the next split build advances even though the selection is unchanged.
    var splitReselectRequested = false
    // Unbound regular-width splits remember visibility per split, separately
    // from the compact column selected by navigation.
    var hiddenSidebars: Set<String> = []
    var openOverlaySidebars: Set<String> = []
    /// Set while a compact split view builds a column that has a previous
    /// column to go back to: the column's root NavigationStack shows Back.
    var compactSplitBack: (() -> Void)?
    /// `.toolbar(removing: .sidebarToggle)` was applied while a split view's
    /// sidebar column built (consumed by the enclosing split view).
    var sidebarToggleRemoved = false
    /// `.inspectorColumnWidth` seen while an inspector pane's content built.
    var inspectorWidthHint: Double?
    /// Internal TabView selection (used when no `selection:` binding is given).
    var tabSelection: [String: Int] = [:]
    /// Internal DisclosureGroup expansion (when no `isExpanded:` binding given).
    var disclosureExpanded: [String: Bool] = [:]
    /// A toolbar Menu shown as an action sheet, by its item's path, on hosts
    /// that draw no menu of their own in a bar (`_BarItem.menuItems`).
    var barMenuOpen: [String: Bool] = [:]
    /// The toolbar items already reported as dropped (once each).
    var droppedBarItemsReported: Set<String> = []
    /// Effective color scheme for this frame (read by `Color` resolution). Set
    /// each frame from the system preference, overridden by `.preferredColorScheme`.
    public var colorScheme: ColorScheme = .light
    /// Device pixels per point, set by the host (`@Environment(\.displayScale)`).
    public var displayScale: CGFloat = 1 {
        didSet {
            if oldValue != displayScale {
                // Hosts may round text bounds to the display's pixel grid.
                measureCache.removeAll(keepingCapacity: true)
                layoutInputsChanged()
            }
        }
    }
    /// Pictures whose bytes went to the host at their first draw (a host
    /// that does not decode off the main thread; see `Image(_:scale:label:)`).
    var handedImages: Set<String> = []
    /// Pictures' bytes for a host with no image channel of its own (a
    /// reactor's, HotBridge): they ride the tree once, on the first image
    /// node that shows them (param "imageData"), and the host keeps them
    /// by source.
    public var inlineImages: [String: [UInt8]] = [:]
    /// `.preferredColorScheme` seen during this build (nil = follow the
    /// system); navigation levels pass it to hosts so native chrome (title,
    /// status bar) matches the app's own colors.
    public var preferredColorScheme: ColorScheme?
    /// The views whose bodies ask for it, by path (InPlace.swift).
    var schemeChoosers: Set<String> = []
    /// Scene phase reported by the host (`setScenePhase`), exposed to the app
    /// as `@Environment(\.scenePhase)`.
    var scenePhase: ScenePhase = .active
    /// `.onOpenURL` handlers registered during the current build.
    var openURLHandlers: [(URL) -> Void] = []
    /// The Isomer module's `.onShake` handlers registered during the
    /// current build: while there are any, the host listens for shakes.
    var shakeHandlers: [() -> Void] = []
    /// External URLs delivered before handlers were registered (`openURL(external:)`).
    var pendingExternalURLs: [String] = []
    /// The `WindowGroup` title, reported to the host once via `platformCommand`.
    package var windowTitle = ""
    /// Last value sent per platform-command key (modifiers re-send each build;
    /// the host only hears changes).
    package var sentPlatformCommands: [String: String] = [:]
    /// Each text field's selection on both sides of the host, by the field's
    /// place in the tree (TextSelection.swift's FieldSelectionState).
    package var fieldSelections: [String: FieldSelectionState] = [:]

    /// Sends a platform command to the host once per distinct value
    /// (`.platformCommand` in SwiftUIExtensions, the window title, …).
    package func sendPlatformCommand(_ key: String, _ value: String) {
        guard sentPlatformCommands[key] != value else { return }
        sentPlatformCommands[key] = value
        host?.platformCommand(key, value)
    }
    /// System (host) color-scheme preference.
    package var systemColorScheme: ColorScheme = .light

    /// The host reports the system appearance here (each platform bridge maps
    /// its native signal — `prefers-color-scheme` on the web, trait/appearance
    /// changes on native hosts, `uiMode` on Android — to this one entry
    /// point). Re-renders on change; `.preferredColorScheme` still overrides
    /// per frame.
    public func setSystemColorScheme(dark: Bool) {
        let scheme: ColorScheme = dark ? .dark : .light
        guard systemColorScheme != scheme else { return }
        systemColorScheme = scheme
        layoutInputsChanged()
        setNeedsRender()
    }

    /// The system's Reduce Motion setting (`accessibilityReduceMotion`).
    package private(set) var reduceMotion = false

    /// The host reports the setting here when it hears of a change itself
    /// (`prefers-reduced-motion` on the web); the others are asked for it
    /// (`readReduceMotion`). Any view may read it, so all are built again.
    package func setReduceMotion(_ on: Bool) {
        if self === Runtime.primary {
            for scene in KeyedScenes.all.values where scene.root !== self {
                Runtime.run(in: scene.root) { scene.root.setReduceMotion(on) }
            }
        }
        guard reduceMotion != on else { return }
        reduceMotion = on
        resetBuildCache()
        setNeedsRender()
    }

    /// Asks the host for the setting (`hostValue("reduceMotion")`, "1" or
    /// "0"; nil from one that reports it, or can't say): at the start, and
    /// each time the app comes to the front, since it is changed in another
    /// app, the system's Settings.
    func readReduceMotion() {
        guard let value = host?.hostValue("reduceMotion") else { return }
        setReduceMotion(value == "1")
    }

    /// The size classes the host's system reports (`setHostSizeClasses`):
    /// an iPhone held sideways is compact wide however wide it is (874
    /// points on an iPhone 17), as its trait collection says, and a Plus or
    /// Max one regular. Nil where the host says nothing: worked out from the
    /// size then (compact below 700 points wide).
    package var hostHorizontalSizeClass: UserInterfaceSizeClass?
    package var hostVerticalSizeClass: UserInterfaceSizeClass?

    /// Whether the width is compact: the host's horizontal size class, or
    /// the 700-point rule. What split views collapse and inspectors become
    /// sheets by, as `horizontalSizeClass` reads it.
    package var compactWidth: Bool {
        hostHorizontalSizeClass.map { $0 == .compact } ?? (width < 700)
    }

    // On the small regular iPad in portrait the default sidebar shrinks
    // to 296 points. Rebuild only across the width boundary, so rotating
    // within the regular size class does not reuse the old column width.
    var narrowSidebar: Bool { !compactWidth && width < 768 }

    /// The host reports its system's size classes here (Apple's WasmView
    /// from SwiftUI's own environment). A change builds every view afresh,
    /// as SwiftUI's trait change does: a view reused as it was would keep
    /// the size class it was built with.
    public func setHostSizeClasses(horizontal: UserInterfaceSizeClass?, vertical: UserInterfaceSizeClass?) {
        guard horizontal != hostHorizontalSizeClass || vertical != hostVerticalSizeClass else { return }
        hostHorizontalSizeClass = horizontal
        hostVerticalSizeClass = vertical
        resetBuildCache()
        setNeedsRender()
    }
    /// Last scheme reported to the host (to avoid redundant calls).
    var reportedColorScheme: ColorScheme = .light
    /// Last `.preferredColorScheme` reported to the host (nil: none).
    var reportedPreferredColorScheme: ColorScheme?
    /// Implicit-animation interpolation state, keyed by view path + property.
    let animator = Animator()
    /// The transaction animation set by the current `withAnimation` (consumed by
    /// the next build).
    var transactionAnimation: Animation?
    /// Last values observed by `.animation(_:value:)`, keyed by view path.
    var animationValues: [String: any Equatable] = [:]
    /// Previous values observed by `.onChange(of:)`, keyed by view path.
    var onChangeStore: [String: _OnChangeValue] = [:]
    /// Actions queued during the build (e.g. `.onChange`) to run after the
    /// frame, so they may mutate state and trigger a follow-up render.
    var deferredActions: [() -> Void] = []
    /// `.onChange` actions queued by the build in progress: run before its
    /// frame is drawn (`renderFrame`).
    var onChangeActions: [() -> Void] = []
    /// Inside `renderFrame`'s build passes.
    var buildingFrame = false {
        didSet { comparedEnvironments = nil }
    }
    /// The last two environments compared in the frame being built (Reuse.swift).
    var comparedEnvironments: _ComparedEnvironments?
    /// How many were compared, for tests.
    package var environmentsCompared = 0
    /// The tree is being handed to the renderer, which builds a
    /// GeometryReader's content as it encodes it: an `.onChange` queued then
    /// runs after the hand-over, with the frame's other deferred actions.
    var renderingTree = false
    /// `.task(id:)` ids by build path (a change restarts the task).
    var taskIDs: [String: AnyEquatableBox] = [:]
    /// The views on screen of those that appear together, by the place of
    /// them all (AroundViews.swift).
    var appearedParts: [String: Set<String>] = [:]
    /// The latest `ScrollViewProxy.scrollTo`: every ScrollView carries it on
    /// the wire (`scrollTo=<id>|<tick>|<anchor>[|a]`); the host that finds
    /// the `.id` inside itself scrolls there, eased when the request was made
    /// inside `withAnimation` ("a"), at once otherwise, as SwiftUI's proxy
    /// does. The tick makes repeats distinct.
    var pendingScroll: (target: String, anchor: String, tick: Int, animated: Bool)?

    /// A driver about to use a view (drive/driver): the handle its handlers
    /// are named from (`<handle>.tap`), marked on the wire as the scroll
    /// target `revealTarget` until the next, and a scroll request for it, so
    /// the scroll holding it brings it into sight, as a person scrolls to what
    /// they tap. `revealEpoch` changes with it, so encoders flatten again the
    /// subtrees they cached without the mark.
    package var revealHandle: String?
    package private(set) var revealEpoch = 0
    package static let revealTarget = "iso-driver-reveal"

    package func reveal(handler: String) {
        revealHandle = String(handler.prefix { $0 != "." })
        revealEpoch += 1
        pendingScroll = (Self.revealTarget, "auto", (pendingScroll?.tick ?? 0) + 1, true)
        requestFrame()
    }

    // MARK: Shutdown

    /// Tasks the framework started for views (`.task {}` / `.task(id:)`),
    /// keyed so a finished one drops out. Cancelled together on `shutdown()`.
    private var liveTasks: [Int: Task<Void, Never>] = [:]
    private var nextTaskID = 0
    /// Set by `shutdown()`: renders stop, timers are dropped, and new view
    /// tasks are born cancelled.
    public private(set) var isShuttingDown = false

    /// Starts a view task the runtime can cancel on shutdown.
    @discardableResult
    func spawnTask(priority: TaskPriority, _ action: @escaping @Sendable () async -> Void) -> Int {
        nextTaskID += 1
        let id = nextTaskID
        // On the main actor, where the runtime's tables are kept: the action
        // runs as the actor it was written in, and its entry is dropped here
        // after it. (Nonisolated, the closure ran on the global executor, a
        // pool of guest threads in a threaded reactor, and dropped the entry
        // there while the main thread wrote the table: the table's tasks
        // were released twice, and a guest thread trapped destroying one.)
        let task = Task(priority: priority) { @MainActor [weak self] in
            await action()
            self?.liveTasks[id] = nil
        }
        if isShuttingDown { task.cancel() }
        liveTasks[id] = task
        return id
    }

    /// The task each view's `.task` started, by the view's build path.
    private var viewTasks: [String: Int] = [:]

    /// Starts a view's task, cancelling the one it had (its id changed).
    func startViewTask(key: String, priority: TaskPriority, _ action: @escaping @Sendable () async -> Void) {
        if let running = viewTasks[key] { liveTasks[running]?.cancel() }
        viewTasks[key] = spawnTask(priority: priority, action)
    }

    /// Cancels a view's task: the view disappeared. The task stays counted
    /// until it returns (cancellation is cooperative).
    func endViewTask(key: String) {
        if let running = viewTasks.removeValue(forKey: key) { liveTasks[running]?.cancel() }
    }

    /// View tasks still running (suspended at an await, or not yet drained).
    public var pendingTaskCount: Int { liveTasks.count }

    /// Graceful shutdown, driven by the host: cancels every view task so
    /// each unwinds at its next suspension point, and stops rendering. The host keeps draining the job queue until
    /// `pendingTaskCount` is zero (or its deadline passes and it tears the
    /// instance down regardless). A task blocked on a service that never
    /// answers stays pending — that is what the host's deadline is for.
    public func shutdown() {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        for task in liveTasks.values { task.cancel() }
    }
    var needsRender = false
    /// Whether a frame now has anything to do: state has changed, or an
    /// animation or a transition is in motion. A host that
    /// renders after every event or every run of async work asks this first
    /// (a scroll's reports and a timer's wake changed nothing to build).
    public var wantsFrame: Bool {
        needsRender || animator.isAnimating || navTransitionActive
    }
    /// Text sizes the host measured, by what was measured. Kept across
    /// frames (cleared on a resize) and bounded: a label whose text changes
    /// each frame (a clock, a counter) would otherwise grow it for ever.
    var measureCache: [_MeasureKey: CGSize] = [:]
    /// This layout's image statuses (`frameImageInfo`).
    var frameImageStatuses: [_ImageInfoKey: ImageStatus] = [:]

    // Pointer-gesture state (tap vs drag-scroll vs slider disambiguation).
    var pointerIsDown = false
    var pointerStart = CGPoint.zero
    var pointerLast = CGPoint.zero
    var isDragScrolling = false
    var dragScrollPath: String?
    var dragScrollAxis: StackAxis = .vertical
    /// Host-drawn map nodes (kind "map" with an onChange handler): drag pans
    /// and the wheel zooms, routed as "pan:"/"zoom:" commands to the handler.
    var mapRegions: [(id: String, rect: CGRect)] = []
    /// The map node owning the current drag (engaged past the tap slop,
    /// exactly like drag-scrolling, so taps on overlaid controls still fire).
    var mapDragID: String?
    var pressedTap: TapRegion? {
        didSet {
            guard pressHeld, oldValue?.id != pressedTap?.id else { return }
            pressHeld = false
            oldValue?.pressed?(false)
        }
    }
    /// Whether `pressedTap`'s style was told that it is held down.
    private var pressHeld = false
    /// Region whose host press-feedback is currently shown (so it can be released).
    var activePressFeedback: TapRegion?
    var activeSlider: SliderRegion?
    var activeDrag: DragRegion?
    /// The active drag's velocity, for its value's predicted end.
    var dragVelocityTracker = DragGesture.VelocityTracker()
    /// Keep the frame from the press while waiting for the minimum distance
    /// or for a horizontal swipe to establish its direction.
    var pendingDrag: DragRegion?

    // Inertial ("flick") scrolling: a smoothed drag velocity (points/sec) is
    // captured on release and decays over time, so scrolling glides like a
    // native scroll view instead of stopping dead.
    var dragVelocity: CGFloat = 0
    var pointerLastTime: Double = 0
    var scrollVelocity: [String: CGFloat] = [:]
    var flingLastTime: Double = 0

    // Raw distance beyond the edge, in finger coordinates. Compress only
    // for display, so retracing a drag consumes exactly the original pull.
    private struct EdgePull {
        var distance: CGFloat
        var velocity: CGFloat = 0
        var lastTime: Double? // nil while held by the current touch

        // A critically damped return, integrated over the actual frame
        // interval. A dropped frame must not leave the content hanging.
        mutating func step(now: Double) -> Bool {
            guard let lastTime else { return true }
            let t = CGFloat(max(0, now - lastTime))
            self.lastTime = now
            let rate: CGFloat = 16
            let decay = CGFloat(exp(-Double(rate * t)))
            let slope = velocity + rate * distance
            distance = (distance + slope * t) * decay
            velocity = (velocity - rate * slope * t) * decay
            return abs(distance) > 0.1 || abs(velocity) > 1
        }
    }
    private var edgePulls: [String: EdgePull] = [:]
    private var settledDuringLayout: [String] = []

    /// Scrolls the wheel last moved, by path, and when: idle once it has
    /// been still a while.
    var wheelScrolls: [String: Double] = [:]

    /// Edge overscroll distance (logical points) for a native scroller: + pulls
    /// the content down past the top, − pulls it up past the bottom. The host's
    /// EdgeEffect provides the value and its spring-back each frame.
    var overscrollOffsets: [String: CGFloat] = [:]
    /// A `.searchable` registered during the current build (consumed by the
    /// NavigationStack, which renders the search field).
    var pendingSearch: SearchSpec?

    public func nativeOverscroll(path: String, amount: Double) {
        let v = CGFloat(amount)
        if (overscrollOffsets[path] ?? 0) == v { return }
        if v == 0 {
            overscrollOffsets[path] = nil
        } else {
            edgePulls[path] = nil
            overscrollOffsets[path] = v
        }
        setNeedsRender()
    }

    /// Navigation stacks built this frame (innermost/last visible appended
    /// last), so the system back button can pop the right one.
    var navigationStates: [NavigationState] = []
    /// Set during a build while a push/pop transition is animating, so the
    /// render loop keeps stepping it.
    var navTransitionActive = false
    /// Dismiss action for the topmost presentation this frame, if any.
    var topPresentationDismiss: (() -> Void)?

    /// Handle a platform back gesture/button. Dismisses a presented sheet/alert,
    /// else pops the innermost navigation stack. Returns false when there is
    /// nothing to handle (so the host can perform its default back).
    public func handleBackButton() -> Bool {
        if let dismiss = topPresentationDismiss {
            // A page pushed in what is presented goes back to the page
            // before it first, as the sheet's own bar's Back does in SwiftUI:
            // a navigation stack in the topmost presentation's content (its
            // tree path is under the presentation's).
            if let top = pendingPresentations.last {
                let content = top.id + "/sheet-content/"
                for nav in navigationStates.reversed() where !nav.stack.isEmpty && nav.key?.hasPrefix(content) == true {
                    nav.pop()
                    return true
                }
            }
            dismiss()
            return true
        }
        for nav in navigationStates.reversed() where !nav.stack.isEmpty {
            nav.pop()
            return true
        }
        // Nothing pushed: a drawn compact split's column goes back to the
        // column before it, as its bar's Back does (hosts with split views
        // of their own take that Back themselves).
        for nav in navigationStates.reversed() {
            if let back = nav.splitBack {
                back()
                return true
            }
        }
        return false
    }

    // Text-input focus.
    let drawnSelection = DrawnTextSelection()
    var documents: [String: DocumentEditor] = [:]
    /// The fields edited here, on a host with no text field of its own
    /// (FieldEditor.swift), by path; the press selecting in one, and the
    /// last press, for a double click.
    var fieldEditors: [String: FieldEditor] = [:]
    var fieldDrag: (path: String, anchor: Int)?
    var lastFieldPress: (path: String, index: Int, time: Double)?
    private var documentDrag: (field: TextFieldRegion, anchor: Int, previous: Range<Int>?, began: Double)?
    private var selectingDocument = false
    private var mouseDown = false
    private var pagingDocument: DocumentEditor?
    // Decide once at the start, before scrolling can move a document
    // under the pointer. A nil owner means the gesture started outside
    // an editor or at one of its boundaries.
    private var lastWheelTime: Double?
    private var wheelDistance = 0.0
    private weak var wheelDocument: DocumentEditor?
    // Let touch hosts present their system edit menu at the drawn selection.
    // The native input owns the edit actions but has no visible hit target.
    package private(set) var showDocumentMenu = false
    var focusedFieldPath: String? { didSet { if focusedFieldPath != oldValue { focusMoved() } } }
    /// The `.focusable()` views and fields drawn, and which of the views has
    /// the focus (FocusStops.swift).
    var focusStops: [FocusStopRegion] = []
    var focusedStopPath: String? { didSet { if focusedStopPath != oldValue { focusMoved() } } }
    var focusTold: (path: String, set: ((Bool) -> Void)?)?
    var focusWished: [String: Bool] = [:]
    var focusedFieldSet: ((String) -> Void)?
    /// What a drawn field holds since the last frame (FieldEditor.swift).
    var typed: (path: String, text: String, over: String)?
    private var appliedSelections: [String: Int] = [:]

    // Native host-view change handlers, keyed by host-view id.
    var hostViewHandlers: [String: (String) -> Void] = [:]

    /// The web views the host shows itself (`HostBridge.embedsWebViews`) or
    /// has out of sight, each with the presentation it is in, or none. A page
    /// goes on as long as its view does: as long as the view's state is kept
    /// (`dropState`), and its presentation is up.
    var embeddedWebViews: [String: String?] = [:]

    func endWebViews(where isGone: (_ id: String, _ presentation: String?) -> Bool) {
        for (id, presentation) in embeddedWebViews where isGone(id, presentation) {
            embeddedWebViews[id] = nil
            host?.endWebView(id: id)
        }
    }

    // Presentations (sheet/alert/popover) registered during the build pass,
    // drawn screen-wide on top after the root.
    var pendingPresentations: [PendingPresentation] = []

    // Lifecycle bookkeeping: paths on screen last frame -> their
    // onDisappear handlers.
    var aliveLifecycle: [String: (() -> Void)?] = [:]

    @MainActor
    public func installApp<A: App>(_ app: A) {
        // The app's own properties (`@State private var model = Model()`)
        // connected as a view's are, once: its scene's closures hold this
        // copy. Kept by the place "app", outside the views' tree, as long as
        // the app runs (first kept outside a frame's build: `unmanaged`).
        var app = app
        _connectDynamicProperties(of: &app, path: "app", storage: storage, env: EnvironmentValues())
        let scenes = primitiveScenes(app.body, path: "app")
        guard let scene = scenes.first else { return }
        windowTitle = scene.windowTitle
        makeRootView = { scene.makeRootView() }
        sceneRootViews = [:]
        for other in scenes {
            guard let id = other.sceneID, sceneRootViews[id] == nil else { continue }
            sceneRootViews[id] = (other.windowTitle, { other.makeRootView() })
        }
    }

    /// The app's scenes by id (`WindowGroup(id:)`): their window titles and
    /// root views, for a root of their own to show.
    private var sceneRootViews: [String: (title: String, make: () -> any View)] = [:]

    /// What a root shows for the scene `id`: the window group with that id,
    /// else the app's first (the same app again, a scene of its own).
    package func sceneRootView(id: String) -> (title: String, make: () -> any View)? {
        if let scene = sceneRootViews[id] { return scene }
        return makeRootView.map { (windowTitle, $0) }
    }

    /// Host an arbitrary root view (for incremental adoption: embedding a
    /// isomer view inside an existing host app rather than running a whole
    /// `@main App`). See `IsomerHostingController`.
    public func installRootView(_ make: @escaping () -> any View) {
        makeRootView = make
        resetBuildCache()
        // Embedding a isomer view inside someone else's hierarchy is the
        // `.embedded` integration; a whole-window `@main App` leaves the default
        // `.app`. `start` enforces that the bound renderer supports it.
        Renderer.integrationMode = .embedded
        if host != nil { setNeedsRender() }
    }

    @MainActor
    public func start(host: HostBridge, width: Double, height: Double) {
        layoutInputsChanged()
        // A self-drawing renderer (MetalRenderer) owns the whole surface, so it
        // cannot be embedded in a host's view hierarchy; component-system
        // renderers support either mode. Fail loudly on a misconfiguration.
        precondition(
            Renderer.current.supportedModes.contains(Renderer.integrationMode),
            "\(type(of: Renderer.current)) does not support \(Renderer.integrationMode) integration "
                + "(it supports \(Renderer.current.supportedModes.map(\.description).sorted()))")
        self.host = host
        self.width = width
        self.height = height
        readReduceMotion()
        resetBuildCache()
        renderFrame()
    }

    /// After `Renderer.bind` switched component styles, navigation or
    /// list representations: the retained tree and the reusable subtrees, built for the
    /// renderer before, are dropped, so the next frame builds every view for
    /// this one (its handler ids then hold from its first frame on).
    @MainActor
    func forgetTreeIfRendererChanged() {
        guard Renderer.navigationChanged else { return }
        Renderer.navigationChanged = false
        layoutInputsChanged()
        measureCache.removeAll(keepingCapacity: true)
        resetBuildCache()
        retainedTree = nil
    }

    @MainActor
    public func resize(width: Double, height: Double) {
        layoutInputsChanged()
        forgetTreeIfRendererChanged()
        // The size classes come from the size: a resize across them (a host
        // that starts the app before it knows its size, an iPad window made
        // narrow) changes what views build, as SwiftUI's trait change does.
        let compactBefore = compactWidth, landscapeBefore = self.height < self.width
        let narrowBefore = narrowSidebar
        self.width = width
        self.height = height
        measureCache = [:]
        if compactBefore != compactWidth
            || (!Renderer.hostRendersNavigation && !splitViewPaths.isEmpty && narrowBefore != narrowSidebar)
            || (hostVerticalSizeClass == nil && compactWidth && landscapeBefore != (height < width)) {
            // Every view is built afresh: one reused as it was would keep
            // the size class it was built with (the size classes are read
            // from the width, so no view's inputs look changed).
            resetBuildCache()
            setNeedsRender()
            renderFrame()
            return
        }
        // A resize changes only the layout input, not the semantic tree, so
        // skip the rebuild and re-run the renderer on the retained tree. The
        // self-drawing path relays it out + redraws at the new size (and
        // rebuilds any GeometryReader subtree during that layout); a
        // component-system renderer re-serializes the identical tree (the
        // host relays out natively either way). Rebuild only before the first
        // frame, when nothing is retained yet.
        if let tree = retainedTree {
            renderStatsBegin(kind: .relayout)
            renderingTree = true
            Renderer.current.render(tree: tree)
            renderingTree = false
            renderStatsEnd()
            // What the hand-over queued (a reader's `.onChange` at the new
            // size) runs in the next frame.
            if !deferredActions.isEmpty { requestFrame() }
        } else {
            renderFrame()
        }
    }

    /// Asks for a frame that builds the whole tree: for a change the runtime
    /// cannot see per view (a value of the app's own it shows, changed
    /// outside any state). State writes, observed objects and the host's
    /// events on the tree ask through `requestFrame`, and their frames build
    /// only the views they changed (InPlace.swift).
    public func setNeedsRender() {
        wholeFrameRequested = true
        requestFrame()
    }

    /// Ends every animation where it was going and starts none until
    /// `thawAnimations` (a driver's `freeze`, before a picture): the next
    /// frame shows each animated value at its end.
    package func freezeAnimations() {
        animator.freeze()
        setNeedsRender()
    }

    /// Animates again after `freezeAnimations`.
    package func thawAnimations() {
        animator.thaw()
    }

    /// Asks for a frame; what changed is marked where it is.
    package func requestFrame() {
        if !needsRender, !isShuttingDown {
            needsRender = true
            // Within a frame's build passes the frame schedules what is left.
            if !buildingFrame { host?.scheduleRender() }
        }
    }

    /// One build of the app's tree for this frame.
    @MainActor
    private func buildFrameTree(_ makeRootView: () -> any View) -> RenderNode {
        if !partialSettingsChecked {
            partialSettingsChecked = true
            if host?.hostValue("env:ISO_VERIFY_PARTIAL") != nil { verifyPartialFrames = true }
            if host?.hostValue("env:ISO_PARTIAL") == "0" { partialFramesEnabled = false }
        }
        // A value mid-animation moves each frame: the view it is in builds
        // again (the rest are reused). A transform's node is moved where it
        // stands instead when the frame is built in place (InPlace.swift).
        var moved: [String: _AnimatedBox] = [:]
        var movedKeys: [String] = []
        // (Not those of views the last frame left out: stopped with them.)
        animator.suspendAnimationsNotAsked(now: animationTime)
        // (Those `freezeAnimations` ended: shown at their ends now.)
        for key in animator.takeFrozenKeys() { stateDidChange(key: key) }
        for key in animator.animatingKeys {
            // (In the tree built in place: not a presented layer's content.)
            if keepsRebuildSites, let tree = retainedTree, let hash = key.lastIndex(of: "#"),
               let box = animatedBoxes[String(key[..<hash])],
               moved[String(key[..<hash])] != nil || box.node.map({ trail(to: $0, path: String(key[..<hash]), in: tree) != nil }) == true {
                moved[String(key[..<hash])] = box
                movedKeys.append(key)
            } else {
                stateDidChange(key: key)
            }
        }
        if animatedBoxes.count > moved.count { animatedBoxes = moved }
        // The app's own choice in the last whole build holds while its views
        // (a `.preferredColorScheme` among them) are not built again.
        var rootEnv = EnvironmentValues()
        rootEnv.colorScheme = preferredColorScheme ?? systemColorScheme
        rootEnv.scenePhase = scenePhase
        frameLogBegin()
        // Only the views whose state changed, where they stand (InPlace.swift).
        if let tree = retainedTree, let sites = planPartialFrame(rootEnv: rootEnv) {
            let written = dirtyStateKeys.union(movedKeys)
            let lists = verifyPartialFrames ? listWindowState : nil
            beginReuseFrame()
            beginHiddenNavigationLevels(partial: true)
            if buildInPlace(sites, in: tree) {
                moveAnimatedBoxes(Array(moved.keys), in: tree)
                endReuseFrame(partial: true)
                partialFrameCount &+= 1
                currentFrame.kind = .partial
                noteFrameDetail(sites.isEmpty ? "nothing" : sites.map { typeName($0.view) }.joined(separator: ", "))
                frameLogEnd()
                if verifyPartialFrames {
                    // The same changes built whole, to compare with: what the
                    // frame shows is that build's.
                    let partial = _describeTree(tree)
                    dirtyStateKeys.formUnion(written)
                    // From the lists' windows as the frame found them (a page
                    // of new rows is built a few a frame).
                    if let lists { listWindowState = lists }
                    frameLogBegin()
                    frameChangesBuilding = nil
                    let whole = buildWholeFrameTree(makeRootView)
                    let expected = _describeTree(whole)
                    if partial != expected { notePartialMismatch(whole: expected, partial: partial, sites: sites) }
                    return whole
                }
                transactionAnimation = nil
                return tree
            }
            frameLog?.inPlace = []
            // Built whole after all, with the same changes.
            dirtyStateKeys.formUnion(buildDirtyKeys)
            buildDirtyKeys = []
        }
        // Built whole: the animating transforms' views are built again.
        dirtyStateKeys.formUnion(movedKeys)
        currentFrame.kind = .whole
        frameChangesBuilding = nil
        return buildWholeFrameTree(makeRootView)
    }

    /// The whole tree, from the root down (views unchanged reused).
    ///
    /// The app's own scheme (`.preferredColorScheme`) is the whole window's,
    /// as in SwiftUI: the views around the one that asks for it read it in
    /// their environment too. Only the build finds it, so a build starts from
    /// the last one's, and one that finds another is made again in it (once:
    /// a choice made from the scheme itself could go back and forth).
    @MainActor
    private func buildWholeFrameTree(_ makeRootView: () -> any View) -> RenderNode {
        let transaction = transactionAnimation
        let scheme = preferredColorScheme ?? systemColorScheme
        let root = buildWholeFrameTree(makeRootView, in: scheme)
        let settled = preferredColorScheme ?? systemColorScheme
        guard settled != scheme else { return root }
        transactionAnimation = transaction
        // The hidden navigation levels too.
        wholeFrameRequested = true
        frameLogBegin()
        return buildWholeFrameTree(makeRootView, in: settled)
    }

    /// One build of the whole tree, its root in `scheme`.
    @MainActor
    private func buildWholeFrameTree(_ makeRootView: () -> any View, in scheme: ColorScheme) -> RenderNode {
        navigationLevelsWholeAsked = wholeFrameRequested
        wholeFrameRequested = false
        beginHiddenNavigationLevels(partial: false)
        defer { navigationLevelsWholeAsked = false }
        // Per-build registrations reset so they don't accumulate.
        pendingPresentations = []
        openURLHandlers = []
        shakeHandlers = []
        navigationStates = []
        pendingSearch = nil
        navTransitionActive = false
        // `.preferredColorScheme` may choose another during the build below.
        colorScheme = scheme
        preferredColorScheme = nil
        schemeChoosers = []
        var rootEnv = EnvironmentValues()
        rootEnv.animation = transactionAnimation
        rootEnv.colorScheme = colorScheme
        rootEnv.scenePhase = scenePhase
        lastRootEnv = rootEnv
        lastCompactWidth = compactWidth
        var ctx = BuildContext(path: "root", env: rootEnv, storage: storage)
        volatileOwnersBuilding = []
        beginReuseFrame()
        defer { endReuseFrame() }
        recordingStateOwners = true
        // The states the root view's making reads (an app's own, given to
        // its root view by its scene) are read by the app, which has no
        // view to build again alone: a change to one builds the frame
        // whole.
        stateReadStack.append([])
        let rootView = makeRootView()
        noteStateReads(path: "app", stateReadStack.removeLast())
        let root = buildColumn(of: rootView, ctx: &ctx)
        recordingStateOwners = false
        // The views it no longer reached lose their state (State.swift).
        dropStateOfViewsGone()
        volatileOwners = volatileOwnersBuilding
        treeVolatile = false
        // The tree a later pass of this frame builds in place into.
        retainedTree = root
        frameLogEnd()
        // The transaction only applies to the build it triggered.
        transactionAnimation = nil
        return root
    }

    func layoutContext() -> LayoutContext {
        var ctx = LayoutContext(
            measureText: { [weak self] text, font, wrapWidth in
                self?.cachedMeasure(text: text, font: font, wrapWidth: wrapWidth) ?? .zero
            },
            imageInfo: { [weak self] source, isRemote in
                self?.frameImageInfo(source, isRemote: isRemote) ?? .loading
            }
        )
        ctx.lineHeight = { [weak self] font in
            self?.host?.textLineHeight(fontSize: font.size, weight: font.weight.value, family: font.family,
                                       design: font.hostDesign) ?? font.size * 1.3
        }
        ctx.usesDrawnSymbols = true
        if let sizes = host as? SymbolMeasuring {
            ctx.symbolSize = { sizes.symbolSize($0, fontSize: $1) }
        }
        if let outlines = host as? SymbolOutlining {
            ctx.outlinesSymbol = { outlines.symbolOutline($0) != nil }
        }
        ctx.inputs = layoutInputsEpoch
        return ctx
    }

    /// Moved on whenever what layout reads besides the tree may have changed
    /// (the window's size, the scheme, a new host): the layout kept on the
    /// nodes from earlier frames is not reused across it (Layout.swift).
    func layoutInputsChanged() {
        layoutInputsEpoch &+= 1
    }

    /// An image's status as the host has it, asked once a layout: layout
    /// measures a node again under each container that places it, each a
    /// call into the host (across the bridge in a reactor). Within one
    /// layout the answer stands; `layoutTree` starts each afresh (and the
    /// drawing asks once a pass, `RenderPass.imageInfo`).
    func frameImageInfo(_ source: String, isRemote: Bool) -> ImageStatus {
        let key = _ImageInfoKey(source: source, isRemote: isRemote)
        if let known = frameImageStatuses[key] { return known }
        let status = host?.imageInfo(source, isRemote: isRemote) ?? .loading
        frameImageStatuses[key] = status
        return status
    }

    /// Monotonic time of the current frame (seconds); read by animations.
    var animationTime: Double = 0

    /// Event handlers registered by the tree serializer for the bound
    /// component-system renderer, keyed by node id (see Renderer.swift).
    var treeHandlers: [String: (String) -> Void] = [:]
    /// Set by a field's key handler when an `.onKeyPress` action took the
    /// key (read back by `keyPressEvent`).
    var keyPressHandled = false
    /// The view whose host said that it has the focus, and where to say that
    /// it no longer does, once it has left the tree (a host needn't know).
    package var hostFocus: (id: String, set: (Bool) -> Void)?

    /// Node ids whose onAppear already fired under a component-system renderer.
    var treeAppearedIDs: Set<String> = []

    /// The last semantic tree `renderFrame` built. The build (running the
    /// app's `body` closures) is size-independent — no view reads the
    /// container size at build time, and `GeometryReader` builds its content
    /// at *layout* time (see Layout.swift). So a pure resize can reuse this
    /// tree and re-run only the renderer (for the self-drawing path: layout +
    /// draw, which re-invokes any GeometryReader build at the new size)
    /// instead of rebuilding the whole hierarchy. Refreshed every frame. A
    /// driver reads the screen from it (drive/driver), in any host.
    package internal(set) var retainedTree: RenderNode?
    /// Each frame handed to the renderer from `renderFrame`, counted: an
    /// encoder that encoded the frame before this one can work from its
    /// changes (`frameChanges`) instead of the whole tree.
    package internal(set) var frameSerial = 0
    /// What layout reads besides the tree, by epoch (`layoutInputsChanged`).
    var layoutInputsEpoch = 0
    /// What this frame changed in last frame's tree, when it was built in
    /// place (InPlace.swift): the nodes put in for others, and the nodes
    /// changed where they stand (an animated value moved). Nil when the
    /// frame was built whole, or anything else could have changed (the
    /// tree as a whole is to be encoded then).
    package internal(set) var frameChanges: [_TreeChange]?
    /// The changes of the frame being built (its passes').
    var frameChangesBuilding: [_TreeChange]? = []

    // Subtree reuse (Reuse.swift).
    /// Bumped by every build that reads or registers runtime state; a view
    /// whose build saw it move is not reused.
    var buildVolatility = 0
    /// State written since the last build ("<view path>#<property>").
    var dirtyStateKeys: Set<String> = []
    /// The state written before the build in progress started.
    var buildDirtyKeys: Set<String> = []
    /// Reusable subtrees by view path.
    var buildCache: [String: _BuildCacheEntry] = [:]
    var buildCacheTouched: Set<String> = []
    var buildCacheInnerStack: [[String]] = []
    /// The per-frame registrations made while each composite in progress
    /// builds (Reuse.swift, `registerFrameEffect`).
    var buildEffectStack: [[_FrameEffect]] = []
    /// The split views built (on hosts with native navigation), by path:
    /// a re-tap of a sidebar's selected row marks them changed.
    var splitViewPaths: Set<String> = []
    /// `listHoldsScrollTarget`'s answers, by list.
    var scrollTargetMemo: [String: (tick: Int, rows: Int?, holds: Bool)] = [:]
    /// Off: every view rebuilds every frame (for comparison and bisecting).
    public var subtreeReuseEnabled = true
    // Building views again alone (InPlace.swift).
    /// The composite views' last builds, by path.
    var rebuildSites: [String: _RebuildSite] = [:]
    /// Which views' builds read each `@State` (InPlace.swift): its keys, the
    /// state each composite's last build read, the reads of the builds in
    /// progress, and the states read where no view's build was running.
    var stateKeys: Set<String> = []
    /// The states' locations made (State.swift), one per view and property
    /// for as long as the view lives: a count the tests read, which a view's
    /// value made again (its parent's body evaluated) must not move.
    package internal(set) var stateLocationsMade = 0
    /// The views keeping state now, and the states kept: what the tests
    /// read to see that state goes with its views.
    package var stateOwnerCount: Int { storage.types.count }
    package var keptStateCount: Int { storage.locations.count }
    /// How many places and views the last whole build was asked about as it
    /// dropped the state of views gone (tests).
    package var ownersAsked = 0
    var stateReaders: [String: Set<String>] = [:]
    var compositeStateReads: [String: Set<String>] = [:]
    var stateReadStack: [[String]] = []
    var keysReadOutsideBuild: Set<String> = []
    var geometryBuildDepth = 0
    // A view's state lasting as long as the view (State.swift).
    /// The frame's build is under way: the views whose state it connects
    /// are in the tree (not a layout's geometry content, drawn chrome).
    var recordingStateOwners = false
    /// The views keeping state that this frame's builds reached, and those
    /// reached while each composite in progress builds (kept with its cache
    /// entry, `_BuildCacheEntry.owners`).
    var liveStateOwners: Set<String> = []
    var stateOwnerStack: [[String]] = []
    /// The places whose views keep their state this frame though not built
    /// (`keepState(under:)`), and the lists whose rows do (`keepStateOfRows`).
    var keptStatePrefixes: Set<String> = []
    var keptStateLists: Set<String> = []
    /// Off: a frame always builds the tree from its root.
    public var partialFramesEnabled = true
    /// Each partial frame followed by a whole build compared with it.
    public var verifyPartialFrames = false
    /// Partial frames built, and those found to differ from a whole build.
    public internal(set) var partialFrameCount = 0
    public internal(set) var partialMismatches = 0
    /// The tree's builds are not known view by view (none built whole since
    /// the reuse state was reset): the next frame is built whole.
    var treeVolatile = true
    /// The composite views whose own builds read or registered runtime state
    /// (a control reading its binding, an `@AppStorage`, a value animating):
    /// built again, each alone, every frame (InPlace.swift). "root" when such
    /// a build was in no composite but the root.
    var volatileOwners: Set<String> = []
    /// The same, for the build in progress, and the composites being built,
    /// innermost last (whose build a volatile one is in).
    var volatileOwnersBuilding: Set<String> = []
    /// The transforms animating, by the path of the modifier setting each.
    var animatedBoxes: [String: _AnimatedBox] = [:]
    /// The trails to sites' nodes found this frame (InPlace.swift).
    var trailMemo: [ObjectIdentifier: (node: RenderNode, trail: [RenderNode])] = [:]
    weak var trailMemoRoot: RenderNode?
    var compositePathStack: [String] = []
    /// `setNeedsRender` asked for the next frame to be built whole.
    var wholeFrameRequested = true
    /// The root environment of the last whole build.
    var lastRootEnv: EnvironmentValues?
    var lastCompactWidth = false
    var partialSettingsChecked = false
    /// How many sites were kept after the last pruning of those gone.
    var rebuildSitesKept = 0
    /// Lazy List rows (Reuse.swift): what each list's host last showed, the
    /// rows built for it, and the app views found to be several rows.
    var listVisibleRows: [String: ClosedRange<Int>] = [:]
    var listBuiltRows: [String: [ClosedRange<Int>]] = [:]
    /// The rows (build paths) each list built last frame.
    var listBuiltPaths: [String: Set<String>] = [:]
    /// The lazy lists in the tree this frame (built or reused): a list a
    /// whole frame left out (a stack's level under the one shown, a tab
    /// not selected) no longer has the rows it built.
    var lazyListsInTree: Set<String> = []
    /// Each lazy List row's place (its build path -> the list and its index),
    /// for which rows are on screen.
    var listRowIndex: [String: (list: String, index: Int)] = [:]
    /// Each `onScrollGeometryChange`'s last transformed value, by its path.
    var scrollGeometryValues: [String: Any] = [:]
    /// Each `onScrollPhaseChange`'s last phase, and the last geometry its
    /// scroll reported (for a host that sends the phase alone), by its path.
    var scrollPhases: [String: ScrollPhase] = [:]
    var scrollPhaseGeometries: [String: ScrollGeometry] = [:]
    /// Lists anchored at their bottom (a chat), by path: built from their end.
    var listsAnchoredAtBottom: Set<String> = []
    var listRowCounts: [String: Int] = [:]
    /// Each list's rows as last built (their build paths), the row at the
    /// top of what its host last showed, and how many times its rows were
    /// replaced wholesale (another conversation in the same pane): the
    /// window follows that row, and starts afresh when it is gone.
    var listRowPaths: [String: [String]] = [:]
    /// The lists two of whose rows share a place (`ForEach` ids repeated):
    /// their rows off screen go one by one, never as spans, whose rows a
    /// host keys on their places alone.
    var listsWithRepeatedRows: Set<String> = []
    var listVisibleAnchor: [String: String] = [:]
    public internal(set) var listEpochs: [String: Int] = [:]
    var multiRowViewPaths: Set<String> = []
    /// The views in stacks and the like that came to no view or to several:
    /// such a view has no site (InPlace.swift), and a change it observes
    /// still counts. Out again as it comes to one view, and with its state
    /// as it goes (`dropState`).
    package internal(set) var severalViewPaths: Set<String> = []
    /// The rows of a List's `ForEach` that turned out to hold a disclosure
    /// group, by their places: looked into as the rows are collected, so the
    /// group's rows are counted among the list's (how many it has, and which
    /// of them the host shows).
    var outlineRowPaths: Set<String> = []
    /// How many disclosure groups the lists have met (a row being built
    /// tells by it whether it held one), and the list being built.
    var outlineGroupsMet = 0
    var listBuilding: String?
    /// Which tags the list being built can choose a row by: those of its
    /// selection's type (nil: it has no selection). And, while a row of a
    /// `ForEach` is found or built, that element's id if it is one.
    var listAcceptsTag: ((AnyHashable) -> Bool)?
    var rowTagAround: AnyHashable?
    var listCells: [String: _ListCell] = [:]
    /// Per list, the row that last held each `.id` (for scroll requests).
    var listRowTargets: [String: [String: String]] = [:]
    /// The scroll request lists last built toward, and for how many frames.
    var scrollRequestSeen: (tick: Int, frames: Int) = (-1, 0)
    var listCellsTouched: Set<String> = []
    /// The context stacks' tops as last described (nil once one changes).
    var reuseContextCache: String?
    /// Subtrees handed back unbuilt so far (a counter for tests and probes).
    public internal(set) var reusedSubtrees = 0
    /// The frame log (FrameLog.swift), when the host asked for one.
    var frameLog: _FrameLog?
    var frameLogChecked = false
    /// The render log (FrameLog.swift) and the frame counts it reads, kept
    /// with it off too: what the last frame did, the frames handed to the
    /// renderer, those built whole, and the composite views built.
    package var renderLogEnabled = false
    package var renderLogChecked = false
    var currentFrame = FrameStats()
    package internal(set) var frameStats = FrameStats()
    package internal(set) var renderedFrameCount = 0
    package internal(set) var wholeFrameCount = 0
    var compositeBuildCount = 0
    var frameBuildsAtStart = 0
    var frameStartedAt = 0.0
    var frameRenderStartedAt = 0.0
    /// The host's events since the last frame, by kind (the render log's).
    var frameRequests: [String: Int] = [:]

    @MainActor
    public func renderFrame() {
        guard !isShuttingDown else { return }
        needsRender = false
        guard let host, let makeRootView else { return }
        animationTime = host.now()

        // One uniform frame for every renderer: build the canonical tree,
        // hand it to the bound renderer, run the frame postlude. The core
        // neither knows nor asks what kind of renderer is bound.
        //
        stepFling(now: animationTime)

        // The `.onChange` actions a build queues run before its frame is
        // drawn, and the state they set is built into the same frame, as
        // SwiftUI does: a frame of the old state in between was seen (a
        // thread flashing empty as its rows came in). A few passes at most;
        // what is still queued then runs after the frame, as other deferred
        // work does.
        forgetTreeIfRendererChanged()
        buildingFrame = true
        renderStatsBegin(kind: .whole)
        frameChangesBuilding = retainedTree == nil ? nil : []
        var root = buildFrameTree(makeRootView)
        var passes = 1
        while !onChangeActions.isEmpty && passes < 4 {
            let wanted = needsRender
            needsRender = false
            let actions = onChangeActions
            onChangeActions = []
            for action in actions { action() }
            comparedEnvironments = nil
            let changed = needsRender
            needsRender = wanted
            guard changed else { break }
            root = buildFrameTree(makeRootView)
            passes += 1
        }
        buildingFrame = false
        deferredActions.insert(contentsOf: onChangeActions, at: 0)
        onChangeActions = []
        if needsRender { host.scheduleRender() }
        // Retain the freshly built tree so a subsequent resize can re-layout
        // it without re-running these `body` closures.
        retainedTree = root
        // Tell the host about the resolved scheme (set during the build by
        // `.preferredColorScheme`) when it changes.
        if colorScheme != reportedColorScheme {
            reportedColorScheme = colorScheme
            host.setColorScheme(dark: colorScheme == .dark)
        }
        // And the app's own override apart from it (platform command
        // "preferredColorScheme": "light", "dark", or "" for none), so a head
        // that applies it to its window can tell an override from the system's
        // scheme and let go of it when the app does.
        if preferredColorScheme != reportedPreferredColorScheme {
            reportedPreferredColorScheme = preferredColorScheme
            host.platformCommand("preferredColorScheme", _schemeParam())
        }

        frameChanges = frameChangesBuilding
        frameChangesBuilding = nil
        frameSerial &+= 1
        renderStatsRenderBegins()
        renderingTree = true
        Renderer.current.render(tree: root)
        renderingTree = false
        // A level hidden or shown again by this frame (NavigationLevels.swift).
        reconcileHiddenNavigationLevels()
        renderStatsEnd()

        syncWindowTitle()
        dispatchExternalURLs()
        syncShakeListening()
        // Run actions queued during the build (`.onChange`, delivered URLs);
        // they may mutate state, so render again to reflect it.
        if !deferredActions.isEmpty {
            let actions = deferredActions
            deferredActions = []
            for action in actions { action() }
            requestFrame()
        }
        // Keep frames coming while a transition or implicit animation is in
        // motion — every host pumps `scheduleRender` back into `renderFrame`.
        if animator.isAnimating || navTransitionActive {
            host.scheduleRender()
        }
    }

    /// Lays the frame's tree out as the self-drawing renderer draws it: its
    /// semantic chrome host views (nav and tab bars, toggles, pickers,
    /// search, media, images) replaced by their drawn implementations, then
    /// measured and placed, every node's `frame` in the window's points. The
    /// GPU renderer draws from it (`drawTree`); the headless head keeps it,
    /// for tests to read (IsomerLayoutServer). Return the laid-out root and
    /// geometry reports to run once the frame is done.
    @MainActor
    package func layoutTree(root source: RenderNode) -> (RenderNode, [() -> Void]) {
        frameImageStatuses.removeAll(keepingCapacity: true)
        let root = expandedDrawingRoot(source)
        var layoutCtx = layoutContext()
        let bounds = contentBounds
        let screen = CGRect(x: 0, y: 0, width: width, height: height)
        if bounds != screen { layoutCtx.margins = SurfaceMargins(safe: bounds, screen: screen) }
        let proposal = ProposedSize(width: bounds.width, height: bounds.height)
        let size = measure(root, proposal: proposal, ctx: layoutCtx)
        let frame = alignedRect(size: size, container: bounds, alignment: .center)
        place(root, in: frame, ctx: layoutCtx)
        var reports: [() -> Void] = []
        // (A subtree as it was, which had none, isn't walked again.)
        func collect(_ node: RenderNode) -> Bool {
            if node.reportsCheckedAt == node.contentEpoch, !node.hasReports { return false }
            var found = false
            if let report = node.layoutReport {
                let laid = node.frame
                reports.append { report(laid) }
                found = true
            }
            if case .geometryReader = node.kind { found = true }
            // A background reader measures its parent without affecting
            // layout. Collect its report even when the layer is hidden.
            for child in node.background where collect(child) { found = true }
            for child in node.children where collect(child) { found = true }
            for child in node.overlay where collect(child) { found = true }
            for child in node.mask where collect(child) { found = true }
            node.hasReports = found
            node.reportsCheckedAt = node.contentEpoch
            return found
        }
        _ = collect(root)
        return (root, reports)
    }

    /// The presented layers (sheets, alerts, menus) over the window, each
    /// laid out fully presented, as `drawTree` lays them out once their
    /// transition is over: the headless head's, which draws no transition.
    @MainActor
    package func layoutPresentations() -> [RenderNode] {
        frameImageStatuses.removeAll(keepingCapacity: true)
        let layoutCtx = layoutContext()
        let screen = CGRect(x: 0, y: 0, width: width, height: height)
        return pendingPresentations.map { presentation in
            let overlay = buildPresentationNode(presentation, screen: screen.size, progress: 1)
            expandDrawnChrome(overlay)
            _ = measure(overlay, proposal: ProposedSize(width: width, height: height), ctx: layoutCtx)
            place(overlay, in: screen, ctx: layoutCtx)
            return overlay
        }
    }

    /// Lay the tree out and draw it through the platform `HostBridge`'s
    /// draw-command surface — the self-drawing renderer's path
    /// (MetalRenderer). Also reconciles native host views, hit-test
    /// regions, lifecycle, and continued-animation scheduling.
    @MainActor
    public func drawTree(root source: RenderNode) {
        guard let host else { return }
        // Resolved here too, since a feature's tree comes with no build of the
        // app's: the drawn chrome and window background must match the scheme
        // the feature resolved its colors in (`setSystemColorScheme`). An app
        // built here may have chosen its own (`.preferredColorScheme`).
        colorScheme = preferredColorScheme ?? systemColorScheme
        let (root, reports) = layoutTree(root: source)
        defer { withExtendedLifetime(root) { for report in reports { report() } } }
        let layoutCtx = layoutContext()
        let screen = CGRect(x: 0, y: 0, width: width, height: height)

        let pass = RenderPass(host: host, screen: CGRect(x: 0, y: 0, width: width, height: height))
        pass.symbolSize = layoutCtx.symbolSize
        host.beginFrame(width: width, height: height)
        // Scheme-aware window background behind everything.
        host.fillRect(
            CGRect(x: 0, y: 0, width: width, height: height),
            cornerRadius: 0,
            color: Color.windowBackground
        )
        if contentBounds != screen { pass.margins = SurfaceMargins(safe: contentBounds, screen: screen) }
        draw(root, pass: pass)
        pass.margins = nil

        // The background's native overlays (recycler lists, native scrollers,
        // navigation/tab bars) float above the GL surface, so a presentation's
        // GL-drawn scrim + panel can't cover them. Record the boundary between
        // background and presentation native views so the background ones are
        // dropped from the native sync while a sheet/alert is up (only the
        // presentation's own native views stay, above the scrim).
        var bgHostViews = 0
        var firstModalField = 0
        var finishedDismissal: (() -> Void)?
        defer { finishedDismissal?() }
        sheetTarget = nil

        // Presentations on top: each fills the screen (scrim + panel),
        // animating in with an eased present progress.
        var livePresentations = Set<String>()
        // Where each one's host views begin in the pass.
        var presentedHostViews: [(start: Int, id: String)] = []
        // Index-based: drawn chrome inside a layer (a picker's pop-up list in
        // a sheet) appends its own presentation while this runs, and it must
        // be drawn in the same frame, above the layer that opened it.
        var index = 0
        while index < pendingPresentations.count {
            let presentation = pendingPresentations[index]
            index += 1
            livePresentations.insert(presentation.id)
            // Only the front presentation receives input. A tap shield
            // alone can't stop drags, wheel input or underlying sliders.
            bgHostViews = pass.hostViews.count
            presentedHostViews.append((bgHostViews, presentation.id))
            // A native input sits above the GPU surface. End editing
            // under a modal panel, but preserve focus for a popup menu.
            switch presentation.style {
            case .sheet, .cover, .alert: firstModalField = pass.textFieldRegions.count
            case .popover, .request: break
            }
            pass.cover()
            pass.selectableText.removeAll(keepingCapacity: true)
            var progress = presentationProgress(id: presentation.id)
            if progress < 1 { pass.wantsContinuousRender = true }
            if sheetPull?.id == presentation.id {
                if presentation.content.presentationDismissDisabled {
                    sheetPull = nil
                } else if let pull = sheetPull {
                    let amount = pull.offset(at: animationTime)
                    progress = min(progress, max(0, 1 - amount / max(1, height)))
                    if let start = pull.released {
                        if animationTime - start >= SheetPull.duration {
                            if pull.dismiss { finishedDismissal = presentation.dismiss }
                            sheetPull = nil
                        } else {
                            pass.wantsContinuousRender = true
                        }
                    }
                }
            }
            var panel: RenderNode?
            let overlay = buildPresentationNode(
                presentation, screen: CGSize(width: width, height: height), progress: progress
            ) { panel = $0 }
            expandDrawnChrome(overlay)
            _ = measure(overlay, proposal: ProposedSize(width: width, height: height), ctx: layoutCtx)
            place(overlay, in: screen, ctx: layoutCtx)
            draw(overlay, pass: pass)
            sheetTarget = nil
            if let panel, !presentation.content.presentationDismissDisabled {
                sheetTarget = (presentation.id, panel.frame)
            }
        }
        if sheetPull?.id != sheetTarget?.id { sheetPull = nil }
        topPresentationDismiss = pendingPresentations.last?.dismiss
        presentationStart = presentationStart.filter { livePresentations.contains($0.key) }
        let hasPresentation = !pendingPresentations.isEmpty

        // Drawn press feedback (self-drawing renderers) sits above all content.
        drawPressFeedback(pass)
        drawFocusRing(pass.focusStops)
        // Metal closes the drawing pass before native overlay reconciliation.
        drawnSelection.draw(pass.selectableText, in: CGRect(x: 0, y: 0, width: width, height: height), host: host)

        // Reconcile native host views (Picker, DatePicker, representables).
        // Behind a presentation, the background's host views are occluded.
        // Views the renderer drew inline (SwiftMap scenes) keep their
        // handlers but stay out of the sync — a materialized native overlay
        // would sit over (and swallow pointer events over) the drawn content.
        hostViewHandlers = [:]
        var hostViewJSON: [String] = []
        for (index, (spec, frame)) in pass.hostViews.enumerated() {
            if let onChange = spec.onChange {
                hostViewHandlers[spec.id] = onChange
            }
            if hasPresentation && index < bgHostViews { continue }
            if pass.hostDrawnViewIDs.contains(spec.id) { continue }
            hostViewJSON.append(hostViewEntryJSON(spec, frame: frame))
        }
        host.syncHostViews("[" + hostViewJSON.joined(separator: ",") + "]")

        // Structured native host-view reconcile for hosts (Windows) that back
        // WebView/Picker/Menu/DatePicker with real native child windows. No-op on
        // hosts that handle these via the JSON above.
        host.beginHostViewSync()
        for (index, (spec, frame)) in pass.hostViews.enumerated() {
            if hasPresentation && index < bgHostViews { continue }
            switch spec.kind {
            case "webview":
                host.syncWebView(id: spec.id, url: spec.value, frame: frame)
                if host.embedsWebViews {
                    embeddedWebViews[spec.id] = .some(presentedHostViews.last { $0.start <= index }?.id)
                }
            case "picker", "menu", "datepicker":
                host.syncNativeControl(
                    id: spec.id, kind: spec.kind, value: spec.value,
                    options: spec.options, frame: frame)
            default:
                // App-defined native controls (WindowsViewRepresentable "win:…",
                // LinuxViewRepresentable "linux:…").
                if spec.kind.hasPrefix("win:") || spec.kind.hasPrefix("linux:") {
                    host.syncNativeControl(
                        id: spec.id, kind: spec.kind, value: spec.value,
                        options: spec.options, frame: frame)
                }
            }
        }
        host.endHostViewSync()
        endWebViews { _, presentation in presentation.map { !livePresentations.contains($0) } ?? false }

        host.endFrame()
        tapRegions = pass.tapRegions
        scrollRegions = pass.scrollRegions
        // A removed or hidden scroller never draws the end of its fade.
        for (path, last) in indicatorActivity where animationTime - last >= 0.65 {
            indicatorActivity[path] = nil
        }
        sliderRegions = pass.sliderRegions
        dragRegions = pass.dragRegions
        textFieldRegions = pass.textFieldRegions
        typed = nil
        focusStops = pass.focusStops
        if !fieldEditors.isEmpty {
            fieldEditors = fieldEditors.filter { key, _ in textFieldRegions.contains { $0.path == key } }
        }
        if !documents.isEmpty {
            documents = documents.filter { key, _ in textFieldRegions.contains { $0.path == key && $0.document != nil } }
        }
        // Host-drawn map nodes take drag-pan and wheel-zoom (see
        // pointerEvent/wheelEvent); commands reach the view's camera binding
        // through its onChange handler.
        mapRegions = pass.hostViews.compactMap { spec, frame in
            spec.kind == "map" && spec.onChange != nil && !pass.coveredViews.contains(spec.id) ? (id: spec.id, rect: frame) : nil
        }

        // Phase callbacks need the new viewport and clamped offset. Run
        // them outside placement, after installing this frame’s regions.
        if !settledDuringLayout.isEmpty {
            let settled = settledDuringLayout
            settledDuringLayout.removeAll()
            for path in settled { reportScrollPhase(path, .idle) }
        }

        // Focused field disappeared (e.g. navigation) -> end the session.
        if !appliedSelections.isEmpty {
            appliedSelections = appliedSelections.filter { path, _ in
                textFieldRegions.contains { $0.path == path && $0.selectionSet != nil }
            }
        }
        if let focused = focusedFieldPath {
            if let field = textFieldRegions.dropFirst(firstModalField).last(where: { $0.path == focused }) {
                focusedFieldSet = field.set
                updateSelection(field)
            } else {
                blurTextInput()
            }
        }
        moveFocusAsAsked()

        // Lifecycle diffing: fire onAppear for new identities, onDisappear
        // for ones that left the tree.
        var nowAlive: [String: (() -> Void)?] = [:]
        var appeared: [() -> Void] = []
        for (path, handlers) in pass.lifecycle {
            // updateValue, not subscript: assigning .none through the
            // subscript would remove the key entirely.
            nowAlive.updateValue(handlers.disappear, forKey: path)
            if aliveLifecycle.index(forKey: path) == nil, let appear = handlers.appear {
                appeared.append(appear)
            }
        }
        var disappeared: [() -> Void] = []
        for (path, disappear) in aliveLifecycle where nowAlive.index(forKey: path) == nil {
            if let disappear {
                disappeared.append(disappear)
            }
        }
        aliveLifecycle = nowAlive
        for handler in appeared { handler() }
        for handler in disappeared { handler() }
        for report in pass.pageReports { report() }

        // Keep animating while a presentation/spinner drawn this pass is in
        // motion (transitions and implicit animations are scheduled by
        // renderFrame's postlude, renderer-independent).
        if pass.wantsContinuousRender {
            host.scheduleRender()
        }
    }


    /// Install the event handlers a tree encoder registered while
    /// serializing (keyed by node id; echoed back through
    /// `hostViewEvent(id:value:)`). Called by component-system renderers
    /// each time they hand a tree to their consumer.
    public func installTreeHandlers(_ handlers: [String: (String) -> Void]) {
        treeHandlers = handlers
        // The focused view left the tree: its state says so, and none of its
        // handlers hears another key.
        if let focus = hostFocus, handlers[focus.id] == nil {
            hostFocus = nil
            focus.set(false)
        }
    }

    /// Fire lifecycle for nodes newly in the tree (data loads live in
    /// onAppear) and for nodes that have left it (onDisappear; a view's
    /// `.task` is cancelled there); state changes schedule another pass.
    /// `appearances` is the encoder's collected (id, handler) list for the
    /// pass just delivered, `disappearances` the handlers to run when one of
    /// those ids is gone from a later pass.
    public func fireTreeAppearances(_ appearances: [(id: String, appear: () -> Void)],
                                    disappearances: [String: () -> Void] = [:]) {
        treeAppearances = appearances
        treeDisappearanceHandlers = disappearances
        reconcileAppearances()
    }

    /// Appear what is on screen and has not appeared; disappear what has
    /// gone, or scrolled away. A List row is on screen within a screen's
    /// worth of the rows its host shows (as SwiftUI's rows appear as they
    /// come on screen), whatever the List built around it in advance; run
    /// each frame, and as the host reports its rows (no render needed).
    func reconcileAppearances() {
        reconciledHiddenNavigationLevelPaths = hiddenNavigationLevelPaths
        var seen = Set<String>()
        var appearing: [() -> Void] = []
        for (id, appear) in treeAppearances where appearanceOnScreen(id) {
            seen.insert(id)
            if !treeAppearedIDs.contains(id) {
                treeAppearedIDs.insert(id)
                appearing.append(appear)
            }
        }
        // Gone since the last pass: run what that pass said to run. (The
        // handler kept is the newest one recorded while the node was there.)
        let gone = treeDisappearances.filter { !seen.contains($0.key) }
        treeAppearedIDs = seen
        treeDisappearances = treeDisappearanceHandlers.filter { seen.contains($0.key) }
        for appear in appearing { appear() }
        for (_, disappear) in gone { disappear() }
    }

    /// Whether the node an appearance id names is on screen: not inside a
    /// List row away from what the List's host shows.
    private func appearanceOnScreen(_ id: String) -> Bool {
        // Not in a navigation level kept hidden under its stack's top.
        if isAppearanceInHiddenNavigationLevel(id) { return false }
        guard !listRowIndex.isEmpty else { return true }
        let rowPath: String
        if let known = appearanceRowPaths[id] {
            rowPath = known
        } else {
            rowPath = rowPathOfAppearance(id)
            appearanceRowPaths[id] = rowPath
        }
        guard !rowPath.isEmpty, let row = listRowIndex[rowPath] else { return true }
        guard let visible = listVisibleRows[row.list] else { return true }
        // A screen's worth either side (rows are tall in a chat: at least six).
        let margin = max(visible.count, 6)
        return row.index >= visible.lowerBound - margin && row.index <= visible.upperBound + margin
    }

    /// The List row an appearance id's node is inside (the row's path), or
    /// "" for none: the first of its path's prefixes that is a row.
    private func rowPathOfAppearance(_ id: String) -> String {
        let utf8 = id.utf8
        guard let bar = utf8.firstIndex(of: UInt8(ascii: "|")) else { return "" }
        let start = utf8.index(after: bar)
        var at = start
        while at < utf8.endIndex {
            if utf8[at] == UInt8(ascii: "/") {
                let prefix = String(id[start..<at])
                if listRowIndex[prefix] != nil { return prefix }
            }
            at = utf8.index(after: at)
        }
        let whole = String(id[start...])
        return listRowIndex[whole] != nil ? whole : ""
    }

    /// Each appearance id's List row (`rowPathOfAppearance`), found once
    /// while the lists' rows stay the same: the search allocates and hashes
    /// every prefix of a long path, and ran for every appearance in the
    /// tree on every frame and every row the host reported.
    var appearanceRowPaths: [String: String] = [:]

    /// The last delivered tree's appearances and their onDisappear handlers.
    private var treeAppearances: [(id: String, appear: () -> Void)] = []
    private var treeDisappearanceHandlers: [String: () -> Void] = [:]
    /// The onDisappear handlers of the nodes that have appeared.
    private var treeDisappearances: [String: () -> Void] = [:]

    // MARK: - Animation

    /// Eased present progress (0->1) for a presentation, started on first show.
    var presentationStart: [String: Double] = [:]

    // A gesture belongs to the sheet it started on, even if a retained
    // tree patch replaces the content before the finger comes up.
    private var sheetTarget: (id: String, frame: CGRect)?
    private var sheetCandidate: String?
    private var sheetPull: SheetPull?

    private struct SheetPull {
        static let duration = 0.22
        let id: String
        var distance: Double
        var released: Double?
        var dismiss = false
        var travel = 0.0

        func offset(at time: Double) -> Double {
            guard let released else { return distance }
            let left = 1 - min(1, max(0, (time - released) / Self.duration))
            let destination = dismiss ? travel : 0
            return destination + (distance - destination) * left * left * left
        }
    }

    func presentationProgress(id: String, duration: Double = 0.28) -> Double {
        let start = presentationStart[id] ?? animationTime
        presentationStart[id] = start
        let t = min(max((animationTime - start) / duration, 0), 1)
        // easeOut cubic
        let u = 1 - t
        return 1 - u * u * u
    }

    func cachedMeasure(text: String, font: Font, wrapWidth: CGFloat?) -> CGSize {
        // A struct, not a string made of the numbers: the key is made on
        // every measure, hits included, and formatting a Double is slow
        // (more so in a reactor run by an interpreter).
        let key = _MeasureKey(
            text: text, size: font.size, weight: font.weight.value, family: font.family, design: font.hostDesign,
            wrapWidth: wrapWidth ?? -1)
        if let cached = measureCache[key] {
            return cached
        }
        if measureCache.count >= 4096 { measureCache.removeAll(keepingCapacity: true) }
        guard let host else { return .zero }
        // `Font.custom`'s family: the host measures with the font the
        // renderer draws (Android's bundled typeface, HostServices).
        let size = host.measureText(
            text,
            fontSize: font.size,
            weight: font.weight.value,
            family: font.family, design: font.hostDesign,
            wrapWidth: wrapWidth.map { Double($0) }
        )
        measureCache[key] = size
        return size
    }

    // MARK: - Scrolling

    func scrollOffset(for path: String, axis: StackAxis, content: CGSize, viewport: CGSize) -> CGFloat {
        let contentLength = axis == .vertical ? content.height : content.width
        let viewportLength = axis == .vertical ? viewport.height : viewport.width
        let maxOffset = max(0, contentLength - viewportLength)
        let offset = min(max(0, scrollOffsets[path] ?? 0), maxOffset)
        // A former edge may now be in the middle, or the content may
        // have shrunk past the old offset. Retire the old spring here.
        // The drag and placement compute the edge from separate geometry.
        // Ignore subpixel rounding, but compare the pre-clamp offset so a
        // genuine shrink still retires a trailing return.
        if let pull = edgePulls[path],
           abs((scrollOffsets[path] ?? 0) - (pull.distance < 0 ? maxOffset : 0)) > 0.000_001 {
            edgePulls[path] = nil
            if pull.lastTime != nil { settledDuringLayout.append(path) }
        }
        scrollOffsets[path] = offset
        return offset
    }

    /// Never add our own rubber band to a native host's edge effect.
    /// The content moves, but the viewport and logical offset stay put.
    func edgeDisplacement(path: String, viewport: CGFloat) -> CGFloat {
        if let native = overscrollOffsets[path] { return native }
        guard let pull = edgePulls[path], viewport > 0 else { return 0 }
        let distance = 0.55 * pull.distance
        return distance / (1 + abs(distance) / viewport)
    }

    // A down may catch both a nested scroll and its parent. Release
    // every held edge, even if this touch never crossed the drag slop.
    private func releaseEdges() {
        for (path, pull) in edgePulls where pull.lastTime == nil {
            edgePulls[path]?.lastTime = host?.now() ?? 0
            reportScrollPhase(path, .decelerating)
            setNeedsRender()
        }
    }

    /// Advances inertial scrolling by the time elapsed since the last frame,
    /// decaying velocity exponentially and stopping softly at the edges. Uses
    /// the previous frame's `scrollRegions` for bounds.
    func stepFling(now: Double) {
        if !wheelScrolls.isEmpty {
            for (path, at) in wheelScrolls where now - at > 0.15 {
                wheelScrolls[path] = nil
                reportScrollPhase(path, .idle)
            }
            if !wheelScrolls.isEmpty { host?.scheduleRender() }
        }
        for (path, var pull) in edgePulls {
            guard scrollRegions.contains(where: { $0.path == path }) else {
                edgePulls[path] = nil
                continue
            }
            guard pull.lastTime != nil else { continue }
            if pull.step(now: now) {
                edgePulls[path] = pull
                host?.scheduleRender()
            } else {
                edgePulls[path] = nil
                reportScrollPhase(path, .idle)
            }
        }
        guard !scrollVelocity.isEmpty else {
            flingLastTime = now
            return
        }
        let dt = min(0.05, max(0, now - flingLastTime))
        flingLastTime = now
        let tau: CGFloat = 0.35 // velocity time constant, in seconds
        let decay = CGFloat(exp(-dt / Double(tau)))
        for (path, velocity) in scrollVelocity {
            guard let region = scrollRegions.first(where: { $0.path == path }) else {
                scrollVelocity[path] = nil
                continue
            }
            let maxOffset = max(0, region.contentLength - region.viewportLength)
            let current = scrollOffsets[path] ?? 0
            let proposed = current + velocity * tau * (1 - decay)
            let offset = min(maxOffset, max(0, proposed))
            scrollOffsets[path] = offset
            let next = velocity * decay
            if offset != proposed && maxOffset > 0 && overscrollOffsets[path] == nil {
                // Split the frame at impact. Starting the spring at the
                // next frame boundary makes 60 and 120 Hz disagree.
                let impact = velocity - (offset - current) / tau
                let remaining = dt + Double(tau) * log(Double(impact / velocity))
                var pull = EdgePull(distance: 0, velocity: -impact, lastTime: now - remaining)
                scrollVelocity[path] = nil
                if pull.step(now: now) {
                    edgePulls[path] = pull
                    host?.scheduleRender()
                } else {
                    reportScrollPhase(path, .idle)
                }
            } else if abs(next) < 12 || offset != proposed || maxOffset == 0 {
                scrollVelocity[path] = nil
                reportScrollPhase(path, .idle)
            } else {
                scrollVelocity[path] = next
            }
        }
        if !scrollVelocity.isEmpty {
            host?.scheduleRender()
        }
    }

    // A stopped pane fades independently of any other moving panes.
    // The motion already drives redraws. Only the tail asks for frames.
    private var indicatorActivity: [String: Double] = [:]

    fileprivate func indicatorOpacity(path: String, pass: RenderPass) -> Double {
        if dragScrollPath == path || scrollVelocity[path] != nil || edgePulls[path] != nil
            || overscrollOffsets[path] != nil {
            indicatorActivity[path] = animationTime
            return 0.35
        }
        guard let last = indicatorActivity[path] else { return 0 }
        let elapsed = animationTime - last
        guard elapsed < 0.65 else {
            indicatorActivity[path] = nil
            return 0
        }
        pass.wantsContinuousRender = true
        return 0.35 * min(1, (0.65 - elapsed) / 0.3)
    }

    func applyScroll(path: String, delta: CGFloat, dragging: Bool) {
        guard delta != 0 else { return }
        guard let region = scrollRegions.first(where: { $0.path == path }) else { return }
        let maxOffset = max(0, region.contentLength - region.viewportLength)
        let current = scrollOffsets[path] ?? 0
        let previous = edgePulls.removeValue(forKey: path)
        let proposed = current + delta - (dragging ? previous?.distance ?? 0 : 0)
        let updated = min(max(0, proposed), maxOffset)
        if dragging && (maxOffset > 0 || region.alwaysBounces) && updated != proposed && overscrollOffsets[path] == nil {
            edgePulls[path] = EdgePull(distance: updated - proposed)
        }
        if updated != current || previous != nil || edgePulls[path] != nil {
            scrollOffsets[path] = updated
            indicatorActivity[path] = host?.now() ?? animationTime
            setNeedsRender()
        }
    }

    /// `onScrollPhaseChange` on the scroll at `path` (drawn here: the drag,
    /// the fling and the wheel are the runtime's own), with its geometry and
    /// the velocity along its axis, in points a second.
    func reportScrollPhase(_ path: String, _ phase: ScrollPhase, velocity: CGFloat? = nil) {
        guard let region = scrollRegions.first(where: { $0.path == path }), !region.phaseHandlers.isEmpty else { return }
        let offset = scrollOffsets[path] ?? 0
        let vertical = region.axis == .vertical
        let geometry = ScrollGeometry(
            contentOffset: vertical ? CGPoint(x: 0, y: offset) : CGPoint(x: offset, y: 0),
            contentSize: vertical
                ? CGSize(width: region.rect.width, height: region.contentLength)
                : CGSize(width: region.contentLength, height: region.rect.height),
            contentInsets: EdgeInsets(),
            containerSize: region.rect.size)
        let speed = velocity.map { vertical ? CGVector(dx: 0, dy: $0) : CGVector(dx: $0, dy: 0) }
        MainActor.assumeIsolated {
            for entry in region.phaseHandlers { entry.handler(phase, geometry, speed) }
        }
    }

    func scrollRegion(at point: CGPoint, axis preferred: StackAxis?, dragging: Bool = false,
                      initialDelta: CGFloat = 0) -> ScrollRegion? {
        // Children register before their ancestors (a scroll node appends
        // itself after drawing its content), so plain order = innermost first.
        // A scroll follows its content in paint order. Reading backwards
        // visits a parent first, then the frontmost branch below it. Once
        // a branch wins, a sibling behind it must never take the gesture.
        var first = 0
        var deepest: ScrollRegion?
        var movable: ScrollRegion?
        for index in scrollRegions.indices.reversed() {
            if index < first { break }
            let region = scrollRegions[index]
            guard region.hittable, region.hitRect.contains(point) else { continue }
            // Even if this scroll fits or uses the other axis, only its
            // descendants and ancestors are eligible, never a sibling.
            first = region.firstDescendant
            if let preferred, region.axis != preferred { continue }
            let limit = region.contentLength - region.viewportLength
            guard limit > 0 || (dragging && region.alwaysBounces) else { continue }
            deepest = region
            // Only a new drag can pass to an ancestor. Allow half a
            // point at a fractional edge. A caught pull stays put.
            let offset = scrollOffsets[region.path] ?? 0
            if !dragging || initialDelta == 0 || edgePulls[region.path] != nil
                || (initialDelta > 0 ? offset < limit - 0.5 : offset > 0.5) {
                movable = region
            }
        }
        return movable ?? deepest
    }

    /// Mouse-wheel / trackpad scrolling. Over a host-drawn map the wheel
    /// zooms about the cursor instead (the camera binding applies the math).
    public func wheelEvent(x: Double, y: Double, deltaX: Double, deltaY: Double) {
        let point = CGPoint(x: x, y: y)
        let vertical = abs(deltaY) >= abs(deltaX)
        if vertical, scrollField(at: point, by: CGFloat(deltaY)) { return }
        if vertical && deltaY != 0, let host {
            let time = host.now()
            if lastWheelTime == nil || time - (lastWheelTime ?? 0) > 0.2 ||
                time < (lastWheelTime ?? 0) || deltaY * wheelDistance < 0 {
                let field = textFieldRegions.last { $0.hittable && $0.rect.contains(point) }
                let editor = field?.document
                wheelDocument = editor?.canTurn(forward: deltaY > 0) == true ? editor : nil
                wheelDistance = 0
            }
            lastWheelTime = time
            let previous = wheelDistance
            wheelDistance += deltaY
            if let editor = wheelDocument, textFieldRegions.contains(where: { $0.hittable && $0.document === editor }) {
                if abs(previous) < 24 && abs(wheelDistance) >= 24 && editor.turnPage(forward: deltaY > 0) {
                    setNeedsRender()
                }
                return
            }
        }
        if let map = mapRegions.reversed().first(where: { $0.rect.contains(point) }),
           let handler = hostViewHandlers[map.id] {
            handler(
                "zoom:\(deltaY),\(x - map.rect.minX),\(y - map.rect.minY)"
                    + ",\(map.rect.width),\(map.rect.height)")
            setNeedsRender()
            return
        }
        if let region = scrollRegion(at: point, axis: vertical ? .vertical : .horizontal) {
            scrollVelocity[region.path] = nil
            applyScroll(
                path: region.path,
                delta: region.axis == .vertical ? deltaY : deltaX,
                dragging: false
            )
            if !region.phaseHandlers.isEmpty {
                wheelScrolls[region.path] = host?.now() ?? 0
                reportScrollPhase(region.path, .interacting)
                host?.scheduleRender()
            }
        }
    }

    /// kind: 0 = touch down, 1 = up, 2 = move, 3 = cancel, 4 = mouse down.
    /// A mouse always selects in text. Taps fire on `up` within slop;
    /// dragging beyond the slop scrolls the innermost scrollable ancestor;
    /// sliders capture the pointer from `down`.
    public func pointerEvent(kind: Int, x: Double, y: Double) {
        let point = CGPoint(x: x, y: y)
        switch kind {
        case 0, 4:
            lastWheelTime = nil
            wheelDocument = nil
            mouseDown = kind == 4
            showDocumentMenu = false
            pagingDocument = nil
            documentDrag = nil
            selectingDocument = false
            pointerIsDown = true
            pointerStart = point
            pointerLast = point
            sheetCandidate = nil
            if let target = sheetTarget, target.frame.contains(point), sheetPull == nil {
                sheetCandidate = target.id
            }
            isDragScrolling = false
            dragScrollPath = nil
            pressedTap = nil
            // Touching a pane stops its scroll and any enclosing scrolls,
            // without cutting short an independent pane's deceleration.
            if !scrollVelocity.isEmpty || !edgePulls.isEmpty {
                for region in scrollRegions where region.hittable && region.hitRect.contains(point) {
                    if let pull = edgePulls[region.path] {
                        edgePulls[region.path] = EdgePull(distance: pull.distance)
                        reportScrollPhase(region.path, .interacting)
                    }
                    if scrollVelocity.removeValue(forKey: region.path) != nil {
                        reportScrollPhase(region.path, .idle)
                    }
                }
            }
            dragVelocity = 0
            pointerLastTime = host?.now() ?? 0
            dragVelocityTracker.reset()
            _ = dragVelocityTracker.add(point, at: pointerLastTime)
            activeSlider = sliderRegions.reversed().first {
                $0.hittable && $0.rect.insetBy(dx: -6, dy: -6).contains(point)
            }
            if let slider = activeSlider {
                slider.editing?(true)
                applySlider(slider, x: point.x)
                return
            }
            activeDrag = nil
            pendingDrag = nil
            if let candidate = dragRegions.last(where: { $0.hittable && $0.hitRect.contains(point) }) {
                if candidate.gesture.isHorizontalSwipe || candidate.gesture.minimumDistance > 0 {
                    pendingDrag = candidate
                } else {
                    activeDrag = candidate
                    candidate.gesture.onChangedAction?(candidate.value(from: point, to: point, velocity: .zero))
                    setNeedsRender()
                }
            }
            pressedTap = tapRegions.last { $0.hittable && $0.rect.contains(point) }
            if let host {
                let showing = drawnSelection.copyButton != nil
                let available = activeDrag == nil && pendingDrag == nil &&
                    (pressedTap == nil || pressedTap?.feedback == PressFeedback.none)
                if drawnSelection.begin(at: point, host: host, enabled: available) {
                    pressedTap = nil
                    activeDrag = nil
                    pendingDrag = nil
                    sheetCandidate = nil
                    return
                }
                if showing { setNeedsRender() }
                if pressedTap == nil || pressedTap?.feedback == PressFeedback.none { pressFocusStop(at: point) }
                if available, mouseDown, pressField(at: point) {
                    pressedTap = nil
                    sheetCandidate = nil
                    return
                }
                if available,
                   let field = textFieldRegions.last(where: { $0.hittable && $0.rect.contains(point) }),
                   let document = field.document, let offset = document.index(at: point, host: host) {
                    let fixed = document.anchor(at: point)
                    documentDrag = (field, fixed ?? offset, document.selection, host.now())
                    selectingDocument = fixed != nil
                }
            }
            if let tap = pressedTap, tap.feedback != .none, activeDrag == nil {
                showPressFeedback(tap, at: point)
            }
            if activeDrag == nil { holdPress(at: point) }

        case 2:
            guard pointerIsDown, pagingDocument == nil else { return }
            holdPress(at: point)
            if fieldDrag != nil { return dragField(to: point) }
            if let drag = documentDrag, let host,
               let offset = drag.field.document?.index(at: point, host: host),
               selectingDocument || abs(point.x - pointerStart.x) + abs(point.y - pointerStart.y) > 4 {
                if !mouseDown, !selectingDocument, host.now() - drag.began < 0.35,
                   abs(point.y - pointerStart.y) > abs(point.x - pointerStart.x) {
                    if let editor = drag.field.document,
                       editor.canTurn(forward: point.y < pointerStart.y) ||
                       scrollRegion(at: pointerStart, axis: .vertical, dragging: true) == nil {
                        pagingDocument = editor
                        documentDrag = nil
                        sheetCandidate = nil
                        pressedTap = nil
                        return
                    } else {
                        documentDrag = nil
                    }
                }
                if documentDrag != nil {
                    selectingDocument = true
                    sheetCandidate = nil
                    pressedTap = nil
                    selectDocument(drag.field, range: min(drag.anchor, offset)..<max(drag.anchor, offset),
                                   draggingStart: offset < drag.anchor)
                    return
                }
            }
            if let host, drawnSelection.move(from: pointerStart, to: point, host: host,
                inScroll: !mouseDown && scrollRegions.contains(where: { $0.hittable && $0.hitRect.contains(pointerStart) })) {
                pressedTap = nil
                sheetCandidate = nil
                setNeedsRender()
                return
            }
            if let slider = activeSlider {
                applySlider(slider, x: point.x)
                pointerLast = point
                return
            }
            if let pending = pendingDrag {
                let dx = abs(point.x - pointerStart.x)
                let dy = abs(point.y - pointerStart.y)
                let horizontal = pending.gesture.isHorizontalSwipe
                let ready = horizontal ? dx != dy && max(dx, dy) > max(pending.gesture.minimumDistance, 8)
                                       : pending.reachedMinimum(from: pointerStart, to: point)
                guard ready else {
                    // The press may be older than the velocity window when the drag begins.
                    _ = dragVelocityTracker.add(point, at: host?.now() ?? 0)
                    pointerLast = point
                    return
                }
                pendingDrag = nil
                // A vertical move through a swipe row goes to its scroll.
                if !horizontal || dx > dy { activeDrag = pending }
            }
            if let drag = activeDrag {
                // A drag gesture preempts scroll/tap once it owns the pointer.
                let velocity = dragVelocityTracker.add(point, at: host?.now() ?? 0)
                drag.gesture.onChangedAction?(drag.value(from: pointerStart, to: point, velocity: velocity))
                pressedTap = nil
                releasePressFeedback()
                pointerLast = point
                setNeedsRender()
                return
            }
            let totalDx = point.x - pointerStart.x
            let totalDy = point.y - pointerStart.y
            // A drag starting over a host-drawn map pans its camera; engaged
            // past the tap slop (like drag-scroll) so taps on the controls
            // overlaid on the map still fire.
            if mapDragID == nil, !isDragScrolling, abs(totalDx) + abs(totalDy) > 6,
               let map = mapRegions.reversed().first(where: { $0.rect.contains(pointerStart) }) {
                mapDragID = map.id
                pressedTap = nil
                releasePressFeedback()
            }
            if let mapID = mapDragID {
                let deltaX = point.x - pointerLast.x
                let deltaY = point.y - pointerLast.y
                hostViewHandlers[mapID]?("pan:\(deltaX),\(deltaY)")
                pointerLast = point
                setNeedsRender()
                return
            }
            if !isDragScrolling, let target = sheetTarget, sheetCandidate == target.id {
                if sheetPull == nil, abs(totalDx) + abs(totalDy) > 6 {
                    // A scrolled Form first pulls its own content back to
                    // the top. Do not change owners partway through a drag.
                    let region = scrollRegion(at: pointerStart, axis: .vertical)
                    let offset = region.flatMap { scrollOffsets[$0.path] } ?? 0
                    if totalDy > abs(totalDx), offset <= 0 {
                        sheetPull = SheetPull(id: target.id, distance: 0)
                    } else {
                        sheetCandidate = nil
                    }
                }
                if sheetPull != nil {
                    sheetPull?.distance = max(0, Double(totalDy))
                    _ = dragVelocityTracker.add(point, at: host?.now() ?? 0)
                    pointerLast = point
                    setNeedsRender()
                    return
                }
            }
            if !isDragScrolling, abs(totalDx) + abs(totalDy) > 6 {
                let vertical = abs(totalDy) >= abs(totalDx)
                if let region = scrollRegion(
                    at: pointerStart,
                    axis: vertical ? .vertical : .horizontal, dragging: true,
                    initialDelta: vertical ? -totalDy : -totalDx
                ) {
                    // Preserve the distance travelled inside tap slop,
                    // independent of how many move events we received.
                    pointerLast = pointerStart
                    isDragScrolling = true
                    dragScrollPath = region.path
                    dragScrollAxis = region.axis
                    wheelScrolls[region.path] = nil
                    pressedTap = nil
                    releasePressFeedback()
                    reportScrollPhase(region.path, .interacting)
                }
            }
            if isDragScrolling, let path = dragScrollPath {
                let delta = dragScrollAxis == .vertical
                    ? pointerLast.y - point.y
                    : pointerLast.x - point.x
                applyScroll(path: path, delta: delta, dragging: true)
                // Track a smoothed velocity (points/sec) for the release fling.
                let now = host?.now() ?? 0
                let dt = now - pointerLastTime
                if dt > 0.0001 {
                    let instantaneous = delta / CGFloat(dt)
                    // The former 60% weight at 60 Hz, scaled by elapsed
                    // time so a 120 Hz stream doesn't fling further.
                    let retained = CGFloat(pow(0.6, dt * 60))
                    dragVelocity = dragVelocity * retained + instantaneous * (1 - retained)
                    pointerLastTime = now
                }
            }
            pointerLast = point

        case 1, 3:
            guard pointerIsDown else { return }
            defer {
                pointerIsDown = false
                sheetCandidate = nil
                releaseEdges()
                if let path = dragScrollPath {
                    indicatorActivity[path] = host?.now() ?? animationTime
                    setNeedsRender()
                }
                isDragScrolling = false
                dragScrollPath = nil
                mapDragID = nil
                pressedTap = nil
                if let slider = activeSlider {
                    activeSlider = nil
                    slider.editing?(false)
                    setNeedsRender()
                }
                activeDrag = nil
                pendingDrag = nil
                releasePressFeedback()
            }
            if fieldDrag != nil {
                fieldDrag = nil
                return
            }
            if let editor = pagingDocument {
                pagingDocument = nil
                let distance = pointerStart.y - point.y
                if kind == 1, abs(distance) >= 24, editor.turnPage(forward: distance > 0) {
                    setNeedsRender()
                }
                return
            }
            if let drag = documentDrag {
                documentDrag = nil
                if selectingDocument {
                    if kind == 3 {
                        selectDocument(drag.field, range: drag.previous ?? (drag.anchor..<drag.anchor))
                    } else {
                        showDocumentMenu = true
                    }
                    return
                }
                if !mouseDown, kind == 1, let host, host.now() - drag.began >= 0.35 {
                    showDocumentMenu = true
                    selectDocument(drag.field, range: wordRange(in: drag.field.get(), at: drag.anchor))
                    return
                }
            }
            if let host, drawnSelection.finish(at: point, host: host, cancelled: kind == 3) {
                setNeedsRender()
                return
            }
            if let target = sheetTarget, sheetCandidate == target.id, var pull = sheetPull {
                let now = host?.now() ?? 0
                let velocity = dragVelocityTracker.add(point, at: now)
                let projected = pull.distance + Double(velocity.height) * 0.15
                pull.dismiss = kind == 1 && projected > Double(target.frame.height) / 3
                pull.travel = height
                pull.released = now
                sheetPull = pull
                setNeedsRender()
                return
            }
            if kind == 3 {
                activeDrag?.gesture.onCancelledAction?()
                activeDrag?.finished?()
                if let path = dragScrollPath, edgePulls[path] == nil { reportScrollPhase(path, .idle) }
                return
            }
            // The host can report the first movement past the threshold
            // on release. Use the same sample for both callbacks.
            let startsOnRelease = pendingDrag.map {
                !$0.gesture.isHorizontalSwipe && $0.reachedMinimum(from: pointerStart, to: point)
            } ?? false
            if startsOnRelease {
                activeDrag = pendingDrag
                pendingDrag = nil
                pressedTap = nil
                releasePressFeedback()
            }
            if let drag = activeDrag {
                let velocity = dragVelocityTracker.add(point, at: host?.now() ?? 0)
                let value = drag.value(from: pointerStart, to: point, velocity: velocity)
                if startsOnRelease { drag.gesture.onChangedAction?(value) }
                drag.gesture.onEndedAction?(value)
                drag.finished?()
                setNeedsRender()
                return
            }
            // Release with momentum: hand the smoothed velocity to an inertial
            // fling that decays over time (see `stepFling`).
            // A stationary finger produces no move events. Discard a stale
            // sample after the same 100 ms window as DragGesture.
            let now = host?.now() ?? 0
            if let path = dragScrollPath, edgePulls[path] != nil { return } // released in defer
            if isDragScrolling, let path = dragScrollPath, abs(dragVelocity) > 60, now - pointerLastTime <= 0.1 {
                if scrollVelocity.isEmpty { flingLastTime = now }
                scrollVelocity[path] = dragVelocity
                setNeedsRender()
                reportScrollPhase(path, .decelerating, velocity: dragVelocity)
            } else if isDragScrolling, let path = dragScrollPath {
                reportScrollPhase(path, .idle)
            }
            let wasDragScrolling = isDragScrolling
            let wasMapDragging = mapDragID != nil
            guard activeSlider == nil, !wasDragScrolling, !wasMapDragging else { return }

            // Focus/blur text fields on tap.
            if let field = textFieldRegions.reversed().first(where: { $0.hittable && $0.rect.contains(point) }) {
                if let host, let offset = field.document?.index(at: point, host: host) {
                    showDocumentMenu = focusedFieldPath == field.path && field.document?.selection == (offset..<offset)
                    selectDocument(field, range: offset..<offset)
                } else {
                    focusTextField(field)
                }
                return
            }
            // A finger may drift inside a button, but crossing onto the
            // panel must not trigger the scrim underneath it.
            guard let pressed = pressedTap,
                  let tap = tapRegions.last(where: { $0.hittable && $0.rect.contains(point) }),
                  tap.id == pressed.id else {
                blurTextInput()
                return
            }
            // A button leaves the field being edited focused, as Apple's do.
            if let at = tap.actionAt { at(point) } else { tap.action() }
            // A tap may mutate plain (non-@State) runtime state such as the
            // TabView selection, so always schedule a frame after handling it.
            setNeedsRender()

        default:
            break
        }
    }

    /// Show press feedback for a region and remember it so it can be
    /// released on lift / cancel. The feedback is drawn into the display
    /// list, identical on every GPU backend (pointer input only reaches the
    /// runtime when chrome is drawn; component-system renderers
    /// render their own).
    func showPressFeedback(_ tap: TapRegion, at point: CGPoint) {
        drawnPresses[tap.id] = DrawnPress(
            rect: tap.rect, point: point,
            style: tap.feedback, start: animationTime, released: false)
        setNeedsRender()
        activePressFeedback = tap
    }

    /// Tells a button's style whether the pointer that went down on it is on
    /// it: off it the button is let go, and back on it held again.
    private func holdPress(at point: CGPoint) {
        guard let tap = pressedTap, let pressed = tap.pressed, pressHeld != tap.rect.contains(point) else { return }
        pressHeld.toggle()
        pressed(pressHeld)
        setNeedsRender()
    }

    /// Release any in-flight press feedback (lift, cancel, or drag take-over).
    func releasePressFeedback() {
        guard let tap = activePressFeedback else { return }
        drawnPresses[tap.id]?.released = true
        setNeedsRender()
        activePressFeedback = nil
    }

    /// A drawn press-feedback overlay: a flat highlight held while pressed,
    /// or a ripple radiating from the press point (see drawPressFeedback).
    struct DrawnPress {
        var rect: CGRect
        var point: CGPoint
        var style: PressFeedback
        var start: Double
        var released: Bool
    }

    var drawnPresses: [String: DrawnPress] = [:]

    private func hypotSize(_ dx: CGFloat, _ dy: CGFloat) -> CGFloat {
        (dx * dx + dy * dy).squareRoot()
    }

    /// Draws active press feedback over the content and prunes finished
    /// entries. Ripples animate for 0.45s; highlights hold until release.
    func drawPressFeedback(_ pass: RenderPass) {
        guard let host, !drawnPresses.isEmpty else { return }
        let now = animationTime
        var finished: [String] = []
        for (id, press) in drawnPresses {
            switch press.style {
            case .none:
                finished.append(id)
            case .highlight:
                if press.released {
                    finished.append(id)
                } else {
                    host.fillRect(
                        press.rect, cornerRadius: 8,
                        color: Color(white: 0.47, opacity: 0.18))
                }
            case .ripple:
                let progress = min(1, (now - press.start) / 0.45)
                if progress >= 1 {
                    finished.append(id)
                    continue
                }
                pass.wantsContinuousRender = true
                // A circle radiating from the press point to cover the rect,
                // clipped to the (rounded) region, fading as it grows.
                let reach = max(
                    hypotSize(press.point.x - press.rect.minX, press.point.y - press.rect.minY),
                    max(
                        hypotSize(press.rect.maxX - press.point.x, press.point.y - press.rect.minY),
                        max(
                            hypotSize(press.point.x - press.rect.minX, press.rect.maxY - press.point.y),
                            hypotSize(press.rect.maxX - press.point.x, press.rect.maxY - press.point.y))))
                let radius = reach * progress
                host.pushClip(press.rect, cornerRadius: 8)
                host.fillRect(
                    CGRect(
                        x: press.point.x - radius, y: press.point.y - radius,
                        width: radius * 2, height: radius * 2),
                    cornerRadius: radius,
                    color: Color(white: 0.47, opacity: 0.35 * (1 - progress)))
                host.popClip()
            }
        }
        for id in finished {
            drawnPresses.removeValue(forKey: id)
        }
    }

    func applySlider(_ slider: SliderRegion, x: CGFloat) {
        let fraction = min(max((x - slider.rect.minX) / max(1, slider.rect.width), 0), 1)
        slider.set(fraction)
        setNeedsRender()
    }

    // MARK: - Text input

    private func selectDocument(_ field: TextFieldRegion, range: Range<Int>, draggingStart: Bool = false) {
        focusTextField(field)
        field.document?.select(range, draggingStart: draggingStart)
        field.selectionSet?(range.lowerBound, range.upperBound)
        host?.setTextSelection(field.get(), start: range.lowerBound, end: range.upperBound)
        setNeedsRender()
    }

    func focusTextField(_ field: TextFieldRegion) {
        if focusedFieldPath == field.path { return }
        if focusedFieldPath != nil {
            host?.endTextInput()
        }
        focusedFieldPath = field.path
        focusedFieldSet = field.set
        host?.beginTextInput(field.get(), in: field.rect, fontSize: field.fontSize,
                             secure: field.secure, multiline: field.multiline, monospaced: field.monospaced,
                             drawn: field.document != nil)
        if editsFields {
            // The caret at the text's end, until a press or the app places it.
            let end = field.get().utf16.count
            fieldEditor(field.path).select(end..<end)
        }
        updateSelection(field)
        setNeedsRender()
    }

    // A retained tree includes the last request even after the person has
    // moved the caret elsewhere. Apply each request once per field identity.
    private func updateSelection(_ field: TextFieldRegion) {
        guard field.path == focusedFieldPath, let range = field.selectionGet?(),
              appliedSelections[field.path] != range.request else { return }
        appliedSelections[field.path] = range.request
        let text = field.get()
        let start = text.utf16Index(range.start).utf16Offset(in: text)
        let end = text.utf16Index(max(range.start, range.end)).utf16Offset(in: text)
        if let editor = field.document, editor.selection != start..<end {
            editor.select(start..<end)
            setNeedsRender()
        }
        if editsFields {
            fieldEditor(field.path).select(start..<end)
            setNeedsRender()
        }
        host?.setTextSelection(text, start: start, end: end)
    }

    /// A selection or caret move reported by the active native editor.
    public func textSelectionChanged(start: Int, end: Int) {
        guard let path = focusedFieldPath, start >= 0, end >= 0 else { return }
        guard let field = textFieldRegions.last(where: { $0.path == path }) else { return }
        let range = min(start, end)..<max(start, end)
        if let document = field.document, document.selection != range {
            // An ordered range from the system does not identify its anchor.
            let lowerMoved = document.selection.map {
                $0.upperBound == range.upperBound && $0.lowerBound != range.lowerBound
            } ?? false
            let selectAll = !range.isEmpty && range.lowerBound == 0 && range.upperBound == field.get().utf16.count
            document.select(range, draggingStart: !range.isEmpty && (start > end || lowerMoved), keepPage: selectAll)
            setNeedsRender()
        }
        field.selectionSet?(range.lowerBound, range.upperBound)
    }

    func blurTextInput() {
        guard focusedFieldPath != nil else { return }
        focusedFieldPath = nil
        focusedFieldSet = nil
        host?.endTextInput()
        setNeedsRender()
    }

    /// Hosts call these from their native input implementation.
    public func textChanged(_ text: String) {
        focusedFieldSet?(text)
    }

    public func textSubmitted() {
        textSubmitted(endEditing: false)
    }

    /// A host sharing a multiline control between TextField and TextEditor
    /// can consume Return for a vertical field even without a submit handler.
    package func submitVerticalField() -> Bool {
        guard let path = focusedFieldPath,
              let field = textFieldRegions.last(where: { $0.path == path }),
              field.multiline, !field.textEditor else { return false }
        field.submit?()
        return true
    }

    /// Return keeps the editor on desktop and web. A host whose Done
    /// action closes the keyboard asks to end this same session afterward.
    package func textSubmitted(endEditing: Bool) {
        guard let path = focusedFieldPath else { return }
        textFieldRegions.last(where: { $0.path == path })?.submit?()
        if endEditing, focusedFieldPath == path { blurTextInput() }
    }

    /// The native input ended on the host side (e.g. it lost focus).
    public func textInputEnded() {
        focusedFieldPath = nil
        focusedFieldSet = nil
        setNeedsRender()
    }

    // MARK: - Native host views

    /// A native widget reported a new value (host -> runtime).
    public func hostViewEvent(id: String, value: String) {
        noteFrameRequest(id)
        if let handler = treeHandlers[id] {
            handler(value)
        } else if id.hasSuffix(".geo") {
            // A geometry reader's report that came before the frame that
            // registers its handler (the one it first appears in): kept, not
            // dropped, or a reader measured once is never measured again.
            recordGeometry(id: id, value: value)
        } else if id.hasSuffix(".pathsize") {
            // A shape's size, the same: kept for the frame that asks for it.
            recordPathSize(id: id, value: value)
        } else {
            hostViewHandlers[id]?(value)
        }
        // A lazy list's report of the rows it shows asks for a render itself,
        // only when they near the edge of what was built: most reports, one
        // per scrolled row, need none.
        if id.hasSuffix(".window") || id.hasSuffix(".geometry") { return }
        requestFrame()
    }
}

/// Serializes one host view (with its laid-out frame) for `syncHostViews`.
func hostViewEntryJSON(_ spec: HostViewSpec, frame: CGRect) -> String {
    var fields: [String] = []
    fields.append("\"id\":\(jsonString(spec.id))")
    fields.append("\"kind\":\(jsonString(spec.kind))")
    fields.append("\"x\":\(num(frame.minX))")
    fields.append("\"y\":\(num(frame.minY))")
    fields.append("\"w\":\(num(frame.width))")
    fields.append("\"h\":\(num(frame.height))")
    fields.append("\"value\":\(jsonString(spec.value))")
    let options = spec.options.map { jsonString($0) }.joined(separator: ",")
    fields.append("\"options\":[\(options)]")
    let params = spec.params
        .map { "\(jsonString($0.key)):\(jsonString($0.value))" }
        .joined(separator: ",")
    fields.append("\"params\":{\(params)}")
    return "{" + fields.joined(separator: ",") + "}"
}

// MARK: - Draw pass
private extension RenderNode {
    /// A circle is the largest disc that fits. The radius by itself only
    /// describes the capsule that fills this rectangle.
    var circleClipFrame: CGRect? {
        guard clipsContent, hostHints.contains(where: { $0 == ("clipShape", "circle") }) else { return nil }
        let d = min(frame.width, frame.height)
        return CGRect(x: frame.midX - d / 2, y: frame.midY - d / 2, width: d, height: d)
    }

    /// Clips can sit inside the box of a tap or a plain button. Such
    /// boxes draw nothing, even when a disabled tap has no action on
    /// the wire. Stop at the first clip or a box that changes the image.
    var shadowFrame: CGRect {
        guard cornerRadius > 0, var front = children.first else { return frame }
        while !front.clipsContent {
            guard case .box = front.kind, front.children.count == 1,
                  front.frame == frame, front.background.isEmpty,
                  front.overlay.isEmpty, front.mask.isEmpty, front.shadow == nil,
                  front.cornerRadius == 0, front.rotation == 0, front.scaleEffect == 1
            else { return frame }
            front = front.children[0]
        }
        return front.circleClipFrame ?? frame
    }
}


func draw(_ node: RenderNode, pass: RenderPass) {
    if node.hitTestingDisabled {
        let start = pass.regionStart
        let selections = pass.selectableText.count
        _draw(node, pass: pass)
        pass.selectableText.removeSubrange(selections...)
        pass.cover(since: start)
        return
    }
    _draw(node, pass: pass)
}

/// A node's children in the order they are drawn: by `.zIndex`, the order
/// they were written in among equals.
func _drawOrder(_ children: [RenderNode]) -> [RenderNode] {
    guard children.contains(where: { $0.zIndex != 0 }) else { return children }
    return children.enumerated().sorted { a, b in
        a.element.zIndex != b.element.zIndex ? a.element.zIndex < b.element.zIndex : a.offset < b.offset
    }.map(\.element)
}

private func _draw(_ node: RenderNode, pass: RenderPass) {
    let wasSelectable = pass.selectable
    if let selectable = node.textSelection { pass.selectable = selectable }
    defer { pass.selectable = wasSelectable }
    // `.opacity` on a box: what is drawn inside it is faded (a leaf's own
    // opacity is its own, drawn below).
    // Older trees already dimmed the label's text and symbols individually.
    let dimPlainLabel = node.buttonDisabled && node.buttonStyleName == "plain" &&
        node.hostHints.contains { $0 == ("undimmedLabel", "1") }
    if case .box = node.kind, node.opacity != 1 || node.inlineTitleScrollPath != nil || dimPlainLabel {
        // (Drawn at 0 too: what it registers, its appearance among them,
        // is registered as it was when the opacity was its colours'.)
        let opacity = node.inlineTitleScrollPath.flatMap { Runtime.shared.scrollOffsets[$0] }
            .map { DrawnNavBar.titleAlpha(offset: $0) } ?? node.opacity
        let saved = pass.pushOpacity(dimPlainLabel ? opacity * 0.5 : opacity)
        defer { pass.popOpacity(saved) }
        _drawNode(node, pass: pass)
        return
    }
    _drawNode(node, pass: pass)
}

// Layout frames exclude offsets, transforms and decoration overflow. Walk
// only a blurred subtree. A custom path can draw outside its proposal, so
// let an enclosing clip bound it or fall back to the viewport.
private func blurBounds(_ node: RenderNode, nested: Bool = false) -> CGRect? {
    let frame = node.frame
    var bounds = frame
    switch node.kind {
    case .scroll:
        return frame
    case .shape(.path, _, _):
        return nil
    case .shape(_, _, let stroke):
        if let (_, width) = stroke {
            bounds = frame.insetBy(dx: -width, dy: -width)
        }
    default:
        break
    }
    if let shadow = node.shadow {
        let margin = 2 * shadow.radius
        bounds = bounds.union(frame.insetBy(dx: -margin, dy: -margin)
            .offsetBy(dx: shadow.x, dy: shadow.y))
    }
    // Backgrounds and shadows are painted before the content clip.
    for background in node.background {
        guard let area = blurBounds(background, nested: true) else { return nil }
        bounds = bounds.union(area)
    }
    if let mask = node.mask.first {
        bounds = bounds.union(mask.frame)
    } else if !node.clipsContent {
        for (i, child) in node.children.enumerated() where node.fitsAxes == nil || i == node.fitsChosen {
            guard let area = blurBounds(child, nested: true) else { return nil }
            bounds = bounds.union(area)
        }
        for overlay in node.overlay {
            guard let area = blurBounds(overlay, nested: true) else { return nil }
            bounds = bounds.union(area)
        }
    }
    if node.rotation != 0 || node.scaleEffect != 1 {
        let m = AffineTransform.rotationScale(angle: node.rotation, scale: node.scaleEffect,
                                              cx: frame.midX, cy: frame.midY)
        let x = m.a * bounds.midX + m.c * bounds.midY + m.e
        let y = m.b * bounds.midX + m.d * bounds.midY + m.f
        let w = abs(m.a) * bounds.width + abs(m.c) * bounds.height
        let h = abs(m.b) * bounds.width + abs(m.d) * bounds.height
        bounds = CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)
    }
    // beginBlur adds the outermost spread itself.
    if nested, let hint = node.hostHints.first(where: { $0.0 == "blur" }),
       let radius = Double(hint.1), radius.isFinite, radius > 0 {
        bounds = bounds.insetBy(dx: -3 * radius, dy: -3 * radius)
    }
    return bounds
}

private func _drawNode(_ node: RenderNode, pass: RenderPass) {
    let host = pass.host
    switch node.kind {
    case .box:
        // `.rotationEffect` / `.scaleEffect` push an affine transform about the
        // node's center for the duration of its drawing.
        let blur = node.hostHints.first { $0.0 == "blur" }.flatMap { Double($0.1) }
        let isolated = blur.map { radius in
            let area = blurBounds(node) ?? CGRect(x: 0, y: 0, width: Runtime.shared.width, height: Runtime.shared.height)
            return host.beginBlur(radius, in: area)
        } ?? false
        let transformed = node.rotation != 0 || node.scaleEffect != 1
        if transformed {
            let m = AffineTransform.rotationScale(
                angle: node.rotation, scale: Double(node.scaleEffect),
                cx: Double(node.frame.midX), cy: Double(node.frame.midY))
            host.pushTransform(m.a, m.b, m.c, m.d, m.e, m.f)
        }
        if let shadow = node.shadow {
            let silhouette = node.shadowFrame
            host.drawShadow(
                silhouette,
                // Clamp the fully-rounded sentinel (circle/capsule
                // silhouettes) to the resolved size.
                cornerRadius: min(
                    node.cornerRadius,
                    min(silhouette.width, silhouette.height) / 2),
                color: shadow.color.opacity(node.opacity),
                radius: shadow.radius,
                x: shadow.x,
                y: shadow.y
            )
        }
        // A background inside an explicit clip ends at that view's edge.
        let savedMargins = pass.margins
        if node.clipsContent { pass.margins = nil }
        defer { pass.margins = savedMargins }
        let radius = node.cornerRadius > 0 && node.hostHints.contains(where: { $0 == ("radiusOf", "outer") })
            ? 0 : node.cornerRadius
        if let segment = node.composeSegment {
            segment.draw(node, pass: pass)
        } else if !ComposeButton.drawBackground(node, host: host) {
            for background in node.background {
                drawDecoration(background, radius: radius, pass: pass)
            }
        }
        if node.tapAction != nil || node.blocksBackgroundTaps {
            // Clip the hit region to the enclosing scroll viewport so overflow
            // rows aren't tappable and press feedback stays inside the column.
            let rect = pass.currentClip.map { node.frame.clipped(to: $0) } ?? node.frame
            let id = node.identityPath ?? "tap@\(Int(node.frame.minX)),\(Int(node.frame.minY))"
            let origin = node.tapsInWindow ? .zero : node.frame.origin
            pass.tapRegions.append(TapRegion(
                rect: rect, action: node.tapAction ?? {},
                feedback: node.tapAction == nil ? .none : node.pressFeedback, id: id,
                actionAt: node.tapAt.map { at in { at(CGPoint(x: $0.x - origin.x, y: $0.y - origin.y)) } },
                pressed: node.buttonDisabled ? nil : node.pressChanged))
        }
        if node.focusStop != nil, let path = node.identityPath {
            pass.noteFocusStop(node, path: path, field: false)
        }
        if let gesture = node.dragGesture {
            let hit = pass.currentClip.map { node.frame.clipped(to: $0) } ?? node.frame
            pass.dragRegions.append(DragRegion(hitRect: hit, rect: node.frame,
                                               gesture: gesture, finished: node.gestureFinished))
        }
        if node.hasLifecycle, let path = node.identityPath ?? node.onChangeKeys.first {
            pass.lifecycle[path] = (node.onAppear, node.disappearHandler)
        }
        // `.mask`: drawn only within the mask's frame (exact for a
        // rectangle, the mask's bounds for any other shape).
        // Only an explicit clip cuts the content. A rounded fill
        // or shadow alone must leave its foreground untouched.
        let clipped = node.clipsContent
        let edge = clipped ? (node.circleClipFrame ?? node.frame) : node.frame
        if clipped { host.pushClip(edge, cornerRadius: node.cornerRadius) }
        let outerRounded = pass.roundedClip
        if clipped, node.cornerRadius > 0 { pass.roundedClip = edge }
        defer { pass.roundedClip = outerRounded }
        let masked = node.mask.first?.frame
        if let masked { host.pushClip(masked, cornerRadius: Double(node.mask.first?.cornerRadius ?? 0)) }
        // A ViewThatFits draws only the candidate its layout chose.
        for (index, child) in node.children.enumerated() where node.fitsAxes == nil || index == node.fitsChosen {
            draw(child, pass: pass)
        }
        if node.composeSegment != nil { pass.controlLabel = nil }
        for overlay in node.overlay {
            drawDecoration(overlay, radius: radius, pass: pass)
        }
        if masked != nil { host.popClip() }
        if clipped { host.popClip() }
        if transformed { host.popTransform() }
        if isolated { host.endBlur() }

    case .text(let string):
        if pass.selectable && !string.isEmpty && pass.alpha > 0 {
            let rect = pass.currentClip.map { node.frame.clipped(to: $0) } ?? node.frame
            // Keep offscreen pieces in document order. Only hit testing
            // and painting depend on which lines are inside the clip.
            pass.selectableText.append(SelectableText(text: string, font: node.font, frame: node.frame, hitRect: rect))
        }
        // A line-limited run is clipped to its capped frame so wrapped overflow
        // lines don't spill past the reserved height.
        let clipped = node.lineLimit != nil
        if clipped { host.pushClip(node.frame, cornerRadius: 0) }
        let imageOpacity = ComposeControlSymbol.imageOpacity(node)
        let foreground = imageOpacity == 1 ? node.color : node.color.opacity(imageOpacity)
        let plate = pass.controlLabel.flatMap { $0.node === node ? $0.fill : nil }
        if plate != nil || node.isControlTitle, pass.alpha == 1,
           node.font.family == nil, node.textRuns.isEmpty, node.symbolName == nil,
           (host as? ControlRasterDrawing)?.drawControlText(
               string, in: node.frame, fontSize: node.font.size, weight: node.font.weight.value,
               design: node.font.hostDesign, color: foreground.hostColor, background: plate) == true {
            // The host rendered the label on its control's own surface.
        } else if let name = node.symbolName, node.symbolIsImage, node.symbolSecondary == nil,
           DrawnSymbol(rawValue: name) != nil || controlSymbolSize(node, name: name, measure: pass.symbolSize) != nil,
           (host as? ControlRasterDrawing)?.drawSymbol(name, in: node.frame, fontSize: node.font.size,
                                                color: node.color.hostColor, opacity: imageOpacity) == true {
            // A cached monochrome glyph went through the surface's texture pass.
        } else if node.symbolIsImage, let name = node.symbolName,
                  Renderer.current.componentStyle == .jetpackCompose,
                  ComposeControlSymbol.draw(name, in: node.frame, tint: foreground,
                                            secondary: node.symbolSecondary, host: host) {
            // The platform vector service was unavailable.
        } else if let name = node.symbolName, let path = SymbolPath(name: name, in: node.frame) {
            let tint = node.color.hostColor
            host.drawPath(path.lines, closed: Array(repeating: path.filled, count: path.lines.count),
                          fill: path.filled ? tint : nil, stroke: path.filled ? nil : tint,
                          lineWidth: path.lineWidth)
        } else if let name = node.symbolName, node.symbolIsImage,
                  (host as? ControlRasterDrawing)?.drawSymbolOutline(
                      name, in: node.frame, bold: node.font.weight.value >= 600, color: foreground.hostColor) == true {
            // The host's outline of a symbol the core has none of.
        } else {
            host.drawText(
                string,
                in: node.frame,
                fontSize: node.font.size,
                weight: node.font.weight.value,
                family: node.font.family, design: node.font.hostDesign, color: foreground.hostColor,
                colors: textColors(node.textRuns, in: string)
            )
        }
        if clipped { host.popClip() }

    case .shape(.path(let path), let fill, let stroke):
        guard !node.awaitingFirstPath else { break }
        // An app's own shape, scaled to the frame: its rects, rounded rects
        // and ellipses as the host draws them whole, its subpaths of lines
        // (curves and arcs are lines by now) as one polygon path.
        var subpaths: [[CGPoint]] = []
        var closed: [Bool] = []
        func move(to point: CGPoint) {
            if subpaths.last?.count == 1 { subpaths.removeLast(); closed.removeLast() }
            subpaths.append([point])
            closed.append(false)
        }
        for element in path.unitPath(for: node.frame.size).scaled(to: node.frame).elements {
            let (rect, radius): (CGRect, CGFloat)
            switch element {
            case .rect(let r): (rect, radius) = (r, 0)
            case .roundedRect(let r, let cornerRadius, _): (rect, radius) = (r, cornerRadius)
            case .ellipse(let r): (rect, radius) = (r, min(r.width, r.height) / 2)
            case .move(let p):
                move(to: p)
                continue
            case .line(let p):
                if subpaths.isEmpty || closed.last == true { move(to: subpaths.last?.first ?? p) }
                subpaths[subpaths.count - 1].append(p)
                continue
            case .closeSubpath:
                if !closed.isEmpty { closed[closed.count - 1] = true }
                continue
            }
            if let fill { host.fillRect(rect, cornerRadius: radius, color: fill) }
            if let (color, lineWidth) = stroke { host.strokeRect(rect, cornerRadius: radius, lineWidth: lineWidth, color: color) }
        }
        if subpaths.last?.count == 1 { subpaths.removeLast(); closed.removeLast() }
        if !subpaths.isEmpty {
            host.drawPath(
                subpaths, closed: closed, fill: fill?.hostColor, stroke: stroke?.0.hostColor,
                lineWidth: Double(stroke?.1 ?? 0))
        }

    case .shape(let kind, let fill, let stroke):
        let radius = shapeRadius(kind, frame: node.frame)
        if let fill {
            let frame = pass.extended(node.frame, edges: node.ignoresSafeArea ? node.ignoredContainerEdges : node.fillEdges)
            host.fillRect(frame, cornerRadius: radius, color: fill)
        }
        if let (color, lineWidth) = stroke {
            host.strokeRect(node.frame, cornerRadius: radius, lineWidth: lineWidth, color: color)
        }

    case .image(let source, let isRemote, let resizable, let scaling):
        switch pass.imageInfo(source, isRemote: isRemote) {
        case .ready(let pixels):
            let intrinsic = CGSize(width: pixels.width / node.pixelsPerPoint, height: pixels.height / node.pixelsPerPoint)
            // Its own frame is its size already, but where a host has given
            // it another (a tab's icon). What spills over a frame shows,
            // unless a `.clipped()` or a rounded corner around it cuts it.
            let size = resizable
                ? pictureSize(intrinsic, scaling: scaling, offered: ProposedSize(width: node.frame.width, height: node.frame.height))
                : intrinsic
            let dest = alignedRect(size: size, container: node.frame, alignment: .center)
            let clip = node.imageCornerRadius > 0 ? pass.roundedClip ?? node.frame : dest
            if let tint = node.imageTint {
                // A template: the picture's shape in its colour.
                host.drawImage(
                    source, isRemote: isRemote, in: dest, clip: clip,
                    cornerRadius: node.imageCornerRadius, opacity: node.opacity, tint: tint.hostColor)
            } else {
                host.drawImage(
                    source,
                    isRemote: isRemote,
                    in: dest,
                    clip: clip,
                    cornerRadius: node.imageCornerRadius,
                    opacity: node.opacity
                )
            }
        case .loading:
            let r = node.imageCornerRadius > 0 ? node.imageCornerRadius : 8
            host.fillRect(node.frame, cornerRadius: r, color: Color(white: 0, opacity: 0.08))
        case .failed:
            let r = node.imageCornerRadius > 0 ? node.imageCornerRadius : 8
            host.fillRect(node.frame, cornerRadius: r, color: Color(white: 0, opacity: 0.08))
            host.strokeRect(
                node.frame, cornerRadius: r, lineWidth: 1,
                color: Color(white: 0, opacity: 0.2)
            )
        }

    case .divider:
        host.fillRect(node.frame, cornerRadius: 0, color: node.color)

    case .gradient(let shape, let paint):
        let frame = pass.extended(node.frame, edges: node.fillEdges)
        pass.fill(paint, in: frame, cornerRadius: shapeRadius(shape, frame: frame))

    case .hostView(let spec):
        // A host may draw this view's content inline right here (SwiftMap
        // tile scenes under the MetalRenderer); otherwise draw a light
        // placeholder behind the native widget so layout reads correctly
        // before the host-view sync materializes it. Claimed views still
        // register (their onChange takes gesture commands — see mapRegions)
        // but are excluded from the native sync (see hostDrawnViewIDs).
        if host.drawHostView(
            id: spec.id, kind: spec.kind, value: spec.value, params: spec.params,
            in: node.frame
        ) {
            pass.hostDrawnViewIDs.insert(spec.id)
        } else {
            host.fillRect(node.frame, cornerRadius: 6, color: Color(white: 0, opacity: 0.04))
        }
        pass.hostViews.append((spec, node.frame))

    case .textField(let placeholder):
        if let path = node.identityPath, node.textSet != nil { pass.noteFocusStop(node, path: path, field: true) }
        let multiline = !node.secureEntry && (node.textEditor || node.textAxis == .vertical)
        let focused = Runtime.shared.focusedFieldPath == node.identityPath
        if let container = node.document, node.textEditor, !node.secureEntry,
           let path = node.identityPath, let get = node.textGet {
            let editor = Runtime.shared.documents[path] ?? DocumentEditor()
            Runtime.shared.documents[path] = editor
            editor.apply(container.pageControl)
            editor.draw(node: node, text: get(), container: container, host: host, focused: focused)
            if let report = editor.pageReport(container.pageControl) { pass.pageReports.append(report) }
            if let set = node.textSet {
                pass.textFieldRegions.append(TextFieldRegion(
                    rect: node.frame, path: path, get: get, set: set, fontSize: node.font.size,
                    secure: false, multiline: true, textEditor: true, document: editor,
                    selectionGet: node.selectionGet, selectionSet: node.selectionSet,
                    monospaced: node.font.design == .monospaced, submit: node.textSubmit, keyPress: node.keyPress
                ))
            }
            return
        }
        host.fillRect(node.frame, cornerRadius: 6, color: Color.secondaryBackground.opacity(node.opacity))
        host.strokeRect(
            node.frame,
            cornerRadius: 6,
            lineWidth: focused ? 2 : 1,
            color: focused
                ? Color.accentColor.opacity(node.opacity)
                : Color.separator.opacity(node.opacity * 2)
        )
        let value = node.textGet?() ?? ""
        // While focused the host's native input overlay renders the live
        // text; on a host without one it is drawn here, as it is when no
        // longer edited (scrolled as it was left).
        let drawsText = !host.showsTextInput && (focused || !value.isEmpty)
        if drawsText, let path = node.identityPath {
            Runtime.shared.fieldEditor(path).draw(node: node, text: value, multiline: multiline, focused: focused, host: host)
        }
        if !focused && !drawsText || drawsText && value.isEmpty {
            let display = value.isEmpty ? placeholder : node.secureEntry ? String(repeating: "\u{2022}", count: value.count) : value
            let color = value.isEmpty
                ? Color.secondary.opacity(0.6 * node.opacity)
                : Color.primary.opacity(node.opacity)
            let width = max(0, node.frame.width - 16)
            let line = host.textLineHeight(fontSize: node.font.size, weight: node.font.weight.value,
                                           family: node.font.family, design: node.font.hostDesign)
            if multiline {
                let clip = CGRect(x: node.frame.minX + 8, y: node.frame.minY + 7,
                                  width: width, height: max(0, node.frame.height - 14))
                if width > 0, clip.height > 0, !display.isEmpty {
                    // Limit the preview to the first visible lines. A short
                    // preview uses its natural height so it stays at the top.
                    let lines = max(1, Int(clip.height / max(1, node.font.size)) + 1)
                    let preview = display.split(maxSplits: lines, omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
                        .prefix(lines).joined(separator: "\n")
                    let measured = host.measureText(preview, fontSize: node.font.size,
                                                    weight: node.font.weight.value, wrapWidth: width)
                    let inset = CGRect(x: clip.minX, y: clip.minY, width: width, height: min(clip.height, measured.height))
                    host.pushClip(clip, cornerRadius: 0)
                    host.drawText(preview, in: inset, fontSize: node.font.size, weight: node.font.weight.value, color: color)
                    host.popClip()
                }
            } else {
                let inset = CGRect(x: node.frame.minX + 8, y: node.frame.midY - line / 2,
                                   width: width, height: line)
                host.drawText(display, in: inset, fontSize: node.font.size, weight: node.font.weight.value, color: color)
            }
        }
        if let path = node.identityPath, let get = node.textGet, let set = node.textSet {
            pass.textFieldRegions.append(TextFieldRegion(
                rect: node.frame, path: path, get: get, set: set, fontSize: node.font.size,
                secure: node.secureEntry, multiline: multiline, textEditor: node.textEditor, document: nil,
                selectionGet: node.selectionGet, selectionSet: node.selectionSet,
                monospaced: node.font.design == .monospaced,
                submit: node.textSubmit, keyPress: node.keyPress
            ))
        }

    case .slider:
        let opacity = node.opacity * (node.buttonDisabled ? 0.45 : 1)
        let knobRadius: CGFloat = 10
        let trackRect = CGRect(
            x: node.frame.minX,
            y: node.frame.midY - 2,
            width: node.frame.width,
            height: 4
        )
        host.fillRect(
            trackRect, cornerRadius: 2,
            color: Color(white: 0, opacity: 0.15 * opacity)
        )
        let knobX = node.frame.minX + node.sliderFraction * node.frame.width
        let active = CGRect(
            x: trackRect.minX,
            y: trackRect.minY,
            width: max(0, knobX - trackRect.minX),
            height: trackRect.height
        )
        host.fillRect(active, cornerRadius: 2, color: Color.accentColor.opacity(opacity))
        let knobRect = CGRect(
            x: min(max(knobX - knobRadius, node.frame.minX), node.frame.maxX - 2 * knobRadius),
            y: node.frame.midY - knobRadius,
            width: 2 * knobRadius,
            height: 2 * knobRadius
        )
        host.fillRect(knobRect, cornerRadius: knobRadius, color: Color.white.opacity(opacity))
        host.strokeRect(
            knobRect, cornerRadius: knobRadius, lineWidth: 1,
            color: Color(white: 0, opacity: 0.25 * opacity)
        )
        if let path = node.identityPath, let set = node.sliderSet {
            pass.sliderRegions.append(SliderRegion(rect: node.frame, path: path, set: set, editing: node.sliderEditing))
        }

    case .spacer:
        break

    case .scroll(let axis):
        let firstDescendant = pass.scrollRegions.count
        // Paint under the home indicator. The resting offset and the
        // last reachable row still use the unobscured viewport.
        let clip = axis == .vertical && node.cornerRadius == 0
            ? pass.extended(node.frame, edges: .bottom) : node.frame
        host.pushClip(clip, cornerRadius: node.cornerRadius)
        pass.pushClipRect(clip)
        let outside = pass.margins
        pass.margins = outside?.scrolling(axis)
        for child in node.children {
            draw(child, pass: pass)
        }
        pass.margins = outside
        pass.popClipRect()
        host.popClip()

        let path = node.identityPath ?? ""
        let contentLength = axis == .vertical
            ? node.scrollContentSize.height
            : node.scrollContentSize.width
        let viewportLength = axis == .vertical ? node.frame.height : node.frame.width
        // `.scrollDisabled(true)`: no region, so a drag over it scrolls the
        // scroll around it, if any.
        if !node.scrollDisabled { pass.scrollRegions.append(ScrollRegion(
            rect: node.frame,
            hitRect: pass.currentClip.map { node.frame.clipped(to: $0) } ?? node.frame,
            path: path,
            axis: axis,
            contentLength: contentLength,
            viewportLength: viewportLength,
            alwaysBounces: node.scrollBounce == "always:vh"
                || node.scrollBounce == (axis == .vertical ? "always:v" : "always:h"),
            firstDescendant: firstDescendant,
            phaseHandlers: node.scrollPhaseHandlers
        )) }

        if node.showsIndicators, !node.scrollDisabled, contentLength > viewportLength {
            let opacity = Runtime.shared.indicatorOpacity(path: path, pass: pass)
            guard opacity > 0 else { break }
            let offset = Runtime.shared.scrollOffsets[path] ?? 0
            let fraction = viewportLength / contentLength
            if axis == .vertical {
                let barHeight = min(viewportLength, max(24, viewportLength * fraction))
                let track = node.frame.height - barHeight
                let barY = node.frame.minY + track * (offset / max(1, contentLength - viewportLength))
                host.fillRect(
                    CGRect(x: node.frame.maxX - 5, y: barY, width: 3, height: barHeight),
                    cornerRadius: 1.5,
                    color: Color.primary.opacity(opacity)
                )
            } else {
                let barWidth = min(viewportLength, max(24, viewportLength * fraction))
                let track = node.frame.width - barWidth
                let barX = node.frame.minX + track * (offset / max(1, contentLength - viewportLength))
                host.fillRect(
                    CGRect(x: barX, y: node.frame.maxY - 5, width: barWidth, height: 3),
                    cornerRadius: 1.5,
                    color: Color.primary.opacity(opacity)
                )
            }
        }

    case .stack:
        if let index = node.swiftSegmentedIndex {
            drawSwiftSegmentBackground(node, selectedIndex: index, host: host)
        }
        if node.isCapsuleGroup, let raster = host as? ControlRasterDrawing {
            // Only switch chrome sets this flag. Its layers are plain
            // shapes, optionally in a positioning box, in paint order.
            let parts = node.children.compactMap { child -> CapsuleLayer? in
                let shape = child.children.first ?? child
                guard case .shape(_, let fill?, let stroke) = shape.kind else { return nil }
                let local = shape.frame.offsetBy(dx: -node.frame.minX, dy: -node.frame.minY)
                return CapsuleLayer(local, fill: fill.hostColor, outline: stroke?.0.hostColor,
                                    lineWidth: Double(stroke?.1 ?? 0))
            }
            if parts.count == node.children.count,
               raster.drawCapsules(in: node.frame, layers: parts, opacity: 1) { break }
        }
        for child in _drawOrder(node.children) {
            draw(child, pass: pass)
        }

    case .geometryReader:
        for child in node.children {
            draw(child, pass: pass)
        }

    case .progress(let value):
        let track = Color(white: 0, opacity: 0.15 * node.opacity)
        if let value {
            // Determinate: a horizontal bar filled to `value`.
            let h: CGFloat = 4
            let barRect = CGRect(
                x: node.frame.minX, y: node.frame.midY - h / 2,
                width: node.frame.width, height: h
            )
            host.fillRect(barRect, cornerRadius: h / 2, color: track)
            let clamped = max(0, min(1, value))
            host.fillRect(
                CGRect(x: barRect.minX, y: barRect.minY, width: barRect.width * clamped, height: h),
                cornerRadius: h / 2,
                color: Color.accentColor.opacity(node.opacity)
            )
        } else {
            // Indeterminate: 8 dots on a ring with a brightness trail that
            // rotates over time (precomputed unit circle, no trig needed).
            pass.wantsContinuousRender = true
            let unit: [(CGFloat, CGFloat)] = [
                (1, 0), (0.7071, 0.7071), (0, 1), (-0.7071, 0.7071),
                (-1, 0), (-0.7071, -0.7071), (0, -1), (0.7071, -0.7071),
            ]
            let cx = node.frame.midX
            let cy = node.frame.midY
            let r = min(node.frame.width, node.frame.height) / 2 - 2
            let lead = Int(Runtime.shared.animationTime * 8) % 8
            for i in 0 ..< 8 {
                let dist = ((i - lead) % 8 + 8) % 8
                let fade = 0.2 + 0.8 * (Double(dist) / 7)
                let dot = CGRect(
                    x: cx + unit[i].0 * r - 1.6,
                    y: cy + unit[i].1 * r - 1.6,
                    width: 3.2, height: 3.2
                )
                host.fillRect(
                    dot, cornerRadius: 1.6,
                    color: Color(white: 0.4, opacity: fade * node.opacity)
                )
            }
        }
    }
}

/// Draw a background/overlay node, letting an enclosing `.cornerRadius`
/// round plain rectangle fills (approximation of clipping).
private func drawDecoration(_ node: RenderNode, radius: CGFloat, pass: RenderPass) {
    if radius > 0, case .shape(.rectangle, let fill, let stroke) = node.kind {
        if let fill {
            pass.host.fillRect(node.frame, cornerRadius: radius, color: fill)
        }
        if let (color, lineWidth) = stroke {
            pass.host.strokeRect(
                node.frame, cornerRadius: radius, lineWidth: lineWidth, color: color
            )
        }
        return
    }
    // A gradient background inherits the enclosing `.cornerRadius`.
    if radius > 0, case .gradient(.rectangle, let paint) = node.kind {
        pass.fill(paint, in: node.frame, cornerRadius: radius)
        return
    }
    draw(node, pass: pass)
}

private func shapeRadius(_ kind: ShapeKind, frame: CGRect) -> CGFloat {
    switch kind {
    case .rectangle:
        return 0
    case .roundedRectangle(let radius):
        return radius
    case .circle, .capsule:
        return min(frame.width, frame.height) / 2
    case .path:
        return 0
    }
}

/// What a text was measured as (`Runtime.cachedMeasure`).
struct _MeasureKey: Hashable {
    var text: String
    var size: CGFloat
    var weight: Int
    var family: String?
    var design: String?
    var wrapWidth: CGFloat
}

/// An image asked about (`Runtime.frameImageInfo`).
struct _ImageInfoKey: Hashable {
    var source: String
    var isRemote: Bool
}

// A root is used on the main thread alone; it is Sendable only to be a task
// local (`Runtime.taskRoot`) that tasks a root starts carry.
extension Runtime: @unchecked Sendable {}
