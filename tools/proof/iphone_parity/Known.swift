/// A story known to differ from Apple's, a line of differences.txt:
/// `<story> <pixels> <why>`.
package struct Known: Equatable {
    package let story: String
    /// No more pixels than these may differ.
    package let pixels: Int
    package let why: String

    package init(story: String, pixels: Int, why: String) {
        (self.story, self.pixels, self.why) = (story, pixels, why)
    }
}

package struct ListError: Error, Equatable, CustomStringConvertible {
    package let description: String
}

/// The list, a line each; a line that starts with # and an empty one don't count.
package func knownDifferences(_ text: String) throws -> [Known] {
    var known: [Known] = []
    for (index, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
        guard let first = line.first(where: { !$0.isWhitespace }), first != "#" else { continue }
        let words = line.split(maxSplits: 2, whereSeparator: \.isWhitespace)
        guard words.count == 3, let pixels = Int(words[1]), pixels > 0 else {
            throw ListError(description: "line \(index + 1): \"\(line)\" is not a story, a number of pixels and why it differs")
        }
        guard !known.contains(where: { $0.story == words[0] }) else {
            throw ListError(description: "line \(index + 1): \(words[0]) is there twice")
        }
        known.append(Known(story: String(words[0]), pixels: pixels, why: String(words[2])))
    }
    return known
}

/// What came of a story's two pictures.
package enum Compared: Equatable {
    case differs(Difference)
    /// Apple's picture isn't there, or can't be read, or has another size.
    case not(String)
}

/// A story's picture on Isomer's frameworks held to Apple's. Two that show
/// nothing are alike, so that is asked first.
package func compared(isomer: Picture, apple: Picture) -> Compared {
    if apple.showsNothing { return .not("Apple's app shows nothing but one colour") }
    if isomer.showsNothing { return .not("Isomer's app shows nothing but one colour") }
    guard let difference = Difference(apple, isomer) else {
        return .not("\(isomer.width) by \(isomer.height) pixels, Apple's \(apple.width) by \(apple.height)")
    }
    return .differs(difference)
}

/// A proof's stories held to the list.
package struct Verdict: Equatable {
    /// What fails the proof, a line each.
    package var faults: [String] = []
    /// What differs as the list says, a line each.
    package var known: [String] = []
    /// Lines of the list to take out: their stories are Apple's now.
    package var settled: [String] = []
    /// The stories that pass, the closest to failing first, a line each.
    package var closest: [String] = []

    package init(_ stories: [String: Compared], list: [Known]) {
        // How much of what it may differ a story does: its pixels of the
        // list's, or, for one that isn't listed, its levels of the tolerance.
        var used: [(share: Double, line: String)] = []
        for (story, compared) in stories.sorted(by: { $0.key < $1.key }) {
            let listed = list.first { $0.story == story }
            switch compared {
            case .not(let why):
                faults.append("\(story): not compared: \(why)")
            case .differs(let difference) where difference.pixels == 0:
                if listed != nil { settled.append(story) }
                used.append((Double(difference.most) / Double(Difference.tolerance),
                             "\(story): off by up to \(difference.most) of 255, \(Difference.tolerance) allowed"))
            case .differs(let difference):
                guard let listed else {
                    faults.append("\(story): \(difference)")
                    continue
                }
                if difference.pixels > listed.pixels {
                    faults.append("\(story): \(difference); the list allows \(listed.pixels) (\(listed.why))")
                } else {
                    known.append("\(story): \(difference) (\(listed.why))")
                    used.append((Double(difference.pixels) / Double(listed.pixels),
                                 "\(story): \(difference.pixels) of the list's \(listed.pixels) pixels"))
                }
            }
        }
        closest = used.enumerated().sorted { ($1.element.share, $0.offset) < ($0.element.share, $1.offset) }.map(\.element.line)
    }
}
