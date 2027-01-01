// What a host gives Isomer's SwiftUI: its services (text measurement,
// images, rasterizing, native host views, text input, time, the platform
// channel) and, for a host that draws the frame itself, the drawing calls.
// Isomer's SwiftUI modules read it (`Runtime.host`); each platform's runtime
// implements it over its host (the browser, Android, the desktop hosts), and
// an application's own host can too. All coordinates are in logical points;
// the host applies display scaling.

import Foundation
#if canImport(Darwin)
// Foundation alone gives CGSize's width as Double here, CoreGraphics as
// CGFloat. An optimized client that sees CGFloat then crashes the compiler
// reading textAdvance's default (Swift 6.4.2).
import CoreGraphics
#endif

/// A colour as a host draws it: resolved for the color scheme in effect, in
/// sRGB, with the system colour's name where it is one ("blue",
/// "secondaryBackground") for a host that has its own.
public struct HostColor: Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var opacity: Double
    public var name: String?

    public init(red: Double, green: Double, blue: Double, opacity: Double, name: String? = nil) {
        self.red = red
        self.green = green
        self.blue = blue
        self.opacity = opacity
        self.name = name
    }
}

/// A drawn host may resolve named system fills in its own color space.
/// Literal RGBA colors bypass this service.
package protocol SystemFillResolving {
    func systemFill(_ name: String, dark: Bool) -> SIMD3<Double>?
}

/// A foreground colour within a single laid-out string. Offsets count
/// UTF-16 code units, as in NSAttributedString and JavaScript strings.
public struct HostTextColor: Hashable, Sendable {
    public let range: Range<Int>
    public let color: HostColor

    public init(range: Range<Int>, color: HostColor) {
        self.range = range
        self.color = color
    }
}

/// An image's state, as a host reports it: loading, failed, or ready at a
/// size in points.
public enum ImageStatus: Sendable {
    case loading
    case failed
    case ready(CGSize)
}

/// Positions in points for every Character boundary in a shaped run.
/// Arguments match measureText's text, size, weight, family and design.
public typealias HostCaretPositions = (String, Double, Int, String?, String?) -> [Double]?

/// A block of lines of a long text, for a renderer to draw by itself: a
/// text of more lines than fit in one picture is drawn as several.
public struct HostTextBlock: Hashable, Sendable {
    /// Its lines, each with a line break at its end, wherever it was broken.
    public let text: String
    /// Where each line is in the whole text, in UTF-16 code units.
    public let lines: [Range<Int>]
    /// From the text's top, and its height, in points.
    public let y: Double
    public let height: Double

    public init(text: String, lines: [Range<Int>], y: Double, height: Double) {
        self.text = text
        self.lines = lines
        self.y = y
        self.height = height
    }

    /// The whole text's colours, in order, as they fall on this block's.
    public func colors(_ runs: [HostTextColor]) -> [HostTextColor] {
        guard let start = lines.first?.lowerBound else { return [] }
        var found: [HostTextColor] = []
        var next = runs.firstIndex { $0.range.upperBound > start } ?? runs.count
        var at = 0
        for line in lines {
            while next < runs.count, runs[next].range.upperBound <= line.lowerBound { next += 1 }
            for run in runs[next...] {
                guard run.range.lowerBound < line.upperBound else { break }
                let part = run.range.clamped(to: line)
                guard !part.isEmpty else { continue }
                let from = at + part.lowerBound - line.lowerBound
                found.append(HostTextColor(range: from..<from + part.count, color: run.color))
            }
            at += line.count + 1
        }
        return found
    }

    /// The blocks of a text of these `lines` (its UTF-8 bytes, in order), of
    /// `count` lines each; `advance` from one line to the next, the last
    /// `height` tall.
    public static func blocks(of utf8: [UInt8], lines: [Range<Int>], count: Int, advance: Double,
                              height: Double) -> [HostTextBlock] {
        var byte = 0, unit = 0
        // UTF-16 code units up to a byte: one for each character's first
        // byte, two for one of four bytes.
        func units(to end: Int) -> Int {
            while byte < end {
                let first = utf8[byte]
                unit += first & 0xC0 == 0x80 ? 0 : first >= 0xF0 ? 2 : 1
                byte += 1
            }
            return unit
        }
        return stride(from: 0, to: lines.count, by: count).map { first in
            let end = min(lines.count, first + count)
            var text: [UInt8] = []
            var places: [Range<Int>] = []
            for line in lines[first..<end] {
                text += utf8[line]
                text.append(10)
                let start = units(to: line.lowerBound)
                places.append(start..<units(to: line.upperBound))
            }
            return HostTextBlock(text: String(decoding: text, as: UTF8.self), lines: places,
                                 y: Double(first) * advance, height: Double(end - first - 1) * advance + height)
        }
    }
}

public protocol HostBridge {
    /// Plain window ground in dark appearance. A nil answer keeps the
    /// shared dark grey. Elevated surfaces use their own palette.
    var darkWindowBackground: HostColor? { get }

    /// Hosts without access to the shaping engine use measured prefixes.
    var caretPositions: HostCaretPositions? { get }
    /// Horizontal advance before rounding a bitmap out to whole pixels.
    func textAdvance(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?) -> Double
    /// Distance between the baselines of consecutive lines in a text raster.
    func textLineHeight(fontSize: Double, weight: Int, family: String?, design: String?) -> Double
    /// Measure a single- or multi-line text run, wrapping at `wrapWidth`.
    func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize
    /// A long text in blocks to draw one by one. Default: none, for a text
    /// drawn as one picture.
    func textBlocks(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?, wrapWidth: Double) -> [HostTextBlock]
    /// The same, set in `family` (`Font.custom`'s name: a host measures
    /// with the app's bundled font by that name, the system's without one).
    /// Default: `family` ignored.
    func measureText(_ text: String, fontSize: Double, weight: Int, family: String?, wrapWidth: Double?) -> CGSize
    /// Measure with the requested design. The default ignores design and forwards the family.
    func measureText(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?, wrapWidth: Double?) -> CGSize

    /// Query (and implicitly start loading) an image. Hosts cache by source
    /// and call `scheduleRender()` when an asynchronous load completes.
    func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus

    func beginFrame(width: Double, height: Double)
    func fillRect(_ rect: CGRect, cornerRadius: Double, color: HostColor)
    func strokeRect(_ rect: CGRect, cornerRadius: Double, lineWidth: Double, color: HostColor)
    /// Fill a (rounded) rect with a gradient described by `gradientJSON`.
    func fillGradient(_ rect: CGRect, cornerRadius: Double, gradientJSON: String)
    /// Draw a soft drop shadow of the rounded rect behind it.
    func drawShadow(
        _ rect: CGRect, cornerRadius: Double, color: HostColor, radius: Double, x: Double, y: Double
    )
    func drawText(
        _ text: String, in rect: CGRect, fontSize: Double, weight: Int, color: HostColor
    )
    /// Draw with the measured face. The default ignores both family and design.
    func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, family: String?, design: String?, color: HostColor)
    /// Colour ranges share the text’s line breaks. Hosts without styled drawing use the base colour.
    func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, family: String?, design: String?, color: HostColor, colors: [HostTextColor])
    /// Draw an image into `dest` (its aspect-fit/fill rect, which may overflow
    /// `clip`), clipped to the rounded rect `clip` / `cornerRadius`.
    func drawImage(
        _ source: String, isRemote: Bool, in dest: CGRect, clip: CGRect,
        cornerRadius: Double, opacity: Double
    )
    /// Draw an image as a template (`Image.renderingMode(.template)`): its
    /// shape, from its alpha, in `tint`. Default: the image as it is.
    func drawImage(
        _ source: String, isRemote: Bool, in dest: CGRect, clip: CGRect,
        cornerRadius: Double, opacity: Double, tint: HostColor
    )
    /// Fill and/or stroke a path of lines (an app's `Path`, its curves
    /// already turned to lines): each subpath's points, closed where
    /// `closed` says (a fill closes every one), filled by the non-zero rule.
    /// Default: nothing.
    func drawPath(
        _ subpaths: [[CGPoint]], closed: [Bool], fill: HostColor?, stroke: HostColor?, lineWidth: Double
    )
    func pushClip(_ rect: CGRect, cornerRadius: Double)
    func popClip()
    /// Isolate the subtree for a foreground blur. End only a successful begin.
    func beginBlur(_ radius: Double, in rect: CGRect) -> Bool
    func endBlur()
    /// Blur behind the material before its translucent tint is drawn.
    func blurBackdrop(_ rect: CGRect, cornerRadius: Double, radius: Double) -> Bool

    /// Push/pop a 2D affine transform `(a,b,c,d,e,f)` applied to subsequent draw
    /// primitives (`.rotationEffect` / `.scaleEffect`).
    func pushTransform(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double)
    func popTransform()

    /// Reconcile the set of platform-native widgets overlaid on the canvas
    /// this frame (Picker/DatePicker/representables). `viewsJSON` is an array
    /// of {id, kind, frame, params, value, options}; the host creates,
    /// positions, updates, and removes its native widgets to match, and
    /// reports edits back as host-view events.
    func syncHostViews(_ viewsJSON: String)

    /// Structured reconcile of native WebViews, used by hosts (Windows) that
    /// back `WebView` with a real native browser child window rather than the
    /// generic `syncHostViews` JSON. Called each frame: `begin`, then one
    /// `syncWebView` per webview host view, then `end` (which removes any not
    /// synced this frame). Frames are in logical points. Default: no-op.
    func beginHostViewSync()
    func syncWebView(id: String, url: String, frame: CGRect)
    /// Whether the host shows web views itself (`syncWebView`). Default: false,
    /// and a `WebView` is drawn as a card that opens its page elsewhere. Asked
    /// only where there is a web view to show.
    var embedsWebViews: Bool { get }
    /// The web view of that id is gone from the app, and its page with it. One
    /// that is only out of sight for now (behind a sheet, a pushed screen or
    /// another tab) isn't synced, and isn't ended. Default: no-op.
    func endWebView(id: String)
    /// Structured reconcile of a native form control (Picker/Menu/DatePicker) on
    /// hosts that back them with real native widgets (Windows). `value` is the
    /// selection index (picker/menu) or ISO date (datepicker); `options` are the
    /// option labels. User edits come back as host-view events. Default: no-op.
    func syncNativeControl(id: String, kind: String, value: String, options: [String], frame: CGRect)
    /// A picture's encoded bytes (PNG, JPEG, …), handed over once under
    /// `source` (an `isomer-image://` URL): the host decodes them off the main
    /// thread and draws them wherever an image names that source. Default:
    /// no-op (the host cannot show them).
    func registerImage(_ source: String, bytes: [UInt8])
    func endHostViewSync()

    func endFrame()

    /// Begin/end a native text-input session over `rect` (DOM input on web,
    /// EditText + IME on Android). The host reports edits back as text
    /// events.
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double)
    /// Set password masking before assigning text. Secure entry takes precedence over multiline.
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                        secure: Bool, multiline: Bool, monospaced: Bool)
    /// Begin input for a drawn document without displaying the native
    /// overlay. Existing hosts keep the ordinary input path by default.
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                        secure: Bool, multiline: Bool, monospaced: Bool, drawn: Bool)
    /// Whether the host shows a focused field's text in a native field of its
    /// own, over the drawn one (`beginTextInput`). Default: true. A host that
    /// has none says false: the runtime draws the text, the selection and the
    /// caret, and takes its keys (`Runtime.insertText`, `fieldKey`).
    var showsTextInput: Bool { get }
    /// Whether the window asks about each key (`Runtime.focusedKeyPress`), and
    /// sends Tab: a drawn `.focusable()` view can then have the focus. False
    /// unless said otherwise.
    var hearsKeys: Bool { get }
    /// Apply a programmatic edit and its UTF-16 range to the active input.
    /// Hosts without a native selection API keep their own caret.
    func setTextSelection(_ text: String, start: Int, end: Int)
    func endTextInput()

    /// Rasterize content for MetalRenderer: `spec` is a JSON object
    /// ({kind: "text"|"gradient"|"shadow"|"image", …}); the host returns
    /// [width u32 LE][height u32 LE][PREMULTIPLIED RGBA8…] (MetalRenderer's
    /// textured pipeline blends premultiplied), or empty when unavailable
    /// (e.g. an image still loading). Default: empty.
    func rasterize(_ spec: String) -> [UInt8]

    /// Draw a host view's content inline, right at its z-position in the
    /// display list (MetalRenderer draws SwiftMap tile scenes for
    /// kind "map" this way). Return false — the default — to draw the
    /// placeholder and reconcile the view through the native host-view sync
    /// instead.
    func drawHostView(
        id: String, kind: String, value: String, params: [String: String], in rect: CGRect
    ) -> Bool

    /// Ask the host to schedule a render pass (e.g. requestAnimationFrame).
    func scheduleRender()
    /// Monotonic time in seconds, for animations.
    func now() -> Double
    /// Seconds since 1970; hosts whose `now()` is monotonic override this
    /// with their wall clock.
    func wallClock() -> Double
    /// Notify the host of the effective color scheme (for native chrome and the
    /// document's `color-scheme`).
    func setColorScheme(dark: Bool)
    func log(_ message: String)
    /// Open a URL outside the app (browser tab, external player). Used by the
    /// drawn placeholders for embedded surfaces under self-drawing renderers.
    func openURL(_ url: String)
    /// Generic platform-configuration channel: the runtime sends `key`/`value`
    /// pairs (window title, status-bar style, keep-screen-on, …) and the host
    /// applies the ones it understands. Keeps platform-specific SwiftUI
    /// modifiers from each needing their own FFI surface. Default: no-op.
    func platformCommand(_ key: String, _ value: String)
    /// A value the host holds, read synchronously ("pasteboard": the system
    /// clipboard's text; "reduceMotion": "1" where the system is set to show
    /// less motion, "0" where it isn't); nil where it has none or can't say.
    /// Default: nil.
    func hostValue(_ key: String) -> String?
    /// The app's window as it is on screen, a PNG (the Isomer module's
    /// `IsomerScreenshot.capture()`); nil where the host can't take one.
    /// Default: nil.
    func captureScreenshot() async -> [UInt8]?
    /// Something the host does and answers when it is done ("package.install":
    /// an app installed from a file, the Isomer module's `AppPackages`); nil
    /// where the host does no such thing. Default: nil.
    func hostRequest(_ key: String, _ value: String) async -> String?
}

extension HostBridge {
    public var caretPositions: HostCaretPositions? { nil }
    public var showsTextInput: Bool { true }
    public var hearsKeys: Bool { false }
    public func textBlocks(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?, wrapWidth: Double) -> [HostTextBlock] { [] }
    public func textAdvance(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?) -> Double {
        measureText(text, fontSize: fontSize, weight: weight, family: family, design: design, wrapWidth: nil).width
    }
    public func textLineHeight(fontSize: Double, weight: Int, family: String?, design: String?) -> Double {
        fontSize * 1.3
    }
    public func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                               secure: Bool, multiline: Bool, monospaced: Bool, drawn: Bool) {
        beginTextInput(text, in: rect, fontSize: fontSize, secure: secure, multiline: multiline, monospaced: monospaced)
    }
    public func setTextSelection(_ text: String, start: Int, end: Int) {}

    // Existing hosts keep their input implementation. Hosts displaying a
    // native editor must implement the trait-aware overload to mask secrets.
    public func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                               secure: Bool, multiline: Bool, monospaced: Bool) {
        beginTextInput(text, in: rect, fontSize: fontSize)
    }

    public func measureText(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?, wrapWidth: Double?) -> CGSize {
        measureText(text, fontSize: fontSize, weight: weight, family: family, wrapWidth: wrapWidth)
    }
    public func measureText(_ text: String, fontSize: Double, weight: Int, family: String?, wrapWidth: Double?) -> CGSize {
        measureText(text, fontSize: fontSize, weight: weight, wrapWidth: wrapWidth)
    }
    public func captureScreenshot() async -> [UInt8]? { nil }
    public func registerImage(_ source: String, bytes: [UInt8]) {}
    public func hostRequest(_ key: String, _ value: String) async -> String? { nil }
    /// "env:<NAME>" is the process's environment variable (the runtime's
    /// debug switches: ISO_FRAME_LOG, ISO_RENDER_LOG, ISO_VERIFY_PARTIAL,
    /// ISO_PARTIAL), set on Android from the launch intent's ISO_ extras;
    /// nothing else by default.
    public func hostValue(_ key: String) -> String? {
        guard key.hasPrefix("env:") else { return nil }
        return ProcessInfo.processInfo.environment[String(key.dropFirst(4))]
    }
    // The drawing half. Only a self-drawing renderer (Isomer's
    // `MetalRenderer`) implements these, over Metal. The service
    // bridges (Windows, Linux, wasm, Android) are wrapped by it for their
    // services alone and never receive a draw call, so they inherit these
    // no-ops instead of carrying dead stubs.
    public func beginFrame(width: Double, height: Double) {}
    public func endFrame() {}
    public func fillRect(_ rect: CGRect, cornerRadius: Double, color: HostColor) {}
    public func strokeRect(_ rect: CGRect, cornerRadius: Double, lineWidth: Double, color: HostColor) {}
    public func fillGradient(_ rect: CGRect, cornerRadius: Double, gradientJSON: String) {}
    public func drawShadow(
        _ rect: CGRect, cornerRadius: Double, color: HostColor, radius: Double, x: Double, y: Double
    ) {}
    public func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, family: String?, design: String?, color: HostColor, colors: [HostTextColor]) {
        drawText(text, in: rect, fontSize: fontSize, weight: weight, family: family, design: design, color: color)
    }
    public func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, family: String?, design: String?, color: HostColor) {
        drawText(text, in: rect, fontSize: fontSize, weight: weight, color: color)
    }
    public func drawText(
        _ text: String, in rect: CGRect, fontSize: Double, weight: Int, color: HostColor
    ) {}
    public func drawImage(
        _ source: String, isRemote: Bool, in dest: CGRect, clip: CGRect,
        cornerRadius: Double, opacity: Double
    ) {}
    public func drawImage(
        _ source: String, isRemote: Bool, in dest: CGRect, clip: CGRect,
        cornerRadius: Double, opacity: Double, tint: HostColor
    ) {
        drawImage(source, isRemote: isRemote, in: dest, clip: clip, cornerRadius: cornerRadius, opacity: opacity)
    }
    public func drawPath(
        _ subpaths: [[CGPoint]], closed: [Bool], fill: HostColor?, stroke: HostColor?, lineWidth: Double
    ) {}
    public func pushClip(_ rect: CGRect, cornerRadius: Double) {}
    public func popClip() {}
    public func beginBlur(_ radius: Double, in rect: CGRect) -> Bool { false }
    public func endBlur() {}
    public func blurBackdrop(_ rect: CGRect, cornerRadius: Double, radius: Double) -> Bool { false }

    public func rasterize(_ spec: String) -> [UInt8] { [] }
    public func drawHostView(
        id: String, kind: String, value: String, params: [String: String], in rect: CGRect
    ) -> Bool { false }
    public var darkWindowBackground: HostColor? { nil }
    public func now() -> Double { 0 }
    /// By default the frame clock is already wall time (epoch seconds).
    public func wallClock() -> Double { now() }
    public func setColorScheme(dark: Bool) {}
    public func beginHostViewSync() {}
    public func syncWebView(id: String, url: String, frame: CGRect) {}
    public var embedsWebViews: Bool { false }
    public func endWebView(id: String) {}
    public func syncNativeControl(id: String, kind: String, value: String, options: [String], frame: CGRect) {}
    public func endHostViewSync() {}
    public func pushTransform(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double) {}
    public func popTransform() {}
    public func openURL(_ url: String) {}
    public func platformCommand(_ key: String, _ value: String) {}
}

package protocol SymbolMeasuring {
    func symbolSize(_ name: String, fontSize: Double) -> CGSize?
}

/// A symbol as lines, on a square of 24 units with y down: what a host that
/// has no SF Symbols draws for one (shared/symbol_outlines).
package struct SymbolOutline: Sendable {
    package struct Point: Hashable, Sendable {
        package var x, y: Double
        package init(x: Double, y: Double) { self.x = x; self.y = y }
    }
    package struct Line: Hashable, Sendable {
        package var points: [Point]
        package var closed: Bool
        package init(points: [Point], closed: Bool) { self.points = points; self.closed = closed }
    }

    /// The square's side.
    package static let side = 24.0

    package let lines: [Line]
    /// Filled, by the non-zero rule, and stroked round; else stroked alone.
    package let filled: Bool
    /// What a filled one leaves open: lines stroked out of it, the closed
    /// ones whole.
    package let cut: [Line]

    package init(lines: [Line], filled: Bool, cut: [Line] = []) {
        self.lines = lines
        self.filled = filled
        self.cut = cut
    }

    /// The stroke's width, in the square's units.
    package func strokeWidth(bold: Bool) -> Double { filled ? 1.5 : bold ? 2.4 : 2 }
}

/// A host with outlines for the symbols the core has no drawing of.
package protocol SymbolOutlining {
    func symbolOutline(_ name: String) -> SymbolOutline?
}

/// A vector primitive in local coordinates. A group is composited at
/// full opacity first, so a faded thumb still occludes the track.
package struct CapsuleLayer: Hashable {
    package let x, y, width, height: Double
    package let fill: HostColor
    package let outline: HostColor?
    package let lineWidth: Double
    /// An explicit radius for a rounded rectangle, or nil for a full capsule.
    package let cornerRadius: Double?
    /// A different radius at the other end, for joined segments.
    /// Nil keeps both ends equal and uses the original pixel-snapped boxes.
    package let endRadius: Double?
    /// Additional compositing opacity of the label. The fallback colour
    /// already incorporates it when drawing without a separate label layer.
    package let labelOpacity: Double
    /// The first primitive may clip the whole group, as in a segmented picker.
    package enum Clip: Hashable { case none, group }
    package let clip: Clip

    package init(_ rect: CGRect, fill: HostColor, outline: HostColor?, lineWidth: Double,
                 cornerRadius: Double? = nil, endRadius: Double? = nil,
                 clip: Clip = .none, labelOpacity: Double = 1) {
        x = Double(rect.minX)
        y = Double(rect.minY)
        width = Double(rect.width)
        height = Double(rect.height)
        self.fill = fill
        self.outline = outline
        self.lineWidth = lineWidth
        self.cornerRadius = cornerRadius
        self.endRadius = endRadius
        self.labelOpacity = labelOpacity
        self.clip = clip
    }
}

/// Optional rasterization for platform vector paths. Returning false
/// keeps the shared drawing fallback, including in headless runs.
package protocol ControlRasterDrawing {
    func drawCapsules(in rect: CGRect, layers: [CapsuleLayer], opacity: Double) -> Bool
    /// A plain control title. Hosts can use an opaque plate to composite
    /// overlapping glyphs once, or attach a mask to the control's own layer.
    func drawControlText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, design: String?,
                         color: HostColor, background: HostColor?) -> Bool
    /// The image's opacity applies after its vector receives the tint.
    func drawSymbol(_ name: String, in rect: CGRect, fontSize: Double, color: HostColor, opacity: Double) -> Bool
    /// A symbol the host has an outline of (`SymbolOutlining`).
    func drawSymbolOutline(_ name: String, in rect: CGRect, bold: Bool, color: HostColor) -> Bool
}

extension ControlRasterDrawing {
    package func drawSymbolOutline(_ name: String, in rect: CGRect, bold: Bool, color: HostColor) -> Bool { false }
    package func drawControlText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, design: String?,
                                 color: HostColor, background: HostColor?) -> Bool { false }
}
