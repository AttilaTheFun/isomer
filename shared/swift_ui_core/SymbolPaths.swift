// Stroke geometry for the draw walk. Layout still measures Image's fallback
// glyph, which may be much narrower than the line height on a desktop font.
import Foundation

struct SymbolPath {
    let lines: [[CGPoint]]
    let lineWidth: Double

    init?(name: String, in frame: CGRect) {
        guard name == "antenna.radiowaves.left.and.right" else { return nil }
        let scale = min(frame.width, frame.height) / 20
        guard scale > 0, scale.isFinite else { return nil }
        lineWidth = Double(2 * scale)
        lines = Self.antenna.map { line in
            line.map { point in
                CGPoint(x: frame.midX + point.x * scale, y: frame.midY + point.y * scale)
            }
        }
    }

    // A mast and beacon with two mirrored pairs of radio waves. The outer
    // strokes include a one-unit radius for the round caps of drawPath.
    private static let antenna: [[CGPoint]] = {
        let waves: [[CGPoint]] = [
            [CGPoint(x: 6, y: -9), CGPoint(x: 8, y: -7), CGPoint(x: 9, y: -4),
             CGPoint(x: 9, y: -2), CGPoint(x: 8, y: 1), CGPoint(x: 6, y: 3)],
            [CGPoint(x: 4, y: -6), CGPoint(x: 5, y: -4), CGPoint(x: 5, y: -2),
             CGPoint(x: 4, y: 0)],
        ]
        let mast: [[CGPoint]] = [
            [CGPoint(x: -4, y: 9), CGPoint(x: 0, y: -3), CGPoint(x: 4, y: 9)],
            [CGPoint(x: -3, y: 6), CGPoint(x: 3, y: 6)],
            [CGPoint(x: -1, y: -3), CGPoint(x: 1, y: -3)],
        ]
        return mast + waves + waves.map { line in line.map { CGPoint(x: -$0.x, y: $0.y) } }
    }()
}
