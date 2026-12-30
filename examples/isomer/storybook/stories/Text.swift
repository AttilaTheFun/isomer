// Text: styles, weights and designs, decoration, Markdown, formatting,
// line limits, and Label.

import Foundation
import SwiftUI

extension StoryCatalog {
    static let text = StoryArea(id: "text", title: "Text", symbol: "textformat", stories: [
        Story(
            "text.styles", "Text styles",
            summary: "The system's text styles, from largeTitle to caption2. Each platform maps them to its own type scale: Dynamic Type on Apple's, Material's type roles on Android, the page's on the web."
        ) { TextStylesStory() },
        Story(
            "text.weights", "Weights and designs",
            summary: "A font's weight, slant and design: the default sans serif, rounded, serif and monospaced, at a size of your own."
        ) { TextWeightsStory() },
        Story(
            "text.decoration", "Decoration and color",
            summary: "Underline and strikethrough, colored text, styled Text interpolated into a string (one run that wraps as one paragraph), and Texts joined with +, each in its own size and weight."
        ) { TextDecorationStory() },
        Story(
            "text.tracking", "Tracking and kerning",
            summary: "Space added between characters, or taken away with a negative value: on one Text, or on a view, where it reaches every Text inside."
        ) { TextTrackingStory() },
        Story(
            "text.markdown", "Markdown",
            summary: "A string literal is a LocalizedStringKey, read as Markdown: bold, italic, code and links. Text(verbatim:) shows the characters as they are."
        ) { TextMarkdownStory() },
        Story(
            "text.format", "Formatted values",
            summary: "A value shown through a FormatStyle of your own, and an image inline in a line of text."
        ) { TextFormatStory() },
        Story(
            "text.lines", "Lines and alignment",
            summary: "How a long string wraps: limited to a number of lines, truncated at its head, middle or tail, aligned within its frame."
        ) { TextLinesStory() },
        Story(
            "text.fit", "Digits and fitting",
            summary: "Digits of one width (monospacedDigit), so a number that changes keeps its place; and a line too long for its width, drawn smaller to fit, down to its minimumScaleFactor."
        ) { TextFitStory() },
        Story(
            "text.custom", "Custom fonts",
            summary: "A font the app bundles, named with Font.custom: by its PostScript name or its family name, at a size or a fixed size. A name the app has no font for falls back to the system's."
        ) { TextCustomFontStory() },
        Story(
            "text.label", "Label",
            summary: "A title with an icon, shown whole, as its icon or as its title. Lists, menus and toolbars choose a style for the labels in them."
        ) { LabelStory() },
        Story(
            "text.selection", "Selectable text", resultFirst: true,
            summary: "Select a few words, copy them and paste into the field below."
        ) { SelectableTextStory() },
    ])
}

// story: text.styles
struct TextStylesStory: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Large Title").font(.largeTitle)
            Text("Title").font(.title)
            Text("Title 2").font(.title2)
            Text("Title 3").font(.title3)
            Text("Headline").font(.headline)
            Text("Body").font(.body)
            Text("Callout").font(.callout)
            Text("Subheadline").font(.subheadline)
            Text("Footnote").font(.footnote)
            Text("Caption").font(.caption)
            Text("Caption 2").font(.caption2)
        }
    }
}
// end story

// story: text.weights
struct TextWeightsStory: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("Light").fontWeight(.light)
                Text("Regular")
                Text("Semibold").fontWeight(.semibold)
                Text("Bold").bold()
                Text("Heavy").fontWeight(.heavy)
            }
            Text("Italic, and bold italic").italic()
            Text("Rounded").font(.system(size: 22, weight: .medium, design: .rounded))
            Text("Serif").font(.system(size: 22, weight: .regular, design: .serif))
            Text("Monospaced 0123").font(.system(size: 18, design: .monospaced))
            Text("let x = 42").monospaced()
        }
    }
}
// end story

// story: text.decoration
struct TextDecorationStory: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Underlined").underline()
            Text("Underlined in red").underline(color: .red)
            Text("Struck through").strikethrough()
            Text("Orange text").foregroundStyle(.orange)
            Text("Secondary text").foregroundColor(.secondary)
            Text("A \(Text("bold").bold()) word and an \(Text("orange").foregroundColor(.orange)) one, interpolated into one paragraph that wraps as prose does.")
                .fixedSize(horizontal: false, vertical: true)
            Text("72").font(.system(size: 36, weight: .light))
                + Text(" km/h").font(.system(size: 17, weight: .bold))
                + Text(" on average")
        }
    }
}
// end story

// story: text.tracking
struct TextTrackingStory: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tight headline").font(.title2).tracking(-1)
            Text("Normal spacing").font(.title2)
            Text("WIDE CAPS").font(.headline).kerning(4)
            VStack(alignment: .leading) {
                Text("Every line in here")
                Text("is spaced out by 2 points")
            }
            .tracking(2)
        }
    }
}
// end story

// story: text.markdown
struct TextMarkdownStory: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("**Bold**, *italic*, ~~struck~~ and `code`.")
            Text("A link to [Swift.org](https://swift.org).")
            Text(verbatim: "Verbatim: **not bold**")
        }
    }
}
// end story

// story: text.format
struct TextFormatStory: View {
    struct Temperature: FormatStyle {
        func format(_ celsius: Double) -> String {
            "\(Int(celsius.rounded()))°C / \(Int((celsius * 9 / 5 + 32).rounded()))°F"
        }
    }

    struct Duration: FormatStyle {
        func format(_ seconds: Int) -> String {
            seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(21.6, format: Temperature())
            Text(-4.2, format: Temperature())
            Text(135, format: Duration())
            Text("Rated \(Image(systemName: "star.fill")) 4.8")
        }
    }
}
// end story

// story: text.lines
struct TextLinesStory: View {
    private let long = "SwiftUI describes an interface as a function of its state; Isomer draws the same description with each platform's own components."

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(long)
                .lineLimit(1)
            Text(long)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(long)
                .lineLimit(2)
            Text(long)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
            Text(long)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}
// end story

// story: text.custom
struct TextCustomFontStory: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Karla, by its PostScript name")
                .font(.custom("Karla-Regular", size: 22))
            Text("Karla, by its family name")
                .font(.custom("Karla", size: 17))
            Text("Karla at a fixed size, bold")
                .font(.custom("Karla", fixedSize: 17).bold())
            Text("The quick brown fox jumps over the lazy dog, set in Karla and wrapping as any text does.")
                .font(.custom("Karla", size: 17))
                .fixedSize(horizontal: false, vertical: true)
            Text("The system's font, for comparison")
                .font(.system(size: 17))
            Text("A font the app lacks: the system's")
                .font(.custom("No Such Font", size: 17))
        }
    }
}
// end story

// story: text.label
struct LabelStory: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Favorites", systemImage: "star")
            Label("Downloads", systemImage: "arrow.down.circle")
                .labelStyle(.titleAndIcon)
            Label("Settings", systemImage: "gearshape")
                .labelStyle(.iconOnly)
            Label("Title only", systemImage: "eye.slash")
                .labelStyle(.titleOnly)
            Label("Large", systemImage: "folder")
                .font(.title2)
        }
    }
}
// end story

// story: text.fit
struct TextFitStory: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("1,111.11 and 8,888.88").monospacedDigit()
            Text("1,111.11 and 8,888.88")
            Text("A title too long for its width")
                .font(.title2)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(width: 220, alignment: .leading)
        }
    }
}
// end story

// story: text.selection
struct SelectableTextStory: View {
    @State private var pasted = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("The lighthouse keeper").font(.headline)
                Text("At dusk the keeper climbs the spiral stairs and lights the lamp. A band of gold sweeps across the harbour.")
            }
            .textSelection(.enabled)
            TextField("Paste the copied words here", text: $pasted)
                .textFieldStyle(.roundedBorder)
        }
    }
}
// end story
