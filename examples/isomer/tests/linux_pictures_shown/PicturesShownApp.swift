// Letting a picture go must never blank one that is still shown, and one drawn
// again after its texture went is made again.

import Foundation
import ImageIO
import SwiftUI

@main
struct PicturesShownApp: App {
    init() { setenv("ISO_SHOT", shot, 1) }

    var body: some Scene {
        WindowGroup { PicturesView() }
    }
}

private let shot = (ProcessInfo.processInfo.environment["TEST_TMPDIR"] ?? "/tmp") + "/pictures.ppm"

private struct Shown: Identifiable {
    let id: Int
    let image: CGImage
}

private struct PicturesView: View {
    @State private var shown: [Shown] = []
    @State private var side: CGFloat = 40
    @State private var turn = 0
    private let across = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // (Drawn again with every turn.)
            Text("\(turn)").frame(height: 20)
            ForEach(0..<(shown.count + across - 1) / across, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(shown[row * across..<min(shown.count, (row + 1) * across)]) { picture in
                        Image(decorative: picture.image, scale: 1)
                            .resizable()
                            .frame(width: side, height: side)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.black)
        .ignoresSafeArea()
        .task { await run() }
    }

    private func run() async {
        var failed = false
        func check(_ wanted: String, _ what: String) {
            let drawn = (0..<wanted.count).map { color(x: Int(side) * ($0 % across) + Int(side) / 2, y: 20 + Int(side) * ($0 / across) + Int(side) / 2) }.joined()
            print(drawn == wanted ? "ok: \(what)" : "FAILED: \(what): \(drawn), not \(wanted)")
            if drawn != wanted { failed = true }
        }
        func show(_ pictures: [CGImage]) async {
            shown = pictures.enumerated().map { Shown(id: $0, image: $1) }
            await settle()
        }
        try? await Task.sleep(for: .milliseconds(300))

        // One picture in two views, and one of them goes.
        do {
            let red = picture(red), blue = picture(blue)
            await show([red, blue, red])
            check("RBR", "one picture twice")
        }
        shown.removeFirst(2)
        await settle()
        check("R", "one of its views gone")
        shown = []
        await settle()
        check("-", "both gone")
        await show([picture(red)])
        check("R", "the same picture, decoded and shown again")

        await show([])

        // 320 MB of pictures on a page, over the 128 MB kept, and back to them.
        let colors = [red, green, blue, yellow], letters = ["R", "G", "B", "Y"]
        let page = (0..<20).map { picture(colors[$0 % 4]) }, other = (0..<20).map { picture(colors[($0 + 1) % 4]) }
        for round in 1...2 {
            await show(page)
            check((0..<20).map { letters[$0 % 4] }.joined(), "20 large pictures, time \(round)")
            await show(other)
            check((0..<20).map { letters[($0 + 1) % 4] }.joined(), "20 others, time \(round)")
        }

        // More of them than are kept: 600 small ones, over the 512.
        side = 16
        let small = (0..<600).map { thumbnail(colors[$0 % 4]) }
        await show(small)
        let wanted = (0..<600).map { letters[$0 % 4] }.joined()
        check(wanted, "600 small pictures")
        await show([])
        await show(small)
        check(wanted, "and shown again")
        exit(failed ? 1 : 0)
    }

    /// Long enough for what changed to be drawn and for what went to go, and
    /// then for another frame.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(500))
        turn += 1
        try? await Task.sleep(for: .milliseconds(300))
    }
}

private typealias RGB = [UInt8]
private let red: RGB = [255, 0, 0], green: RGB = [0, 255, 0], blue: RGB = [0, 0, 255], yellow: RGB = [255, 255, 0]

private func source(_ color: RGB) -> CGImageSource {
    var bytes = Data(base64Encoded: png, options: .ignoreUnknownCharacters) ?? Data()
    // The palette's first colour. (stb_image reads no checksum.)
    bytes.replaceSubrange(41..<44, with: color)
    return CGImageSourceCreateWithData(bytes as CFData, nil)!
}

private func picture(_ color: RGB) -> CGImage { CGImageSourceCreateImageAtIndex(source(color), 0, nil)! }

private func thumbnail(_ color: RGB) -> CGImage {
    CGImageSourceCreateThumbnailAtIndex(source(color), 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 8,
    ] as CFDictionary)!
}

/// What the window drew at a pixel: R, G, B, Y, nothing (-), or a question mark.
private func color(x: Int, y: Int) -> String {
    guard let data = FileManager.default.contents(atPath: shot) else { return "?" }
    let head = data.prefix(20).split(separator: 10, maxSplits: 3).prefix(3).map { String(decoding: $0, as: UTF8.self) }
    guard head.count == 3, let width = head[1].split(separator: " ").first.flatMap({ Int($0) }) else { return "?" }
    let at = head.joined(separator: " ").utf8.count + 1 + (y * width + x) * 3
    guard at + 2 < data.count else { return "?" }
    switch (data[at] > 90, data[at + 1] > 90, data[at + 2] > 90) {
    case (true, false, false): return "R"
    case (false, true, false): return "G"
    case (false, false, true): return "B"
    case (true, true, false): return "Y"
    case (false, false, false): return "-"
    default: return "?"
    }
}

/// A PNG of 2,048 by 2,048 in its palette's first colour.
private let png = """
iVBORw0KGgoAAAANSUhEUgAACAAAAAgAAQMAAACIaUFzAAAABlBMVEX/AAD///9BHTQRAAACFUlEQVR42u3BMQEAAADCoPVP7W0HoAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAN4ACHgAAfotprsAAAAASUVORK5CYII=
"""
