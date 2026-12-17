// The concrete renderers. Pluggable — they live OUTSIDE the core
// (shared/swift_ui_core knows only the `TreeRenderer` protocol); each
// platform bridge constructs one and installs it with `Renderer.bind(_:)`
// before `Runtime.start`. See docs/renderer_layers.md.

/// Base for component-system renderers: encodes the tree as a protobuf message
/// (tree.proto) and hands it to the platform transport (an FFI call to the
/// host's tree consumer), then fires lifecycle for newly appearing nodes.
package class ComponentSystemRenderer: TreeRenderer {
    private let send: ([UInt8]) -> Void
    // Retained across frames: every frame ships a `Patch` diffed against the
    // previous tree — patches are the ONLY wire format (the first patch after
    // start is a single full-tree op at "n", so cold start is unchanged).
    private let encoder = FlatTreeEncoder()

    /// `handlePrefix`: what this renderer's handler ids start with, for a
    /// root beside another (a scene by key; FlatTreeEncoder.handlePrefix).
    /// `keepsNavigationLevels`: the host's own renderer keeps a stack's
    /// levels under the top (its build says so: Android's Compose host).
    public init(handlePrefix: String = "", keepsNavigationLevels: Bool = false, send: @escaping ([UInt8]) -> Void) {
        self.send = send
        self.keepsNavigationLevels = keepsNavigationLevels
        encoder.handlePrefix = handlePrefix
    }

    /// Whether this host expands row spans (`TreeRenderer.rendersRowSpans`):
    /// the hosts whose lists do say so.
    package var rendersRowSpans: Bool { false }

    /// Whether this host keeps a stack's levels under the top alive
    /// (`TreeRenderer.keepsNavigationLevels`): off until the host says it
    /// does. A remote head says so in its session's start (RemoteSession);
    /// in process, the bridge of a host that does (Android's: IsoNavStack).
    /// Read when the renderer is bound.
    package var keepsNavigationLevels = false

    /// How many levels under a stack's top it keeps when it keeps them
    /// (`TreeRenderer.keptNavigationLevels`): the core's three, unless a
    /// host's renderer says otherwise.
    package var keptNavigationLevels: Int { Runtime.keptNavigationLevels }

    // Colors resolve against the CURRENT scheme when the tree serializes, but
    // the differ compares unresolved values — so a scheme flip alone looks
    // like "no change". Track the encoded scheme and re-send the full tree
    // when it flips (dark mode repaints everything anyway).
    private var encodedScheme: ColorScheme?

    public func render(tree: RenderNode) {
        if encodedScheme != Runtime.shared.colorScheme {
            encodedScheme = Runtime.shared.colorScheme
            encoder.resetRetainedTree()
        }
        // The encoder keeps every handler and appearance of the tree it
        // retains (a pass from a frame's changes replaces those of the
        // subtrees it flattened again), so event routing stays complete
        // though only a patch is shipped.
        let bytes = encoder.encodePatch(root: tree)
        Runtime.shared.installTreeHandlers(encoder.handlers)
        send(bytes)
        if encoder.appearancesChanged {
            Runtime.shared.fireTreeAppearances(encoder.appearances, disappearances: encoder.disappearances)
        }
    }
}

/// DOM components on the web (React's kind, run by Isomer's DOM core: runtime/dom_core.js).
package final class DOMRenderer: ComponentSystemRenderer {
    /// Its lazy list draws a span's rows as placeholder cells (dom_renderer.js).
    override package var rendersRowSpans: Bool { true }
}

/// Jetpack Compose composables on Android.
package final class JetpackComposeRenderer: ComponentSystemRenderer {
    /// Its lazy list draws a span's rows as placeholder items (FlatTree.kt's RowSpans).
    override package var rendersRowSpans: Bool { true }
    /// The level under the top alone: each kept level costs the guest its
    /// built rows (about 5.5 MB for a 1000-row list on a Pixel 3a), and a
    /// back goes to the level under the top most of the time.
    override package var keptNavigationLevels: Int { 1 }
}

/// The real SwiftUI on Apple platforms — the tree consumer for running the
/// wasm-compiled runtime under an embedded interpreter (see the hot-reload
/// example host).
package final class SwiftUIRenderer: ComponentSystemRenderer {}
