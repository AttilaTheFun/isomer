// Textured triangles for the part of an image inside rounded clips. The
// scissor still handles rectangular clips. Keep the original destination
// for texture coordinates, including when aspect-fill overflows the frame.
package import Foundation
#if canImport(CoreGraphics)
package import CoreGraphics
#endif

// Logical coordinates to surface points. The drawing module also runs
// on platforms without CoreGraphics.
package struct DrawingTransform: Equatable, Sendable {
    package let a, b, c, d, e, f: Double

    package init(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.e = e
        self.f = f
    }

    package static let identity = Self(1, 0, 0, 1, 0, 0)

    package func composing(_ t: Self) -> Self {
        Self(a * t.a + c * t.b, b * t.a + d * t.b,
             a * t.c + c * t.d, b * t.c + d * t.d,
             a * t.e + c * t.f + e, b * t.e + d * t.f + f)
    }

    var determinant: Double { a * d - b * c }

    var inverse: Self? {
        let k = determinant
        guard k.isFinite, k != 0 else { return nil }
        return Self(d / k, -b / k, -c / k, a / k, (c * f - d * e) / k, (b * e - a * f) / k)
    }

    func point(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: a * x + c * y + e, y: b * x + d * y + f)
    }

    package func bounds(of rect: CGRect) -> CGRect {
        guard self != .identity else { return rect }
        guard determinant != 0, !rect.isEmpty else { return .zero }
        // Min/max contributions of the two axes give the bounds of
        // the four transformed corners, including reflections.
        let u = a * rect.size.width, v = c * rect.size.height
        let w = b * rect.size.width, h = d * rect.size.height
        let origin = point(rect.origin.x, rect.origin.y)
        return CGRect(x: origin.x + min(0, u) + min(0, v),
                      y: origin.y + min(0, w) + min(0, h),
                      width: abs(u) + abs(v), height: abs(w) + abs(h))
    }

    // Keep rasterized glyphs on pixel centres even inside translated layers.
    // Rotation and magnification need sampling, so preserve their geometry.
    package func textOrigin(_ point: CGPoint, scale: Double) -> CGPoint {
        guard a == 1, b == 0, c == 0, d == 1, scale > 0 else { return point }
        return CGPoint(x: ((point.x + e) * scale).rounded() / scale - e,
                       y: ((point.y + f) * scale).rounded() / scale - f)
    }

    package static func pixelBounds(_ rect: CGRect, scale: Double) -> CGRect {
        guard !rect.isEmpty else { return .zero }
        let x = floor(rect.origin.x * scale), y = floor(rect.origin.y * scale)
        return CGRect(x: x, y: y, width: ceil(rect.maxX * scale) - x, height: ceil(rect.maxY * scale) - y)
    }
}

package struct RoundedImageClip {
    let rect: CGRect
    let radius: CGFloat

    let transform: DrawingTransform

    package init(_ rect: CGRect, radius: CGFloat, transform: DrawingTransform = .identity) {
        self.transform = transform
        self.rect = rect
        self.radius = min(radius, min(rect.size.width, rect.size.height) / 2)
    }

    // The scissor handles straight edges. A run inside either central
    // strip never touches a round corner, even in a long list.
    package func needsClipping(_ dest: CGRect, image: DrawingTransform = .identity) -> Bool {
        guard image == transform, transform.determinant != 0 else { return true }
        let x = dest.origin.x - rect.origin.x, y = dest.origin.y - rect.origin.y
        return (x < radius || x + dest.size.width > rect.size.width - radius)
            && (y < radius || y + dest.size.height > rect.size.height - radius)
    }

    // Clip a convex polygon to the inside of each directed edge. Straight
    // segments join the quarter circles. Bound the chord error in pixels.
    private func intersect(_ polygon: inout [CGPoint], scale: CGFloat, inverse: DrawingTransform) {
        // Cut in the image’s local coordinates so the UVs remain unchanged.
        let local = inverse.composing(transform)
        guard radius > 0, local.determinant != 0 else { polygon.removeAll(); return }
        let winding: CGFloat = local.determinant < 0 ? -1 : 1
        let stretch = max(abs(transform.a) + abs(transform.c), abs(transform.b) + abs(transform.d))
        let steps = Int(min(64, max(2, ceil(sqrt(radius * scale * stretch * 2)))))
        let left = rect.origin.x + radius, right = rect.origin.x + rect.size.width - radius
        let top = rect.origin.y + radius, bottom = rect.origin.y + rect.size.height - radius
        let centers = [
            CGPoint(x: right, y: top), CGPoint(x: right, y: bottom),
            CGPoint(x: left, y: bottom), CGPoint(x: left, y: top),
        ]
        var a = local.point(left, rect.origin.y)
        var scratch = [CGPoint]()
        for (index, center) in centers.enumerated() {
            for i in 0...steps {
                let angle = (CGFloat(index - 1) + CGFloat(i) / CGFloat(steps)) * .pi / 2
                let b = local.point(center.x + radius * cos(angle), center.y + radius * sin(angle))
                let dx = b.x - a.x, dy = b.y - a.y
                if abs(dx) + abs(dy) < 0.00001 { continue }
                func side(_ p: CGPoint) -> CGFloat { winding * (dx * (p.y - a.y) - dy * (p.x - a.x)) }
                guard var previous = polygon.last else { return }
                var from = side(previous)
                scratch.removeAll(keepingCapacity: true)
                for point in polygon {
                    let to = side(point)
                    if (from < 0) != (to < 0) {
                        let t = from / (from - to)
                        scratch.append(CGPoint(x: previous.x + t * (point.x - previous.x),
                                               y: previous.y + t * (point.y - previous.y)))
                    }
                    if to >= 0 { scratch.append(point) }
                    previous = point
                    from = to
                }
                swap(&polygon, &scratch)
                a = b
            }
        }
    }

    package static func vertices(in dest: CGRect, clips: [Self], scale: CGFloat, image: DrawingTransform = .identity) -> [Float] {
        let w = dest.size.width, h = dest.size.height
        guard w > 0, h > 0, let inverse = image.inverse else { return [] }
        let x = dest.origin.x, y = dest.origin.y
        var points = [dest.origin, CGPoint(x: x + w, y: y), CGPoint(x: x + w, y: y + h), CGPoint(x: x, y: y + h)]
        for clip in clips {
            clip.intersect(&points, scale: scale, inverse: inverse)
            guard points.count >= 3 else { return [] }
        }
        var result = [Float]()
        result.reserveCapacity((points.count - 2) * 12)
        func add(_ point: CGPoint) {
            result.append(Float(point.x))
            result.append(Float(point.y))
            result.append(Float((point.x - x) / w))
            result.append(Float((point.y - y) / h))
        }
        for i in 2..<points.count {
            add(points[0])
            add(points[i - 1])
            add(points[i])
        }
        return result
    }

    /// Plain fills use a rectangle pipeline. Intersect their quads with
    /// circular clips in the same coordinates as pictures and glyphs.
    /// The scissor already handles the straight sides of the clip.
    package static func circleClipper(
        _ clips: [Self], scale: CGFloat, transform: DrawingTransform
    ) -> ((SIMD4<Float>) -> [Float]?)? {
        let discs = clips.filter { $0.rect.width == $0.rect.height && $0.radius * 2 == $0.rect.width }
        guard !discs.isEmpty else { return nil }
        return { quad in
            let bounds = CGRect(x: CGFloat(quad.x), y: CGFloat(quad.y), width: CGFloat(quad.z), height: CGFloat(quad.w))
            guard discs.contains(where: { $0.needsClipping(bounds, image: transform) }) else { return nil }
            return vertices(in: bounds, clips: discs, scale: scale, image: transform)
        }
    }
}
