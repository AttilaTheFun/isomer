// A pop shows the level under it as it was left (NavLevelsProbe.swift): the
// row it was left at, far down its list, there again (headful: scrolled to,
// its top not built again), at each level of a stack three deep. Headless (the probe built headless), and
// headful when ISOMER_HEADFUL_LAUNCHER names a launcher (Android's Compose
// host keeps the levels under the top: NavigationLevels.swift, IsoNavStack).

import Foundation
import IsomerHeadless
import Testing

@Suite(.serialized)
struct NavLevelsProbeTests {
    private var headful: Bool { !(ProcessInfo.processInfo.environment["ISOMER_HEADFUL_LAUNCHER"] ?? "").isEmpty }

    private func launch() throws -> HeadlessApp {
        let environment = ProcessInfo.processInfo.environment
        if let launcher = environment["ISOMER_HEADFUL_LAUNCHER"], !launcher.isEmpty {
            return try HeadlessApp(launcher: launcher, environment: [:])
        }
        let root = "\(environment["TEST_SRCDIR"] ?? "")/\(environment["TEST_WORKSPACE"] ?? "_main")"
        return try HeadlessApp(executable: "\(root)/isomer/headless/nav_levels_probe/nav_levels_probe", environment: [:])
    }

    /// Each level's row far down its list opened (the driver brings it into
    /// sight first, as a person scrolls to it), three levels deep, then each
    /// popped: the level under shows that row again, not its top.
    @Test func aPopShowsEachLevelWhereItWasLeft() throws {
        let app = try launch()
        defer { app.quit() }
        _ = try app.wait(for: "Level 0")
        let opened = [120, 260, 75]
        for level in 0..<3 {
            _ = try app.tap("row-\(level)-\(opened[level])")
            _ = try app.wait(for: "Level \(level + 1)")
        }
        for level in stride(from: 2, through: 0, by: -1) {
            let back = try app.back()
            #expect(back.shows("Level \(level)"), "level \(level) after the pop: \(back.texts.prefix(4))")
            #expect(back.element("row-\(level)-\(opened[level])") != nil, "level \(level) after the pop has the row it was left at")
            // Headful, the list was scrolled there (a headless app draws
            // nothing to scroll): its first rows are not built again.
            if headful {
                #expect(back.element("row-\(level)-0") == nil, "level \(level) after the pop is not back at its top")
            }
        }
    }
}
