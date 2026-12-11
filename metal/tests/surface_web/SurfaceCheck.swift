// QuartzCore's surface on a page's canvas, end to end (P8, step 1): a
// CAMetalDisplayLink's frames drawn to the canvas on CACurrentMediaTime's
// clock, a second drawable in a frame refused and one kept past its frame
// too, the canvas's size and scale (followed until the app sets a size, and
// a size set mid-frame applied from the next), IsomerSurfaceInput's pointer
// and wheel events with their coalesced counts, a pause, a frame rate asked
// for, a hidden page shown again without a burst, and the handler gone with
// its surface; and C++ on a second canvas, through metal-cpp's
// CA::MetalLayer and Isomer's display link and input (P8, step 2). The
// page (app.ts) drives it and checks what `surfaceCheckState` says;
// tools/metal/run_metal_check.js runs the page in headless Chrome.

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
    /// targetTimestamp less CACurrentMediaTime() at the last frame: small
    /// and positive when both are on one clock.
    var clockSkew: Double = .nan
    /// The last frame's drawable, kept past its task (to see it refused).
    var kept: (any CAMetalDrawable)?
    /// A drawableSize to set in the next frame, between nextDrawable and
    /// commit; then the texture widths of that frame and the one after.
    var resizeInFrame: CGSize?
    var resizeWidths: [Int] = []
    var watchResizeFrames = 0

    init(layer: CAMetalLayer, queue: any MTLCommandQueue) {
        self.layer = layer
        self.queue = queue
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        frames += 1
        if update.targetTimestamp <= lastTimestamp { timestampsIncrease = false }
        lastTimestamp = update.targetTimestamp
        clockSkew = update.targetTimestamp - CACurrentMediaTime()
        if secondDrawableNil == nil { secondDrawableNil = layer.nextDrawable() == nil }
        kept = update.drawable
        if watchResizeFrames > 0 {
            resizeWidths.append(update.drawable.texture.width)
            watchResizeFrames -= 1
        }
        if let size = resizeInFrame {
            resizeInFrame = nil
            layer.drawableSize = size
            watchResizeFrames = 1
            resizeWidths = [update.drawable.texture.width]
        }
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
        case .pointer(let phase, let id, let x, let y, let kind, let buttons, _, let modifiers, let coalesced):
            made.events.append(
                "pointer \(phase) \(id) \(Int(x.rounded())),\(Int(y.rounded())) \(kind) b\(buttons) m\(modifiers.rawValue) c\(coalesced)")
        case .wheel(let dx, let dy, let x, let y, let modifiers):
            made.events.append("wheel \(Int(dx.rounded())),\(Int(dy.rounded())) at \(Int(x.rounded())),\(Int(y.rounded())) m\(modifiers.rawValue)")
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
        "clockSkew=\(checker.clockSkew)",
        "resizeWidths=\(checker.resizeWidths.map(String.init).joined(separator: ","))",
    ].joined(separator: "\n")
}

/// In a task of its own (not a frame's): whether a drawable is free again
/// ("drawable", presented at once) or not ("nil").
@ExportedFunction
public func surfaceCheckDrawableLater() -> String {
    guard let checker, let drawable = checker.layer.nextDrawable() else { return "nil" }
    present(drawable, checker.queue)
    return "drawable"
}

/// Renders into the last frame's drawable in a later task and presents it:
/// the page refuses it (its staleDrawables count goes up).
@ExportedFunction
public func surfaceCheckPresentStale() -> String {
    guard let checker, let drawable = checker.kept else { return "none kept" }
    present(drawable, checker.queue)
    return "presented"
}

/// In the next frame, drawableSize set to width × height between that
/// frame's nextDrawable and its commit.
@ExportedFunction
public func surfaceCheckResizeInFrame(width: Double, height: Double) {
    checker?.resizeInFrame = CGSize(width: width, height: height)
}

/// Clears `drawable` and presents it.
private func present(_ drawable: any CAMetalDrawable, _ queue: any MTLCommandQueue) {
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
        return
    }
    encoder.endEncoding()
    buffer.present(drawable)
    buffer.commit()
}

/// Whether surface 1 still has an input handler (the page's removeSurface
/// takes it away).
@ExportedFunction
public func surfaceCheckHasHandler() -> Bool {
    IsomerSurfaceInput.hasHandler(surface: 1)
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
public func surfaceCheckCppResume() {
    isomer_metal_cpp_surface_resume()
}

/// How the C++ frames present: 0 before commit, 1 the drawable's present()
/// after commit, 2 presentDrawable after commit (refused).
@ExportedFunction
public func surfaceCheckCppMode(mode: Int32) {
    isomer_metal_cpp_surface_mode(mode)
}

/// A C++ input handler that removes itself on a pointer's end.
@ExportedFunction
public func surfaceCheckCppRemoveHandlerOnEnd() {
    isomer_metal_cpp_surface_remove_handler_on_end()
}

/// A C++ display link that destroys itself from inside its third frame.
@ExportedFunction
public func surfaceCheckCppSelfDestroyingLink() {
    isomer_metal_cpp_surface_self_destroying_link()
}

/// Whether `surface` has an input handler.
@ExportedFunction
public func surfaceCheckHasHandlerOn(surface: Int32) -> Bool {
    IsomerSurfaceInput.hasHandler(surface: surface)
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
