// Wasm pages among native ones (docs/side_modules.md, "Pages over one
// runtime, and reloading one"): one WasmPageHost over the Storybook's
// runtime module, launched once, and every wasm page a side module started
// on it as a feature with a root of its own. A native list pushes the
// Storybook (a wasm page) or a native page, which pushes the corpus (another
// wasm page); the Storybook's page presents the corpus as a sheet over it,
// two features on screen over the one runtime, and pushes a native page
// over itself: back from it, the Storybook is where it was (the story it
// showed, its scroll), as a page pushed over keeps running in the
// background.
//
// `--open storybook` pushes the Storybook's page at launch and `--sheet
// corpus` presents the corpus over it, for a picture without taps.

import ApplePlatformServices
import Foundation
import IsomerWasmView
import SwiftUI

/// A side module's (or the runtime module's) bytes, from the app's bundle.
private func resource(_ name: String) -> [UInt8] {
    guard let url = Bundle.main.url(forResource: name, withExtension: "wasm"),
          let data = try? Data(contentsOf: url)
    else { fatalError("\(name).wasm is not in the app's bundle") }
    return [UInt8](data)
}

@main
struct WasmPagesApp: App {
    @State private var pages = WasmPageHost.apple(
        runtimeModule: resource("storybook_runtime"),
        dependencies: applePlatformDependencies(namespace: "wasm_pages_ios"),
        ffiModulePrefix: platformServicesFFIPrefix)

    var body: some Scene {
        WindowGroup {
            PagesRoot(pages: pages)
        }
    }
}

enum Route: Hashable {
    case storybook
    case native
}

struct PagesRoot: View {
    let pages: WasmPageHost
    private let storybook = resource("storybook_side")
    private let corpus = resource("corpus_side")
    @State private var path: [Route] = ProcessInfo.processInfo.arguments.contains("storybook") ? [.storybook] : []
    @State private var corpusShown = ProcessInfo.processInfo.arguments.contains("corpus")

    var body: some View {
        NavigationStack(path: $path) {
            List {
                NavigationLink("The Storybook (wasm)", value: Route.storybook)
                NavigationLink("A native page", value: Route.native)
            }
            .navigationTitle("Pages")
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .storybook:
                    WasmPageView(host: pages, page: storybook)
                        .navigationTitle("Storybook")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            Button("Corpus") { corpusShown = true }
                            Button("Native") { path.append(.native) }
                        }
                case .native:
                    NativePage(pages: pages, corpus: corpus)
                }
            }
        }
        .sheet(isPresented: $corpusShown) {
            WasmPageView(host: pages, page: corpus)
        }
    }
}

/// A native page between wasm ones: it pushes the corpus's page.
struct NativePage: View {
    let pages: WasmPageHost
    let corpus: [UInt8]

    var body: some View {
        List {
            Text("A native SwiftUI page, between wasm pages that share one runtime.")
            NavigationLink("The corpus (wasm)") {
                WasmPageView(host: pages, page: corpus)
                    .navigationTitle("Corpus")
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .navigationTitle("Native")
    }
}
