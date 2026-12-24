// Run from examples/ on a clean iPad Pro 13-inch (M5) simulator on iOS 27.2.
// Give all launches the same device, viewport, clock and locale. The split
// test uses light appearance. The two visual fixtures also run in dark.
//
//   xcrun simctl bootstatus "$UDID" -b
//   xcrun simctl status_bar "$UDID" override --time 9:41 --dataNetwork wifi \
//     --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 \
//     --operatorName "" --batteryState charged --batteryLevel 100
//   bazel test //isomer/headless/storybook_headless_application:storybook_ipad_replay \
//     --ios_multi_cpus=sim_arm64 --spawn_strategy=local --nocache_test_results \
//     --test_env=ISOMER_SIMULATOR="$UDID" --test_timeout=900
//
// testCatalogue checks four stories by default. To replay a subset, add
//   --test_env=ISOMER_REPLAY_STORIES=images.assets:controls.toggle
// Use "all" with --test_timeout=7200 for the entire catalogue. To run
// just this part add --test_filter=StorybookReplayTests.StorybookReplay/testCatalogue
//
// The test outputs contain tests.xcresult. Review paired attachments by
// renderer, appearance and story before accepting any visual differences.

import UIKit
import XCTest

// Compare frames within one renderer. Native SwiftUI and the Metal host
// may give rows different metrics. Paired attachments are for review.
private struct Sample {
    // Sample the content away from the status bar and scroll indicators.
    private let width = 360
    private let height = 360
    private var rgba: [UInt8]

    // XCUI can return a portrait CGImage with landscape orientation
    // metadata. Draw the UIImage upright before measuring either pane.
    @MainActor init(_ shot: XCUIScreenshot) {
        let size = CGSize(width: 360, height: 360)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            shot.image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage!
        rgba = [UInt8](repeating: 0, count: width * height * 4)
        let w = width, h = height
        rgba.withUnsafeMutableBytes { bytes in
            let context = CGContext(
                data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
    }

    // The right gutter of both fixtures is empty. Check the actual
    // canvas, since the simulator can ignore an appearance request.
    var canvas: [Int] {
        let start = 4 * (180 * width + 350)
        return rgba[start..<(start + 3)].map(Int.init)
    }

    // The sidebar is visible in landscape for every catalogue story.
    // Sample a strip near its edge, outside the text and the detail.
    var darkSidebar: Bool {
        var dark = 0
        for y in 45..<345 where rgba[4 * (y * width + 2)] < 128 { dark += 1 }
        return dark > 150
    }

    func changed(from other: Sample, sidebar: Bool) -> Double {
        let columns = sidebar ? 6..<58 : 125..<340
        let rows = 42..<345
        var changed = 0
        for y in rows {
            for x in columns {
                let i = 4 * (y * width + x)
                if (i..<i + 3).contains(where: { abs(Int(rgba[$0]) - Int(other.rgba[$0])) > 28 }) {
                    changed += 1
                }
            }
        }
        return Double(changed) / Double(rows.count * columns.count)
    }

    // In the light Settings fixture the strip to the right of the
    // sheet is flat under the scrim. A real shadow darkens its near
    // side. A missing shadow leaves both columns the same colour.
    var hasSheetShadow: Bool {
        var gain = 0
        for y in 236..<276 {
            let row = y * width
            gain += Int(rgba[4 * (row + 268)]) - Int(rgba[4 * (row + 258)])
        }
        return gain > 4 * 40
    }

    // The Text styles and App images listings both use blue type
    // names and red string literals. Sample inside the code box only.
    var hasTokenColors: Bool {
        var red = 0, blue = 0
        for y in 62..<139 {
            for x in 91..<232 {
                let i = 4 * (y * width + x)
                let difference = Int(rgba[i]) - Int(rgba[i + 2])
                if difference > 24 { red += 1 }
                if difference < -24 { blue += 1 }
            }
        }
        return red >= 4 && blue >= 4
    }

    // Both lists use a blue selection. Look for a filled band in the last
    // row. This also catches a selected story scrolling out of the sidebar.
    var selectedAtBottom: Bool {
        for y in 332..<356 {
            var blue = 0
            for x in 12..<55 {
                let i = 4 * (y * width + x)
                if Int(rgba[i + 2]) - Int(rgba[i]) > 26 { blue += 1 }
            }
            if blue > 30 { return true }
        }
        return false
    }
}

@MainActor
final class StorybookReplay: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.LoganShire.Storybook")
    private var prefix = ""

    // If simctl pinned a single appearance, leave it in control. Some
    // simulators acknowledge XCUIDevice.appearance without changing pixels.
    private var pinned: XCUIDevice.Appearance? {
        switch ProcessInfo.processInfo.environment["ISOMER_REPLAY_APPEARANCE"] {
        case "light": return .light
        case "dark": return .dark
        case nil: return nil
        default:
            XCTFail("ISOMER_REPLAY_APPEARANCE must be light or dark")
            return nil
        }
    }

    private func open(_ renderer: String, story: String) {
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchEnvironment = ["ISO_STORYBOOK_RENDERER": renderer, "ISO_STORYBOOK_STORY": story]
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
    }

    @discardableResult
    private func capture(_ name: String, after previous: Sample? = nil, sidebar: Bool = false) -> Sample {
        Thread.sleep(forTimeInterval: 0.8)
        var shot = XCUIScreen.main.screenshot()
        var sample = Sample(shot)
        for _ in 0..<12 {
            Thread.sleep(forTimeInterval: 0.35)
            let last = sample
            shot = XCUIScreen.main.screenshot()
            sample = Sample(shot)
            if let previous, sample.changed(from: previous, sidebar: sidebar) < 0.01 { continue }
            if sample.changed(from: last, sidebar: true) < 0.001,
               sample.changed(from: last, sidebar: false) < 0.001 { break }
        }
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = prefix + "-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
        return sample
    }

    private func point(_ x: Double, _ y: Double) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    private func scroll(_ x: Double) {
        point(x, 0.87).press(forDuration: 0.08, thenDragTo: point(x, 0.2),
                            withVelocity: .fast, thenHoldForDuration: 0)
    }

    private func checkPanes() {
        let start = capture("start")
        scroll(0.085)
        let moved = capture("list", after: start, sidebar: true)
        XCTAssertGreaterThan(moved.changed(from: start, sidebar: true), 0.01, prefix)
        XCTAssertLessThan(moved.changed(from: start, sidebar: false), 0.003, prefix)
        scroll(0.68)
        let detail = capture("detail", after: moved)
        XCTAssertGreaterThan(detail.changed(from: moved, sidebar: false), 0.01, prefix)
        XCTAssertLessThan(detail.changed(from: moved, sidebar: true), 0.003, prefix)
        for _ in 0..<10 { scroll(0.085) }
        let end = capture("end")
        XCTAssertLessThan(end.changed(from: detail, sidebar: false), 0.003, prefix)
        point(0.085, 0.95).tap()
        let selected = capture("selected", after: end)
        XCTAssertTrue(selected.selectedAtBottom, prefix)
        XCTAssertGreaterThan(selected.changed(from: end, sidebar: false), 0.01, prefix)
    }

    private func checkToggle(portrait: Bool) {
        let name = portrait ? "portrait" : "landscape"
        let before = capture(name)
        XCTAssertTrue(before.selectedAtBottom, prefix + name)
        // Both renderers place the button near the edge of the 320-point sidebar.
        let y = portrait ? 0.039 : 0.052
        point(0.209 * (portrait ? 4.0 / 3 : 1), y).tap()
        let closed = capture(name + "-hidden")
        XCTAssertFalse(closed.selectedAtBottom, prefix + name)
        point(portrait ? 0.045 : 0.035, y).tap()
        let reopened = capture(name + "-reopened")
        XCTAssertTrue(reopened.selectedAtBottom, prefix + name)
        XCTAssertLessThan(reopened.changed(from: before, sidebar: true), 0.01, prefix + name)
        XCTAssertLessThan(reopened.changed(from: before, sidebar: false), 0.01, prefix + name)
    }

    func testSheet() throws {
        try XCTSkipIf(pinned == .dark, "This interaction is checked in light appearance")
        if pinned == nil { XCUIDevice.shared.appearance = .light }
        for renderer in ["swiftUI", "metal"] {
            prefix = renderer + "-settings"
            open(renderer, story: "text.styles")
            let start = capture("before")
            point(0.023, 0.053).tap()
            let shown = capture("open", after: start)
            XCTAssertGreaterThan(shown.changed(from: start, sidebar: false), 0.12, prefix)
            XCTAssertTrue(shown.hasSheetShadow, prefix + " missing sheet shadow")
            let y = 0.28
            point(0.5, y).press(forDuration: 0.08, thenDragTo: point(0.5, y + 0.047),
                                withVelocity: .slow, thenHoldForDuration: 0.25)
            let held = capture("returned")
            XCTAssertLessThan(held.changed(from: shown, sidebar: false), 0.01, prefix)
            point(0.5, y).press(forDuration: 0.08, thenDragTo: point(0.5, 0.96),
                                withVelocity: .fast, thenHoldForDuration: 0)
            let closed = capture("dismissed", after: held)
            XCTAssertLessThan(closed.changed(from: start, sidebar: false), 0.01, prefix)
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }

    func testSplit() throws {
        try XCTSkipIf(pinned == .dark, "This interaction is checked in light appearance")
        if pinned == nil { XCUIDevice.shared.appearance = .light }
        for renderer in ["swiftUI", "metal"] {
            prefix = renderer
            open(renderer, story: "state.lifetime")
            checkPanes()
            checkToggle(portrait: false)
            XCUIDevice.shared.orientation = .portrait
            checkToggle(portrait: true)
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }

    // Use the same IDs as the listings built into this app. A full pass
    // takes hundreds of launches. The optional subset lets slow runners
    // split the catalogue into batches without maintaining another list.
    func testCatalogue() {
        let ids = storySnippets.keys.sorted()
        let selection = ProcessInfo.processInfo.environment["ISOMER_REPLAY_STORIES"]
            ?? "shapes.materials:shapes.effects:images.symbols:animation.transition"
        let stories = selection == "all" ? ids : selection.split(separator: ":").map(String.init)
        XCTAssertFalse(stories.isEmpty, "No stories selected")
        for id in stories where storySnippets[id] == nil {
            XCTFail("Unknown story \(id)")
            return
        }
        let fixed = pinned
        defer { if fixed == nil { XCUIDevice.shared.appearance = .light } }
        for appearance in fixed.map({ [$0] }) ?? [XCUIDevice.Appearance.light, .dark] {
            if fixed == nil { XCUIDevice.shared.appearance = appearance }
            for id in stories {
                for renderer in ["swiftUI", "metal"] {
                    prefix = renderer + (appearance == .light ? "-light" : "-dark")
                    open(renderer, story: id)
                    let name = id.replacingOccurrences(of: ".", with: "-")
                    let start = capture(name)
                    guard start.darkSidebar == (appearance == .dark) else {
                        app.terminate()
                        XCTFail("Wrong appearance for \(prefix) \(id). Pin the simulator with simctl and run one appearance at a time.")
                        return
                    }
                    scroll(0.68)
                    let after = capture(name + "-scrolled")
                    // Short pages may already fit. Neither case should
                    // move the sidebar or take down the app.
                    XCTAssertEqual(app.state, .runningForeground, prefix + id)
                    XCTAssertLessThan(after.changed(from: start, sidebar: true), 0.01, prefix + id)
                    app.terminate()
                }
            }
        }
    }

    func testExamples() {
        let fixed = pinned
        defer { if fixed == nil { XCUIDevice.shared.appearance = .light } }
        for appearance in fixed.map({ [$0] }) ?? [XCUIDevice.Appearance.light, .dark] {
            if fixed == nil { XCUIDevice.shared.appearance = appearance }
            for renderer in ["swiftUI", "metal"] {
                prefix = renderer + (appearance == .light ? "-light" : "-dark")
                for id in ["text.styles", "images.assets"] {
                    open(renderer, story: id)
                    let sample = capture(id.replacingOccurrences(of: ".", with: "-"))
                    let expected = appearance == .dark ? 0 : 255
                    XCTAssertTrue(sample.canvas.allSatisfy { abs($0 - expected) <= 2 },
                                  "\(prefix) \(id) canvas \(sample.canvas), expected \(expected) per channel")
                    XCTAssertTrue(sample.hasTokenColors, prefix + id)
                    app.terminate()
                }
            }
        }
        XCUIDevice.shared.orientation = .portrait
    }
}
