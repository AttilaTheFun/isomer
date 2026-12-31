// Pluggable renderers (see docs/renderer_layers.md).
//
// A renderer is responsible for taking a render tree and figuring out how
// to visualize it. The runtime resolves the SwiftUI view hierarchy into ONE
// canonical `RenderNode` tree (chrome as semantic host-view nodes) and hands
// it to the bound renderer whenever it may have changed; how the tree
// becomes pixels is entirely the renderer's business — the core neither
// knows nor asks what kind of renderer is bound. The concrete renderers
// (DOMRenderer, JetpackComposeRenderer, SwiftUIRenderer, MetalRenderer,
// …) live OUTSIDE the core, in shared/renderers/, and are constructed and
// bound by each platform's bridge.
//
// Renderers build on two core facilities:
//   * `Runtime.installTreeHandlers(_:)` + `fireTreeAppearances(_:)` — the
//     event plumbing for renderers that hand the tree to a component system
//     across an FFI boundary (the wire format lives with the renderers:
//     shared/wire/tree.proto + TreeEncoder.swift).
//   * `Runtime.drawTree(root:)` — the layout + draw walk (with drawn-chrome
//     expansion), for renderers that draw every pixel themselves.

/// How a renderer is integrated into its host.
package import IsomerSwiftUI

package enum IntegrationMode: Sendable, CustomStringConvertible {
    /// Hosted inside an existing native view hierarchy — a SwiftUI view, a
    /// Compose `@Composable`, a React component. The host places the produced
    /// native components anywhere.
    case embedded
    /// Owns a whole window / canvas (the main app struct / a full surface).
    case app

    public var description: String { self == .embedded ? "embedded" : "app" }
}

/// Visualizes render trees. Implement this to render with your own
/// component library (UIKit, CoreAnimation, ...) and bind it with
/// `Renderer.bind(_:)` before `Runtime.start`.
package protocol TreeRenderer: AnyObject {
    /// Consulted only when expanding semantic controls for drawing.
    var componentStyle: ComponentStyle { get }

    /// Visualize the current resolved (pre-layout) tree. Called while a
    /// frame is rendered, which is on the main actor.
    @MainActor func render(tree: RenderNode)

    /// The integration modes this renderer supports. Component-system renderers
    /// (SwiftUI/Compose/React) build native components a host can embed OR
    /// present fullscreen — both. The self-drawing MetalRenderer owns the
    /// entire surface, so it is **app-only**. Enforced in `Runtime.start`.
    var supportedModes: Set<IntegrationMode> { get }

    /// Whether navigation containers serialize SEMANTICALLY (`navstack` /
    /// `navsplit` host-view nodes — title, depth, toolbar items, search,
    /// content as children) for the renderer to map onto its platform's own
    /// navigation idiom: real SwiftUI containers on Apple, a top bar +
    /// columns on the web, Material chrome under Compose. Self-drawing
    /// renderers return false and receive the pre-expanded drawn chrome
    /// instead — they have no platform components to map to. This is an
    /// intrinsic property of the renderer, not host configuration.
    var semanticNavigation: Bool { get }

    /// Whether a lazy List's rows off screen may go as spans: a run of them
    /// as one cell carrying each row's identity (`RenderNode.rowSpan`,
    /// params "spanKeys"), which the host expands into its own placeholder
    /// rows. A host that reads only single placeholder cells returns false.
    var rendersRowSpans: Bool { get }

    /// Whether the host keeps a navigation stack's levels under the top
    /// alive (their compositions, scroll positions and state) when given
    /// them: the `navstack` node then carries the nearest levels under the
    /// top as hidden trailing children (params "hiddenLevels" and
    /// "hiddenKeys", NavigationLevels.swift), and a push or a pop moves a
    /// level between the top and the hidden tail instead of sending it
    /// again. A host that doesn't say so gets the top alone, as before.
    /// A remote head says so in its session's start (`Wire_Start.capabilities`).
    var keepsNavigationLevels: Bool { get }

    /// How many levels under a stack's top a host that keeps them keeps,
    /// the nearest ones (at least 1): what each costs it, against what a pop
    /// beyond them costs (built as before).
    var keptNavigationLevels: Int { get }
}

package extension TreeRenderer {
    var componentStyle: ComponentStyle { .swiftUI }

    /// Component-system renderers support both modes; only the self-drawing
    /// renderer overrides this.
    var supportedModes: Set<IntegrationMode> { [.embedded, .app] }

    /// Component systems map semantic navigation to their platform's idiom;
    /// only the self-drawing renderers override this.
    var semanticNavigation: Bool { true }

    /// Hosts expand row spans only where they say they do.
    var rendersRowSpans: Bool { false }

    /// Hosts keep navigation levels alive only where they say they do.
    var keepsNavigationLevels: Bool { false }

    /// The core's default: the nearest three.
    var keptNavigationLevels: Int { Runtime.keptNavigationLevels }
}

/// The initial binding: renders nothing and logs once, so a missing
/// platform bind is loud in the console rather than a crash.
final class NullRenderer: TreeRenderer {
    private var warned = false

    func render(tree: RenderNode) {
        if !warned {
            warned = true
            Runtime.shared.host?.log(
                "Isomer: no renderer bound — call Renderer.bind(_:) before Runtime.start")
        }
    }
}

package enum Renderer {
    /// The bound renderer of the current root (`Runtime.shared`). Platforms
    /// construct a concrete renderer (shared/renderers/) and bind it before
    /// `Runtime.start`.
    public static var current: any TreeRenderer { Runtime.shared.renderer }

    /// True when the bound renderer draws SwiftMap tile scenes for the
    /// SwiftUI `Map` view (MetalRenderer with SwiftMap linked — see
    /// HostBridge.drawHostView). Set by the platform bridge before start;
    /// when false, `Map` shows its informative placeholder.
    public nonisolated(unsafe) static var hostRendersMaps = false

    /// True when the host shows a map view of its own for a "map" host view
    /// (Apple's hosts), which names its tiles' source itself.
    package nonisolated(unsafe) static var hostMapsNameTheirSource = false

    /// Derived from the bound renderer (`TreeRenderer.semanticNavigation`):
    /// true when navigation serializes as semantic `navstack`/`navsplit`
    /// nodes for the renderer to map natively; false when the guest expands
    /// its own drawn chrome (self-drawing renderers). The current root's,
    /// each root having its own renderer.
    public private(set) static var hostRendersNavigation: Bool {
        get { Runtime.shared.hostRendersNavigation }
        set { Runtime.shared.hostRendersNavigation = newValue }
    }

    /// Derived from the bound renderer (`TreeRenderer.rendersRowSpans`): a
    /// lazy List's rows off screen go as spans. The current root's.
    public private(set) static var hostRendersRowSpans: Bool {
        get { Runtime.shared.hostRendersRowSpans }
        set { Runtime.shared.hostRendersRowSpans = newValue }
    }

    /// How the bound renderer is integrated. Defaults to `.app` (a full
    /// window/canvas); the embedded-adoption path (`Runtime.installRootView`)
    /// sets `.embedded`. `Runtime.start` rejects a renderer that doesn't
    /// support the active mode (e.g. the self-drawing MetalRenderer embedded
    /// in someone else's view hierarchy).
    public static var integrationMode: IntegrationMode {
        get { Runtime.shared.integrationMode }
        set { Runtime.shared.integrationMode = newValue }
    }

    public static func bind(_ renderer: any TreeRenderer) {
        // Expanded controls can change intrinsic size even when the host
        // and semantic navigation policy are unchanged.
        if current.componentStyle != renderer.componentStyle { navigationChanged = true }
        Runtime.shared.renderer = renderer
        let semantic = navigationOverride ?? renderer.semanticNavigation
        // A renderer of the other kind (semantic navigation for drawn
        // chrome, or back: the headless head and a remote head, one after
        // the other): the tree kept for resizes, and every subtree kept for
        // reuse, were built for the one before (Runtime.forgetTreeIfRendererChanged).
        if semantic != hostRendersNavigation { navigationChanged = true }
        hostRendersNavigation = semantic
        // (Lists' cells, spans or single placeholders, kept for the one before.)
        let spans = semantic && renderer.rendersRowSpans
        if spans != hostRendersRowSpans { navigationChanged = true }
        hostRendersRowSpans = spans
        // (The levels kept under a stack's top, for a host that keeps them.)
        let levels = semantic && renderer.keepsNavigationLevels
        if levels != hostKeepsNavigationLevels { navigationChanged = true }
        hostKeepsNavigationLevels = levels
        Runtime.shared.hostKeptNavigationLevels = max(1, renderer.keptNavigationLevels)
    }

    /// Derived from the bound renderer (`TreeRenderer.keepsNavigationLevels`):
    /// a navigation stack keeps the levels under its top and sends them as
    /// its hidden tail. The current root's.
    public private(set) static var hostKeepsNavigationLevels: Bool {
        get { Runtime.shared.hostKeepsNavigationLevels }
        set { Runtime.shared.hostKeepsNavigationLevels = newValue }
    }

    /// Set by `bind` when the navigation the trees are built for changed;
    /// the runtime builds afresh before its next frame or resize.
    static var navigationChanged: Bool {
        get { Runtime.shared.navigationChanged }
        set { Runtime.shared.navigationChanged = newValue }
    }

    /// A host's declared navigation kind (set before `bind` runs at start).
    private nonisolated(unsafe) static var navigationOverride: Bool?

    /// A serializing renderer (a wasm reactor's `SwiftUIRenderer`) forwards
    /// trees to a HOST renderer it cannot see; the host declares its kind
    /// through the reactor's configure channel (`iso_hot_configure
    /// navigation=drawn|semantic`) so a self-drawing host receives
    /// pre-expanded drawn chrome instead of `navstack` host views.
    public static func setHostRendersNavigation(_ semantic: Bool) {
        navigationOverride = semantic
        hostRendersNavigation = semantic
    }
}
