import ProbeFeature
import ProbeSwiftUICore
import Testing
#if canImport(Darwin)
import SwiftUI
#endif

#if ISOMER_SWIFTUI
#error("Feature settings escaped into the native host")
#endif

@Test func featureUsesHostModule() {
    let fromFeature: ProbeSwiftUICore.ProbeToken = featureToken()
    #expect(fromFeature === ProbeSwiftUICore.ProbeToken.shared)
}

#if canImport(Darwin)
@MainActor @Test func hostStillImportsAppleSwiftUI() {
    _ = SwiftUI.Text(verbatim: "Native")
}
#endif
