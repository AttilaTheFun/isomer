package import IsomerMetalDrawing
@testable import IsomerSwiftUICore
@testable import IsomerGPUTreeView
import Metal
import XCTest

// iOS can move an unobstructed capsule and its label to layers above Metal.
// Compare the actual render target with the same scene forced into the pass.
// Also check the layer queue, since readback alone cannot see a stray layer.
final class CapsuleTests: XCTestCase {
    @MainActor
    func testBodyMeasurementAfterChangingOnlyDisplayScale() {
        let runtime = Runtime()
        let services = GPUTreeServicesHost()
        runtime.host = services
        Runtime.run(in: runtime) {
            services.displayScale = { 3 }
            runtime.displayScale = 3
            let initial = runtime.cachedMeasure(text: "Bluetooth", font: .body, wrapWidth: nil)
            services.displayScale = { 1 }
            runtime.displayScale = 1
            let fresh = services.measureText("Bluetooth", fontSize: Font.body.size, weight: 400,
                                             family: nil, design: "body", wrapWidth: nil)
            XCTAssertNotEqual(initial.height, fresh.height)
            XCTAssertEqual(runtime.cachedMeasure(text: "Bluetooth", font: .body, wrapWidth: nil), fresh)
        }
    }

    @MainActor
    func testCompactNavigationReservesOnlyTheLargeTitleRow() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("floating iOS navigation") }
        let surface = try XCTUnwrap(MetalKitSurface())
        let services = GPUTreeServicesHost()
        let renderer = MetalRenderer(services: services, surface: surface, componentStyle: .swiftUI)

        @MainActor
        func layout(_ title: String, inline: Bool = false, hidden: Bool = false,
                    horizontal: UserInterfaceSizeClass? = nil, scale: Double,
                    linked: Bool = false) throws -> CGFloat {
            let runtime = Runtime()
            runtime.displayScale = linked ? 1 : scale
            surface.displayScale = scale
            services.displayScale = { scale }
            return try Runtime.run(in: runtime) {
                Renderer.bind(renderer)
                runtime.setHostSizeClasses(horizontal: horizontal, vertical: .regular)
                runtime.installRootView {
                    NavigationStack {
                        ScrollView { Text("First item") }
                            .navigationTitle(title)
                            .navigationBarTitleDisplayMode(inline ? .inline : .large)
                            .toolbar(hidden ? .hidden : .visible, for: .navigationBar)
                    }
                }
                Renderer.integrationMode = .app
                runtime.start(host: renderer, width: 360, height: 780)
                let tree = try XCTUnwrap(runtime.retainedTree)
                @MainActor
                func measure(_ drawing: Runtime, _ tree: RenderNode, at scale: Double) throws -> CGFloat {
                    surface.displayScale = scale
                    services.displayScale = { scale }
                    drawing.displayScale = scale
                    _ = drawing.layoutTree(root: tree)
                    let scroll = try XCTUnwrap(firstVerticalScroll(tree))
                    let content = try XCTUnwrap(scroll.children.first)
                    XCTAssertEqual(scroll.frame.minY, hidden ? 0 : 44, accuracy: 0.01)
                    if inline || hidden { return content.frame.minY }
                    let row = try XCTUnwrap(content.children.first)
                    let heading = try XCTUnwrap(row.children.first)
                    let first = try XCTUnwrap(content.children.last)
                    XCTAssertEqual(heading.frame.minX, 16, accuracy: 0.01)
                    let offset: CGFloat = horizontal == .regular ? 0 : 1.0 / CGFloat(scale)
                    XCTAssertEqual(heading.frame.maxY + 8, first.frame.minY + offset, accuracy: 0.01)
                    return first.frame.minY
                }

                if !linked { return try measure(runtime, tree, at: scale) }
                // Like the Storybook host, draw a linked feature's tree on a separate root.
                let bytes = FlatTreeEncoder().encodePatch(root: tree)
                let drawing = Runtime()
                return try Runtime.run(in: drawing) {
                    Renderer.bind(renderer)
                    drawing.start(host: renderer, width: 360, height: 780)
                    let decoder = FlatTreeDecoder { _, _ in }
                    let decoded = decoder.prepareForDrawing(decoder.applyPatch(bytes: bytes, to: nil))
                    let result = try measure(drawing, decoded, at: scale)
                    // The retained tree must also follow a change of screen scale.
                    XCTAssertEqual(try measure(drawing, decoded, at: scale == 2 ? 3 : 2), result, accuracy: 0.01)
                    return result
                }
            }
        }

        for scale in [2.0, 3.0] {
            let inline = try layout("Library", inline: true, scale: scale)
            let large = try layout("Library", scale: scale)
            XCTAssertEqual(try layout("Library", hidden: true, scale: scale), 0, accuracy: 0.01)
            XCTAssertEqual(try layout("Library", scale: scale, linked: true), large, accuracy: 0.01)
            XCTAssertEqual(inline, 44, accuracy: 0.01)
            XCTAssertEqual(large - inline, 62, accuracy: 0.01)
            // A regular-width host overrides the fallback for a narrow canvas.
            let regular = try layout("Library", horizontal: .regular, scale: scale)
            XCTAssertLessThan(regular, large)
            XCTAssertGreaterThan(try layout(String(repeating: "Long title ", count: 4), scale: scale), large)
        }
    }

    private enum Scene { case uncovered, alert, scroll }

    @MainActor
    private func picture(_ scene: Scene, presenting: Bool) throws -> [UInt8] {
        guard #available(iOS 26, *) else { throw XCTSkip("capsule buttons require iOS 26") }
        let surface = try XCTUnwrap(MetalKitSurface())
        let services = GPUTreeServicesHost()
        surface.displayScale = 3
        services.displayScale = { 3 }
        let renderer = MetalRenderer(services: services, surface: surface, componentStyle: .swiftUI)
        renderer.presentsCapsules = presenting
        let runtime = Runtime()
        runtime.displayScale = 3
        return Runtime.run(in: runtime) {
            Renderer.bind(renderer)
            runtime.installRootView {
                let button = Button("Continue") {}.buttonStyle(.borderedProminent)
                switch scene {
                case .uncovered:
                    return button
                case .alert:
                    return button.alert("Continue?", isPresented: .constant(true)) {
                        Button("Cancel") {}
                    }
                case .scroll:
                    return ScrollView(showsIndicators: false) {
                        VStack(spacing: 0) {
                            // Begin fully inside the viewport, including the outer edge.
                            Spacer().frame(height: 10)
                            button
                            Spacer().frame(height: 300)
                        }
                    }.frame(width: 200, height: 100)
                }
            }
            // installRootView selects embedded mode. Metal owns the full surface here.
            Renderer.integrationMode = .app
            func frame(_ draw: () -> Void) -> [UInt8] {
                surface.pipelines.renderOffscreen(width: 960, height: 720,
                    clear: MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)) { pass in
                    surface.currentPass = pass
                    draw()
                    surface.currentPass = nil
                }
            }
            let first = frame { runtime.start(host: renderer, width: 320, height: 240) }
            XCTAssertEqual(first.count, 960 * 720 * 4)
            if presenting && scene != .alert {
                XCTAssertEqual(renderer.capsules.count, 1)
                XCTAssertEqual(renderer.capsules.first?.labels.count, 1)
            }
            switch scene {
            case .uncovered:
                return first
            case .alert:
                // Finish the presentation deterministically, without sleeping.
                XCTAssertEqual(runtime.presentationStart.count, 1)
                runtime.presentationStart = runtime.presentationStart.mapValues { $0 - 1 }
            case .scroll:
                runtime.wheelEvent(x: 160, y: 120, deltaX: 0, deltaY: 27)
            }
            let pixels = frame { runtime.renderFrame() }
            XCTAssertTrue(renderer.capsules.isEmpty)
            XCTAssertEqual(pixels.count, first.count)
            return pixels
        }
    }

    // Count scanlines containing the prominent blue fill, ignoring the title.
    private func blueRows(_ pixels: [UInt8]) -> [Int] {
        guard pixels.count == 960 * 720 * 4 else { return [] }
        return (0..<720).filter { y in
            let start = 4 * 960 * y
            // A blue alert action alone cannot fill a 40 pt band.
            var blue = 0
            for i in stride(from: start, to: start + 4 * 960, by: 4) {
                if pixels[i] < 40 && pixels[i + 2] > 220 { blue += 1 }
            }
            return blue >= 120
        }
    }

    @MainActor
    func testAlertCoversProminentButton() throws {
        let button = try picture(.uncovered, presenting: false)
        XCTAssertGreaterThan(blueRows(button).count, 80)
        let deferred = try picture(.uncovered, presenting: true)
        XCTAssertTrue(blueRows(deferred).isEmpty)
        let reference = try picture(.alert, presenting: false)
        XCTAssertTrue(blueRows(reference).isEmpty)
        let presented = try picture(.alert, presenting: true)
        XCTAssertTrue(reference == presented, "alert differs from in-pass drawing")
    }

    @MainActor
    func testScrollClipsHalfOfProminentButton() throws {
        let reference = try picture(.scroll, presenting: false)
        let rows = blueRows(reference)
        // The 100 pt viewport starts at y=70. About 17 pt remain visible.
        XCTAssertEqual(rows.first, 210)
        XCTAssertTrue((45...60).contains(rows.count), "visible rows: \(rows.count)")
        let presented = try picture(.scroll, presenting: true)
        XCTAssertTrue(reference == presented, "scroll differs from in-pass drawing")
    }
}
