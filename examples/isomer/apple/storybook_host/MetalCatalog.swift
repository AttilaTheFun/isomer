// Drive the linked Storybook through the native feature ABI. The host owns
// the Metal surface and never loads an interpreter or a downloadable bundle.
import enum Isomer.Clipboard
import class IsomerGPUTreeView.GPUTreeView
import IsomerNativeRuntime
import IsomerWasmHost
import SwiftUI

struct MetalCatalog: View {
    var body: some View {
        GeometryReader { geometry in
            CatalogSurface(size: geometry.size)
                #if os(iOS)
                // The guest still sees its usable size. The host paints
                // behind the status bar and home indicator as well.
                .ignoresSafeArea(.container)
                #endif
        }
    }
}

@MainActor
private struct CatalogSurface {
    let size: CGSize

    @MainActor
    final class Coordinator {
        // The native ABI retains an unowned context and emits incremental
        // patches. Keep that context and its decoder together for the process,
        // including while the Mac window is closed and later reopened.
        static let shared = Coordinator()
        private lazy var tree = makeTree()
        let feature = WasmFeatureRuntime(runtime: { _ in NativeFeatureRuntime() })
        var started = false
        var dark: Bool?

        func makeView() -> GPUTreeView { tree }

        private func makeTree() -> GPUTreeView {
            let view = GPUTreeView(frame: .zero)
            feature.drawnNavigation = true
            // Clipboard calls from the linked feature go through its runtime.
            feature.onPlatformCommand = { key, value in
                if key == "copy" { Clipboard.string = value }
            }
            feature.hostValue = { key in
                key == "pasteboard" ? Clipboard.string : nil
            }
            feature.onTree = { [weak view] patch in view?.apply(patch: patch) }
            view.onEvent = { [weak self] id, value in self?.feature.send(id: id, value: value) }
            return view
        }
    }

    func makeCoordinator() -> Coordinator { .shared }

    func update(_ view: GPUTreeView, _ context: Context) {
        guard size.width > 0, size.height > 0 else { return }
        let driver = context.coordinator
        let dark = context.environment.colorScheme == .dark
        if driver.dark != dark {
            driver.dark = dark
            driver.feature.setColorScheme(dark: dark)
            view.setColorScheme(dark: dark)
        }
        #if os(iOS)
        func code(_ value: UserInterfaceSizeClass?) -> Int32 {
            switch value {
            case .compact: 1
            case .regular: 2
            default: 0
            }
        }
        let horizontal = code(context.environment.horizontalSizeClass)
        let vertical = code(context.environment.verticalSizeClass)
        driver.feature.setSizeClasses(horizontal: horizontal, vertical: vertical)
        #endif
        let phase = context.environment.scenePhase
        driver.feature.setScenePhase(phase == .background ? 2 : phase == .inactive ? 1 : 0)
        driver.feature.resize(width: size.width, height: size.height)
        if !driver.started, let bundle = CompiledFeatureProvider().initialBundle() {
            driver.started = true
            driver.feature.load(bundle: bundle)
        }
    }
}

#if os(macOS)
extension CatalogSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> GPUTreeView { context.coordinator.makeView() }
    func updateNSView(_ view: GPUTreeView, context: Context) { update(view, context) }
}
#else
extension CatalogSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> GPUTreeView { context.coordinator.makeView() }
    func updateUIView(_ view: GPUTreeView, context: Context) { update(view, context) }
}
#endif
