// The cross-framework benchmark on the iPhone (benchmarks/README.md): the
// same scenarios as Android's, driven by XCUITest against whichever app
// BENCH_BUNDLE_ID names, every number read from the bench host's results
// (its "bench-results" label). Each test prints `BENCH <name> <json>` for
// the runner (//tools/bench).
//
// Interactions go one at a time, at points found once (a coordinate tap
// queries no element), with 2.5 s after each: the host's work and quiet
// windows end 2 s after the app's report, and nothing else is asked of
// the app until then. The first `warmups` of each kind are discarded.

import XCTest

// The iPhone XS can capture 1124 × 2436 pixels for a 375 × 812 point
// window. Inferring scale from the cropped width magnifies a one-pixel
// difference into more than two pixels on the longer axis.
private func counterViewport(width: Double, height: Double, pixelsWide: Int, pixelsHigh: Int) -> [Double] {
    guard width > 0, height > 0, pixelsWide > 0, pixelsHigh > 0 else { return [] }
    let scale = Double(pixelsWide) / width
    for candidate in [scale.rounded(), scale] where candidate > 0 {
        if abs(Double(pixelsWide) - width * candidate) <= 1,
           abs(Double(pixelsHigh) - height * candidate) <= 1 {
            return [width, height, candidate]
        }
    }
    return []
}

final class CounterViewportTests: XCTestCase {
    func testCapturedDimensions() {
        // The physical XS frame, a full frame, and one pixel off either axis.
        for (w, h) in [(1124, 2436), (1125, 2436), (1126, 2435)] {
            XCTAssertEqual(counterViewport(width: 375, height: 812, pixelsWide: w, pixelsHigh: h),
                           [375, 812, 3])
        }
        for (w, h) in [(1123, 2436), (1125, 2438), (0, 0)] {
            XCTAssertTrue(counterViewport(width: 375, height: 812, pixelsWide: w, pixelsHigh: h).isEmpty)
        }
        XCTAssertEqual(counterViewport(width: 400, height: 800, pixelsWide: 1000, pixelsHigh: 2000),
                       [400, 800, 2.5])
    }
}

final class BenchUITests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private var bundle: String { environment["BENCH_BUNDLE_ID"] ?? "" }
    /// Measured interactions of each kind, after the warm-ups.
    private var runs: Int { environment["BENCH_RUNS"].flatMap(Int.init) ?? 30 }
    private var warmups: Int { environment["BENCH_WARMUPS"].flatMap(Int.init) ?? 3 }
    private var startups: Int { environment["BENCH_STARTUPS"].flatMap(Int.init) ?? 10 }
    /// After each interaction: past the host's quiet window (2 s after the report).
    private let settle: TimeInterval = 2.5

    private var rendererCounter: Bool {
        guard bundle.contains(".tapcounter."), let name = bundle.split(separator: ".").last else { return false }
        return name == "isomer" || name == "metalrenderer" || name == "directmetal"
    }

    private func application() -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: bundle)
        if bundle.contains(".tapcounter.") {
            app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        }
        return app
    }

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: The bench host's results

    private func label(_ app: XCUIApplication) -> XCUIElement { app.staticTexts["bench-results"] }

    private func results(_ app: XCUIApplication) -> [String: Any] {
        let label = label(app)
        guard label.waitForExistence(timeout: 15), let value = label.value as? String,
              let object = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any]
        else { return [:] }
        return object
    }

    /// The results once the host has finished `count` interactions of
    /// `kind`: a predicate expectation on the label's value (its
    /// `"count.<kind>":<n>`), which XCTest evaluates on the element's
    /// snapshots as it waits, then one read.
    private func results(_ app: XCUIApplication, after count: Int, of kind: String, timeout: TimeInterval = 20) -> [String: Any] {
        let marker = "\"count.\(kind)\":\(count)"
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", marker), object: label(app))
        if XCTWaiter().wait(for: [expectation], timeout: timeout) != .completed {
            print("BENCH note: \(kind) had not reached \(count) after \(timeout) s")
        }
        return results(app)
    }

    /// An interaction's latencies, works and quiet rates, without the warm-ups.
    private func reportInteraction(_ object: [String: Any], _ kind: String) {
        for part in ["latency", "work", "idle"] {
            report("\(kind).\(part)", Array((object["\(kind).\(part)"] as? [Double] ?? []).dropFirst(warmups)))
        }
        report("refresh", object["refresh"] as? [Double] ?? [])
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
        Thread.sleep(forTimeInterval: 1.5)
        return app
    }

    /// A point of the app's, from its top left: a tap there resolves no
    /// element (only the app's own).
    private func point(_ app: XCUIApplication, _ frame: CGRect) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY))
    }

    private func report(_ name: String, _ value: Any) {
        let data = (try? JSONSerialization.data(withJSONObject: value)) ?? Data("null".utf8)
        print("BENCH \(name) \(String(decoding: data, as: UTF8.self))")
    }

    // MARK: The scenarios

    /// Cold starts: process start → the first frame after the app's content.
    func testStartup() {
        var times: [Double] = []
        for _ in 0..<startups {
            let app = application()
            app.terminate()
            app.launch()
            let object = results(app)
            let launch = object["startup"] as? [Double] ?? []
            if rendererCounter {
                XCTAssertEqual(launch.count, 1, "Expected one startup sample per counter launch")
            }
            times += launch
            app.terminate()
            Thread.sleep(forTimeInterval: 1)
        }
        report("startup", times)
    }

    /// The counter's button.
    func testTap() {
        let app = launched()
        // Whatever each framework exposes it as (a button, or the label of a
        // view that takes taps), found by what it says.
        let button = app.descendants(matching: .any)["Tap me"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        let target = point(app, button.frame)
        // Capture only outside the timed interactions. Keep both fixtures
        // with the run so a missed or stale count is visible in the report.
        func capture(_ count: Int) -> [Double] {
            let shot = app.screenshot()
            let image = XCTAttachment(screenshot: shot)
            image.name = "\(bundle)-count-\(count)"
            image.lifetime = .keepAlways
            add(image)
            let frame = app.frame
            // The screenshot can be decoded as a 1x UIImage even when the
            // display uses several physical pixels per point.
            let width = Double(frame.width), height = Double(frame.height)
            let pixels = shot.image.cgImage
            let w = pixels?.width ?? 0, h = pixels?.height ?? 0
            let viewport = counterViewport(width: width, height: height, pixelsWide: w, pixelsHigh: h)
            if viewport.isEmpty && rendererCounter {
                let scale = width > 0 ? Double(w) / width : 0
                XCTFail("Counter capture at count \(count) measured \(width) × \(height) pt, "
                        + "\(w) × \(h) px, candidate scales \(scale.rounded()) and \(scale)")
            }
            return viewport
        }
        let viewport = capture(0)
        for _ in 0..<(warmups + runs) {
            target.tap()
            Thread.sleep(forTimeInterval: settle)
        }
        let expected = warmups + runs
        let samples = results(app, after: expected, of: "tap")
        let completed = samples["count.tap"] as? Int ?? 0
        let finalViewport = capture(completed)
        if rendererCounter {
            let metalClock = samples["metalClock"] as? [Double] ?? []
            report("metalClock", metalClock)
            if bundle.hasSuffix(".metalrenderer") || bundle.hasSuffix(".directmetal") {
                guard metalClock == [1] else {
                    XCTFail("Expected a drawable presentation clock for \(bundle)")
                    return
                }
            }
            XCTAssertEqual(finalViewport, viewport, "Counter viewport changed during the run")
            // BenchHost appends work even if no presentation was observed.
            // Dropping warmups from a shorter latency array shifts the sample.
            XCTAssertEqual(completed, expected, "Missing counter reports")
            for metric in ["latency", "work", "idle"] {
                let values = samples["tap.\(metric)"] as? [Double] ?? []
                XCTAssertEqual(values.count, expected, "Incomplete tap.\(metric) before removing warmups")
            }
        }
        // Bind the two screenshots to the tested app, even if the result
        // archive is later renamed for a different comparison round.
        if finalViewport == viewport {
            report("viewport.\(bundle)", viewport)
        }
        reportInteraction(samples, "tap")
    }

    /// A contact opened and closed.
    func testNavigation() {
        let app = launched()
        let search = searchField(app)
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        // The first row: just below the search field, whatever each
        // framework's row height.
        let field = search.frame
        let row = point(app, CGRect(x: field.midX, y: field.maxY + 40, width: 0, height: 0))
        // Back, found once on the first details: the navigation bar's back
        // button, else the page's own Back (a framework that draws its own
        // bar), else the edge swipe.
        var back: (() -> Void)?
        for _ in 0..<(warmups + runs) {
            row.tap()
            Thread.sleep(forTimeInterval: settle)
            if back == nil {
                let bar = app.navigationBars.buttons.firstMatch
                let own = app.descendants(matching: .any)["Back"].firstMatch
                if bar.exists {
                    let target = point(app, bar.frame)
                    back = { target.tap() }
                } else if own.exists {
                    let target = point(app, own.frame)
                    back = { target.tap() }
                } else {
                    let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
                    let across = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
                    back = { edge.press(forDuration: 0.05, thenDragTo: across) }
                }
            }
            back?()
            Thread.sleep(forTimeInterval: settle)
        }
        let object = results(app, after: warmups + runs, of: "back")
        reportInteraction(object, "open")
        reportInteraction(object, "back")
    }

    /// Queries typed a key at a time, then deleted, a search each, over the
    /// queries again until there are enough.
    func testSearch() {
        let app = launched()
        let search = searchField(app)
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        // The field takes focus as the framework handles the tap.
        Thread.sleep(forTimeInterval: settle)
        let keys = ["ma", "lee", "sar"].flatMap { query in
            query.map(String.init) + Array(repeating: XCUIKeyboardKey.delete.rawValue, count: query.count)
        }
        for index in 0..<(warmups + runs) {
            app.typeText(keys[index % keys.count])
            Thread.sleep(forTimeInterval: settle)
        }
        reportInteraction(results(app, after: warmups + runs, of: "search"), "search")
    }

    /// The list flung 10 times, up and down: the bench host's frames over
    /// each fling (from its touch to 1.5 s after it lifts), and the share of
    /// their intervals over 1.5 refreshes, as Android's SurfaceFlinger share.
    func testScroll() {
        let app = launched()
        let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        let high = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        for index in 0..<10 {
            let (from, to) = index % 2 == 0 ? (low, high) : (high, low)
            from.press(forDuration: 0.01, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
            Thread.sleep(forTimeInterval: 2.5)
        }
        let object = results(app)
        let intervals = object["scroll.intervals"] as? [Double] ?? []
        let refresh = (object["refresh"] as? [Double])?.first ?? 1000.0 / 60
        let janky = intervals.filter { $0 > refresh * 1.5 }.count
        report("scrollJank", [intervals.isEmpty ? 0 : Double(janky) / Double(intervals.count)])
        report("scrollFrames", [Double(intervals.count)])
        report("refresh", [refresh])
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
