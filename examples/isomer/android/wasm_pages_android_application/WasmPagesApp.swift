// Wasm pages among native ones over one shared runtime (docs/side_modules.md,
// "Pages over one runtime"): a compiled Isomer app whose NavigationStack
// pushes the Storybook (a wasm page) or a native page, which pushes the
// corpus (another wasm page); the Storybook's page presents the corpus as a
// sheet over it. Each wasm page is a "wasm:page" representable, drawn by
// WasmPages.registerShared's factory as a WasmPage on one WasmPageHost
// (AppServices.kt): one runtime module launched once, every page a side
// module started on it. Back from a page pushed over the Storybook, the
// Storybook is where it was, as a page pushed over keeps running in the
// background.
import Isomer
import SwiftUI

@main
struct WasmPagesApp: App {
    var body: some Scene {
        WindowGroup {
            PagesRoot()
        }
    }
}

enum Route: Hashable {
    case storybook
    case native
}

struct PagesRoot: View {
    @State private var path: [Route] = []
    @State private var corpusShown = false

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
                    WasmPage(module: "storybook_side.wasm")
                        .navigationTitle("Storybook")
                        .toolbar {
                            Button("Corpus") { corpusShown = true }
                            Button("Native") { path.append(.native) }
                        }
                case .native:
                    NativePage()
                }
            }
        }
        .sheet(isPresented: $corpusShown) {
            WasmPage(module: "corpus_side.wasm")
        }
    }
}

/// A native page between wasm ones: it pushes the corpus's page.
struct NativePage: View {
    var body: some View {
        List {
            Text("A native SwiftUI page, between wasm pages that share one runtime.")
            NavigationLink("The corpus (wasm)") {
                WasmPage(module: "corpus_side.wasm")
                    .navigationTitle("Corpus")
            }
        }
        .navigationTitle("Native")
    }
}

/// A wasm page: the side module packaged as the APK's asset `module`, drawn
/// by the Kotlin factory WasmPages.registerShared registers for "wasm:page".
struct WasmPage: PlatformViewRepresentable {
    let module: String
    var kind: String { "wasm:page" }
    var value: String { module }
    func onValueChanged(_ value: String) {}
}
