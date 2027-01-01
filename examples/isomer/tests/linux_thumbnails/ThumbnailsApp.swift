// Thumbnails of one photograph stored in each of EXIF's eight orientations, and
// many of a large picture. They were the whole picture once, decoded at the
// first draw, and lay on their side.

import Foundation
import ImageIO
import SwiftUI

@main
struct ThumbnailsApp: App {
    init() { setenv("ISO_SHOT", shot, 1) }

    var body: some Scene {
        WindowGroup { ThumbnailsView() }
    }
}

private let shot = (ProcessInfo.processInfo.environment["TEST_TMPDIR"] ?? "/tmp") + "/thumbnails.ppm"

private struct ThumbnailsView: View {
    @State private var shown: [CGImage] = []

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(shown.indices, id: \.self) { index in
                Image(decorative: shown[index], scale: 1)
                    .frame(width: 64, height: 64, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .task { await run() }
    }

    private func run() async {
        var failed = false
        func check(_ holds: Bool, _ what: String) {
            print(holds ? "ok: \(what)" : "FAILED: \(what)")
            if !holds { failed = true }
        }

        // The quarters as stored are red and green over blue and yellow.
        let upright = ["RGBY", "GRYB", "YBGR", "BYRG", "RBGY", "BRYG", "YGBR", "GYRB"]
        for most in [64, 32] {
            var made: [CGImage] = []
            for turn in 1...8 {
                guard let image = await thumbnail(photograph(turn: turn), most: most) else { break }
                made.append(image)
                let size = turn < 5 ? (most, most / 2) : (most / 2, most)
                check(image.width == size.0 && image.height == size.1, "orientation \(turn): \(image.width) by \(image.height)")
            }
            check(made.count == 8, "eight thumbnails")
            shown = made
            try? await Task.sleep(for: .milliseconds(400))
            for (index, image) in made.enumerated() {
                let w = image.width, h = image.height
                let drawn = [(1, 1), (3, 1), (1, 3), (3, 3)].map { color(x: index * 64 + w * $0.0 / 4, y: h * $0.1 / 4) }
                check(drawn.joined() == upright[index], "orientation \(index + 1), \(w) by \(h): \(drawn.joined()) for \(upright[index])")
            }
        }

        // A hundred of a picture of 16 MB, each 64 KB.
        let large = largePicture()
        shown = []
        try? await Task.sleep(for: .milliseconds(300))
        let before = megabytes()
        var many: [CGImage] = []
        for _ in 0..<100 { if let image = await thumbnail(large, most: 128) { many.append(image) } }
        for start in stride(from: 0, to: many.count, by: 10) {
            shown = Array(many[start..<start + 10])
            try? await Task.sleep(for: .milliseconds(60))
        }
        let more = megabytes() - before
        check(many.count == 100 && more < 60, "a hundred thumbnails: \(more) MB")
        exit(failed ? 1 : 0)
    }

    /// Off the main thread, as an app does.
    private func thumbnail(_ bytes: Data, most: Int) async -> CGImage? {
        await Task.detached {
            CGImageSourceCreateWithData(bytes as CFData, nil).flatMap {
                CGImageSourceCreateThumbnailAtIndex($0, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: most,
                ] as CFDictionary)
            }
        }.value
    }
}

/// What the window drew at a pixel: R, G, B, Y, or a question mark.
private func color(x: Int, y: Int) -> String {
    guard let data = FileManager.default.contents(atPath: shot) else { return "?" }
    let head = data.prefix(20).split(separator: 10, maxSplits: 3).prefix(3).map { String(decoding: $0, as: UTF8.self) }
    guard head.count == 3, let width = head[1].split(separator: " ").first.flatMap({ Int($0) }) else { return "?" }
    let at = head.joined(separator: " ").utf8.count + 1 + (y * width + x) * 3
    guard at + 2 < data.count else { return "?" }
    switch (data[at] > 128, data[at + 1] > 128, data[at + 2] > 128) {
    case (true, false, false): return "R"
    case (false, true, false): return "G"
    case (false, false, true): return "B"
    case (true, true, false): return "Y"
    default: return "?"
    }
}

/// What the process holds in memory (`/proc/self/statm`, its second number, in pages).
private func megabytes() -> Int {
    let fields = (try? String(contentsOfFile: "/proc/self/statm", encoding: .utf8))?.split(separator: " ") ?? []
    return fields.count > 1 ? (Int(fields[1]) ?? 0) * Int(getpagesize()) / 1_048_576 : 0
}

/// A JPEG of 64 by 32, in quarters, its EXIF orientation set to `turn`.
private func photograph(turn: Int) -> Data {
    var bytes = Data(base64Encoded: jpeg, options: .ignoreUnknownCharacters) ?? Data()
    bytes[49] = UInt8(turn)
    return bytes
}

private let jpeg = """
/9j/4AAQSkZJRgABAQAAAQABAAD/4QAiRXhpZgAATU0AKgAAAAgAAQESAAMAAAABAAYAAAAAAAD/2wBDAAMCAgMCAgMDAwMEAwMEBQgFBQQEBQ
oHBwYIDAoMDAsKCwsNDhIQDQ4RDgsLEBYQERMUFRUVDA8XGBYUGBIUFRT/2wBDAQMEBAUEBQkFBQkUDQsNFBQUFBQUFBQUFBQUFBQUFBQUFBQU
FBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBT/wAARCAAgAEADAREAAhEBAxEB/8QAFwABAQEBAAAAAAAAAAAAAAAAAAgKCf/EABQQAQAAAA
AAAAAAAAAAAAAAAAD/xAAYAQEBAQEBAAAAAAAAAAAAAAAABwoICf/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQA/AJ0Qx6pgAALG
RJmPAAARytrTgAAAsZEmY8AABy8aM3coAADQayrrgAAAz5NVCHgAANBrKuuAAAD/2Q==
"""

/// A PNG of 2,048 by 2,048, a bit a pixel, stored without compression.
private func largePicture() -> Data {
    let side = 2048
    var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    func number(_ value: Int) -> Data { Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }) }
    func chunk(_ name: String, _ body: Data) {
        png += number(body.count) + Data(name.utf8) + body + number(0) // (stb_image reads no checksum)
    }
    chunk("IHDR", number(side) + number(side) + Data([1, 0, 0, 0, 0]))
    let row = Data([0]) + Data(repeating: 0xAA, count: side / 8)
    var rows = Data()
    for _ in 0..<side { rows += row }
    var body = Data([0x78, 0x01])
    var start = 0
    while start < rows.count {
        let length = min(65535, rows.count - start)
        body += Data([start + length == rows.count ? 1 : 0, UInt8(length & 255), UInt8(length >> 8), UInt8(~length & 255), UInt8(~length >> 8 & 255)])
        body += rows[start..<start + length]
        start += length
    }
    chunk("IDAT", body + number(0))
    chunk("IEND", Data())
    return png
}
