import StorybookPictures
import Testing

@Suite struct PictureChangesTests {
    let main = PictureSet(stories: ["a.one", "b.two", "c.spin"], unsettled: ["c.spin"])

    @Test func theSameSetsDoNotDiffer() {
        #expect(pictureChanges(from: main, to: main, changed: []) == [])
    }

    @Test func aChangedPictureIsOne() {
        #expect(pictureChanges(from: main, to: main, changed: ["b.two"]) == [.init(.changed, "b.two")])
    }

    @Test func whatIsNewOrGoneCountsSettledOrNot() {
        let now = PictureSet(stories: ["a.one", "d.new", "e.spin"], unsettled: ["e.spin"])
        #expect(pictureChanges(from: main, to: now, changed: []) == [
            .init(.gone, "b.two"), .init(.gone, "c.spin"), .init(.new, "d.new"), .init(.new, "e.spin"),
        ])
    }

    @Test func aStoryThatStopsSettlingIsOne() {
        let now = PictureSet(stories: main.stories, unsettled: ["b.two", "c.spin"])
        #expect(pictureChanges(from: main, to: now, changed: []) == [.init(.unsettled, "b.two")])
        // One that settles now has main's picture to compare with, whatever it shows.
        #expect(pictureChanges(from: main, to: PictureSet(stories: main.stories, unsettled: []), changed: []) == [])
        // Main's set from before it said which never settled.
        #expect(pictureChanges(from: PictureSet(stories: main.stories, unsettled: nil), to: now, changed: []) == [])
    }

    @Test func theListIsReadLineByLine() throws {
        let text = "# The tab bar moved.\nchanged a.one\r\n\n  new  d.new  # its first picture\ngone b.two\nunsettled c.spin\n"
        #expect(try expectedChanges(text) == [
            .init(.changed, "a.one"), .init(.new, "d.new"), .init(.gone, "b.two"), .init(.unsettled, "c.spin"),
        ])
        #expect(try expectedChanges("") == [])
        let changes = pictureChanges(from: main, to: PictureSet(stories: ["a.one", "d.new"], unsettled: []), changed: ["a.one"])
        #expect(try expectedChanges(changes.sorted().map(\.description).joined(separator: "\n")) == changes)
    }

    @Test(arguments: ["a.one", "moved a.one", "changed", "changed a.one b.two", "changed a.one\nchanged a.one"])
    func aListThatSaysNothingClearIsAnError(_ text: String) {
        #expect(throws: ExpectedChangesError.self) { try expectedChanges(text) }
    }

    @Test func aDiffWithoutANumberIsNone() {
        #expect(differingPixels("ok pixels=12 of 100") == 12)
        #expect(differingPixels("ok pixels=0") == 0)
        #expect(differingPixels("") == nil)
        #expect(differingPixels("error no such file") == nil)
        #expect(differingPixels("error at pixels=3") == nil)
        #expect(differingPixels("ok pixels=") == nil)
    }
}
