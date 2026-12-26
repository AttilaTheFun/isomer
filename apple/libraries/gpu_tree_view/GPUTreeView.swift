// GPUTreeView draws a feature's patch stream with MetalRenderer on iOS
// and macOS using the host-built portable core.
// Each view drives its own root. A project presented above another GPU
// tree must leave the underlying tree's renderer, layout and focus alone.

import Foundation
public import enum IsomerSwiftUI.ComponentStyle
package import enum IsomerSwiftUI.SwiftUIControlCalibration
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

    public init(frame: CoreFoundation.CGRect, componentStyle: ComponentStyle) {
        super.init(frame: frame)
        setUp(componentStyle: componentStyle)
    }

    private func setUp(componentStyle: ComponentStyle? = nil) {
        guard let surface = MetalKitSurface() else { NSLog("[gpu-tree] no Metal device"); return }
        let services = GPUTreeServicesHost()
        services.treeView = self
        services.displayScale = { [weak surface] in surface?.displayScale ?? 1 }
        // A completion only requests this surface. Its draw callback below
        // reenters the owning root even without an inherited task context.
        services.onScheduleRender = { [weak self] in self?.scheduleRender() }
        let renderer = MetalRenderer(services: services, surface: surface, componentStyle: componentStyle)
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
        surfaceView.onDraw = { [weak self, weak surface] in
            guard let self, let surface else { return }
            Runtime.run(in: self.root) {
                self.root.displayScale = CGFloat(surface.displayScale)
                self.drawFrame()
            }
        }
        addSubview(surfaceView)
        #if os(iOS)
        renderer.presentsCapsules = true
        #endif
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

    #if os(iOS)
    private var vectorGroups: [VectorGroup] = []

    @MainActor private final class PaintLayer: CALayer {
        private var capColor: UIColor?
        private var capScale: CGFloat = 0

        // A segmented control stretches a precomposited pair of end caps
        // under the continuous outer clip. The 32 pt track includes one
        // extra source point in each direction for the stretchable center.
        func paint(_ color: UIColor, segmented: Bool) {
            typealias Metrics = SwiftUIControlCalibration
            guard segmented, bounds.width >= Metrics.tileWidth, bounds.height == Metrics.segmentHeight else {
                if capColor != nil {
                    contents = nil
                    contentsCenter = CoreFoundation.CGRect(x: 0, y: 0, width: 1, height: 1)
                    capColor = nil
                }
                backgroundColor = color.cgColor
                return
            }
            if capColor == color, capScale == contentsScale { return }
            let format = UIGraphicsImageRendererFormat()
            format.scale = contentsScale
            format.preferredRange = .standard
            let size = CGSize(width: Metrics.tileWidth, height: Metrics.tileHeight)
            let tile = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                color.setFill()
                UIBezierPath(roundedRect: CoreFoundation.CGRect(origin: .zero, size: size), cornerRadius: Metrics.tileRadius).fill()
            }
            capColor = color
            capScale = contentsScale
            backgroundColor = nil
            contents = tile.cgImage
            let w = size.width * contentsScale, h = size.height * contentsScale
            let dx = Metrics.stretchPixels / w, dy = Metrics.stretchPixels / h
            contentsCenter = CoreFoundation.CGRect(x: 0.5 - dx / 2, y: 0.5 - dy / 2, width: dx, height: dy)
        }
    }

    @MainActor private final class VectorGroup: CALayer {
        var paths: [PaintLayer] = []
        var labels: [GlyphLayer] = []

        func prepare(parts: Int, glyphs: Int) {
            guard paths.count != parts || labels.count != glyphs else { return }
            paths = (0..<parts).map { _ in PaintLayer() }
            labels = (0..<glyphs).map { _ in GlyphLayer() }
            sublayers = paths + labels
        }
    }

    private struct TitlePaint: Equatable {
        let rgb: SIMD3<Double>
        let opacity: Double
        let plate: SIMD3<UInt8>
    }

    private final class GlyphLayer: CALayer {
        var coverage: MetalRenderer.CapsuleGroup.Coverage?
        var maskAlpha: UInt8 = 255
        var paint: TitlePaint?
    }

    // Under a translucent button the compositor resolves two blends. If
    // the backdrop is solid and the whole label lies within the flat part
    // of the capsule, cache the two blends together and round each once.
    // Near a corner or over varying content retain the live mask.
    private func titlePlate(_ group: MetalRenderer.CapsuleGroup,
                            frame: CoreFoundation.CGRect, scale: CGFloat) -> SIMD3<UInt8>? {
        guard let base = group.backing, group.opacity == 1, group.labels.count == 1,
              group.parts.count == 1, let part = group.parts.first, part.clip == .none,
              part.x == 0, part.y == 0, part.fill.opacity > 0, part.fill.opacity < 1 else { return nil }
        let radius = part.height / 2
        let edge = radius - 1 / Double(scale)
        let dx = max(0, radius - min(Double(frame.minX), part.width - Double(frame.maxX)))
        let dy = max(0, radius - min(Double(frame.minY), part.height - Double(frame.maxY)))
        guard edge > 0, dx * dx + dy * dy < edge * edge else { return nil }
        let fill = part.fill
        let source = SIMD3(fill.red, fill.green, fill.blue)
        let ground = SIMD3(base.red, base.green, base.blue)
        #if arch(arm64)
        guard ControlGlyph.exactBackdrop(ground) else { return nil }
        #endif
        let color = ground + (source - ground) * fill.opacity
        guard color.min() >= 0, color.max() <= 1,
              color.x.isFinite, color.y.isFinite, color.z.isFinite else { return nil }
        return SIMD3<UInt8>((color * 255).rounded(.toNearestOrEven))
    }

    // The in-pass fallback and the composited title use the same glyphs.
    private func display(_ label: MetalRenderer.CapsuleGroup.Label, in layer: GlyphLayer,
                         group: MetalRenderer.CapsuleGroup, scale: CGFloat) {
        let r = label.frame
        layer.frame = CoreFoundation.CGRect(x: r.minX - group.bounds.minX, y: r.minY - group.bounds.minY,
                                            width: r.width, height: r.height)
        let c = label.ink
        // Disabled button titles use tertiary ink and a separate layer
        // opacity. They are rounded at different stages by the compositor.
        let opacity = group.parts.first?.labelOpacity ?? 1
        let maskAlpha = SwiftUIControlCalibration.maskAlpha(c.opacity / (group.opacity * opacity))
        let rgb = SwiftUIControlCalibration.ink(SIMD3(c.red, c.green, c.blue))
        var paint: TitlePaint?
        #if arch(arm64)
        if rgb.min() >= 0, rgb.max() <= 1,
           rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite,
           let plate = titlePlate(group, frame: layer.frame, scale: scale) {
            paint = TitlePaint(rgb: rgb, opacity: opacity, plate: plate)
        }
        #endif
        layer.opacity = paint == nil ? Float(opacity) : 1
        layer.backgroundColor = paint == nil ? UIColor(red: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1).cgColor : nil
        if layer.coverage !== label.mask || layer.maskAlpha != maskAlpha || layer.paint != paint {
            let w = label.texture.width, h = label.texture.height
            let pixels: [UInt8]
            #if arch(arm64)
            if let paint {
                pixels = ControlGlyph.composite(label.mask.pixels, ink: paint.rgb, alpha: maskAlpha,
                                                opacity: paint.opacity, plate: paint.plate)
            } else {
                pixels = ControlGlyph.mask(label.mask.pixels, alpha: maskAlpha)
            }
            #else
            pixels = ControlGlyph.mask(label.mask.pixels, alpha: maskAlpha)
            #endif
            guard let provider = CGDataProvider(data: Data(pixels) as CFData),
                  let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
                layer.contents = nil
                layer.mask = nil
                layer.backgroundColor = nil
                layer.coverage = nil
                return
            }
            if paint == nil {
                let mask = CALayer()
                mask.contentsScale = scale
                mask.frame = layer.bounds
                mask.contents = image
                layer.contents = nil
                layer.mask = mask
            } else {
                layer.mask = nil
                layer.contentsScale = scale
                layer.contents = image
            }
            layer.paint = paint
            layer.coverage = label.mask
            layer.maskAlpha = maskAlpha
        }
    }

    // Core Animation applies continuous corners and dithering at the
    // destination's screen coordinates. These are paint primitives of the
    // Metal surface, with no views, recognizers, layout or control state.
    private func present(_ groups: [MetalRenderer.CapsuleGroup]) {
        guard let surfaceView, !groups.isEmpty || !vectorGroups.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while vectorGroups.count > groups.count { vectorGroups.removeLast().removeFromSuperlayer() }
        for (index, group) in groups.enumerated() {
            if index == vectorGroups.count {
                let item = VectorGroup()
                surfaceView.layer.addSublayer(item)
                vectorGroups.append(item)
            }
            let item = vectorGroups[index]
            let r = group.bounds
            item.frame = CoreFoundation.CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height)
            item.opacity = Float(group.opacity)
            let whole = group.parts.first?.clip == .group
            // A dimmed segmented picker fades one cached plate. Resolve
            // the plate at display scale before applying the outer alpha.
            item.shouldRasterize = whole && group.opacity < 1
            item.rasterizationScale = surfaceView.contentScaleFactor
            item.cornerRadius = whole ? min(r.width, r.height) / 2 : 0
            item.cornerCurve = .continuous
            item.masksToBounds = whole
            item.prepare(parts: group.parts.count, glyphs: group.labels.count)
            for (path, part) in zip(item.paths, group.parts) {
                path.frame = CoreFoundation.CGRect(x: part.x, y: part.y, width: part.width, height: part.height)
                path.allowsEdgeAntialiasing = false
                path.contentsScale = surfaceView.contentScaleFactor
                path.cornerRadius = part.clip == .none ? min(part.width, part.height) / 2 : 0
                path.cornerCurve = .continuous
                let c = part.fill
                path.paint(UIColor(red: c.red, green: c.green, blue: c.blue, alpha: c.opacity),
                           segmented: part.clip == .group)
            }
            for (layer, label) in zip(item.labels, group.labels) {
                display(label, in: layer, group: group, scale: surfaceView.contentScaleFactor)
            }
        }
    }
    #endif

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
        #if os(iOS)
        present(renderer.capsules)
        #endif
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
