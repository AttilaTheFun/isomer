// Golden draw-list snapshots. Each check renders a view through the real
// build → layout → draw pipeline (RecordingHost) and compares the emitted draw
// list to an inline golden. Run as a plain executable (not XCTest, which is
// awkward to load on a hermetic macOS host); exits non-zero on any mismatch.
// To update goldens after an intentional change, run with `ISO_RECORD=1` and
// paste the printed block.

import Foundation
import IsomerCore

private final class SheetRenderer: TreeRenderer {
    let semanticNavigation = false
    func render(tree: RenderNode) { Runtime.shared.drawTree(root: tree) }
}

private var failures = 0

@MainActor
private func snapshot(_ view: any View, _ width: Double, _ height: Double) -> String {
    let host = RecordingHost()
    renderViewOnce(view, width: width, height: height, host: host)
    return host.output
}

private func check(_ name: String, _ actual: String, _ expected: String) {
    let recording = ProcessInfo.processInfo.environment["ISO_RECORD"] != nil
    if recording || actual != expected {
        print("=== SNAPSHOT \(name) ===\n\(actual)\n=== END SNAPSHOT ===")
    }
    if !recording && actual != expected {
        failures += 1
        print("FAIL \(name): snapshot mismatch")
    }
}

private final class RetainedChromeRenderer: TreeRenderer {
    let semanticNavigation = false
    var tree: RenderNode?
    func render(tree: RenderNode) { self.tree = tree }
}

@main
struct SnapshotRunner {
    @MainActor
    static func checkBlurBounds() {
        func verify(_ name: String, _ expected: CGRect, _ make: @escaping () -> any View) {
            let runtime = Runtime()
            Runtime.run(in: runtime) {
                let host = RecordingHost()
                Renderer.bind(SheetRenderer())
                runtime.installRootView(make)
                runtime.start(host: host, width: 500, height: 100)
                guard let rect = host.blurRects.first, rect.minX <= expected.minX + 0.01,
                      rect.maxX >= expected.maxX - 0.01, rect.minY <= expected.minY + 0.01,
                      rect.maxY >= expected.maxY - 0.01 else {
                    failures += 1
                    print("FAIL blur \(name) expected \(expected) within \(host.blurRects)")
                    return
                }
            }
        }
        verify("offset", CGRect(x: 430, y: 30, width: 40, height: 40)) {
            Circle().frame(width: 40, height: 40).offset(x: 200).blur(radius: 10)
        }
        verify("scale", CGRect(x: 190, y: -10, width: 120, height: 120)) {
            Circle().frame(width: 40, height: 40).scaleEffect(3).blur(radius: 4)
        }
        verify("rotation", CGRect(x: 240, y: 10, width: 20, height: 80)) {
            Rectangle().frame(width: 80, height: 20).rotationEffect(.degrees(90)).blur(radius: 4)
        }
        verify("shadow", CGRect(x: 210, y: -10, width: 80, height: 100)) {
            Circle().frame(width: 20, height: 40).shadow(radius: 15, x: 0, y: -10).blur(radius: 2)
        }
    }

    @MainActor
    static func checkClippedMaterials() {
        let runtime = Runtime()
        Runtime.run(in: runtime) {
            let host = RecordingHost()
            Renderer.bind(SheetRenderer())
            runtime.installRootView {
                ScrollView {
                    VStack(spacing: 0) {
                        Rectangle().fill(.thinMaterial).frame(height: 80)
                        Rectangle().fill(Color.blue).frame(height: 10).blur(radius: 6)
                        Rectangle().fill(.regularMaterial).frame(height: 80)
                        Rectangle().fill(Color.blue).frame(height: 10).blur(radius: 6)
                    }
                }.frame(width: 140, height: 72)
            }
            runtime.start(host: host, width: 300, height: 400)
            // The second material is clipped. The first foreground blur
            // can still reach into the viewport from eight points away.
            check("visible backdrop only", host.backdrops.description, "[12.0]")
            check("foreground blur includes spread", host.foreground.description, "[6.0]")
        }
    }


    @MainActor
    static func checkTextFaces() {
        // Same text, size and proposal. Each typeface must reach both host
        // calls even with measurement caching, culling and opacity in play.
        let runtime = Runtime()
        Runtime.run(in: runtime) {
            let host = RecordingHost()
            Renderer.bind(SheetRenderer())
            runtime.installRootView {
                VStack {
                    Text("IIII").font(.system(size: 20))
                    Text("IIII").font(.system(size: 20, design: .serif))
                    Text("IIII").font(.system(size: 20, design: .rounded))
                    Text("IIII").font(.system(size: 20, design: .monospaced))
                    Text("IIII").font(.custom("Avenir", size: 20))
                }.opacity(0.8)
            }
            runtime.start(host: host, width: 400, height: 500)
            let faces: Set<String> = ["system", "serif", "rounded", "monospaced", "Avenir"]
            check("measured typefaces", host.measuredFaces.sorted().description, faces.sorted().description)
            check("drawn typefaces", host.drawnFaces.sorted().description, faces.sorted().description)
        }
    }

    @MainActor
    static func checkCoveredDetail() {
        for sheet in [false, true] {
            let runtime = Runtime()
            Runtime.run(in: runtime) {
                let host = RecordingHost()
                var showing = false
                var phases: [ScrollPhase] = []
                var values: [String] = []
                Renderer.bind(SheetRenderer())
                runtime.installRootView {
                    NavigationSplitView(columnVisibility: Binding(
                        get: { showing && !sheet ? .all : .detailOnly }, set: { _ in }
                    )) {
                        Text("Sidebar")
                    } detail: {
                        ScrollView {
                            Color.clear.frame(height: 3000)
                        }
                        .onScrollPhaseChange { _, phase in phases.append(phase) }
                        .overlay {
                            HostViewPrimitive(kind: "webView", parameters: [:], value: "", onChange: { values.append($0) })
                                .frame(width: 60, height: 60)
                        }
                        .sheet(isPresented: Binding(get: { showing && sheet }, set: { _ in })) {
                            Text("Sheet")
                        }
                    }
                    .navigationSplitViewStyle(.prominentDetail)
                }
                runtime.start(host: host, width: 1000, height: 700)
                guard let line = host.lines.last(where: { $0.hasPrefix("hostViews ") }),
                      let views = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(10).utf8)) as? [[String: Any]],
                      let id = views.first(where: { $0["kind"] as? String == "webView" })?["id"] as? String else {
                    failures += 1
                    print("FAIL missing embedded view")
                    return
                }
                runtime.pointerEvent(kind: 0, x: 700, y: 400)
                host.time += 0.05
                runtime.pointerEvent(kind: 2, x: 700, y: 340)
                runtime.pointerEvent(kind: 1, x: 700, y: 340)
                showing = true
                runtime.setNeedsRender()
                runtime.renderFrame()
                runtime.hostViewEvent(id: id, value: "finished")
                for _ in 0..<120 {
                    host.time += 0.025
                    runtime.renderFrame()
                }
                if !phases.contains(.decelerating) || phases.last != .idle || values != ["finished"] {
                    failures += 1
                    print("FAIL covered detail lost fling or host event (sheet=\(sheet)): \(phases), \(values)")
                }
            }
        }
    }

    @MainActor
    static func checkButtonDrift() {
        let runtime = Runtime()
        Runtime.run(in: runtime) {
            var count = 0
            Renderer.bind(SheetRenderer())
            runtime.installRootView {
                Button("A wide button") { count += 1 }
            }
            runtime.start(host: RecordingHost(), width: 400, height: 400)
            runtime.pointerEvent(kind: 0, x: 200, y: 200)
            runtime.pointerEvent(kind: 2, x: 210, y: 200)
            runtime.pointerEvent(kind: 1, x: 210, y: 200)
            check("drift inside a button", String(count), "1")
        }
    }

    /// A menu Isomer draws itself: sections, submenus and checkmarks.
    @MainActor
    static func checkMenuParts() {
        let runtime = Runtime()
        Runtime.run(in: runtime) {
            var on = true
            var pick = 2
            var chosen: [String] = []
            let host = RecordingHost()
            var drawn: [(text: String, frame: CGRect)] = []
            host.onText = { drawn.append(($0, $1)) }
            Renderer.bind(SheetRenderer())
            runtime.installRootView {
                VStack {
                    Text("Above")
                    Menu("Open") {
                        Button("First") { chosen.append("First") }
                        Section("Titled") { Button("In titled") {} }
                        Toggle("On", isOn: Binding(get: { on }, set: { on = $0 }))
                        Picker("Pick", selection: Binding(get: { pick }, set: { pick = $0 })) {
                            Text("One").tag(1)
                            Text("Two").tag(2)
                        }
                        Menu("Inner") {
                            Button("x") { chosen.append("x") }
                            Menu("Deeper") {
                                Button { chosen.append("y") } label: { Text("y"); Text("below") }
                                Button("z") { chosen.append("z") }.disabled(true)
                            }
                        }
                    }
                }
            }
            runtime.start(host: host, width: 400, height: 800)

            // The last frame's words, once it has settled.
            @MainActor func words() -> String {
                for _ in 0 ..< 60 {
                    host.time += 0.05
                    drawn = []
                    runtime.setNeedsRender()
                    runtime.renderFrame()
                }
                return drawn.map(\.text).filter { $0 != "Above" && $0 != "Open" }.joined(separator: " ")
            }
            @MainActor func tap(_ text: String) {
                guard let frame = drawn.last(where: { $0.text == text })?.frame else {
                    failures += 1
                    print("FAIL menu parts: no \(text) to tap")
                    return
                }
                runtime.pointerEvent(kind: 0, x: frame.midX, y: frame.midY)
                host.time += 0.05
                runtime.pointerEvent(kind: 1, x: frame.midX, y: frame.midY)
            }

            let closed = words()
            tap("Open")
            check("a drawn menu's parts", words(),
                  "First Titled In titled On \u{2713} One Two \u{2713} Inner \u{203A}")
            tap("On")
            check("a drawn menu closes on a choice", words(), closed)
            check("a drawn menu's toggle", String(on), "false")
            tap("Open")
            check("a drawn menu's toggle, off", words(),
                  "First Titled In titled On One Two \u{2713} Inner \u{203A}")
            tap("One")
            _ = words()
            check("a drawn menu's picker", String(pick), "1")
            tap("Open")
            _ = words()
            tap("Inner")
            check("a drawn submenu", words(), "Inner \u{2039} x Deeper \u{203A}")
            tap("Deeper")
            check("a submenu's submenu", words(), "Deeper \u{2039} y below z")
            tap("z")
            _ = words()
            check("a disabled button in a drawn menu", chosen.joined(separator: " "), "")
            tap("Deeper")
            check("back out of a submenu", words(), "Inner \u{2039} x Deeper \u{203A}")
            tap("x")
            _ = words()
            check("a drawn submenu's button", chosen.joined(separator: " "), "x")
        }
    }

    /// A `ControlGroup` in a menu Isomer draws: its first three buttons on one
    /// line, the others under them.
    @MainActor
    static func checkControlGroupInMenu() {
        let runtime = Runtime()
        Runtime.run(in: runtime) {
            var chosen: [String] = []
            let host = RecordingHost()
            var drawn: [(text: String, frame: CGRect)] = []
            host.onText = { drawn.append(($0, $1)) }
            Renderer.bind(SheetRenderer())
            runtime.installRootView {
                VStack {
                    Text("Above")
                    Menu("Open") {
                        ControlGroup {
                            ForEach(["One", "Two", "Three", "Four"], id: \.self) { name in Button(name) { chosen.append(name) } }
                        }
                        Button("After") {}
                    }
                }
            }
            runtime.start(host: host, width: 400, height: 800)
            @MainActor func settle() {
                for _ in 0 ..< 60 {
                    host.time += 0.05
                    drawn = []
                    runtime.setNeedsRender()
                    runtime.renderFrame()
                }
            }
            @MainActor func place(_ text: String) -> CGRect { drawn.last { $0.text == text }?.frame ?? .null }
            @MainActor func tap(_ text: String) {
                let frame = place(text)
                runtime.pointerEvent(kind: 0, x: frame.midX, y: frame.midY)
                host.time += 0.05
                runtime.pointerEvent(kind: 1, x: frame.midX, y: frame.midY)
                settle()
            }
            settle()
            tap("Open")
            let across = ["One", "Two", "Three"].map(place)
            guard !across.contains(.null) else { return check("a control group in a drawn menu", drawn.map(\.text).joined(separator: " "), "One Two Three Four After") }
            check("three buttons on a line", String(Set(across.map { Int($0.midY.rounded()) }).count), "1")
            check("equally far apart", String(abs((across[1].midX - across[0].midX) - (across[2].midX - across[1].midX)) < 1), "true")
            check("the fourth under them, then the next row",
                  String(place("Four").midY > across[0].maxY && place("After").midY > place("Four").maxY), "true")
            tap("Two")
            tap("Open")
            tap("Four")
            check("each chooses", chosen.joined(separator: " "), "Two Four")
        }
    }

    @MainActor
    static func checkPresentedTitle() {
        @MainActor func title(inSplit: Bool) -> String {
            let runtime = Runtime()
            return Runtime.run(in: runtime) {
                let host = RecordingHost()
                var showing = false
                var y: CGFloat?
                host.onText = { if $0 == "Presented" { y = $1.minY } }
                Renderer.bind(SheetRenderer())
                let detail = Text("Detail").sheet(isPresented: Binding(get: { showing }, set: { _ in })) {
                    NavigationStack { ScrollView { Text("Body") }.navigationTitle("Presented") }
                }
                runtime.installRootView {
                    if inSplit {
                        NavigationSplitView(columnVisibility: .constant(.detailOnly)) {
                            Text("Sidebar")
                        } detail: { detail }
                    } else {
                        detail
                    }
                }
                runtime.start(host: host, width: 1024, height: 768)
                let base = host.strokes.count
                showing = true
                runtime.setNeedsRender()
                runtime.renderFrame()
                host.time += 1
                let before = host.strokes.count
                runtime.renderFrame()
                guard let y else { failures += 1; return "missing sheet title" }
                return "\(y) \(host.strokes.count - before - base)"
            }
        }
        check("a presented stack owns its own bar", title(inSplit: true), title(inSplit: false))
    }

    @MainActor
    static func checkOverlaySidebar() {
        let runtime = Runtime()
        Runtime.run(in: runtime) {
            let host = RecordingHost()
            var visibility = NavigationSplitViewVisibility.automatic
            var frames: [String: CGRect] = [:]
            host.onText = { frames[$0] = $1 }
            Renderer.bind(SheetRenderer())
            runtime.installRootView {
                NavigationSplitView(columnVisibility: Binding(get: { visibility }, set: { visibility = $0 })) {
                    ScrollView {
                        VStack { Text("Start"); Color.clear.frame(height: 900); Text("End") }
                    }
                } detail: {
                    ScrollView {
                        VStack { Text("Detail"); Color.clear.frame(height: 900) }
                    }
                }
                .navigationSplitViewStyle(.prominentDetail)
            }
            runtime.start(host: host, width: 1000, height: 700)
            @MainActor func show(_ visible: Bool) {
                frames.removeAll()
                visibility = visible ? .all : .detailOnly
                runtime.setNeedsRender()
                runtime.renderFrame()
            }
            guard let detail = frames["Detail"], frames["Start"] == nil else {
                failures += 1
                print("FAIL prominent detail should start full width")
                return
            }
            show(true)
            if frames["Detail"] != detail || frames["Start"] == nil {
                failures += 1
                print("FAIL opening an overlay must not reflow the detail")
            }
            runtime.wheelEvent(x: 700, y: 200, deltaX: 0, deltaY: 100)
            runtime.wheelEvent(x: 100, y: 200, deltaX: 0, deltaY: 1500)
            frames.removeAll()
            runtime.renderFrame()
            guard let end = frames["End"], frames["Detail"] == detail else {
                failures += 1
                print("FAIL overlay scroll leaked to detail or missed sidebar")
                return
            }
            for kind in [0, 1] { runtime.pointerEvent(kind: kind, x: 730, y: 300) }
            frames.removeAll()
            runtime.renderFrame()
            if visibility != .detailOnly || frames["End"] != nil || frames["Detail"] != detail {
                failures += 1
                print("FAIL scrim did not close sidebar without disturbing detail")
            }
            show(true)
            if frames["End"] != end {
                failures += 1
                print("FAIL overlay did not retain scroll position")
            }
        }
    }

    @MainActor
    static func checkSplitTitle() {
        checkSplitTitle("Article", wraps: false)
        checkSplitTitle(String(repeating: "A long article title ", count: 4), wraps: true)
    }

    @MainActor
    static func checkSplitTitle(_ title: String, wraps: Bool) {
        let runtime = Runtime()
        Runtime.run(in: runtime) {
            let host = RecordingHost()
            var frames: [String: CGRect] = [:]
            host.onText = { frames[$0] = $1 }
            var visibility = NavigationSplitViewVisibility.all
            Renderer.bind(SheetRenderer())
            runtime.installRootView {
                NavigationSplitView(columnVisibility: Binding(get: { visibility }, set: { visibility = $0 })) {
                    Text("Sidebar")
                } detail: {
                    ScrollView { Text("First paragraph") }.navigationTitle(title)
                }
            }
            runtime.start(host: host, width: 1024, height: 768)
            let first = frames["First paragraph"]
            // The 44-point toolbar precedes the scrolling large title.
            guard let heading = frames[title], let first,
                  abs(heading.maxY + 8 - first.minY) < 0.01,
                  wraps ? first.minY > 106 : abs(first.minY - 106) < 0.01 else {
                failures += 1
                print("FAIL split heading and first paragraph: \(frames)")
                return
            }
            visibility = .detailOnly
            frames.removeAll()
            runtime.setNeedsRender()
            runtime.renderFrame()
            guard let expanded = frames["First paragraph"], let wideHeading = frames[title],
                  abs(wideHeading.minX - 20) < 0.01, abs(wideHeading.maxY + 8 - expanded.minY) < 0.01,
                  wraps || first.minY == expanded.minY,
                  first.minY >= 80, first.minX > expanded.minX else {
                failures += 1
                print("FAIL hiding the sidebar moved the article down")
                return
            }
        }
    }

    @MainActor
    static func checkSidebarRows() {
        let runtime = Runtime()
        Runtime.run(in: runtime) {
            let host = RecordingHost()
            var frames: [String: CGRect] = [:]
            var selection: String? = "One"
            var highlights: [CGRect] = []
            host.onText = { frames[$0] = $1 }
            host.onFill = { frame, radius in
                if radius > 0 && radius * 2 == frame.height && frame.width > 100 {
                    highlights.append(frame)
                }
            }
            Renderer.bind(SheetRenderer())
            runtime.installRootView {
                NavigationSplitView {
                    List(selection: Binding(get: { selection }, set: { selection = $0 })) {
                        Text("One").tag("One")
                        Text("Two").tag("Two")
                    }.navigationTitle("Places")
                } detail: { Text("Detail") }
            }
            runtime.start(host: host, width: 1024, height: 768)
            guard let one = frames["One"], let two = frames["Two"], let pill = highlights.first,
                  highlights.count == 1, abs(two.midY - one.midY - 52) < 1,
                  abs(pill.minX - 16) < 1, abs(pill.width - 288) < 1,
                  abs(pill.midY - one.midY) < 1, abs(one.minX - 32) < 1,
                  host.lines.contains(where: { $0.hasPrefix("text \"One\"") && $0.hasSuffix("#ffffffff") })
            else {
                failures += 1
                print("FAIL inset selection, label contrast or row spacing in regular sidebar: \(host.output)")
                return
            }
            // Tapping outside the inset capsule still selects that row.
            highlights.removeAll()
            for kind in [0, 1] { runtime.pointerEvent(kind: kind, x: 5, y: Double(two.midY)) }
            runtime.setNeedsRender()
            runtime.renderFrame()
            if selection != "Two" || highlights.last?.midY != two.midY {
                failures += 1
                print("FAIL full-width sidebar hit area or moving selection: \(highlights)")
            }
            highlights.removeAll()
            runtime.resize(width: 744, height: 1133)
            if highlights.last?.width != 264 || selection != "Two" {
                failures += 1
                print("FAIL regular-width rotation should resize the sidebar and keep selection")
            }
        }
    }

    @MainActor
    static func checkScrollIndicators() {
        let runtime = Runtime()
        Runtime.run(in: runtime) {
            let host = RecordingHost()
            var thumbs: [CGRect] = []
            host.onFill = { rect, radius in
                if radius == 1.5 && rect.width == 3 { thumbs.append(rect) }
            }
            Renderer.bind(SheetRenderer())
            runtime.installRootView {
                HStack(spacing: 0) {
                    ScrollView { Color.blue.frame(height: 900) }
                    ScrollView { Color.blue.frame(height: 900) }
                    ScrollView(showsIndicators: false) { Color.blue.frame(height: 900) }
                }
            }
            runtime.start(host: host, width: 600, height: 300)
            func expect(_ x: Double?, _ message: String) {
                let expected = x.map { thumbs.count == 1 && abs(Double(thumbs[0].minX) - $0) <= 1 }
                if !(expected ?? thumbs.isEmpty) {
                    failures += 1
                    print("FAIL indicator \(message): \(thumbs)")
                }
                thumbs.removeAll()
            }
            @MainActor func draw(_ time: Double) {
                host.time = time
                runtime.renderFrame()
            }
            expect(nil, "at rest")
            runtime.wheelEvent(x: 280, y: 100, deltaX: 0, deltaY: 40)
            draw(0.01)
            expect(395, "only on the pane under the wheel")
            draw(0.5)
            expect(395, "while fading")
            draw(1)
            expect(nil, "after the fade")
            runtime.pointerEvent(kind: 0, x: 75, y: 240)
            runtime.pointerEvent(kind: 2, x: 75, y: 90)
            draw(2)
            expect(195, "during a paused drag")
            runtime.pointerEvent(kind: 3, x: 75, y: 90)
            draw(2.05)
            expect(195, "just after a cancel")
            draw(3)
            expect(nil, "after cancellation settles")
            runtime.wheelEvent(x: 550, y: 200, deltaX: 0, deltaY: 30)
            draw(3.05)
            expect(nil, "when explicitly hidden")
        }
    }

    @MainActor
    static func checkSidebarToggle() {
        let runtime = Runtime()
        Runtime.run(in: runtime) {
            let host = RecordingHost()
            var frames: [String: CGRect] = [:]
            host.onText = { frames[$0] = $1 }
            Renderer.bind(SheetRenderer())
            var lifecycle: [String] = []
            var visibility = NavigationSplitViewVisibility.all
            runtime.installRootView {
                NavigationSplitView(columnVisibility: Binding(get: { visibility }, set: { visibility = $0 })) {
                    ScrollView {
                        VStack(spacing: 0) {
                            Text("First")
                            Color.clear.frame(height: 900)
                            Text("Last")
                        }
                    }
                    .onAppear { lifecycle.append("appear") }
                    .onDisappear { lifecycle.append("disappear") }
                } detail: {
                    NavigationStack { Text("Detail") }
                }
            }
            runtime.start(host: host, width: 1000, height: 600)
            @MainActor func toggle() -> Bool {
                guard let button = host.strokes.last,
                      let left = button.points.map({ $0.x }).min(), let right = button.points.map({ $0.x }).max(),
                      let top = button.points.map({ $0.y }).min(), let bottom = button.points.map({ $0.y }).max()
                else { return false }
                let count = host.strokes.count
                frames.removeAll()
                for kind in [0, 1] {
                    runtime.pointerEvent(kind: kind, x: Double(left + right) / 2, y: Double(top + bottom) / 2)
                }
                runtime.renderFrame()
                return host.strokes.count == count + 1
            }
            runtime.wheelEvent(x: 100, y: 150, deltaX: 0, deltaY: 1200)
            frames.removeAll()
            runtime.renderFrame()
            guard let last = frames["Last"], let detail = frames["Detail"], toggle(),
                  visibility == .detailOnly, frames["Last"] == nil,
                  let expanded = frames["Detail"], expanded.midX < detail.midX,
                  toggle(), visibility == .all, lifecycle == ["appear", "disappear", "appear"],
                  frames["Last"] == last, frames["Detail"] == detail else {
                failures += 1
                print("FAIL sidebar collapse, detail expansion or scroll restoration: \(visibility), \(lifecycle), \(frames)")
                return
            }
            let count = host.strokes.count
            runtime.installRootView {
                NavigationSplitView {
                    Text("Pinned").toolbar(removing: .sidebarToggle)
                } detail: { Text("Detail") }
            }
            runtime.setNeedsRender()
            runtime.renderFrame()
            if host.strokes.count != count || frames["Pinned"] == nil {
                failures += 1
                print("FAIL toolbar removal did not suppress the sidebar toggle")
            }
        }
    }

    @MainActor
    static func checkSheetDrag() {
        for locked in [false, true] {
            let runtime = Runtime()
            Runtime.run(in: runtime) {
                var showing = true
                var dismissals = 0
                let host = RecordingHost()
                var panel: CGRect?
                var behind: CGFloat?
                host.onFill = { rect, radius in if radius == 20 { panel = rect } }
                host.onText = { text, rect in if text == "Behind" { behind = rect.midY } }
                Renderer.bind(SheetRenderer())
                runtime.installRootView {
                    ScrollView {
                        VStack { Color.clear.frame(height: 200); Text("Behind"); Color.clear.frame(height: 1200) }
                    }.sheet(isPresented: Binding(get: { showing }, set: {
                        showing = $0
                        if !$0 { dismissals += 1 }
                    })) {
                        Text("Inside").interactiveDismissDisabled(locked)
                    }
                }
                runtime.start(host: host, width: 390, height: 800)
                @MainActor func advance(_ seconds: Double) {
                    host.time += seconds
                    runtime.renderFrame()
                }
                advance(1)
                guard let frame = panel, let original = behind else {
                    failures += 1
                    print("FAIL missing sheet or background")
                    return
                }
                let y = Double(frame.minY) + 10
                @MainActor func pointer(_ kind: Int, _ dy: Double) {
                    runtime.pointerEvent(kind: kind, x: 160, y: y + dy)
                }
                runtime.wheelEvent(x: 100, y: 100, deltaX: 0, deltaY: 100)
                advance(0.1)
                if behind != original {
                    failures += 1
                    print("FAIL wheel scrolled the covered page")
                }
                // Starting just outside the panel and dragging inside is
                // neither a scrim tap nor an interactive dismissal.
                pointer(0, -14)
                pointer(2, 36)
                pointer(1, 36)
                if !showing {
                    failures += 1
                    print("FAIL crossing from the scrim to the sheet dismissed it")
                    return
                }
                for (delta, end) in [(180.0, 3), (28, 1), (220, 1)] {
                    pointer(0, 0)
                    advance(0.15)
                    pointer(2, delta)
                    advance(0.15)
                    let expected = frame.minY + (locked ? 0 : delta)
                    if abs(Double(panel?.minY ?? 0) - expected) > 1 || !showing {
                        failures += 1
                        print("FAIL following finger with locked=\(locked), delta=\(delta): \(String(describing: panel))")
                    }
                    pointer(end, delta)
                    advance(0.5)
                    advance(0.5)
                    if locked || end == 3 || delta < 50 {
                        if !showing || dismissals != 0 || panel != frame {
                            failures += 1
                            print("FAIL returning sheet after partial, cancelled or disabled gesture")
                        }
                    } else if showing || dismissals != 1 {
                        failures += 1
                        print("FAIL long downward drag should dismiss once")
                    }
                }
            }
        }
    }

    /// A tap on what is no control stays with a cover, a popover, a dialog
    /// and an alert. One beside the panel closes a popover or a dialog;
    /// an alert waits for a button, and has one of its own if given none.
    @MainActor
    static func checkPresentedTaps() {
        enum Kind: CaseIterable { case cover, popover, dialog, alert, bare, field, item }
        for kind in Kind.allCases {
            let runtime = Runtime()
            Runtime.run(in: runtime) {
                let host = RecordingHost()
                var frames: [String: CGRect] = [:]
                host.onText = { frames[$0] = $1 }
                Renderer.bind(SheetRenderer())
                var base = true, showing = true, presses = 0
                let shown = Binding(get: { showing }, set: { showing = $0 })
                runtime.installRootView {
                    Text("Behind").sheet(isPresented: Binding(get: { base }, set: { base = $0 })) {
                        switch kind {
                        case .cover:
                            Text("Sheet").fullScreenCover(isPresented: shown) {
                                VStack(spacing: 40) { Text("Label"); Button("Press") { presses += 1 } }
                            }
                        case .popover:
                            Text("Sheet").popover(isPresented: shown) {
                                VStack(spacing: 40) { Text("Label"); Button("Press") { presses += 1 } }
                            }
                        case .alert:
                            Text("Sheet").alert("Label", isPresented: shown) { Button("Press") { presses += 1 } }
                        case .bare:
                            Text("Sheet").alert("Label", isPresented: shown) {}
                        case .field:
                            Text("Sheet").alert("Label", isPresented: shown) { TextField("Name", text: .constant("")) }
                        case .item:
                            Text("Sheet").alert("Label", item: Binding(get: { showing ? 1 : nil }, set: { showing = $0 != nil })) { _ in
                                Button("Press") { presses += 1 }
                            }
                        case .dialog:
                            Text("Sheet").confirmationDialog("Label", isPresented: shown, titleVisibility: .visible) {
                                Button("Press") { presses += 1 }
                            }
                        }
                    }
                }
                runtime.start(host: host, width: 390, height: 800)
                for _ in 0..<4 { host.time += 0.5; runtime.renderFrame() }
                @MainActor func tap(_ x: Double, _ y: Double) {
                    runtime.pointerEvent(kind: 0, x: x, y: y)
                    runtime.pointerEvent(kind: 1, x: x, y: y)
                    for _ in 0..<2 { host.time += 0.5; runtime.renderFrame() }
                }
                func check(_ ok: Bool, _ what: String) {
                    if !ok { failures += 1; print("FAIL \(kind): \(what)") }
                }
                guard let label = frames["Label"], let press = frames[kind == .bare || kind == .field ? "OK" : "Press"] else { return check(false, "not shown") }
                tap(label.midX, label.midY)
                check(showing && base, "a tap on its text closed it")
                tap(label.midX, (label.maxY + press.minY) / 2)
                check(showing && base, "a tap between its text and its button closed it")
                if kind == .cover || kind == .popover {
                    tap(press.midX, press.midY)
                    check(presses == 1 && showing && base, "its button takes a tap")
                }
                tap(5, 5)
                check(showing == (kind != .popover && kind != .dialog) && base, "a tap in the window's corner")
                if showing && kind != .cover {
                    tap(press.midX, press.midY)
                    check(!showing && base && presses == (kind == .bare || kind == .field ? 0 : 1), "its button closes it")
                }
            }
        }
    }

    /// Several views in a place for one are one below the other, centred, as
    /// in a `VStack` (measured on iOS 27.2): an app's own view of several,
    /// too, and when it comes to several only later.
    @MainActor
    static func checkColumns() {
        struct Words: View {
            let more = State(wrappedValue: false)
            var body: some View {
                Button("One") { more.wrappedValue = true }
                if more.wrappedValue { Text("A longer one") }
            }
        }
        struct Shown<Content: View>: View {
            let cover: Bool
            @ViewBuilder let content: () -> Content
            var body: some View {
                if cover {
                    Color.clear.fullScreenCover(isPresented: .constant(true), content: content)
                } else {
                    Color.clear.sheet(isPresented: .constant(true), content: content)
                }
            }
        }
        @MainActor func check(_ name: String, last: Bool = true, @ViewBuilder _ view: @escaping () -> some View) {
            let runtime = Runtime()
            Runtime.run(in: runtime) {
                let host = RecordingHost()
                var frames: [String: CGRect] = [:]
                host.onText = { frames[$0] = $1 }
                Renderer.bind(SheetRenderer())
                runtime.installRootView(view)
                runtime.start(host: host, width: 390, height: 800)
                @MainActor func settle() { for _ in 0..<4 { host.time += 0.5; runtime.renderFrame() } }
                settle()
                guard let one = frames["One"] else { failures += 1; return print("FAIL \(name): nothing shown") }
                runtime.pointerEvent(kind: 0, x: one.midX, y: one.midY)
                runtime.pointerEvent(kind: 1, x: one.midX, y: one.midY)
                settle()
                let found = ["One", "A longer one"].compactMap { frames[$0] } + (last ? [frames["Last"]].compactMap { $0 } : [])
                let below = zip(found, found.dropFirst()).allSatisfy { $0.maxY <= $1.minY && abs($0.midX - $1.midX) < 1 }
                if found.count != (last ? 3 : 2) || !below {
                    failures += 1
                    print("FAIL \(name): not one below the other: \(found)")
                }
            }
        }
        check("a scroll view") { ScrollView { Words(); Text("Last") } }
        check("a scroll view of one", last: false) { ScrollView { Words() } }
        check("a sideways scroll view") { ScrollView(.horizontal) { Words(); Text("Last") } }
        check("a scroll view of a stack and another") { ScrollView { HStack { Words() }.hidden(); VStack { Words() }; Text("Last") } }
        check("a window") { Words(); Text("Last") }
        check("a window of one", last: false) { Words() }
        check("a sheet") { Shown(cover: false) { Words(); Text("Last") } }
        check("a cover") { Shown(cover: true) { Words(); Text("Last") } }
        check("a navigation stack") { NavigationStack { Words(); Text("Last") } }
        check("a titled navigation stack") { NavigationStack { Group { Words(); Text("Last") }.navigationTitle("Title") } }
        check("a tab") { TabView { Tab("Tab", systemImage: "star") { Words(); Text("Last") } } }

        // In an overlay and a background they are centred on each other, and
        // the alignment places them as one.
        @MainActor func checkLayers<Layered: View>(_ name: String, trailing: Bool = false, _ view: @escaping (Color) -> Layered) {
            let runtime = Runtime()
            Runtime.run(in: runtime) {
                let host = RecordingHost()
                var frames: [String: CGRect] = [:]
                host.onText = { frames[$0] = $1 }
                Renderer.bind(SheetRenderer())
                runtime.installRootView { view(Color.clear).frame(width: 200, height: 200) }
                runtime.start(host: host, width: 200, height: 200)
                for _ in 0..<2 { host.time += 0.5; runtime.renderFrame() }
                guard let short = frames["One"], let long = frames["A longer one"] else { failures += 1; return print("FAIL \(name): \(frames)") }
                let centred = abs(short.midX - long.midX) < 1 && abs(short.midY - long.midY) < 1
                let placed = trailing ? abs(long.maxX - 200) < 1 && abs(long.maxY - 200) < 1 : abs(long.minX) < 1 && abs(long.minY) < 1
                if !centred || !placed {
                    failures += 1
                    print("FAIL \(name): \(short), \(long)")
                }
            }
        }
        checkLayers("an overlay") { $0.overlay(alignment: .topLeading) { Text("One"); Text("A longer one") } }
        checkLayers("an overlay of a group") { $0.overlay(Group { Text("One"); Text("A longer one") }, alignment: .topLeading) }
        checkLayers("one with what starts with it") { $0.overlay(alignment: .topLeading) { Group { Text("One"); Text("A longer one") }.onAppear {} } }
        checkLayers("a background", trailing: true) { $0.background(alignment: .bottomTrailing) { Text("One"); Text("A longer one") } }
    }

    @MainActor
    static func checkSheetTaps() {
        let runtime = Runtime()
        Runtime.run(in: runtime) {
            let host = RecordingHost()
            var frames: [String: CGRect] = [:]
            var panelFrame: CGRect?
            host.onFill = { rect, radius in
                if radius == 20 && rect.width >= (panelFrame?.width ?? 0) { panelFrame = rect }
            }
            host.onText = { frames[$0] = $1 }
            Renderer.bind(SheetRenderer())
            var showing = true
            var choice = "metal"
            runtime.installRootView {
                Text("Behind").sheet(isPresented: Binding(get: { showing }, set: { showing = $0 })) {
                    NavigationStack {
                        Form {
                            Section {
                                Picker("Next launch", selection: Binding(get: { choice }, set: { choice = $0 })) {
                                    Text("DOM").tag("component")
                                    Text("MetalRenderer").tag("metal")
                                }.pickerStyle(.segmented)
                            } header: { Text("Renderer") }
                            Section {
                                Text("Static label")
                                Text("Scroll marker")
                                Text("End").frame(height: 1000)
                            }
                        }.navigationTitle("Settings")
                    }
                }
            }
            runtime.start(host: host, width: 1000, height: 800)
            host.time = 1
            runtime.renderFrame()
            guard let title = frames["Settings"], let segment = frames["DOM"],
                  let panel = panelFrame, panel.contains(segment) else {
                failures += 1
                print("FAIL sheet content missing: \(host.output)")
                return
            }
            if panel.width != 580 || panel.height != 660 || abs(panel.midX - 500) > 1 || abs(panel.midY - 400) > 1 {
                failures += 1
                print("FAIL regular sheet should be a centred form: \(panel)")
            }
            @MainActor func tap(_ x: Double, _ y: Double) {
                for kind in [0, 1] { runtime.pointerEvent(kind: kind, x: x, y: y) }
            }
            tap(Double(title.midX), Double(title.midY))
            if !showing { failures += 1; print("FAIL sheet title dismissed the sheet") }
            tap(Double(panel.minX) + 5, Double(segment.midY))
            if !showing || choice != "metal" {
                failures += 1
                print("FAIL sheet padding dismissed the sheet or changed the selection")
            }
            tap(Double(segment.midX), Double(segment.midY))
            runtime.renderFrame()
            if !showing || choice != "component" {
                failures += 1
                print("FAIL sheet segment did not select and stay open: \(choice), \(showing)")
            }
            // A pending panel tap must yield to the Form's scroll gesture.
            if let label = frames["Static label"], let marker = frames["Scroll marker"] {
                frames.removeAll()
                let x = Double(label.midX)
                let y = Double(label.midY)
                runtime.pointerEvent(kind: 0, x: x, y: y)
                runtime.pointerEvent(kind: 2, x: x, y: y - 40)
                runtime.pointerEvent(kind: 1, x: x, y: y - 40)
                runtime.renderFrame()
                if !showing || choice != "component" || (frames["Scroll marker"]?.midY ?? marker.midY) >= marker.midY {
                    failures += 1
                    print("FAIL sheet drag from a static label did not scroll independently")
                }
            } else {
                failures += 1
                print("FAIL missing sheet scroll fixture")
            }
            let views = runtime.layoutPresentations().enumerated().flatMap { index, tree in
                laidOutViews(tree, layer: index + 1)
            }
            let pickers = views.filter { $0.kind == "picker" }
            if pickers.count != 1 || pickers.first?.layer != 1 || pickers.first?.frame.isEmpty != false {
                failures += 1
                print("FAIL sheet Picker must have one placed record on layer one")
            }
            if views.contains(where: {
                $0.kind == "button" && $0.label.contains("Settings") && $0.label.contains("DOM")
            }) {
                failures += 1
                print("FAIL sheet panel exposed as a button")
            }
            tap(10, 10)
            if showing { failures += 1; print("FAIL outside tap did not dismiss the sheet") }
        }
    }

    static func main() {
        check("textStack", snapshot(VStack(spacing: 8) {
            Text("Hello")
            Text("World")
        }, 200, 120), GOLDEN_textStack)

        check("paddedBackground", snapshot(
            Text("Hi").padding(12).background(Color.blue), 200, 80), GOLDEN_paddedBackground)

        check("shapeInFrame", snapshot(
            Circle().fill(Color.red).frame(width: 40, height: 40), 100, 100), GOLDEN_shapeInFrame)

        check("fadedMaterial", snapshot(
            Capsule().fill(.thinMaterial).opacity(0.5), 100, 44),
            "fillRect (0,0,100,44) r22 #ffffff5c")

        check("linearGradient", snapshot(
            Capsule().fill(LinearGradient(colors: [.red, .blue], startPoint: .leading, endPoint: .trailing)),
            100, 44), "gradient (0,0,100,44) r22")

        check("hstackSpacer", snapshot(HStack {
            Text("A")
            Spacer()
            Text("B")
        }, 200, 44), GOLDEN_hstackSpacer)

        checkSymbolDrawing()
        checkNavigationChrome()
        checkNarrowSymbolRow()
        checkLongTokenDoesntStretchColumn()
        checkFixedSizeTakesIdealWidth()
        checkViewThatFits()
        checkRepresentableFillsItsFrame()
        checkImageClip()
        checkClippedMaterials()
        checkBlurBounds()
        checkEditorLayout()
        checkTextFaces()
        checkScrollIndicators()
        checkSidebarToggle()
        checkOverlaySidebar()
        checkSplitTitle()
        checkSidebarRows()
        checkButtonDrift()
        checkPresentedTitle()
        checkCoveredDetail()
        checkSheetDrag()
        checkSheetTaps()
        checkPresentedTaps()
        checkColumns()
        checkMenuParts()
        checkControlGroupInMenu()

        if failures > 0 {
            print("FAILED: \(failures) snapshot check(s)")
            exit(1)
        }
        print("OK: all snapshot checks passed")
    }

    // Scroll the same retained tree, as a GPU host does between patches.
    @MainActor
    static func checkNavigationChrome() {
        let runtime = Runtime()
        Runtime.run(in: runtime) {
            let renderer = RetainedChromeRenderer()
            Renderer.bind(renderer)
            let host = RecordingHost()
            var taps = 0
            runtime.installRootView {
                NavigationStack {
                    ScrollView { Color.blue.frame(height: 800) }
                        .navigationTitle("Catalog")
                        .toolbar {
                            ToolbarItem(placement: .navigation) {
                                Button { taps += 1 } label: { Label("Settings", systemImage: "gearshape") }
                            }
                        }
                }
            }
            runtime.start(host: host, width: 320, height: 400)
            guard let tree = renderer.tree else {
                failures += 1
                print("FAIL no navigation tree")
                return
            }
            @MainActor func frame() -> Int {
                let start = host.lines.count
                runtime.drawTree(root: tree)
                let title = host.lines.dropFirst(start).first {
                    $0.hasPrefix("text \"Catalog\"") && $0.contains(" s17 ")
                }
                return title.flatMap { Int($0.suffix(2), radix: 16) } ?? -1
            }
            let rest = frame()
            runtime.wheelEvent(x: 150, y: 180, deltaX: 0, deltaY: 24)
            let half = frame()
            runtime.wheelEvent(x: 150, y: 180, deltaX: 0, deltaY: 24)
            let full = frame()
            runtime.wheelEvent(x: 150, y: 180, deltaX: 0, deltaY: -48)
            let back = frame()
            guard rest == 0, half > 0, full > half, back == 0,
                  host.strokes.count == 4, let gear = host.strokes.first,
                  abs(gear.width * 10 - 20) < 0.001,
                  host.strokes.allSatisfy({ $0.points == gear.points && $0.tint == gear.tint }),
                  let left = gear.points.map({ $0.x }).min(), let right = gear.points.map({ $0.x }).max(),
                  let top = gear.points.map({ $0.y }).min(), let bottom = gear.points.map({ $0.y }).max() else {
                failures += 1
                print("FAIL inline title alpha or gear changed during scroll: \(rest), \(half), \(full), \(back)\n\(host.output)")
                return
            }
            for kind in [0, 1] {
                runtime.pointerEvent(kind: kind, x: Double(left + right) / 2, y: Double(top + bottom) / 2)
            }
            if taps != 1 {
                failures += 1
                print("FAIL gear did not route exactly one toolbar tap")
            }
        }
    }

    @MainActor
    static func checkSymbolDrawing() {
        func row(_ icon: some View) -> RecordingHost {
            let host = RecordingHost()
            renderViewOnce(HStack(spacing: 4) {
                Image(systemName: "plus")
                icon.foregroundColor(.red)
                Text("Bluetooth")
            }, width: 240, height: 60, host: host)
            return host
        }
        let glyph = "\u{1F4E1}"
        let reference = row(Text(glyph))
        // These images used to render as a replacement character or as
        // emoji, so a foreground colour could not reliably tint them.
        for name in ["folder", "trash", "paperplane", "magnifyingglass",
                     "star.fill", "heart.fill", "bolt.fill", "cloud.sun.fill", "leaf.fill"] {
            let actual = row(Image(systemName: name).font(.system(size: 22)))
            let filled = name.hasSuffix(".fill")
            if actual.textFrames.count != 2 || actual.fills.count != (filled ? 1 : 0)
                || actual.strokes.count != (filled ? 0 : 1)
                || (actual.fills.first ?? actual.strokes.first?.tint) != reference.textTints[glyph] {
                failures += 1
                print("FAIL \(name) should be a tinted vector image")
            }
        }
        for size in [12, 17, 28, 44] {
            let actual = row(Image(systemName: "folder").font(.system(size: CGFloat(size))))
            guard let first = actual.textFrames["+"], let next = actual.textFrames["Bluetooth"],
                  let outline = actual.strokes.first, outline.subpathCount == 2,
                  abs(next.minX - first.maxX - 8 - (CGFloat(size) * 1.2).rounded()) < 1 else {
                failures += 1
                print("FAIL folder at \(size) pt")
                continue
            }
        }
        // The project icon must draw as separate dashes, never the
        // replacement character used for an unknown symbol.
        let project = row(Image(systemName: "app.dashed").font(.system(size: 17)))
        if project.textFrames["\u{FFFD}"] != nil || project.strokes.count != 1 ||
            project.strokes.first?.subpathCount != 12 {
            failures += 1
            print("FAIL dashed project icon")
        }
        // Native SwiftUI gearshape frames at 1×. The bar item above pins
        // the 17 pt medium case exactly. Allow one point at other sizes.
        let gears: [(CGFloat, Image.Scale, CGFloat, CGFloat)] = [
            (13, .small, 13, 13), (13, .medium, 16, 16), (13, .large, 20, 20),
            (17, .small, 17, 17), (17, .medium, 20, 20), (17, .large, 27, 27),
            (24, .small, 24, 24), (24, .medium, 30, 30), (24, .large, 39, 38),
        ]
        for (size, scale, width, height) in gears {
            let actual = row(Image(systemName: "gearshape").font(.system(size: size)).imageScale(scale))
            // The path's stroke is one tenth of the shorter dimension.
            guard let plus = actual.textFrames["+"], let label = actual.textFrames["Bluetooth"],
                  let stroke = actual.strokes.first, actual.strokes.count == 1,
                  abs(label.minX - plus.maxX - 8 - width) < 1.001,
                  abs(CGFloat(stroke.width) * 10 - height) < 1.001 else {
                failures += 1
                print("FAIL gear frame at \(size) pt, \(scale)")
                continue
            }
        }
        // macOS SwiftUI at 1×, in points. The plus still uses text metrics.
        let cases: [(CGFloat, Image.Scale, CGFloat, CGFloat)] = [
            (13, .small, 13, 12), (13, .medium, 16, 14), (13, .large, 19, 18),
            (17, .small, 17, 15), (17, .medium, 20, 18), (17, .large, 27, 24),
            (24, .small, 24, 22), (24, .medium, 29, 26), (24, .large, 38, 34),
        ]
        for (size, scale, width, height) in cases {
            let actual = row(Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: size)).imageScale(scale))
            guard reference.strokes.isEmpty, actual.textFrames[glyph] == nil,
                  let plus = actual.textFrames["+"], let label = actual.textFrames["Bluetooth"],
                  label.height == reference.textFrames["Bluetooth"]?.height,
                  actual.strokes.count == 1, let stroke = actual.strokes.first,
                  stroke.tint == reference.textTints[glyph], stroke.width > 0 else {
                failures += 1
                print("FAIL antenna: expected one tinted path, unchanged text height and fallback plus")
                continue
            }
            // Subtract the two four-point gaps. The centred path fills the
            // shorter dimension of the image, including the round caps.
            let advance = label.minX - plus.maxX - 8
            let xs = stroke.points.map { $0.x }, ys = stroke.points.map { $0.y }
            guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max(),
                  abs(advance - width) < 1.001, abs(advance - advance.rounded()) < 0.001,
                  abs(bottom - top + CGFloat(stroke.width) - height) < 1.001,
                  abs((right - left) - (bottom - top)) < 0.001,
                  abs(left + right - plus.maxX - label.minX) < 0.001,
                  abs(top + bottom - 2 * label.midY) < 0.001 else {
                failures += 1
                print("FAIL antenna frame at \(size) pt, \(scale), advance \(advance)")
                continue
            }
        }
    }

    // A tight Grid asks for each column's minimum width. The antenna
    // needs its full 20 pt advance even when the adjacent word overflows.
    @MainActor
    static func checkNarrowSymbolRow() {
        let host = RecordingHost()
        renderViewOnce(Grid(horizontalSpacing: 4) {
            GridRow {
                Image(systemName: "antenna.radiowaves.left.and.right").font(.system(size: 17))
                Text("Bluetooth").font(.system(size: 17))
            }
        }, width: 80, height: 60, host: host)
        guard let label = host.textFrames["Bluetooth"], let stroke = host.strokes.first,
              let left = stroke.points.map({ $0.x }).min(), let right = stroke.points.map({ $0.x }).max(),
              abs(label.minX - (left + right) / 2 - 14) < 0.001 else {
            failures += 1
            print("FAIL narrow grid: expected half the antenna advance plus four points before Bluetooth")
            return
        }
    }

    @MainActor
    static func checkImageClip() {
        let image = Image("logo").resizable().scaledToFit()
            .frame(width: 72, height: 72).padding(8)
        let host = RecordingHost()
        renderViewOnce(image.background(Color.blue).clipShape(Circle()), width: 88, height: 88, host: host)
        guard let clip = host.lines.firstIndex(of: "pushClip (0,0,88,88) r9999"),
              let draw = host.lines.firstIndex(where: { $0.hasPrefix("image logo dest(8,8,72,72)") }),
              let pop = host.lines.lastIndex(of: "popClip"), clip < draw, draw < pop else {
            failures += 1
            print("FAIL padded image must draw inside the outer circle\n\(host.output)")
            return
        }
        let fill = RecordingHost()
        renderViewOnce(image.background(Circle().fill(Color.blue)), width: 88, height: 88, host: fill)
        if fill.lines.contains(where: { $0.hasPrefix("pushClip ") }) {
            failures += 1
            print("FAIL a background alone clipped the image\n\(fill.output)")
        }
    }

    @MainActor
    static func checkEditorLayout() {
        let host = RecordingHost()
        renderViewOnce(VStack(spacing: 4) {
            Color.blue.frame(height: 20)
            TextEditor(text: .constant("Notes"))
        }, width: 200, height: 160, host: host)
        let lines = host.lines
        guard lines.contains(where: { $0.hasPrefix("fillRect (0,24,200,136) r6 ") }),
              let clip = lines.firstIndex(of: "pushClip (8,31,184,122) r0"),
              clip + 2 < lines.count,
              lines[clip + 1].hasPrefix("text \"Notes\" (8,31,184,22.1) "),
              lines[clip + 2] == "popClip" else {
            failures += 1
            print("FAIL editor should fill the remaining height and clip a top-aligned preview\n\(host.output)")
            return
        }
        let field = snapshot(TextField("Field", text: .constant("")), 200, 160)
        if !field.split(separator: "\n").contains(where: { $0.hasPrefix("fillRect ") && $0.contains(",200,36.1) r6 ") }) {
            failures += 1
            print("FAIL single-line field changed height\n\(field)")
        }
    }

    // `.fixedSize()` lays text out at its ideal width even where less is
    // offered — how a view measures a run of characters (a terminal's cell)
    // inside a narrow frame — while the same text without it wraps to fit.
    @MainActor
    static func checkFixedSizeTakesIdealWidth() {
        func widths(_ view: some View) -> [Double] {
            let host = RecordingHost()
            renderViewOnce(view, width: 100, height: 200, host: host)
            return host.lines.filter { $0.hasPrefix("text ") }.compactMap { line in
                let rect = line.drop(while: { $0 != "(" }).dropFirst().prefix(while: { $0 != ")" })
                let parts = rect.split(separator: ",").map { Double($0) ?? 0 }
                return parts.count >= 3 ? parts[2] : nil
            }
        }
        let run = String(repeating: "M", count: 20)
        let fixed = widths(Text(run).lineLimit(1).fixedSize().frame(width: 60))
        let free = widths(Text(run).lineLimit(1).frame(width: 60))
        if fixed.first.map({ $0 < 120 }) ?? true {
            failures += 1
            print("FAIL fixedSize: text kept to the 60 pt frame: \(fixed)")
        }
        if free.first.map({ $0 > 62 }) ?? true {
            failures += 1
            print("FAIL fixedSize: without it the text should fit the frame: \(free)")
        }
    }

    // `ViewThatFits(in: .horizontal)`: the first view whose ideal width fits
    // what is offered, else the last (AgentUI's pictures: a row when they
    // fit, a carousel when not); only the one chosen is drawn.
    @MainActor
    static func checkViewThatFits() {
        func drawn(_ width: Double) -> [String] {
            let host = RecordingHost()
            renderViewOnce(ViewThatFits(in: .horizontal) {
                HStack { Text("one"); Text("two"); Text("three") }
                Text("short")
            }, width: width, height: 100, host: host)
            return host.lines.filter { $0.hasPrefix("text ") }.map { String($0.split(separator: "\"")[1]) }
        }
        // The row's ideal width: 13 characters at 17 × 0.6, and two gaps of 8.
        let wide = drawn(300), narrow = drawn(100)
        if wide != ["one", "two", "three"] {
            failures += 1
            print("FAIL viewThatFits: 300 wide should show the row: \(wide)")
        }
        if narrow != ["short"] {
            failures += 1
            print("FAIL viewThatFits: 100 wide should show the last view: \(narrow)")
        }
    }

    // An app's own representable (a host view of a kind the app registers)
    // fills the frame it's given, as a UIViewRepresentable does; Isomer's
    // Picker keeps its own height, as Apple's does.
    @MainActor
    static func checkRepresentableFillsItsFrame() {
        func heights(_ view: some View) -> [String: Double] {
            let host = RecordingHost()
            renderViewOnce(view, width: 400, height: 600, host: host)
            var found: [String: Double] = [:]
            for line in host.lines where line.hasPrefix("hostViews ") {
                let json = Data(line.dropFirst("hostViews ".count).utf8)
                let entries = (try? JSONSerialization.jsonObject(with: json)) as? [[String: Any]] ?? []
                for entry in entries {
                    if let kind = entry["kind"] as? String, let h = entry["h"] as? Double { found[kind] = h }
                }
            }
            return found
        }
        let drawn = heights(VStack {
            HostViewPrimitive(kind: "appSurface", parameters: [:], value: "", onChange: { _ in })
                .frame(width: 200, height: 200)
            Picker("Pick", selection: .constant(0)) { Text("A").tag(0) }
                .frame(height: 200)
        })
        let surfaceHeight: Double = drawn["appSurface"] ?? -1
        if surfaceHeight != 200 {
            failures += 1
            print("FAIL representableFills: an app's representable framed 200 high is \(surfaceHeight) high (-1: missing)")
        }
        if let picker = drawn["picker"], picker >= 200 {
            failures += 1
            print("FAIL representableFills: a Picker should keep its height, not fill the frame: \(picker)")
        }
    }

    // A long unbreakable token must not widen the column past the proposal.
    @MainActor
    static func checkLongTokenDoesntStretchColumn() {
        let view = VStack(alignment: .leading) {
            Text("https://example.com/a-very-long-unbreakable-url-that-would-overflow-the-line")
            Text("Short")
        }
        let host = RecordingHost()
        renderViewOnce(view, width: 200, height: 200, host: host)
        for line in host.lines where line.hasPrefix("text ") {
            let rect = line.drop(while: { $0 != "(" }).dropFirst().prefix(while: { $0 != ")" })
            let parts = rect.split(separator: ",").map { Double($0) ?? 0 }
            if parts.count >= 3, parts[0] + parts[2] > 201 {
                failures += 1
                print("FAIL longToken: text overflows: \(line)")
            }
        }
    }
}

// MARK: - Goldens (regenerate with ISO_RECORD=1)

private let GOLDEN_textStack = """
text "Hello" (74.5,33.9,51,22.1) s17 w400 #000000d9
text "World" (74.5,64,51,22.1) s17 w400 #000000d9
"""

private let GOLDEN_paddedBackground = """
fillRect (77.8,17,44.4,46.1) r0 #0088ffff
text "Hi" (89.8,29,20.4,22.1) s17 w400 #000000d9
"""

private let GOLDEN_shapeInFrame = """
fillRect (30,30,40,40) r20 #ff383cff
"""

private let GOLDEN_hstackSpacer = """
text "A" (0,11,10.2,22.1) s17 w400 #000000d9
text "B" (189.8,11,10.2,22.1) s17 w400 #000000d9
"""
