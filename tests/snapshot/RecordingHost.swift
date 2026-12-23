// A deterministic HostBridge that records the draw list as text, for golden
// snapshot tests. Text metrics are synthetic (no real font) so layout is
// reproducible across machines.

import IsomerCore
import IsomerSwiftUI

final class RecordingHost: HostBridge {
    var backdrops: [Double] = []
    var foreground: [Double] = []
    var blurRects: [CGRect] = []
    func blurBackdrop(_ rect: CGRect, cornerRadius: Double, radius: Double) -> Bool {
        backdrops.append(radius)
        return false
    }
    func beginBlur(_ radius: Double, in rect: CGRect) -> Bool {
        foreground.append(radius)
        blurRects.append(rect)
        return false
    }
    var time = 0.0
    func now() -> Double { time }
    var onText: ((String, CGRect) -> Void)?
    var measuredFaces: Set<String> = []
    var drawnFaces: Set<String> = []
    var onFill: ((CGRect, Double) -> Void)?
    private(set) var lines: [String] = []

    var output: String { lines.joined(separator: "\n") }

    // MARK: Deterministic metrics

    func measureText(_ text: String, fontSize: Double, weight: Int, family: String?,
                     design: String?, wrapWidth: Double?) -> CGSize {
        measuredFaces.insert(family ?? design ?? "system")
        return measureText(text, fontSize: fontSize, weight: weight, wrapWidth: wrapWidth)
    }

    func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize {
        let charWidth = fontSize * 0.6
        let lineHeight = fontSize * 1.3
        if let wrap = wrapWidth, charWidth * Double(text.count) > wrap, charWidth > 0 {
            let perLine = max(1, Int(wrap / charWidth))
            let lineCount = max(1, (text.count + perLine - 1) / perLine)
            return CGSize(width: wrap, height: Double(lineCount) * lineHeight)
        }
        return CGSize(width: charWidth * Double(text.count), height: lineHeight)
    }

    func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus {
        .ready(CGSize(width: 100, height: 100))
    }

    // MARK: Recorded draw calls

    func beginFrame(width: Double, height: Double) {}

    func fillRect(_ rect: CGRect, cornerRadius: Double, color: HostColor) {
        onFill?(rect, cornerRadius)
        lines.append("fillRect \(r(rect)) r\(n(cornerRadius)) \(c(color))")
    }

    func strokeRect(_ rect: CGRect, cornerRadius: Double, lineWidth: Double, color: HostColor) {
        lines.append("strokeRect \(r(rect)) r\(n(cornerRadius)) w\(n(lineWidth)) \(c(color))")
    }

    func fillGradient(_ rect: CGRect, cornerRadius: Double, gradientJSON: String) {
        lines.append("gradient \(r(rect)) r\(n(cornerRadius))")
    }

    func drawShadow(_ rect: CGRect, cornerRadius: Double, color: HostColor, radius: Double, x: Double, y: Double) {
        lines.append("shadow \(r(rect)) r\(n(cornerRadius)) blur\(n(radius)) d(\(n(x)),\(n(y))) \(c(color))")
    }

    private(set) var textFrames: [String: CGRect] = [:]
    private(set) var textTints: [String: String] = [:]
    private(set) var fills: [String] = []
    private(set) var strokes: [(points: [CGPoint], width: Double, tint: String, subpathCount: Int)] = []

    func drawPath(_ subpaths: [[CGPoint]], closed: [Bool], fill: HostColor?, stroke: HostColor?, lineWidth: Double) {
        if let fill { fills.append(c(fill)) }
        if let stroke { strokes.append((subpaths.flatMap { $0 }, lineWidth, c(stroke), subpaths.count)) }
    }

    func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int,
                  family: String?, design: String?, color: HostColor) {
        drawnFaces.insert(family ?? design ?? "system")
        drawText(text, in: rect, fontSize: fontSize, weight: weight, color: color)
    }

    func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, color: HostColor) {
        textFrames[text] = rect
        textTints[text] = c(color)
        lines.append("text \"\(text)\" \(r(rect)) s\(n(fontSize)) w\(weight) \(c(color))")
        onText?(text, rect)
    }

    func drawImage(_ source: String, isRemote: Bool, in dest: CGRect, clip: CGRect, cornerRadius: Double, opacity: Double) {
        lines.append("image \(source) dest\(r(dest)) clip\(r(clip)) r\(n(cornerRadius))")
    }

    func pushClip(_ rect: CGRect, cornerRadius: Double) {
        lines.append("pushClip \(r(rect)) r\(n(cornerRadius))")
    }

    func popClip() {
        lines.append("popClip")
    }

    func syncHostViews(_ viewsJSON: String) {
        if viewsJSON != "[]" { lines.append("hostViews \(viewsJSON)") }
    }

    func endFrame() {}
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double) {}
    func endTextInput() {}
    func scheduleRender() {}
    func log(_ message: String) {}

    // MARK: Formatting helpers (stable, low-precision)

    private func n(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }

    private func r(_ rect: CGRect) -> String {
        "(\(n(rect.minX)),\(n(rect.minY)),\(n(rect.width)),\(n(rect.height)))"
    }

    private func c(_ color: HostColor) -> String {
        func hex(_ v: Double) -> String {
            let byte = Int((max(0, min(1, v)) * 255).rounded())
            let s = String(byte, radix: 16)
            return s.count == 1 ? "0" + s : s
        }
        return "#\(hex(color.red))\(hex(color.green))\(hex(color.blue))\(hex(color.opacity))"
    }
}
