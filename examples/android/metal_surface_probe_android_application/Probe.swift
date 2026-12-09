// The Metal surface probe's Swift (MainActivity.kt lays its views out): a
// SwiftUI app for the IsomerViews, and for each IsomerMetalSurfaceView a
// CAMetalLayer and CAMetalDisplayLink that clear its drawable to red, green
// and blue in turn, frame by frame. What it sees goes to logcat (tag
// "MetalProbe"); a check reads it. It logs sizes and counts, never where a
// pointer is: a tap is compared with where the check says it tapped
// (`probeExpectTap`) and only the verdict is logged.

import Foundation
import IsomerFFI
import IsomerMetalAndroid
import IsomerSurfaceInput
import Metal
import QuartzCore
import SwiftUI

@main
struct MetalProbeApp: App {
    var body: some Scene {
        WindowGroup {
            ZStack {
                Color(red: 0.1, green: 0.45, blue: 0.3)
                VStack(spacing: 12) {
                    Text("IsomerView").font(.largeTitle).foregroundStyle(.white)
                    Text("the one app, in its own window").foregroundStyle(.white)
                    // Always animating: the view draws every frame.
                    ProgressView()
                }
            }
        }
    }
}

@_extern(c, "__android_log_write")
private func _androidLogWrite(_ priority: Int32, _ tag: UnsafePointer<CChar>, _ message: UnsafePointer<CChar>) -> Int32

@_extern(c, "eglGetCurrentSurface")
private func _eglGetCurrentSurface(_ readDraw: Int32) -> UnsafeMutableRawPointer?

@_extern(c, "eglGetCurrentDisplay")
private func _eglGetCurrentDisplay() -> UnsafeMutableRawPointer?

@_extern(c, "eglQuerySurface")
private func _eglQuerySurface(
    _ display: UnsafeMutableRawPointer?, _ surface: UnsafeMutableRawPointer?, _ attribute: Int32,
    _ value: UnsafeMutablePointer<Int32>) -> UInt32

/// The height in pixels of the window surface current now (0: none).
private func currentSurfaceHeight() -> Int {
    var height: Int32 = 0
    _ = _eglQuerySurface(_eglGetCurrentDisplay(), _eglGetCurrentSurface(0x3059), 0x3056, &height)
    return Int(height)
}

private func log(_ message: String) {
    _ = _androidLogWrite(4, "MetalProbe", message)
}

/// One surface's layer and link, and what its frames saw.
private final class SurfaceProbe: NSObject, CAMetalDisplayLinkDelegate {
    let surface: Int32
    let layer: CAMetalLayer
    var link: CAMetalDisplayLink?
    var device: (any MTLDevice)?
    var queue: (any MTLCommandQueue)?
    var devices = 0
    var frames = 0
    var lastSize = (0, 0)
    /// Frames whose drawable wasn't the layer's bounds times its scale.
    var staleSizes = 0
    /// Presents after which the surface current before wasn't current again.
    var notPutBack = 0
    /// Presents made while another view's window was current (one of
    /// another height): what puts back what was current.
    var fromAnotherWindow = 0
    var lastTimestamp: Double = 0
    var timestampsBackwards = 0

    init(surface: Int32) {
        self.surface = surface
        layer = CAMetalLayer(surface: surface)
        super.init()
        let link = CAMetalDisplayLink(metalLayer: layer)
        link.delegate = self
        link.add(to: .main, forMode: .default)
        self.link = link
        IsomerSurfaceInput.setHandler(surface: surface) { [weak self] event in self?.handle(event) }
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        // A new device after the GL context was lost and made again.
        let current = MTLCreateSystemDefaultDevice()
        if current !== device {
            device = current
            queue = current?.makeCommandQueue()
            layer.device = current
            devices += 1
            log("probe: surface \(surface) device \(devices)")
        }
        frames += 1
        if update.targetTimestamp < lastTimestamp { timestampsBackwards += 1 }
        lastTimestamp = update.targetTimestamp
        let texture = update.drawable.texture
        let size = (texture.width, texture.height)
        let expected = (Int((layer.bounds.width * layer.contentsScale).rounded()),
                        Int((layer.bounds.height * layer.contentsScale).rounded()))
        if abs(size.0 - expected.0) > 1 || abs(size.1 - expected.1) > 1 { staleSizes += 1 }
        if size != lastSize {
            lastSize = size
            log("probe: surface \(surface) frame \(frames) drawable \(size.0)x\(size.1) bounds "
                + "\(Int(layer.bounds.width))x\(Int(layer.bounds.height)) scale \(layer.contentsScale)")
        }
        guard let queue, let buffer = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let colours: [MTLClearColor] = [
            MTLClearColor(red: 1, green: 0, blue: 0, alpha: 1), MTLClearColor(red: 0, green: 1, blue: 0, alpha: 1),
            MTLClearColor(red: 0, green: 0, blue: 1, alpha: 1),
        ]
        pass.colorAttachments[0].clearColor = colours[frames % 3]
        buffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        buffer.present(update.drawable)
        let before = _eglGetCurrentSurface(0x3059)
        if currentSurfaceHeight() != texture.height { fromAnotherWindow += 1 }
        buffer.commit()
        if _eglGetCurrentSurface(0x3059) != before { notPutBack += 1 }
        if frames % 120 == 0 { report() }
    }

    func report() {
        log("probe: surface \(surface) frames \(frames) stale sizes \(staleSizes) not put back \(notPutBack) "
            + "of \(fromAnotherWindow) from another window, timestamps backwards \(timestampsBackwards) "
            + "devices \(devices)")
    }

    /// Where the check tapped, in the view's points: the next began is compared.
    var expectedTap: (x: Double, y: Double)?
    var taps = 0

    func handle(_ event: IsomerSurfaceEvent) {
        guard case .pointer(let phase, _, let x, let y, let kind, _, _, _, _) = event, phase == .began else { return }
        taps += 1
        guard let expected = expectedTap else {
            log("probe: surface \(surface) tap \(taps) (\(kind)), none expected")
            return
        }
        expectedTap = nil
        let off = max(abs(x - expected.x), abs(y - expected.y))
        log("probe: surface \(surface) tap \(taps) \(off <= 1 ? "ok, within a point" : "off by \(Int(off.rounded())) points")")
    }
}

nonisolated(unsafe) private var probes: [Int32: SurfaceProbe] = [:]

/// Starts drawing on the IsomerMetalSurfaceView `surface`.
@ExportedFunction
public func probeStart(surface: Int32) {
    guard probes[surface] == nil else { return }
    probes[surface] = SurfaceProbe(surface: surface)
    log("probe: surface \(surface) started")
}

/// The next tap on `surface` is at (x, y) in its points.
@ExportedFunction
public func probeExpectTap(surface: Int32, x: Double, y: Double) {
    probes[surface]?.expectedTap = (x, y)
}

/// Logs each surface's counts now.
@ExportedFunction
public func probeReport() {
    for probe in probes.values.sorted(by: { $0.surface < $1.surface }) { probe.report() }
}
