// A count that a view's `.task` moves on after a sleep, over and over: what a
// guest's tasks need of a host that grants it no services
// (//isomer/tests/wasm_engines:wasmkit_networking_test).

import SwiftUI

@main
struct TickerApp: App {
    var body: some Scene {
        WindowGroup { Ticker() }
    }
}

struct Ticker: View {
    @State private var count = 0

    var body: some View {
        Text("Count \(count)")
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(20))
                    count += 1
                }
            }
    }
}
