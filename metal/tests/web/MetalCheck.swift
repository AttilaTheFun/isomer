// Isomer's Metal on a browser's WebGPU, end to end: the Metal checks
// (metal/tests/checks) and a frame drawn to the page's canvas. Each check
// reports "ok …" or "FAIL …"; "done" ends the run
// (tools/metal/run_metal_check.js drives it in headless Chrome).

import IsomerFFI
import IsomerMetalWeb
import Metal
import MetalChecks
import QuartzCore
import MetalCppCheck

@ExportedInterface
public protocol MetalCheckReporter {
    func report(line: String)
}

nonisolated(unsafe) private var reporter: (any MetalCheckReporter)?

@ExportedFunction
public func metalCheckRun(reporter newReporter: any MetalCheckReporter) {
    reporter = newReporter
    // The C++ checks first (metal/cpp/tests: C++ written against metal-cpp's
    // API, through Isomer's headers), then the Swift ones once the C++
    // frame has completed, so that "done" comes last.
    runCppChecks {
        runMetalChecks(report: { reporter?.report(line: $0) }) { device, queue in
            checkDrawable(device, queue)
        }
    }
}

/// The C++ render check's pixels, kept until it answers, and what follows.
private final class CppRender {
    let pixels = UnsafeMutablePointer<UInt8>.allocate(capacity: 64 * 64 * 4)
    let then: () -> Void

    init(then: @escaping () -> Void) { self.then = then }
    deinit { pixels.deallocate() }
}

private func runCppChecks(then: @escaping () -> Void) {
    if let failure = isomer_metal_cpp_ownership_check() {
        reporter?.report(line: "FAIL C++ ownership: \(String(cString: failure))")
    } else {
        reporter?.report(line: "ok C++ ownership: retain, release, autorelease pools, SharedPtr, labels")
    }
    if let failure = isomer_metal_cpp_function_constant_check() {
        reporter?.report(line: "FAIL C++ function constants: \(String(cString: failure))")
    } else {
        reporter?.report(line: "ok C++ function constants: unspecialized, wrong and unsupported types fail, naming the constant")
    }
    let render = CppRender(then: then)
    isomer_metal_cpp_render_check(render.pixels, { context, failure in
        let render = Unmanaged<CppRender>.fromOpaque(context!).takeRetainedValue()
        if let failure {
            reporter?.report(line: "FAIL C++ render: \(String(cString: failure))")
        } else {
            func pixel(_ x: Int, _ y: Int) -> [UInt8] { (0..<4).map { render.pixels[(y * 64 + x) * 4 + $0] } }
            let left = pixel(16, 32)
            let right = pixel(48, 32)
            reporter?.report(line: "\(left == [255, 0, 0, 255] ? "ok" : "FAIL") C++ render: left half red \(left)")
            reporter?.report(line: "\(right == [0, 0, 255, 255] ? "ok" : "FAIL") C++ render: right half the clear color \(right)")
        }
        render.then()
    }, Unmanaged.passRetained(render).toOpaque())
}

/// A frame to the page's canvas (surface 1): cleared to a color the page
/// reads back.
private func checkDrawable(_ device: any MTLDevice, _ queue: any MTLCommandQueue) {
    let layer = IsomerMetalLayer(surface: 1)
    layer.device = device
    guard let drawable = layer.nextDrawable() else {
        metalCheckReport("FAIL drawable: none")
        return
    }
    metalCheckExpect(drawable.texture.width == Int(layer.drawableSize.width), "drawable: the canvas's size")
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 0.5, blue: 0, alpha: 1)
    let commandBuffer = queue.makeCommandBuffer()!
    let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)!
    encoder.endEncoding()
    commandBuffer.present(drawable)
    commandBuffer.commit()
    metalCheckReport("drawn canvas")
}
