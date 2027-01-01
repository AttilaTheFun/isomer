// The Storybook's layout as the headless head lays it out (its
// IsomerLayoutServer: HeadlessApp.layout()), where each view stands in the
// window. Headless alone: a headful app's driver stays frameless, and its
// layout is its platform's. And every story opened, each in an app of its own,
// which takes too long headful.

import Dispatch
import Foundation
import IsomerHeadless
import Synchronization
import Testing

@Suite(.serialized)
struct StorybookLayoutTests {
    private func launch(story: String? = nil, width: Int = 390) throws -> HeadlessApp {
        let environment = ProcessInfo.processInfo.environment
        let root = "\(environment["TEST_SRCDIR"] ?? "")/\(environment["TEST_WORKSPACE"] ?? "_main")"
        return try HeadlessApp(
            executable: "\(root)/isomer/headless/storybook_headless_application/storybook_headless_application",
            environment: ["ISO_HEADLESS_WIDTH": String(width)].merging(story.map { ["ISO_STORYBOOK_STORY": $0] } ?? [:]) { $1 })
    }

    /// Every story the app lists opens and shows its title, on a phone's width
    /// and a desktop's. The list is the app's own: a new story is in it.
    @Test(arguments: [390, 1280]) func everyStoryOpens(width: Int) throws {
        let list = try launch()
        let stories = try list.screen().elements.compactMap { element in
            element.id.flatMap { $0.hasPrefix("story-") ? (id: String($0.dropFirst(6)), title: element.label) : nil }
        }
        list.quit()
        #expect(stories.contains { $0.id == "controls.datestyle" })
        let failed = Mutex<[String]>([])
        DispatchQueue.concurrentPerform(iterations: stories.count) { index in
            let (id, title) = stories[index]
            do {
                let app = try launch(story: id, width: width)
                defer { app.quit() }
                let screen = try app.screen()
                // A phone shows the story alone; beside the list its title is there twice.
                if screen.texts.filter({ $0 == title }).count < (width < 600 ? 1 : 2) {
                    failed.withLock { $0.append("\(id): no title") }
                }
            } catch {
                failed.withLock { $0.append("\(id): \(error)") }
            }
        }
        #expect(failed.withLock { $0.sorted() } == [])
    }

    /// The month of a `.graphical` date picker: its days are buttons.
    @Test func aDayIsPickedInTheMonth() throws {
        let app = try launch(story: "controls.datestyle")
        defer { app.quit() }
        #expect(try app.screen().elements.filter { $0.label.contains(", November ") }.count == 30)
        _ = try app.tap("Next Month")
        _ = try app.tap("Thu, December 3")
        #expect(try app.screen().texts.contains("December 2026"))
    }

    @Test func viewsStandInTheWindow() throws {
        let app = try launch(story: "state.observableobject")
        defer { app.quit() }
        _ = try app.wait(for: "Taps: 0")
        let layout = try app.layout()
        #expect(layout.width == 390 && layout.height == 844)
        let tap = try #require(layout.frame(of: "Tap", kind: "button"))
        let count = try #require(layout.frame(of: "Taps: 0", kind: "text"))
        let title = try #require(layout.item("Title", kind: "textField"))
        // Each has a size and lies within the window's width.
        for frame in [tap, count, title.frame] {
            #expect(frame.width > 0 && frame.height > 0)
            #expect(frame.minX >= 0 && frame.maxX <= layout.width)
        }
        // The story's order: the count, its field, then its buttons.
        #expect(count.maxY <= title.frame.minY)
        #expect(title.frame.maxY <= tap.minY)
        // The layout follows the app: tapped, the count reads on.
        _ = try app.tap("Tap")
        _ = try app.wait(for: "Taps: 1")
        #expect(try app.layout().frame(of: "Taps: 1", kind: "text") != nil)
    }

    @Test func aSheetIsALayerAbove() throws {
        let app = try launch(story: "presentation.sheet")
        defer { app.quit() }
        _ = try app.tap("Show sheet")
        let layout = try app.layout()
        let done = try #require(layout.item("Done", kind: "button"))
        #expect(done.layer >= 1)
        #expect(done.frame.width > 0 && done.frame.maxY <= layout.height)
    }
}
