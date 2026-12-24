#if canImport(IsomerSwiftUICore)
import IsomerSwiftUICore
#else
import SwiftUI
#endif

/// A region reserved in the editor's local coordinates, in points.
public enum TextExclusion: Equatable, Sendable {
    case ellipse(CGRect)
    case rectangle(CGRect)
}

@available(iOS 14, macOS 11, tvOS 14, watchOS 7, *)
extension TextEditor {
    /// Flow text through up to eight columns, leaving the specified shapes
    /// clear. The minimum and default line height is 1.3 times the font size.
    /// Narrow containers collapse to one column. Native editors keep their
    /// ordinary rectangular layout.
    public func textContainer(columns: Int = 1, spacing: CGFloat = 20, lineHeight: CGFloat? = nil,
                              excluding: [TextExclusion] = []) -> TextEditor {
        #if canImport(IsomerSwiftUICore)
        return withTextContainer(columns: columns, spacing: spacing, lineHeight: lineHeight,
                                 excluding: excluding.map { shape in
            switch shape {
            case .ellipse(let rect): return .ellipse(rect)
            case .rectangle(let rect): return .rectangle(rect)
            }
        })
        #else
        return self
        #endif
    }
}
