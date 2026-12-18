// A third-party library as it is written for Apple's platforms: it imports
// Foundation and SwiftUI, and its BUILD file names neither (nor Isomer).
import Foundation
import SwiftUI

/// What the library computes with Foundation alone.
public enum GreetingText {
    public static func greeting(for name: String) -> String {
        let host = URL(string: "https://isomer.invalid/greeting")?.host ?? "?"
        return String(format: "Hello, %@! (%.2f, %@)", name, Double.pi, host)
    }
}

/// A view built from SwiftUI's.
public struct Greeting: View {
    let name: String

    public init(name: String) {
        self.name = name
    }

    public var body: some View {
        VStack(spacing: 8) {
            Text(GreetingText.greeting(for: name))
                .font(.title)
            Text("Built with no dependency on SwiftUI or Foundation named")
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}
