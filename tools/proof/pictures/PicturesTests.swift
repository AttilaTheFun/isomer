import Foundation
import IPhoneParity
import Testing

/// The tool on folders as proof.py writes them.
struct PicturesTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pictures-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func run(_ arguments: String...) throws -> (status: Int32, output: String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "tools/proof/pictures/pictures")
        process.arguments = arguments.prefix(1) + arguments.dropFirst().map { folder.appendingPathComponent($0).path }
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }

    /// A part with these stories of `whole`, in both of the iPhone's cells.
    func part(_ name: String, _ stories: [String], of whole: [String] = ["a.png", "b.png", "c.png"]) throws {
        for cell in ["review-ios-storybook", "review-ios-storybook-isomer"] {
            let out = folder.appendingPathComponent("\(name)/\(cell)")
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            for story in stories {
                try Data("\(cell) \(story)".utf8).write(to: out.appendingPathComponent(story))
                if cell.hasSuffix("isomer") {
                    try Data("apple's \(story)".utf8).write(to: out.appendingPathComponent(story.replacingOccurrences(of: ".png", with: ".reference.png")))
                }
            }
            let items = stories.map { ["name": "Story \($0)", "status": "new", "capture": $0] }
            try JSONSerialization.data(withJSONObject: ["app": "Storybook", "expected": whole, "items": items])
                .write(to: out.appendingPathComponent("manifest.json"))
        }
        try Data(#"{"platform": "ios", "refusals": []}"#.utf8).write(to: folder.appendingPathComponent("\(name)/refused-ios.json"))
    }

    @Test func partsMakeTheWholeInItsOrder() throws {
        try part("one", ["a.png", "c.png"])
        try part("two", ["b.png"])
        let (status, output) = try run("join", "whole", "two", "one")
        #expect(status == 0, "\(output)")
        let cell = folder.appendingPathComponent("whole/review-ios-storybook-isomer")
        let manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: cell.appendingPathComponent("manifest.json"))) as? [String: Any])
        #expect((manifest["items"] as? [[String: String]])?.map { $0["capture"] } == ["a.png", "b.png", "c.png"])
        #expect(manifest["expected"] == nil && manifest["app"] as? String == "Storybook")
        #expect(try String(contentsOf: cell.appendingPathComponent("b.reference.png"), encoding: .utf8) == "apple's b.png")
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("whole/refused-ios.json").path))
    }

    @Test func aMissingStoryIsRefused() throws {
        try part("one", ["a.png"])
        try part("two", ["b.png"])
        let (status, output) = try run("join", "whole", "one", "two")
        #expect(status != 0 && output.contains("no part has c.png"), "\(output)")
    }

    @Test func aStoryTwiceIsRefused() throws {
        try part("one", ["a.png", "b.png"])
        try part("two", ["b.png", "c.png"])
        let (status, output) = try run("join", "whole", "one", "two")
        #expect(status != 0 && output.contains("b.png is there twice: one, two"), "\(output)")
    }

    @Test func partsOfDifferentWholesAreRefused() throws {
        try part("one", ["a.png", "b.png"])
        try part("two", ["c.png"], of: ["a.png", "b.png", "c.png", "d.png"])
        #expect(try run("join", "whole", "one", "two").status != 0)
        #expect(throws: PartsError.self) { try joined([]) }
        #expect(throws: PartsError.self) { try joined([Part(name: "one", expected: ["a"], captures: ["a", "b"])]) }
    }

    /// 8 by 20 pixels, white, with one black pixel in the middle or none.
    @Test(arguments: [true, false]) func aPictureOfNothingFailsByItsName(shows: Bool) throws {
        let cell = folder.appendingPathComponent("mac/review-macos-storybook")
        try FileManager.default.createDirectory(at: cell, withIntermediateDirectories: true)
        for (name, mark) in [("text.styles", true), ("layout.stacks", shows)] {
            try Data(png(mark: mark)).write(to: cell.appendingPathComponent("\(name).png"))
        }
        let items = ["text.styles", "layout.stacks"].map { ["name": $0, "capture": "\($0).png"] }
        try JSONSerialization.data(withJSONObject: ["items": items]).write(to: cell.appendingPathComponent("manifest.json"))
        let (status, output) = try run("drawn", "mac")
        #expect((status == 0) == shows, "\(output)")
        #expect(output.contains("macos-storybook, layout.stacks: nothing is drawn") == !shows, "\(output)")
        #expect(!output.contains("text.styles"))
    }
}

/// A grey PNG, its rows stored as they are.
func png(mark: Bool) -> [UInt8] {
    let width = 8, height = 20
    var rows: [UInt8] = []
    for y in 0..<height { rows += [0] + (0..<width).map { mark && y == 10 && $0 == 4 ? 0 : 255 } }
    func bytes(_ value: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
    func crc(_ data: [UInt8]) -> UInt32 {
        ~data.reduce(~UInt32(0)) { sum, byte in (0..<8).reduce(sum ^ UInt32(byte)) { value, _ in value & 1 == 1 ? value >> 1 ^ 0xEDB8_8320 : value >> 1 } }
    }
    func chunk(_ kind: String, _ data: [UInt8]) -> [UInt8] { bytes(UInt32(data.count)) + kind.utf8 + data + bytes(crc(kind.utf8 + data)) }
    var a: UInt32 = 1, b: UInt32 = 0
    for byte in rows { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
    let count = UInt16(rows.count)
    let stored: [UInt8] = [0x78, 0x01, 1, UInt8(count & 255), UInt8(count >> 8), UInt8(~count & 255), UInt8(~count >> 8)] + rows + bytes(b << 16 | a)
    return [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", bytes(UInt32(width)) + bytes(UInt32(height)) + [8, 0, 0, 0, 0])
        + chunk("IDAT", stored) + chunk("IEND", [])
}
