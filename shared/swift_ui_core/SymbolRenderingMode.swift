// `SymbolRenderingMode` and `.symbolRenderingMode(_:)`: how an SF Symbol's
// layers take their colours, as Apple's. The mode travels to the host with
// the symbol (param "symbolMode"): one with the system's symbols draws them in
// it. The others' symbols are drawings of one layer, so there every mode is
// the foreground colour, but a multicolour symbol that Apple draws in one
// colour of its own has that.

/// How the layers of a symbol are coloured.
public struct SymbolRenderingMode: Sendable {
    let name: String

    /// One layer, in the foreground style.
    public static let monochrome = SymbolRenderingMode(name: "monochrome")
    /// Each layer in the colour the symbol says.
    public static let multicolor = SymbolRenderingMode(name: "multicolor")
    /// The foreground style, fainter a layer at a time.
    public static let hierarchical = SymbolRenderingMode(name: "hierarchical")
    /// A foreground style for each layer.
    public static let palette = SymbolRenderingMode(name: "palette")

    /// The colour of a symbol drawn in one of its own in `.multicolor`.
    static func ownColor(ofSymbol name: String) -> Color? {
        switch name {
        case "sun.max.fill", "star.fill", "exclamationmark.triangle.fill": .yellow
        case "heart.fill": .red
        case "location.fill", "checkmark.circle.fill": .blue
        default: nil
        }
    }
}

struct _SymbolRenderingModeKey: EnvironmentKey {
    static let defaultValue: SymbolRenderingMode? = nil
}

extension EnvironmentValues {
    /// The rendering mode of the symbols inside; nil, each symbol's own.
    public var symbolRenderingMode: SymbolRenderingMode? {
        get { self[_SymbolRenderingModeKey.self] }
        set { self[_SymbolRenderingModeKey.self] = newValue }
    }
}

extension View {
    /// The rendering mode of the symbols inside.
    nonisolated public func symbolRenderingMode(_ mode: SymbolRenderingMode?) -> some View {
        _EnvironmentModifier(child: self, descend: "symbolmode") { env in env.symbolRenderingMode = mode }
    }
}

extension Image {
    /// This symbol's rendering mode.
    public func symbolRenderingMode(_ mode: SymbolRenderingMode?) -> Image {
        var copy = self
        copy.symbolMode = mode
        return copy
    }
}
