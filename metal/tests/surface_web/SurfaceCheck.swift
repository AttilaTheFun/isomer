// QuartzCore's surface on a page's canvas, end to end (P8, step 1): a
// CAMetalDisplayLink's frames drawn to the canvas, a second drawable in a
// frame refused, the canvas's size and scale, IsomerSurfaceInput's pointer
// and wheel events, a resize, a pause, a frame rate asked for, and a hidden
// page shown again without a burst; and C++ on a second canvas, through
// metal-cpp's CA::MetalLayer and Isomer's display link and input (P8, step
// 2). The page (app.ts) drives it and checks what
// `surfaceCheckState` says; tools/metal/run_metal_check.js runs the page in
// headless Chrome.

import Foundation
import IsomerFFI
import IsomerMetalWeb
import IsomerSurfaceInput
import Metal
import MetalCppSurfaceCheck
import QuartzCore

/// What the check has seen.
private final class Checker: NSObject, CAMetalDisplayLinkDelegate {
    let layer: CAMetalLayer
    let queue: any MTLCommandQueue
    var link: CAMetalDisplayLink?
    var frames = 0
    var timestampsIncrease = true
    var lastTimestamp: Double = -1
    var secondDrawableNil: Bool?
    var events: [String] = []

    init(layer: CAMetalLayer, queue: any MTLCommandQueue) {
        self.layer = layer
        self.queue = queue
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        frames += 1
        if update.targetTimestamp <= lastTimestamp { timestampsIncrease = false }
        lastTimestamp = update.targetTimestamp
        if secondDrawableNil == nil { secondDrawableNil = layer.nextDrawable() == nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = update.drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = frames % 2 == 0
            ? MTLClearColor(red: 0, green: 1, blue: 0, alpha: 1) : MTLClearColor(red: 0, green: 0, blue: 1, alpha: 1)
        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.endEncoding()
        commandBuffer.present(update.drawable)
        commandBuffer.commit()
    }
}

nonisolated(unsafe) private var checker: Checker?

/// Starts the display link on canvas 1, and the input handler.
@ExportedFunction
public func surfaceCheckStart() -> String {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return "no device" }
    let layer = CAMetalLayer(surface: 1)
    layer.device = device
    let made = Checker(layer: layer, queue: queue)
    checker = made
    let link = CAMetalDisplayLink(metalLayer: layer)
    link.delegate = made
    link.add(to: .main, forMode: .default)
    made.link = link
    IsomerSurfaceInput.setHandler(surface: 1) { event in
        switch event {
        case .pointer(let phase, let id, let x, let y, let kind, let buttons, _, let modifiers, _):
            made.events.append("pointer \(phase) \(id) \(Int(x)),\(Int(y)) \(kind) b\(buttons) m\(modifiers.rawValue)")
        case .wheel(let dx, let dy, let x, let y, let modifiers):
            made.events.append("wheel \(Int(dx)),\(Int(dy)) at \(Int(x)),\(Int(y)) m\(modifiers.rawValue)")
        }
    }
    return "started"
}

/// What the check has seen, as "key=value" lines.
@ExportedFunction
public func surfaceCheckState() -> String {
    guard let checker else { return "" }
    let size = checker.layer.drawableSize, bounds = checker.layer.bounds
    return [
        "frames=\(checker.frames)",
        "timestampsIncrease=\(checker.timestampsIncrease)",
        "secondDrawableNil=\(checker.secondDrawableNil.map(String.init) ?? "unknown")",
        "drawableSize=\(Int(size.width))x\(Int(size.height))",
        "bounds=\(Int(bounds.width))x\(Int(bounds.height))",
        "scale=\(checker.layer.contentsScale)",
        "events=\(checker.events.joined(separator: "; "))",
    ].joined(separator: "\n")
}

/// C++ on another surface (metal/cpp/tests/SurfaceTriangle.cpp): its
/// CA::MetalLayer, display link and input handler. "started" or what failed.
@ExportedFunction
public func surfaceCheckCppStart(surface: Int32) -> String {
    isomer_metal_cpp_surface_start(surface).map { String(cString: $0) } ?? "started"
}

/// "frames=N events=E last=…" of the C++ surface.
@ExportedFunction
public func surfaceCheckCppState() -> String {
    String(cString: isomer_metal_cpp_surface_state())
}

@ExportedFunction
public func surfaceCheckCppStop() {
    isomer_metal_cpp_surface_stop()
}

@ExportedFunction
public func surfaceCheckPause(paused: Bool) {
    checker?.link?.isPaused = paused
}

@ExportedFunction
public func surfaceCheckRate(maximum: Double) {
    checker?.link?.preferredFrameRateRange = CAFrameRateRange(minimum: 0, maximum: Float(maximum))
}

@ExportedFunction
public func surfaceCheckSetDrawableSize(width: Double, height: Double) {
    checker?.layer.drawableSize = CGSize(width: width, height: height)
}
