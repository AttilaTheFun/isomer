// Large pictures, shown a few at a time: 64 of 2,048 by 2,048, 16 MB each
// decoded, 1 GB in all. The window once kept three copies of every one it had
// shown, for as long as it was open.

import Foundation
import ImageIO
import SwiftUI

@main
struct PictureMemoryApp: App {
    var body: some Scene {
        WindowGroup { PicturesView() }
    }
}

private struct PicturesView: View {
    @State private var shown: [CGImage] = []

    var body: some View {
        HStack(spacing: 0) {
            ForEach(shown.indices, id: \.self) { index in
                Image(decorative: shown[index], scale: 1)
                    .resizable()
                    .frame(width: 100, height: 100)
            }
        }
        .task { await run() }
    }

    private func run() async {
        let sheets = (0..<64).map { drawnSheet(grey: $0 % 2 == 0) }
        try? await Task.sleep(for: .milliseconds(500))
        let before = megabytes()
        var failed = false
        func check(_ holds: Bool, _ what: String) {
            print(holds ? "ok: \(what)" : "FAILED: \(what)")
            if !holds { failed = true }
        }

        // Let go of as the next ones are shown.
        var most = 0
        for start in stride(from: 0, to: sheets.count, by: 2) {
            shown = sheets[start..<start + 2].compactMap(picture)
            await frames()
            most = max(most, megabytes() - before)
        }
        shown = []
        var left = most
        for _ in 0..<30 where left >= 60 {
            await frames()
            left = megabytes() - before
        }
        // Two pictures' textures and pixels are 64 MB.
        check(most > 30, "the pictures are drawn")
        check(most < 250, "two at a time, each let go of: \(most) MB more at most")
        check(left < 60, "the last two let go of: \(left) MB more")

        // All of them kept by the app, which shows two at a time.
        let kept = sheets.compactMap(picture)
        most = 0
        for start in stride(from: 0, to: kept.count, by: 2) {
            shown = Array(kept[start..<start + 2])
            await frames()
            most = max(most, megabytes() - before)
        }
        // The textures' limit is 128 MB, the decoded pixels' 64.
        check(most < 450, "all kept by the app, two at a time shown: \(most) MB more at most")
        exit(failed ? 1 : 0)
    }

    /// Long enough for what changed to be drawn, and for what went to go.
    private func frames() async {
        try? await Task.sleep(for: .milliseconds(120))
    }

    private func picture(_ png: Data) -> CGImage? {
        CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }
}

/// What the process holds in memory (`/proc/self/statm`, its second number, in pages).
private func megabytes() -> Int {
    let fields = (try? String(contentsOfFile: "/proc/self/statm", encoding: .utf8))?.split(separator: " ") ?? []
    return fields.count > 1 ? (Int(fields[1]) ?? 0) * Int(getpagesize()) / 1_048_576 : 0
}

/// A PNG of 2,048 by 2,048, a bit a pixel, stored without compression.
private func drawnSheet(grey: Bool) -> Data {
    let side = 2048
    var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    func number(_ value: Int) -> Data { Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }) }
    func chunk(_ name: String, _ body: Data) {
        png += number(body.count) + Data(name.utf8) + body + number(0) // (stb_image reads no checksum)
    }
    chunk("IHDR", number(side) + number(side) + Data([1, 0, 0, 0, 0]))
    let row = Data([0]) + Data(repeating: grey ? 0xAA : 0xFF, count: side / 8)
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
