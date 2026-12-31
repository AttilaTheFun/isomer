import Foundation
import SwiftUI

struct SiteEntry {
    let id, title, description: String
}

enum SiteSection: String {
    case home = "", quickStart = "quick-start", documentation, examples
}

struct SiteAddress {
    let page: SiteSection
    let root: URL
    let section, selection: String
    /// The page of the menu alone (documentation/browse/), for a window too
    /// narrow to have it beside the article.
    let menu: Bool
    let version = ProcessInfo.processInfo.environment["ISOMER_BUNDLE_SHORT_VERSION"] ?? ""

    init(_ location: URL) {
        selection = location.fragment ?? ""
        let directory = URL(string: "./", relativeTo: location)!.absoluteURL
        let parent = URL(string: "../", relativeTo: directory)!.absoluteURL
        if let current = SiteSection(rawValue: directory.lastPathComponent) {
            page = current
            section = ""
            menu = false
            root = parent
        } else if let current = SiteSection(rawValue: parent.lastPathComponent), current == .documentation || current == .examples {
            page = current
            menu = directory.lastPathComponent == "browse"
            section = menu ? "" : directory.lastPathComponent
            root = URL(string: "../", relativeTo: parent)!.absoluteURL
        } else {
            page = .home
            section = ""
            menu = false
            root = directory
        }
    }

    func url(_ path: String) -> URL { URL(string: path, relativeTo: root)!.absoluteURL }
}

/// Shared navigation and responsive layout. Content and assets belong to the caller.
struct SiteLayout<Introduction: View, Media: View, Start: View, Guide: View, Example: View, Footer: View>: View {
    let name, icon, repository: String
    let address: SiteAddress
    let lightAccent, darkAccent: Color
    let modules: [SiteEntry]
    let guides, examples: [SiteEntry]
    let introduction: (CGFloat, Bool) -> Introduction
    let media: (CGFloat, Bool) -> Media
    let quickStart: (CGFloat) -> Start
    let guide: (String, CGFloat) -> Guide
    let example: (String, CGFloat) -> Example
    let footer: (Bool) -> Footer
    var assets = "assets/"

    private var site: SiteAddress { address }
    @Environment(\.colorScheme) private var scheme
    @State var visible = true

    private var dark: Bool { scheme == .dark }
    private var accent: Color { dark ? darkAccent : lightAccent }
    private var ink: Color { dark ? .white : Color(red: 0.10, green: 0.10, blue: 0.15) }
    private var paper: Color {
        dark ? Color(red: 0.09, green: 0.095, blue: 0.13) : Color(red: 0.89, green: 0.87, blue: 0.88)
    }

    private var line: some View { Rectangle().fill(ink.opacity(0.17)).frame(height: 1) }

    private func link(_ title: String, _ path: String, size: CGFloat = 14, active: Bool = false) -> some View {
        Link(destination: site.url(path)) {
            Text(title).font(.system(size: size, weight: .semibold))
                .foregroundColor(active ? accent : ink)
                .padding(.vertical, 10)
        }
        .buttonStyle(.plain)
    }

    private var brand: some View {
        Link(destination: site.root) {
            HStack(spacing: 11) {
                AsyncImage(url: site.url(icon)) { $0.resizable() } placeholder: { Color.clear }
                    .frame(width: 38, height: 38).cornerRadius(10)
                Text(name).font(.system(size: 25, weight: .bold)).tracking(-1).foregroundColor(ink)
            }
        }.buttonStyle(.plain)
    }

    /// Over the whole of a narrow window, whose width is given.
    private func tabs(over width: CGFloat? = nil) -> some View {
        let compact = width != nil
        // On one line in a 320 point window too, in a wide font (Linux's,
        // where the words and their gaps take 310 points at 12, 334 at 13).
        let size: CGFloat = width.map { $0 < 316 ? 11 : $0 < 336 ? 12 : 13 } ?? 15
        return HStack(spacing: compact ? 0 : 28) {
            link("Quick Start", "quick-start/", size: size, active: site.page == .quickStart)
            if compact { Spacer(minLength: 6) }
            link("Documentation", "documentation/", size: size, active: site.page == .documentation)
            if compact { Spacer(minLength: 6) }
            link("Examples", "examples/", size: size, active: site.page == .examples)
            if compact { Spacer(minLength: 6) }
            link("GitHub", repository, size: size)
        }
    }

    private func header(_ width: CGFloat) -> some View {
        VStack(spacing: 0) {
            if width < 600 {
                brand.padding(.top, 10)
                tabs(over: width).padding(.vertical, 6)
            } else {
                HStack { brand; Spacer(); tabs() }.frame(height: 86)
            }
            line
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let width = min(1200, proxy.size.width * (proxy.size.width < 650 ? 0.91 : 0.88))
            let compact = width < 780
            let side = compact ? min(width, 470) : width * 0.575
            ZStack {
                paper
                if site.page == .documentation || site.page == .examples {
                    VStack(spacing: 0) {
                        header(width)
                        SiteBrowser(site: site, width: width, ink: ink, accent: accent,
                                    modules: modules, guides: guides, examples: examples,
                                    guide: guide, example: example, assets: assets)
                            .id(site.page.rawValue + "/" + site.section + "#" + site.selection)
                    }.frame(width: width)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            header(width)
                            if site.page == .home {
                                if compact {
                                    media(side, visible).padding(.top, 15)
                                    introduction(width, true).padding(.vertical, 26)
                                } else {
                                    HStack(spacing: 0) {
                                        introduction(width - side, false)
                                        media(side, visible)
                                    }.padding(.vertical, 15)
                                }
                            } else {
                                quickStart(min(width, 830)).padding(.vertical, 36)
                            }
                            footer(width < 525)
                        }.frame(width: width)
                        .frame(maxWidth: .infinity)
                    }
                    .onScrollGeometryChange(for: Bool.self, of: { $0.contentOffset.y < side + 100 }) { _, showing in
                        visible = showing
                    }
                }
            }
        }.foregroundColor(ink)
    }

}
