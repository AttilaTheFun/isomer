import Foundation
import Metal
import ShireworksKit
import Storybook
import SwiftUI

@main
struct AppleStorybook: App {
    private static let available = MTLCreateSystemDefaultDevice() != nil
    private static let metal = available && (ProcessInfo.processInfo.environment["ISO_STORYBOOK_RENDERER"]
        ?? StorybookPreference.next) == "metal"

    init() {
        installPlatformDependenciesIfNeeded()
        print("[Storybook] renderer \(Self.metal ? "MetalRenderer" : "SwiftUI")")
    }

    @ViewBuilder private var catalog: some View {
        if Self.metal {
            MetalCatalog()
        } else {
            #if os(iOS)
            StorybookView(componentRenderer: Self.available ? "SwiftUI" : nil, activeRenderer: "SwiftUI", next: StorybookPreference.next,
                          save: StorybookPreference.save)
            #else
            StorybookView()
            #endif
        }
    }

    var body: some Scene {
        #if os(macOS)
        WindowGroup("Storybook") {
            // A storybook:// link goes to the window that is open, not to a new one.
            catalog.shireworks().handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
            .defaultSize(width: 1280, height: 820)
            .commands {
                ShakeKitCommands()
                if Self.metal {
                    // The linked feature owns a single runtime.
                    CommandGroup(replacing: .newItem) {}
                }
            }
        Settings {
            if Self.available {
                RendererSettings(metal: Self.metal)
            } else {
                Text("Running with SwiftUI. Metal is unavailable.").padding()
            }
        }
        #else
        WindowGroup("Storybook") { catalog.shireworks() }
            .commands { ShakeKitCommands() }
        #endif
    }
}

#if os(macOS)
private struct RendererSettings: View {
    let metal: Bool
    @AppStorage(StorybookPreference.key) private var next = "component"

    var body: some View {
        VStack(spacing: 16) {
            Form {
                LabeledContent("Running with", value: metal ? "MetalRenderer" : "SwiftUI")
                Picker("Next launch", selection: $next) {
                    Text("SwiftUI").tag("component")
                    Text("MetalRenderer").tag("metal")
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("storybook-renderer")
            }
            Text("Quit and reopen Storybook to apply your choice.")
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 420)
    }
}
#endif
