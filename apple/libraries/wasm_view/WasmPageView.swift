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
        WasmPageHost(
            runtimeModule: runtimeModule, engine: { WasmKitRuntime() },
            dependencies: isomerNetworkDependencies().merging(dependencies) { _, app in app },
            ffiModulePrefix: ffiModulePrefix, log: { NSLog("[wasm-pages] %@", $0) })
    }
}

public struct WasmPageView: View {
    private let host: WasmPageHost
    private let page: [UInt8]
    @StateObject private var model = WasmPageModel()
    @Environment(\.colorScheme) private var colorScheme

    /// The page `page` (a side module's bytes) on `host`.
    public init(host: WasmPageHost, page: [UInt8]) {
        self.host = host
        self.page = page
    }

    public var body: some View {
        GeometryReader { geo in
            Group {
                if let tree = model.tree {
                    IsomerTreeView(root: tree) { id, value in model.send(id: id, value: value) }
                } else if let failure = model.failure {
                    Text(failure).foregroundStyle(.secondary).padding()
                } else {
                    ProgressView()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                model.open(host: host, page: page, size: geo.size, dark: colorScheme == .dark)
            }
            .onDisappear { model.close() }
            .onChange(of: geo.size) { _, size in model.resize(size) }
            .onChange(of: colorScheme) { _, scheme in model.setColorScheme(dark: scheme == .dark) }
        }
    }
}

/// One page's handle on its host, and the tree its frames make.
@MainActor
final class WasmPageModel: ObservableObject {
    @Published private(set) var tree: PatchedNode?
    @Published private(set) var failure: String?
    private var host: WasmPageHost?
    private var handle: Int32?

    func open(host: WasmPageHost, page: [UInt8], size: CGSize, dark: Bool) {
        guard handle == nil else { return }
        self.host = host
        do {
            let opened = try host.open(page: page, width: size.width, height: size.height) { [weak self] bytes in
                guard let self else { return }
                self.tree = FlatPatchTree.apply(patch: bytes, to: self.tree)
            }
            handle = opened
            host.setColorScheme(opened, dark: dark)
        } catch {
            failure = "The page didn't open: \(error)"
        }
    }

    func close() {
        guard let host, let handle else { return }
        host.close(handle)
        self.handle = nil
        tree = nil
    }

    func send(id: String, value: String) {
        guard let host, let handle else { return }
        host.send(handle, id: id, value: value)
    }

    func resize(_ size: CGSize) {
        guard let host, let handle else { return }
        host.resize(handle, width: size.width, height: size.height)
    }

    func setColorScheme(dark: Bool) {
        guard let host, let handle else { return }
        host.setColorScheme(handle, dark: dark)
    }
}
