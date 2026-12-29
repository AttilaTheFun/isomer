// Shaker on a real iPhone, pictured (project.yml): the installed
// app's shell and its templates under each renderer, upright and on its
// side, and the live site in Mobile Safari, each picture kept in the run's
// .xcresult. Nimbus runs them on its lab iPhone; pick some with
// --only-testing (ShakerPhoneTests/ShakerPhoneTests/testMetalShellPortrait,
// …/testSafariLivingTypographyDefault).
//
// The app was the Playground, and an installed one may still be: either is
// driven, and each setting is given under both names (`settings`).
//
// The app's launch environment does the navigating, so no taps are needed:
// - ISO_SHAKER_RENDERER: the shell's renderer (component or metal);
// - ISO_SHAKER_PROJECT_RENDERER: a run's (component or metal);
// - ISO_SHAKER_TEMPLATE: the project to open, made from that template
//   when the install has none (one installed before it shipped);
// - ISO_SHAKER_RUN_PROJECT: build and run that project at launch.
//
// A run builds on the phone first, so each is pictured at fixed times
// after launch rather than on some text appearing: under MetalRenderer the
// text may reach no accessibility element, and a launch that hangs (as the
// Metal shell's did in 0.58.1) is what the pictures are for.

import XCTest
import UIKit

@MainActor
final class ShakerPhoneTests: XCTestCase {
    private static var installedApp: String?

    /// The installed app: Shaker, or the Playground where only that is (its
    /// name before; XCTest has no question for what is installed, so Shaker
    /// is opened once to see). ISO_SHAKER_TEST_APP names another.
    private func shaker() -> XCUIApplication {
        if Self.installedApp == nil { Self.installedApp = Self.setting("APP") }
        if Self.installedApp == nil {
            let app = XCUIApplication(bundleIdentifier: "com.LoganShire.Shaker")
            let options = XCTExpectedFailure.Options()
            options.isStrict = false
            XCTExpectFailure("Shaker may still be installed as the Playground", options: options) { app.launch() }
            let runs = app.state == .runningForeground
            if runs { app.terminate() }
            Self.installedApp = runs ? "com.LoganShire.Shaker" : "com.LoganShire.Playground"
        }
        return XCUIApplication(bundleIdentifier: Self.installedApp!)
    }

    /// The app's settings under the names Shaker reads and the Playground's.
    private static func settings(_ values: [String: String]) -> [String: String] {
        var all: [String: String] = [:]
        for (name, value) in values {
            all["ISO_SHAKER_" + name] = value
            all["ISO_PLAYGROUND_" + name] = value
        }
        return all
    }

    /// The same in a page's address.
    private static func query(_ values: [String: String]) -> [URLQueryItem] {
        settings(values).sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
    }

    /// These tests' own settings, from the test runner's environment (the
    /// .xctestrun's EnvironmentVariables): ISO_SHAKER_TEST_<name>.
    private static func setting(_ name: String) -> String? {
        ProcessInfo.processInfo.environment["ISO_SHAKER_TEST_" + name]
    }

    /// The live site, or another serving the same pages (an older release's
    /// site served from a lease, say): ISO_SHAKER_TEST_SITE.
    static var site: String {
        Self.setting("SITE") ?? "https://attilathefun.github.io/shaker/app/"
    }
    /// ISO_SHAKER_TEST_REOPEN=1: each Safari case opens its URL a second
    /// time in the same Safari, as a reload does (shaker#117: Safari ended
    /// the page while it built again).
    static var reopen: Bool { Self.setting("REOPEN") == "1" }
    static let projects = ["Living Typography", "Floating Menu", "Counter"]

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Pictures `name` at each of `times`, in seconds since it began.
    private func capture(_ name: String, at times: [Int], keepingAwake app: XCUIApplication? = nil) {
        var elapsed = 0
        for time in times {
            wait(TimeInterval(time - elapsed), keepingAwake: app)
            elapsed = time
            // In front for the picture, the phone unlocked if it locked.
            if let app { front(app) }
            capture("\(name)-\(time)s")
        }
    }

    /// `app` in front, the phone woken and unlocked first when it has locked
    /// (an app can't come to the front then): Home wakes it, a swipe up
    /// from the bottom edge unlocks it (the lab's phone has no passcode).
    private func front(_ app: XCUIApplication) {
        app.activate()
        // Long enough for a slow activation, so Home (which would send an
        // app in front away) is pressed only for a phone that has locked.
        if app.wait(for: .runningForeground, timeout: 8) { return }
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
            .press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
        app.activate()
        if !app.wait(for: .runningForeground, timeout: 5) {
            XCTFail("\(app.description) couldn't be brought to the front (the phone stayed locked?)")
        }
    }

    /// Waits `seconds`; with an `app`, touching its status bar every 8 s
    /// (a scroll to the top, nothing more): a real touch resets the phone's
    /// idle timer, and the lab's phone otherwise darkens and locks within
    /// half a minute, after which SpringBoard refuses URLs.
    private func wait(_ seconds: TimeInterval, keepingAwake app: XCUIApplication?) {
        guard let app else { Thread.sleep(forTimeInterval: seconds); return }
        var left = seconds
        while left > 0 {
            let step = min(8, left)
            Thread.sleep(forTimeInterval: step)
            left -= step
            // The clock's side of the status bar: the middle is the notch.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.02)).tap()
        }
    }

    /// The shell alone, then each project run under each project renderer,
    /// all under the `shell` renderer, held `orientation`.
    private func installed(shell: String, _ orientation: UIDeviceOrientation, named side: String) {
        continueAfterFailure = true
        let app = shaker()
        XCUIDevice.shared.orientation = orientation
        var runs: [(project: String, renderer: String?)] = [("", nil)]
        for project in Self.projects {
            for renderer in ["component", "metal"] { runs.append((project, renderer)) }
        }
        for run in runs {
            app.terminate()
            // The app keeps the screen on while in front (its
            // KEEP_AWAKE setting): the phone's Auto-Lock is a minute.
            var environment = ["RENDERER": shell, "KEEP_AWAKE": "1"]
            if let renderer = run.renderer {
                environment["PROJECT_RENDERER"] = renderer
                environment["TEMPLATE"] = run.project
                environment["RUN_PROJECT"] = run.project
            }
            app.launchEnvironment = Self.settings(environment)
            app.launch()
            let name = run.project.isEmpty
                ? "\(side)-shell-\(shell)"
                : "\(side)-shell-\(shell)-\(run.project.replacingOccurrences(of: " ", with: "-"))-\(run.renderer!)"
            capture(name, at: run.project.isEmpty ? [4] : [8, 20])
            // A launch that hung or crashed is said, and the next one goes on.
            if app.state != .runningForeground {
                XCTFail("\(name): Shaker isn't running (\(app.state.rawValue))")
            }
        }
        app.terminate()
    }

    /// A control: Counter opened, not run (OPEN_PROJECT), under
    /// each shell renderer. In 0.58.1 the Metal shell hung presenting a
    /// project at launch with no build at all.
    func testOpenOnlyCounter() {
        continueAfterFailure = true
        let app = shaker()
        XCUIDevice.shared.orientation = .portrait
        for shell in ["component", "metal"] {
            app.terminate()
            app.launchEnvironment = Self.settings(["RENDERER": shell, "OPEN_PROJECT": "Counter", "KEEP_AWAKE": "1"])
            app.launch()
            capture("portrait-shell-\(shell)-open-Counter", at: [6, 15])
            if app.state != .runningForeground {
                XCTFail("open-only Counter under the \(shell) shell: Shaker isn't running (\(app.state.rawValue))")
            }
        }
        app.terminate()
    }

    /// Exercise the installed app's loopback page, separate from native Run
    /// and from the hosted Shaker in Safari.
    func testCounterOnWeb() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = shaker()
        app.launchEnvironment = Self.settings([
            "RENDERER": "component", "TEMPLATE": "Counter", "OPEN_PROJECT": "Counter", "KEEP_AWAKE": "1",
        ])
        app.launch()
        defer { app.terminate() }
        front(app)
        let run = app.buttons["run-web"].firstMatch
        XCTAssertTrue(run.waitForExistence(timeout: 30))
        capture("counter-project")
        run.tap()
        guard item(app, "Tapped 0 times").waitForExistence(timeout: 120) else {
            capture("counter-web-missing")
            throw ProbeFailure.missing("Tapped 0 times")
        }
        capture("counter-web-before")
        try tap(app, "Tap me")
        XCTAssertTrue(item(app, "Tapped 1 times").waitForExistence(timeout: 10))
        capture("counter-web-after")
    }

    func testSwiftUIShellPortrait() { installed(shell: "component", .portrait, named: "portrait") }
    func testMetalShellPortrait() { installed(shell: "metal", .portrait, named: "portrait") }
    func testSwiftUIShellLandscape() { installed(shell: "component", .landscapeLeft, named: "landscape") }
    func testMetalShellLandscape() { installed(shell: "metal", .landscapeLeft, named: "landscape") }

    /// The live site in Safari: Living Typography and Floating Menu run on
    /// the page's default project renderer (the DOM) and with
    /// ?projectRenderer=webGPU (the DOM again where Safari has no WebGPU),
    /// each a test of its own with Safari started afresh, so one page's
    /// trouble (a web content process Safari ends) can't spill into the next.
    private func safariCase(_ project: String, webGPU: Bool) throws {
        continueAfterFailure = true
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCUIDevice.shared.orientation = .portrait
        var url = URLComponents(string: Self.site)!
        // The template too: a browser whose storage predates it makes the
        // project first.
        url.queryItems = Self.query(["TEMPLATE": project, "RUN_PROJECT": project])
        if webGPU { url.queryItems?.append(URLQueryItem(name: "projectRenderer", value: "webGPU")) }
        // Started afresh (Nimbus refuses any outside launch while a test holds
        // the phone; on its phone a URL opened through the system fails while
        // SpringBoard says it is locked, where XCUIApplication's launch works),
        // in front, then the URL opened in it.
        safari.terminate()
        safari.launch()
        front(safari)
        safari.open(try XCTUnwrap(url.url))
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15), "Safari didn't come up")
        let name = "safari-\(project.replacingOccurrences(of: " ", with: "-"))-\(webGPU ? "webgpu" : "default")"
        let opened = XCTAttachment(string: url.url?.absoluteString ?? "")
        opened.name = name + "-url"
        opened.lifetime = .keepAlways
        add(opened)
        // The page loads its wasm, compiles the project in the browser, then runs it.
        capture(name, at: [5, 15, 30, 50], keepingAwake: safari)
        if Self.reopen {
            front(safari)
            safari.open(try XCTUnwrap(url.url))
            capture(name + "-reopened", at: [5, 15, 30, 50], keepingAwake: safari)
        }
        safari.terminate()
    }

    func testSafariLivingTypographyDefault() throws { try safariCase("Living Typography", webGPU: false) }
    func testSafariLivingTypographyWebGPU() throws { try safariCase("Living Typography", webGPU: true) }
    func testSafariFloatingMenuDefault() throws { try safariCase("Floating Menu", webGPU: false) }
    func testSafariFloatingMenuWebGPU() throws { try safariCase("Floating Menu", webGPU: true) }

    // Scope every query to the web page. "Edit", "Stop" and "Save" can
    // also name Safari controls, particularly during navigation.
    private func item(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.webViews.firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func tap(_ app: XCUIApplication, _ label: String) throws {
        let control = item(app, label)
        guard control.waitForExistence(timeout: 12) else {
            capture("missing-\(label.replacingOccurrences(of: "/", with: ""))")
            throw ProbeFailure.missing(label)
        }
        control.tap()
    }

    private enum ProbeFailure: Error { case missing(String) }

    private func openSite(_ safari: XCUIApplication, _ url: URL) {
        XCUIDevice.shared.orientation = .portrait
        safari.terminate()
        safari.launch()
        front(safari)
        safari.open(url)
        let attachment = XCTAttachment(string: url.absoluteString)
        attachment.name = "site-url"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // A plain visit, without a project name or a run request in the URL.
    // Keep the browser chrome in the picture, including its loading bar.
    func testSafariProjectList() throws {
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        continueAfterFailure = false
        defer { safari.terminate() }
        let url = try XCTUnwrap(URL(string: Self.site))
        XCTAssertNil(url.query)
        openSite(safari, url)
        capture("list", at: [5, 30], keepingAwake: safari)
        try tap(safari, "Counter")
        try tap(safari, "Run")
        try tap(safari, "Tap me")
        XCTAssertTrue(item(safari, "Tapped 1 times").waitForExistence(timeout: 5))
        capture("list-counter-tapped")
    }

    // Give this case a fresh, disposable site on a new port. Never edit
    // projects in the lab phone's live account or clear its browser data.
    func testSafariSaveAndReopen() throws {
        guard Self.setting("DISPOSABLE") == "1",
              let site = Self.setting("SITE"),
              let url = URL(string: site), url.scheme == "http", url.port != nil,
              let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
              !host.isEmpty, host != "attilathefun.github.io", url.query == nil,
              url.user == nil, url.password == nil, url.fragment == nil else {
            throw XCTSkip("Requires a fresh forwarded Shaker origin on the lab LAN")
        }
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        continueAfterFailure = false
        defer { safari.terminate() }
        let marker = String(Int(Date().timeIntervalSince1970)) + "probe"
        for pass in ["first", "reopened"] {
            openSite(safari, url)
            if pass == "first" || !item(safari, "Edit").waitForExistence(timeout: 5) {
                try tap(safari, "Counter")
            } else {
                XCTAssertTrue(item(safari, "Counter").exists, "expected the saved Counter project")
            }
            try tap(safari, "Edit")
            let code = safari.webViews.firstMatch.textViews["Code"].firstMatch
            guard code.waitForExistence(timeout: 8) else { throw ProbeFailure.missing("Code") }
            if pass == "first" {
                code.tap()
                code.typeText(marker)
                XCTAssertTrue((code.value as? String)?.contains(marker) == true)
                try tap(safari, "Save")
                wait(2, keepingAwake: safari)
                XCTAssertFalse(code.exists)
            } else {
                XCTAssertTrue((code.value as? String)?.contains(marker) == true, "saved edit missing after relaunch")
            }
            capture("counter-\(pass)")
        }
    }

    // A single named case per invocation keeps the old timing and reopen
    // cases unchanged. Set ISO_SHAKER_TEST_PROJECT to the template name.
    func testSafariInteraction() throws {
        guard let name = Self.setting("PROJECT") else {
            throw XCTSkip("Set ISO_SHAKER_TEST_PROJECT to a template name")
        }
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        continueAfterFailure = false
        defer { safari.terminate() }
        var url = try XCTUnwrap(URLComponents(string: Self.site))
        url.queryItems = Self.query(["TEMPLATE": name, "RUN_PROJECT": name])
        openSite(safari, try XCTUnwrap(url.url))
        capture("before", at: [5, 30, 50], keepingAwake: safari)
        // 65 seconds from the first picture puts the last in another minute.
        wait(20, keepingAwake: safari)
        front(safari)
        let action: String
        let expected: String
        switch name {
        case "Counter": (action, expected) = ("Tap me", "Tapped 1 times")
        case "Living Typography": (action, expected) = ("Next", "Page 2")
        case "Floating Menu": (action, expected) = ("/compact", "picked=/compact")
        default:
            // Verify that the live page can still leave the running build.
            // This checks the shell. Inspect the before pictures for content.
            (action, expected) = ("Stop", "Run")
        }
        try tap(safari, action)
        XCTAssertTrue(item(safari, expected).waitForExistence(timeout: 6), "Expected \(expected)")
        if action == "Stop" {
            XCTAssertFalse(item(safari, action).exists)
        }
        capture("after-action")
    }
}

// The installed Storybook uses the same signed device runner. On the XS,
// landscape leaves enough room to see the effect but forces the article to
// scroll. The Metal text has no accessibility labels to wait for.
extension ShakerPhoneTests {
    private func storybook(_ story: String? = nil, steps: [Step]? = nil) throws {
        guard ProcessInfo.processInfo.environment["ISO_TEST_STORYBOOK"] == "1" else {
            throw XCTSkip("Set ISO_TEST_STORYBOOK=1 with the Storybook installed")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.LoganShire.Storybook")
        app.terminate()
        XCUIDevice.shared.orientation = story == nil || steps != nil ? .portrait : .landscapeLeft
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        app.launchEnvironment = ["ISO_STORYBOOK_RENDERER": "metal"]
        // Keep the normal captures clear. Enable both flags only for a
        // separate diagnostics pass with the very same gestures.
        if ProcessInfo.processInfo.environment["ISO_TEST_STORYBOOK_HUD"] == "1" {
            app.launchEnvironment["MTL_HUD_ENABLED"] = "1"
            app.launchEnvironment["MTL_HUD_LOG_ENABLED"] = "1"
        }
        if let story { app.launchEnvironment["ISO_STORYBOOK_STORY"] = story }
        app.launch()
        front(app)
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(app.state, .runningForeground)
        guard let story else {
            capture("metal-catalog")
            return
        }

        if let steps { return try perform(steps, in: app) }

        // Keep the full pictures for review, but compare only the middle
        // of the screen so the clock and scroll indicator cannot pass a
        // stalled page. This checks movement, not a frame rate.
        func picture(_ name: String) throws -> Data {
            XCTAssertEqual(app.state, .runningForeground)
            let shot = XCUIScreen.main.screenshot()
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = "\(story)-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
            let pixels = try XCTUnwrap(shot.image.cgImage)
            let rect = CGRect(x: 0, y: 0, width: CGFloat(pixels.width), height: CGFloat(pixels.height))
            let middle = rect.insetBy(dx: rect.width * 0.2, dy: rect.height * 0.2)
            let crop = try XCTUnwrap(pixels.cropping(to: middle.integral))
            return try XCTUnwrap(UIImage(cgImage: crop).pngData())
        }

        var previous = try picture("start")
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.80))
        let high = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
        for pass in 1...2 {
            for down in [false, true] {
                let (from, to) = down ? (high, low) : (low, high)
                for _ in 0..<3 {
                    from.press(forDuration: 0.05, thenDragTo: to,
                               withVelocity: XCUIGestureVelocity(400), thenHoldForDuration: 0.2)
                }
                Thread.sleep(forTimeInterval: 1)
                let page = try picture(down ? "back-\(pass)" : "end-\(pass)")
                XCTAssertFalse(page == previous, "No movement in \(story)")
                previous = page
            }
        }
    }

    // Set ISO_TEST_STORYBOOK=1 and ISO_TEST_STORYBOOK_ID in the runner's
    // EnvironmentVariables, e.g. input.flow. Optional ISO_TEST_STORYBOOK_GESTURES
    // is a JSON array in screen fractions, for example
    // [{"tap":{"x":0.8,"y":0.6}},{"drag":{"x":0.3,"y":0.4,"toX":0.7,"toY":0.4}}].
    // Capture before and after each step. Verify the story and its response
    // in those pictures, since the drawn surface has no queryable labels.
    private enum Step: Decodable {
        case tap(x: Double, y: Double)
        case hold(x: Double, y: Double, seconds: Double)
        case drag(x: Double, y: Double, toX: Double, toY: Double, hold: Double?)
        case type(text: String)
        case wait(seconds: Double)
    }

    func testStorybookMetalStory() throws {
        let env = ProcessInfo.processInfo.environment
        guard let id = env["ISO_TEST_STORYBOOK_ID"], !id.isEmpty else {
            throw XCTSkip("Set ISO_TEST_STORYBOOK_ID to a story's catalogue ID")
        }
        let script = env["ISO_TEST_STORYBOOK_GESTURES"] ?? "[]"
        let steps = try JSONDecoder().decode([Step].self, from: Data(script.utf8))
        try storybook(id, steps: steps)
    }

    private func perform(_ steps: [Step], in app: XCUIApplication) throws {
        func point(_ x: Double, _ y: Double) throws -> XCUICoordinate {
            guard (0...1).contains(x), (0...1).contains(y) else { throw ScriptError.outsideScreen }
            return app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
        }
        func duration(_ s: Double) throws -> Double {
            guard (0...30).contains(s) else { throw ScriptError.invalidDuration }
            return s
        }
        capture("story-start")
        for (index, step) in steps.enumerated() {
            XCTAssertEqual(app.state, .runningForeground)
            switch step {
            case let .tap(x, y):
                try point(x, y).tap()
            case let .hold(x, y, seconds):
                try point(x, y).press(forDuration: duration(seconds))
            case let .drag(x, y, toX, toY, hold):
                try point(x, y).press(forDuration: duration(hold ?? 0.05), thenDragTo: point(toX, toY),
                                      withVelocity: XCUIGestureVelocity(300), thenHoldForDuration: 0.2)
            case let .type(text):
                app.typeText(text)
            case let .wait(seconds):
                Thread.sleep(forTimeInterval: try duration(seconds))
            }
            Thread.sleep(forTimeInterval: 0.8)
            capture("story-step-\(index + 1)")
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    private enum ScriptError: Error { case outsideScreen, invalidDuration }

    func testStorybookMetalLaunch() throws { try storybook() }
    func testStorybookMetalMaterials() throws { try storybook("shapes.materials") }
    func testStorybookMetalEffects() throws { try storybook("shapes.effects") }
    func testStorybookMetalControl() throws { try storybook("state.observable") }
}
