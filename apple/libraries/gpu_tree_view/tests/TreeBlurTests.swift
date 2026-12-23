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
    let displayScale = 1.0

    init(_ pipelines: MetalDrawingPipelines, _ pass: MetalDrawingPass) {
        self.pipelines = pipelines
        self.pass = pass
    }

    func openPass(width: Double, height: Double) -> MetalDrawingPass? { pass }
    func finishDrawing() {}
    func endFrame() {}
    func upload(width: Int, height: Int, rgba: [UInt8]) -> (any MTLTexture)? { nil }
    func discard(_ texture: any MTLTexture) {}
}

final class TreeBlurTests: XCTestCase {
    @MainActor
    private func draw(_ view: @escaping () -> any View) throws -> [UInt8] {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let pipelines = try XCTUnwrap(MetalDrawingPipelines(device: device))
        return pipelines.renderOffscreen(width: 500, height: 100,
            clear: MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)) { pass in
            let runtime = Runtime()
            Runtime.run(in: runtime) {
                let renderer = MetalRenderer(services: GPUTreeServicesHost(), surface: TestSurface(pipelines, pass))
                Renderer.bind(renderer)
                runtime.installRootView(view)
                Renderer.integrationMode = .app
                runtime.start(host: renderer, width: 500, height: 100)
            }
        }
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
