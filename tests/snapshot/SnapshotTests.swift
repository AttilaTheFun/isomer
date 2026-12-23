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
            let views = runtime.layoutPresentations().flatMap { laidOutViews($0) }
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
        checkEditorLayout()
        checkTextFaces()
        checkSidebarToggle()
        checkSheetTaps()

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
fillRect (77.8,17,44.4,46.1) r0 #007affff
text "Hi" (89.8,29,20.4,22.1) s17 w400 #000000d9
"""

private let GOLDEN_shapeInFrame = """
fillRect (30,30,40,40) r20 #ff3b30ff
"""

private let GOLDEN_hstackSpacer = """
text "A" (0,11,10.2,22.1) s17 w400 #000000d9
text "B" (189.8,11,10.2,22.1) s17 w400 #000000d9
"""
