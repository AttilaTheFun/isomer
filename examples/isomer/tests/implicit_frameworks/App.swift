// The app: its own code names Isomer's SwiftUI (as every Isomer app does),
// and shows the third-party library's view, whose SwiftUI is the toolchain's
// implicit one: one build of SwiftUI, reached both ways.
import Foundation
import SwiftUI
import ThirdPartyGreeting

@main
struct ImplicitFrameworksApp: App {
    var body: some Scene {
        WindowGroup {
            Greeting(name: "Android")
        }
    }
}
