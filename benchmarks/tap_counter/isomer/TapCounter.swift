// The tap counter, Isomer's: a "Tap me" button and a label counting taps,
// the same in every framework's app (benchmarks/README.md). It tells the
// bench host when its first content is up and when each new count is.

import SwiftUI

@main
struct TapCounterApp: App {
    init() { installPlatformBenchSignals() }

    var body: some Scene {
        WindowGroup { CounterView() }
    }
}

struct CounterView: View {
    @State private var count = 0

    var body: some View {
        VStack(spacing: 24) {
            Text("Tapped \(count) time\(count == 1 ? "" : "s")")
                .font(.system(size: 20))
                .foregroundColor(.gray)
                .accessibilityIdentifier("count")
            Button {
                count += 1
            } label: {
                Text("Tap me")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 12)
                    .background(Color(red: 0.35, green: 0.34, blue: 0.84))
                    .cornerRadius(10)
            }
            .accessibilityIdentifier("tap")
        }
        .padding(40)
        .onAppear { Bench.contentReady() }
        .onChange(of: count) { _, _ in Bench.changed("tap") }
    }
}
