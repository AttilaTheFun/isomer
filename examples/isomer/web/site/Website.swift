import Foundation
import Isomer
import SwiftUI

/// Isomer's web site: each address is a page of its own (`site_pages`), built
/// from this app, which shows what its address asks for.
@main
struct IsomerSite: App {
    var body: some Scene { WindowGroup { Website() } }
}

struct Website: View {
    @State private var address: SiteAddress?

    var body: some View {
        Group {
            if let address {
                SiteLayout(
                    name: "Isomer", icon: "assets/icon.png", repository: Site.repository, address: address,
                    lightAccent: Site.lightAccent, darkAccent: Site.darkAccent,
                    modules: SiteCatalog.modules, guides: SiteCatalog.guides, examples: SiteCatalog.examples,
                    introduction: { width, compact in Introduction(site: address, width: width, compact: compact) },
                    media: { side, visible in Landscape(site: address, side: side, visible: visible) },
                    quickStart: { _ in QuickStart(site: address) },
                    guide: { id, _ in GuidePage(id: id, site: address) },
                    example: { id, width in ExamplePage(id: id, site: address, width: width) },
                    footer: { compact in Below(site: address, compact: compact) })
            }
        }
        .onOpenURL { address = SiteAddress($0) }
    }
}

enum Site {
    static let repository = "https://github.com/AttilaTheFun/isomer"
    static let three = "https://attilathefun.github.io/three/"
    static let playground = "https://attilathefun.github.io/playground/"
    static let lightAccent = Color(red: 0.36, green: 0.22, blue: 0.78)
    static let darkAccent = Color(red: 0.72, green: 0.62, blue: 1.0)

    static func source(_ path: String) -> String { repository + "/blob/main/" + path }

    /// This version's file on its release.
    static func download(_ file: String, _ site: SiteAddress) -> String {
        repository + "/releases/download/v" + site.version + "/Storybook-" + site.version + "-" + file
    }
}

// MARK: - The pages' pieces

struct Heading: View {
    enum Level { case page, section, card }
    let text: String
    var level = Level.section

    init(_ text: String, _ level: Level = .section) {
        self.text = text
        self.level = level
    }

    private var size: CGFloat {
        switch level {
        case .page: return 38
        case .section: return 25
        case .card: return 18
        }
    }

    private var rank: AccessibilityHeadingLevel {
        switch level {
        case .page: return .h1
        case .section: return .h2
        case .card: return .h3
        }
    }

    var body: some View {
        Text(text).font(.system(size: size, weight: .bold)).tracking(-size * 0.025)
            .accessibilityAddTraits(.isHeader).accessibilityHeading(rank)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct Paragraph: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 17)).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
    }
}

struct Code: View {
    let source: String
    let plain: Bool
    @Environment(\.colorScheme) private var scheme

    /// `plain` for what isn't a program: in a shell command // starts a
    /// target's name, not a comment.
    init(_ source: String, plain: Bool = false) {
        self.source = source
        self.plain = plain
    }

    var body: some View {
        (plain ? Text(source) : SwiftHighlighter.text(source, dark: scheme == .dark))
            .font(.system(size: 14, design: .monospaced)).lineSpacing(3).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.13)))
    }
}

/// A link in the accent, to an address or a page of this site.
struct Onward: View {
    let title: String
    let destination: URL
    @Environment(\.colorScheme) private var scheme

    init(_ title: String, _ address: String) {
        self.title = title
        destination = URL(string: address)!
    }

    init(_ title: String, _ page: String, on site: SiteAddress) {
        self.title = title
        destination = site.url(page)
    }

    var body: some View {
        Link(destination: destination) {
            Text(title).font(.system(size: 16, weight: .semibold))
                .foregroundColor(scheme == .dark ? Site.darkAccent : Site.lightAccent)
        }
        .buttonStyle(.plain)
    }
}

struct Card<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Heading(title, .card)
            content
            Spacer(minLength: 0)
        }
        .font(.system(size: 15)).lineSpacing(4)
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.gray.opacity(0.13)))
    }
}

/// Cards beside each other, one above another on a phone.
struct Shelf<Content: View>: View {
    let compact: Bool
    let content: Content

    init(compact: Bool, @ViewBuilder content: () -> Content) {
        self.compact = compact
        self.content = content()
    }

    var body: some View {
        if compact {
            VStack(alignment: .leading, spacing: 14) { content }
        } else {
            HStack(alignment: .top, spacing: 14) { content }.fixedSize(horizontal: false, vertical: true)
        }
    }
}
