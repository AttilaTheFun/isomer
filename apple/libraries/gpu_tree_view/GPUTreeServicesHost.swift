// Native font metrics, text and image rasters for the Metal tree host.
import Foundation
#if os(macOS)
import AppKit
private typealias HostFont = NSFont
private typealias HostColor = NSColor
private typealias HostImage = NSImage
#else
import UIKit
private typealias HostFont = UIFont
private typealias HostColor = UIColor
private typealias HostImage = UIImage
#endif
public import IsomerSwiftUI

private typealias CFSize = CoreFoundation.CGSize
private typealias CFRect = CoreFoundation.CGRect

// MARK: - Host services (measurement and rasterization)

final class GPUTreeServicesHost: HostBridge {
    static let lineHeight: CGFloat = 1.3

    var displayScale: () -> Double = { 1 }

    private func font(size: Double, weight: Int) -> HostFont {
        let uiWeight: HostFont.Weight
        switch weight {
        case ..<350: uiWeight = .light
        case ..<450: uiWeight = .regular
        case ..<550: uiWeight = .medium
        case ..<650: uiWeight = .semibold
        default: uiWeight = .bold
        }
        return .systemFont(ofSize: size, weight: uiWeight)
    }

    func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize {
        let attributes: [NSAttributedString.Key: Any] = [.font: font(size: fontSize, weight: weight)]
        let bounds = CFSize(
            width: wrapWidth ?? Double.greatestFiniteMagnitude,
            height: Double.greatestFiniteMagnitude)
        let rect = (text as NSString).boundingRect(
            with: bounds, options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
        let lines = max(1.0, ((rect.height) / (fontSize * 1.2)).rounded())
        return CGSize(width: Double(ceil(rect.width)), height: lines * fontSize * Self.lineHeight)
    }

    // MARK: Images

    /// Decoded images by source: the app bundle's assets by name, remote
    /// ones loaded once (a frame is scheduled when one arrives).
    private var images: [String: HostImage] = [:]
    private var loading: Set<String> = []
    private var failed: Set<String> = []

    func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus {
        if let image = images[source] { return .ready(CGSize(width: Double(image.size.width), height: Double(image.size.height))) }
        if failed.contains(source) { return .failed }
        if !isRemote {
            guard let image = HostImage(named: source) ?? HostImage(contentsOfFile: source) else {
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
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font(size: size, weight: weight), .foregroundColor: textColor,
            ]
            let bounds = CFSize(
                width: wrap > 0 ? wrap + 1 : Double.greatestFiniteMagnitude,
                height: Double.greatestFiniteMagnitude)
            let rect = (text as NSString).boundingRect(
                with: bounds, options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
            let sizePts = CFSize(width: ceil(rect.width) + 1, height: ceil(rect.height))
            return raster(size: sizePts) {
                (text as NSString).draw(
                    with: CFRect(origin: .zero, size: sizePts),
                    options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
            }
        case "gradient", "shadow":
            let w = json["w"] as? Double ?? 1
            let h = json["h"] as? Double ?? 1
            let sizePts = CFSize(width: max(w, 1), height: max(h, 1))
            let fill = color(json["r"], json["g"], json["b"], json["a"])
            return raster(size: sizePts) {
                fill.setFill()
                #if os(macOS)
                NSBezierPath(rect: CFRect(origin: .zero, size: sizePts)).fill()
                #else
                UIRectFill(CFRect(origin: .zero, size: sizePts))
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
        MainActor.assumeIsolated {
            treeView?.beginEditing(text: text, rect: rect, fontSize: fontSize,
                                   secure: secure, multiline: multiline, monospaced: monospaced)
        }
    }

    func endTextInput() {
        MainActor.assumeIsolated { treeView?.endEditingField() }
    }

    var onScheduleRender: (() -> Void)?

    func scheduleRender() {
        MainActor.assumeIsolated { onScheduleRender?() }
    }

    func now() -> Double { Foundation.Date().timeIntervalSince1970 }

    func log(_ message: String) { NSLog("%@", message) }
}
