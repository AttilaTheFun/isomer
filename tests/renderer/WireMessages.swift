import IsomerSwiftUI
import IsomerWire

// tree.proto's messages as swift-protobuf generates and parses them, mapped
// field by field into the types Isomer's own reader fills: what the reader is
// held to (checkWireBytes).

extension IsoFlat_ColorRGBA {
    init(_ wire: Wire_Color) { self.init(r: wire.r, g: wire.g, b: wire.b, a: wire.a) }
}

extension IsoFlat_ShadowSpec {
    init(_ wire: Wire_Shadow) {
        self.init(color: IsoFlat_ColorRGBA(wire.color), radius: wire.radius, x: wire.x, y: wire.y)
    }
}

/// A case by its number in tree.proto; one the reader doesn't know is its first.
private func known<Case: RawRepresentable>(_ number: Int, _ first: Case) -> Case where Case.RawValue == UInt8 {
    Case(rawValue: UInt8(clamping: number)) ?? first
}

extension IsoFlat_Node {
    init(_ wire: Wire_Node) {
        self.init()
        kind = known(wire.kind.rawValue, IsoFlat_Kind.box)
        v = wire.hasV ? wire.v : nil
        num = wire.hasNum ? wire.num : nil
        id = wire.hasID ? wire.id : nil
        size = wire.hasSize ? wire.size : nil
        weight = wire.hasWeight ? wire.weight : nil
        color = wire.hasColor ? IsoFlat_ColorRGBA(wire.color) : nil
        lines = wire.hasLines ? wire.lines : nil
        shape = wire.hasShape ? known(wire.shape.rawValue, IsoFlat_Shape.rect) : nil
        fill = wire.hasFill ? IsoFlat_ColorRGBA(wire.fill) : nil
        stroke = wire.hasStroke ? IsoFlat_ColorRGBA(wire.stroke) : nil
        strokeWidth = wire.hasStrokeWidth ? wire.strokeWidth : nil
        axis = wire.hasAxis ? known(wire.axis.rawValue, IsoFlat_Axis.horizontal) : nil
        spacing = wire.hasSpacing ? wire.spacing : nil
        min = wire.hasMin ? wire.min : nil
        src = wire.hasSrc ? wire.src : nil
        remote = wire.hasRemote ? wire.remote : nil
        resizable = wire.hasResizable ? wire.resizable : nil
        fit = wire.hasFit ? wire.fit : nil
        placeholder = wire.hasPlaceholder ? wire.placeholder : nil
        edit = wire.hasEdit ? wire.edit : nil
        view = wire.hasView ? wire.view : nil
        options = wire.options.map { $0 }
        params = wire.params.map { IsoFlat_KV(key: $0.key, value: $0.value) }
        growW = wire.growW
        growH = wire.growH
        alignH = wire.hasAlignH ? known(wire.alignH.rawValue, IsoFlat_Align.start) : nil
        alignV = wire.hasAlignV ? known(wire.alignV.rawValue, IsoFlat_Align.start) : nil
        shadow = wire.hasShadow ? IsoFlat_ShadowSpec(wire.shadow) : nil
        padding = wire.padding
        width = wire.hasWidth ? wire.width : nil
        height = wire.hasHeight ? wire.height : nil
        expandW = wire.expandW
        expandH = wire.expandH
        radius = wire.hasRadius ? wire.radius : nil
        opacity = wire.hasOpacity ? wire.opacity : nil
        bg = wire.hasBg ? IsoFlat_ColorRGBA(wire.bg) : nil
        gradient = wire.hasGradient ? wire.gradient : nil
        tap = wire.hasTap ? wire.tap : nil
        feedback = wire.hasFeedback ? wire.feedback : nil
        style = wire.hasStyle ? known(wire.style.rawValue, IsoFlat_PresentationStyle.sheet) : nil
        title = wire.hasTitle ? wire.title : nil
        message = wire.hasMessage ? wire.message : nil
        dismiss = wire.hasDismiss ? wire.dismiss : nil
        ch = wire.ch.map(IsoFlat_Node.init)
        offsetX = wire.hasOffsetX ? wire.offsetX : nil
        offsetY = wire.hasOffsetY ? wire.offsetY : nil
        scale = wire.hasScale ? wire.scale : nil
        drag = wire.hasDrag ? wire.drag : nil
        key = wire.hasKey ? wire.key : nil
    }
}
