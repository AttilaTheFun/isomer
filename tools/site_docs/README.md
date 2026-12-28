# A SwiftUI site with a Swift reference

The web app compiles `//shared/site_ui:srcs` alongside its own SwiftUI views.
That file group brings the Storybook highlighter. The reference data and the
page catalog are build products. Neither the site nor the extractor is a
dependency of a framework.

## Build the catalog

Load `site_docs` and `site_pages` from `@isomer//tools/site_docs:defs.bzl`.

```starlark
site_pages(
    name = "catalog",
    pages = {
        "": ("Home", "Meet the library."),
        "quick-start": ("Quick Start", "Build a small app."),
        "documentation": ("Documentation", "Read the guides and API reference."),
        "examples": ("Examples", "Run a sample."),
    },
    modules = {"SwiftUI": ("SwiftUI", "Build a user interface.")},
    guides = {"views": ("Views", "Compose views.")},
    examples = {"counter": ("Counter", "A button that counts taps.")},
)

site_docs(
    name = "reference",
    deps = ["@isomer//:swift_ui"],
    modules = {"SwiftUI": ["IsomerSwiftUICore"]},
)
```

Pass `:catalog_swift` and `@isomer//shared/site_ui:srcs` in the site's Swift
library sources. The prerender step takes `:catalog`, a JSON array with
`id`, `title`, `description` and `path` for each page. Paths are relative to
the site's root and include a trailing slash, except for the root itself
(`""`). Guides and modules share the documentation directory. Module and
example URLs look like `documentation/SwiftUI/#Text` and `examples/counter/`.
The catalog adds `documentation/browse/` and `examples/browse/`, the menus' own
pages, which a phone opens before the app runs.
Each page needs its own title, description and base URL pointing back to
the site root for the runtime and WebAssembly files.

Pass `:reference` as an asset of the web app. The browser fetches only the
opened module's JSON, with the app version in the query string. The keys
of `modules` are the public import names, and the values list modules whose
contents they re-export. Use `sdk_modules` for modules supplied by the WASI
SDK. Use `support_modules` to resolve public aliases without exposing the
whole underlying module. Use `extensions` to include methods from adapters
that require another import.

The rule builds the same modules for WASI as the site. It invokes
`swift-symbolgraph-extract` from that toolchain, including for SDK modules
without a library target. The Swift indexer consumes the compiler's symbol
graphs directly. No DocC HTML, JavaScript, or source paths ship in the
reference. Changes to the public API regenerate the data.

## Supply the content

```swift
import Isomer
import SwiftUI

struct Website: View {
    @State private var address: SiteAddress?

    var body: some View {
        Group {
            if let address {
                SiteLayout(
                    name: "Library", icon: "icon.png",
                    repository: "https://github.com/owner/library",
                    address: address, lightAccent: .blue, darkAccent: .cyan,
                    modules: SiteCatalog.modules, guides: SiteCatalog.guides,
                    examples: SiteCatalog.examples,
                    introduction: { width, compact in Text("Library") },
                    media: { side, visible in Text("Live preview") },
                    quickStart: { width in Text("Quick Start") },
                    guide: { id, width in Text(id) },
                    example: { id, width in Text(id) },
                    footer: { compact in Text("Footer") })
            }
        }.onOpenURL { address = SiteAddress($0) }
    }
}
```

The media closure gets the available square's side length and a visibility
flag to suspend animation when scrolled out of view. A DOM-rendered app
can pass a MetalView here. The site's own example closure chooses a view by
its catalog ID. Keep the same order in the catalog and in the sidebar.
