import Foundation
import Isomer
import SwiftUI

/// The examples, by their ids in the catalog (BUILD.bazel): each runs in the
/// page, above its own source.
struct ExamplePage: View {
    let id: String
    let site: SiteAddress
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch id {
            case "sunset":
                running("Sunset", "A landscape from one fragment shader. The sun, its glow and six rows of hills are "
                    + "worked out for every pixel of every frame.", ExampleSource.sunset) {
                    SunsetExample().background(Dusk())
                }
            case "triangle":
                running("Triangle", "Three corners with a color each. The vertex shader turns them, and Metal blends the "
                    + "colors between.", ExampleSource.triangle) {
                    TriangleExample().background(Color.black)
                }
            case "three": three
            default: Text("There is no example by that name.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func running<Running: View>(
        _ title: String, _ about: String, _ source: String, @ViewBuilder view: () -> Running
    ) -> some View {
        Heading(title, .page)
        Paragraph(about)
        view().frame(width: width, height: min(420, width * 0.75)).cornerRadius(20)
        Heading("Source").padding(.top, 10)
        Code(source)
    }

    @ViewBuilder private var three: some View {
        Heading("Three", .page)
        Paragraph("Three.js’s scenes, cameras, lights and models, in Swift, on the Metal these examples use. It runs in the "
            + "browser on Isomer, and on iPhone, iPad and Mac on Apple’s Metal.")
        Link(destination: URL(string: Site.three)!) {
            AsyncImage(url: site.url("assets/three-tokyo.webp")) { $0.resizable() } placeholder: { Color.gray.opacity(0.13) }
                .frame(width: min(520, width), height: min(520, width)).cornerRadius(20)
                .accessibilityLabel("Littlest Tokyo, a model of a tiny city block, drawn by Three")
        }
        .buttonStyle(.plain)
        Onward("Open Three", Site.three)
        HStack(spacing: 6) {
            Onward("Littlest Tokyo", "https://sketchfab.com/models/94b24a60dc1b48248de50bf087c0f042")
            Text("by Glen Fox,").font(.system(size: 16))
            Onward("CC BY 4.0", "https://creativecommons.org/licenses/by/4.0/")
        }
    }
}
