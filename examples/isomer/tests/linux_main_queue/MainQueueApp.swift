// Hops off the main actor and back, in a window with nothing to draw and in
// one that draws every frame. The loop once slept up to 32 ms with such work
// waiting, and took one hop a turn: 60 hops were 1.9 s and 2.5 s.

import Foundation
import SwiftUI

@main
struct MainQueueApp: App {
    var body: some Scene {
        WindowGroup { HopsView() }
    }
}

private struct HopsView: View {
    @State private var count = 0

    var body: some View {
        Text("\(count)")
            .task {
                // The window's first frames are over.
                try? await Task.sleep(for: .milliseconds(500))
                let idle = await milliseconds { await hop(60) }
                let drawing = await milliseconds {
                    for _ in 0..<60 {
                        count += 1
                        await hop(1)
                    }
                }
                print("60 hops: \(idle) ms in an idle window, \(drawing) ms in one that draws")
                // Room for a slow machine, and well under what they took.
                let passed = idle < 500 && drawing < 500
                if !passed { print("FAILED: main queue work waits for the window's loop") }
                exit(passed ? 0 : 1)
            }
    }

    private func hop(_ times: Int) async {
        for _ in 0..<times { await Task.detached {}.value }
    }

    private func milliseconds(_ work: () async -> Void) async -> Int {
        let start = DispatchTime.now().uptimeNanoseconds
        await work()
        return Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    }
}
