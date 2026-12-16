// The cross-framework benchmark on the iPhone (benchmarks/README.md): the
// same scenarios as Android's, driven by XCUITest against whichever app
// BENCH_BUNDLE_ID names, every number read from the bench host's results
// (its "bench-results" label) except scrolling's, which is XCTHitchMetric's.
// Each test prints `BENCH <name> <json>` for the runner (//tools/bench).

import XCTest

final class BenchUITests: XCTestCase {
    private var bundle: String { ProcessInfo.processInfo.environment["BENCH_BUNDLE_ID"] ?? "" }

    private func application() -> XCUIApplication { XCUIApplication(bundleIdentifier: bundle) }

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: The bench host's results

    private func results(_ app: XCUIApplication) -> [String: Any] {
        let label = app.staticTexts["bench-results"]
        guard label.waitForExistence(timeout: 15), let value = label.value as? String,
              let object = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any]
        else { return [:] }
        return object
    }

    private func values(_ app: XCUIApplication, _ kind: String, count: Int, timeout: TimeInterval = 10) -> [Double] {
        let deadline = Date().addingTimeInterval(timeout)
        var found: [Double] = []
        repeat {
            found = results(app)[kind] as? [Double] ?? []
            if found.count >= count { break }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date() < deadline
        return found
    }

    /// The search field: a text field where the framework exposes one, else
    /// whatever carries its "search" identifier (Compose's own text input).
    /// Typing goes to the app, which hands it to the field the tap focused.
    private func searchField(_ app: XCUIApplication) -> XCUIElement {
        let field = app.textFields.firstMatch
        return field.waitForExistence(timeout: 5) ? field : app.descendants(matching: .any)["search"].firstMatch
    }

    private func launched() -> XCUIApplication {
        let app = application()
        app.terminate()
        app.launch()
        XCTAssertTrue(results(app)["ready"] as? Bool ?? false, "the app's first content came up")
        return app
    }

    private func report(_ name: String, _ value: Any) {
        let data = (try? JSONSerialization.data(withJSONObject: value)) ?? Data("null".utf8)
        print("BENCH \(name) \(String(decoding: data, as: UTF8.self))")
    }

    // MARK: The scenarios

    /// Cold starts: process start → the first frame after the app's content.
    func testStartup() {
        var times: [Double] = []
        for _ in 0..<10 {
            let app = launched()
            times += values(app, "startup", count: 1)
            app.terminate()
            Thread.sleep(forTimeInterval: 1)
        }
        report("startup", times)
    }

    /// The counter's button, 20 times.
    func testTap() {
        let app = launched()
        // Whatever each framework exposes it as (a button, or the label of a
        // view that takes taps), found by what it says.
        let button = app.descendants(matching: .any)["Tap me"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        for _ in 0..<20 {
            button.tap()
            Thread.sleep(forTimeInterval: 0.5)
        }
        report("tap", values(app, "tap", count: 20))
    }

    /// A contact opened and closed, 10 times.
    func testNavigation() {
        let app = launched()
        let search = searchField(app)
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        // The first row: just below the search field, whatever each
        // framework's row height.
        let field = search.frame
        let row = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: field.midX, dy: field.maxY + 40))
        for _ in 0..<10 {
            row.tap()
            Thread.sleep(forTimeInterval: 1.2)
            // Back: the navigation bar's back button, else the page's own
            // Back (a framework that draws its own bar), else the edge swipe.
            let back = app.navigationBars.buttons.firstMatch
            let ownBack = app.descendants(matching: .any)["Back"].firstMatch
            if back.exists { back.tap() } else if ownBack.exists { ownBack.tap() } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)))
            }
            Thread.sleep(forTimeInterval: 1.2)
        }
        report("open", values(app, "open", count: 10))
        report("back", values(app, "back", count: 10))
    }

    /// Queries typed a key at a time.
    func testSearch() {
        let app = launched()
        let search = searchField(app)
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        // The field takes focus as the framework handles the tap.
        Thread.sleep(forTimeInterval: 1)
        var typed = 0
        for query in ["ma", "lee", "sar"] {
            for character in query {
                app.typeText(String(character))
                typed += 1
                Thread.sleep(forTimeInterval: 0.6)
            }
            for _ in query {
                app.typeText(XCUIKeyboardKey.delete.rawValue)
                Thread.sleep(forTimeInterval: 0.6)
            }
        }
        report("search", values(app, "search", count: typed * 2, timeout: 15))
    }

    /// The list flung 10 times, under XCTHitchMetric (iOS 26 and later).
    /// Before iOS 26 (the iPhone XS's iOS 18) the nearest is UIKit's
    /// scrolling signposts, which only a UIScrollView sends: Flutter, which
    /// scrolls in its own view, reports nothing there.
    func testScroll() {
        let app = launched()
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        let metric: XCTMetric
        if #available(iOS 26.0, *) {
            metric = XCTHitchMetric(application: app)
        } else {
            metric = XCTOSSignpostMetric.scrollingAndDecelerationMetric
        }
        measure(metrics: [metric], options: options) {
            for index in 0..<10 {
                if index % 2 == 0 { app.swipeUp(velocity: .fast) } else { app.swipeDown(velocity: .fast) }
            }
        }
    }

    // MARK: The drag repro (drag_cards)

    /// The cards dragged across the middle of the screen 20 times, back and
    /// forth (a page each way): the app's bench host records each drag's
    /// frames and CPU time (dragFrame, dragMainCPU, dragProcessCPU, and
    /// the app's own counters as drag.<name>); all of its results are
    /// reported.
    func testDrag() {
        let app = application()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["bench-results"].waitForExistence(timeout: 30), "the bench host's results")
        Thread.sleep(forTimeInterval: 1)
        dragCards(app, count: 20)
        Thread.sleep(forTimeInterval: 1)
        report("drag", results(app))
    }

    /// The same drags under XCTHitchMetric (iOS 26 and later), where the
    /// platform measures them.
    func testDragHitches() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("XCTHitchMetric is iOS 26's") }
        let app = application()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["bench-results"].waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 1)
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(metrics: [XCTHitchMetric(application: app)], options: options) {
            dragCards(app, count: 6)
        }
    }

    /// Drags from one side of the screen to the other at 400 points a
    /// second, alternating, with time for the page to settle between them.
    private func dragCards(_ app: XCUIApplication, count: Int) {
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        for index in 0..<count {
            let (from, to) = index % 2 == 0 ? (right, left) : (left, right)
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: XCUIGestureVelocity(400), thenHoldForDuration: 0.05)
            Thread.sleep(forTimeInterval: 0.6)
        }
    }
}
