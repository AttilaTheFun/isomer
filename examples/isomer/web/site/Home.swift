import Foundation
import Isomer
import SwiftUI

struct Introduction: View {
    let site: SiteAddress
    let width: CGFloat
    let compact: Bool
    @Environment(\.colorScheme) private var scheme

    private var accent: Color { scheme == .dark ? Site.darkAccent : Site.lightAccent }

    private func button(_ title: String, _ page: String, filled: Bool) -> some View {
        Link(destination: site.url(page)) {
            Text(title).font(.system(size: 16, weight: .semibold))
                .foregroundColor(filled ? (scheme == .dark ? .black : .white) : accent)
                .padding(.horizontal, 20).frame(height: 46)
                .background(Capsule().fill(accent.opacity(filled ? 1 : 0.13)))
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        let size: CGFloat = compact ? 42 : min(60, width * 0.135)
        VStack(alignment: .leading, spacing: 20) {
            Text("Your Swift app, everywhere.").font(.system(size: size, weight: .bold)).tracking(-size * 0.04)
                .accessibilityAddTraits(.isHeader).accessibilityHeading(.h1)
                .fixedSize(horizontal: false, vertical: true)
            Paragraph("One SwiftUI source for iPhone, iPad, Mac, Android, the web, Linux and Windows. On Apple’s "
                + "platforms your app uses Apple’s own SwiftUI. Everywhere else it uses Isomer’s, with the same API.")
            HStack(spacing: 12) {
                button("Quick Start", "quick-start/", filled: true)
                button("Storybook", "app/", filled: false)
            }
            Text("Open source, under the Apache 2.0 license. Very experimental: much of SwiftUI isn’t there yet, and "
                + "Isomer’s APIs change without notice.")
                .font(.system(size: 14)).lineSpacing(3).opacity(0.75).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.trailing, compact ? 0 : 36)
        .frame(width: width, alignment: .leading)
    }
}

/// The site's own demonstration: Metal, drawn in the page.
struct Landscape: View {
    let site: SiteAddress
    let side: CGFloat
    let visible: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            SunsetExample(moving: visible)
                .background(Still(site: site))
                .frame(width: side, height: side * 0.86)
                .cornerRadius(26)
            Onward("Metal, written in Swift, in this page →", "examples/sunset/", on: site)
        }
        .frame(width: side)
    }
}

/// The landscape's first frame as a picture, in this page's shape of it: what the
/// page shows until Metal has drawn that frame, and all a browser without WebGPU
/// does.
struct Still: View {
    let site: SiteAddress

    var body: some View {
        AsyncImage(url: site.url("assets/sunset.webp")) { $0.resizable() } placeholder: { Color.clear }
            .background(Dusk())
            .accessibilityHidden(true)
    }
}

/// The landscape's colours alone, in any shape: until a picture of it is there.
struct Dusk: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.36, green: 0.27, blue: 0.70), Color(red: 1, green: 0.55, blue: 0.42),
                                Color(red: 0.30, green: 0.14, blue: 0.40), Color(red: 0.05, green: 0.04, blue: 0.19)],
                       startPoint: .top, endPoint: .bottom)
    }
}

struct Below: View {
    let site: SiteAddress
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 54) {
            if site.page == .home {
                Screens(site: site, compact: compact)
                Parts(compact: compact)
                Storybook(site: site, compact: compact)
            }
            VStack(alignment: .leading, spacing: 14) {
                Rectangle().fill(Color.gray.opacity(0.35)).frame(height: 1)
                if compact {
                    VStack(alignment: .leading, spacing: 14) { links }
                } else {
                    HStack(spacing: 26) { links; Spacer() }
                }
            }
        }
        .padding(.top, 30).padding(.bottom, 44)
    }

    @ViewBuilder private var links: some View {
        Onward("Storybook", "app/", on: site)
        Onward("Playground", Site.playground)
        Onward("Three", Site.three)
        Onward("Releases", Site.repository + "/releases")
        Onward("Roadmap", Site.source("docs/roadmap.md"))
        Onward("Notices", "IsomerThirdPartyNotices.txt", on: site)
    }
}

private struct Screens: View {
    let site: SiteAddress
    let compact: Bool

    private func screen(_ file: String, _ ratio: CGFloat, _ name: String, _ how: String, _ description: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: site.url("assets/" + file)) { $0.resizable() } placeholder: { Color.gray.opacity(0.13) }
                .aspectRatio(ratio, contentMode: .fit)
                .cornerRadius(12)
                .accessibilityLabel(description)
            Text(name).font(.system(size: 15, weight: .semibold))
            Text(how).font(.system(size: 14)).opacity(0.75)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Heading("One screen, each platform’s own controls")
            Shelf(compact: compact) {
                screen("mac.webp", 925.0 / 640, "Mac", "Apple’s SwiftUI",
                       "The Storybook’s Toggle screen on the Mac, with checkboxes")
                screen("web.webp", 1012.0 / 700, "Web", "Isomer, in WebAssembly",
                       "The same screen in a web browser, with switches")
            }
            HStack(alignment: .top, spacing: 14) {
                screen("iphone.webp", 660.0 / 1435, "iPhone", "Apple’s SwiftUI",
                       "The same screen on an iPhone, with iOS switches")
                screen("android.webp", 660.0 / 1421, "Android", "Isomer, on Compose",
                       "The same screen on an Android phone, with Material switches")
            }
            .frame(maxWidth: 560)
        }
    }
}

private struct Parts: View {
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Heading("What’s in it").padding(.bottom, 6)
            Shelf(compact: compact) {
                Card("SwiftUI") {
                    Text("Views, state, navigation, lists, animation and gestures. They become Jetpack Compose on "
                        + "Android and the page’s own elements on the web, or are drawn with the platform’s graphics.")
                }
                Card("Metal") {
                    Text("Metal’s API and shading language on WebGPU in the browser and OpenGL on Android and Linux.")
                }
                Card("Other frameworks") {
                    Text("Foundation, MapKit, Core Location, PhotosUI and others, in part, where Apple has none.")
                }
            }
            Shelf(compact: compact) {
                Card("Nothing extra on Apple’s platforms") {
                    Text("import SwiftUI is Apple’s framework on iPhone, iPad and Mac, and the app is an ordinary SwiftUI app.")
                }
                Card("Compiled Swift") {
                    Text("Machine code on Android, Linux and Windows, WebAssembly on the web.")
                }
                Card("In an app you have") {
                    Text("Put one SwiftUI view in an existing Android or web app, or build the whole app from one source.")
                }
            }
        }
    }
}

private struct Storybook: View {
    let site: SiteAddress
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Heading("Try the Storybook")
            Paragraph("Over 100 small SwiftUI examples in one app, each with its source beside it. This is version "
                + site.version + ".").padding(.bottom, 6)
            Shelf(compact: compact) {
                Card("Web") {
                    Text("Nothing to install. It runs in your browser, on a computer or a phone.")
                    Onward("Open the Storybook", "app/", on: site)
                }
                Card("Mac") {
                    Text("Signed and notarized. Needs macOS 14 or later on Apple silicon.")
                    Onward("Download for Mac", Site.download("macos.dmg", site))
                }
            }
            Shelf(compact: compact) {
                Card("iPhone and iPad") {
                    Text("Not on the App Store or TestFlight. The IPA is signed for our own registered devices only: "
                        + "sign it again with your own Apple account to install it. Needs iOS 17 or later.")
                    Onward("Download the IPA", Site.download("ios.ipa", site))
                }
                Card("Android") {
                    Text("Not on Google Play: Android asks you to allow the install. Needs Android 9 or later on a "
                        + "64-bit ARM phone.")
                    Onward("Download the APK", Site.download("android.apk", site))
                }
            }
        }
    }
}
