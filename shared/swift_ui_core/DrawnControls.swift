// Display-list implementations of the pop-up controls for the self-drawing
// path (swapped in by ChromeExpansion): Menu, Picker, and DatePicker drawn
// entirely at the GPU layer. Component-system
// renderers build these from their platform's native components instead.
import Foundation
internal import IsomerSwiftUI

/// A node built already, among views: a menu's own label with its symbols, a
/// control beside its label.
struct BuiltNode: View, _InternalPrimitiveView {
    let node: RenderNode
    typealias Body = Never
    var body: Never { fatalError("primitive view") }
    func makeNode(_ ctx: inout BuildContext) -> RenderNode { node }
}

/// A drawn pop-up list shared by Menu and Picker: a tappable label opens a
/// popover of rows; picking one fires its action and closes.
struct DrawnPopUpList {
    struct Row {
        var title: String
        var subtitle = ""
        var symbol = ""
        var tint: Color? = nil
        var destructive = false
        var disabled = false
    }

    let label: String
    var menuStyle: String? = nil
    var menuLabel: RenderNode? = nil
    var hideIndicator = false
    let rows: [Row]
    /// The rows' sections, submenus and checkmarks, if they have any.
    var layout: [MenuContents.Part]? = nil
    /// Index of the check-marked row, or nil (menus have no selection).
    let selectedIndex: Int?
    let onSelect: (Int) -> Void
    @_PlainState private var open = false
    /// The submenus gone into since it opened, by their places in the layout.
    @_PlainState private var inside: [Int] = []

    @MainActor @ViewBuilder private var content: some View {
        if let menuLabel {
            BuiltNode(node: menuLabel)
        } else {
            Text(label).foregroundColor(menuStyle == nil ? .primary : .accentColor)
        }
    }

    @MainActor var body: some View {
        Button(action: { inside = []; open = true }) {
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
                if let layout {
                    let menu = submenu(of: layout)
                    if let menu, case .open(let submenu) = layout[menu] {
                        row(Row(title: submenu.title), mark: "\u{2039}") { inside.removeLast() } // ‹
                        Divider()
                    }
                    ForEach(lines(of: layout, in: menu), id: \.at) { line in
                        let at = line.at
                        switch line.part {
                        case .item(let index, let on, _): item(index, on: on ?? false)
                        case .together(_, let how): together(line.together, how)
                        case .line: Divider()
                        case .heading(let title):
                            Text(title).font(.footnote).foregroundColor(.secondary)
                                .padding(.horizontal, 14).padding(.top, 8)
                        case .open(let submenu):
                            row(Row(title: submenu.title, symbol: submenu.symbol ?? ""), mark: "\u{203A}") { inside.append(at) } // ›
                        case .close: EmptyView()
                        }
                    }
                } else {
                    ForEach(0 ..< rows.count) { index in
                        item(index, on: index == selectedIndex)
                        if index < rows.count - 1 {
                            Divider()
                        }
                    }
                }
            }
            .frame(width: 240)
        }
    }

    /// A part of the menu shown, and the buttons that stand side by side
    /// where it is a `ControlGroup`'s row.
    private struct Line {
        let at: Int
        let part: MenuContents.Part
        var together: [(at: Int, part: MenuContents.Part)] = []
    }

    private func lines(of layout: [MenuContents.Part], in menu: Int?) -> [Line] {
        var out: [Line] = [], left = 0
        for (at, part) in MenuContents.parts(of: layout, in: menu) {
            if left > 0 {
                left -= 1
                out[out.count - 1].together.append((at, part))
                continue
            }
            if case .together(let count, let how) = part { left = how == .titled ? min(count, 3) : count }
            out.append(Line(at: at, part: part))
        }
        return out
    }

    /// Buttons of equal width beside each other, a symbol over a small title
    /// (iOS 27.2's sizes), the one that is on over a grey ground.
    @MainActor private func together(_ buttons: [(at: Int, part: MenuContents.Part)], _ how: MenuContents.Together) -> some View {
        let lines = stride(from: 0, to: buttons.count, by: MenuContents.Together.line).map { Array(buttons[$0..<min($0 + MenuContents.Together.line, buttons.count)]) }
        return ForEach(lines.indices, id: \.self) { line in
            // As much room at a palette's ends as between its symbols: half a
            // symbol's each, the other half being in its own.
            let ends = how == .palette ? 224 / Double(lines[line].count + 1) / 2 : 0
            HStack(spacing: 0) {
                ForEach(lines[line], id: \.at) { at, part in
                    switch part {
                    case .item(let index, let on, _) where rows.indices.contains(index):
                        cell(rows[index], on: on ?? false, how) { open = false; onSelect(index) }
                    case .open(let submenu):
                        cell(Row(title: submenu.title, symbol: submenu.symbol ?? ""), on: false, how) { inside.append(at) }
                    default: EmptyView()
                    }
                }
            }
            .padding(.horizontal, 8 + ends)
            .padding(.vertical, 2)
        }
    }

    @MainActor private func cell(_ row: Row, on: Bool, _ how: MenuContents.Together, _ choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            VStack(spacing: 6) {
                if !row.symbol.isEmpty {
                    Image(systemName: row.symbol).foregroundColor(row.destructive ? .red : row.tint ?? .primary)
                }
                if how == .titled || row.symbol.isEmpty {
                    Text(row.title).font(.system(size: 12, weight: .medium)).lineLimit(1).foregroundColor(row.destructive ? .red : .primary)
                }
            }
            .opacity(row.disabled ? 0.4 : 1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.5, opacity: on ? 0.25 : 0)))
        }
        .disabled(row.disabled)
        .accessibilityLabel(row.title)
    }

    /// The submenu shown, unless the menu changed under it.
    private func submenu(of layout: [MenuContents.Part]) -> Int? {
        guard let menu = inside.last, layout.indices.contains(menu), case .open = layout[menu] else { return nil }
        return menu
    }

    @MainActor @ViewBuilder private func item(_ index: Int, on: Bool) -> some View {
        // (A feature's layout may name a row it didn't send.)
        if rows.indices.contains(index) { choice(index, on: on) }
    }

    @MainActor private func choice(_ index: Int, on: Bool) -> some View {
        row(rows[index], mark: on ? "\u{2713}" : nil) { // ✓ (in DejaVu Sans too)
            open = false
            onSelect(index)
        }
        .disabled(rows[index].disabled)
    }

    @MainActor private func row(_ row: Row, mark: String?, _ choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            HStack(spacing: 8) {
                if !row.symbol.isEmpty {
                    Image(systemName: row.symbol)
                        .foregroundColor(row.destructive ? .red : row.tint ?? .primary)
                        .frame(width: 22)
                        .opacity(row.disabled ? 0.4 : 1)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).foregroundColor(row.destructive ? .red : .primary)
                    if !row.subtitle.isEmpty {
                        Text(row.subtitle).font(.footnote).foregroundColor(.secondary)
                    }
                }
                Spacer(minLength: 12)
                if let mark {
                    Text(mark).foregroundColor(.accentColor)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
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

/// An inline picker in a Form's row: its label when it shows one, then its
/// choices, a row each, the chosen one checked.
struct DrawnInlinePicker: View {
    let title: String
    let options: [String]
    let selectedIndex: Int
    let tint: Color?
    let onSelect: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !title.isEmpty {
                Text(title).foregroundColor(.primary).frame(minHeight: 22)
            }
            ForEach(0 ..< options.count, id: \.self) { index in
                if index > 0 || !title.isEmpty { Divider().padding(.vertical, 11) }
                Button(action: { onSelect(index) }) {
                    HStack(spacing: 8) {
                        Text(options[index]).foregroundColor(.primary)
                        Spacer(minLength: 0)
                        if index == selectedIndex {
                            Image(systemName: "checkmark").foregroundColor(tint ?? .accentColor)
                        }
                    }
                    .frame(minHeight: 22)
                }
                .buttonStyle(.plain)
            }
        }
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

/// A drawn date picker: the date, the time or both, as asked for, each in a
/// button whose popover steps its parts (year, month and day; hour and
/// minute).
struct DrawnDatePicker {
    /// Empty where the labels are hidden.
    let title: String
    let showsDate: Bool
    let showsTime: Bool
    /// yyyy-MM-dd and HH:mm. `onChange` is told one of them as DatePicker's
    /// hosts tell it: the date as it is, the time as "time:HH:mm".
    let date: String
    let time: String
    /// The first and last of each that can be picked, where there is one.
    let days: (first: String?, last: String?)
    let times: (first: String?, last: String?)
    let onChange: (String) -> Void
    @_PlainState private var dateOpen = false
    @_PlainState private var timeOpen = false

    init(spec: HostViewSpec) {
        title = spec.params["labelsHidden"] == "1" ? "" : spec.params["title"] ?? ""
        let components = (spec.params["components"] ?? "").split(separator: ",")
        showsTime = components.contains("time")
        showsDate = components.contains("date") || !showsTime
        date = spec.value
        time = spec.params["time"] ?? ""
        days = (spec.params["minDate"], spec.params["maxDate"])
        times = (spec.params["minTime"], spec.params["maxTime"])
        let change = spec.onChange
        onChange = { change?($0) }
    }

    /// What a step comes to, not past the first or the last (yyyy-MM-dd and
    /// HH:mm are in order as text), and whether it changes anything.
    private func stepped(_ value: String, from old: String, within limits: (first: String?, last: String?)) -> String? {
        var value = value
        if let first = limits.first, value < first { value = first }
        if let last = limits.last, value > last { value = last }
        return value == old ? nil : value
    }

    private func day(_ part: Calendar.Component) -> (Int) -> (() -> Void)? {
        { by in stepped(DatePickerValue.day(date, stepping: part, by: by), from: date, within: days).map { day in { onChange(day) } } }
    }

    private func clock(hours: Int = 0, minutes: Int = 0) -> (Int) -> (() -> Void)? {
        { by in
            stepped(DatePickerValue.time(time, hours: hours * by, minutes: minutes * by), from: time, within: times).map { time in { onChange("time:" + time) } }
        }
    }

    private func stepButton(_ sign: String, _ step: (() -> Void)?) -> some View {
        Button(action: { step?() }) {
            Text(sign).font(.system(size: 18))
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color(white: 0.5, opacity: 0.15)))
        }
        .disabled(step == nil)
    }

    /// `step` is what stepping by one or minus one does, nil for nothing.
    private func stepperRow(_ label: String, _ value: Substring, _ step: (Int) -> (() -> Void)?) -> some View {
        HStack(spacing: 10) {
            Text(label).foregroundColor(.secondary).frame(width: 60, alignment: .leading)
            stepButton("\u{2212}", step(-1)) // −
            Text(String(value))
                .font(.system(size: 16, weight: .semibold))
                .frame(minWidth: 52)
            stepButton("+", step(1))
        }
    }

    private func face(_ text: String) -> some View {
        Text(text)
            .foregroundColor(.accentColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color(white: 0.5, opacity: 0.12))
            )
    }

    @MainActor var body: some View {
        let day = date.split(separator: "-"), clock = time.split(separator: ":")
        return HStack(spacing: 6) {
            if !title.isEmpty {
                Text(title).foregroundColor(.primary)
                if Runtime.shared.compactWidth { Spacer(minLength: 0) }
            }
            if showsDate, day.count == 3 {
                Button(action: { dateOpen = true }) { face(date) }
                    .popover(isPresented: $dateOpen) {
                        VStack(alignment: .leading, spacing: 12) {
                            stepperRow("Year", day[0], self.day(.year))
                            stepperRow("Month", day[1], self.day(.month))
                            stepperRow("Day", day[2], self.day(.day))
                        }
                        .padding(16)
                    }
            }
            if showsTime, clock.count == 2 {
                Button(action: { timeOpen = true }) { face(time) }
                    .popover(isPresented: $timeOpen) {
                        VStack(alignment: .leading, spacing: 12) {
                            stepperRow("Hour", clock[0], self.clock(hours: 1))
                            stepperRow("Minute", clock[1], self.clock(minutes: 1))
                        }
                        .padding(16)
                    }
            }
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
