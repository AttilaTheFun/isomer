// The drawn and headless layouts share the draw walk's symbol catalogue.
import Foundation

enum DrawnSymbol: String {
    case appDashed = "app.dashed"
    case sidebar = "sidebar.left"
    case gearshape
    case antenna = "antenna.radiowaves.left.and.right"

    // Approximate the measured SwiftUI image frames at 13, 17 and 24 pt.
    // Round in logical points before stack placement, independent of DPI.
    func size(fontSize: CGFloat, scale: String?) -> CGSize {
        let factors: (CGFloat, CGFloat)
        switch self {
        case .appDashed, .gearshape:
            // The 17 pt toolbar uses a 20 pt medium gear. A 1.20 ratio
            // rounds to that size and stays within a point at 13 and 24.
            let side: CGFloat = scale == "small" ? 1 : scale == "large" ? 1.58 : 1.20
            factors = (side, side)
        case .sidebar: factors = (1.32, 1.06)
        case .antenna:
            switch scale {
            case "small": factors = (1, 0.90)
            case "large": factors = (1.56, 1.41)
            default: factors = (1.20, 1.07)
            }
        }
        return CGSize(width: (fontSize * factors.0).rounded(), height: (fontSize * factors.1).rounded())
    }
}

struct SymbolPath {
    let lines: [[CGPoint]]
    let lineWidth: Double

    init?(name: String, in frame: CGRect) {
        guard let symbol = DrawnSymbol(rawValue: name) else { return nil }
        let scale = min(frame.width, frame.height) / 20
        guard scale > 0, scale.isFinite else { return nil }
        lineWidth = Double(2 * scale)
        let geometry: [[CGPoint]]
        switch symbol {
        case .sidebar:
            geometry = [
                [CGPoint(x: -8, y: -8), CGPoint(x: 8, y: -8), CGPoint(x: 10, y: -7),
                 CGPoint(x: 11, y: -5), CGPoint(x: 11, y: 5), CGPoint(x: 10, y: 7),
                 CGPoint(x: 8, y: 8), CGPoint(x: -8, y: 8), CGPoint(x: -10, y: 7),
                 CGPoint(x: -11, y: 5), CGPoint(x: -11, y: -5), CGPoint(x: -10, y: -7),
                 CGPoint(x: -8, y: -8)],
                [CGPoint(x: -3, y: -8), CGPoint(x: -3, y: 8)],
            ]
        case .antenna: geometry = Self.antenna
        case .appDashed: geometry = Self.dashedSquare
        case .gearshape: geometry = Self.gear
        }
        lines = geometry.map { line in
            line.map { point in
                CGPoint(x: frame.midX + point.x * scale, y: frame.midY + point.y * scale)
            }
        }
    }

    // A rounded corner and two short strokes per side. Rotate the three
    // open subpaths together so the round caps leave equal gaps.
    private static let dashedSquare: [[CGPoint]] = {
        var side = [
            [CGPoint(x: -9, y: -5.5), CGPoint(x: -8.7, y: -6.9),
             CGPoint(x: -8, y: -8), CGPoint(x: -6.9, y: -8.7), CGPoint(x: -5.5, y: -9)],
            [CGPoint(x: -2.5, y: -9), CGPoint(x: -1.5, y: -9)],
            [CGPoint(x: 1.5, y: -9), CGPoint(x: 2.5, y: -9)],
        ]
        var lines: [[CGPoint]] = []
        for _ in 0 ..< 4 {
            lines += side
            side = side.map { line in line.map { CGPoint(x: -$0.y, y: $0.x) } }
        }
        return lines
    }()

    // Eight flat tooth tips around a circular bore. Close each contour by
    // repeating its first vertex, as the symbol stroke uses open subpaths.
    private static let gear: [[CGPoint]] = {
        func point(_ turn: Double, _ radius: Double) -> CGPoint {
            let angle = turn * 2 * Double.pi
            return CGPoint(x: radius * cos(angle), y: radius * sin(angle))
        }
        var rim: [CGPoint] = []
        for index in 0 ..< 8 {
            let turn = Double(index) / 8
            rim.append(point(turn - 0.033, 6.7))
            rim.append(point(turn - 0.022, 9))
            rim.append(point(turn + 0.022, 9))
            rim.append(point(turn + 0.033, 6.7))
        }
        rim.append(rim[0])
        let bore = (0 ... 20).map { point(Double($0) / 20, 3) }
        return [rim, bore]
    }()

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
