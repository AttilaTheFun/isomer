import Foundation

public enum ColorScheme: Equatable, Sendable {
    case light
    case dark
}

/// An sRGB color (0...1 components) that can carry a separate **dark-scheme**
/// variant. The `red`/`green`/`blue`/`alpha` accessors (Isomer's, not
/// Apple's: `package`) resolve against the runtime's current `colorScheme`,
/// so every host draw call adapts to dark mode automatically. Semantic colors (`.primary`, `.secondary`, the bar
/// / background / separator fills) define both variants.
public struct Color: Hashable, Sendable {
    let lr: Double, lg: Double, lb: Double, la: Double
    let dr: Double, dg: Double, db: Double, da: Double
    let hasDark: Bool
    /// A system colour's name ("green", "accentColor", "primary"…), with the
    /// opacity applied to it: hosts with the system's own colours use it
    /// (dynamic, and treated by glass and vibrancy as the system's are).
    var systemName: String?
    var systemOpacity: Double = 1

    package var red: Double { resolveDark ? dr : lr }
    package var green: Double { resolveDark ? dg : lg }
    package var blue: Double { resolveDark ? db : lb }
    package var alpha: Double { resolveDark ? da : la }

    private var resolveDark: Bool { hasDark && Runtime.shared.colorScheme == .dark }

    /// The colour spaces a colour can be given in. Isomer's hosts draw in
    /// sRGB; the others are taken as sRGB values.
    public enum RGBColorSpace: Hashable, Sendable {
        case sRGB
        case sRGBLinear
        case displayP3
    }

    public init(_ colorSpace: Color.RGBColorSpace = .sRGB, red: Double, green: Double, blue: Double, opacity: Double = 1) {
        lr = red; lg = green; lb = blue; la = opacity
        dr = red; dg = green; db = blue; da = opacity
        hasDark = false
    }

    public init(_ colorSpace: Color.RGBColorSpace = .sRGB, white: Double, opacity: Double = 1) {
        self.init(colorSpace, red: white, green: white, blue: white, opacity: opacity)
    }

    private init(
        l: (Double, Double, Double, Double),
        d: (Double, Double, Double, Double)
    ) {
        lr = l.0; lg = l.1; lb = l.2; la = l.3
        dr = d.0; dg = d.1; db = d.2; da = d.3
        hasDark = true
    }

    /// A scheme-adaptive color: distinct light and dark values.
    static func dynamic(
        light: (Double, Double, Double, Double),
        dark: (Double, Double, Double, Double)
    ) -> Color {
        Color(l: light, d: dark)
    }

    /// A scheme-adaptive color from two concrete colors: `light` under the
    /// light scheme, `dark` under the dark one (an adaptive argument gives
    /// its matching variant). Apps reach it as the Isomer module's
    /// `Color.dynamic(light:dark:)`.
    static func dynamic(light: Color, dark: Color) -> Color {
        Color(
            l: (light.lr, light.lg, light.lb, light.la),
            d: (dark.dr, dark.dg, dark.db, dark.da)
        )
    }

    package static func _dynamic(light: Color, dark: Color) -> Color {
        dynamic(light: light, dark: dark)
    }

    public func opacity(_ value: Double) -> Color {
        var faded = hasDark
            ? Color(l: (lr, lg, lb, la * value), d: (dr, dg, db, da * value))
            : Color(red: lr, green: lg, blue: lb, opacity: la * value)
        faded.systemName = systemName
        faded.systemOpacity = systemOpacity * value
        return faded
    }

    /// A system colour: Apple's light and dark values, and its name.
    static func system(_ name: String, light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        var color = Color(
            l: (light.0 / 255, light.1 / 255, light.2 / 255, 1), d: (dark.0 / 255, dark.1 / 255, dark.2 / 255, 1))
        color.systemName = name
        return color
    }

    /// A named colour with no dark variant of its own (black, white, clear).
    private func named(_ name: String) -> Color {
        var color = self
        color.systemName = name
        return color
    }

    public static let clear = Color(white: 0, opacity: 0).named("clear")
    public static let black = Color(white: 0).named("black")
    public static let white = Color(white: 1).named("white")
    // The system colours: Apple's light and dark values since iOS 26, as iOS
    // 27.2 resolves them, of 255.
    public static let gray = Color.system("gray", light: (142, 142, 147), dark: (142, 142, 147))
    public static let red = Color.system("red", light: (255, 56, 60), dark: (255, 66, 69))
    public static let orange = Color.system("orange", light: (255, 141, 40), dark: (255, 146, 48))
    public static let yellow = Color.system("yellow", light: (255, 204, 0), dark: (255, 214, 0))
    public static let green = Color.system("green", light: (52, 199, 89), dark: (48, 209, 88))
    public static let mint = Color.system("mint", light: (0, 200, 179), dark: (0, 218, 195))
    public static let teal = Color.system("teal", light: (0, 195, 208), dark: (0, 210, 224))
    public static let cyan = Color.system("cyan", light: (0, 192, 232), dark: (60, 211, 254))
    public static let blue = Color.system("blue", light: (0, 136, 255), dark: (0, 145, 255))
    public static let indigo = Color.system("indigo", light: (97, 85, 245), dark: (109, 124, 255))
    public static let purple = Color.system("purple", light: (203, 48, 224), dark: (219, 52, 242))
    public static let pink = Color.system("pink", light: (255, 45, 85), dark: (255, 55, 95))
    public static let brown = Color.system("brown", light: (172, 127, 94), dark: (183, 138, 102))

    // Semantic colors (light / dark).
    public static let primary = Color.dynamic(
        light: (0, 0, 0, 0.85), dark: (1, 1, 1, 0.92)).named("primary")
    public static let secondary = Color.dynamic(
        light: (0.24, 0.24, 0.26, 0.6), dark: (0.92, 0.92, 0.96, 0.6)).named("secondary")
    public static let accentColor = Color.system("accentColor", light: (0, 136, 255), dark: (0, 145, 255))

    /// The window/background fill (drawn behind everything each frame).
    static let windowBackground = Color.dynamic(
        light: (1, 1, 1, 1), dark: (0.07, 0.07, 0.08, 1)).named("windowBackground")
    // The grounds below are named on the wire too ("fillName"): a host
    // with a palette of its own for them (the desktop web's, the Mac's)
    // draws them in it; others take the colour.
    /// Grouped-content backdrop (Form, behind sections).
    static let groupedBackground = Color.dynamic(
        light: (0.95, 0.95, 0.96, 1), dark: (0, 0, 0, 1)).named("groupedBackground")
    /// Cards / list rows / sheets / sidebar.
    static let secondaryBackground = Color.dynamic(
        light: (1, 1, 1, 1), dark: (0.11, 0.11, 0.12, 1)).named("secondaryBackground")
    /// The grouped palette in a sheet, raised as iOS raises a sheet's
    /// content in the dark scheme (the same in light).
    static let elevatedGroupedBackground = Color.dynamic(
        light: (0.95, 0.95, 0.96, 1), dark: (0.11, 0.11, 0.12, 1)).named("elevatedGroupedBackground")
    static let elevatedSecondaryBackground = Color.dynamic(
        light: (1, 1, 1, 1), dark: (0.17, 0.17, 0.18, 1)).named("elevatedSecondaryBackground")
    /// A GroupBox's ground, that of a box in it, and of one in that, as iOS
    /// 27.2 draws them.
    static let groupBoxBackground = Color.system("groupBoxBackground", light: (242, 242, 247), dark: (28, 28, 30))
    static let groupBoxInner = Color.system("groupBoxInner", light: (255, 255, 255), dark: (44, 44, 46))
    static let groupBoxInnermost = Color.system("groupBoxInnermost", light: (242, 242, 247), dark: (58, 58, 60))
    /// Navigation / tab bar.
    static let barBackground = Color.dynamic(
        light: (0.97, 0.97, 0.97, 1), dark: (0.12, 0.12, 0.13, 1)).named("barBackground")
    /// Hairline separators.
    static let separator = Color.dynamic(
        light: (0, 0, 0, 0.12), dark: (1, 1, 1, 0.15))
    /// Subtle fill (gallery cards, control backgrounds).
    static let subtleFill = Color.dynamic(
        light: (0, 0, 0, 0.04), dark: (1, 1, 1, 0.08))
}

// `Color` is itself a View in SwiftUI (it fills the proposed space).
extension Color: View {
    public typealias Body = Never
}

extension Color: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        // Honor the inherited opacity (`.opacity`/`.disabled`) so a `Color`
        // (including as a `.background`) fades like text and images do.
        RenderNode(kind: .shape(.rectangle, fill: self.opacity(ctx.env.opacity), stroke: nil))
    }
}

extension Gradient {
    /// How colours are blended between stops, and by `Color.mix`: in the
    /// device's own RGB, or perceptually (Oklab), where a blend's middle
    /// looks halfway between its ends.
    public struct ColorSpace: Hashable, Sendable {
        let perceptual: Bool
        public static let device = ColorSpace(perceptual: false)
        public static let perceptual = ColorSpace(perceptual: true)
    }
}

extension Color {
    /// This colour blended `fraction` of the way to `rhs` (0 this, 1 that),
    /// in light and dark appearance alike.
    public func mix(with rhs: Color, by fraction: Double, in colorSpace: Gradient.ColorSpace = .perceptual) -> Color {
        let t = min(max(fraction, 0), 1)
        func blend(_ a: (Double, Double, Double, Double), _ b: (Double, Double, Double, Double)) -> (Double, Double, Double, Double) {
            let alpha = a.3 + (b.3 - a.3) * t
            guard colorSpace.perceptual else {
                return (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t, alpha)
            }
            let p = Self.oklab(a.0, a.1, a.2), q = Self.oklab(b.0, b.1, b.2)
            let rgb = Self.srgb(p.0 + (q.0 - p.0) * t, p.1 + (q.1 - p.1) * t, p.2 + (q.2 - p.2) * t)
            return (rgb.0, rgb.1, rgb.2, alpha)
        }
        let light = blend((lr, lg, lb, la), (rhs.lr, rhs.lg, rhs.lb, rhs.la))
        guard hasDark || rhs.hasDark else { return Color(red: light.0, green: light.1, blue: light.2, opacity: light.3) }
        return .dynamic(light: light, dark: blend((dr, dg, db, da), (rhs.dr, rhs.dg, rhs.db, rhs.da)))
    }

    /// sRGB (gamma-encoded, 0...1) to Oklab.
    private static func oklab(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let (lr, lg, lb) = (linear(r), linear(g), linear(b))
        let l = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
        let m = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
        let s = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    /// Oklab back to sRGB, clamped to 0...1.
    private static func srgb(_ L: Double, _ a: Double, _ b: Double) -> (Double, Double, Double) {
        let l = pow(L + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(L - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(L - 0.0894841775 * a - 1.2914855480 * b, 3)
        func encoded(_ c: Double) -> Double {
            let v = c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
            return min(max(v, 0), 1)
        }
        return (encoded(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
                encoded(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
                encoded(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s))
    }
}
