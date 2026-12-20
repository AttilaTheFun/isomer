// The "full x wasm" cell of the Apple matrix: the WHOLE shared example app,
// delivered as a wasm bundle and rendered with SwiftUI or MetalRenderer. Where
// example_partial_wasm embeds one small FEATURE bundle inside host chrome, this
// hosts the entire multi-tab `@main App` (//isomer/wasm/example_full_feature)
// with no native chrome at all — the wasm bundle owns the whole window. It is
// the runtime-updatable twin of example_full_compiled (which ships the same app
// as compiled Swift). See docs/wasm_view_architecture.md.
//
// Host-side dependency injection (the app's own surface — docs/wasm_di.md):
// this host gives the app its platform services (`applePlatformDependencies`);
// the app's URLSession goes through the URLSession WasmView injects beneath
// them, exactly as the web page's goes through fetch() and Android's through
// HttpURLConnection.

import ApplePlatformServices
import Foundation
import SwiftUI
import IsomerWasmView
import Metal


@main
struct FullWasmHostApp: App {
    @StateObject private var model: WasmViewModel
    private static let preference = "dev.isomer.storybook.graphics.nextRenderer"
    @AppStorage(FullWasmHostApp.preference) private var nextRenderer = "component"
    private let hasMetal = MTLCreateSystemDefaultDevice() != nil
    private let useMetal: Bool

    init() {
        let selected = ProcessInfo.processInfo.environment["ISO_STORYBOOK_RENDERER"]
            ?? UserDefaults.standard.string(forKey: Self.preference)
        useMetal = hasMetal && selected == "metal"
        registerBridgedViews()
        let model = WasmViewModel()
        _model = StateObject(wrappedValue: model)
    }

    var body: some Scene {
        Window("Isomer — Full (wasm)", id: "storybook") {
            // Full-screen: the wasm app is the entire UI, no host banner.
            WasmView(
                model: model,
                provider: AppBundleProvider(resource: "example_full"),
                ffiModulePrefix: platformServicesFFIPrefix,
                dependencies: applePlatformDependencies(namespace: "example_full_wasm_macos"),
                renderer: useMetal ? .gpu : .swiftUI)
                .ignoresSafeArea(edges: useMetal ? .bottom : .all)
        }
        .defaultSize(width: 960, height: 760)

        Settings {
            Form {
                LabeledContent("Running with", value: useMetal ? "MetalRenderer" : "SwiftUI")
                if hasMetal {
                    Picker("Next launch", selection: $nextRenderer) {
                        Text("SwiftUI").tag("component")
                        Text("MetalRenderer").tag("metal")
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("storybook-renderer")
                    Text("Quit and reopen Storybook to apply your choice.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
            .frame(width: 400)
        }
    }
}

/// Native SwiftUI views the wasm app may bridge in by id (registered up front,
/// ship with the host). Mirrors the partial host so both wasm cells expose the
/// same native surface.
@MainActor func registerBridgedViews() {
    BridgedViewRegistry.shared.register("native_badge") { params, _, _ in
        AnyView(
            Label(params["title"] ?? "Native", systemImage: params["icon"] ?? "star.fill")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.blue.opacity(0.14))
                .foregroundStyle(Color.blue)
                .clipShape(Capsule())
        )
    }
}
