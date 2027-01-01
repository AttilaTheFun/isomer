import CoreGraphics
import Foundation

public protocol Shape: View {
    /// The shape's outline in `rect`, as SwiftUI asks for it. An app's own
    /// shape implements this and nothing else.
    nonisolated func path(in rect: CGRect) -> Path
}

/// A built-in shape, which the hosts draw by kind (a rectangle, a circle…).
protocol PrimitiveShape: Shape {
    nonisolated var primitiveKind: ShapeKind { get }
}

extension Shape {
    /// A shape's node, statically, as Apple's `Shape` says it through its
    /// own default (View.swift): an app's own shape is filled with the
    /// foreground colour, as a bare `Circle()` is.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: view.value.makeNode(&inputs.context.pointee))
    }
}

extension Shape where Self: _InternalPrimitiveView {
    /// A shape that is also a primitive (a trim, a stroke) is built as the
    /// primitive, as the builder always took it first.
    @MainActor static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }
}

extension Shape {
    nonisolated public var body: Never { fatalError("primitive view") }

    /// What the hosts draw: a built-in shape's kind, or an app's own shape's
    /// path, asked for in the unit square and scaled to the frame the view
    /// gets. Geometry proportional to the rect (a QR code's grid, a
    /// chevron) draws exactly that way. The path keeps the shape's
    /// `path(in:)` too, asked again where the size is known (a shape framed
    /// to a width and height, every shape under the GPU renderer), so a fixed
    /// inset, a radius of `min(width, height) / 2` or an arc of a given
    /// radius draws as SwiftUI draws it there (`Path.unitPath(for:)`).
    /// Elsewhere a shape like that wants its aspect ratio
    /// (`.aspectRatio(1, contentMode: .fit)`).
    nonisolated var shapeKind: ShapeKind {
        if let primitive = (self as? any PrimitiveShape)?.primitiveKind { return primitive }
        var unit = path(in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let shape = self
        unit.source = _PathSource { rect in shape.path(in: rect) }
        return .path(unit)
    }

    /// `.trim(from:to:)`: the fraction of the shape's outline to draw, from
    /// its start (a circle's is at 3 o'clock, as in SwiftUI). Hosts draw a
    /// trimmed circle as an arc; other shapes ignore it for now. `fill` and
    /// `stroke` find the range on the shape they are called on (`shapeTrim`).
    nonisolated public func trim(from start: CGFloat = 0, to end: CGFloat = 1) -> some Shape {
        _TrimmedShape(kind: shapeKind, start: start, end: end)
    }

    /// The `.trim` range the shape came through, if any.
    nonisolated var shapeTrim: (CGFloat, CGFloat)? {
        (self as? _TrimmedShape).map { ($0.start, $0.end) } ?? (self as? _StrokedShape)?.trim
    }

    /// The shape filled with `content`: a colour (adaptive and named
    /// colours kept as they are), a gradient, a material.
    @_disfavoredOverload
    nonisolated public func fill<S: ShapeStyle>(_ content: S, style: FillStyle = FillStyle()) -> some View {
        _ShapeFill(kind: shapeKind, content: content, trim: shapeTrim)
    }

    /// The shape filled with the foreground style.
    nonisolated public func fill(style: FillStyle = FillStyle()) -> some View {
        _ForegroundFill(kind: shapeKind)
    }

    /// `stroke(_:lineWidth:)`: the outline in `content` (a colour; another
    /// style draws as its colour).
    nonisolated public func stroke<S: ShapeStyle>(
        _ content: S, lineWidth: CGFloat = 1, antialiased: Bool = true
    ) -> StrokeShapeView<Self, S, EmptyView> {
        StrokeShapeView(shape: self, style: content, strokeStyle: StrokeStyle(lineWidth: lineWidth),
                        isAntialiased: antialiased, background: EmptyView())
    }

    /// `stroke(_:style:)`: the outline at the style's width (its caps,
    /// joins and dashes are the hosts' plain line's).
    nonisolated public func stroke<S: ShapeStyle>(
        _ content: S, style: StrokeStyle, antialiased: Bool = true
    ) -> StrokeShapeView<Self, S, EmptyView> {
        StrokeShapeView(shape: self, style: content, strokeStyle: style, isAntialiased: antialiased, background: EmptyView())
    }

    /// `stroke(lineWidth:)`: the outline, a shape of its own (as Apple's),
    /// drawn in the foreground colour.
    nonisolated public func stroke(lineWidth: CGFloat = 1) -> some Shape {
        _StrokedShape(kind: shapeKind, lineWidth: lineWidth, trim: shapeTrim)
    }

    nonisolated public func stroke(style: StrokeStyle) -> some Shape {
        _StrokedShape(kind: shapeKind, lineWidth: style.lineWidth, trim: shapeTrim)
    }

}

extension Shape {
    /// `rotation(_:anchor:)`: the shape turned by `angle` about `anchor`
    /// (its centre by default), a shape of its own (filled, stroked,
    /// trimmed as any other).
    nonisolated public func rotation(_ angle: Angle, anchor: UnitPoint = .center) -> RotatedShape<Self> {
        RotatedShape(shape: self, angle: angle, anchor: anchor)
    }
}

/// A shape turned about a point (`Shape.rotation(_:anchor:)`): its path is
/// the shape's, rotated, in the frame it is drawn in.
@frozen
public struct RotatedShape<Content> where Content: Shape {
    public var shape: Content
    public var angle: Angle
    public var anchor: UnitPoint

    @inlinable
    nonisolated public init(shape: Content, angle: Angle, anchor: UnitPoint = .center) {
        self.shape = shape
        self.angle = angle
        self.anchor = anchor
    }

}

// In an extension, as every view's (see `View`): the type isn't main-actor
// isolated, so its initializer and path can be made anywhere.
extension RotatedShape: Shape {
    nonisolated public func path(in rect: CGRect) -> Path {
        let x = rect.minX + anchor.x * rect.width, y = rect.minY + anchor.y * rect.height
        let turn = CGAffineTransform(translationX: x, y: y).rotated(by: angle.radians).translatedBy(x: -x, y: -y)
        return shape.path(in: rect).applying(turn)
    }
}

/// A shape that can be inset (and so stroked inside its edge).
public protocol InsettableShape: Shape {
    associatedtype InsetShape: InsettableShape
    nonisolated func inset(by amount: CGFloat) -> InsetShape
}

extension InsettableShape {
    /// `strokeBorder(_:lineWidth:)`: the outline drawn inside the shape's
    /// edge (here, on it).
    nonisolated public func strokeBorder<S: ShapeStyle>(_ content: S, lineWidth: CGFloat = 1, antialiased: Bool = true) -> some View {
        _ShapeView(kind: shapeKind, fill: nil, stroke: (resolveStyleColor(content), lineWidth))
    }

    nonisolated public func strokeBorder<S: ShapeStyle>(_ content: S, style: StrokeStyle, antialiased: Bool = true) -> some View {
        _ShapeView(kind: shapeKind, fill: nil, stroke: (resolveStyleColor(content), style.lineWidth))
    }

    nonisolated public func strokeBorder(lineWidth: CGFloat = 1, antialiased: Bool = true) -> some View {
        _ForegroundStroke(kind: shapeKind, lineWidth: lineWidth)
    }

    nonisolated public func strokeBorder(style: StrokeStyle, antialiased: Bool = true) -> some View {
        _ForegroundStroke(kind: shapeKind, lineWidth: style.lineWidth)
    }
}

/// A shape filled with a style: a colour as a shape node (adaptive and
/// named colours kept), any other style as a gradient paint.
struct _ShapeFill<S: ShapeStyle> {
    let kind: ShapeKind
    let content: S
    /// The `.trim` range, when the shape came through one.
    var trim: (CGFloat, CGFloat)? = nil

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _ShapeFill: _InternalPrimitiveView {
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        if let color = styleColor(content) {
            var view = _ShapeView(kind: kind, fill: color, stroke: nil)
            view.trim = trim
            return view.makeNode(&ctx)
        }
        let unwrapped: any ShapeStyle = (content as? AnyShapeStyle)?.base ?? content
        return _GradientShapeView(kind: kind, paint: paint(of: unwrapped)).makeNode(&ctx)
    }
}

/// A shape filled with the foreground colour in effect.
struct _ForegroundFill {
    let kind: ShapeKind

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _ForegroundFill: _InternalPrimitiveView {
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        _ShapeView(kind: kind, fill: ctx.env.foregroundColor, stroke: nil).makeNode(&ctx)
    }
}

/// How a shape is filled: the even-odd rule, antialiasing (the hosts fill
/// non-zero and antialias whatever this says).
public struct FillStyle: Equatable, Sendable {
    public var isEOFilled: Bool
    public var isAntialiased: Bool
    public init(eoFill: Bool = false, antialiased: Bool = true) {
        isEOFilled = eoFill
        isAntialiased = antialiased
    }
}

/// How a shape's outline is drawn (`StrokeStyle`): its width is drawn; caps,
/// joins and dashes are taken for source compatibility.
public struct StrokeStyle: Equatable, Sendable {
    public var lineWidth: CGFloat
    public var lineCap: CGLineCap
    public var lineJoin: CGLineJoin
    public var miterLimit: CGFloat
    public var dash: [CGFloat]
    public var dashPhase: CGFloat

    public init(lineWidth: CGFloat = 1, lineCap: CGLineCap = .butt, lineJoin: CGLineJoin = .miter,
                miterLimit: CGFloat = 10, dash: [CGFloat] = [], dashPhase: CGFloat = 0) {
        self.lineWidth = lineWidth
        self.lineCap = lineCap
        self.lineJoin = lineJoin
        self.miterLimit = miterLimit
        self.dash = dash
        self.dashPhase = dashPhase
    }
}

/// A shape's outline in the foreground colour in effect.
struct _ForegroundStroke {
    let kind: ShapeKind
    let lineWidth: CGFloat

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _ForegroundStroke: _InternalPrimitiveView {
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        _ShapeView(kind: kind, fill: nil, stroke: (ctx.env.foregroundColor, lineWidth)).makeNode(&ctx)
    }
}

extension _ForegroundStroke: View {}

struct _GradientShapeView {
    let kind: ShapeKind
    let paint: GradientPaint

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _GradientShapeView: _InternalPrimitiveView {
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        RenderNode(kind: .gradient(kind, paint.withOpacity(ctx.env.opacity)))
    }
}

/// Apple's: a shape's outline in a style (what `stroke(_:lineWidth:)`
/// returns). Drawn at the stroke style's width in the style's colour.
public struct StrokeShapeView<Content: Shape, Style: ShapeStyle, Background: View> {
    let shape: Content
    let style: Style
    let strokeStyle: StrokeStyle
    let isAntialiased: Bool
    let background: Background

    nonisolated init(shape: Content, style: Style, strokeStyle: StrokeStyle, isAntialiased: Bool, background: Background) {
        self.shape = shape
        self.style = style
        self.strokeStyle = strokeStyle
        self.isAntialiased = isAntialiased
        self.background = background
    }

    public typealias Body = Never
}

extension StrokeShapeView: _PrimitiveView {
    /// Built as a primitive, statically, as Apple's says it is through its
    /// own `_makeView` (View.swift).
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        var view = _ShapeView(kind: shape.shapeKind, fill: nil, stroke: (resolveStyleColor(style), strokeStyle.lineWidth))
        view.trim = shape.shapeTrim
        let node = view.makeNode(&ctx)
        // The rest of the stroke's style, where it isn't the default, for
        // hosts that stroke with it (Apple's): "cap,join,miter,phase,dash…".
        if strokeStyle != StrokeStyle(lineWidth: strokeStyle.lineWidth) {
            func name(_ cap: CGLineCap) -> String { cap == .round ? "round" : cap == .square ? "square" : "butt" }
            func name(_ join: CGLineJoin) -> String { join == .round ? "round" : join == .bevel ? "bevel" : "miter" }
            let numbers = ([strokeStyle.miterLimit, strokeStyle.dashPhase] + strokeStyle.dash).map { String(Double($0)) }
            node.hostHints.append(("strokeStyle", ([name(strokeStyle.lineCap), name(strokeStyle.lineJoin)] + numbers).joined(separator: ",")))
        }
        return node
    }
}

extension StrokeShapeView: View {}

/// A shape with `.trim` applied; `fill` and `stroke` carry the range along.
struct _TrimmedShape {
    let kind: ShapeKind
    let start: CGFloat
    let end: CGFloat

    typealias Body = Never
    var primitiveKind: ShapeKind { kind }
    nonisolated func path(in rect: CGRect) -> Path { Path(primitiveKind, in: rect) }
}

/// A shape's outline (`stroke(lineWidth:)`), drawn in the foreground colour.
/// Its path is the shape's: the hosts stroke it rather than fill an outline.
struct _StrokedShape {
    let kind: ShapeKind
    let lineWidth: CGFloat
    let trim: (CGFloat, CGFloat)?

    typealias Body = Never
    var primitiveKind: ShapeKind { kind }
    nonisolated func path(in rect: CGRect) -> Path { Path(primitiveKind, in: rect) }
}

extension _StrokedShape: _InternalPrimitiveView {
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        var view = _ShapeView(kind: kind, fill: nil, stroke: (ctx.env.foregroundColor, lineWidth))
        view.trim = trim
        return view.makeNode(&ctx)
    }
}

public struct Rectangle {
    public init() {}
    public typealias Body = Never
    var primitiveKind: ShapeKind { .rectangle }
    nonisolated public func path(in rect: CGRect) -> Path { Path(primitiveKind, in: rect) }
}

public struct RoundedRectangle {
    package let cornerRadius: CGFloat
    public var style: RoundedCornerStyle

    public init(cornerRadius: CGFloat, style: RoundedCornerStyle = .continuous) {
        self.cornerRadius = cornerRadius
        self.style = style
    }

    public typealias Body = Never
    var primitiveKind: ShapeKind { .roundedRectangle(cornerRadius) }
    nonisolated public func path(in rect: CGRect) -> Path {
        Path(roundedRect: rect, cornerRadius: cornerRadius, style: style)
    }
}

public struct Circle {
    public init() {}
    public typealias Body = Never
    var primitiveKind: ShapeKind { .circle }
    nonisolated public func path(in rect: CGRect) -> Path { Path(primitiveKind, in: rect) }
}

public struct Capsule {
    public var style: RoundedCornerStyle

    public init(style: RoundedCornerStyle = .continuous) { self.style = style }
    public typealias Body = Never
    var primitiveKind: ShapeKind { .capsule }
    nonisolated public func path(in rect: CGRect) -> Path {
        Path(roundedRect: rect, cornerRadius: min(rect.width, rect.height) / 2, style: style)
    }
}

/// `Ellipse`: the ellipse that fills its frame.
public struct Ellipse {
    public init() {}
    public typealias Body = Never
    var primitiveKind: ShapeKind { .path(Path(ellipseIn: CGRect(x: 0, y: 0, width: 1, height: 1))) }
    nonisolated public func path(in rect: CGRect) -> Path { Path(primitiveKind, in: rect) }
}

/// An outline: SwiftUI's `Path`, the subset the hosts draw — subpaths of
/// lines (curves and arcs as runs of short lines), and rects, rounded
/// rects and ellipses added whole. The host scales a custom shape's path
/// from the unit square to the frame: SVG on the web, an android Path in
/// Compose; MetalRenderer draws the whole shapes with its rect
/// pipeline and covers the lines itself (PathRaster).
public struct Path: Equatable, Sendable {
    /// A path's parts as Apple's `Path.forEach` gives them.
    public enum Element: Equatable, Sendable {
        case move(to: CGPoint)
        case line(to: CGPoint)
        case quadCurve(to: CGPoint, control: CGPoint)
        case curve(to: CGPoint, control1: CGPoint, control2: CGPoint)
        case closeSubpath
    }

    /// What the path holds: lines, and the shapes the hosts draw whole
    /// (a rect, a rounded rect, an ellipse) kept as they are.
    enum Segment: Equatable, Sendable {
        case move(to: CGPoint)
        case line(to: CGPoint)
        case rect(CGRect)
        case roundedRect(CGRect, cornerRadius: CGFloat, continuous: Bool)
        case ellipse(in: CGRect)
        case closeSubpath
    }

    private(set) var elements: [Segment] = []

    /// The path's parts exactly as they were added: curves, arcs, and the
    /// whole shapes with their corner style and transforms. Hosts that draw
    /// those themselves (Apple's SwiftUI, through the `pathExact` param)
    /// replay them, so a shape is drawn as Apple's SwiftUI draws it, where
    /// `elements` has curves as lines. Nil once the path was changed in a
    /// way this doesn't follow.
    private(set) var exact: [ExactPart]? = []

    enum ExactPart: Equatable, Sendable {
        case move(CGPoint)
        case line(CGPoint)
        case quadCurve(to: CGPoint, control: CGPoint)
        case curve(to: CGPoint, control1: CGPoint, control2: CGPoint)
        case closeSubpath
        case rect(CGRect, CGAffineTransform)
        case roundedRect(CGRect, cornerSize: CGSize, continuous: Bool, CGAffineTransform)
        case ellipse(CGRect, CGAffineTransform)
        case arc(center: CGPoint, radius: CGFloat, start: Double, end: Double, clockwise: Bool, CGAffineTransform)
        case tangentArc(CGPoint, CGPoint, radius: CGFloat, CGAffineTransform)

        /// The part with `transform` applied after its own.
        func applying(_ transform: CGAffineTransform) -> ExactPart {
            switch self {
            case .move(let p): return .move(p.applying(transform))
            case .line(let p): return .line(p.applying(transform))
            case .quadCurve(let p, let c): return .quadCurve(to: p.applying(transform), control: c.applying(transform))
            case .curve(let p, let c1, let c2):
                return .curve(to: p.applying(transform), control1: c1.applying(transform), control2: c2.applying(transform))
            case .closeSubpath: return .closeSubpath
            case .rect(let r, let t): return .rect(r, t.concatenating(transform))
            case .roundedRect(let r, let size, let continuous, let t): return .roundedRect(r, cornerSize: size, continuous: continuous, t.concatenating(transform))
            case .ellipse(let r, let t): return .ellipse(r, t.concatenating(transform))
            case .arc(let c, let radius, let a0, let a1, let clockwise, let t):
                return .arc(center: c, radius: radius, start: a0, end: a1, clockwise: clockwise, t.concatenating(transform))
            case .tangentArc(let p1, let p2, let radius, let t): return .tangentArc(p1, p2, radius: radius, t.concatenating(transform))
            }
        }
    }

    /// Records a part exactly as added (see `exact`).
    private mutating func record(_ part: ExactPart) {
        exact?.append(part)
    }

    /// An app's shape's `path(in:)`, kept to be asked again in the size the
    /// view is drawn at (`unitPath(for:)`); not part of the path's value.
    var source: _PathSource?

    public static func == (lhs: Path, rhs: Path) -> Bool { lhs.elements == rhs.elements }

    public init() {}
    public init(_ rect: CGRect) { addRect(rect) }
    public init(roundedRect rect: CGRect, cornerRadius: CGFloat, style: RoundedCornerStyle = .continuous) {
        addRoundedRect(in: rect, cornerSize: CGSize(width: cornerRadius, height: cornerRadius), style: style)
    }
    public init(roundedRect rect: CGRect, cornerSize: CGSize, style: RoundedCornerStyle = .continuous) {
        addRoundedRect(in: rect, cornerSize: cornerSize, style: style)
    }
    public init(ellipseIn rect: CGRect) { addEllipse(in: rect) }
    public init(_ callback: (inout Path) -> Void) { callback(&self) }

    /// A built-in kind's outline in `rect`.
    init(_ kind: ShapeKind, in rect: CGRect) {
        switch kind {
        case .rectangle: addRect(rect)
        case .roundedRectangle(let radius): addRoundedRect(in: rect, cornerSize: CGSize(width: radius, height: radius))
        case .circle:
            let d = min(rect.width, rect.height)
            addEllipse(in: CGRect(x: rect.midX - d / 2, y: rect.midY - d / 2, width: d, height: d))
        case .capsule:
            let radius = min(rect.width, rect.height) / 2
            addRoundedRect(in: rect, cornerSize: CGSize(width: radius, height: radius))
        case .path(let path): elements = path.elements; exact = path.exact
        }
    }

    public var isEmpty: Bool { elements.isEmpty }

    /// The smallest rect around every point of the path.
    public var boundingRect: CGRect {
        var minX = CGFloat.infinity, minY = CGFloat.infinity, maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        func take(_ p: CGPoint) { minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y) }
        func take(_ r: CGRect) { take(r.origin); take(CGPoint(x: r.maxX, y: r.maxY)) }
        for element in elements {
            switch element {
            case .move(let p), .line(let p): take(p)
            case .rect(let r), .roundedRect(let r, _, _), .ellipse(let r): take(r)
            case .closeSubpath: break
            }
        }
        return minX <= maxX ? CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY) : .zero
    }

    public mutating func move(to point: CGPoint) { elements.append(.move(to: point)); record(.move(point)) }
    public mutating func addLine(to point: CGPoint) { elements.append(.line(to: point)); record(.line(point)) }
    public mutating func addLines(_ points: [CGPoint]) {
        for (i, point) in points.enumerated() { if i == 0 { move(to: point) } else { addLine(to: point) } }
    }
    public mutating func addRect(_ rect: CGRect, transform: CGAffineTransform = .identity) {
        append(.rect(rect), transform)
        record(.rect(rect, transform))
    }
    public mutating func addRects(_ rects: [CGRect], transform: CGAffineTransform = .identity) {
        for rect in rects { addRect(rect, transform: transform) }
    }
    public mutating func addRoundedRect(
        in rect: CGRect, cornerSize: CGSize, style: RoundedCornerStyle = .continuous,
        transform: CGAffineTransform = .identity
    ) {
        append(.roundedRect(rect, cornerRadius: min(cornerSize.width, cornerSize.height), continuous: style == .continuous), transform)
        record(.roundedRect(rect, cornerSize: cornerSize, continuous: style == .continuous, transform))
    }
    public mutating func addEllipse(in rect: CGRect, transform: CGAffineTransform = .identity) {
        append(.ellipse(in: rect), transform)
        record(.ellipse(rect, transform))
    }
    public mutating func closeSubpath() { elements.append(.closeSubpath); record(.closeSubpath) }
    public mutating func addPath(_ path: Path, transform: CGAffineTransform = .identity) {
        for segment in path.elements { append(segment, transform) }
        if let parts = path.exact {
            exact?.append(contentsOf: transform.isIdentity ? parts : parts.map { $0.applying(transform) })
        } else {
            exact = nil
        }
    }

    /// The path transformed (its whole shapes as their outlines, unless
    /// the transform only moves them).
    public func applying(_ transform: CGAffineTransform) -> Path {
        var path = Path()
        path.addPath(self, transform: transform)
        return path
    }

    /// A segment, transformed: a whole shape stays one while the transform
    /// only moves it; otherwise it becomes the lines of its outline.
    private mutating func append(_ segment: Segment, _ transform: CGAffineTransform) {
        if transform.isIdentity {
            elements.append(segment)
            return
        }
        switch segment {
        case .move(let p): elements.append(.move(to: p.applying(transform)))
        case .line(let p): elements.append(.line(to: p.applying(transform)))
        case .closeSubpath: elements.append(.closeSubpath)
        case .rect, .roundedRect, .ellipse:
            let points = Path.outline(segment)
            for (i, p) in points.enumerated() {
                elements.append(i == 0 ? .move(to: p.applying(transform)) : .line(to: p.applying(transform)))
            }
            elements.append(.closeSubpath)
        }
    }

    /// A whole shape's outline as points (curves as short lines).
    static func outline(_ segment: Segment) -> [CGPoint] {
        switch segment {
        case .rect(let r):
            return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                    CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        case .ellipse(let r):
            return (0..<64).map { step in
                let angle = Double(step) / 64 * 2 * Double.pi
                return CGPoint(x: r.midX + r.width / 2 * CGFloat(_cosine(angle)),
                               y: r.midY + r.height / 2 * CGFloat(_sine(angle)))
            }
        case .roundedRect(let r, let radius, continuous: true):
            var points: [CGPoint] = []
            for part in ContinuousCorners.path(in: r, radius: radius) {
                switch part {
                case .move(let p), .line(let p): if p != points.last { points.append(p) }
                case .curve(let to, let c1, let c2):
                    let from = points[points.count - 1]
                    for step in 1...4 {
                        let t = CGFloat(step) / 4, u = 1 - t
                        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                        points.append(CGPoint(x: a * from.x + b * c1.x + c * c2.x + d * to.x,
                                              y: a * from.y + b * c1.y + c * c2.y + d * to.y))
                    }
                case .quadCurve, .closeSubpath: break
                }
            }
            return points
        case .roundedRect(let r, let radius, continuous: false):
            let radius = min(radius, min(r.width, r.height) / 2)
            var points: [CGPoint] = []
            let corners: [(CGPoint, Double)] = [
                (CGPoint(x: r.maxX - radius, y: r.minY + radius), -Double.pi / 2),
                (CGPoint(x: r.maxX - radius, y: r.maxY - radius), 0),
                (CGPoint(x: r.minX + radius, y: r.maxY - radius), Double.pi / 2),
                (CGPoint(x: r.minX + radius, y: r.minY + radius), Double.pi),
            ]
            for (center, start) in corners {
                for step in 0...8 {
                    let angle = start + Double(step) / 8 * Double.pi / 2
                    points.append(CGPoint(x: center.x + radius * CGFloat(_cosine(angle)),
                                          y: center.y + radius * CGFloat(_sine(angle))))
                }
            }
            return points
        case .move(let p), .line(let p): return [p]
        case .closeSubpath: return []
        }
    }

    /// Each part of the path, as Apple's `Path.Element`: a rect as its four
    /// lines, a rounded rect's corners and an ellipse as cubic curves.
    public func forEach(_ body: (Path.Element) -> Void) {
        // A quarter circle's control-point distance, per unit radius.
        let k: CGFloat = 0.5522847498
        for segment in elements {
            switch segment {
            case .move(let p): body(.move(to: p))
            case .line(let p): body(.line(to: p))
            case .closeSubpath: body(.closeSubpath)
            case .rect:
                for (i, p) in Path.outline(segment).enumerated() { body(i == 0 ? .move(to: p) : .line(to: p)) }
                body(.closeSubpath)
            case .ellipse(let r):
                let rx = r.width / 2, ry = r.height / 2, cx = r.midX, cy = r.midY
                body(.move(to: CGPoint(x: cx + rx, y: cy)))
                body(.curve(to: CGPoint(x: cx, y: cy + ry), control1: CGPoint(x: cx + rx, y: cy + ry * k), control2: CGPoint(x: cx + rx * k, y: cy + ry)))
                body(.curve(to: CGPoint(x: cx - rx, y: cy), control1: CGPoint(x: cx - rx * k, y: cy + ry), control2: CGPoint(x: cx - rx, y: cy + ry * k)))
                body(.curve(to: CGPoint(x: cx, y: cy - ry), control1: CGPoint(x: cx - rx, y: cy - ry * k), control2: CGPoint(x: cx - rx * k, y: cy - ry)))
                body(.curve(to: CGPoint(x: cx + rx, y: cy), control1: CGPoint(x: cx + rx * k, y: cy - ry), control2: CGPoint(x: cx + rx, y: cy - ry * k)))
                body(.closeSubpath)
            case .roundedRect(let r, let radius, continuous: true):
                ContinuousCorners.path(in: r, radius: radius).forEach(body)
            case .roundedRect(let r, let radius, continuous: false):
                // From the middle of the right side, clockwise, as Apple's.
                let c = min(radius, min(r.width, r.height) / 2), d = c * k
                guard c > 0 else {
                    for (i, p) in Path.outline(.rect(r)).enumerated() { body(i == 0 ? .move(to: p) : .line(to: p)) }
                    body(.closeSubpath)
                    continue
                }
                body(.move(to: CGPoint(x: r.maxX, y: r.midY)))
                body(.line(to: CGPoint(x: r.maxX, y: r.maxY - c)))
                body(.curve(to: CGPoint(x: r.maxX - c, y: r.maxY), control1: CGPoint(x: r.maxX, y: r.maxY - c + d), control2: CGPoint(x: r.maxX - c + d, y: r.maxY)))
                body(.line(to: CGPoint(x: r.minX + c, y: r.maxY)))
                body(.curve(to: CGPoint(x: r.minX, y: r.maxY - c), control1: CGPoint(x: r.minX + c - d, y: r.maxY), control2: CGPoint(x: r.minX, y: r.maxY - c + d)))
                body(.line(to: CGPoint(x: r.minX, y: r.minY + c)))
                body(.curve(to: CGPoint(x: r.minX + c, y: r.minY), control1: CGPoint(x: r.minX, y: r.minY + c - d), control2: CGPoint(x: r.minX + c - d, y: r.minY)))
                body(.line(to: CGPoint(x: r.maxX - c, y: r.minY)))
                body(.curve(to: CGPoint(x: r.maxX, y: r.minY + c), control1: CGPoint(x: r.maxX - c + d, y: r.minY), control2: CGPoint(x: r.maxX, y: r.minY + c - d)))
                body(.closeSubpath)
            }
        }
    }

    /// Where the path ends: the last point added (a closed subpath's
    /// start), nil for an empty path.
    public var currentPoint: CGPoint? {
        var start: CGPoint?
        var current: CGPoint?
        for element in elements {
            switch element {
            case .move(let p): start = p; current = p
            case .line(let p): current = p
            case .closeSubpath: current = start
            case .rect(let r), .roundedRect(let r, _, _), .ellipse(let r): start = r.origin; current = r.origin
            }
        }
        return current
    }

    // Curves are drawn as runs of short lines (the hosts draw lines), fine
    // enough that they read as curves at any size a view is drawn.

    /// A line to the curve's start when the path has a point, else a move
    /// (the lines a curve is drawn with: `elements` only, the curve itself
    /// is recorded whole).
    private mutating func begin(at point: CGPoint) {
        elements.append(currentPoint == nil ? .move(to: point) : .line(to: point))
    }

    /// One of the lines a curve is drawn with (`elements` only).
    private mutating func flatLine(to point: CGPoint) {
        elements.append(.line(to: point))
    }

    /// `addArc(center:radius:startAngle:endAngle:clockwise:)`, as Core
    /// Graphics draws it: angles from the x axis toward y, `clockwise`
    /// sweeping toward smaller angles (which, y pointing down as it does
    /// here, turns counterclockwise on screen, as in SwiftUI).
    public mutating func addArc(
        center: CGPoint, radius: CGFloat, startAngle: Angle, endAngle: Angle, clockwise: Bool,
        transform: CGAffineTransform = .identity
    ) {
        let start = startAngle.radians, end = endAngle.radians
        var sweep = clockwise ? start - end : end - start
        let full = 2 * Double.pi
        sweep = sweep.truncatingRemainder(dividingBy: full)
        if sweep < 0 { sweep += full }
        if sweep == 0 && start != end { sweep = full }
        let direction: Double = clockwise ? -1 : 1
        let steps = Swift.max(1, Int((sweep / (Double.pi / 32)).rounded(.up)))
        func point(_ angle: Double) -> CGPoint {
            CGPoint(x: center.x + radius * CGFloat(_cosine(angle)), y: center.y + radius * CGFloat(_sine(angle)))
                .applying(transform)
        }
        begin(at: point(start))
        for step in 1...steps { flatLine(to: point(start + direction * sweep * Double(step) / Double(steps))) }
        record(.arc(center: center, radius: radius, start: startAngle.radians, end: endAngle.radians, clockwise: clockwise, transform))
    }

    /// `addRelativeArc(center:radius:startAngle:delta:)`: an arc turning
    /// `delta` from `startAngle` (positive toward +y, as Core Graphics).
    public mutating func addRelativeArc(
        center: CGPoint, radius: CGFloat, startAngle: Angle, delta: Angle,
        transform: CGAffineTransform = .identity
    ) {
        addArc(
            center: center, radius: radius, startAngle: startAngle,
            endAngle: .radians(startAngle.radians + delta.radians), clockwise: delta.radians < 0,
            transform: transform)
    }

    /// `addArc(tangent1End:tangent2End:radius:)`: a line toward
    /// `tangent1End`, rounded off by an arc of `radius` that meets the line
    /// from there to `tangent2End` (CGPathAddArcToPoint; a rounded corner).
    /// Worked out without trigonometry: the arc's ends are where the circle
    /// touches the two lines, and it is drawn by halving it.
    public mutating func addArc(
        tangent1End: CGPoint, tangent2End: CGPoint, radius: CGFloat,
        transform: CGAffineTransform = .identity
    ) {
        func length(_ x: CGFloat, _ y: CGFloat) -> CGFloat { CGFloat((Double(x * x + y * y)).squareRoot()) }
        // The current point, back in the arc's own space.
        let p0 = currentPoint.map { $0.applying(transform.inverted()) } ?? tangent1End
        let p1 = tangent1End, p2 = tangent2End
        let l1 = length(p0.x - p1.x, p0.y - p1.y), l2 = length(p2.x - p1.x, p2.y - p1.y)
        let u1 = l1 > 0 ? CGPoint(x: (p0.x - p1.x) / l1, y: (p0.y - p1.y) / l1) : .zero
        let u2 = l2 > 0 ? CGPoint(x: (p2.x - p1.x) / l2, y: (p2.y - p1.y) / l2) : .zero
        let cosine = u1.x * u2.x + u1.y * u2.y
        let cross = u1.x * u2.y - u1.y * u2.x
        // A line that doesn't turn (or no radius): just the line, as Core
        // Graphics draws it.
        guard l1 > 0, l2 > 0, radius > 0, abs(cross) > 1e-9, cosine > -1 + 1e-9 else {
            begin(at: p1.applying(transform))
            record(.tangentArc(tangent1End, tangent2End, radius: radius, transform))
            return
        }
        // Where the circle touches each line: r / tan(θ/2) from the corner.
        let along = radius * CGFloat(Double((1 + cosine) / (1 - cosine)).squareRoot())
        let t1 = CGPoint(x: p1.x + u1.x * along, y: p1.y + u1.y * along)
        let t2 = CGPoint(x: p1.x + u2.x * along, y: p1.y + u2.y * along)
        let bx = u1.x + u2.x, by = u1.y + u2.y, bl = length(bx, by)
        let reach = CGFloat(Double(radius * radius + along * along).squareRoot())
        let center = CGPoint(x: p1.x + bx / bl * reach, y: p1.y + by / bl * reach)
        begin(at: t1.applying(transform))
        // The arc is under a half turn: halving it four times is 16 chords.
        var points: [CGPoint] = []
        func halve(_ a: CGPoint, _ b: CGPoint, _ depth: Int) {
            guard depth > 0 else { points.append(b); return }
            let mx = (a.x + b.x) / 2 - center.x, my = (a.y + b.y) / 2 - center.y
            let ml = length(mx, my)
            let mid = ml > 0 ? CGPoint(x: center.x + mx / ml * radius, y: center.y + my / ml * radius) : a
            halve(a, mid, depth - 1)
            halve(mid, b, depth - 1)
        }
        halve(t1, t2, 4)
        for point in points { flatLine(to: point.applying(transform)) }
        record(.tangentArc(tangent1End, tangent2End, radius: radius, transform))
    }

    /// `addQuadCurve(to:control:)`: a quadratic Bézier from the current point.
    public mutating func addQuadCurve(to end: CGPoint, control: CGPoint) {
        let from = currentPoint ?? end
        if currentPoint == nil { elements.append(.move(to: end)) }
        let steps = 24
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps), u = 1 - t
            flatLine(to: CGPoint(x: u * u * from.x + 2 * u * t * control.x + t * t * end.x,
                                 y: u * u * from.y + 2 * u * t * control.y + t * t * end.y))
        }
        record(.quadCurve(to: end, control: control))
    }

    /// `addCurve(to:control1:control2:)`: a cubic Bézier from the current point.
    public mutating func addCurve(to end: CGPoint, control1: CGPoint, control2: CGPoint) {
        let from = currentPoint ?? end
        if currentPoint == nil { elements.append(.move(to: end)) }
        let steps = 32
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps), u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            flatLine(to: CGPoint(x: a * from.x + b * control1.x + c * control2.x + d * end.x,
                                 y: a * from.y + b * control1.y + c * control2.y + d * end.y))
        }
        record(.curve(to: end, control1: control1, control2: control2))
    }

    /// A Core Graphics path (Isomer's CoreGraphics, or Apple's): its moves
    /// and lines as they are, its curves (arcs are curves there) as the
    /// lines they are drawn with here. An ellipse stays one, as in SwiftUI.
    public init(_ path: CGPath) {
        var elements: [(CGPathElementType, [CGPoint])] = []
        path.applyWithBlock { element in
            let type = element.pointee.type
            let count: Int
            switch type {
            case .moveToPoint, .addLineToPoint: count = 1
            case .addQuadCurveToPoint: count = 2
            case .addCurveToPoint: count = 3
            default: count = 0
            }
            elements.append((type, (0..<count).map { element.pointee.points[$0] }))
        }
        if let box = Path.ellipse(elements) { addEllipse(in: box); return }
        for (type, points) in elements {
            switch type {
            case .moveToPoint: move(to: points[0])
            case .addLineToPoint: addLine(to: points[0])
            case .addQuadCurveToPoint: addQuadCurve(to: points[1], control: points[0])
            case .addCurveToPoint: addCurve(to: points[2], control1: points[0], control2: points[1])
            default: if type == .closeSubpath { closeSubpath() }
            }
        }
    }

    public init(_ path: CGMutablePath) {
        self.init(path as CGPath)
    }

    /// The box of the ellipse a Core Graphics path is: four curves, each a
    /// quarter of it, from any of its extremes and either way round.
    private static func ellipse(_ elements: [(CGPathElementType, [CGPoint])]) -> CGRect? {
        guard elements.count == 6, elements[0].0 == .moveToPoint, elements[5].0 == .closeSubpath,
              elements[1...4].allSatisfy({ $0.0 == .addCurveToPoint }) else { return nil }
        let ends = [elements[0].1[0]] + elements[1...4].map { $0.1[2] }
        let xs = ends.map(\.x), ys = ends.map(\.y)
        let box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        guard box.width > 0, box.height > 0 else { return nil }
        let center = CGPoint(x: box.midX, y: box.midY)
        func same(_ a: CGPoint, _ b: CGPoint) -> Bool {
            abs(a.x - b.x) <= box.width * 1e-6 && abs(a.y - b.y) <= box.height * 1e-6
        }
        guard same(ends[4], ends[0]), same(ends[2], CGPoint(x: 2 * center.x - ends[0].x, y: 2 * center.y - ends[0].y)),
              same(ends[3], CGPoint(x: 2 * center.x - ends[1].x, y: 2 * center.y - ends[1].y)) else { return nil }
        // How far a quarter's control points are toward its box's corner.
        let k: CGFloat = 0.5522847498
        for quarter in 0..<4 {
            let from = ends[quarter], to = ends[quarter + 1], controls = elements[quarter + 1].1
            let alongX = same(from, CGPoint(x: from.x, y: center.y)) && same(to, CGPoint(x: center.x, y: to.y))
            let alongY = same(from, CGPoint(x: center.x, y: from.y)) && same(to, CGPoint(x: to.x, y: center.y))
            guard alongX || alongY else { return nil }
            let corner = CGPoint(x: from.x + to.x - center.x, y: from.y + to.y - center.y)
            guard same(controls[0], CGPoint(x: from.x + k * (corner.x - from.x), y: from.y + k * (corner.y - from.y))),
                  same(controls[1], CGPoint(x: to.x + k * (corner.x - to.x), y: to.y + k * (corner.y - to.y))) else { return nil }
        }
        return box
    }

    /// The path as Core Graphics': each part as `forEach` gives it.
    public var cgPath: CGPath {
        let path = CGMutablePath()
        forEach { element in
            switch element {
            case .move(let p): path.move(to: p)
            case .line(let p): path.addLine(to: p)
            case .quadCurve(let p, let c): path.addQuadCurve(to: p, control: c)
            case .curve(let p, let c1, let c2): path.addCurve(to: p, control1: c1, control2: c2)
            case .closeSubpath: path.closeSubpath()
            }
        }
        return path
    }

    /// The path in the unit square for a view of `size`: its shape's
    /// `path(in:)` asked in that size and divided down, where the path
    /// keeps one (else the path as it is). Hosts scale it back to the size
    /// along each axis, so a rounded rect in a frame that is not square
    /// goes as its outline (its radius would otherwise stretch).
    func unitPath(for size: CGSize) -> Path {
        guard let source, size.width > 0, size.height > 0 else { return self }
        let w = size.width, h = size.height
        func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / w, y: p.y / h) }
        func box(_ r: CGRect) -> CGRect { CGRect(x: r.minX / w, y: r.minY / h, width: r.width / w, height: r.height / h) }
        var out = Path()
        let made = source.make(CGRect(origin: .zero, size: size))
        let toUnit = CGAffineTransform(scaleX: 1 / w, y: 1 / h)
        out.exact = made.exact.map { $0.map { $0.applying(toUnit) } }
        for segment in made.elements {
            switch segment {
            case .move(let p): out.elements.append(.move(to: point(p)))
            case .line(let p): out.elements.append(.line(to: point(p)))
            case .rect(let r): out.elements.append(.rect(box(r)))
            case .ellipse(let r): out.elements.append(.ellipse(in: box(r)))
            case .roundedRect(let r, let radius, let continuous) where w == h:
                out.elements.append(.roundedRect(box(r), cornerRadius: radius / w, continuous: continuous))
            case .roundedRect:
                for (i, p) in Path.outline(segment).enumerated() {
                    out.elements.append(i == 0 ? .move(to: point(p)) : .line(to: point(p)))
                }
                out.elements.append(.closeSubpath)
            case .closeSubpath: out.elements.append(.closeSubpath)
            }
        }
        return out
    }

    /// Whether the path scaled from the unit square draws as its shape does
    /// in any size: its `path(in:)` asked in two sizes of different aspect
    /// and divided down is this one (a QR code's grid, a chevron). A shape
    /// with geometry of its own (a fixed inset or radius, an arc of a set
    /// size, a bar at least a point high) isn't, so hosts that lay it out
    /// themselves are asked its size (TreeEncoder). A path with no shape
    /// behind it is as it is. Kept with the shape it was asked of: two values
    /// of a shape can be one path in the unit square and differ in a view.
    var isProportional: Bool {
        guard let source else { return true }
        if let known = source.isProportional { return known }
        let proportional = isSame(as: unitPath(for: CGSize(width: 97, height: 61)))
            && isSame(as: unitPath(for: CGSize(width: 53, height: 113)))
        source.isProportional = proportional
        return proportional
    }

    /// `unitPath(for:)`, kept for the size last asked: a frame that flattens
    /// the same shape at the same size again asks its `path(in:)` nothing.
    func sized(_ size: CGSize) -> Path {
        guard let source else { return self }
        if let last = source.sized, last.size == size { return last.path }
        let path = unitPath(for: size)
        source.sized = (size, path)
        return path
    }

    /// Whether `other` is this path, but for the arithmetic's rounding (as
    /// finely as the tree carries them).
    private func isSame(as other: Path) -> Bool {
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.00001 }
        func near(_ a: CGPoint, _ b: CGPoint) -> Bool { near(a.x, b.x) && near(a.y, b.y) }
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            near(a.minX, b.minX) && near(a.minY, b.minY) && near(a.width, b.width) && near(a.height, b.height)
        }
        guard elements.count == other.elements.count else { return false }
        for (one, two) in zip(elements, other.elements) {
            switch (one, two) {
            case (.move(let a), .move(let b)), (.line(let a), .line(let b)):
                if !near(a, b) { return false }
            case (.rect(let a), .rect(let b)), (.ellipse(let a), .ellipse(let b)):
                if !near(a, b) { return false }
            case (.closeSubpath, .closeSubpath): break
            default: return false
            }
        }
        return true
    }

    /// The path scaled from the unit square to `rect` (what a host does).
    func scaled(to rect: CGRect) -> Path {
        func point(_ p: CGPoint) -> CGPoint { CGPoint(x: rect.minX + p.x * rect.width, y: rect.minY + p.y * rect.height) }
        func box(_ r: CGRect) -> CGRect { CGRect(x: rect.minX + r.minX * rect.width, y: rect.minY + r.minY * rect.height, width: r.width * rect.width, height: r.height * rect.height) }
        var out = Path()
        out.exact = nil
        for element in elements {
            switch element {
            case .move(let p): out.elements.append(.move(to: point(p)))
            case .line(let p): out.elements.append(.line(to: point(p)))
            case .rect(let r): out.elements.append(.rect(box(r)))
            case .roundedRect(let r, let radius, let continuous):
                out.elements.append(.roundedRect(box(r), cornerRadius: radius * min(rect.width, rect.height), continuous: continuous))
            case .ellipse(let r): out.elements.append(.ellipse(in: box(r)))
            case .closeSubpath: out.elements.append(.closeSubpath)
            }
        }
        return out
    }

    /// The path as the tree carries it (the `path` param of a shape node):
    /// `M x y`, `L x y`, `Z`, `R x y w h`, `Q x y w h r`, `E x y w h`,
    /// space-separated, in the unit square.
    var serialized: String {
        // Through Double: under the full Foundation on wasm/Android CGFloat
        // is Foundation's own struct.
        func f(_ v: CGFloat) -> String {
            let rounded = (Double(v) * 100000).rounded() / 100000
            if rounded == rounded.rounded() { return String(Int(rounded)) }
            return String(rounded)
        }
        var parts: [String] = []
        for element in elements {
            switch element {
            case .move(let p): parts.append("M \(f(p.x)) \(f(p.y))")
            case .line(let p): parts.append("L \(f(p.x)) \(f(p.y))")
            case .rect(let r): parts.append("R \(f(r.minX)) \(f(r.minY)) \(f(r.width)) \(f(r.height))")
            case .roundedRect(let r, let radius, _): parts.append("Q \(f(r.minX)) \(f(r.minY)) \(f(r.width)) \(f(r.height)) \(f(radius))")
            case .ellipse(let r): parts.append("E \(f(r.minX)) \(f(r.minY)) \(f(r.width)) \(f(r.height))")
            case .closeSubpath: parts.append("Z")
            }
        }
        return parts.joined(separator: " ")
    }

    /// The exact parts as the tree carries them (the `pathExact` param of a
    /// shape node), for hosts that replay them with their own path calls:
    /// space-separated, each a letter and its numbers, at full precision;
    /// `T` the part's transform (a b c d tx ty).
    ///   M x y · L x y · Q x y cx cy · C x y c1x c1y c2x c2y · Z
    ///   R x y w h T · O x y w h cw ch continuous T · E x y w h T
    ///   A cx cy r start end clockwise T · N x1 y1 x2 y2 r T
    /// Nil when the path has none.
    var exactSerialized: String? {
        guard let exact, !exact.isEmpty else { return nil }
        func f(_ v: CGFloat) -> String { String(Double(v)) }
        func p(_ point: CGPoint) -> String { "\(f(point.x)) \(f(point.y))" }
        func r(_ rect: CGRect) -> String { "\(f(rect.minX)) \(f(rect.minY)) \(f(rect.width)) \(f(rect.height))" }
        func t(_ m: CGAffineTransform) -> String { "\(f(m.a)) \(f(m.b)) \(f(m.c)) \(f(m.d)) \(f(m.tx)) \(f(m.ty))" }
        return exact.map { part -> String in
            switch part {
            case .move(let point): return "M \(p(point))"
            case .line(let point): return "L \(p(point))"
            case .quadCurve(let to, let control): return "Q \(p(to)) \(p(control))"
            case .curve(let to, let c1, let c2): return "C \(p(to)) \(p(c1)) \(p(c2))"
            case .closeSubpath: return "Z"
            case .rect(let rect, let m): return "R \(r(rect)) \(t(m))"
            case .roundedRect(let rect, let size, let continuous, let m):
                return "O \(r(rect)) \(f(size.width)) \(f(size.height)) \(continuous ? 1 : 0) \(t(m))"
            case .ellipse(let rect, let m): return "E \(r(rect)) \(t(m))"
            case .arc(let center, let radius, let start, let end, let clockwise, let m):
                return "A \(p(center)) \(f(radius)) \(String(start)) \(String(end)) \(clockwise ? 1 : 0) \(t(m))"
            case .tangentArc(let p1, let p2, let radius, let m): return "N \(p(p1)) \(p(p2)) \(f(radius)) \(t(m))"
            }
        }.joined(separator: " ")
    }

    init?(serialized text: String) {
        exact = nil
        let tokens = text.split(separator: " ")
        var i = 0
        func number() -> CGFloat? {
            guard i < tokens.count, let v = Double(tokens[i]) else { return nil }
            i += 1
            return CGFloat(v)
        }
        while i < tokens.count {
            let op = tokens[i]
            i += 1
            switch op {
            case "M": guard let x = number(), let y = number() else { return nil }; move(to: CGPoint(x: x, y: y))
            case "L": guard let x = number(), let y = number() else { return nil }; addLine(to: CGPoint(x: x, y: y))
            case "R": guard let x = number(), let y = number(), let w = number(), let h = number() else { return nil }; addRect(CGRect(x: x, y: y, width: w, height: h))
            case "Q": guard let x = number(), let y = number(), let w = number(), let h = number(), let r = number() else { return nil }; elements.append(.roundedRect(CGRect(x: x, y: y, width: w, height: h), cornerRadius: r, continuous: false))
            case "E": guard let x = number(), let y = number(), let w = number(), let h = number() else { return nil }; addEllipse(in: CGRect(x: x, y: y, width: w, height: h))
            case "Z": closeSubpath()
            default: return nil
            }
        }
    }
}

/// Sine and cosine without the platform's math library (the wasm build's
/// Foundation has none): reduced to a quarter turn, then a series accurate
/// far past what a drawn point needs.
func _sine(_ x: Double) -> Double {
    let full = 2 * Double.pi
    var a = x.truncatingRemainder(dividingBy: full)
    if a < 0 { a += full }
    var sign = 1.0
    if a > .pi { a -= .pi; sign = -1 }
    if a > .pi / 2 { a = .pi - a }
    let a2 = a * a
    // Taylor terms to a^13: error below 1e-10 on [0, π/2].
    var term = a, sum = a
    for n in stride(from: 2, through: 12, by: 2) {
        term *= -a2 / Double(n * (n + 1))
        sum += term
    }
    return sign * sum
}

func _cosine(_ x: Double) -> Double { _sine(x + .pi / 2) }

/// How a rounded corner curves: a quarter circle, or eased into the sides
/// (ContinuousCorners.swift). A `Path` has the one asked for; the renderers
/// off Apple's platforms still draw a whole rounded rect's as circular.
public enum RoundedCornerStyle: Sendable {
    case circular
    case continuous
}

// SwiftUI's shape shorthands: `.rect(cornerRadius: 24)`, `.capsule`, `.circle`.
extension Shape where Self == Rectangle {
    nonisolated public static var rect: Rectangle { Rectangle() }
}

extension Shape where Self == RoundedRectangle {
    nonisolated public static func rect(cornerRadius: CGFloat, style: RoundedCornerStyle = .continuous) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: style)
    }
}

extension Shape where Self == Capsule {
    nonisolated public static var capsule: Capsule { Capsule() }
}

extension Shape where Self == Circle {
    nonisolated public static var circle: Circle { Circle() }
}

struct _ShapeView {
    let kind: ShapeKind
    let fill: Color?
    let stroke: (Color, CGFloat)?
    /// The `.trim` range, when the shape came through one.
    var trim: (CGFloat, CGFloat)?

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _ShapeView: _InternalPrimitiveView {
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let opacity = ctx.env.opacity
        let node = RenderNode(kind: .shape(
            kind,
            fill: fill.map { $0.opacity(opacity) },
            stroke: stroke.map { ($0.0.opacity(opacity), $0.1) }
        ))
        node.trim = trim
        return node
    }
}

// A bare shape (e.g. `Circle()`) fills with the inherited foreground color.
extension Rectangle: _PrimitiveView {}
extension RoundedRectangle: _PrimitiveView {}
extension Circle: _PrimitiveView {}
extension Capsule: _PrimitiveView {}
extension Ellipse: _PrimitiveView {}

extension Shape {
    nonisolated func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let node = RenderNode(kind: .shape(
            shapeKind,
            fill: ctx.env.foregroundColor.opacity(ctx.env.opacity),
            stroke: nil
        ))
        node.trim = shapeTrim
        return node
    }
}


// The view conformances, in extensions: declared on the type itself they
// would make the whole type main-actor isolated (see `View`).
extension _GradientShapeView: View {}
extension _TrimmedShape: PrimitiveShape {}
extension _TrimmedShape: _InternalPrimitiveView {}
extension _StrokedShape: PrimitiveShape {}
extension Rectangle: PrimitiveShape {}
extension RoundedRectangle: PrimitiveShape {}
extension Circle: PrimitiveShape {}
extension Capsule: PrimitiveShape {}
extension Ellipse: PrimitiveShape {}
extension Rectangle: InsettableShape {
    /// The shape inset by `amount` (frames lay a stroke on the edge, so
    /// the inset shape draws as the shape).
    nonisolated public func inset(by amount: CGFloat) -> some InsettableShape { self }
}
extension RoundedRectangle: InsettableShape {
    /// The shape inset by `amount` (frames lay a stroke on the edge, so
    /// the inset shape draws as the shape).
    nonisolated public func inset(by amount: CGFloat) -> some InsettableShape { self }
}
extension Circle: InsettableShape {
    /// The shape inset by `amount` (frames lay a stroke on the edge, so
    /// the inset shape draws as the shape).
    nonisolated public func inset(by amount: CGFloat) -> some InsettableShape { self }
}
extension Capsule: InsettableShape {
    /// The shape inset by `amount` (frames lay a stroke on the edge, so
    /// the inset shape draws as the shape).
    nonisolated public func inset(by amount: CGFloat) -> some InsettableShape { self }
}
extension Ellipse: InsettableShape {
    /// The shape inset by `amount` (frames lay a stroke on the edge, so
    /// the inset shape draws as the shape).
    nonisolated public func inset(by amount: CGFloat) -> some InsettableShape { self }
}
extension _ShapeFill: View {}
extension _ForegroundFill: View {}
extension _ShapeView: View {}

/// A shape's `path(in:)`, held by the unit-square path made from it.
final class _PathSource: @unchecked Sendable {
    let make: (CGRect) -> Path
    /// What the shape answered, kept for the next frame (`Path.isProportional`
    /// and `Path.sized`; on the main actor, as the tree is encoded).
    var isProportional: Bool?
    var sized: (size: CGSize, path: Path)?
    init(_ make: @escaping (CGRect) -> Path) { self.make = make }
}
