// How a run's pictures differ from main's, and whether that is what the pull
// request says (--expected-changes).

/// A run's pictures, by story: which it took, and which of them are of a story
/// that never settled (its picture is the clock's, so it isn't compared).
package struct PictureSet: Equatable {
    package var stories: Set<String>
    /// Nil for a set that doesn't say (no unsettled.txt beside it).
    package var unsettled: Set<String>?

    package init(stories: Set<String>, unsettled: Set<String>?) {
        self.stories = stories
        self.unsettled = unsettled
    }
}

package struct PictureChange: Hashable, Comparable, CustomStringConvertible {
    package enum Kind: String, CaseIterable {
        /// Settled, and drawn otherwise than main's.
        case changed
        /// Main's set has none of it.
        case new
        /// In main's set, and not a story any more.
        case gone
        /// Settled in main's set and not now, so it can't be compared.
        case unsettled
    }

    package let kind: Kind
    package let story: String

    package init(_ kind: Kind, _ story: String) {
        self.kind = kind
        self.story = story
    }

    package var description: String { "\(kind.rawValue) \(story)" }

    package static func < (a: Self, b: Self) -> Bool {
        a.story == b.story ? a.kind.rawValue < b.kind.rawValue : a.story < b.story
    }
}

/// Every difference between main's set and this run's. `changed`: the stories
/// whose pictures were compared and differ. What is new or gone is told from
/// all the stories of both, settled or not.
package func pictureChanges(from main: PictureSet, to now: PictureSet, changed: Set<String>) -> Set<PictureChange> {
    var changes = Set(changed.map { PictureChange(.changed, $0) })
    changes.formUnion(now.stories.subtracting(main.stories).map { PictureChange(.new, $0) })
    changes.formUnion(main.stories.subtracting(now.stories).map { PictureChange(.gone, $0) })
    if let before = main.unsettled, let after = now.unsettled {
        changes.formUnion(after.subtracting(before).intersection(main.stories).map { PictureChange(.unsettled, $0) })
    }
    return changes
}

package struct ExpectedChangesError: Error, Equatable, CustomStringConvertible {
    package let description: String
}

/// What a run's changes are, held against the pull request's list.
package enum ListVerdict: Equatable {
    case asListed
    /// Not every story has a picture here, or there are none of main's: what
    /// was found would say too little of what changed.
    case unchecked
    case differs(unexpected: Set<PictureChange>, notFound: Set<PictureChange>)
}

/// `stories`: all that should be pictured; `pictured`: those that were.
package func verdict(on changes: Set<PictureChange>, listed: Set<PictureChange>, stories: Set<String>, pictured: Set<String>) -> ListVerdict {
    guard pictured == stories else { return .unchecked }
    if changes == listed { return .asListed }
    return .differs(unexpected: changes.subtracting(listed), notFound: listed.subtracting(changes))
}

/// The list a pull request gives: "<kind> <story>" a line; blank lines and
/// what follows a # don't count.
package func expectedChanges(_ text: String) throws -> Set<PictureChange> {
    var changes: Set<PictureChange> = []
    for (index, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
        let words = line.prefix { $0 != "#" }.split(whereSeparator: \.isWhitespace)
        if words.isEmpty { continue }
        guard words.count == 2, let kind = PictureChange.Kind(rawValue: String(words[0])) else {
            let kinds = PictureChange.Kind.allCases.map(\.rawValue).joined(separator: ", ")
            throw ExpectedChangesError(description: "expected changes, line \(index + 1): \"\(line)\" is not a kind (\(kinds)) and a story")
        }
        guard changes.insert(PictureChange(kind, String(words[1]))).inserted else {
            throw ExpectedChangesError(description: "expected changes, line \(index + 1): \"\(line)\" is there twice")
        }
    }
    return changes
}

/// The number of differing pixels in apksim's answer to "diff", or nil when it
/// gave none: the pictures weren't compared, whatever the pull request says.
package func differingPixels(_ answer: String) -> Int? {
    answer.hasPrefix("error") ? nil : answer.firstMatch(of: #/\bpixels=(\d+)\b/#).flatMap { Int($0.1) }
}
