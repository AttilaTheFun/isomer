// Foundation and SwiftUI from an explicit dependency and from the
// toolchain's implicit ones at once: one module each, no "defined in both".
import Foundation
import SwiftUI
import ThirdPartyGreeting

public struct Both: View {
    public init() {}

    public var body: some View {
        Greeting(name: UUID(uuidString: "00000000-0000-0000-0000-000000000000")?.uuidString ?? "?")
    }
}
