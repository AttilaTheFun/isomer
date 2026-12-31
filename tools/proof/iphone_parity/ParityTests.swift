import Foundation
import IPhoneParity
import Testing

/// 4 by 2, all grey, with some pixels otherwise.
func picture(_ other: [(x: Int, y: Int, red: UInt8)] = [], width: Int = 4) -> Picture {
    var rgba = [UInt8](repeating: 100, count: width * 2 * 4)
    for pixel in other { rgba[(pixel.y * width + pixel.x) * 4] = pixel.red }
    return Picture(width: width, height: 2, rgba: rgba)
}

@Test func aPixelCountsBeyondTheTolerance() throws {
    #expect(Difference(picture(), picture())?.description == "no pixel differs")
    let near = try #require(Difference(picture(), picture([(0, 0, 103), (1, 0, 97)])))
    #expect(near.pixels == 0 && near.most == 3)
    let far = try #require(Difference(picture(), picture([(3, 0, 104), (1, 1, 90)])))
    #expect(far.description == "2 pixels differ, by up to 10 of 255, within (1, 0) to (3, 1)")
    #expect(Difference(picture(), picture(width: 5)) == nil)
}

@Test func theClosestToFailingComeFirst() throws {
    func off(_ red: UInt8, _ count: Int = 1) throws -> Compared {
        .differs(try #require(Difference(picture(), picture((0..<count).map { ($0, 0, red) }))))
    }
    let verdict = try Verdict(
        ["even": off(100), "near": off(103), "far": off(101), "half": off(0, 2), "most": off(0, 3), "over": off(0, 4)],
        list: [Known(story: "half", pixels: 4, why: "why"), Known(story: "most", pixels: 4, why: "why"), Known(story: "over", pixels: 3, why: "why")])
    #expect(verdict.closest == [
        "near: off by up to 3 of 255, 3 allowed",
        "most: 3 of the list's 4 pixels",
        "half: 2 of the list's 4 pixels",
        "far: off by up to 1 of 255, 3 allowed",
        "even: off by up to 0 of 255, 3 allowed",
    ])
}

@Test func anAppThatDrewNothingFailsByName() throws {
    /// White, a status bar with a clock, and something in the middle or not.
    func page(_ middle: UInt8?) -> Picture {
        var rgba = [UInt8](repeating: 255, count: 10 * 20 * 4)
        rgba[(1 * 10 + 2) * 4] = 0
        if let middle { for channel in 0..<3 { rgba[(9 * 10 + 5) * 4 + channel] = middle } }
        return Picture(width: 10, height: 20, rgba: rgba)
    }
    #expect(page(nil).showsNothing && page(230).showsNothing && !page(0).showsNothing)
    let list = [Known(story: "listed", pixels: 1000, why: "why")]
    let verdict = Verdict([
        "both": compared(isomer: page(nil), apple: page(nil)),
        "listed": compared(isomer: page(nil), apple: page(0)),
        "drawn": compared(isomer: page(0), apple: page(0)),
    ], list: list)
    #expect(verdict.faults == [
        "both: not compared: Apple's app shows nothing but one colour",
        "listed: not compared: Isomer's app shows nothing but one colour",
    ])
}

@Test func aPNGIsRead() throws {
    // 2 by 1: red, then half-clear blue.
    let png = "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP4z8Dwn4HhfwMAD3oDfgvLLrEAAAAASUVORK5CYII="
    let bytes = [UInt8](try #require(Data(base64Encoded: png)))
    let read = try #require(Picture(png: bytes))
    #expect(read.width == 2 && read.height == 1 && read.rgba == [255, 0, 0, 255, 0, 0, 255, 128])
    #expect(Picture(png: [1, 2, 3]) == nil)
    #expect(Picture(png: []) == nil)
}

@Test func theListIsRead() throws {
    let list = try knownDifferences("# a comment\n\nshapes.arcs 500 its edges, #2\n  stories 9 a button\n")
    #expect(list == [Known(story: "shapes.arcs", pixels: 500, why: "its edges, #2"), Known(story: "stories", pixels: 9, why: "a button")])
    for bad in ["shapes.arcs 500", "shapes.arcs its edges", "shapes.arcs 0 why", "a 1 why\na 2 why"] {
        #expect(throws: ListError.self) { try knownDifferences(bad) }
    }
}

@Test func theRepositorysListIsRead() throws {
    let file = try #require(ProcessInfo.processInfo.environment["TEST_SRCDIR"]) + "/_main/tools/proof/iphone_parity/differences.txt"
    #expect(try !knownDifferences(String(contentsOfFile: file, encoding: .utf8)).isEmpty)
}

@Test func aStoryIsHeldToItsLine() throws {
    let one = Compared.differs(try #require(Difference(picture(), picture([(0, 0, 0)]))))
    let two = Compared.differs(try #require(Difference(picture(), picture([(0, 0, 0), (1, 0, 0)]))))
    let same = Compared.differs(try #require(Difference(picture(), picture())))
    let list = ["listed", "more", "settled", "elsewhere"].map { Known(story: $0, pixels: 1, why: "why") }
    let verdict = Verdict(["listed": one, "more": two, "settled": same, "new": one, "same": same, "gone": .not("no picture")], list: list)
    #expect(verdict.known.map { $0.prefix(7) } == ["listed:"])
    #expect(verdict.faults.map { $0.prefix { $0 != ":" } } == ["gone", "more", "new"])
    #expect(verdict.settled == ["settled"])
}
