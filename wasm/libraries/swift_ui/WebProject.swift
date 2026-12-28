// Linked only by sites that offer a WebGPU canvas to hot projects.
internal import IsomerSwiftUICore
internal import IsomerSwiftUI
package import IsomerWebHost
package import IsomerFFI
import IsomerGPURenderer

@ExportedInterface
package protocol WebProjectEvents {
    func treeEvent(id: String, value: String)
}

// The shell already has Metal, fonts and a runtime. Give a hot project
// its own root and surface on that device, without running @main again.
// The JS host closes this handle on Stop. No patches survive a new Run.
@ExportedInterface
package protocol WebProject {
    func applyPatch(bytes: [UInt8])
    func isoRender()
    func isoResize(width: Double, height: Double)
    func isoSetColorScheme(dark: Bool)
    func isoSetReduceMotion(on: Bool)
    func isoPointerEvent(kind: Int32, x: Double, y: Double)
    func isoWheelEvent(x: Double, y: Double, deltaX: Double, deltaY: Double)
    func isoTextChanged(text: String)
    func isoTextSelectionChanged(start: Int32, end: Int32)
    func isoTextSubmitted()
    func isoTextEnded()
    func isoHostEvent(id: String, value: String)
}

private enum ProjectError: Error {
    case rendererUnavailable
}

private final class ProjectSurface: WebProject {
    private let root = Runtime()
    private let renderer: MetalRenderer
    private let decoder: FlatTreeDecoder
    private let host: any WebHost
    private var tree: RenderNode?

    init(host: any WebHost, events: any WebProjectEvents, surface: Int32, width: Double, height: Double) throws {
        self.host = host
        decoder = FlatTreeDecoder { id, value in events.treeEvent(id: id, value: value) }
        guard let renderer = MetalRenderer.canvas(
            services: projectServices(host), surface: surface, scale: { displayScale }
        ) else { throw ProjectError.rendererUnavailable }
        self.renderer = renderer
        inProject {
            Renderer.bind(renderer)
            root.displayScale = CGFloat(displayScale)
            root.setReduceMotion(Runtime.primary.reduceMotion)
            root.start(host: renderer, width: width, height: height)
        }
    }

    // Browser callbacks enter on the main executor. Restore the shell's
    // root after every callback, including the handle's final release.
    private func inProject(_ body: @MainActor () -> Void) {
        MainActor.assumeIsolated {
            Runtime.run(in: root) { body() }
        }
    }

    deinit { inProject { root.shutdown() } }

    func applyPatch(bytes: [UInt8]) {
        inProject {
            // Patches are ordered deltas. Only drawing can be coalesced.
            tree = decoder.applyPatch(bytes: bytes, to: tree)
            host.scheduleRender()
        }
    }

    func isoRender() {
        inProject {
            // There is no app builder here. Drain the frame request
            // before drawing, so the next scroll can request another.
            root.renderFrame()
            if let tree { renderer.render(tree: decoder.prepareForDrawing(tree)) }
        }
    }

    func isoResize(width: Double, height: Double) {
        guard width > 0, height > 0 else { return }
        inProject {
            root.setDisplayScale(displayScale)
            root.resize(width: width, height: height)
            host.scheduleRender()
        }
    }

    func isoSetColorScheme(dark: Bool) {
        inProject { root.setSystemColorScheme(dark: dark) }
    }

    func isoSetReduceMotion(on: Bool) {
        inProject { root.setReduceMotion(on) }
    }

    func isoPointerEvent(kind: Int32, x: Double, y: Double) {
        inProject { root.pointerEvent(kind: Int(kind), x: x, y: y) }
    }

    func isoWheelEvent(x: Double, y: Double, deltaX: Double, deltaY: Double) {
        inProject { root.wheelEvent(x: x, y: y, deltaX: deltaX, deltaY: deltaY) }
    }

    func isoTextChanged(text: String) { inProject { root.textChanged(text) } }
    func isoTextSelectionChanged(start: Int32, end: Int32) {
        inProject { root.textSelectionChanged(start: Int(start), end: Int(end)) }
    }
    func isoTextSubmitted() { inProject { root.textSubmitted() } }
    func isoTextEnded() { inProject { root.textInputEnded() } }
    func isoHostEvent(id: String, value: String) {
        inProject { root.hostViewEvent(id: id, value: value) }
    }
}

@ExportedFunction
package func isoCreateProject(host: any WebHost, events: any WebProjectEvents, surface: Int32, width: Double, height: Double) throws -> any WebProject {
    try ProjectSurface(host: host, events: events, surface: surface, width: width, height: height)
}
