// Shared drawing walk. The host supplies the active pass and raster services.
// The direct Metal binding uses native textures and an existing command encoder.
package import IsomerMetalDrawing
import Metal
private typealias RasterTexture = any MTLTexture
private typealias DrawingPass = MetalDrawingPass
package import IsomerSwiftUI
#if ISOMER_GPU_RENDERER_MODULE
// Its own module (IsomerGPURenderer) over a platform's SwiftUI; compiled
// into a core instead (the cores beside Apple's SwiftUI, Shaker's
// GPU reactor), it is part of that core already.
package import IsomerSwiftUICore
#endif
#if canImport(SwiftMap)
import SwiftMap
#endif

package final class MetalRenderer: HostBridge, TreeRenderer, ControlRasterDrawing, SymbolMeasuring, SymbolOutlining {
    // MARK: - TreeRenderer

    /// Self-drawing renderers own the entire surface, so they are app-only —
    /// they cannot be embedded in a host's native view hierarchy.
    public let supportedModes: Set<IntegrationMode> = [.app]

    /// Self-drawing: there are no platform navigation components to map to —
    /// the guest expands its own drawn chrome (bar, large title,
    /// transitions), consistent across every GPU backend.
    public let semanticNavigation = false

    /// Self-drawing: lay the tree out and draw every pixel through
    /// the current pass (chrome included), via the runtime's layout+draw walk —
    /// which arrives back here through the HostBridge drawing surface.
    @MainActor
    public func render(tree: RenderNode) {
        // Runtime starts synchronously, before MetalKit lends the first pass.
        guard surface.canDraw else { return }
        Runtime.shared.drawTree(root: tree)
    }

    private let services: HostBridge
    private let surface: MetalRenderSurface

    private var pass: DrawingPass?
    private var frameWidth: Double = 0
    private var frameHeight: Double = 0

    #if os(iOS)
    // The on-screen iOS surface can present unoccluded vector layers at
    // display precision. A texture remains available for render-to-texture,
    // occlusion, clipping and filters, where paint order must stay in-pass.
    struct CapsuleGroup {
        let bounds: CGRect
        let parts: [CapsuleLayer]
        let opacity: Double
        var backing: HostColor? = nil
        var labels: [Label] = []

        struct Label {
            let frame: CGRect
            let mask: Coverage
            let texture: any MTLTexture
            let ink: HostColor
        }
        final class Coverage {
            let pixels: [UInt8]
            init(_ rgba: [UInt8]) { pixels = rgba }
        }
    }
    var presentsCapsules = false
    private(set) var capsules = [CapsuleGroup]()

    // A single bounding box may reject a gap between earlier draws, but
    // never treats a painted pixel in the window as untouched.
    private var windowColor: HostColor?
    private var painted = CGRect.null

    private func compositePending(before next: CGRect? = nil) {
        // A transform, filter, backdrop read or map has no local bounds here.
        if let next {
            if windowColor != nil { painted = painted.union(next) }
        } else {
            windowColor = nil
        }
        guard !capsules.isEmpty, let pass else { return }
        if let next, !capsules.contains(where: {
            let r = $0.bounds
            return r.minX < next.maxX && next.minX < r.maxX && r.minY < next.maxY && next.minY < r.maxY
        }) { return }
        flushRects()
        pass.clearScissor()
        for group in capsules {
            let scale = surface.displayScale
            if let image = capsuleTexture(group, scale: scale) {
                pass.drawTextured(vertices: quadVertices(group.bounds), texture: image)
            } else {
                // A host without a rasterizer can still draw the geometry.
                for part in group.parts {
                    let radius = min(part.width, part.height) * 0.5
                    pass.drawRects(instances: [
                        Float(group.bounds.minX + part.x), Float(group.bounds.minY + part.y),
                        Float(part.width), Float(part.height), Float(radius), 0,
                        Float(part.fill.red), Float(part.fill.green), Float(part.fill.blue),
                        Float(part.fill.opacity * group.opacity), 0,
                    ])
                }
            }
            for label in group.labels {
                pass.drawCoverage(vertices: quadVertices(label.frame), mask: label.texture,
                                  ink: coverageInk(label.ink))
            }
        }
        capsules.removeAll(keepingCapacity: true)
        applyScissor()
    }
    #endif

    // Pending SDF rect instances, flushed before any other draw or state
    // change so paint order holds.
    private var pendingRects: [Float] = []

    // Transform stack: affine (a,b,c,d,e,f) rows composed over the base
    // NDC mapping.
    private var transformStack: [DrawingTransform] = []
    private var transform: DrawingTransform { transformStack.last ?? .identity }
    private var clipStack: [CGRect] = []
    private var imageClips: [(depth: Int, clip: RoundedImageClip)] = []

    // Host-rasterized textures (text runs, gradients, shadows, images,
    // paths), by what they are of, each with the frame that last drew it.
    // Beyond the budget the least recently drawn go, never one this frame
    // drew: a frame of more rasters than the budget keeps them all (the
    // cache over budget until a later frame needs less), where evicting in
    // the order they were made had such a frame rasterize every one again,
    // every frame.
    private struct ScaledRasterKey: Hashable {
        let content: RasterKey
        let scale: Double
    }
    private var rasterCache: [ScaledRasterKey: CachedRaster] = [:]
    /// The surface's device the cache's textures are from.
    private var deviceGeneration = 0
    private let rasterBudget = 512
    private var frameNumber = 0
    #if os(Android)
    private var symbolWindowPhase: Int?
    #endif

    #if canImport(SwiftMap)
    // One SwiftMap engine + scene per `Map` node (keyed by the node's
    // identity path); tiles ride the services bridge's image machinery.
    private var mapStates: [String: MapHostState] = [:]
    #endif

    package let componentStyle: ComponentStyle

    package init(services: HostBridge, surface: MetalRenderSurface, componentStyle: ComponentStyle? = nil) {
        self.componentStyle = componentStyle
            ?? services.hostValue("env:ISO_COMPONENT_STYLE").flatMap(ComponentStyle.init(rawValue:))
            ?? .platformDefault
        self.services = services
        self.surface = surface
    }

    // MARK: - Frame lifecycle

    public func beginFrame(width: Double, height: Double) {
        #if os(iOS)
        capsules.removeAll(keepingCapacity: true)
        windowColor = nil
        #endif
        frameNumber &+= 1
        #if os(Android)
        symbolWindowPhase = nil
        #endif
        // A new device: the cached rasters' textures were the old one's (in
        // a GL context that's gone, so not destroyed), made again as drawn.
        if surface.deviceGeneration != deviceGeneration {
            deviceGeneration = surface.deviceGeneration
            rasterCache = [:]
            #if canImport(SwiftMap)
            mapStates.removeAll()
            #endif
        }
        frameWidth = width
        frameHeight = height
        transformStack = []
        clipStack = []
        imageClips.removeAll(keepingCapacity: true)
        pendingRects = []
        pass = surface.openPass(width: width, height: height)
        pass?.setTransform(currentMatrix())
    }

    public func endFrame() {
        flushRects()
        pass = nil
        surface.endFrame()
    }

    // MARK: - Transform / clip state

    // All viewport origins are in screen points. Round outward to pixels so
    // suspending and resuming a pass never changes subpixel text placement.
    private struct Layer {
        var parent: DrawingPass
        var rect: CGRect
        var sigma: Float
        var clips: [CGRect]
        var imageClips: [(depth: Int, clip: RoundedImageClip)]
    }
    private var layers: [Layer] = []
    private var viewport: CGRect {
        layers.last?.rect ?? CGRect(x: 0, y: 0, width: frameWidth, height: frameHeight)
    }

    private func filterBounds(_ rect: CGRect, padding: Double) -> CGRect? {
        let scale = surface.displayScale
        guard scale.isFinite, scale > 0, rect.width > 0, rect.height > 0 else { return nil }
        let padded = rect.insetBy(dx: -padding, dy: -padding)
        let area = padded.clipped(to: viewport)
        guard area.width > 0, area.height > 0 else { return nil }
        let left = floor(area.minX * scale), top = floor(area.minY * scale)
        return CGRect(x: left / scale, y: top / scale,
                      width: (ceil(area.maxX * scale) - left) / scale,
                      height: (ceil(area.maxY * scale) - top) / scale)
    }

    public func beginBlur(_ radius: Double, in rect: CGRect) -> Bool {
        guard let parent = pass, radius.isFinite, radius > 0, transformStack.isEmpty else { return false }
        let scale = surface.displayScale
        let sigma = min(radius * scale, 96)
        guard let area = filterBounds(rect, padding: 3 * sigma / scale) else { return false }
        flushRects()
        #if os(iOS)
        compositePending()
        #endif
        guard let layer = parent.beginLayer(width: Int((area.width * scale).rounded()),
                                            height: Int((area.height * scale).rounded())) else { return false }
        // Ancestor clips apply to the composited layer, not its source.
        layers.append(Layer(parent: parent, rect: area, sigma: Float(sigma),
                            clips: clipStack, imageClips: imageClips))
        clipStack = []
        imageClips = []
        pass = layer
        layer.setTransform(currentMatrix())
        return true
    }

    public func endBlur() {
        guard let layer = pass, let previous = layers.popLast() else { return }
        flushRects()
        pass = previous.parent
        clipStack = previous.clips
        imageClips = previous.imageClips
        guard let image = previous.parent.endLayer(layer, sigma: previous.sigma) else { return }
        previous.parent.drawTextured(vertices: imageVertices(previous.rect), texture: image)
        previous.parent.recycle(image)
    }

    public func blurBackdrop(_ rect: CGRect, cornerRadius: Double, radius: Double) -> Bool {
        guard let pass, transformStack.isEmpty, radius.isFinite, radius > 0,
              let area = filterBounds(rect, padding: 3 * radius) else { return false }
        let scale = surface.displayScale
        flushRects()
        #if os(iOS)
        compositePending()
        #endif
        guard let image = pass.backdrop(
            x: Int(((area.minX - viewport.minX) * scale).rounded()),
            y: Int(((area.minY - viewport.minY) * scale).rounded()),
            width: Int((area.width * scale).rounded()), height: Int((area.height * scale).rounded()),
            sigma: Float(radius * scale)) else { return false }
        pushClip(rect, cornerRadius: cornerRadius)
        pass.drawTextured(vertices: imageVertices(area), texture: image)
        popClip()
        pass.recycle(image)
        return true
    }

    private func currentMatrix() -> [Double] {
        // Base: logical points -> NDC (y down -> y up).
        let t = transform
        let (a, b, c, d) = (t.a, t.b, t.c, t.d)
        let e = t.e - viewport.minX, f = t.f - viewport.minY
        let frameWidth = viewport.width, frameHeight = viewport.height
        let sx = 2.0 / max(frameWidth, 1)
        let sy = -2.0 / max(frameHeight, 1)
        // Column-major 4x4: clip = ortho * affine * point.
        return [
            a * sx, b * sy, 0, 0,
            c * sx, d * sy, 0, 0,
            0, 0, 0, 0,
            e * sx - 1, f * sy + 1, 0, 1,
        ]
    }

    public func pushTransform(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double) {
        flushRects()
        #if os(iOS)
        compositePending()
        #endif
        transformStack.append(transform.composing(DrawingTransform(a, b, c, d, e, f)))
        pass?.setTransform(currentMatrix())
    }

    public func popTransform() {
        flushRects()
        if !transformStack.isEmpty { transformStack.removeLast() }
        pass?.setTransform(currentMatrix())
    }

    public func pushClip(_ rect: CGRect, cornerRadius: Double) {
        flushRects()
        // Keep each rounded boundary at its original size. The scissor's
        // intersection with a scroll viewport must not move the corners.
        let bounds = transform.bounds(of: rect)
        let clip = clipStack.last.map { $0.clipped(to: bounds) } ?? bounds
        clipStack.append(clip)
        if cornerRadius > 0 {
            imageClips.append((clipStack.count, RoundedImageClip(rect, radius: cornerRadius, transform: transform)))
        }
        applyScissor()
    }

    public func popClip() {
        flushRects()
        if imageClips.last?.depth == clipStack.count { imageClips.removeLast() }
        if !clipStack.isEmpty { clipStack.removeLast() }
        applyScissor()
    }

    private func applyScissor() {
        guard let pass else { return }
        if let clip = clipStack.last {
            let pixels = DrawingTransform.pixelBounds(
                clip.offsetBy(dx: -viewport.minX, dy: -viewport.minY), scale: surface.displayScale)
            pass.setScissor(x: Int(pixels.minX), y: Int(pixels.minY),
                            width: Int(pixels.width), height: Int(pixels.height))
        } else {
            pass.clearScissor()
        }
    }

    // MARK: - Shapes (SDF rect pipeline)

    private func systemFill(_ color: HostColor) -> HostColor {
        #if os(iOS)
        var color = color
        if componentStyle == .swiftUI, let name = color.name,
           let rgb = (services as? SystemFillResolving)?.systemFill(name, dark: Runtime.shared.colorScheme == .dark) {
            color.red = rgb.x
            color.green = rgb.y
            color.blue = rgb.z
        }
        #endif
        return color
    }

    public func fillRect(_ rect: CGRect, cornerRadius: Double, color: HostColor) {
        let color = systemFill(color)
        // The window reaches the viewport boundary. Its first/last pixel
        // must have full coverage even with the SDF pipeline's soft edge.
        let fullWindow = cornerRadius == 0 && transformStack.isEmpty && clipStack.isEmpty &&
            rect == CGRect(x: 0, y: 0, width: frameWidth, height: frameHeight)
        if color.name == "windowBackground", fullWindow {
            appendRect(rect.insetBy(dx: -1, dy: -1), cornerRadius: 0, border: 0, color: color)
        } else {
            appendRect(rect, cornerRadius: cornerRadius, border: 0, color: color)
        }
        #if os(iOS)
        // The host may supply the dark window fill as an unnamed color.
        if fullWindow, layers.isEmpty, color.opacity == 1 {
            windowColor = color
            painted = .null
        }
        #endif
    }

    public func strokeRect(_ rect: CGRect, cornerRadius: Double, lineWidth: Double, color: HostColor) {
        appendRect(rect, cornerRadius: cornerRadius, border: lineWidth, color: color)
    }

    #if os(iOS) || os(Android)
    // Materialize a fallback only when the control must be painted into the pass.
    #if os(iOS)
    private func capsuleTexture(_ group: CapsuleGroup, scale: Double) -> RasterTexture? {
        let box = group.bounds
        return capsuleTexture(group.parts, width: Int((box.width * scale).rounded()),
                              height: Int((box.height * scale).rounded()), scale: scale, opacity: group.opacity)
    }
    #endif

    private func capsuleTexture(_ layers: [CapsuleLayer], width w: Int, height h: Int,
                                scale: Double, opacity: Double) -> RasterTexture? {
        let key = RasterKey.capsules(width: w, height: h, layers: layers, opacity: opacity)
        return rasterTexture(key: key, spec: {
            func rgba(_ color: HostColor) -> String {
                "[\(color.red),\(color.green),\(color.blue),\(color.opacity)]"
            }
            func pixels(_ distance: Double) -> Int { Int((distance * scale).rounded()) }
            let paths = layers.map { layer -> String in
                let border = Int((layer.lineWidth * scale).rounded(.up))
                let edge = layer.outline.map { ",\"outline\":\(rgba($0)),\"border\":\(border)" } ?? ""
                // Joined segments have independent leading and trailing radii.
                if let end = layer.endRadius, let start = layer.cornerRadius {
                    let box = [layer.x, layer.y, layer.width, layer.height].map { $0 * scale }
                    return "{\"box\":\(box),\"fill\":\(rgba(layer.fill))\(edge),"
                        + "\"radius\":\(start * scale),\"endRadius\":\(end * scale)}"
                }
                let paint = layer.clip == .group ? ",\"clip\":\"group\"" : ""
                let box = [layer.x, layer.y, layer.width, layer.height].map(pixels)
                let radius = layer.cornerRadius.map { ",\"radius\":\($0 * scale)" } ?? ""
                return "{\"box\":\(box),\"fill\":\(rgba(layer.fill))\(edge)\(radius)\(paint)}"
            }.joined(separator: ",")
            return "{\"kind\":\"capsules\",\"w\":\(w),\"h\":\(h),\"alpha\":\(opacity),\"layers\":[\(paths)]}"
        })
    }
    #endif

    package func drawCapsules(in rect: CGRect, layers: [CapsuleLayer], opacity: Double) -> Bool {
        #if os(Android) || os(iOS)
        guard componentStyle == .platformDefault else { return false }
        // Limit the texture path to small, untransformed controls. Large
        // or transformed paths use the resolution-independent shader.
        let scale = surface.displayScale
        let isButton = layers.count == 1 && layers[0].cornerRadius != nil && layers[0].outline == nil
        #if os(Android)
        let maxWidth: Double = layers.contains { $0.endRadius != nil } ? 2048 : (isButton ? 1024 : 256)
        #else
        let maxWidth: Double = 2048
        #endif
        #if os(iOS)
        guard !layers.contains(where: { $0.endRadius != nil }) else { return false }
        let layers = layers.map { layer in
            guard layer.fill.name != nil else { return layer }
            let box = CGRect(x: layer.x, y: layer.y, width: layer.width, height: layer.height)
            return CapsuleLayer(box, fill: systemFill(layer.fill), outline: layer.outline,
                                lineWidth: layer.lineWidth, cornerRadius: layer.cornerRadius,
                                clip: layer.clip, labelOpacity: layer.labelOpacity)
        }
        // The native continuous path is defined only for full capsules.
        if isButton, (layers[0].cornerRadius ?? 0) < rect.height / 2 || rect.width < rect.height {
            return false
        }
        #endif
        guard let pass, transformStack.isEmpty, scale > 0, rect.width > 0, rect.height > 0,
              rect.width * scale <= maxWidth, rect.height * scale <= 256 else { return false }
        let w = Int((rect.width * scale).rounded())
        let h = Int((rect.height * scale).rounded())
        guard w > 0, h > 0 else { return false }
        flushRects()
        let origin = transform.textOrigin(rect.origin, scale: scale)
        let bounds = CGRect(origin: origin, size: CGSize(width: Double(w) / scale, height: Double(h) / scale))
        #if os(iOS)
        var group = CapsuleGroup(bounds: bounds, parts: layers, opacity: opacity)
        let paint = group.bounds
        if presentsCapsules, self.layers.isEmpty, imageClips.isEmpty,
           clipStack.last.map({ $0.minX <= paint.minX && $0.maxX >= paint.maxX &&
                                $0.minY <= paint.minY && $0.maxY >= paint.maxY }) ?? true,
           layers.allSatisfy({ $0.outline == nil }) {
            if let windowColor {
                // Leave a point for edge coverage and subpixel placement.
                let area = paint.insetBy(dx: -1, dy: -1)
                if isButton, layers[0].clip == .none,
                   viewport.contains(area), !painted.intersects(area) {
                    group.backing = windowColor
                }
                painted = painted.union(paint)
            }
            capsules.append(group)
            return true
        }
        guard let image = capsuleTexture(group, scale: scale) else { return false }
        pass.drawTextured(vertices: imageVertices(paint), texture: image, pixelAligned: true)
        #else
        func texture(_ parts: [CapsuleLayer]) -> RasterTexture? {
            capsuleTexture(parts, width: w, height: h, scale: scale, opacity: opacity)
        }
        // Compose paints the fill and border in separate operations. Blend
        // each with the current destination so coverage isn't rounded twice
        // in an intermediate transparent bitmap.
        var foreground = layers
        var background: RasterTexture?
        if opacity == 1, let track = layers.first, let edge = track.outline {
            let box = CGRect(x: track.x, y: track.y, width: track.width, height: track.height)
            let clear = HostColor(red: 0, green: 0, blue: 0, opacity: 0)
            background = texture([CapsuleLayer(box, fill: track.fill, outline: nil, lineWidth: 0,
                                                cornerRadius: track.cornerRadius, endRadius: track.endRadius)])
            guard background != nil else { return false }
            foreground[0] = CapsuleLayer(box, fill: clear, outline: edge, lineWidth: track.lineWidth,
                                         cornerRadius: track.cornerRadius, endRadius: track.endRadius)
        }
        guard let image = texture(foreground) else { return false }
        if let background {
            pass.drawTextured(vertices: imageVertices(bounds), texture: background, pixelAligned: true)
        }
        pass.drawTextured(vertices: imageVertices(bounds), texture: image, pixelAligned: true)
        #endif
        return true
        #else
        return false
        #endif
    }

    private func appendRect(_ rect: CGRect, cornerRadius: Double, border: Double, color: HostColor) {
        #if os(iOS)
        // Stroke quads extend half the line width past the path.
        let grow = abs(border) / 2
        compositePending(before: grow == 0 ? rect : rect.insetBy(dx: -grow, dy: -grow))
        #endif
        // A sentinel radius (fully rounded) clamps to the half-size.
        let radius = min(cornerRadius, min(rect.width, rect.height) / 2)
        pendingRects += [
            Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height),
            Float(radius), Float(border),
            Float(color.red), Float(color.green), Float(color.blue), Float(color.opacity),
            0,
        ]
    }

    private func flushRects() {
        guard !pendingRects.isEmpty, let pass else { return }
        let clip = imageClips.isEmpty ? nil : RoundedImageClip.circleClipper(
            imageClips.map(\.clip), scale: surface.displayScale, transform: transform)
        pass.drawRects(instances: pendingRects, clipped: clip)
        pendingRects = []
    }

    // MARK: - Rasterized content (host raster -> texture -> quad)

    public func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, color: HostColor) {
        drawText(text, in: rect, fontSize: fontSize, weight: weight, family: nil, design: nil, color: color)
    }

    public func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, family: String?, design: String?, color: HostColor) {
        drawText(text, in: rect, fontSize: fontSize, weight: weight, family: family, design: design, color: color, colors: [])
    }

    public func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, family: String?, design: String?, color: HostColor, colors: [HostTextColor]) {
        flushRects()
        let blocks = services.textBlocks(text, fontSize: fontSize, weight: weight, family: family, design: design,
                                         wrapWidth: rect.width)
        if let last = blocks.last {
            // Too long for one picture: the blocks in view, each its own.
            let height = last.y + last.height
            let top = rect.minY + max(0, (rect.height - height) / 2)
            pushClip(rect, cornerRadius: 0)
            defer { popClip() }
            // No clip around the text need end at the window.
            let visible = (clipStack.last ?? viewport).clipped(to: viewport)
            guard !visible.isEmpty else { return }
            for block in blocks {
                let place = CGRect(x: rect.minX, y: top + block.y, width: rect.width, height: block.height)
                guard visible.intersects(transform.bounds(of: place)) else { continue }
                _ = drawTextRaster(block.text, in: place, fontSize: fontSize, weight: weight, family: family,
                                   design: design, color: color, colors: colors.isEmpty ? [] : block.colors(colors), background: nil)
            }
            return
        }
        _ = drawTextRaster(text, in: rect, fontSize: fontSize, weight: weight, family: family,
                           design: design, color: color, colors: colors, background: nil)
    }

    package func drawControlText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, design: String?,
                                 color: HostColor, background: HostColor?) -> Bool {
        #if os(iOS)
        // A label and its containing capsule must reach the same compositor.
        // Use the glyph mask for single-color labels only. If the control is
        // later occluded, replay both textures into the Metal render pass.
        if let group = capsules.last, group.opacity > 0,
           (group.parts.first?.cornerRadius != nil || group.parts.first?.clip == .group),
           transformStack.isEmpty, imageClips.isEmpty, color.opacity <= group.opacity,
           group.bounds.minX <= rect.minX && group.bounds.maxX >= rect.maxX &&
           group.bounds.minY <= rect.minY && group.bounds.maxY >= rect.maxY,
           clipStack.last.map({ $0.minX <= rect.minX && $0.maxX >= rect.maxX &&
                                $0.minY <= rect.minY && $0.maxY >= rect.maxY }) ?? true,
           !text.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation ||
               $0.value == 0xFE0F || $0.value == 0x20E3 }) {
            let segmented = group.parts.first?.clip == .group
            let maskKey = RasterKey.labelMask(text, size: fontSize, weight: weight, family: nil, design: design,
                                              wrap: rect.width, segmented: segmented)
            let scale = surface.displayScale
            if let texture = rasterTexture(key: maskKey, spec: {
                let style = design.map { ",\"design\":\"\(jsonEscapedGPU($0))\"" } ?? ""
                let role = segmented ? "segment" : "button"
                return "{\"kind\":\"text\",\"label\":\"\(role)\"\(style),\"text\":\"\(jsonEscapedGPU(text))\",\"size\":\(fontSize),\"weight\":\(weight)"
                    + ",\"wrap\":\(rect.width),\"r\":1,\"g\":1,\"b\":1,\"a\":1}"
            }), let mask = rasterCache[ScaledRasterKey(content: maskKey, scale: scale)]?.coverage {
                let w = Double(texture.width) / scale, h = Double(texture.height) / scale
                if w <= rect.width + 2, h <= rect.height + 1 {
                    let origin = CGPoint(x: rect.minX, y: rect.minY + max(0, (rect.height - h) / 2))
                    let frame = CGRect(origin: transform.textOrigin(origin, scale: scale), size: CGSize(width: w, height: h))
                    if windowColor != nil { painted = painted.union(frame) }
                    capsules[capsules.count - 1].labels.append(.init(frame: frame, mask: mask, texture: texture, ink: color))
                    return true
                }
            }
        }
        return false
        #elseif os(Android)
        guard let background, background.opacity == 1, transformStack.isEmpty, componentStyle == .platformDefault else { return false }
        flushRects()
        return drawTextRaster(text, in: rect, fontSize: fontSize, weight: weight, family: nil, design: design,
                              color: color, colors: [], background: background)
        #else
        return false
        #endif
    }

    private func drawTextRaster(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, family: String?,
                                design: String?, color: HostColor, colors: [HostTextColor], background: HostColor?) -> Bool {
        let key = RasterKey.text(text, size: fontSize, weight: weight, family: family, design: design,
                                 wrap: Double(rect.width), color: color, colors: colors, background: background)
        guard let pass, let texture = rasterTexture(key: key, spec: {
            let face = family.map { ",\"family\":\"\(jsonEscapedGPU($0))\"" } ?? ""
            let style = design.map { ",\"design\":\"\(jsonEscapedGPU($0))\"" } ?? ""
            let spans = colors.isEmpty ? "" : ",\"colors\":[" + colors.map { run in
                let c = run.color
                return "[\(run.range.lowerBound),\(run.range.count),\(c.red),\(c.green),\(c.blue),\(c.opacity)]"
            }.joined(separator: ",") + "]"
            let ground = background.map { ",\"background\":[\($0.red),\($0.green),\($0.blue)]" } ?? ""
            return "{\"kind\":\"text\"\(face)\(style)\(spans)\(ground),\"text\":\"\(jsonEscapedGPU(text))\",\"size\":\(fontSize),\"weight\":\(weight)"
                + ",\"wrap\":\(rect.width),\"r\":\(color.red),\"g\":\(color.green),\"b\":\(color.blue),\"a\":\(color.opacity)}"
        }) else { return false }
        // The raster is the text's natural size, which can differ from the
        // frame: narrower (a placeholder in a wide field — draw leading-
        // aligned, vertically centered) or taller (wrapped lines capped by
        // .lineLimit — top-align and clip to the frame, exactly like the
        // per-platform renderers' hard text clip). Never stretch.
        let scale = max(surface.displayScale, 0.001)
        let textWidth = Double(texture.width) / scale
        let textHeight = Double(texture.height) / scale
        let overflows = textHeight > rect.height + 0.5 || textWidth > rect.width + 0.5
        let offsetY = textHeight <= rect.height ? (rect.height - textHeight) / 2 : 0
        let origin = CGPoint(x: rect.minX, y: rect.minY + offsetY)
        let dest = CGRect(origin: transform.textOrigin(origin, scale: scale),
                          size: CGSize(width: textWidth, height: textHeight))
        // Move the clip with the raster. At a half-pixel origin the old
        // frame can otherwise cut off the last column or row.
        if overflows { pushClip(CGRect(origin: dest.origin, size: rect.size), cornerRadius: 0) }
        #if os(iOS)
        // UIKit rounds the channels in a colored run to premultiplied
        // bytes. Use its full glyph coverage instead when one tint describes
        // every pixel. Preserve embedded color glyphs and attributed text.
        if componentStyle == .swiftUI, colors.isEmpty, color.opacity == 1,
           color.red != color.green || color.green != color.blue,
           !text.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation ||
               $0.value == 0xFE0F || $0.value == 0x20E3 }) {
            pass.drawCoverage(vertices: imageVertices(dest), mask: texture, ink: coverageInk(color))
        } else {
            pass.drawTextured(vertices: imageVertices(dest), texture: texture, pixelAligned: transformStack.isEmpty)
        }
        #else
        pass.drawTextured(vertices: imageVertices(dest), texture: texture, pixelAligned: transformStack.isEmpty)
        #endif
        if overflows { popClip() }
        return true
    }

    public func fillGradient(_ rect: CGRect, cornerRadius: Double, gradientJSON: String) {
        let key = RasterKey.gradient(
            width: Double(rect.width), height: Double(rect.height), radius: cornerRadius, gradient: gradientJSON)
        drawRaster(key: key, in: rect) {
            "{\"kind\":\"gradient\",\"w\":\(rect.width),\"h\":\(rect.height)"
                + ",\"radius\":\(cornerRadius),\"gradient\":\(gradientJSON)}"
        }
    }

    public func drawShadow(_ rect: CGRect, cornerRadius: Double, color: HostColor, radius: Double, x: Double, y: Double) {
        // The raster includes the blur margin; draw it around the rect.
        let margin = radius * 2
        let dest = CGRect(
            x: rect.minX - margin + x,
            y: rect.minY - margin + y,
            width: rect.width + margin * 2,
            height: rect.height + margin * 2
        )
        let key = RasterKey.shadow(
            width: Double(rect.width), height: Double(rect.height), corner: cornerRadius, blur: radius, color: color)
        drawRaster(key: key, in: dest) {
            "{\"kind\":\"shadow\",\"w\":\(rect.width),\"h\":\(rect.height),\"corner\":\(cornerRadius)"
                + ",\"blur\":\(radius),\"r\":\(color.red),\"g\":\(color.green),\"b\":\(color.blue),\"a\":\(color.opacity)}"
        }
    }

    public func drawImage(
        _ source: String, isRemote: Bool, in dest: CGRect, clip: CGRect,
        cornerRadius: Double, opacity: Double
    ) {
        flushRects()
        guard let pass else { return }
        let key = RasterKey.image(source: source, isRemote: isRemote, template: nil)
        guard let texture = rasterTexture(key: key, spec: { imageSpec(source, isRemote: isRemote) }) else { return }
        pushClip(clip, cornerRadius: cornerRadius)
        pass.drawTextured(vertices: imageVertices(dest), texture: texture)
        popClip()
    }

    /// A template image: the picture's alpha, filled with `tint`.
    public func drawImage(
        _ source: String, isRemote: Bool, in dest: CGRect, clip: CGRect,
        cornerRadius: Double, opacity: Double, tint: HostColor
    ) {
        flushRects()
        guard let pass else { return }
        let key = RasterKey.image(source: source, isRemote: isRemote, template: tint)
        guard let texture = rasterTexture(
            key: key, spec: { imageSpec(source, isRemote: isRemote) }, recolor: tint) else { return }
        pushClip(clip, cornerRadius: cornerRadius)
        pass.drawTextured(vertices: imageVertices(dest), texture: texture)
        popClip()
    }

    package func symbolSize(_ name: String, fontSize: Double) -> CGSize? {
        (services as? SymbolMeasuring)?.symbolSize(name, fontSize: fontSize)
    }

    package func drawSymbol(_ name: String, in rect: CGRect, fontSize: Double, color: HostColor, opacity: Double) -> Bool {
        #if os(Android) || os(iOS)
        guard componentStyle == .platformDefault, opacity.isFinite, let pass, rect.width > 0, rect.height > 0,
              rect.width * surface.displayScale <= 1024, rect.height * surface.displayScale <= 1024 else {
            return false
        }
        let scale = max(surface.displayScale, 0.001)
        let origin = transform.textOrigin(rect.origin, scale: scale)
        #if os(Android)
        if symbolWindowPhase == nil {
            symbolWindowPhase = services.hostValue("symbolWindowPhase").flatMap(Int.init) ?? 0
        }
        // Android samples small icons in 2×2 groups. Translucent checkbox
        // and selection marks also show an 8×8 dither pattern. Keep the
        // larger key space local to these marks in window pixels.
        let mask = (name == "square" && color.opacity < 1) || name == "material.check" ? 7 : 1
        let window = symbolWindowPhase ?? 0
        func position(_ value: Double, offset: Int) -> Int {
            let pixel = Int(exactly: (value * scale).rounded().truncatingRemainder(dividingBy: 8)) ?? 0
            return (pixel + (offset & 7)) & mask
        }
        // Alpha8 selection marks can land on opposite ends of a wide
        // row. Preserve horizontal sampling across the original viewport
        // while bounding the scratch texture like the row itself.
        var x = position(origin.x, offset: window >> 3)
        var canvasWidth = 0
        if name == "material.check",
           let width = Int(exactly: (frameWidth * scale).rounded()), (1...2048).contains(width),
           let column = Int(exactly: (origin.x * scale).rounded() + Double(window >> 3)),
           column >= 0, column <= width - Int((rect.width * scale).rounded()) {
            x = column
            canvasWidth = width
        }
        let phase = (x << 3) | position(origin.y, offset: window)
        let key = RasterKey.symbol(name, size: fontSize, width: rect.width, height: rect.height,
                                   tint: color, phase: phase, canvasWidth: canvasWidth, opacity: opacity)
        #else
        let key = RasterKey.symbolMask(name, size: fontSize, width: rect.width, height: rect.height)
        #endif
        guard let image = rasterTexture(key: key, spec: {
            #if os(Android)
            let tint = ",\"tint\":[\(color.red),\(color.green),\(color.blue),\(color.opacity)],"
                + "\"phase\":\(phase),\"canvasWidth\":\(canvasWidth),\"alpha\":\(opacity)"
            #else
            let tint = ""
            #endif
            return "{\"kind\":\"symbol\",\"name\":\"\(jsonEscapedGPU(name))\",\"size\":\(fontSize),"
                + "\"w\":\(rect.width),\"h\":\(rect.height)\(tint)}"
        }) else { return false }
        flushRects()
        let dest = CGRect(origin: origin, size: CGSize(width: Double(image.width) / scale,
                                                       height: Double(image.height) / scale))
        #if os(iOS)
        pass.drawCoverage(vertices: imageVertices(dest), mask: image, ink: coverageInk(color, opacity: opacity))
        #else
        pass.drawTextured(vertices: imageVertices(dest), texture: image, pixelAligned: transformStack.isEmpty)
        #endif
        return true
        #else
        return false
        #endif
    }

    package func symbolOutline(_ name: String) -> SymbolOutline? {
        (services as? SymbolOutlining)?.symbolOutline(name)
    }

    /// The host's outline of a symbol, covered on the CPU at the display's
    /// scale, in one colour: what a filled one is cut out of shows through.
    package func drawSymbolOutline(_ name: String, in rect: CGRect, bold: Bool, color: HostColor) -> Bool {
        // A square, in the middle of a frame that isn't one.
        let fit = min(rect.width, rect.height)
        guard fit > 0, let outline = symbolOutline(name) else { return false }
        flushRects()
        guard let pass else { return true }
        let scale = max(surface.displayScale, 0.001)
        let side = min(1024, max(1, Int((fit * scale).rounded())))
        let key = RasterKey.outline(name, side: side, bold: bold, tint: color)
        func rasterize() -> RasterTexture? {
            let rgba = outline.raster(side: side, bold: bold, color: color)
            guard let made = surface.upload(width: side, height: side, rgba: rgba) else { return nil }
            keepRaster(made, key: key)
            return made
        }
        guard let texture = cachedRaster(key) ?? rasterize() else { return true }
        // On whole pixels, as the texts beside it are.
        let corner = CGPoint(x: rect.midX - fit / 2, y: rect.midY - fit / 2)
        let origin = transform.textOrigin(corner, scale: scale)
        let size = CGSize(width: Double(side) / scale, height: Double(side) / scale)
        pass.drawTextured(vertices: imageVertices(CGRect(origin: origin, size: size)), texture: texture)
        return true
    }

    #if os(iOS)
    private func coverageInk(_ color: HostColor, opacity: Double = 1) -> SIMD4<Float> {
        SwiftUIControlCalibration.coverageInk(color, opacity: opacity)
    }
    #endif

    // MARK: - Paths (rasterized here, as the host rasterizes text)

    /// An app's path of lines: covered on the CPU at the display's scale
    /// (the fill by the non-zero rule, four rows of samples a pixel with
    /// exact horizontal coverage; the stroke by each pixel's distance from
    /// the nearest segment), then drawn as one texture over its bounds.
    public func drawPath(
        _ subpaths: [[CGPoint]], closed: [Bool], fill: HostColor?, stroke: HostColor?, lineWidth: Double
    ) {
        let half = stroke == nil ? 0 : max(lineWidth, 0) / 2
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for subpath in subpaths {
            for p in subpath {
                minX = min(minX, Double(p.x)); minY = min(minY, Double(p.y))
                maxX = max(maxX, Double(p.x)); maxY = max(maxY, Double(p.y))
            }
        }
        guard minX <= maxX, fill != nil || stroke != nil else { return }
        // A pixel of margin for the antialiased edge.
        minX -= half + 1; minY -= half + 1; maxX += half + 1; maxY += half + 1
        let scale = max(surface.displayScale, 0.001)
        let width = min(4096, Int(((maxX - minX) * scale).rounded(.up)))
        let height = min(4096, Int(((maxY - minY) * scale).rounded(.up)))
        guard width > 0, height > 0 else { return }
        var hasher = Hasher()
        for subpath in subpaths {
            hasher.combine(subpath.count)
            for p in subpath { hasher.combine(Double(p.x) - minX); hasher.combine(Double(p.y) - minY) }
        }
        hasher.combine(closed)
        hasher.combine(fill)
        hasher.combine(stroke)
        hasher.combine(lineWidth)
        hasher.combine(width)
        hasher.combine(height)
        let key = RasterKey.path(hasher.finalize())
        flushRects()
        guard let pass else { return }
        func rasterizePath() -> RasterTexture? {
            // The points in device pixels, from the raster's corner.
            let rings = subpaths.map { $0.map { (Double($0.x) - minX) * scale } }
            let ringsY = subpaths.map { $0.map { (Double($0.y) - minY) * scale } }
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            var fillCoverage = [Float]()
            if fill != nil {
                fillCoverage = PathRaster.fill(xs: rings, ys: ringsY, width: width, height: height)
            }
            var strokeCoverage = [Float]()
            if stroke != nil, lineWidth > 0 {
                strokeCoverage = PathRaster.stroke(
                    xs: rings, ys: ringsY, closed: closed, halfWidth: half * scale, width: width, height: height)
            }
            for i in 0..<(width * height) {
                var r = 0.0, g = 0.0, b = 0.0, a = 0.0
                if let fill, !fillCoverage.isEmpty {
                    let alpha = fill.opacity * Double(fillCoverage[i])
                    r = fill.red * alpha; g = fill.green * alpha; b = fill.blue * alpha; a = alpha
                }
                if let stroke, !strokeCoverage.isEmpty {
                    let alpha = stroke.opacity * Double(strokeCoverage[i])
                    r = stroke.red * alpha + r * (1 - alpha)
                    g = stroke.green * alpha + g * (1 - alpha)
                    b = stroke.blue * alpha + b * (1 - alpha)
                    a = alpha + a * (1 - alpha)
                }
                rgba[i * 4] = UInt8(min(255, max(0, (r * 255).rounded())))
                rgba[i * 4 + 1] = UInt8(min(255, max(0, (g * 255).rounded())))
                rgba[i * 4 + 2] = UInt8(min(255, max(0, (b * 255).rounded())))
                rgba[i * 4 + 3] = UInt8(min(255, max(0, (a * 255).rounded())))
            }
            guard let made = surface.upload(width: width, height: height, rgba: rgba) else { return nil }
            keepRaster(made, key: key)
            return made
        }
        guard let texture = cachedRaster(key) ?? rasterizePath() else { return }
        let rect = CGRect(x: minX, y: minY, width: Double(width) / scale, height: Double(height) / scale)
        pass.drawTextured(vertices: imageVertices(rect), texture: texture)
    }

    private func drawRaster(key: RasterKey, in rect: CGRect, spec: () -> String) {
        flushRects()
        guard let pass, let texture = rasterTexture(key: key, spec: spec) else { return }
        pass.drawTextured(vertices: imageVertices(rect), texture: texture)
    }

    /// Fetch (or rasterize + cache) the texture for a raster spec. The host
    /// returns [width u32 LE][height u32 LE][rgba…]; empty means "not ready"
    /// (e.g. an image still loading — the host re-renders when it lands).
    /// `recolor`: a template's, the raster's alpha filled with that colour
    /// (the colour part of `key`). `spec`, the host's JSON, is made only
    /// when the raster isn't cached.
    private func rasterTexture(key: RasterKey, spec: () -> String, recolor: HostColor? = nil) -> RasterTexture? {
        if let cached = cachedRaster(key) {
            return cached
        }
        let payload = services.rasterize(spec())
        guard payload.count > 8 else { return nil }
        let width = Int(payload[0]) | Int(payload[1]) << 8 | Int(payload[2]) << 16 | Int(payload[3]) << 24
        let height = Int(payload[4]) | Int(payload[5]) << 8 | Int(payload[6]) << 16 | Int(payload[7]) << 24
        guard width > 0, height > 0, height <= (payload.count - 8) / 4 / width else { return nil }
        var rgba = Array(payload[8..<(8 + width * height * 4)])
        if let tint = recolor {
            // Premultiplied: each pixel's colour is the tint at its alpha.
            for i in stride(from: 0, to: rgba.count, by: 4) {
                let alpha = Double(rgba[i + 3]) / 255 * tint.opacity
                rgba[i] = UInt8(min(255, (tint.red * alpha * 255).rounded()))
                rgba[i + 1] = UInt8(min(255, (tint.green * alpha * 255).rounded()))
                rgba[i + 2] = UInt8(min(255, (tint.blue * alpha * 255).rounded()))
                rgba[i + 3] = UInt8(min(255, (alpha * 255).rounded()))
            }
        }
        guard let texture = surface.upload(width: width, height: height, rgba: rgba) else { return nil }
        keepRaster(texture, key: key)
        #if os(iOS)
        if case .labelMask = key {
            rasterCache[ScaledRasterKey(content: key, scale: surface.displayScale)]?.coverage = .init(rgba)
        }
        #endif
        return texture
    }

    /// A cached raster's texture, marked as drawn this frame.
    private func cachedRaster(_ key: RasterKey) -> RasterTexture? {
        let scaled = ScaledRasterKey(content: key, scale: surface.displayScale)
        guard let index = rasterCache.index(forKey: scaled) else { return nil }
        rasterCache.values[index].lastUsed = frameNumber
        return rasterCache.values[index].texture
    }

    /// Caches a raster's texture. Beyond the budget, evicts the least
    /// recently drawn down to three quarters of it (so a run of misses
    /// doesn't sort the cache for each), sparing what this frame drew.
    private func keepRaster(_ texture: RasterTexture, key: RasterKey) {
        let scaled = ScaledRasterKey(content: key, scale: surface.displayScale)
        rasterCache[scaled] = CachedRaster(texture: texture, lastUsed: frameNumber)
        guard rasterCache.count > rasterBudget else { return }
        let stale = rasterCache.filter { $0.value.lastUsed != frameNumber }
            .sorted { $0.value.lastUsed < $1.value.lastUsed }
        for (key, entry) in stale.prefix(rasterCache.count - rasterBudget * 3 / 4) {
            rasterCache.removeValue(forKey: key)
            surface.discard(entry.texture)
        }
    }

    private func imageSpec(_ source: String, isRemote: Bool) -> String {
        "{\"kind\":\"image\",\"source\":\"\(jsonEscapedGPU(source))\",\"remote\":\(isRemote)}"
    }

    private func imageVertices(_ dest: CGRect) -> [Float] {
        #if os(iOS)
        compositePending(before: dest)
        #endif
        let image = transform
        guard imageClips.contains(where: { $0.clip.needsClipping(dest, image: image) }) else { return quadVertices(dest) }
        return RoundedImageClip.vertices(in: dest, clips: imageClips.map(\.clip), scale: surface.displayScale, image: image)
    }

    private func quadVertices(_ rect: CGRect) -> [Float] {
        let x0 = Float(rect.minX)
        let y0 = Float(rect.minY)
        let x1 = Float(rect.maxX)
        let y1 = Float(rect.maxY)
        return [
            x0, y0, 0, 0, x1, y0, 1, 0, x0, y1, 0, 1,
            x1, y0, 1, 0, x1, y1, 1, 1, x0, y1, 0, 1,
        ]
    }

    // MARK: - Forwarded services

    public var caretPositions: HostCaretPositions? { services.caretPositions }
    public var showsTextInput: Bool { services.showsTextInput }
    public var hearsKeys: Bool { services.hearsKeys }
    public var embedsWebViews: Bool { services.embedsWebViews }
    public func endWebView(id: String) { services.endWebView(id: id) }
    public func textAdvance(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?) -> Double {
        services.textAdvance(text, fontSize: fontSize, weight: weight, family: family, design: design)
    }
    public func textLineHeight(fontSize: Double, weight: Int, family: String?, design: String?) -> Double {
        services.textLineHeight(fontSize: fontSize, weight: weight, family: family, design: design)
    }
    public func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize {
        services.measureText(text, fontSize: fontSize, weight: weight, wrapWidth: wrapWidth)
    }
    public func textBlocks(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?, wrapWidth: Double) -> [HostTextBlock] {
        services.textBlocks(text, fontSize: fontSize, weight: weight, family: family, design: design, wrapWidth: wrapWidth)
    }

    public func measureText(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?, wrapWidth: Double?) -> CGSize {
        services.measureText(text, fontSize: fontSize, weight: weight, family: family, design: design, wrapWidth: wrapWidth)
    }

    public func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus {
        services.imageInfo(source, isRemote: isRemote)
    }

    public func syncHostViews(_ viewsJSON: String) { services.syncHostViews(viewsJSON) }
    public func beginHostViewSync() {
        // The tree is drawn: the host's own drawing goes over it.
        flushRects()
        surface.finishDrawing()
        pass = nil
        services.beginHostViewSync()
    }
    public func syncWebView(id: String, url: String, frame: CGRect) { services.syncWebView(id: id, url: url, frame: frame) }
    public func syncNativeControl(id: String, kind: String, value: String, options: [String], frame: CGRect) {
        services.syncNativeControl(id: id, kind: kind, value: value, options: options, frame: frame)
    }
    public func endHostViewSync() { services.endHostViewSync() }
    public func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double) {
        services.beginTextInput(text, in: rect, fontSize: fontSize)
    }
    public func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                               secure: Bool, multiline: Bool, monospaced: Bool) {
        services.beginTextInput(text, in: rect, fontSize: fontSize, secure: secure,
                                multiline: multiline, monospaced: monospaced)
    }
    public func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                               secure: Bool, multiline: Bool, monospaced: Bool, drawn: Bool) {
        services.beginTextInput(text, in: rect, fontSize: fontSize, secure: secure,
                                multiline: multiline, monospaced: monospaced, drawn: drawn)
    }
    public func setTextSelection(_ text: String, start: Int, end: Int) {
        services.setTextSelection(text, start: start, end: end)
    }
    public func endTextInput() { services.endTextInput() }
    public func scheduleRender() { services.scheduleRender() }
    public var darkWindowBackground: HostColor? { services.darkWindowBackground }
    public func now() -> Double { services.now() }
    public func setColorScheme(dark: Bool) { services.setColorScheme(dark: dark) }
    public func log(_ message: String) { services.log(message) }
    public func openURL(_ url: String) { services.openURL(url) }
    public func platformCommand(_ key: String, _ value: String) { services.platformCommand(key, value) }
    public func hostValue(_ key: String) -> String? { services.hostValue(key) }
    public func hostRequest(_ key: String, _ value: String) async -> String? { await services.hostRequest(key, value) }
    public func captureScreenshot() async -> [UInt8]? { await services.captureScreenshot() }
    public func registerImage(_ source: String, bytes: [UInt8]) { services.registerImage(source, bytes: bytes) }

    // MARK: - SwiftMap tile scenes (the `Map` view's host renderer)

    public func drawHostView(
        id: String, kind: String, value: String, params: [String: String], in rect: CGRect
    ) -> Bool {
        #if os(WASI)
        if kind == "metal" {
            return drawMetalView(token: value, rect: rect)
        }
        #endif
        #if canImport(SwiftMap)
        guard kind == "map" else { return false }
        #if os(iOS)
        compositePending()
        #endif
        drawMap(id: id, cameraCSV: value, params: params, rect: rect)
        return true
        #else
        return false
        #endif
    }

    // The web composites a MetalView's offscreen frame into the UI pass.
    #if os(WASI)
    /// Draws a `MetalView`'s frame (Isomer's module renders it into a
    /// texture on this device; `token` is the view's) into the node's rect.
    /// `size` is in points; the view chooses its pixels, up to `displayScale`
    /// to a point. Set by the Isomer module for the WebGPU canvas.
    public nonisolated(unsafe) static var metalViewFrame: ((_ token: String, _ size: CGSize, _ displayScale: Double) -> (any MTLTexture)?)?

    private func drawMetalView(token: String, rect: CGRect) -> Bool {
        guard let pass, let frame = Self.metalViewFrame else { return false }
        guard let texture = frame(token, rect.size, surface.displayScale) else { return false }
        flushRects()
        let quad: [Float] = [
            Float(rect.minX), Float(rect.minY), 0, 0,
            Float(rect.maxX), Float(rect.minY), 1, 0,
            Float(rect.minX), Float(rect.maxY), 0, 1,
            Float(rect.maxX), Float(rect.minY), 1, 0,
            Float(rect.maxX), Float(rect.maxY), 1, 1,
            Float(rect.minX), Float(rect.maxY), 0, 1,
        ]
        pass.drawTextured(vertices: quad, texture: texture)
        // A Metal view draws every frame, as MTKView does by default.
        services.scheduleRender()
        return true
    }
    #endif

    #if canImport(SwiftMap)
    private func drawMap(id: String, cameraCSV: String, params: [String: String], rect: CGRect) {
        guard let pass, rect.width > 1, rect.height > 1 else { return }
        flushRects()

        let state: MapHostState
        if let existing = mapStates[id] {
            state = existing
        } else {
            state = MapHostState(surface: surface, services: services)
            mapStates[id] = state
        }

        // Camera: the app's binding wins whenever its value changes (the
        // engine's own clamping must not fight an unchanged binding, so the
        // last-applied CSV is the comparison key, not the camera).
        if cameraCSV != state.lastCameraCSV {
            state.lastCameraCSV = cameraCSV
            let parts = cameraCSV.split(separator: ",").compactMap { Double($0) }
            if parts.count == 5 {
                state.engine.camera = SwiftMap.MapCamera(
                    latitude: parts[0], longitude: parts[1], zoom: parts[2],
                    bearing: parts[3], tilt: parts[4]
                )
            }
        }
        if let spec = params["annotations"], spec != state.lastAnnotations {
            state.lastAnnotations = spec
            state.engine.setAnnotations(spec: spec)
        }
        if let spec = params["polygons"], spec != state.lastPolygons {
            state.lastPolygons = spec
            state.engine.setPolygons(spec: spec)
        }
        if let spec = params["polylines"], spec != state.lastPolylines {
            state.lastPolylines = spec
            state.engine.setPolylines(spec: spec)
        }

        state.engine.resize(width: rect.width, height: rect.height)
        state.pollTiles(scale: surface.displayScale)
        let frame = state.engine.buildFrame()
        state.redrawTiles(in: frame, scale: surface.displayScale)

        // Draw the scene into this node's rect: scissor to it (respecting
        // the current clip) and remap the frame's viewport-NDC matrices into
        // the rect's corner of the target.
        let clip = clipStack.last.map { $0.clipped(to: rect) } ?? rect
        let pixels = DrawingTransform.pixelBounds(
            clip.offsetBy(dx: -viewport.minX, dy: -viewport.minY), scale: surface.displayScale)
        pass.setScissor(x: Int(pixels.minX), y: Int(pixels.minY),
                        width: Int(pixels.width), height: Int(pixels.height))
        let region = RegionTransform(
            targetWidth: viewport.width, targetHeight: viewport.height,
            rect: rect.offsetBy(dx: -viewport.minX, dy: -viewport.minY))
        state.scene.draw(frame: frame, into: pass, transform: region.transform)

        // Restore the UI renderer's state.
        applyScissor()
        pass.setTransform(currentMatrix())
    }
    #endif
}

#if canImport(SwiftMap)

/// The engine-host half of one `Map` node: SwiftMap decides what to fetch
/// and when to redraw; tiles are fetched and decoded through the services
/// bridge's existing image machinery (`imageInfo` starts the download,
/// `rasterize` returns the pixels — polled each frame until ready).
private final class MapHostState: SwiftMap.MapEngineHost {
    let engine: SwiftMap.MapEngine
    let scene: MetalMapScene
    let services: HostBridge
    var pending: [SwiftMap.TileKey: String] = [:]
    /// The tiles the scene has, by texture key: where each came from, and the display scale its pixels were made for.
    private var drawn: [String: (url: String, scale: Double)] = [:]
    var lastCameraCSV = ""
    var lastAnnotations = ""
    var lastPolygons = ""
    var lastPolylines = ""

    init(surface: MetalRenderSurface, services: HostBridge) {
        engine = SwiftMap.MapEngine()
        scene = MetalMapScene(pipelines: surface.pipelines)
        self.services = services
        engine.host = self
    }

    // MARK: MapEngineHost

    func requestTile(key: SwiftMap.TileKey, url: String) {
        pending[key] = url
        // Starts the download; completion arrives through the host's image
        // drain, which schedules a render — pollTiles picks it up then.
        _ = services.imageInfo(url, isRemote: true)
    }

    func evictTile(key: SwiftMap.TileKey) {
        drawn[key.id] = nil
        scene.removeTexture(forKey: key.id)
    }

    func setNeedsRender() {
        services.scheduleRender()
    }

    /// Resolve pending tiles whose bytes have arrived.
    func pollTiles(scale: Double) {
        guard !pending.isEmpty else { return }
        for (key, url) in pending {
            switch services.imageInfo(url, isRemote: true) {
            case .loading:
                continue
            case .failed:
                pending[key] = nil
                engine.tileFailed(key: key)
            case .ready:
                pending[key] = nil
                if drawTile(url, scale: scale, forKey: key.id) {
                    engine.tileLoaded(key: key)
                } else {
                    engine.tileFailed(key: key)
                }
            }
        }
    }

    /// The frame's tiles that were made for another display scale (a page zoomed since, a window on another screen),
    /// made again for this one from the pictures the host still has. A tile stays as it was where that can't be done.
    func redrawTiles(in frame: SwiftMap.MapFrame, scale: Double) {
        for key in Set(frame.quads.map(\.textureKey)) {
            guard let tile = drawn[key], tile.scale != scale else { continue }
            if case .loading = services.imageInfo(tile.url, isRemote: true) { continue }
            if !drawTile(tile.url, scale: scale, forKey: key) { drawn[key] = (tile.url, scale) }
        }
    }

    /// Decode through the raster service, at the display scale, and hand the
    /// texture to the scene. (Tiles are opaque, so the service's
    /// premultiplied output is also valid straight alpha.)
    private func drawTile(_ url: String, scale: Double, forKey key: String) -> Bool {
        let payload = services.rasterize(
            "{\"kind\":\"image\",\"source\":\"\(url)\",\"remote\":true}")
        guard payload.count > 8 else { return false }
        let width = Int(payload[0]) | Int(payload[1]) << 8
            | Int(payload[2]) << 16 | Int(payload[3]) << 24
        let height = Int(payload[4]) | Int(payload[5]) << 8
            | Int(payload[6]) << 16 | Int(payload[7]) << 24
        guard width > 0, height > 0, height <= (payload.count - 8) / 4 / width,
              scene.setTexture(rgba: Array(payload[8...]), width: width, height: height, forKey: key) else { return false }
        drawn[key] = (url, scale)
        return true
    }
}

/// Remaps SwiftMap's viewport-relative clip-space matrices
/// into one node's rect of the full render target: with `S` scaling NDC
/// by (rect.w/W, rect.h/H) and translating to the rect's center, transforms
/// become `S * M` (the `w` term keeps tilt perspective-correct).
private struct RegionTransform {
    private let scaleX: Double
    private let scaleY: Double
    private let offsetX: Double
    private let offsetY: Double

    init(targetWidth: Double, targetHeight: Double, rect: CGRect) {
        let width = max(targetWidth, 1)
        let height = max(targetHeight, 1)
        scaleX = rect.width / width
        scaleY = rect.height / height
        offsetX = 2 * rect.midX / width - 1
        offsetY = 1 - 2 * rect.midY / height
    }

    func transform(_ matrix: [Double]) -> [Double] {
        guard matrix.count == 16 else { return matrix }
        var out = matrix
        for column in 0..<4 {
            let x = matrix[column * 4]
            let y = matrix[column * 4 + 1]
            let w = matrix[column * 4 + 3]
            out[column * 4] = scaleX * x + offsetX * w
            out[column * 4 + 1] = scaleY * y + offsetY * w
        }
        return out
    }
}

#endif

private func jsonEscapedGPU(_ text: String) -> String {
    var out = ""
    for character in text {
        switch character {
        case "\\": out += "\\\\"
        case "\"": out += "\\\""
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\r\n": out += "\\r\\n"
        case "\t": out += "\\t"
        default: out.append(character)
        }
    }
    return out
}

/// What a cached raster is of (`MetalRenderer.rasterCache`): made on every
/// draw, hits included, so a struct rather than the host's JSON spec.
private enum RasterKey: Hashable {
    case text(String, size: Double, weight: Int, family: String?, design: String?, wrap: Double, color: HostColor,
              colors: [HostTextColor], background: HostColor? = nil)
    case gradient(width: Double, height: Double, radius: Double, gradient: String)
    case shadow(width: Double, height: Double, corner: Double, blur: Double, color: HostColor)
    /// A template's tint is part of its key.
    case image(source: String, isRemote: Bool, template: HostColor?)
    case path(Int)
    case outline(String, side: Int, bold: Bool, tint: HostColor)
    case capsules(width: Int, height: Int, layers: [CapsuleLayer], opacity: Double)
    case symbol(String, size: Double, width: Double, height: Double, tint: HostColor, phase: Int,
                canvasWidth: Int, opacity: Double)
    #if os(iOS)
    case symbolMask(String, size: Double, width: Double, height: Double)
    case labelMask(String, size: Double, weight: Int, family: String?, design: String?, wrap: Double, segmented: Bool)
    #endif
}

private struct CachedRaster {
    var texture: RasterTexture
    var lastUsed: Int
    #if os(iOS)
    var coverage: MetalRenderer.CapsuleGroup.Coverage?
    #endif
}
