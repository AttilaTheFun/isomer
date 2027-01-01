// Images: symbols, the app's own images, sizing, and images from the network.

import Foundation
import ImageIO
import PlatformServices
import SwiftUI

extension StoryCatalog {
    static let images = StoryArea(id: "images", title: "Images", symbol: "photo", stories: [
        Story(
            "images.symbols", "Symbols",
            summary: "SF Symbols by name. They size with the font, like text, and take a color. Off Apple's platforms Isomer draws the symbols it carries; a name it lacks draws nothing."
        ) { SymbolsStory() },
        Story(
            "images.assets", "App images",
            summary: "An image the app ships, by name: an asset catalog's on Apple's platforms, the app's assets elsewhere. Resizable, it fits or fills the frame it is given."
        ) { AppImagesStory() },
        Story(
            "images.template", "Rendering mode",
            summary: "An image drawn as a template (renderingMode(.template)): its shape, from its transparency, in the foreground style, as an icon is tinted. .original keeps its own colours."
        ) { TemplateImageStory() },
        Story(
            "images.async", "AsyncImage",
            summary: "An image loaded from a URL, with a placeholder until it arrives."
        ) { AsyncImageStory() },
        Story(
            "images.large", "Large pictures", resultFirst: true,
            summary: "Pictures decoded by the app with ImageIO (Image(_ cgImage:)): nine at a time, each 2,048 by 2,048 pixels and 16 MB, drawn small. Those the app lets go of give their memory back."
        ) { LargePicturesStory() },
        Story(
            "images.picker", "Photo picker", resultFirst: true,
            summary: "Choose a photo to preview a scaled copy. Cancelling leaves the last picture in place."
        ) { PhotoPickerStory() },
    ])
}

// story: images.symbols
struct SymbolsStory: View {
    private let names = ["star.fill", "heart.fill", "bolt.fill", "cloud.sun.fill", "gearshape", "trash", "paperplane", "magnifyingglass"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                ForEach(names, id: \.self) { name in
                    Image(systemName: name)
                }
            }
            .font(.title2)
            HStack(spacing: 16) {
                Image(systemName: "star.fill").foregroundStyle(.yellow)
                Image(systemName: "heart.fill").foregroundStyle(.red)
                Image(systemName: "bolt.fill").foregroundStyle(.orange)
                Image(systemName: "leaf.fill").foregroundStyle(.green)
            }
            .font(.largeTitle)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "folder").font(.caption)
                Image(systemName: "folder").font(.body)
                Image(systemName: "folder").font(.title)
                Image(systemName: "folder").font(.system(size: 44))
            }
        }
    }
}
// end story

// story: images.assets
struct AppImagesStory: View {
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image("iso-logo")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
            Image("iso-logo")
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 96, height: 60)
                .clipped()
            Image("iso-logo")
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
                .padding(8)
                .background(Color.blue.opacity(0.15))
                .clipShape(Circle())
        }
    }
}
// end story

// story: images.template
struct TemplateImageStory: View {
    var body: some View {
        HStack(spacing: 16) {
            Image("iso-glyph")
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
            Image("iso-glyph")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
                .foregroundStyle(Color.blue)
            Image("iso-glyph")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
                .foregroundStyle(Color.orange)
        }
    }
}
// end story

// story: images.async
struct AsyncImageStory: View {
    private let url = URL(string: isoLogoDataURL)

    var body: some View {
        HStack(spacing: 20) {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                ProgressView()
            }
            .frame(width: 120, height: 120)
            AsyncImage(url: url)
                .frame(width: 96, height: 96)
        }
    }
}
// end story

/// The AsyncImage story's picture: the Storybook's own logo (its asset
/// catalog's iso-logo.png) as a data: URL, so the story loads the same image
/// everywhere with no network: the proof's phones have none, and a proof
/// shows no live network images.
let isoLogoDataURL = "data:image/png;base64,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"

// story: images.large
struct LargePicturesStory: View {
    @State private var others = false
    @State private var pictures: [CGImage] = []

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 8) {
                ForEach(0..<pictures.count / 3, id: \.self) { row in
                    HStack(spacing: 8) {
                        ForEach(0..<3) { column in
                            Image(decorative: pictures[row * 3 + column], scale: 1)
                                .resizable()
                                .frame(width: 72, height: 72)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }
            }
            .frame(height: 232)
            Toggle("Nine others", isOn: $others)
                .fixedSize()
        }
        .task(id: others) {
            let others = others
            pictures = await Task.detached {
                (0..<9).compactMap { LargePicture.decoded($0 + (others ? 9 : 0)) }
            }.value
        }
    }
}
// end story

/// Eighteen pictures of 2,048 by 2,048, each of one colour: a PNG whose
/// palette gets another first colour, and its checksum.
private enum LargePicture {
    static func decoded(_ index: Int) -> CGImage? {
        guard var png = Data(base64Encoded: red, options: .ignoreUnknownCharacters) else { return nil }
        let step = UInt8(index % 9) * 25
        png.replaceSubrange(41..<44, with: index < 9 ? [255, step, 40] : [40, step, 255])
        // Over "PLTE" and its two colours.
        let sum = checksum(png[37..<47])
        png.replaceSubrange(47..<51, with: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: sum >> $0) })
        guard let source = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// PNG's CRC-32.
    private static func checksum(_ bytes: Data) -> UInt32 {
        ~bytes.reduce(~0) { sum, byte in
            (0..<8).reduce(sum ^ UInt32(byte)) { sum, _ in sum & 1 == 1 ? sum >> 1 ^ 0xEDB8_8320 : sum >> 1 }
        }
    }

    private static let red = """
    iVBORw0KGgoAAAANSUhEUgAACAAAAAgAAQMAAACIaUFzAAAABlBMVEX/AAD///9BHTQRAAACFUlEQVR42u3BMQEAAADCoPVP7W0HoAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAN4ACHgAAfotprsAAAAASUVORK5CYII=
    """
}

// story: images.picker
struct PhotoPickerStory: View {
    @State private var picture: Image?
    @State private var remote: URL?
    @State private var picking = false
    @State private var errorMessage = ""

    var body: some View {
        VStack(spacing: 12) {
            Button("Choose photo") {
                picking = true
                Task { await choose() }
            }
            .disabled(picking)
            if let picture {
                picture.resizable().scaledToFit().frame(height: 180)
            } else if let remote {
                AsyncImage(url: remote) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }
                    .frame(height: 180)
            }
            if !errorMessage.isEmpty { Text(errorMessage) }
        }
    }

    private enum PickerError: Error { case invalidImage }

    private func choose() async {
        defer { picking = false }
        errorMessage = ""
        guard let picker = PlatformDependencies.imagePicker else {
            errorMessage = "Photo selection is unavailable here."
            return
        }
        do {
            let path = try await picker.pickImage(maxDimension: 800)
            guard !path.isEmpty else { return }
            guard let url = URL(string: path) else { throw PickerError.invalidImage }
            #if canImport(Darwin) && ISOMER_SWIFTUI
            // The linked Metal catalogue can draw the picker's local copy directly.
            picture = Image(url.path)
            #elseif os(Android) || canImport(Darwin)
            let data = try Data(contentsOf: url)
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { throw PickerError.invalidImage }
            picture = Image(image, scale: 1, label: Text("Selected photo"))
            #else
            remote = url
            #endif
        } catch {
            errorMessage = "Could not open that photo."
        }
    }
}
// end story
