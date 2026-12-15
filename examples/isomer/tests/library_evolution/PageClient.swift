// A wasm page's own library built for distribution (BUILD.bazel's
// resilient_page): the same settings as Client.swift's, against the SwiftUI
// a wasm page is built with (wasm/libraries/hot_swift_ui), which
// `--@isomer//:library_evolution` builds resilient too.

public import SwiftUI

public struct ResilientPage: View {
    public let count: Int

    public init(count: Int) {
        self.count = count
    }

    public var body: some View {
        Text("Tapped \(count) times")
    }
}
