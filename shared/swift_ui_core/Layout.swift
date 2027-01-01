// Layout: a simplified SwiftUI-style negotiation. Parents propose sizes,
// children report what they need; flexible children (spacers, expanding
// frames, bare shapes) absorb leftover space in stacks.

import Foundation
internal import IsomerSwiftUI

private extension RenderNode {
    var resolvedStackSpacing: CGFloat {
        // The default Label has a native icon-title gap. Custom label
        // styles supply ordinary stacks and retain their own spacing.
        if isLabel, Renderer.current.componentStyle == .swiftUI { return 8 }
        return stackSpacing ?? 8
    }
}

struct LayoutContext {
    let measureText: (String, Font, CGFloat?) -> CGSize
    let imageInfo: (String, Bool) -> ImageStatus
    var lineHeight: (Font) -> CGFloat = { $0.size * 1.3 }
    var usesDrawnSymbols = false
    var symbolSize: ((String, Double) -> CGSize?)?
    /// Whether the host has an outline of a symbol that has none here.
    var outlinesSymbol: ((String) -> Bool)?
    var margins: SurfaceMargins?
    /// Axis of the enclosing stack (affects Divider / Spacer orientation).
    var parentAxis: StackAxis = .vertical
    /// The layout pass this context is for, each context made a pass of its
    /// own (its copies, a stack's children's, share it): what a node's
    /// remembered measure is good for (`measure`).
    let generation: Int = LayoutContext.nextGeneration()
    /// What the layout reads besides the tree (the window, the text's
    /// measure): layout kept from a frame with other inputs is not reused.
    var inputs = 0

    nonisolated(unsafe) private static var generations = 0
    private static func nextGeneration() -> Int {
        generations &+= 1
        return generations
    }
}

/// Whether a stack gives a child a share of the space its rigid children
/// leave. What a box or a stack holds says, so the answer is remembered for
/// the rest of the pass, as a measure is: every stack around a view asked it
/// of all that is in the view again. (Not where a ViewThatFits decides: its
/// choice is made as it is measured.)
func isFlexible(_ node: RenderNode, along axis: StackAxis, pass: Int) -> Bool {
    var remembered = true
    return isFlexible(node, along: axis, pass: pass, remembered: &remembered)
}

private func isFlexible(_ node: RenderNode, along axis: StackAxis, pass: Int, remembered: inout Bool) -> Bool {
    if axis == .horizontal {
        if node.fixedWidth != nil { return false }
        if node.expandsWidth { return true }
    } else {
        if node.fixedHeight != nil { return false }
        if node.expandsHeight { return true }
    }
    let known: UInt8 = axis == .horizontal ? 1 : axis == .vertical ? 4 : 16
    if node.flexibleInPass != pass {
        node.flexibleInPass = pass
        node.flexibleKnown = 0
    }
    let answers = node.flexibleKnown
    if answers & known != 0 { return answers & (known << 1) != 0 }
    _layoutCounts.lookedInto &+= 1
    var own = true
    let answer = isFlexibleByKind(node, along: axis, pass: pass, remembered: &own)
    if own { node.flexibleKnown |= answer ? known | known << 1 : known } else { remembered = false }
    return answer
}

private func isFlexibleByKind(_ node: RenderNode, along axis: StackAxis, pass: Int, remembered: inout Bool) -> Bool {
    switch node.kind {
    case .spacer:
        return node.spacerAxis == nil || node.spacerAxis == axis
    case .divider:
        // As long as its stack is across.
        return axis == (node.spacerAxis == .horizontal ? .vertical : .horizontal)
    case .text, .hostView:
        return false
    case .scroll(let scrollAxis):
        // A vertical scroll takes the space it is offered both ways; a
        // horizontal one hugs its content's height, as SwiftUI's does (a
        // strip of cards, a line of code), and stretches only sideways.
        return scrollAxis == .vertical || axis == .horizontal
    case .shape, .gradient, .geometryReader:
        return true
    case .progress(let value):
        // Determinate bar stretches horizontally; spinner is fixed.
        return value != nil && axis == .horizontal
    case .textField:
        return node.textEditor || axis == .horizontal
    case .slider:
        return axis == .horizontal
    case .image(_, _, let resizable, _):
        return resizable
    case .box:
        // A ViewThatFits is flexible as the candidate it chose (last laid out).
        if node.fitsAxes != nil { remembered = false }
        let shown = node.fitsAxes == nil ? node.children.first
            : node.children.indices.contains(node.fitsChosen) ? node.children[node.fitsChosen] : nil
        return shown.map { isFlexible($0, along: axis, pass: pass, remembered: &remembered) } ?? false
    case .stack:
        return node.children.contains { isFlexible($0, along: axis, pass: pass, remembered: &remembered) }
    }
}

/// A node's size for a proposal. Remembered for the rest of the layout pass:
/// a container measures its children, then measures each again as it places
/// it, and its own container did the same to it, so without this a node at
/// depth d was measured some d + 1 times (more under boxes, decorations and
/// grids), its whole subtree each time. Within a pass a node's size depends
/// only on the proposal and the enclosing stack's axis (the tree doesn't
/// change under it, nor what the host measures), and what a measure records
/// on a node (`measuredChildSizes`, `scrollContentSize`, `fitsChosen`,
/// `gridColumnWidths`) is its own, written by its own measure alone: so the
/// answer is reused only when the question is the node's last, which left
/// those as the same question would again.
///
/// Across frames too: a node whose subtree is as it was (its `contentEpoch`
/// and in-place changes unchanged, the layout's inputs the same) and
/// measures purely (`measurePure`) answers the same question as it did.
func measure(_ node: RenderNode, proposal: ProposedSize, ctx: LayoutContext) -> CGSize {
    if node.measuredInPass == ctx.generation, node.measuredProposal == proposal, node.measuredAxis == ctx.parentAxis {
        if !node.measurePure { _measureImpure = true }
        return node.measuredSize
    }
    if node.measurePure, node.measuredProposal == proposal, node.measuredAxis == ctx.parentAxis, node.layoutKept(ctx) {
        node.measuredInPass = ctx.generation
        return node.measuredSize
    }
    _layoutCounts.measured &+= 1
    let outer = _measureImpure
    _measureImpure = false
    let size = measureUnremembered(node, proposal: proposal, ctx: ctx)
    if case .geometryReader = node.kind { _measureImpure = true }
    node.measurePure = !_measureImpure
    _measureImpure = outer || _measureImpure
    node.measuredInPass = ctx.generation
    node.measuredProposal = proposal
    node.measuredAxis = ctx.parentAxis
    node.measuredSize = size
    node.keepLayout(ctx)
    return size
}

/// The size a resizable picture takes, as SwiftUI's does (measured on iOS
/// 27.2): stretched, what it is offered, and its own size on a side with no
/// offer; fitting or filling, the box of its own proportions that lies in what
/// is offered or covers it (so filling can be larger than what is offered), or
/// has the one side offered. Its own size where nothing is.
func pictureSize(_ own: CGSize, scaling: ImageScaling, offered: ProposedSize) -> CGSize {
    guard scaling != .stretch, own.width > 0, own.height > 0 else {
        return CGSize(width: offered.width ?? own.width, height: offered.height ?? own.height)
    }
    let across = offered.width.map { $0 / own.width }, down = offered.height.map { $0 / own.height }
    let scale: CGFloat
    if let across, let down {
        scale = scaling == .fit ? min(across, down) : max(across, down)
    } else {
        scale = across ?? down ?? 1
    }
    return CGSize(width: own.width * scale, height: own.height * scale)
}

/// Whether `node` is a picture (through single-child wrappers) that keeps its
/// proportions: it may take less than its share of a stack, or more.
/// Remembered for the pass, beside `isFlexible`'s answers (each look at a
/// node's kind copies it).
private func keepsProportions(_ node: RenderNode, pass: Int) -> Bool {
    if node.flexibleInPass != pass {
        node.flexibleInPass = pass
        node.flexibleKnown = 0
    }
    if node.flexibleKnown & 64 != 0 { return node.flexibleKnown & 128 != 0 }
    var current = node
    while case .box = current.kind, current.children.count == 1 { current = current.children[0] }
    var answer = false
    if case .image(_, _, true, let scaling) = current.kind { answer = scaling != .stretch }
    node.flexibleKnown |= answer ? 192 : 64
    return answer
}

/// Set while a node is measured when its answer depends on more than its
/// subtree (an image still loading): it, and the nodes around it, are
/// measured again next frame.
nonisolated(unsafe) private var _measureImpure = false
/// Likewise for placing (a geometry reader builds its content as it is
/// placed, a scroll places its content where it is scrolled to).
nonisolated(unsafe) private var _placeImpure = false

extension RenderNode {
    /// Whether the layout kept on the node is still its layout.
    func layoutKept(_ ctx: LayoutContext) -> Bool {
        laidOutEpoch == contentEpoch && laidOutMutations == layoutMutations && laidOutInputs == ctx.inputs
    }

    func keepLayout(_ ctx: LayoutContext) {
        laidOutEpoch = contentEpoch
        laidOutMutations = layoutMutations
        laidOutInputs = ctx.inputs
    }

    /// Whether the placement kept on the node is still its placement (kept
    /// apart from the measure's: a node measured again this frame is
    /// placed again too).
    func placementKept(_ ctx: LayoutContext) -> Bool {
        placedEpoch == contentEpoch && placedMutations == layoutMutations && placedInputs == ctx.inputs
    }

    func keepPlacement(_ ctx: LayoutContext) {
        placedEpoch = contentEpoch
        placedMutations = layoutMutations
        placedInputs = ctx.inputs
    }
}

private func measureUnremembered(_ node: RenderNode, proposal: ProposedSize, ctx: LayoutContext) -> CGSize {
    // Size constraints (`.frame(...)`) apply to every node kind.
    var inner = proposal
    // `.fixedSize`: nothing proposed on a fixed axis, so the content takes
    // its ideal size there.
    if let fixed = node.fixedSize {
        if fixed.contains("h") { inner.width = nil }
        if fixed.contains("v") { inner.height = nil }
    }
    if let w = node.fixedWidth { inner.width = w }
    if let h = node.fixedHeight { inner.height = h }
    if let mw = node.maxWidth, let w = inner.width { inner.width = min(w, mw) }
    if let mh = node.maxHeight, let h = inner.height { inner.height = min(h, mh) }
    // `.aspectRatio`: derive the missing dimension from the known one; with
    // both known, the largest box of that ratio inside them (fit) or the
    // smallest covering them (fill).
    var aspectBox: CGSize?
    if let ratio = node.aspectRatio, ratio > 0 {
        switch (inner.width, inner.height) {
        case let (w?, nil): aspectBox = CGSize(width: w, height: w / ratio)
        case let (nil, h?): aspectBox = CGSize(width: h * ratio, height: h)
        case let (w?, h?):
            let byWidth = CGSize(width: w, height: w / ratio)
            let byHeight = CGSize(width: h * ratio, height: h)
            let fits = byWidth.height <= h
            aspectBox = node.aspectFill ? (fits ? byHeight : byWidth) : (fits ? byWidth : byHeight)
        default: break
        }
        if let box = aspectBox { inner.width = box.width; inner.height = box.height }
    }

    var size = measureContent(node, proposal: inner, ctx: ctx)
    if let box = aspectBox { size = box }

    if let w = node.fixedWidth { size.width = w }
    if let h = node.fixedHeight { size.height = h }
    if node.expandsWidth, let pw = proposal.width { size.width = max(size.width, pw) }
    if node.expandsHeight, let ph = proposal.height { size.height = max(size.height, ph) }
    if let minW = node.minWidth { size.width = max(size.width, minW) }
    if let minH = node.minHeight { size.height = max(size.height, minH) }
    if let maxW = node.maxWidth { size.width = min(size.width, maxW) }
    if let maxH = node.maxHeight { size.height = min(size.height, maxH) }
    // A decoded geometry reader (FlatTreeDecoder) takes what it is offered,
    // as a reader does here, whatever its content: the guest built that for
    // the window until it hears the reader's size, and the size it hears
    // must be the reader's, not its content's.
    if node.layoutReport != nil {
        if let width = proposal.width { size.width = width }
        if let height = proposal.height { size.height = height }
    }
    return size
}

/// A symbol's `.imageScale`, where it isn't the usual medium.
private func symbolScale(_ node: RenderNode) -> String? {
    node.hostHints.first { $0.0 == "imageScale" && $0.1 != "medium" }?.1
}

// These control images can have vector metrics outside the portable catalogue.
// Drawing must use the same exceptions or it can stretch a vector into text bounds.
func controlSymbolSize(_ node: RenderNode, name: String, measure: ((String, Double) -> CGSize?)?) -> CGSize? {
    if Renderer.current.componentStyle == .jetpackCompose,
       let side = ComposeControlSymbol.side(name, fontSize: node.font.size) {
        return CGSize(width: side, height: side)
    }
    // A custom ToggleStyle can use SF Symbols that do not have a path
    // in the portable catalogue. Size the image from its native metrics.
    if Renderer.current.componentStyle == .swiftUI,
       name == "square" || name == "checkmark.square.fill",
       symbolScale(node) == nil {
        return measure?(name, node.font.size)
    }
    return nil
}

private func drawnSymbolSize(_ node: RenderNode, ctx: LayoutContext) -> CGSize? {
    guard ctx.usesDrawnSymbols, node.symbolIsImage, let name = node.symbolName else { return nil }
    if let size = controlSymbolSize(node, name: name, measure: ctx.symbolSize) { return size }
    guard let symbol = DrawnSymbol(rawValue: name) else {
        guard ctx.outlinesSymbol?(name) == true else { return nil }
        // The web's size for the same drawing, 1.15 times the em, and the
        // scales of the symbols drawn here.
        let scale = symbolScale(node)
        let side = (node.font.size * 1.15 * (scale == "small" ? 0.82 : scale == "large" ? 1.32 : 1)).rounded()
        return CGSize(width: side, height: side)
    }
    if Renderer.current.componentStyle == .jetpackCompose {
        // ComposeRenderer sizes ImageVectors to 1.15 times the em.
        let side = node.font.size * 1.15
        return CGSize(width: side, height: side)
    }
    let scale = symbolScale(node)
    if scale == nil, let size = ctx.symbolSize?(name, node.font.size) { return size }
    return symbol.size(fontSize: node.font.size, scale: scale)
}

private func measureContent(_ node: RenderNode, proposal: ProposedSize, ctx: LayoutContext) -> CGSize {
    switch node.kind {
    case .text(let string):
        if let size = drawnSymbolSize(node, ctx: ctx) { return size }
        // Half-point of slack on the wrap width: a stack shrinks to a text's
        // measured width and then re-measures the text at exactly that width, so
        // sub-pixel rounding in the host's font metrics (logical⇄device round
        // trips) could wrap a line against its own width. The slack is well
        // below a real wrap's deficit, so genuine wrapping is unaffected.
        let wrap = proposal.width.map { $0 + 0.5 }
        var size = ctx.measureText(string, node.font, wrap)
        // An unbreakable run wider than the wrap width (a long URL, say) makes the
        // host report a width past the proposal; clamp it so one such line can't
        // stretch the whole column past the screen (the glyphs clip instead).
        if let w = wrap { size.width = min(size.width, w) }
        if let limit = node.lineLimit, limit > 0 {
            // Use the same line spacing as the host raster.
            size.height = min(size.height, CGFloat(limit) * ctx.lineHeight(node.font))
        }
        return size

    case .shape(let kind, _, _), .gradient(let kind, _):
        let width = proposal.width ?? 10
        let height = proposal.height ?? 10
        if case .circle = kind {
            let d = min(width, height)
            return CGSize(width: d, height: d)
        }
        return CGSize(width: width, height: height)

    case .hostView(let spec):
        // A host view fills a proposed height (`.frame(height:)`), as a
        // UIViewRepresentable does: media, web, Metal and map views, and an
        // app's own representables. Isomer's controls (a Picker, a Menu, a
        // date picker, the bars) keep their own height, as Apple's do; in
        // stacks that propose nil along the axis every one takes its
        // intrinsic height.
        let intrinsic = hostViewIntrinsicSize(spec)
        let fillsHeight = !hostViewKeepsItsHeight(spec.kind)
        return CGSize(
            width: proposal.width ?? intrinsic.width,
            height: fillsHeight ? (proposal.height ?? intrinsic.height) : intrinsic.height
        )

    case .spacer(let minLength):
        let m = minLength ?? 0
        if ctx.parentAxis == .horizontal {
            return CGSize(width: max(m, proposal.width ?? 0), height: 0)
        }
        return CGSize(width: 0, height: max(m, proposal.height ?? 0))

    case .divider:
        if ctx.parentAxis == .horizontal {
            return CGSize(width: 1, height: proposal.height ?? 10)
        }
        return CGSize(width: proposal.width ?? 10, height: 1)

    case .box:
        return measureBox(node, proposal: proposal, ctx: ctx)

    case .textField:
        let width = proposal.width ?? 200
        let line = ctx.lineHeight(node.font)
        if node.textEditor {
            return CGSize(width: width, height: max(line + 14, proposal.height ?? 0))
        }
        if node.textAxis == .vertical, !node.secureEntry {
            let range = node.lineRange ?? 1 ... 5
            let height = ctx.measureText(node.textGet?() ?? "", node.font, max(1, width - 16)).height
            let minimum = CGFloat(max(1, range.lowerBound)) * line
            let maximum = CGFloat(max(1, range.upperBound)) * line
            return CGSize(width: width, height: max(minimum, min(maximum, height)) + 14)
        }
        return CGSize(width: width, height: line + 14)

    case .slider:
        return CGSize(width: proposal.width ?? 180, height: 24)

    case .progress(let value):
        if value != nil {
            return CGSize(width: proposal.width ?? 180, height: 4)
        }
        return CGSize(width: 20, height: 20)

    case .geometryReader:
        // A drawn segmented picker uses the proposed width to place its
        // equal cells. In a horizontal scroll view there is no such proposal.
        // Reserve the widest selected title for every option so a change
        // of selection cannot move the surrounding content.
        if proposal.width == nil, let source = node.semanticNode,
           case .hostView(let spec) = source.kind, spec.kind == "picker",
           spec.params["style"] == "segmented" {
            let font = Font.system(size: 13, weight: .medium)
            let widest = spec.options.reduce(CGFloat.zero) {
                max($0, ctx.measureText($1, font, nil).width)
            }
            let cell = max(32, widest.rounded(.up) + 24)
            return CGSize(width: cell * CGFloat(spec.options.count), height: proposal.height ?? 31)
        }
        // Greedy: fills whatever it is offered.
        return CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)

    case .image(let source, let isRemote, let resizable, let scaling):
        let intrinsic: CGSize
        switch ctx.imageInfo(source, isRemote) {
        case .ready(let size):
            intrinsic = CGSize(width: size.width / node.pixelsPerPoint, height: size.height / node.pixelsPerPoint)
        case .loading:
            // (Measured again once it has loaded.)
            _measureImpure = true
            intrinsic = CGSize(width: 80, height: 80)
        case .failed:
            intrinsic = CGSize(width: 80, height: 80)
        }
        return resizable ? pictureSize(intrinsic, scaling: scaling, offered: proposal) : intrinsic

    case .scroll(let axis):
        let contentProposal = axis == .vertical
            ? ProposedSize(width: proposal.width, height: nil)
            : ProposedSize(width: nil, height: proposal.height)
        let contentSize = node.children.first.map {
            measure($0, proposal: contentProposal, ctx: ctx)
        } ?? .zero
        node.scrollContentSize = contentSize
        if axis == .vertical {
            return CGSize(
                width: proposal.width ?? contentSize.width,
                height: proposal.height ?? contentSize.height
            )
        }
        // Horizontal: as tall as its content, within what it is offered.
        return CGSize(
            width: proposal.width ?? contentSize.width,
            height: proposal.height.map { min($0, contentSize.height) } ?? contentSize.height
        )

    case .stack(let axis):
        switch axis {
        case .horizontal, .vertical:
            return measureStack(node, axis: axis, proposal: proposal, ctx: ctx)
        case .depth:
            var size = CGSize.zero
            node.measuredChildSizes = node.children.map { child in
                let childSize = measure(child, proposal: proposal, ctx: ctx)
                size.width = max(size.width, childSize.width)
                size.height = max(size.height, childSize.height)
                return childSize
            }
            return size
        }
    }
}

private func measureBox(_ node: RenderNode, proposal: ProposedSize, ctx: LayoutContext) -> CGSize {
    var inner = proposal
    inner.width = inner.width.map { max(0, $0 - node.padding.horizontal) }
    inner.height = inner.height.map { max(0, $0 - node.padding.vertical) }

    let childSize = node.fitsAxes.map { measureFits(node, axes: $0, proposal: inner, ctx: ctx) }
        ?? node.children.first.map { measure($0, proposal: inner, ctx: ctx) } ?? .zero

    return CGSize(
        width: childSize.width + node.padding.horizontal,
        height: childSize.height + node.padding.vertical
    )
}

/// `ViewThatFits`: the first child whose ideal size along the axes given
/// (measured with nothing proposed along them) fits the proposal, else the
/// last; measured then at the proposal, as the child laid out.
private func measureFits(_ node: RenderNode, axes: Axis.Set, proposal: ProposedSize, ctx: LayoutContext) -> CGSize {
    guard !node.children.isEmpty else { return .zero }
    var chosen = node.children.count - 1
    let ideal = ProposedSize(
        width: axes.contains(.horizontal) ? nil : proposal.width,
        height: axes.contains(.vertical) ? nil : proposal.height)
    for (index, child) in node.children.enumerated().dropLast() {
        let size = measure(child, proposal: ideal, ctx: ctx)
        let fitsWidth = !axes.contains(.horizontal) || proposal.width.map { size.width <= $0 + 0.5 } ?? true
        let fitsHeight = !axes.contains(.vertical) || proposal.height.map { size.height <= $0 + 0.5 } ?? true
        if fitsWidth && fitsHeight {
            chosen = index
            break
        }
    }
    node.fitsChosen = chosen
    return measure(node.children[chosen], proposal: proposal, ctx: ctx)
}

private func measureStack(
    _ node: RenderNode,
    axis: StackAxis,
    proposal: ProposedSize,
    ctx: LayoutContext
) -> CGSize {
    if axis == .vertical, let columns = node.gridColumns {
        return measureGrid(node, columns: columns, proposal: proposal, ctx: ctx)
    }
    var childCtx = ctx
    childCtx.parentAxis = axis
    let spacing = node.resolvedStackSpacing
    let count = node.children.count
    if count == 0 { return .zero }
    let totalSpacing = spacing * CGFloat(count - 1)

    let axisLength: (CGSize) -> CGFloat = { axis == .horizontal ? $0.width : $0.height }
    let crossLength: (CGSize) -> CGFloat = { axis == .horizontal ? $0.height : $0.width }
    let proposedAxis = axis == .horizontal ? proposal.width : proposal.height
    let proposedCross = axis == .horizontal ? proposal.height : proposal.width

    var sizes = [CGSize](repeating: .zero, count: count)
    var flexibleIndices: [Int] = []
    var rigidTotal: CGFloat = 0

    // For a horizontal stack with a bounded width, hand each rigid child the
    // width still unclaimed (after spacing and earlier children) so wrapping
    // content — a Text column, a label — wraps to fit instead of overflowing,
    // and the stack's height reflects the wrapped result. (A vertical stack
    // already bounds its children's width via `proposedCross`.) When the width
    // is unbounded — e.g. inside a horizontal scroll — children size naturally.
    var remainingAxis = (axis == .horizontal ? proposedAxis : nil)
        .map { max(0, $0 - totalSpacing) }

    for (i, child) in node.children.enumerated() {
        if isFlexible(child, along: axis, pass: ctx.generation) {
            flexibleIndices.append(i)
        } else {
            let childProposal = axis == .horizontal
                ? ProposedSize(width: remainingAxis, height: proposedCross)
                : ProposedSize(width: proposedCross, height: nil)
            sizes[i] = measure(child, proposal: childProposal, ctx: childCtx)
            rigidTotal += axisLength(sizes[i])
            if axis == .horizontal, let r = remainingAxis {
                remainingAxis = max(0, r - sizes[i].width)
            }
        }
    }

    if !flexibleIndices.isEmpty {
        if let available = proposedAxis {
            var leftover = max(0, available - rigidTotal - totalSpacing)
            // Pictures that keep their proportions first: what they leave, or
            // take beyond their share, changes what the others share.
            var others = flexibleIndices.count
            for i in flexibleIndices where keepsProportions(node.children[i], pass: ctx.generation) {
                let share = leftover / CGFloat(others)
                let childProposal = axis == .horizontal
                    ? ProposedSize(width: share, height: proposedCross)
                    : ProposedSize(width: proposedCross, height: share)
                sizes[i] = measure(node.children[i], proposal: childProposal, ctx: childCtx)
                leftover = max(0, leftover - axisLength(sizes[i]))
                others -= 1
            }
            let share = leftover / CGFloat(max(1, others))
            for i in flexibleIndices where others == flexibleIndices.count || !keepsProportions(node.children[i], pass: ctx.generation) {
                let childProposal = axis == .horizontal
                    ? ProposedSize(width: share, height: proposedCross)
                    : ProposedSize(width: proposedCross, height: share)
                sizes[i] = measure(node.children[i], proposal: childProposal, ctx: childCtx)
            }
        } else {
            for i in flexibleIndices {
                let childProposal = axis == .horizontal
                    ? ProposedSize(width: nil, height: proposedCross)
                    : ProposedSize(width: proposedCross, height: nil)
                sizes[i] = measure(node.children[i], proposal: childProposal, ctx: childCtx)
            }
        }
    }

    node.measuredChildSizes = sizes

    var total: CGFloat = totalSpacing
    var cross: CGFloat = 0
    for size in sizes {
        total += axisLength(size)
        cross = max(cross, crossLength(size))
    }

    return axis == .horizontal
        ? CGSize(width: total, height: cross)
        : CGSize(width: cross, height: total)
}

/// Assigns absolute frames. `measure` must have been called with the final
/// proposal first (containers re-measure their children here to be safe).
/// Shifts a placed node and its whole subtree (children + decorations) by a
/// translation — used by `.offset`.
func translateSubtree(_ node: RenderNode, dx: CGFloat, dy: CGFloat) {
    node.frame = CGRect(
        x: node.frame.minX + dx, y: node.frame.minY + dy,
        width: node.frame.width, height: node.frame.height
    )
    for child in node.children { translateSubtree(child, dx: dx, dy: dy) }
    for decoration in node.background { translateSubtree(decoration, dx: dx, dy: dy) }
    for decoration in node.overlay { translateSubtree(decoration, dx: dx, dy: dy) }
    for decoration in node.mask { translateSubtree(decoration, dx: dx, dy: dy) }
}

/// What layout did (tests' and benchmarks' counts): nodes measured (not
/// answered from the pass's memo) and placed, and how many boxes and stacks
/// were looked into for something that stretches (`isFlexible`).
nonisolated(unsafe) package var _layoutCounts = (measured: 0, placed: 0, lookedInto: 0)

///
/// Across frames too: a node whose subtree is as it was and places purely
/// (`placePure`), placed in a frame of the size it was, is moved to it with
/// its subtree (or left where it is) rather than placed again.
@MainActor
func place(_ node: RenderNode, in frame: CGRect, ctx: LayoutContext) {
    if node.placePure, node.measurePure, let placed = node.placedFrame, placed.size == frame.size, node.placementKept(ctx) {
        // Where its own `.offset` puts it, from where it stands now (moved
        // by the offsets around it since).
        let dx = frame.minX + node.offsetX - node.frame.minX
        let dy = frame.minY + node.offsetY - node.frame.minY
        if dx != 0 || dy != 0 { translateSubtree(node, dx: dx, dy: dy) }
        node.placedFrame = frame
        return
    }
    _layoutCounts.placed &+= 1
    let outer = _placeImpure
    _placeImpure = false
    // An explicit safe-area wrapper changes the proposal to its child,
    // including geometry readers and images. Moving it away from an edge
    // cannot be implemented by translating last frame's expanded subtree.
    var local = ctx
    if node.clipsContent { local.margins = nil }
    if node.ignoresSafeArea, case .box = node.kind {
        _placeImpure = true
        placeUnremembered(node, in: local.margins?.extended(frame, edges: node.ignoredContainerEdges) ?? frame, ctx: local)
    } else {
        placeUnremembered(node, in: frame, ctx: local)
    }
    switch node.kind {
    case .geometryReader, .scroll: _placeImpure = true
    default: break
    }
    node.placePure = !_placeImpure
    _placeImpure = outer || _placeImpure
    node.placedFrame = frame
    node.keepPlacement(ctx)
}

@MainActor
private func placeUnremembered(_ node: RenderNode, in frame: CGRect, ctx: LayoutContext) {
    node.frame = frame

    switch node.kind {
    case .text, .shape, .spacer, .divider, .image, .textField, .slider, .gradient, .hostView, .progress:
        break

    case .geometryReader:
        // Now that our frame is known, build the content and lay it out to fill.
        guard let build = node.geometryBuild else { break }
        node.children = [build(frame.size, frame.origin)]
        // The content was built after the pre-layout expansion pass, so
        // expand any semantic chrome inside it here.
        node.chromeExpandedAt = -1
        expandDrawnChrome(node)
        // Expansion can replace a control directly inside the reader.
        let child = node.children[0]
        _ = measure(child, proposal: ProposedSize(width: frame.width, height: frame.height), ctx: ctx)
        place(child, in: frame, ctx: ctx)

    case .scroll(let axis):
        guard let content = node.children.first else { break }
        let contentProposal = axis == .vertical
            ? ProposedSize(width: frame.width, height: nil)
            : ProposedSize(width: nil, height: frame.height)
        let contentSize = measure(content, proposal: contentProposal, ctx: ctx)
        node.scrollContentSize = contentSize
        let offset = Runtime.shared.scrollOffset(
            for: node.identityPath ?? "",
            axis: axis,
            content: contentSize,
            viewport: frame.size
        )
        let over = Runtime.shared.edgeDisplacement(
            path: node.identityPath ?? "", viewport: axis == .vertical ? frame.height : frame.width
        )
        // Wider than it (or taller, where it scrolls sideways): over both its
        // edges alike, as SwiftUI's lies. (Not by less than a point: wrapped
        // text is measured up to that much wider than what it was offered.)
        func beyond(_ length: CGFloat, _ room: CGFloat) -> CGFloat { length - room >= 1 ? (room - length) / 2 : 0 }
        let origin = axis == .vertical
            ? CGPoint(x: frame.minX + beyond(contentSize.width, frame.width), y: frame.minY - offset + over)
            : CGPoint(x: frame.minX - offset + over, y: frame.minY + beyond(contentSize.height, frame.height))
        var contentContext = ctx
        contentContext.margins = ctx.margins?.scrolling(axis)
        place(content, in: CGRect(
            origin: origin,
            size: CGSize(
                width: max(contentSize.width, axis == .vertical ? frame.width : 0),
                height: max(contentSize.height, axis == .horizontal ? frame.height : 0)
            )
        ), ctx: contentContext)

    case .box:
        let content = CGRect(
            x: frame.minX + node.padding.leading,
            y: frame.minY + node.padding.top,
            width: max(0, frame.width - node.padding.horizontal),
            height: max(0, frame.height - node.padding.vertical)
        )
        // A ViewThatFits places the candidate it chose; the rest are not
        // drawn.
        let shown = node.fitsAxes == nil ? node.children.first
            : node.children.indices.contains(node.fitsChosen) ? node.children[node.fitsChosen] : nil
        if let child = shown {
            let childSize = measure(
                child,
                proposal: ProposedSize(width: content.width, height: content.height),
                ctx: ctx
            )
            var rect = alignedRect(size: childSize, container: content, alignment: node.alignment)
            #if os(iOS)
            // Shift only the heading by one physical pixel, leaving the first item in place.
            if !node.hostHints.isEmpty, node.hostHints.contains(where: { $0.0 == "compactLargeTitle" }) {
                rect.origin.y += 1 / max(1, Runtime.shared.displayScale)
            }
            #endif
            if let x = node.positionX, let y = node.positionY {
                // `.position`: the child's center at (x, y) in this box.
                rect = CGRect(
                    x: frame.minX + x - childSize.width / 2, y: frame.minY + y - childSize.height / 2,
                    width: childSize.width, height: childSize.height)
            }
            place(child, in: rect, ctx: ctx)
        }
        let backgrounds: [(RenderNode, Alignment)] = node.background.map { ($0, node.backgroundAlignment) }
        let overlays: [(RenderNode, Alignment)] = node.overlay.map { ($0, node.overlayAlignment) }
        let masks: [(RenderNode, Alignment)] = node.mask.map { ($0, node.maskAlignment) }
        for (decoration, alignment) in backgrounds + overlays + masks {
            let size = measure(
                decoration,
                proposal: ProposedSize(width: frame.width, height: frame.height),
                ctx: ctx
            )
            let rect = alignedRect(size: size, container: frame, alignment: alignment)
            place(decoration, in: rect, ctx: ctx)
        }
        // `.offset` translates the placed subtree without affecting siblings.
        if node.offsetX != 0 || node.offsetY != 0 {
            translateSubtree(node, dx: node.offsetX, dy: node.offsetY)
        }

    case .stack(let axis):
        switch axis {
        case .depth:
            for child in node.children {
                let size = measure(
                    child,
                    proposal: ProposedSize(width: frame.width, height: frame.height),
                    ctx: ctx
                )
                let rect = alignedRect(size: size, container: frame, alignment: node.stackAlignment)
                place(child, in: rect, ctx: ctx)
            }
        case .horizontal, .vertical:
            placeStack(node, axis: axis, in: frame, ctx: ctx)
        }
    }
}

/// `Grid`: each column as wide as its widest cell when the grid fits the
/// width offered; otherwise every column starts at its narrowest (the width
/// its cells wrap to) and the rest of the width is shared in proportion to
/// how much wider each would like to be — a browser's automatic table layout.
/// Rows are as tall as their tallest cell; lines that are not rows span the
/// columns.
private func measureGrid(_ node: RenderNode, columns: Int, proposal: ProposedSize, ctx: LayoutContext) -> CGSize {
    var cellCtx = ctx
    cellCtx.parentAxis = .horizontal
    let horizontalSpacing = node.children.first(where: { $0.isGridRow })?.stackSpacing ?? 8
    let verticalSpacing = node.resolvedStackSpacing
    var narrowest = [CGFloat](repeating: 0, count: columns)
    var widest = [CGFloat](repeating: 0, count: columns)
    for row in node.children where row.isGridRow {
        for (column, cell) in row.children.enumerated() where column < columns {
            let natural = measure(cell, proposal: ProposedSize(), ctx: cellCtx).width
            let narrow = narrowestWidth(cell, ctx: cellCtx)
            widest[column] = max(widest[column], natural)
            narrowest[column] = max(narrowest[column], min(narrow, natural))
        }
    }
    let gaps = horizontalSpacing * CGFloat(columns - 1)
    var widths = widest
    let wanted = widest.reduce(0, +)
    if let offered = proposal.width.map({ max(0, $0 - gaps) }), wanted > offered {
        let least = narrowest.reduce(0, +)
        if least >= offered {
            widths = narrowest
        } else {
            let slack = wanted - least
            widths = (0..<columns).map { narrowest[$0] + (widest[$0] - narrowest[$0]) * (offered - least) / slack }
        }
    }
    node.gridColumnWidths = widths
    let gridWidth = widths.reduce(0, +) + gaps
    var sizes: [CGSize] = []
    for line in node.children {
        if line.isGridRow {
            var cellSizes: [CGSize] = []
            for (column, cell) in line.children.enumerated() {
                let width = column < columns ? widths[column] : 0
                cellSizes.append(measure(cell, proposal: ProposedSize(width: width, height: nil), ctx: cellCtx))
            }
            line.measuredChildSizes = cellSizes
            sizes.append(CGSize(width: gridWidth, height: cellSizes.map(\.height).max() ?? 0))
        } else {
            sizes.append(measure(line, proposal: ProposedSize(width: gridWidth, height: nil), ctx: ctx))
        }
    }
    node.measuredChildSizes = sizes
    let height = sizes.map(\.height).reduce(0, +) + verticalSpacing * CGFloat(max(0, sizes.count - 1))
    return CGSize(width: gridWidth, height: height)
}

/// The narrowest a view can be without breaking inside a word (a browser's
/// min-content width): its text's longest word, a row's cells side by side.
private func narrowestWidth(_ node: RenderNode, ctx: LayoutContext) -> CGFloat {
    if let fixed = node.fixedWidth { return fixed }
    var width: CGFloat
    switch node.kind {
    case .text(let string):
        if let size = drawnSymbolSize(node, ctx: ctx) {
            width = size.width
        } else {
            width = string.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
                .map { ctx.measureText(String($0), node.font, nil).width }.max() ?? 0
        }
    case .box:
        width = (node.children.first.map { narrowestWidth($0, ctx: ctx) } ?? 0) + node.padding.horizontal
    case .stack(.horizontal):
        width = node.children.map { narrowestWidth($0, ctx: ctx) }.reduce(0, +)
            + (node.resolvedStackSpacing) * CGFloat(max(0, node.children.count - 1))
    case .stack:
        width = node.children.map { narrowestWidth($0, ctx: ctx) }.max() ?? 0
    default:
        width = measure(node, proposal: ProposedSize(), ctx: ctx).width
    }
    if let least = node.minWidth { width = max(width, least) }
    if let most = node.maxWidth { width = min(width, most) }
    return width
}

@MainActor
private func placeGrid(_ node: RenderNode, columns: Int, in frame: CGRect, ctx: LayoutContext) {
    _ = measureGrid(node, columns: columns, proposal: ProposedSize(width: frame.width, height: frame.height), ctx: ctx)
    var cellCtx = ctx
    cellCtx.parentAxis = .horizontal
    let widths = node.gridColumnWidths
    let horizontalSpacing = node.children.first(where: { $0.isGridRow })?.stackSpacing ?? 8
    let verticalSpacing = node.resolvedStackSpacing
    let gridWidth = widths.reduce(0, +) + horizontalSpacing * CGFloat(columns - 1)
    var y = frame.minY
    for (index, line) in node.children.enumerated() {
        let height = node.measuredChildSizes[index].height
        let lineRect = CGRect(x: frame.minX, y: y, width: gridWidth, height: height)
        if line.isGridRow {
            line.frame = lineRect
            var x = frame.minX
            for (column, cell) in line.children.enumerated() {
                let width = column < widths.count ? widths[column] : 0
                let slot = CGRect(x: x, y: y, width: width, height: height)
                place(cell, in: alignedRect(size: line.measuredChildSizes[column], container: slot, alignment: line.stackAlignment), ctx: cellCtx)
                x += width + horizontalSpacing
            }
        } else {
            place(line, in: alignedRect(size: node.measuredChildSizes[index], container: lineRect, alignment: node.stackAlignment), ctx: ctx)
        }
        y += height + verticalSpacing
    }
}

@MainActor
private func placeStack(_ node: RenderNode, axis: StackAxis, in frame: CGRect, ctx: LayoutContext) {
    if axis == .vertical, let columns = node.gridColumns {
        placeGrid(node, columns: columns, in: frame, ctx: ctx)
        return
    }
    var childCtx = ctx
    childCtx.parentAxis = axis

    // Re-measure with the final proposal so flexible children fill `frame`.
    _ = measureStack(
        node,
        axis: axis,
        proposal: ProposedSize(width: frame.width, height: frame.height),
        ctx: ctx
    )
    let sizes = node.measuredChildSizes
    let spacing = node.resolvedStackSpacing

    var cursor = axis == .horizontal ? frame.minX : frame.minY
    for (i, child) in node.children.enumerated() {
        let size = sizes[i]
        var rect: CGRect
        if axis == .horizontal {
            let y: CGFloat
            switch node.stackAlignment.vertical.kind {
            case .top: y = frame.minY
            case .center, .firstTextBaseline, .lastTextBaseline: y = frame.minY + (frame.height - size.height) / 2
            case .bottom: y = frame.maxY - size.height
            }
            rect = CGRect(x: cursor, y: y, width: size.width, height: size.height)
            cursor += size.width + spacing
        } else {
            let x: CGFloat
            switch node.stackAlignment.horizontal.kind {
            case .leading: x = frame.minX
            case .center: x = frame.minX + (frame.width - size.width) / 2
            case .trailing: x = frame.maxX - size.width
            }
            rect = CGRect(x: x, y: cursor, width: size.width, height: size.height)
            cursor += size.height + spacing
        }
        place(child, in: rect, ctx: childCtx)
    }
}

func alignedRect(size: CGSize, container: CGRect, alignment: Alignment) -> CGRect {
    let x: CGFloat
    switch alignment.horizontal.kind {
    case .leading: x = container.minX
    case .center: x = container.minX + (container.width - size.width) / 2
    case .trailing: x = container.maxX - size.width
    }
    let y: CGFloat
    switch alignment.vertical.kind {
    case .top: y = container.minY
    case .center, .firstTextBaseline, .lastTextBaseline: y = container.minY + (container.height - size.height) / 2
    case .bottom: y = container.maxY - size.height
    }
    return CGRect(x: x, y: y, width: size.width, height: size.height)
}
