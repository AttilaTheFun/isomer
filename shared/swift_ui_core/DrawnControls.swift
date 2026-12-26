// Display-list implementations of the pop-up controls for the self-drawing
// path (swapped in by ChromeExpansion): Menu, Picker, and DatePicker drawn
// entirely at the GPU layer. Component-system
// renderers build these from their platform's native components instead.
import Foundation
internal import IsomerSwiftUI

// Menu already built its custom label. Use that subtree, including
// symbols, instead of rebuilding a label from its first text run.
private struct DrawnMenuLabel: View, _InternalPrimitiveView {
    let node: RenderNode
    typealias Body = Never
    var body: Never { fatalError("primitive view") }
    func makeNode(_ ctx: inout BuildContext) -> RenderNode { node }
}

/// A drawn pop-up list shared by Menu and Picker: a tappable label opens a
/// popover of rows; picking one fires its action and closes.
struct DrawnPopUpList {
    let label: String
    var menuStyle: String? = nil
    var menuLabel: RenderNode? = nil
    var hideIndicator = false
    let rows: [String]
    /// Index of the check-marked row, or nil (menus have no selection).
    let selectedIndex: Int?
    let onSelect: (Int) -> Void
    @_PlainState private var open = false

    @MainActor @ViewBuilder private var content: some View {
        if let menuLabel {
            DrawnMenuLabel(node: menuLabel)
        } else {
            Text(label).foregroundColor(menuStyle == nil ? .primary : .accentColor)
        }
    }

    @MainActor var body: some View {
        Button(action: { open = true }) {
            // Automatic menus occupy just their label on iPad. Pickers
            // and explicitly bordered menus keep their button chrome.
            if menuStyle == nil || menuStyle == "button" {
                HStack(spacing: 4) {
                    content
                    if !hideIndicator {
                        Text("\u{25BE}")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color(white: 0.5, opacity: 0.12))
                )
            } else {
                content
            }
        }
        .popover(isPresented: $open) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(0 ..< rows.count) { index in
                    Button(action: {
                        open = false
                        onSelect(index)
                    }) {
                        HStack(spacing: 8) {
                            Text(rows[index]).foregroundColor(.primary)
                            Spacer(minLength: 12)
                            if index == selectedIndex {
                                Text("\u{2713}") // ✓ (in DejaVu Sans too)
                                    .foregroundColor(.accentColor)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if index < rows.count - 1 {
                        Divider()
                    }
                }
            }
            .frame(width: 240)
        }
    }
}

/// Drawn segmented pickers keep the options and their tag-based selection.
struct DrawnSegmented {
    let options: [String]
    let selectedIndex: Int
    let disabled: Bool
    let fillsRow: Bool
    let onSelect: (Int) -> Void

    @MainActor @ViewBuilder var body: some View {
        if Renderer.current.componentStyle == .jetpackCompose {
            ComposeSegmented(options: options, selectedIndex: selectedIndex, disabled: disabled,
                             fillsRow: fillsRow, onSelect: onSelect)
        } else if #available(iOS 26, *) {
            SwiftSegments(options: options, selectedIndex: selectedIndex, disabled: disabled, onSelect: onSelect)
        } else {
            swiftSegments.disabled(disabled)
        }
    }

    @MainActor private var swiftSegments: some View {
        HStack(spacing: 2) {
            ForEach(0 ..< options.count, id: \.self) { index in
                Button(action: { onSelect(index) }) {
                    Text(options[index])
                        .font(.system(size: 14, weight: index == selectedIndex ? .semibold : .regular))
                        .foregroundColor(.primary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 30)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(index == selectedIndex ? Color.secondaryBackground : Color.clear)
                        )
                }
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color(white: 0.5, opacity: 0.16)))
    }
}

/// SwiftUI reserves 31 points of layout height. The capsule and hit areas
/// start at that row's top and extend a point below it.
struct SwiftSegments: View, _InternalPrimitiveView {
    let options: [String]
    let selectedIndex: Int
    let disabled: Bool
    let onSelect: (Int) -> Void

    typealias Body = Never
    var body: Never { fatalError("primitive view") }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let reader = RenderNode(kind: .geometryReader)
        reader.fixedHeight = 31
        reader.geometryBuild = { size, _ in
            let row = RenderNode(kind: .stack(.horizontal))
            row.stackAlignment = .topLeading
            row.stackSpacing = 0
            row.swiftSegmentedIndex = selectedIndex
            row.buttonDisabled = disabled
            // The final option takes up the remainder after dividing the
            // row into whole-point cells. The highlight uses these same frames.
            let width = (size.width / CGFloat(max(1, options.count))).rounded(.down)
            let scale = max(1, Runtime.shared.displayScale)
            let ink = Color.dynamic(light: (0, 0, 0, 1), dark: (1, 1, 1, 1))
            row.children = options.indices.map { index in
                let label = RenderNode(kind: .text(options[index]))
                label.isControlTitle = true
                label.font = .system(size: 13, weight: index == selectedIndex ? .medium : .regular)
                label.color = ink.opacity(disabled ? 0.5 : 1)
                label.lineLimit = 1
                let cell = RenderNode.box(child: label)
                cell.fixedHeight = 32
                let cellWidth = index == options.count - 1 ? size.width - CGFloat(index) * width : width
                cell.fixedWidth = cellWidth
                // Center the measured title in points, then snap its origin
                // once. Rounding each half-width can shift it by a pixel.
                let title = Runtime.shared.cachedMeasure(text: options[index], font: label.font, wrapWidth: nil)
                cell.alignment = .leading
                let leading = max(0, (cellWidth - title.width) / 2)
                cell.padding.leading = (leading * scale).rounded() / scale
                if disabled {
                    cell.blocksBackgroundTaps = true
                } else {
                    cell.tapAction = { onSelect(index) }
                    cell.pressFeedback = .highlight
                }
                return cell
            }
            return row
        }
        return reader
    }
}

func drawSwiftSegmentBackground(_ row: RenderNode, selectedIndex: Int, host: HostBridge) {
    guard let first = row.children.first else { return }
    let frame = CGRect(x: row.frame.minX, y: first.frame.minY,
                       width: row.frame.width, height: first.frame.height)
    guard frame.width > 0, frame.height > 0 else { return }
    let track = Color.dynamic(light: (118 / 255, 118 / 255, 128 / 255, 0.12),
                              dark: (118 / 255, 118 / 255, 128 / 255, 0.24))
    let selected = Color.dynamic(light: (1, 1, 1, 1), dark: (235 / 255, 235 / 255, 245 / 255, 0.3))
    let opacity = row.buttonDisabled ? 0.5 : 1.0
    var parts = [CapsuleLayer(CGRect(origin: .zero, size: frame.size), fill: track.hostColor,
                              outline: nil, lineWidth: 0, clip: .group)]
    if row.children.indices.contains(selectedIndex) {
        let cell = row.children[selectedIndex].frame
        if cell.width > 4 {
            let local = cell.offsetBy(dx: -frame.minX, dy: -frame.minY).insetBy(dx: 2, dy: 2)
            parts.append(CapsuleLayer(local, fill: selected.hostColor, outline: nil, lineWidth: 0))
        }
    }
    if let raster = host as? ControlRasterDrawing,
       raster.drawCapsules(in: frame, layers: parts, opacity: opacity) { return }
    for part in parts {
        let rect = CGRect(x: frame.minX + part.x, y: frame.minY + part.y,
                          width: part.width, height: part.height)
        var ink = part.fill
        ink.opacity *= opacity
        host.fillRect(rect, cornerRadius: min(part.height, part.width) / 2, color: ink)
    }
}

/// A drawn date picker: the formatted date opens a popover of three stepper
/// rows (year / month / day) editing the ISO `yyyy-MM-dd` value.
struct DrawnDatePicker {
    let title: String
    /// ISO yyyy-MM-dd in/out.
    let isoValue: String
    let onChange: (String) -> Void
    @_PlainState private var open = false

    private var parts: (year: Int, month: Int, day: Int) {
        let pieces = isoValue.split(separator: "-").compactMap { Int($0) }
        guard pieces.count == 3 else { return (2026, 1, 1) }
        return (pieces[0], pieces[1], pieces[2])
    }

    private func emit(year: Int, month: Int, day: Int) {
        let clampedMonth = min(max(month, 1), 12)
        let clampedDay = min(max(day, 1), 31)
        func pad(_ value: Int) -> String {
            value < 10 ? "0\(value)" : "\(value)"
        }
        onChange("\(year)-\(pad(clampedMonth))-\(pad(clampedDay))")
    }

    private func stepperRow(_ label: String, _ value: Int, _ set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 10) {
            Text(label).foregroundColor(.secondary).frame(width: 60, alignment: .leading)
            Button(action: { set(value - 1) }) {
                Text("\u{2212}").font(.system(size: 18)) // −
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color(white: 0.5, opacity: 0.15)))
            }
            Text("\(value)")
                .font(.system(size: 16, weight: .semibold))
                .frame(minWidth: 52)
            Button(action: { set(value + 1) }) {
                Text("+").font(.system(size: 18))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color(white: 0.5, opacity: 0.15)))
            }
        }
    }

    var body: some View {
        let current = parts
        return Button(action: { open = true }) {
            HStack(spacing: 6) {
                if !title.isEmpty {
                    Text(title).foregroundColor(.primary)
                }
                Text(isoValue)
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color(white: 0.5, opacity: 0.12))
                    )
            }
        }
        .popover(isPresented: $open) {
            VStack(alignment: .leading, spacing: 12) {
                stepperRow("Year", current.year) { emit(year: $0, month: current.month, day: current.day) }
                stepperRow("Month", current.month) { emit(year: current.year, month: $0, day: current.day) }
                stepperRow("Day", current.day) { emit(year: current.year, month: current.month, day: $0) }
            }
            .padding(16)
        }
    }
}

/// A drawn placeholder for embedded platform surfaces (WebView, VideoPlayer)
/// under the self-drawing renderers: those contents can't be rasterized by the
/// GPU layer, so the placeholder offers to open them externally.
struct DrawnMediaPlaceholder {
    let kind: String
    let url: String

    var body: some View {
        Button(action: { Runtime.shared.host?.openURL(url) }) {
            VStack(spacing: 8) {
                Text(kind == "video" ? "\u{25B6}" : "\u{2197}") // ▶ / ↗
                    .font(.system(size: 28))
                    .foregroundColor(.secondary)
                Text(kind == "video" ? "Open video" : "Open page")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.accentColor)
                Text(url)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(white: 0.5, opacity: 0.08))
            )
        }
    }
}


// The view conformances, in extensions: declared on the type itself they
// would make the whole type main-actor isolated (see `View`).
extension DrawnPopUpList: View {}
extension DrawnSegmented: View {}
extension DrawnDatePicker: View {}
extension DrawnMediaPlaceholder: View {}
