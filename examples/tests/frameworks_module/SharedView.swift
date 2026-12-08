// A view in a library shared with Apple-only module graphs: it names SwiftUI
// through @isomer_frameworks alone (docs/platform_modules.md), which is
// nothing on Apple's platforms and Isomer's SwiftUI elsewhere.
import SwiftUI

public struct SharedGreeting: View {
    @State private var taps = 0

    public init() {}

    public var body: some View {
        Button("Tapped \(taps) times") { taps += 1 }
    }
}
