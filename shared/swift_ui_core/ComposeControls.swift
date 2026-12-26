// Geometry for controls drawn with Jetpack Compose's conventions. Keep the
// application's label, action, tint, shape overrides and ToggleStyle intact.
import Foundation
internal import IsomerSwiftUI

enum ComposeButton {
    private static func regularBordered(_ node: RenderNode) -> Bool {
        (node.buttonStyleName == "bordered" || node.buttonStyleName == "borderedProminent")
            && node.buttonControlSize == nil && node.buttonBorderShape == nil
    }

    static func configure(_ node: RenderNode, scale: CGFloat) {
        guard regularBordered(node), scale.isFinite, scale > 0 else { return }
        // Modifier.padding rounds each edge independently. At 2.75x, for
        // instance, a pair of 14 dp insets occupies 39 + 39 pixels.
        func inset(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let padding = node.padding
        node.padding = EdgeInsets(
            top: inset(padding.top), leading: inset(padding.leading),
            bottom: inset(padding.bottom), trailing: inset(padding.trailing))
    }

    static func drawBackground(_ node: RenderNode, host: HostBridge) -> Bool {
        guard regularBordered(node),
              Renderer.current.componentStyle == .jetpackCompose || node.cornerRadius == 9999,
              node.background.count == 1, let background = node.background.first,
              case .shape(.rectangle, let fill?, nil) = background.kind,
              node.cornerRadius.isFinite, node.cornerRadius > 0,
              let raster = host as? ControlRasterDrawing else { return false }
        // Only the built-in rounded fill goes through the cached vector
        // service. Disabled label opacity is already in the text colour.
        let frame = background.frame
        let ink = fill.hostColor
        let faded = Renderer.current.componentStyle == .swiftUI && node.buttonDisabled &&
            node.children.first?.colorAuto == true
        let layer = CapsuleLayer(CGRect(origin: .zero, size: frame.size),
                                 fill: ink, outline: nil, lineWidth: 0,
                                 cornerRadius: Double(node.cornerRadius),
                                 labelOpacity: faded ? DrawnButton.disabledTitleOpacity : 1)
        return raster.drawCapsules(in: frame, layers: [layer], opacity: 1)
    }
}

private func drawMaterialLayers(_ layers: [CapsuleLayer], in frame: CGRect, host: HostBridge) -> Bool {
    if let raster = host as? ControlRasterDrawing,
       raster.drawCapsules(in: frame, layers: layers, opacity: 1) { return true }
    for layer in layers {
        let rect = CGRect(x: frame.minX + layer.x, y: frame.minY + layer.y,
                          width: layer.width, height: layer.height)
        let radius = layer.cornerRadius ?? min(layer.width, layer.height) / 2
        func paint(_ radius: Double) {
            host.fillRect(rect, cornerRadius: radius, color: layer.fill)
            if let outline = layer.outline {
                host.strokeRect(rect, cornerRadius: radius, lineWidth: layer.lineWidth, color: outline)
            }
        }
        guard let end = layer.endRadius, end != radius else {
            paint(radius)
            continue
        }
        // The portable rounded rectangle has a single radius. Clip each
        // end independently when the surface declines the vector raster.
        let left = CGRect(x: rect.minX, y: rect.minY, width: rect.width / 2, height: rect.height)
        let right = left.offsetBy(dx: left.width, dy: 0)
        for (clip, corner) in [(left, radius), (right, end)] {
            host.pushClip(clip, cornerRadius: 0)
            paint(corner)
            host.popClip()
        }
    }
    return false
}

struct ComposeSegmented: View, _InternalPrimitiveView {
    let options: [String]
    let selectedIndex: Int
    let disabled: Bool
    let fillsRow: Bool
    let onSelect: (Int) -> Void

    typealias Body = Never
    var body: Never { fatalError("primitive view") }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let scale = max(1, Runtime.shared.displayScale)
        let row = RenderNode(kind: .stack(.horizontal))
        let overlap = scale.rounded() / scale
        row.stackSpacing = -overlap
        let font = Font(size: 14, weight: .medium, textStyle: "materialLabelLarge")
        // Form and List rows request fillMaxWidth. Otherwise IntrinsicSize.Min
        // gives every segment the width of the longest label plus icon and insets.
        if !fillsRow,
           let widest = options.map({ Runtime.shared.cachedMeasure(text: $0, font: font, wrapWidth: nil).width }).max() {
            let insets = 2 * (12 * scale).rounded() / scale
            let width = (widest * scale).rounded(.up) / scale + ComposeSegment.iconSlot(scale) + insets
            row.maxWidth = CGFloat(options.count) * (width - overlap) + overlap
        }
        row.children = options.indices.map { index in
            let segment = ComposeSegment(first: index == 0, last: index == options.count - 1,
                                         selected: index == selectedIndex, disabled: disabled)
            let label = RenderNode(kind: .text(options[index]))
            label.font = font
            label.color = segment.content
            label.lineLimit = 1
            let box = RenderNode.box(child: label)
            box.expandsWidth = true
            box.fixedHeight = 48
            box.padding.leading = segment.selected ? ComposeSegment.iconSlot(scale) : 0
            box.composeSegment = segment
            // The selected outline owns both shared edges.
            box.zIndex = segment.selected ? 1 : 0
            if disabled {
                box.blocksBackgroundTaps = true
            } else {
                box.tapAction = { onSelect(index) }
                box.pressFeedback = .ripple
            }
            return box
        }
        return row
    }
}

struct ComposeSegment {
    let first, last, selected, disabled: Bool
    var content: Color {
        if disabled && selected { return MaterialPalette.onSurface.opacity(0.38) }
        return selected ? MaterialPalette.role(0x101C2B, 0xD7E3F7) : MaterialPalette.onSurface
    }

    static func iconSlot(_ scale: CGFloat) -> CGFloat {
        ((18 * scale).rounded() + (8 * scale).rounded()) / scale
    }

    func draw(_ node: RenderNode, pass: RenderPass) {
        let host = pass.host
        let scale = max(1, Runtime.shared.displayScale)
        let height = (40 * scale).rounded() / scale
        let frame = CGRect(x: node.frame.minX, y: node.frame.midY - height / 2,
                           width: (node.frame.width * scale).rounded() / scale, height: height)
        let border = MaterialPalette.outline.opacity(disabled && selected ? 0.12 : 1)
        let selectedFill = MaterialPalette.role(0xD7E3F7, 0x3B4858)
        let layer = CapsuleLayer(CGRect(origin: .zero, size: frame.size),
                                 fill: (selected ? selectedFill : MaterialPalette.surface).hostColor,
                                 outline: border.hostColor, lineWidth: 1,
                                 cornerRadius: first ? height / 2 : 0, endRadius: last ? height / 2 : 0)
        let rendered = drawMaterialLayers([layer], in: frame, host: host)
        guard let label = node.children.first else { return }
        // A rectangle inset by half the radius lies inside the curved
        // border. Leave a pixel for snapping the glyph texture to the grid.
        let inset = height / 4 + 1 / scale
        if rendered, layer.fill.opacity == 1, pass.alpha == 1,
           label.frame.minX >= frame.minX + inset, label.frame.maxX <= frame.maxX - inset,
           label.frame.minY >= frame.minY + inset, label.frame.maxY <= frame.maxY - inset {
            pass.controlLabel = (label, layer.fill)
        }
        guard selected else { return }
        let iconPixels = (18 * scale).rounded()
        let side = iconPixels / scale
        // Center the icon inside the 20 sp label line. Each placement in
        // the chain rounds to the physical grid independently.
        let line = (20 * scale).rounded()
        let top = (((40 * scale).rounded() - line) / 2).rounded() + ((line - iconPixels) / 2).rounded()
        let icon = CGRect(x: label.frame.minX - Self.iconSlot(scale), y: frame.minY + top / scale,
                          width: side, height: side)
        if let raster = host as? ControlRasterDrawing,
           raster.drawSymbol("material.check", in: icon, fontSize: 18, color: content.hostColor, opacity: 1) { return }
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: icon.minX + x * side / 24, y: icon.minY + y * side / 24)
        }
        host.drawPath([[point(3, 12), point(9, 18), point(21, 6)]], closed: [false],
                      fill: nil, stroke: content.hostColor, lineWidth: side / 12)
    }
}

enum ComposeControlSymbol {
    static func imageOpacity(_ node: RenderNode) -> Double {
        // Compose dims the tinted image in its own graphics layer.
        guard node.symbolIsImage, node.opacity != 1,
              node.symbolName == "square" || node.symbolName == "checkmark.square.fill" else { return 1 }
        return node.opacity
    }

    static func side(_ name: String, fontSize: CGFloat) -> CGFloat? {
        // The plain ToggleStyle supplies its own images. Compose has a
        // vector for square and uses the text fallback for checkmark.square.fill.
        guard name == "square" else { return nil }
        let side = fontSize * 1.15
        let scale = Runtime.shared.displayScale
        return scale.isFinite && scale > 0 ? (side * scale).rounded() / scale : side
    }

    static func draw(_ name: String, in frame: CGRect, tint: Color,
                     secondary _: Color?, host: HostBridge) -> Bool {
        guard name == "square" else { return false }
        // Same 24-unit viewport as the Android symbol, for hosts without
        // that vector service. The stroke is centered on the 3...21 box.
        let unit = min(frame.width, frame.height) / 24
        guard unit.isFinite, unit > 0 else { return false }
        let box = CGRect(x: frame.midX - 9 * unit, y: frame.midY - 9 * unit,
                         width: 18 * unit, height: 18 * unit)
        host.strokeRect(box, cornerRadius: Double(2 * unit), lineWidth: Double(2 * unit),
                        color: tint.hostColor)
        return true
    }
}
