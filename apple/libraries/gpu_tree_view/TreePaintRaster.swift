// The gradient and shadow specifications emitted by MetalRenderer. Lengths
// are in points. A raw bitmap takes shadow offsets and blur in device units.
// A UIKit image renderer takes both in points.
import CoreGraphics
import Foundation

struct TreePaintRaster {
    let spec: [String: Any]

    private var blur: CGFloat { max(0, spec["blur"] as? Double ?? 0) }

    var size: CGSize {
        // MetalRenderer draws a shadow texture with two blur radii on each side.
        CGSize(width: max(1, spec["w"] as? Double ?? 1) + 4 * blur,
               height: max(1, spec["h"] as? Double ?? 1) + 4 * blur)
    }

    func draw(in context: CGContext, scale: CGFloat) {
        context.saveGState()
        defer { context.restoreGState() }
        let bounds = CGRect(origin: .zero, size: size)
        if spec["kind"] as? String == "shadow" {
            let corner = CGFloat(spec["corner"] as? Double ?? 0)
            let tint = CGColor(red: spec["r"] as? Double ?? 0, green: spec["g"] as? Double ?? 0,
                               blue: spec["b"] as? Double ?? 0, alpha: spec["a"] as? Double ?? 1)
            // Cast the shadow back onto the canvas from an opaque shape just
            // outside it. Only the tinted silhouette belongs in this texture.
            let shift = size.width + 1
            let source = bounds.insetBy(dx: 2 * blur, dy: 2 * blur).offsetBy(dx: -shift, dy: 0)
            context.setShadow(offset: CGSize(width: shift * scale, height: 0), blur: blur * scale, color: tint)
            context.setFillColor(gray: 0, alpha: 1)
            context.addPath(CGPath(roundedRect: source, cornerWidth: corner, cornerHeight: corner, transform: nil))
            context.fillPath()
            return
        }
        guard let gradient = spec["gradient"] as? [String: Any] else { return }
        let radius = CGFloat(spec["radius"] as? Double ?? 0)
        context.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.clip()
        Self.drawGradient(gradient, in: context, bounds: bounds)
    }

    private static func drawGradient(_ spec: [String: Any], in context: CGContext, bounds: CGRect) {
        guard let stops = spec["stops"] as? [[String: Any]] else { return }
        var components: [CGFloat] = []
        var locations: [CGFloat] = []
        for stop in stops {
            guard let rgba = stop["c"] as? [Double], rgba.count == 4,
                  let location = stop["l"] as? Double else { return }
            components.append(contentsOf: rgba.map { CGFloat($0) })
            locations.append(CGFloat(location))
        }
        let space = CGColorSpaceCreateDeviceRGB()
        guard !locations.isEmpty else { return }
        if locations.count == 1 || spec["kind"] as? String == "angular" {
            // Core Graphics has no conic fill. Keep the first stop as a fallback.
            context.setFillColor(red: components[0], green: components[1], blue: components[2], alpha: components[3])
            context.fill(bounds)
            return
        }
        guard let gradient = CGGradient(colorSpace: space, colorComponents: components,
                                        locations: locations, count: locations.count) else { return }
        func point(_ key: String) -> CGPoint {
            guard let p = spec[key] as? [Double], p.count == 2 else { return .zero }
            return .init(x: p[0] * bounds.width, y: p[1] * bounds.height)
        }
        let options: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        if spec["kind"] as? String == "radial" {
            let center = point("c")
            if let fractions = spec["ell"] as? [Double], fractions.count == 2 {
                context.translateBy(x: center.x, y: center.y)
                context.scaleBy(x: bounds.width, y: bounds.height)
                context.drawRadialGradient(gradient, startCenter: .zero, startRadius: fractions[0],
                                           endCenter: .zero, endRadius: fractions[1], options: options)
            } else {
                context.drawRadialGradient(gradient, startCenter: center, startRadius: spec["sr"] as? Double ?? 0,
                                           endCenter: center, endRadius: spec["er"] as? Double ?? 1, options: options)
            }
        } else {
            context.drawLinearGradient(gradient, start: point("p0"), end: point("p1"), options: options)
        }
    }
}
