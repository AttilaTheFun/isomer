// Isomer's Metal on a browser's WebGPU, end to end: the Metal checks
// (metal/tests/checks) and a frame drawn to the page's canvas. Each check
// reports "ok …" or "FAIL …"; "done" ends the run
// (tools/metal/run_metal_check.js drives it in headless Chrome).

import IsomerFFI
import IsomerMetalWeb
import Metal
import MetalChecks

@ExportedInterface
public protocol MetalCheckReporter {
    func report(line: String)
}

nonisolated(unsafe) private var reporter: (any MetalCheckReporter)?

@ExportedFunction
public func metalCheckRun(reporter newReporter: any MetalCheckReporter) {
    reporter = newReporter
    runMetalChecks(report: { reporter?.report(line: $0) }) { device, queue in
        checkDrawable(device, queue)
    }
}

/// A frame to the page's canvas (surface 1): cleared to a color the page
/// reads back.
private func checkDrawable(_ device: any MTLDevice, _ queue: any MTLCommandQueue) {
    let layer = IsomerMetalLayer()
    layer.device = device
    guard let drawable = layer.nextDrawable() else {
        metalCheckReport("FAIL drawable: none")
        return
    }
    metalCheckExpect(drawable.texture.width == layer.drawableSize.width, "drawable: the canvas's size")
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
