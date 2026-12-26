// A wasm page among an app's screens (docs/roadmap.md, "a root per
// feature"): a view a NavigationStack pushes or a sheet presents, beside
// native SwiftUI pages, that shows one side module started as a feature on
// a `WasmPageHost` the app shares between its wasm pages (one runtime module
// launched once). It opens its page when it appears, draws the frames that
// come under its handle (IsomerTreeView, as WasmView does), sends its events,
// size and appearance under it, and closes it when it goes, its module kept
// for the page shown again.
//
//   let pages = WasmPageHost.apple(runtimeModule: runtimeBytes)
//   NavigationStack {
//       List {
//           NavigationLink("Settings") { SettingsView() }                  // native
//           NavigationLink("Orders") { WasmPageView(host: pages, page: orders) } // wasm
//       }
//   }

import IsomerTree
import IsomerURLSessionNetwork
import IsomerWasmKitRuntime
import SwiftFFIWasmHost
import SwiftUI

extension WasmPageHost {
    /// A host for an Apple app's wasm pages: WasmKit, the app's dependencies
    /// over Foundation's networking (URLSession, as WasmView's).
    @MainActor
    public static func apple(
        runtimeModule: [UInt8], dependencies: [String: SwiftFFIDependency] = [:], ffiModulePrefix: String? = nil
    ) -> WasmPageHost {
        let host = WasmPageHost(
            runtimeModule: runtimeModule, engine: { WasmKitRuntime() },
            dependencies: isomerNetworkDependencies().merging(dependencies) { _, app in app },
            ffiModulePrefix: ffiModulePrefix, log: { NSLog("[wasm-pages] %@", $0) })
        host.hostValue = { $0 == "reduceMotion" ? systemReduceMotion() : nil }
        return host
    }
}

public struct WasmPageView: View {
    private let host: WasmPageHost
    private let page: [UInt8]
    @StateObject private var model = WasmPageModel()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// The page `page` (a side module's bytes) on `host`.
    public init(host: WasmPageHost, page: [UInt8]) {
        self.host = host
        self.page = page
    }

    public var body: some View {
        GeometryReader { geo in
            Group {
                if let tree = model.tree {
                    IsomerTreeView(root: tree) { id, value in model.page?.send(id: id, value: value) }
                        .treeOfGuest()
                } else if let failure = model.failure {
                    Text(failure).foregroundStyle(.secondary).padding()
                } else {
                    ProgressView()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            // The page lives as long as this view's model: shown or not (a
            // page pushed over, a tab switched away, a cover), it keeps its
            // state, in the background while it isn't shown.
            .onAppear {
                model.isShown = true
                model.size = geo.size
                model.traits = traits
                model.open(host: host, page: page)
            }
            .onDisappear { model.isShown = false }
            // The model keeps the latest: a change while the page opens
            // reaches it once it has.
            .onChange(of: geo.size) { _, size in model.size = size }
            .onChange(of: colorScheme) { _, _ in model.traits = traits }
            .onChange(of: scenePhase, initial: true) { _, phase in model.appScenePhase = Self.code(phase) }
            .onChange(of: horizontalSizeClass) { _, _ in model.traits = traits }
            .onChange(of: verticalSizeClass) { _, _ in model.traits = traits }
        }
    }

    private var traits: WasmPageHost.Traits {
        WasmPageHost.Traits(
            dark: colorScheme == .dark, horizontalSizeClass: Self.code(horizontalSizeClass),
            verticalSizeClass: Self.code(verticalSizeClass))
    }

    private static func code(_ sizeClass: UserInterfaceSizeClass?) -> Int32 {
        switch sizeClass {
        case .compact: return 1
        case .regular: return 2
        default: return 0
        }
    }

    private static func code(_ phase: ScenePhase) -> Int32 {
        switch phase {
        case .active: return 0
        case .inactive: return 1
        default: return 2
        }
    }
}

/// One page on its host, held as long as the view's state lives (the page
/// goes when this does), and the tree its frames make.
@MainActor
final class WasmPageModel: ObservableObject {
    @Published private(set) var tree: PatchedNode?
    @Published private(set) var failure: String?
    private(set) var page: WasmPage?
    private var opening = false
    /// The app's scene phase, and whether the view is on screen: the
    /// page's, once it is open.
    var appScenePhase: Int32 = 0 {
        didSet { page?.appScenePhase = appScenePhase }
    }
    var isShown = false {
        didSet { page?.isShown = isShown }
    }
    /// The view's size and traits, latest first: the page's, once it is open.
    var size: CGSize = .zero {
        didSet { if size != oldValue { page?.resize(width: size.width, height: size.height) } }
    }
    var traits = WasmPageHost.Traits() {
        didSet {
            guard traits != oldValue, let page else { return }
            if traits.dark != oldValue.dark { page.setColorScheme(dark: traits.dark) }
            if traits.horizontalSizeClass != oldValue.horizontalSizeClass
                || traits.verticalSizeClass != oldValue.verticalSizeClass {
                page.setSizeClasses(horizontal: traits.horizontalSizeClass, vertical: traits.verticalSizeClass)
            }
        }
    }

    func open(host: WasmPageHost, page bytes: [UInt8]) {
        guard page == nil, !opening else { return }
        opening = true
        let openedSize = size, openedTraits = traits
        Task { @MainActor in
            defer { opening = false }
            do {
                // Its module loaded off the main thread; started, and its
                // first frames applied, here.
                let opened = try await host.open(
                    page: bytes, width: openedSize.width, height: openedSize.height, traits: openedTraits
                ) { [weak self] frame in
                    guard let self else { return }
                    // Changed in place: published again only for a new root.
                    let root = FlatPatchTree.apply(patch: frame, to: self.tree)
                    if root !== self.tree { self.tree = root }
                }
                opened.appScenePhase = appScenePhase
                opened.isShown = isShown
                // What changed while it opened.
                if size != openedSize { opened.resize(width: size.width, height: size.height) }
                if traits.dark != openedTraits.dark { opened.setColorScheme(dark: traits.dark) }
                if traits.horizontalSizeClass != openedTraits.horizontalSizeClass
                    || traits.verticalSizeClass != openedTraits.verticalSizeClass {
                    opened.setSizeClasses(horizontal: traits.horizontalSizeClass, vertical: traits.verticalSizeClass)
                }
                page = opened
            } catch {
                failure = "The page didn't open: \(error)"
            }
        }
    }
}
