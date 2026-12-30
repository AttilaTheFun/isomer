import Foundation
import StorybookPictures
import Testing

/// A Storybook of two areas, its files as the real one's are written.
@Suite struct StoriesTests {
    private let letters = """
        extension StoryCatalog {
            static let letters = StoryArea(id: "letters", title: "Letters", symbol: "a", stories: [
                Story(
                    "letters.one", "One",
                    summary: "The first."
                ) { One() },
                Story("letters.two-words", "Two words", summary: "The second.") { Two() },
            ])
        }
        // story: letters.one
        // end story
        // story: letters.two-words
        // end story
        """
    private let numbers = """
        static let numbers = StoryArea(id: "numbers", title: "Numbers", symbol: "1", stories: [
            Story(
                "numbers.v2", "Version 2", height: 300, summary: "The third."
            ) { Three() },
        ])
        // story: numbers.v2
        // end story
        """

    private func found(order: String = "numbers, letters", _ change: (String) -> String = { $0 }) throws -> [String] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stories-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("stories"), withIntermediateDirectories: true)
        try "static let areas: [StoryArea] = [\n    \(order),\n]\n".write(to: folder.appendingPathComponent("Story.swift"), atomically: true, encoding: .utf8)
        try change(letters).write(to: folder.appendingPathComponent("stories/Letters.swift"), atomically: true, encoding: .utf8)
        try numbers.write(to: folder.appendingPathComponent("stories/Numbers.swift"), atomically: true, encoding: .utf8)
        return try stories(in: folder.path)
    }

    @Test func everyStoryIsFoundInTheSidebarsOrder() throws {
        #expect(try found() == ["numbers.v2", "letters.one", "letters.two-words"])
    }

    private func refusal(order: String = "numbers, letters", _ change: (String) -> String = { $0 }) -> String? {
        do { _ = try found(order: order, change); return nil } catch { return "\(error)" }
    }

    @Test func aStoryThatWouldBeLeftOutIsAnError() {
        // Its id is not written where the story is made.
        #expect(refusal { $0.replacing("\"letters.one\", \"One\"", with: "firstID, \"One\"") }
            == "2 stories found, and the code of 3 marked: letters.one")
        // Its area is not in the sidebar's list.
        #expect(refusal(order: "letters") == "2 stories found, and the code of 3 marked: numbers.v2")
        // Its code is not marked.
        #expect(refusal { $0.replacing("// story: letters.one\n", with: "") } == "3 stories found, and the code of 2 marked: letters.one")
        #expect(refusal { $0 + "\n// story: letters.one\n" } == "3 stories found, and the code of 4 marked: one is there twice")
    }
}
