// The drawn and headless layouts share the draw walk's symbol catalogue.
import Foundation
internal import IsomerSwiftUI

enum DrawnSymbol: String {
    case appDashed = "app.dashed"
    case sidebar = "sidebar.left"
    case folder, trash, paperplane, magnifyingglass
    case star = "star.fill"
    case heart = "heart.fill"
    case bolt = "bolt.fill"
    case leaf = "leaf.fill"
    case cloud = "cloud.sun.fill"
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
        case .folder, .trash, .paperplane, .magnifyingglass, .star, .heart, .bolt, .leaf, .cloud:
            let side: CGFloat = scale == "small" ? 0.82 : scale == "large" ? 1.32 : 1
            switch self {
            case .folder: factors = (1.2 * side, side)
            case .cloud: factors = (1.45 * side, 1.15 * side)
            case .bolt: factors = (0.99 * side, 1.15 * side)
            default: factors = (1.1 * side, 1.1 * side)
            }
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
    let filled: Bool
    let lineWidth: Double

    init?(name: String, in frame: CGRect) {
        guard let symbol = DrawnSymbol(rawValue: name) else { return nil }
        let scale = min(frame.width, frame.height) / 20
        guard scale > 0, scale.isFinite else { return nil }
        filled = symbol.rawValue.hasSuffix(".fill")
        lineWidth = Double((symbol == .folder ? 1.65 : 2) * scale)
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
        case .folder: geometry = Self.folder
        case .trash: geometry = Self.trash
        case .paperplane: geometry = Self.plane
        case .magnifyingglass: geometry = Self.magnifier
        case .star: geometry = Self.star
        case .heart: geometry = Self.heart
        case .bolt: geometry = Self.bolt
        case .leaf: geometry = Self.leaf
        case .cloud: geometry = Self.cloud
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

    // Original outlines on a twenty-unit grid. Keep the stroke caps
    // inside the measured symbol frame, including at caption sizes.
    private static func points(_ xy: [(CGFloat, CGFloat)]) -> [CGPoint] {
        xy.map { CGPoint(x: $0.0, y: $0.1) }
    }

    private static let folder = [
        points([(-10,-6),(-9.5,-8),(-8,-8.5),(-3,-8.5),(0,-6),(8,-6),
                (10,-5.5),(10.5,-4),(10.5,6.5),(10,8),(8.5,8.5),
                (-8.5,8.5),(-10,8),(-10.5,6.5),(-10.5,-6),(-10,-6)]),
        points([(-10,-3),(10,-3)]),
    ]
    private static let trash = [
        points([(-7,-6),(-6,7),(-5,9),(5,9),(6,7),(7,-6)]),
        points([(-8.5,-6),(8.5,-6)]),
        points([(-3,-6),(-2,-9),(2,-9),(3,-6)]),
        points([(-2,-3),(-2,5)]), points([(2,-3),(2,5)]),
    ]
    private static let plane = [
        points([(-9,-2),(9,-9),(3,9),(-1,2),(-9,-2)]), points([(-1,2),(9,-9)]),
    ]
    private static func circle(center: CGPoint, radius: CGFloat) -> [CGPoint] {
        (0...24).map { i in
            let angle = CGFloat(i) * .pi / 12
            return CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }
    }
    private static let magnifier = [
        circle(center: CGPoint(x: -2, y: -2), radius: 7), points([(3,3),(9,9)]),
    ]
    private static let star: [[CGPoint]] = [(0..<10).map { i in
        let angle = CGFloat(i) * .pi / 5 - .pi / 2
        let radius: CGFloat = i.isMultiple(of: 2) ? 10 : 4.5
        return CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
    }]
    private static let bolt = [points([(2,-10),(-8,2),(-1,2),(-3,10),(8,-3),(1,-3)])]
    private static let heart = [points([(0,9),(-6,4),(-9,0),(-9.5,-3),(-9,-5.5),(-7,-7.5),
        (-4.5,-8),(-2,-7.5),(0,-5.5),(2,-7.5),(4.5,-8),(7,-7.5),(9,-5.5),(9.5,-3),(9,0),(6,4)])]
    private static let leaf = [points([(-9,-9),(-5,-7),(2,-6),(6,-4),(8,-1),(9,4),(5,1),
        (0,0),(-5,-3),(-2,0),(4,2),(8,5),(10,9),(8,9),(5,5),(1,6),(-4,5),(-7,3),(-9,-1)])]
    private static let cloud: [[CGPoint]] = {
        var outlines = [
            points([(-9,8),(-11,6),(-11,3),(-10,1),(-8,0),(-6,-3),(-3,-4),(0,-3),
                    (2,0),(5,1),(7,3),(7,6),(5,8)]),
            circle(center: CGPoint(x: 5, y: -3), radius: 3.6),
        ]
        for i in -3...1 {
            let a = CGFloat(i) * .pi / 4
            func point(_ r: CGFloat, _ d: CGFloat) -> CGPoint {
                CGPoint(x: 5 + r * cos(a) - d * sin(a), y: -3 + r * sin(a) + d * cos(a))
            }
            outlines.append([point(4.7,-0.65), point(7,-0.65), point(7,0.65), point(4.7,0.65)])
        }
        return outlines
    }()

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

/// Whether a drawn page has a drawing of the symbol, here or its host's own
/// (`SymbolOutlining`), and no stand-in from the font.
@MainActor
func drawsSymbol(_ name: String) -> Bool {
    DrawnSymbol(rawValue: name) != nil || (Runtime.shared.host as? SymbolOutlining)?.symbolOutline(name) != nil
}
