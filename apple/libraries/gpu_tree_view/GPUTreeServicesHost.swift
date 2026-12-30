// Native font metrics, text and image rasters for the Metal tree host.
import Foundation
import CoreText
import ImageIO
#if os(macOS)
import AppKit
private typealias HostFont = NSFont
private typealias HostFontDescriptor = NSFontDescriptor
private typealias HostColor = NSColor
private typealias HostImage = NSImage
#else
import UIKit
private typealias HostFont = UIFont
private typealias HostFontDescriptor = UIFontDescriptor
private typealias HostColor = UIColor
private typealias HostImage = UIImage
#endif
public import IsomerSwiftUI

private typealias CFSize = CoreFoundation.CGSize
private typealias CFRect = CoreFoundation.CGRect

// A control title carries two alphas. The text ink is applied while
// rasterizing the monochrome glyph, then the layer fades as a unit.
// Round fractional coverage up so an antialiased edge survives tinting.
enum ControlGlyph {
    static func mask(_ rgba: [UInt8], alpha: UInt8) -> [UInt8] {
        guard alpha != 255 else { return rgba }
        var result = rgba
        for i in stride(from: 3, to: result.count, by: 4) {
            let coverage = UInt8((Int(result[i]) * Int(alpha) + 254) / 255)
            result[i - 3] = coverage
            result[i - 2] = coverage
            result[i - 1] = coverage
            result[i] = coverage
        }
        return result
    }

    #if arch(arm64)
    // The backdrop has already been written to an 8-bit attachment.
    // If that write could round a channel, use the live backdrop instead.
    static func exactBackdrop(_ rgb: SIMD3<Double>) -> Bool {
        let bytes = rgb * 255
        return bytes.min() >= 0 && bytes.max() <= 255 && bytes == bytes.rounded(.toNearestOrEven)
    }

    // Only valid over a uniform, opaque plate. Leave holes transparent so
    // the rectangular glyph texture cannot paint outside the capsule.
    static func composite(_ rgba: [UInt8], ink: SIMD3<Double>, alpha: UInt8,
                          opacity: Double, plate: SIMD3<UInt8>) -> [UInt8] {
        guard !rgba.isEmpty else { return [] }
        let bounded = ink.clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 1))
        let foreground = SIMD3<Float>(SwiftUIControlCalibration.ink(bounded))
        let background = SIMD3<Float>(plate) / 255
        let fade = Float(SwiftUIControlCalibration.maskAlpha(opacity)) / 255
        guard alpha > 0, fade > 0 else { return [UInt8](repeating: 0, count: rgba.count) }

        // Compute each possible coverage once per raster. The ink alpha
        // applies in byte space before the separate half-precision fade.
        var colors = [SIMD4<UInt8>](repeating: .zero, count: 256)
        for k in 1...255 {
            let coverage = Float((k * Int(alpha) + 254) / 255) / 255
            let a = SwiftUIControlCalibration.fadedCoverage(coverage, fade: fade)
            let rgb = foreground * a + background * (1 - a)
            let bytes = SIMD3<UInt8>((rgb * 255).rounded(.toNearestOrEven))
            colors[k] = SIMD4(bytes, 255)
        }

        var result = [UInt8](repeating: 0, count: rgba.count)
        for i in stride(from: 3, to: rgba.count, by: 4) {
            let color = colors[Int(rgba[i])]
            result[i - 3] = color.x
            result[i - 2] = color.y
            result[i - 1] = color.z
            result[i] = color.w
        }
        return result
    }
    #endif
}

// MARK: - Host services (measurement and rasterization)

final class GPUTreeServicesHost: HostBridge {
    private struct Face: Hashable {
        var size: Double
        var weight: Int
        var family: String?
        var design: String?
    }
    private var heights: [Face: Double] = [:]
    #if os(iOS)
    fileprivate var systemFills = [String: SIMD3<Double>]()
    #endif

    var displayScale: () -> Double = { 1 }

    private func font(size: Double, weight: Int, family: String?, design: String?) -> HostFont {
        // Font.custom supplies a font name, such as Avenir-Book.
        if let family, let custom = HostFont(name: family, size: size) { return custom }
        let uiWeight: HostFont.Weight
        switch weight {
        case ..<350: uiWeight = .light
        case ..<450: uiWeight = .regular
        case ..<550: uiWeight = .medium
        case ..<650: uiWeight = .semibold
        default: uiWeight = .bold
        }
        let base = HostFont.systemFont(ofSize: size, weight: uiWeight)
        let descriptor = base.fontDescriptor
        let face: HostFontDescriptor?
        switch design {
        case "monospaced": face = descriptor.withDesign(.monospaced)
        case "rounded": face = descriptor.withDesign(.rounded)
        case "serif": face = descriptor.withDesign(.serif)
        default: return base
        }
        guard let face else { return base }
        #if os(macOS)
        return HostFont(descriptor: face, size: size) ?? base
        #else
        return HostFont(descriptor: face, size: size)
        #endif
    }

    func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize {
        measureText(text, fontSize: fontSize, weight: weight, family: nil, design: nil, wrapWidth: wrapWidth)
    }

    func measureText(_ text: String, fontSize: Double, weight: Int, family: String?, wrapWidth: Double?) -> CGSize {
        measureText(text, fontSize: fontSize, weight: weight, family: family, design: nil, wrapWidth: wrapWidth)
    }

    func measureText(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?, wrapWidth: Double?) -> CGSize {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font(size: fontSize, weight: weight, family: family, design: design),
        ]
        let bounds = CFSize(
            width: wrapWidth ?? Double.greatestFiniteMagnitude,
            height: Double.greatestFiniteMagnitude)
        let rect = (text as NSString).boundingRect(
            with: bounds, options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
        // Use the height the text occupies in its texture. Estimating a
        // line count and applying a second line spacing adds empty space
        // above and below long listings. Only an empty text needs a minimum.
        #if os(iOS)
        let scale = max(1, displayScale())
        #else
        let scale = 1.0
        #endif
        return CGSize(width: ceil(rect.width * scale) / scale,
                      height: text.isEmpty ? fontSize * 1.3 : ceil(rect.height * scale) / scale)
    }

    func textAdvance(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?) -> Double {
        let face = font(size: fontSize, weight: weight, family: family, design: design)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: face]))
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    func textLineHeight(fontSize: Double, weight: Int, family: String?, design: String?) -> Double {
        let key = Face(size: fontSize, weight: weight, family: family, design: design)
        if let height = heights[key] { return height }
        let face = font(size: fontSize, weight: weight, family: family, design: design)
        // The distance between baselines need not equal the ink height
        // or NSLayoutManager's integer default. Measure before rounding.
        let bounds = CFSize(width: Double.greatestFiniteMagnitude, height: Double.greatestFiniteMagnitude)
        func height(_ sample: NSString) -> Double {
            sample.boundingRect(with: bounds, options: [.usesLineFragmentOrigin],
                                attributes: [.font: face], context: nil).height
        }
        let advance = height("Ag\nAg") - height("Ag")
        if heights.count >= 256 { heights.removeAll(keepingCapacity: true) }
        let result = advance > 0 ? advance : fontSize * 1.3
        heights[key] = result
        return result
    }

    // Ask Core Text for insertion positions on the fully shaped line.
    // Measuring “A” on its own misses the kerning it gets in “AV”.
    var caretPositions: HostCaretPositions? {
        { [weak self] text, size, weight, family, design in
            guard let self else { return nil }
            let face = self.font(size: size, weight: weight, family: family, design: design)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: face]))
            return (Array(text.indices) + [text.endIndex]).map { index in
                Double(CTLineGetOffsetForStringIndex(line, index.utf16Offset(in: text), nil))
            }
        }
    }

    // MARK: Images

    /// Decoded images by source: the app bundle's assets by name, remote
    /// ones loaded once (a frame is scheduled when one arrives).
    private var images: [String: HostImage] = [:]
    private var loading: Set<String> = []
    private var failed: Set<String> = []

    // AppKit can also open vector documents that SwiftUI's AsyncImage
    // rejects. For local URLs, use the first raster frame, like the draw pass.
    private func localImage(_ source: String) -> HostImage? {
        guard let url = URL(string: source), url.isFileURL || url.scheme?.lowercased() == "data" else {
            return HostImage(named: source) ?? HostImage(contentsOfFile: source)
        }
        guard let data = try? Data(contentsOf: url),
              let frames = CGImageSourceCreateWithData(data as CFData, nil),
              let first = CGImageSourceCreateImageAtIndex(frames, 0, nil)
        else { return nil }
        #if os(macOS)
        return NSImage(cgImage: first, size: .zero)
        #else
        return UIImage(cgImage: first)
        #endif
    }

    func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus {
        if let image = images[source] { return .ready(CGSize(width: Double(image.size.width), height: Double(image.size.height))) }
        if failed.contains(source) { return .failed }
        if !isRemote {
            guard let image = localImage(source) else {
                failed.insert(source)
                return .failed
            }
            images[source] = image
            return .ready(CGSize(width: Double(image.size.width), height: Double(image.size.height)))
        }
        guard !loading.contains(source), let url = URL(string: source) else { return .loading }
        loading.insert(source)
        Task { @MainActor [weak self] in
            let image = (try? await URLSession.shared.data(from: url)).flatMap { HostImage(data: $0.0) }
            guard let self else { return }
            self.loading.remove(source)
            if let image { self.images[source] = image } else { self.failed.insert(source) }
            self.onScheduleRender?()
        }
        return .loading
    }

    /// Rasterize MetalRenderer specs ([w u32][h u32][premultiplied RGBA8…]).
    func rasterize(_ spec: String) -> [UInt8] {
        guard let data = spec.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let kind = json["kind"] as? String
        else { return [] }
        let scale = max(1, CGFloat(displayScale()))

        func pack(_ cg: CGImage) -> [UInt8] {
            let width = cg.width
            let height = cg.height
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let context = CGContext(
                data: &pixels, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(cg, in: CFRect(x: 0, y: 0, width: Double(width), height: Double(height)))
            var out = [UInt8]()
            out.reserveCapacity(8 + pixels.count)
            for value in [UInt32(width), UInt32(height)] {
                out.append(UInt8(value & 0xFF))
                out.append(UInt8((value >> 8) & 0xFF))
                out.append(UInt8((value >> 16) & 0xFF))
                out.append(UInt8((value >> 24) & 0xFF))
            }
            out.append(contentsOf: pixels)
            return out
        }

        func raster(size: CFSize, draw: () -> Void) -> [UInt8] {
            guard size.width > 0, size.height > 0 else { return [] }
            #if os(macOS)
            let width = Int(ceil(size.width * scale)), height = Int(ceil(size.height * scale))
            guard let bitmap = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return [] }
            // Match the top-left point space used for placement in Metal.
            bitmap.translateBy(x: 0, y: CGFloat(height))
            bitmap.scaleBy(x: scale, y: -scale)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
            draw()
            guard let cg = bitmap.makeImage() else { return [] }
            #else
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in draw() }
            guard let cg = image.cgImage else { return [] }
            #endif
            return pack(cg)
        }

        func color(_ r: Any?, _ g: Any?, _ b: Any?, _ a: Any?) -> HostColor {
            HostColor(
                red: CGFloat((r as? Double) ?? 0), green: CGFloat((g as? Double) ?? 0),
                blue: CGFloat((b as? Double) ?? 0), alpha: CGFloat((a as? Double) ?? 1))
        }

        switch kind {
        #if os(iOS) || os(macOS)
        case "capsules":
            guard let width = json["w"] as? Int, let height = json["h"] as? Int,
                  width > 0, height > 0, width <= 2304, height <= 512,
                  let paths = json["layers"] as? [[String: Any]],
                  let alpha = json["alpha"] as? Double else { return [] }
            let size = CFSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
            var pixels = raster(size: size) {
                #if os(macOS)
                guard let context = NSGraphicsContext.current?.cgContext else { return }
                #else
                guard let context = UIGraphicsGetCurrentContext() else { return }
                #endif
                // Clip the selected segment to the same rounded plate as the background.
                let clipped = paths.first?["clip"] as? String == "group"
                if clipped { context.saveGState() }
                defer { if clipped { context.restoreGState() } }
                for path in paths {
                    guard let box = path["box"] as? [Double], box.count == 4,
                          let c = path["fill"] as? [Double], c.count == 4 else { continue }
                    let rect = CFRect(x: box[0] / scale, y: box[1] / scale,
                                      width: box[2] / scale, height: box[3] / scale)
                    let ink = color(c[0], c[1], c[2], c[3]).cgColor
                    let radius = min(rect.width, rect.height) / 2
                    if clipped {
                        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius,
                                               cornerHeight: radius, transform: nil))
                        if path["clip"] != nil {
                            context.clip()
                            context.setFillColor(ink)
                            context.fill(rect)
                        } else {
                            context.setFillColor(ink)
                            context.fillPath()
                        }
                        continue
                    }
                    let layer = CALayer()
                    layer.frame = rect
                    layer.contentsScale = scale
                    layer.backgroundColor = ink
                    layer.cornerRadius = radius
                    layer.cornerCurve = .continuous
                    context.saveGState()
                    context.translateBy(x: layer.frame.minX, y: layer.frame.minY)
                    layer.render(in: context)
                    context.restoreGState()
                }
            }
            if alpha < 1 {
                for i in 8..<pixels.count { pixels[i] = UInt8((Double(pixels[i]) * max(0, alpha)).rounded()) }
            }
            return pixels
        #endif
        #if os(iOS)
        case "symbol":
            guard let name = json["name"] as? String,
                  let width = json["w"] as? Double, let height = json["h"] as? Double,
                  let points = json["size"] as? Double,
                  let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: points))
            else { return [] }
            let size = CFSize(width: width, height: height)
            return raster(size: size) {
                image.withTintColor(.white, renderingMode: .alwaysOriginal).draw(in: CFRect(origin: .zero, size: size))
            }
        #endif
        case "image":
            guard let source = json["source"] as? String, let image = images[source] else { return [] }
            #if os(macOS)
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
            #else
            guard let cg = image.cgImage else { return [] }
            #endif
            return pack(cg)
        case "text":
            let text = json["text"] as? String ?? ""
            let size = json["size"] as? Double ?? 17
            let weight = json["weight"] as? Int ?? 400
            let wrap = json["wrap"] as? Double ?? 0
            let textColor = color(json["r"], json["g"], json["b"], json["a"])
            // SwiftUI applies translucent text color to a glyph's coverage
            // before premultiplication. Drawing directly with a translucent
            // UIColor rounds the premultiplied channels a second time.
            #if os(iOS) && arch(arm64)
            let alpha = (json["a"] as? Double) ?? 1
            let mask = alpha > 0 && alpha < 1 && json["colors"] == nil
            #else
            let mask = false
            #endif
            var face = font(size: size, weight: weight, family: json["family"] as? String, design: json["design"] as? String)
            #if os(iOS)
            if json["label"] as? String == "segment" {
                // The system's segmented titles use a higher optical grade
                // at the same size, weight and advances. The GRAD axis is
                // ignored when unavailable on a replacement font.
                let axes = SwiftUIControlCalibration.segmentVariation(weight: weight)
                let variation = UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String)
                let descriptor = face.fontDescriptor.addingAttributes([variation: axes])
                face = UIFont(descriptor: descriptor, size: face.pointSize)
            }
            #endif
            let attributes: [NSAttributedString.Key: Any] = [
                .font: face,
                .foregroundColor: mask ? HostColor.white : textColor,
            ]
            let bounds = CFSize(
                width: wrap > 0 ? wrap + 1 : Double.greatestFiniteMagnitude,
                height: Double.greatestFiniteMagnitude)
            let rect = (text as NSString).boundingRect(
                with: bounds, options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
            let sizePts = CFSize(width: ceil(rect.width) + 1, height: ceil(rect.height))
            var result = raster(size: sizePts) {
                var frame = CFRect(origin: .zero, size: sizePts)
                #if os(iOS)
                // UIKit places the baseline at the next integral pixel.
                // SwiftUI rounds the ascent to the nearest display pixel.
                if let face = attributes[.font] as? HostFont {
                    let ascent = face.ascender * scale
                    frame.origin.y = (ascent.rounded() - ceil(ascent)) / scale
                }
                // A centered control title has a pixel-aligned box but
                // retains its fractional left bearing inside that box.
                if json["label"] != nil {
                    frame.origin.x = (ceil(rect.width * scale) / scale - rect.width) / 2
                }
                #endif
                guard let runs = json["colors"] as? [[Any]], !runs.isEmpty else {
                    (text as NSString).draw(with: frame, options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
                    return
                }
                let styled = NSMutableAttributedString(string: text, attributes: attributes)
                styled.beginEditing()
                for run in runs {
                    guard run.count == 6, let start = run[0] as? Int, let length = run[1] as? Int,
                          start >= 0, length > 0, length <= styled.length, start <= styled.length - length else { continue }
                    styled.addAttribute(.foregroundColor, value: color(run[2], run[3], run[4], run[5]),
                                        range: NSRange(location: start, length: length))
                }
                styled.endEditing()
                styled.draw(with: frame, options: [.usesLineFragmentOrigin], context: nil)
            }
            #if os(iOS) && arch(arm64)
            if mask {
                func channel(_ key: String) -> Double { min(1, max(0, (json[key] as? Double) ?? 0)) }
                let channels = SwiftUIControlCalibration.ink(SIMD3(channel("r"), channel("g"), channel("b")))
                for pixel in stride(from: 8, to: result.count, by: 4) {
                    let coverage = ceil(Double(result[pixel + 3]) * alpha)
                    result[pixel + 3] = UInt8(coverage)
                    for i in 0..<3 {
                        result[pixel + i] = UInt8((channels[i] * coverage).rounded())
                    }
                }
            }
            #endif
            return result
        case "gradient", "shadow":
            let paint = TreePaintRaster(spec: json)
            return raster(size: paint.size) {
                #if os(macOS)
                guard let context = NSGraphicsContext.current?.cgContext else { return }
                paint.draw(in: context, scale: scale)
                #else
                guard let context = UIGraphicsGetCurrentContext() else { return }
                // UIGraphicsImageRenderer already scales shadow offsets and
                // blur. Scaling again casts the silhouette outside the image.
                paint.draw(in: context, scale: 1)
                #endif
            }
        default:
            return []
        }
    }

    func syncHostViews(_ viewsJSON: String) {}
    weak var treeView: GPUTreeView?

    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double) {
        beginTextInput(text, in: rect, fontSize: fontSize, secure: false, multiline: false, monospaced: false)
    }

    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                        secure: Bool, multiline: Bool, monospaced: Bool) {
        beginTextInput(text, in: rect, fontSize: fontSize, secure: secure,
                       multiline: multiline, monospaced: monospaced, drawn: false)
    }
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                        secure: Bool, multiline: Bool, monospaced: Bool, drawn: Bool) {
        MainActor.assumeIsolated {
            treeView?.beginEditing(text: text, rect: rect, fontSize: fontSize,
                                   secure: secure, multiline: multiline, monospaced: monospaced, drawn: drawn)
        }
    }

    func setTextSelection(_ text: String, start: Int, end: Int) {
        MainActor.assumeIsolated { treeView?.setSelection(text, start: start, end: end) }
    }

    /// The process's environment, as every host's, and the system's Reduce
    /// Motion.
    func hostValue(_ key: String) -> String? {
        if key.hasPrefix("env:") { return ProcessInfo.processInfo.environment[String(key.dropFirst(4))] }
        guard key == "reduceMotion" else { return nil }
        return MainActor.assumeIsolated {
            #if os(macOS)
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? "1" : "0"
            #else
            UIAccessibility.isReduceMotionEnabled ? "1" : "0"
            #endif
        }
    }

    func platformCommand(_ key: String, _ value: String) {
        guard key == "copy" else { return }
        MainActor.assumeIsolated {
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            #else
            UIPasteboard.general.string = value
            #endif
        }
    }

    func endTextInput() {
        MainActor.assumeIsolated { treeView?.endEditingField() }
    }

    var onScheduleRender: (() -> Void)?

    func scheduleRender() {
        MainActor.assumeIsolated { onScheduleRender?() }
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    var darkWindowBackground: IsomerSwiftUI.HostColor? {
        .init(red: 0, green: 0, blue: 0, opacity: 1)
    }
    #endif
    func now() -> Double { Foundation.Date().timeIntervalSince1970 }

    func log(_ message: String) { NSLog("%@", message) }
}

#if os(iOS)
extension GPUTreeServicesHost: IsomerSwiftUI.SymbolMeasuring {
    func symbolSize(_ name: String, fontSize: Double) -> CGSize? {
        let config = UIImage.SymbolConfiguration(pointSize: fontSize)
        guard let image = UIImage(systemName: name, withConfiguration: config) else { return nil }
        return CGSize(width: Double(image.size.width), height: Double(image.size.height))
    }
}
#endif

#if os(iOS)
extension GPUTreeServicesHost: SystemFillResolving {
    func systemFill(_ name: String, dark: Bool) -> SIMD3<Double>? {
        let key = (dark ? "dark/" : "light/") + name
        if let value = systemFills[key] { return value }
        let color: UIColor
        switch name {
        case "red": color = .systemRed
        case "orange": color = .systemOrange
        case "yellow": color = .systemYellow
        case "green": color = .systemGreen
        case "mint": color = .systemMint
        case "teal": color = .systemTeal
        case "cyan": color = .systemCyan
        case "blue", "accentColor": color = .systemBlue
        case "indigo": color = .systemIndigo
        case "purple": color = .systemPurple
        case "pink": color = .systemPink
        case "brown": color = .systemBrown
        default: return nil
        }
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let rgb = color.resolvedColor(with: traits).cgColor.converted(
                to: space, intent: .defaultIntent, options: nil)?.components,
              rgb.count >= 3 else { return nil }
        let result = SIMD3(Double(rgb[0]), Double(rgb[1]), Double(rgb[2]))
        systemFills[key] = result
        return result
    }
}
#endif
