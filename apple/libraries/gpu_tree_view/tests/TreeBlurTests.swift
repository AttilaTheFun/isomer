import IsomerSwiftUI
package import IsomerMetalDrawing
import IsomerSwiftUICore
@testable import IsomerGPUTreeView
import Metal
import XCTest

private final class TestSurface: MetalRenderSurface {
    let pass: MetalDrawingPass
    let pipelines: MetalDrawingPipelines
    let canDraw = true
    let deviceGeneration = 0
    var displayScale = 1.0

    init(_ pipelines: MetalDrawingPipelines, _ pass: MetalDrawingPass) {
        self.pipelines = pipelines
        self.pass = pass
    }

    func openPass(width: Double, height: Double) -> MetalDrawingPass? { pass }
    func finishDrawing() {}
    func endFrame() {}
    func upload(width: Int, height: Int, rgba: [UInt8]) -> (any MTLTexture)? {
        pipelines.makeRGBA8Texture(width: width, height: height, rgba: rgba)
    }
    func discard(_ texture: any MTLTexture) {}
}

// A raster with ink to its last row and column, independent of available fonts.
private struct SolidRun: HostBridge {
    func rasterize(_ spec: String) -> [UInt8] {
        [12, 0, 0, 0, 12, 0, 0, 0] + Array(repeating: [UInt8(0), 0, 0, 255], count: 144).flatMap { $0 }
    }
    func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize { .zero }
    func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus { .failed }
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double) {}
    func endTextInput() {}
    func syncHostViews(_ viewsJSON: String) {}
    func scheduleRender() {}
    func log(_ message: String) {}
}

final class TreeBlurTests: XCTestCase {
    @MainActor
    private func draw(pack: Bool? = nil, observe: ((Bool) -> Void)? = nil, _ view: @escaping () -> any View) throws -> [UInt8] {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let pipelines = try XCTUnwrap(MetalDrawingPipelines(device: device))
        return pipelines.renderOffscreen(width: 500, height: 100,
            clear: MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)) { pass in
            let runtime = Runtime()
            Runtime.run(in: runtime) {
                let surface = TestSurface(pipelines, pass)
                let services = GPUTreeServicesHost()
                let renderer = pack.map { MetalRenderer(services: services, surface: surface, packText: $0) }
                    ?? MetalRenderer(services: services, surface: surface)
                renderer.onTextRun = observe
                Renderer.bind(renderer)
                runtime.installRootView(view)
                Renderer.integrationMode = .app
                runtime.start(host: renderer, width: 500, height: 100)
            }
        }
    }

    @MainActor
    func testPackingRespectsTextOverflowTolerance() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let pipelines = try XCTUnwrap(MetalDrawingPipelines(device: device))
        func pixels(_ pack: Bool, width: Double) -> [UInt8] {
            pipelines.renderOffscreen(width: 24, height: 24,
                clear: MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)) { pass in
                let surface = TestSurface(pipelines, pass)
                surface.displayScale = 3
                let renderer = MetalRenderer(services: SolidRun(), surface: surface, packText: pack)
                renderer.beginFrame(width: 8, height: 8)
                renderer.drawText("x", in: .init(x: 1, y: 1, width: width, height: width),
                                  fontSize: 4, weight: 400, color: .init(red: 0, green: 0, blue: 0, opacity: 1))
                renderer.endFrame()
            }
        }
        // At 3x the half-point tolerance can cover a whole device pixel.
        for (width, side) in [(3.6, 12), (3.1, 10)] {
            let reference = pixels(false, width: width)
            XCTAssertEqual(reference.filter { $0 == 0 }.count, side * side * 3)
            XCTAssertTrue(pixels(true, width: width) == reference)
        }
    }

    @MainActor
    func testTextUsesStandaloneTexturesUnlessRequested() throws {
        let words: () -> any View = { HStack { Text("Atlas"); Text("test") }.foregroundColor(.black) }
        var runs: [Bool] = []
        let standard = try draw(observe: { runs.append($0) }, words)
        XCTAssertEqual(runs, [false, false])
        XCTAssertEqual(standard.count, 500 * 100 * 4)
        XCTAssertTrue(standard.contains(0))
        runs.removeAll()
        XCTAssertEqual(try draw(pack: false, observe: { runs.append($0) }, words), standard)
        XCTAssertEqual(runs, [false, false])
        runs.removeAll()
        XCTAssertEqual(try draw(pack: true, observe: { runs.append($0) }, words), standard)
        XCTAssertEqual(runs, [true, true])
    }

    @MainActor
    func testScrollClipsBlurOutputOnly() throws {
        let pixels = try draw {
            ScrollView {
                Rectangle().fill(Color.red).frame(width: 80, height: 40)
                    .cornerRadius(2).offset(y: -20).blur(radius: 5)
            }.frame(width: 80, height: 60)
        }
        guard pixels.count == 500 * 100 * 4 else { return XCTFail("missing readback") }
        func green(_ y: Int) -> UInt8 { pixels[(y * 500 + 250) * 4 + 1] }
        // Half the row is above the scroll. Its colour still contributes
        // to the blur just inside the top edge. Nothing escapes the clip.
        XCTAssertGreaterThan(green(19), 220)
        XCTAssertLessThan(green(20), 100)
        XCTAssertGreaterThan(green(40), green(20))
    }

    @MainActor
    func testBlurFollowsOffsetCircle() throws {
        let pixels = try draw {
            Circle().fill(Color.red).frame(width: 40, height: 40).offset(x: 200).blur(radius: 5)
        }
        guard pixels.count == 500 * 100 * 4 else { return XCTFail("missing readback") }
        func green(_ x: Int) -> UInt8 { pixels[(50 * 500 + x) * 4 + 1] }
        XCTAssertGreaterThan(green(250), 220)
        XCTAssertLessThan(green(450), 100)
        // Light spread outside the shape distinguishes blur from a sharp fallback.
        XCTAssertLessThan(green(472), 215)
        XCTAssertGreaterThan(green(472), green(450))
    }
}
