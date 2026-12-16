// An app at the Isomer module's declared minimum (Package.swift: iOS 16,
// macOS 13), built by CI so that API newer than that, used in the module
// without an availability, fails here rather than in an app below the
// newest systems.

import Isomer
import SwiftUI

@main
struct MinimumOSApp: App {
    var body: some Scene {
        WindowGroup {
            VStack {
                Text(Platform.current.name)
                WebView(url: URL(string: "about:blank"))
            }
        }
    }
}
