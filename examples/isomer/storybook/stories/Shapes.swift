// Shapes and color: the built-in shapes, strokes, paths, gradients,
// materials, colors, and effects.

import SwiftUI

extension StoryCatalog {
    static let shapes = StoryArea(id: "shapes", title: "Shapes and Color", symbol: "circle.square", stories: [
        Story(
            "shapes.basic", "Shapes",
            summary: "The built-in shapes, filled. A shape takes all the space it is offered; a frame sizes it."
        ) { BasicShapesStory() },
        Story(
            "shapes.stroke", "Strokes",
            summary: "A shape's outline: its width, dashes and caps, and part of it trimmed away, as a progress ring is."
        ) { StrokesStory() },
        Story(
            "shapes.path", "Path and Shape",
            summary: "A shape of your own: a path drawn in the rectangle it is given, filled and stroked like the built-in ones."
        ) { PathStory() },
        Story(
            "shapes.background", "A shape behind a view", resultFirst: true,
            summary: "A shape of your own as a view's background, with geometry of its own: corners of a set radius drawn with arcs, the same in a segment of any width."
        ) { ShapeBackgroundStory() },
        Story(
            "shapes.arcs", "Arcs and curves",
            summary: "A path's arcs and curves: an arc around a centre, a corner rounded between two lines, quadratic and cubic Béziers, and a Core Graphics path brought over whole."
        ) { ArcsStory() },
        Story(
            "shapes.gradients", "Gradients",
            summary: "Colors blended along a line, out from a point, and around a centre."
        ) { GradientsStory() },
        Story(
            "shapes.gradientstyles", "Gradients as styles",
            summary: "The same gradients written as shape styles, .linearGradient(…), .radialGradient(…) and .conicGradient(…), where a fill or foreground style takes them, from stops as well as colours."
        ) { GradientStylesStory() },
        Story(
            "shapes.elliptical", "Elliptical gradients",
            summary: "A radial gradient stretched to its shape's bounds (EllipticalGradient, its radii fractions of them), and a colour's own gradient (Color.gradient), a fill lighter at the top."
        ) { EllipticalGradientsStory() },
        Story(
            "shapes.rotation", "Rotated shapes",
            summary: "A shape turned about its centre or a corner with rotation(_:anchor:): still a shape, so it fills and strokes like any other."
        ) { RotatedShapesStory() },
        Story(
            "shapes.colors", "Colors",
            summary: "The system colors, which adapt to light and dark appearance, and colors of your own."
        ) { ColorsStory() },
        Story(
            "shapes.materials", "Materials",
            summary: "Translucent backgrounds that blur what is behind them."
        ) { MaterialsStory() },
        Story(
            "shapes.effects", "Shadows and effects",
            summary: "A shadow under a view, a blur over it, its opacity, and a shape it is clipped to."
        ) { EffectsStory() },
        Story(
            "shapes.shadows", "Shadows in a color",
            summary: "A shadow's own color, blur and offset: one set to a side, and one all the way round."
        ) { ColoredShadowsStory() },
        Story(
            "shapes.mask", "Masks",
            summary: "A view shown only where its mask is drawn (mask): a gradient cut to the largest circle its frame holds, and one shown across part of its width, the mask aligned to its leading edge."
        ) { MaskStory() },
    ])
}

// story: shapes.basic
struct BasicShapesStory: View {
    var body: some View {
        HStack(spacing: 12) {
            Rectangle().fill(Color.red).frame(width: 50, height: 50)
            RoundedRectangle(cornerRadius: 12).fill(Color.orange).frame(width: 50, height: 50)
            Circle().fill(Color.green).frame(width: 50, height: 50)
            Capsule().fill(Color.blue).frame(width: 80, height: 40)
            Ellipse().fill(Color.purple).frame(width: 70, height: 44)
        }
    }
}
// end story

// story: shapes.stroke
struct StrokesStory: View {
    @State private var progress = 0.7

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                Circle().stroke(Color.blue, lineWidth: 4).frame(width: 56, height: 56)
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.orange, style: StrokeStyle(lineWidth: 3, dash: [8, 4]))
                    .frame(width: 80, height: 56)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(Color.green, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 56, height: 56)
            }
            Slider(value: $progress)
        }
    }
}
// end story

// story: shapes.path
struct PathStory: View {
    struct Wave: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addQuadCurve(to: CGPoint(x: rect.midX, y: rect.midY), control: CGPoint(x: rect.width * 0.25, y: rect.minY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.midY), control: CGPoint(x: rect.width * 0.75, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
            return path
        }
    }

    struct Triangle: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
            return path
        }
    }

    var body: some View {
        HStack(spacing: 20) {
            Wave().fill(Color.blue.opacity(0.6)).frame(width: 160, height: 70)
            Triangle().fill(Color.orange).frame(width: 60, height: 60)
            Triangle().stroke(Color.red, lineWidth: 3).frame(width: 60, height: 60)
        }
    }
}
// end story

// story: shapes.background
struct ShapeBackgroundStory: View {
    /// A rectangle with its own radius at each corner: lines and quarter
    /// arcs of a set size, so it draws the same in a segment of any width.
    struct Segment: Shape {
        let topLeft: CGFloat, bottomLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat

        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX + topLeft, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - topRight, y: rect.minY))
            path.addArc(center: CGPoint(x: rect.maxX - topRight, y: rect.minY + topRight),
                        radius: topRight, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bottomRight))
            path.addArc(center: CGPoint(x: rect.maxX - bottomRight, y: rect.maxY - bottomRight),
                        radius: bottomRight, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
            path.addLine(to: CGPoint(x: rect.minX + bottomLeft, y: rect.maxY))
            path.addArc(center: CGPoint(x: rect.minX + bottomLeft, y: rect.maxY - bottomLeft),
                        radius: bottomLeft, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + topLeft))
            path.addArc(center: CGPoint(x: rect.minX + topLeft, y: rect.minY + topLeft),
                        radius: topLeft, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
            path.closeSubpath()
            return path
        }
    }

    let steps = ["Submitted", "In Review", "Complete"]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, title in
                let first = index == 0, last = index == steps.count - 1
                Text(title)
                    .foregroundStyle(.white)
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(Segment(topLeft: first ? 12 : 2, bottomLeft: first ? 12 : 2,
                                        topRight: last ? 12 : 2, bottomRight: last ? 12 : 2).fill(Color.blue))
            }
        }
        .padding(.horizontal, 16)
    }
}
// end story

// story: shapes.arcs
struct ArcsStory: View {
    /// A shape whose path a closure draws, in a 60-point square.
    struct Drawn: Shape {
        let draw: @Sendable (inout Path) -> Void
        func path(in rect: CGRect) -> Path { Path(draw) }
    }
    var body: some View {
        HStack(spacing: 16) {
            Drawn { p in // an arc around a centre: a pie slice
                p.move(to: CGPoint(x: 30, y: 30))
                p.addArc(center: CGPoint(x: 30, y: 30), radius: 30, startAngle: .degrees(-90), endAngle: .degrees(150), clockwise: false)
            }.fill(Color.blue).frame(width: 60, height: 60)
            Drawn { p in // a corner rounded between two lines, then a quadratic curve
                p.move(to: CGPoint(x: 2, y: 60))
                p.addArc(tangent1End: CGPoint(x: 2, y: 2), tangent2End: CGPoint(x: 60, y: 2), radius: 24)
                p.addQuadCurve(to: CGPoint(x: 58, y: 60), control: CGPoint(x: 58, y: 2))
            }.stroke(Color.orange, lineWidth: 4).frame(width: 60, height: 60)
            Drawn { p in // two cubic curves: a heart
                p.move(to: CGPoint(x: 30, y: 58))
                p.addCurve(to: CGPoint(x: 30, y: 16), control1: CGPoint(x: -6, y: 32), control2: CGPoint(x: 12, y: -6))
                p.addCurve(to: CGPoint(x: 30, y: 58), control1: CGPoint(x: 48, y: -6), control2: CGPoint(x: 66, y: 32))
            }.fill(Color.red).frame(width: 60, height: 60)
            Drawn { p in // a Core Graphics path, brought over whole
                p = Path(CGPath(ellipseIn: CGRect(x: 0, y: 15, width: 60, height: 30), transform: nil))
            }.fill(Color.purple).frame(width: 60, height: 60)
        }
    }
}
// end story

// story: shapes.gradients
struct GradientsStory: View {
    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 14)
                .fill(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 90, height: 90)
            Circle()
                .fill(RadialGradient(colors: [.yellow, .orange, .red], center: .center, startRadius: 4, endRadius: 45))
                .frame(width: 90, height: 90)
            Circle()
                .fill(AngularGradient(colors: [.red, .yellow, .green, .blue, .purple, .red], center: .center))
                .frame(width: 90, height: 90)
        }
    }
}
// end story

// story: shapes.gradientstyles
struct GradientStylesStory: View {
    var body: some View {
        HStack(spacing: 12) {
            Capsule()
                .fill(.linearGradient(stops: [.init(color: .teal, location: 0), .init(color: .indigo, location: 0.8)],
                                      startPoint: .leading, endPoint: .trailing))
                .frame(width: 90, height: 44)
            Circle()
                .fill(.radialGradient(colors: [.white, .pink], center: .center, startRadius: 2, endRadius: 40))
                .frame(width: 80, height: 80)
            Circle()
                .fill(.conicGradient(colors: [.orange, .yellow, .orange], center: .center))
                .frame(width: 80, height: 80)
        }
    }
}
// end story

// story: shapes.elliptical
struct EllipticalGradientsStory: View {
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Rectangle()
                    .fill(EllipticalGradient(colors: [.yellow, .orange, .red]))
                    .frame(width: 140, height: 70)
                Capsule()
                    .fill(.ellipticalGradient(colors: [.white, .blue], center: .center,
                                              startRadiusFraction: 0.1, endRadiusFraction: 0.6))
                    .frame(width: 120, height: 50)
            }
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.green.gradient)
                    .frame(width: 90, height: 60)
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.purple.gradient)
                    .frame(width: 90, height: 60)
                Circle()
                    .fill(.linearGradient(Color.pink.gradient, startPoint: .leading, endPoint: .trailing))
                    .frame(width: 60, height: 60)
            }
        }
    }
}
// end story

// story: shapes.rotation
struct RotatedShapesStory: View {
    var body: some View {
        HStack(spacing: 24) {
            Rectangle()
                .rotation(.degrees(45))
                .fill(.orange)
                .frame(width: 60, height: 60)
            RoundedRectangle(cornerRadius: 8)
                .rotation(.degrees(20), anchor: .bottomLeading)
                .stroke(.blue, lineWidth: 3)
                .frame(width: 80, height: 50)
            Capsule()
                .rotation(.degrees(-30))
                .fill(.green)
                .frame(width: 80, height: 30)
        }
        .padding(20)
    }
}
// end story

// story: shapes.colors
struct ColorsStory: View {
    private let system: [Color] = [.red, .orange, .yellow, .green, .mint, .teal, .cyan, .blue, .indigo, .purple, .pink, .brown, .gray]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                ForEach(system.indices, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 4).fill(system[index]).frame(height: 32)
                }
            }
            HStack(spacing: 8) {
                Circle().fill(Color(red: 0.2, green: 0.5, blue: 0.9)).frame(width: 32, height: 32)
                Circle().fill(Color.blue.opacity(0.5)).frame(width: 32, height: 32)
                Circle().fill(Color.blue.opacity(0.2)).frame(width: 32, height: 32)
                Circle().fill(Color.accentColor).frame(width: 32, height: 32)
                Text("Primary").foregroundColor(.primary)
                Text("Secondary").foregroundColor(.secondary)
            }
        }
    }
}
// end story

// story: shapes.materials
struct MaterialsStory: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [.pink, .orange, .yellow], startPoint: .leading, endPoint: .trailing)
            HStack(spacing: 10) {
                Text("Ultra thin").padding(10).background(.ultraThinMaterial)
                Text("Regular").padding(10).background(.regularMaterial)
                Text("Thick").padding(10).background(.thickMaterial)
            }
            .font(.footnote)
        }
        .frame(height: 100)
        .cornerRadius(14)
    }
}
// end story

// story: shapes.effects
struct EffectsStory: View {
    var body: some View {
        HStack(spacing: 20) {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.white)
                .frame(width: 70, height: 70)
                .shadow(color: .black.opacity(0.3), radius: 10, x: 0, y: 5)
            Text("Blur")
                .font(.title)
                .blur(radius: 2)
            Circle().fill(Color.blue).frame(width: 60, height: 60).opacity(0.4)
            LinearGradient(colors: [.green, .blue], startPoint: .top, endPoint: .bottom)
                .frame(width: 70, height: 70)
                .clipShape(Capsule())
        }
        .padding(10)
    }
}
// end story

// story: shapes.shadows
struct ColoredShadowsStory: View {
    var body: some View {
        HStack(spacing: 40) {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.orange)
                .frame(width: 70, height: 70)
                .shadow(color: .red, radius: 4, x: 12, y: 12)
            Circle()
                .fill(Color.white)
                .frame(width: 60, height: 60)
                .shadow(color: .blue, radius: 12)
        }
        .padding(20)
    }
}
// end story

// story: shapes.mask
struct MaskStory: View {
    var body: some View {
        HStack(spacing: 16) {
            Rectangle()
                .fill(LinearGradient(colors: [.purple, .orange], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 140, height: 100)
                .mask { Circle() }
            Rectangle()
                .fill(LinearGradient(colors: [.blue, .green], startPoint: .leading, endPoint: .trailing))
                .frame(width: 140, height: 100)
                .mask(alignment: .leading) { RoundedRectangle(cornerRadius: 16).frame(width: 90) }
        }
    }
}
// end story
