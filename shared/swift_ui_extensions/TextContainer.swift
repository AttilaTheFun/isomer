#if canImport(IsomerSwiftUICore)
import IsomerSwiftUICore
#else
import SwiftUI
#endif

#if canImport(IsomerSwiftUICore) || ISOMER_SWIFTUI
import Observation
#endif

/// Keep one controller per drawn editor to offer Back and Next actions.
/// Page boundaries are offsets in the source, independent of line breaks.
/// Native text views keep their own scrolling and report no pages.
#if canImport(IsomerSwiftUICore) || ISOMER_SWIFTUI
@Observable
#endif
@available(iOS 14, macOS 11, tvOS 14, watchOS 7, *)
public final class TextContainerController {
    public private(set) var canGoBack = false
    public private(set) var canGoForward = false
    /// UTF-16 offsets in the source, or nil until a page is displayed.
    public private(set) var visibleRange: Range<Int>?

    @MainActor public init() {
        #if canImport(IsomerSwiftUICore) || ISOMER_SWIFTUI
        Self.nextIdentity += 1
        identity = String(Self.nextIdentity)
        #endif
    }

    public func goBack() { if canGoBack { request(forward: false) } }
    public func goForward() { if canGoForward { request(forward: true) } }

    private func request(forward: Bool) {
        #if canImport(IsomerSwiftUICore) || ISOMER_SWIFTUI
        guard pending == 0 else { return }
        serial += 1
        pending = forward ? serial : -serial
        #endif
    }

    #if canImport(IsomerSwiftUICore) || ISOMER_SWIFTUI
    @MainActor private static var nextIdentity = 0
    fileprivate let identity: String
    @ObservationIgnored private var serial = 0
    fileprivate var pending = 0

    fileprivate func receive(_ range: Range<Int>, back: Bool, forward: Bool, request: Int) {
        // A resize or swipe can report from the retained tree after its
        // request was acknowledged, before the guest sends a fresh tree.
        guard pending == 0 || request == pending else { return }
        // A moving exclusion can change the range on every frame. Only
        // invalidate controls observing the properties that actually changed.
        if canGoBack != back { canGoBack = back }
        if canGoForward != forward { canGoForward = forward }
        if visibleRange != range { visibleRange = range }
        if pending != 0 { pending = 0 }
    }
    #endif
}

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
                              excluding: [TextExclusion] = [], controller: TextContainerController? = nil) -> TextEditor {
        #if canImport(IsomerSwiftUICore) || ISOMER_SWIFTUI
        let editor = withTextContainer(columns: columns, spacing: spacing, lineHeight: lineHeight,
                                 excluding: excluding.map { shape in
            switch shape {
            case .ellipse(let rect): return .ellipse(rect)
            case .rectangle(let rect): return .rectangle(rect)
            }
        })
        guard let controller else { return editor }
        return editor.withPageControl(controller.identity, request: controller.pending) { [weak controller] range, back, forward, request in
            controller?.receive(range, back: back, forward: forward, request: request)
        }
        #else
        return self
        #endif
    }
}
