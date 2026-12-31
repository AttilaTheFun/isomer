// Embeds one wasm feature bundle in a native SwiftUI hierarchy. It owns a
// `WasmViewModel`, starts a `WasmBundleProvider` to load (and hot-reload) the
// bundle, sizes the feature to the space it is given, and renders the emitted
// tree with real SwiftUI (`IsomerTreeView`). Drop it into any SwiftUI view
// or wrap it in a `UIHostingController`.
//
//     WasmView(provider: BundledWasmProvider(resource: "profile"))
//
// A feature linked as a side module runs over a runtime module the view is
// given once (docs/side_modules.md); its bundles name it, and a reload swaps
// the side module alone:
//
//     WasmView(
//         provider: provider,  // bundles of kind .sideModule(runtime: "app-runtime-12")
//         runtimeModule: .mixed(
//             name: "app-runtime-12", source: .packaged(resource: "runtime")!, native: native))
//
// Native services the feature consumes are injected as `dependencies` (the
// app's generated `Dependencies` builders); Foundation's networking goes in
// beneath them by default, so the feature's URLSession is Apple's
// (//shared/isomer_network_host/urlsession). Presentation escaping the frame is deferred (a
// feature's sheets render within its own bounds).

import SwiftFFIWasmHost
import SwiftUI
#if ISO_GPU_TREE_VIEW
import class IsomerGPUTreeView.GPUTreeView
#endif

/// How a WasmView draws the feature's tree: real SwiftUI (`IsomerTreeView`,
/// the platform's component-system renderer) or the MetalRenderer
/// (`GPUTreeView` on iOS and macOS).
public enum WasmViewRenderer: Sendable {
    case swiftUI
    case gpu
}
// Re-exported so a host that imports IsomerWasmView can register bridged
// native views (BridgedViewRegistry) without a separate dependency.
@_exported import IsomerTree

public struct WasmView: View {
    @StateObject private var runtime: WasmViewModel
    @Environment(\.colorScheme) private var hostColorScheme
    @Environment(\.scenePhase) private var hostScenePhase
    #if os(iOS)
    // The system's size classes, which the guest takes for its own: an
    // iPhone held sideways is compact wide at 874 points, past the guest's
    // own 700-point rule.
    @Environment(\.horizontalSizeClass) private var hostHorizontalSizeClass
    @Environment(\.verticalSizeClass) private var hostVerticalSizeClass
    #endif
    private let provider: BundleProvider
    private let runtimeModule: WasmRuntimeModule?
    private let ffiModulePrefix: String?
    private let dependencies: [String: SwiftFFIDependency]
    private let onStatus: ((String) -> Void)?
    private let renderer: WasmViewRenderer

    /// - runtimeModule: the runtime module the provider's side-module
    ///   bundles run over (`WasmRuntimeModule.interpreted(…)`, or `.mixed(…)`
    ///   with the app's native part), given once; reactors don't need one.
    public init(
        provider: BundleProvider,
        runtimeModule: WasmRuntimeModule? = nil,
        ffiModulePrefix: String? = nil,
        dependencies: [String: SwiftFFIDependency] = [:],
        renderer: WasmViewRenderer = .swiftUI,
        onStatus: ((String) -> Void)? = nil
    ) {
        self.init(
            model: WasmViewModel(), provider: provider, runtimeModule: runtimeModule,
            ffiModulePrefix: ffiModulePrefix, dependencies: dependencies, renderer: renderer, onStatus: onStatus)
    }

    /// The caller-owned-model variant: hand in the `WasmViewModel` you keep a
    /// reference to. A host whose injected services answer ASYNCHRONOUSLY
    /// needs this — the service performs its work and completes back into the
    /// feature via `model.complete(...)` (or raw `engineRuntime` calls), so it
    /// must reach the model the view drives.
    public init(
        model: WasmViewModel,
        provider: BundleProvider,
        runtimeModule: WasmRuntimeModule? = nil,
        ffiModulePrefix: String? = nil,
        dependencies: [String: SwiftFFIDependency] = [:],
        renderer: WasmViewRenderer = .swiftUI,
        onStatus: ((String) -> Void)? = nil
    ) {
        _runtime = StateObject(wrappedValue: model)
        self.provider = provider
        self.runtimeModule = runtimeModule
        self.ffiModulePrefix = ffiModulePrefix
        self.dependencies = dependencies
        self.renderer = renderer
        self.onStatus = onStatus
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                #if ISO_GPU_TREE_VIEW
                if renderer == .gpu {
                    GPUTreeHost(model: runtime)
                } else if let tree = runtime.tree {
                    IsomerTreeView(root: tree) { id, value in
                        runtime.send(id: id, value: value)
                    }
                    .treeOfGuest()
                    .id(runtime.generation)
                } else {
                    ProgressView()
                }
                #else
                if let tree = runtime.tree {
                    IsomerTreeView(root: tree) { id, value in
                        runtime.send(id: id, value: value)
                    }
                    .treeOfGuest()
                    .id(runtime.generation)
                } else {
                    ProgressView()
                }
                #endif
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The feature starts once its size is known: started at the
            // runtime's default width, a phone drew the wide layout (a
            // split view's sidebar column) for a few frames before the
            // resize rebuilt it at its own size.
            .onChange(of: geo.size) { size in
                runtime.resize(width: size.width, height: size.height)
                if size.width > 0 { startProviderOnce() }
            }
            .onAppear {
                guard geo.size.width > 0 else { return }
                runtime.resize(width: geo.size.width, height: geo.size.height)
                // Known before the feature's first build.
                reportSizeClasses()
                startProviderOnce()
            }
        }
        // The host app's appearance flows into the feature (initially and on
        // every system/app toggle), so the wasm side's adaptive semantic
        // palette matches the native chrome around it.
        .onChange(of: hostColorScheme) { scheme in
            runtime.setColorScheme(dark: scheme == .dark)
        }
        .onAppear { runtime.setColorScheme(dark: hostColorScheme == .dark) }
        // And the app's scene phase: the guest's `.onChange(of: scenePhase)`
        // runs as under SwiftUI (an app letting its connections go in the
        // background, checking them on return).
        .onChange(of: hostScenePhase) { phase in
            runtime.setScenePhase(phase == .background ? 2 : phase == .inactive ? 1 : 0)
        }
        #if os(iOS)
        .onChange(of: hostHorizontalSizeClass) { _ in reportSizeClasses() }
        .onChange(of: hostVerticalSizeClass) { _ in reportSizeClasses() }
        #endif
        // Newer bundles (dev hot-reload shadow, dynamic-delivery update) swap
        // in as they arrive. The subscription lives with the view: `.task`
        // cancels it when the view goes away, so a provider whose stream
        // never finishes cannot keep the model — and its engine instance —
        // alive after the view is released. Re-subscribes on reappear.
        .task {
            let runtime = runtime
            let onStatus = onStatus
            for await bundle in provider.bundleUpdates() {
                if Task.isCancelled { return }
                // Parsed off the main thread first, and a large one launched
                // there too: the launch doesn't hold the app's frames.
                await runtime.prepare(bundle: bundle)
                if Task.isCancelled { return }
                if runtime.parsesAhead(bundle) {
                    await runtime.launch(bundle: bundle)
                } else {
                    runtime.load(bundle: bundle)
                }
                onStatus?(runtime.status)
            }
        }
    }

    /// The system's size classes to the guest (each 0 = none, 1 = compact,
    /// 2 = regular); on the Mac, none: the guest works them out from its
    /// size, as a Mac window's are.
    private func reportSizeClasses() {
        #if os(iOS)
        func code(_ sizeClass: UserInterfaceSizeClass?) -> Int32 {
            switch sizeClass {
            case .compact: 1
            case .regular: 2
            default: 0
            }
        }
        runtime.setSizeClasses(horizontal: code(hostHorizontalSizeClass), vertical: code(hostVerticalSizeClass))
        #endif
    }

    @State private var started = false
    private func startProviderOnce() {
        guard !started else { return }
        started = true
        runtime.ffiModulePrefix = ffiModulePrefix  // injected before the first load
        runtime.dependencies = dependencies
        runtime.drawnNavigation = renderer == .gpu
        runtime.viewMaps = renderer != .gpu && IsomerTreeView.showsMaps
        // The runtime module side-module bundles run over, once (a model a
        // host set one on itself keeps it).
        if let runtimeModule { runtime.runtimeModule = runtimeModule }

        // A small initial bundle loads synchronously, so the first frame
        // renders immediately (no ProgressView flash for a packaged feature).
        // A large one (a runtime module of tens of megabytes) is parsed and
        // launched off the main thread, so opening the page doesn't hold the
        // app's frames for its parse, instantiation or first build.
        if let initial = provider.initialBundle() {
            if runtime.parsesAhead(initial) {
                let runtime = runtime
                let onStatus = onStatus
                Task { @MainActor in
                    await runtime.prepare(bundle: initial)
                    // A newer bundle (an update) that launched meanwhile wins.
                    guard !runtime.hasLoaded else { return }
                    // Launched off the main thread too (instantiation,
                    // `_initialize`, the first build): hundreds of
                    // milliseconds for a large module.
                    await runtime.launch(bundle: initial)
                    onStatus?(runtime.status)
                }
            } else {
                runtime.load(bundle: initial)
                onStatus?(runtime.status)
            }
        }
    }
}

#if ISO_GPU_TREE_VIEW
/// The GPU renderer inside SwiftUI: the model's raw patches feed the
/// `GPUTreeView`, whose events go back through the model.
#if os(macOS)
private typealias GPUTreeRepresentable = NSViewRepresentable
#else
private typealias GPUTreeRepresentable = UIViewRepresentable
#endif

private struct GPUTreeHost: GPUTreeRepresentable {
    let model: WasmViewModel
    @Environment(\.colorScheme) private var colorScheme

    private func makeTree() -> GPUTreeView {
        let view = GPUTreeView(frame: .zero)
        view.onEvent = { [weak model] id, value in model?.send(id: id, value: value) }
        model.onPatch = { [weak view] bytes in view?.apply(patch: bytes) }
        model.onPatchReset = { [weak view] in view?.reset() }
        view.setColorScheme(dark: colorScheme == .dark)
        return view
    }

    #if os(macOS)
    func makeNSView(context: Context) -> GPUTreeView { makeTree() }

    func updateNSView(_ view: GPUTreeView, context: Context) {
        view.setColorScheme(dark: colorScheme == .dark)
    }

    static func dismantleNSView(_ view: GPUTreeView, coordinator: ()) {
        view.onEvent = nil
        view.reset()
    }
    #else
    func makeUIView(context: Context) -> GPUTreeView { makeTree() }

    func updateUIView(_ uiView: GPUTreeView, context: Context) {
        uiView.setColorScheme(dark: colorScheme == .dark)
    }

    static func dismantleUIView(_ uiView: GPUTreeView, coordinator: ()) {
        uiView.onEvent = nil
        uiView.reset()
    }
    #endif
}
#endif
