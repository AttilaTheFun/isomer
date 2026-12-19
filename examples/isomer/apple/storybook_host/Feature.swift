// The host starts this linked feature only for the Metal path.
import Storybook
import SwiftUI

@main
struct StorybookMetalFeature: App {
    var body: some Scene {
        WindowGroup("Storybook") {
            #if os(iOS)
            StorybookView(componentRenderer: "SwiftUI", activeRenderer: "MetalRenderer", next: StorybookPreference.next,
                          save: StorybookPreference.save)
            #else
            StorybookView()
            #endif
        }
    }
}
