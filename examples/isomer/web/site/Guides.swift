import Foundation
import Isomer
import SwiftUI

/// The guides under Documentation, by their ids in the catalog (BUILD.bazel).
struct GuidePage: View {
    let id: String
    let site: SiteAddress

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch id {
            case "how-it-works": howItWorks
            case "web": web
            case "drawing-with-metal": metal
            case "existing-app": existingApp
            default: Text("There is no guide by that name.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var howItWorks: some View {
        Heading("How Isomer works", .page)
        Paragraph("Your source says import SwiftUI. On iPhone, iPad and Mac that is Apple’s framework. Everywhere else "
            + "it is Isomer’s, a module of the same name with the same API, so the views don’t change.")
        Heading("What draws it")
        Paragraph("Isomer runs your views’ bodies in compiled Swift, keeps their state and works out what changed. A "
            + "renderer then shows the result:")
        Paragraph("• On Android, Jetpack Compose, with Material’s controls.\n"
            + "• On the web, the page’s own elements, or WebGPU for a whole app drawn by itself.\n"
            + "• On Linux, OpenGL. On Windows, Direct3D.")
        Heading("What isn’t there")
        Paragraph("Isomer has a part of SwiftUI, and less of the frameworks around it. The reference beside this page "
            + "is what this version has. A name that isn’t there doesn’t compile, rather than doing nothing.")
        Paragraph("Isomer never adds to a module with an Apple name. What it has beyond Apple’s API is in its own "
            + "module: import Isomer.")
        Onward("What each platform supports", Site.repository + "#platforms")
    }

    @ViewBuilder private var web: some View {
        Heading("Web pages", .page)
        Paragraph("A web app is WebAssembly and a page. This site is one: each of its pages is a SwiftUI view.")
        Code("""
            isomer_web_app(
                name = "site",
                index = "index.html",
                prerender = True,
                swift_library = ":site_lib",
            )
            """)
        Heading("Something to read at once")
        Paragraph("With prerender = True the build runs the app and writes its first screen into the page as HTML, for "
            + "a phone, a tablet and a desktop, light and dark. Visitors and search engines read it before the app has loaded. "
            + "The app’s own first frame then takes its place. A MetalView is blank until then.")
        Heading("A page for each address")
        Paragraph("Give isomer_web_app the site’s pages and each gets an address, a title and a description. The app is "
            + "told the address by onOpenURL and shows what belongs there.")
        Code("""
            WindowGroup {
                Website().onOpenURL { address = SiteAddress($0) }
            }
            """)
        Heading("Links and headings")
        Paragraph("A Link is a link in the page: it opens in a new tab, can be copied, and is followed by a search "
            + "engine. A text with the header trait is a heading.")
        Code("""
            Link("Quick Start", destination: site.url("quick-start/"))
            Text("Documentation").accessibilityAddTraits(.isHeader)
            """)
        Onward("The page of an app, in full", Site.source("docs/adoption_levels.md"))
    }

    @ViewBuilder private var metal: some View {
        Heading("Drawing with Metal", .page)
        Paragraph("A MetalView is a SwiftUI view that calls you for every frame with a Metal device, a command queue "
            + "and a drawable. It lives among other views, and scrolls and clips with them.")
        Code("""
            import Isomer
            import Metal
            import SwiftUI

            struct Clear: View {
                var body: some View {
                    MetalView(clearColor: MTLClearColor(red: 0.2, green: 0.1, blue: 0.5, alpha: 1)) { frame in
                        let buffer = frame.commandQueue.makeCommandBuffer()!
                        let pass = frame.currentRenderPassDescriptor
                        buffer.makeRenderCommandEncoder(descriptor: pass)!.endEncoding()
                        buffer.present(frame.currentDrawable)
                        buffer.commit()
                    }
                    .frame(height: 240)
                }
            }
            """)
        Paragraph("On Apple’s platforms the Metal is Apple’s. In a browser Isomer’s Metal runs on WebGPU, and on "
            + "Android on OpenGL ES 3.1. Shaders are Metal Shading Language: Isomer translates them when "
            + "makeLibrary(source:) is called.")
        Heading("In a page")
        Paragraph("A browser without WebGPU leaves the view empty, so put something behind it. "
            + "maximumDisplayScale keeps a phone from drawing nine pixels a point.")
        Onward("See two of them running", "examples/", on: site)
        Onward("Scenes, models and lights: Three", Site.three)
    }

    @ViewBuilder private var existingApp: some View {
        Heading("In an app you have", .page)
        Paragraph("One SwiftUI view can go into an app or a page that is something else around it.")
        Heading("A web page")
        Paragraph("mountIsomer draws the app into an element. The page keeps everything around it.")
        Code("""
            import { mountIsomer } from "./runtime/boot.js";

            mountIsomer(document.getElementById("order"), {
              wasmURL: "./app.wasm",
              renderer: "dom",
            });
            """)
        Heading("An Android app")
        Paragraph("In Compose, the view is a composable. IsomerFragment and IsomerView do the same for an app of Views.")
        Code("""
            Card { Isomer(Modifier.height(340.dp)) }
            """)
        Heading("An iPhone or Mac app")
        Paragraph("It is SwiftUI already: use UIHostingController or NSHostingController.")
        Onward("The four levels of adoption", Site.source("docs/adoption_levels.md"))
    }
}
