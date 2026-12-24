// GPUTreeView draws a feature's patch stream with MetalRenderer on iOS
// and macOS using the host-built portable core.
// Each view drives its own root. A project presented above another GPU
// tree must leave the underlying tree's renderer, layout and focus alone.

import Foundation
package import IsomerSwiftUICore
import Metal
import MetalKit
#if os(macOS)
import AppKit
public typealias GPUTreeViewBase = NSView
#else
import UIKit
public typealias GPUTreeViewBase = UIView
#endif

@MainActor
public final class GPUTreeView: GPUTreeViewBase {
    /// Events the drawn tree raises (taps, edits) — forward to the feature.
    public var onEvent: ((String, String) -> Void)?

    private var surfaceView: MetalKitSurfaceView?
    private var renderer: MetalRenderer?
    private var decoder: FlatTreeDecoder?
    private var latestTree: RenderNode?
    private var pendingBytes: [[UInt8]] = []
    private var started = false
    private let root = Runtime()
    private lazy var editor = TreeTextInput(root: root)

    public override init(frame: CoreFoundation.CGRect) {
        super.init(frame: frame)
        setUp()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        guard let surface = MetalKitSurface() else { NSLog("[gpu-tree] no Metal device"); return }
        let services = GPUTreeServicesHost()
        services.treeView = self
        services.displayScale = { [weak surface] in surface?.displayScale ?? 1 }
        // A completion only requests this surface. Its draw callback below
        // reenters the owning root even without an inherited task context.
        services.onScheduleRender = { [weak self] in self?.scheduleRender() }
        let renderer = MetalRenderer(services: services, surface: surface)
        Runtime.run(in: root) { Renderer.bind(renderer) }
        self.renderer = renderer
        decoder = FlatTreeDecoder { [weak self] id, value in self?.onEvent?(id, value) }

        let surfaceView = MetalKitSurfaceView(surface: surface)
        surfaceView.frame = bounds
        #if os(macOS)
        surfaceView.autoresizingMask = [.width, .height]
        #else
        surfaceView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        #endif
        surfaceView.onDraw = { [weak self] in
            guard let self else { return }
            Runtime.run(in: self.root) { self.drawFrame() }
        }
        addSubview(surfaceView)
        self.surfaceView = surfaceView
    }

    #if os(macOS)
    public override var isFlipped: Bool { true }

    public override func layout() {
        super.layout()
        resizeTree()
    }
    #else
    public override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        resizeTree()
    }
    #endif

    private func resizeTree() {
        guard let renderer else { return }
        let width = Double(bounds.width), height = Double(bounds.height)
        guard width > 0, height > 0 else { return }
        Runtime.run(in: root) {
            #if !os(macOS)
            let safe = safeAreaInsets
            root.surfaceInsets = .init(top: safe.top, leading: safe.left, bottom: safe.bottom, trailing: safe.right)
            #endif
            if !started {
                started = true
                // The feature supplies the tree. This root lays it out and draws it.
                root.start(host: renderer, width: width, height: height)
            } else {
                root.resize(width: width, height: height)
            }
        }
        scheduleRender()
    }

    /// One tree.proto Patch from the feature, in arrival order (never coalesce:
    /// each is a delta against the retained tree).
    public func apply(patch: [UInt8]) {
        pendingBytes.append(patch)
        scheduleRender()
    }

    /// The host's appearance: the runtime's palette (window background,
    /// chrome) must match the scheme the feature resolved its colors in.
    public func setColorScheme(dark: Bool) {
        Runtime.run(in: root) { root.setSystemColorScheme(dark: dark) }
        let ground = renderer?.darkWindowBackground
        surfaceView?.clearColor = dark
            ? MTLClearColor(red: ground?.red ?? 0.07, green: ground?.green ?? 0.07, blue: ground?.blue ?? 0.08, alpha: 1)
            : MTLClearColor(red: 0.98, green: 0.98, blue: 0.98, alpha: 1)
        scheduleRender()
    }

    /// A reloaded feature starts from an empty tree.
    public func reset() {
        editor.reset()
        pendingBytes = []
        latestTree = nil
        scheduleRender()
    }

    public func scheduleRender() {
        surfaceView?.requestDraw()
    }

    private func drawFrame() {
        guard let renderer, let decoder else { return }
        if !pendingBytes.isEmpty {
            let queued = pendingBytes
            pendingBytes = []
            for bytes in queued {
                latestTree = decoder.applyPatch(bytes: bytes, to: latestTree)
            }
        }
        guard let tree = latestTree else { return }
        if ProcessInfo.processInfo.environment["ISO_GPU_TREE_DEBUG"] != nil {
            NSLog("[gpu-tree] tree:\n%@", tree.treeDescription())
        }
        renderer.render(tree: decoder.prepareForDrawing(tree))
        editor.updateFrame()
    }

    func beginEditing(text: String, rect: CoreFoundation.CGRect, fontSize: Double,
                      secure: Bool, multiline: Bool, monospaced: Bool, drawn: Bool) {
        guard let path = root.editingPath else { return }
        editor.begin(in: self, text: text, rect: rect, fontSize: fontSize,
                     secure: secure, multiline: multiline, monospaced: monospaced, drawn: drawn, path: path)
    }

    func setSelection(_ text: String, start: Int, end: Int) {
        editor.select(text, start: start, end: end)
    }

    func endEditingField() { editor.end() }

    #if os(macOS)
    // The MTKView only displays pixels. Keep mouse handling on this
    // flipped parent so hit testing uses the tree's top-left origin.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === surfaceView || editor.ownsHiddenView(hit) ? self : hit
    }

    public override func mouseDown(with event: NSEvent) { forward(event, kind: 4) }
    public override func mouseDragged(with event: NSEvent) { forward(event, kind: 2) }
    public override func mouseUp(with event: NSEvent) { forward(event, kind: 1) }

    private func forward(_ event: NSEvent, kind: Int) {
        let point = convert(event.locationInWindow, from: nil)
        Runtime.run(in: root) { root.pointerEvent(kind: kind, x: point.x, y: point.y) }
        scheduleRender()
    }

    public override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 16
        Runtime.run(in: root) {
            root.wheelEvent(x: point.x, y: point.y,
                            deltaX: -event.scrollingDeltaX * unit,
                            deltaY: -event.scrollingDeltaY * unit)
        }
        scheduleRender()
    }
    #else
    // Touches → the runtime's hit-testing of the drawn tree.
    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { forward(touches, kind: 0) }
    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { forward(touches, kind: 2) }
    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { forward(touches, kind: 1) }
    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { forward(touches, kind: 3) }

    private func forward(_ touches: Set<UITouch>, kind: Int) {
        guard let touch = touches.first else { return }
        let point = touch.location(in: self)
        let phase = kind == 0 && touch.type == .indirectPointer ? 4 : kind
        Runtime.run(in: root) { root.pointerEvent(kind: phase, x: Double(point.x), y: Double(point.y)) }
        if #available(iOS 16, *) {
            if kind == 0 { editor.dismissMenu() }
            if kind == 1, root.showDocumentMenu { editor.showMenu(at: point, in: self) }
        }
        scheduleRender()
    }
    #endif
}
