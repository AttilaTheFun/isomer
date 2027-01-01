// `.datePickerStyle`: the platform's compact fields, or a month in place
// (`.graphical`). An app's style makes the picker from its configuration.
//
// A graphical picker is the date picker's host view (PlatformViews.swift) with
// the month drawn here inside it: Apple's host shows the system's own from the
// host view, every other renderer what is inside.
import Foundation

/// How a date picker looks: Apple's protocol. An app's style makes the picker
/// from `configuration`.
@MainActor @preconcurrency
public protocol DatePickerStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = DatePickerStyleConfiguration
}

/// What a `DatePickerStyle` makes a picker from.
public struct DatePickerStyleConfiguration {
    /// The picker's label, empty when it has none.
    public struct Label: View {
        let content: AnyView
        public typealias Body = Never
    }

    public let label: DatePickerStyleConfiguration.Label
    @Binding public var selection: Date
    public var minimumDate: Date?
    public var maximumDate: Date?
    public var displayedComponents: DatePickerComponents
}

extension DatePickerStyleConfiguration.Label: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode { content.makeNode(&ctx) }
}

extension DatePickerStyleConfiguration.Label: _AroundOneView { var _oneView: any View { content } }

extension DatePicker {
    /// The picker of a style's configuration, in one of the platform's styles.
    nonisolated fileprivate init(_ configuration: DatePickerStyleConfiguration) where Label == DatePickerStyleConfiguration.Label {
        self.init(
            selection: configuration.$selection,
            range: DatePickerRange(from: configuration.minimumDate, through: configuration.maximumDate),
            components: configuration.displayedComponents, label: configuration.label)
    }
}

/// The platform's: the compact fields.
public struct DefaultDatePickerStyle: DatePickerStyle {
    nonisolated public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        DatePicker(configuration)._datePickerStyle(.init())
    }
}

/// The date and the time in fields, each opening its own picker.
public struct CompactDatePickerStyle: DatePickerStyle {
    nonisolated public init() {}
    nonisolated public func makeBody(configuration: Configuration) -> some View {
        DatePicker(configuration)._datePickerStyle(.init(name: "compact"))
    }
}

/// A month in place, with its days to pick from.
public struct GraphicalDatePickerStyle: DatePickerStyle {
    nonisolated public init() {}
    nonisolated public func makeBody(configuration: Configuration) -> some View {
        DatePicker(configuration)._datePickerStyle(.init(name: "graphical"))
    }
}

/// Wheels, where the platform has them (an iPhone); its compact fields
/// elsewhere, as a `Picker`'s wheel is its list.
public struct WheelDatePickerStyle: DatePickerStyle {
    nonisolated public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        DatePicker(configuration)._datePickerStyle(.init(name: "wheel"))
    }
}

extension DatePickerStyle where Self == DefaultDatePickerStyle {
    public static var automatic: DefaultDatePickerStyle { DefaultDatePickerStyle() }
}
extension DatePickerStyle where Self == CompactDatePickerStyle {
    public static var compact: CompactDatePickerStyle { CompactDatePickerStyle() }
}
extension DatePickerStyle where Self == GraphicalDatePickerStyle {
    public static var graphical: GraphicalDatePickerStyle { GraphicalDatePickerStyle() }
}
extension DatePickerStyle where Self == WheelDatePickerStyle {
    public static var wheel: WheelDatePickerStyle { WheelDatePickerStyle() }
}

/// A date picker style: one of the platform's, by name, or an app's.
struct DatePickerStyleOption: Equatable {
    var name = "automatic"
    /// An app's style: the picker made from its configuration.
    var custom: (@MainActor (DatePickerStyleConfiguration) -> AnyView)? = nil
    /// The app's style itself, for its inputs (`_sameAppStyle`).
    var customValue: Any? = nil

    static func == (a: DatePickerStyleOption, b: DatePickerStyleOption) -> Bool {
        a.name == b.name && _sameAppStyle(a.customValue, b.customValue)
    }
}

/// The styles around a view, the innermost last: an app's own is built with
/// itself taken off, so a picker in it is drawn by the style around.
struct _DatePickerStylesKey: EnvironmentKey {
    static var defaultValue: [DatePickerStyleOption] { [] }
}

extension View {
    /// The style of every DatePicker in the subtree (innermost wins).
    nonisolated public func datePickerStyle<S: DatePickerStyle>(_ style: S) -> some View {
        let option = switch style {
        case is DefaultDatePickerStyle: DatePickerStyleOption()
        case is CompactDatePickerStyle: DatePickerStyleOption(name: "compact")
        case is GraphicalDatePickerStyle: DatePickerStyleOption(name: "graphical")
        case is WheelDatePickerStyle: DatePickerStyleOption(name: "wheel")
        default: DatePickerStyleOption(
            name: "custom",
            custom: { configuration in _styled(by: style) { $0.makeBody(configuration: configuration) } },
            customValue: style)
        }
        return _datePickerStyle(option)
    }

    nonisolated fileprivate func _datePickerStyle(_ option: DatePickerStyleOption) -> some View {
        _EnvironmentModifier(child: self, descend: "datepickerstyle") { env in env[_DatePickerStylesKey.self].append(option) }
    }
}

// MARK: The month

/// Days as numbers, for a month's layout: the proleptic Gregorian calendar's,
/// which the hosts' "yyyy-MM-dd" is.
package struct CalendarMonth: Equatable {
    package var year: Int
    package var month: Int

    /// The month of a "yyyy-MM-dd".
    package init?(of day: String) {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return nil }
        (year, month) = (parts[0], parts[1])
    }

    package static let names = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                        "October", "November", "December"]
    package static let weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    package var title: String { "\(Self.names[month - 1]) \(year)" }

    package var length: Int {
        switch month {
        case 2: year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// The weekday of its first day, Sunday 0 (Sakamoto's method).
    package var firstWeekday: Int {
        let shifted = month < 3 ? year - 1 : year
        return (shifted + shifted / 4 - shifted / 100 + shifted / 400 + [0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4][month - 1] + 1) % 7
    }

    package func stepped(by months: Int) -> CalendarMonth {
        var next = self
        let count = year * 12 + month - 1 + months
        (next.year, next.month) = (count / 12, count % 12 + 1)
        return next
    }

    package func day(_ day: Int) -> String {
        func pad(_ number: Int, _ width: Int) -> String {
            String(repeating: "0", count: max(0, width - String(number).count)) + String(number)
        }
        return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
    }
}

/// A month's days to pick from, with its name and the months beside it, as
/// large and in the colours iOS 27.2 draws them in. The name opens the year's
/// months, which iOS has as wheels.
package struct MonthCalendar: View {
    /// The date shown, and the first and last to pick, as "yyyy-MM-dd".
    let day: String
    let first: String?
    let last: String?
    let today: String
    let tint: Color
    let pick: (String) -> Void

    /// The month turned to, while `day` is what it was then: a date set by the
    /// app shows its own month.
    @_PlainState private var turned: (from: String, to: CalendarMonth)?
    @_PlainState private var choosing = false

    package init(day: String, first: String?, last: String?, today: String, tint: Color, pick: @escaping (String) -> Void) {
        (self.day, self.first, self.last, self.today, self.tint, self.pick) = (day, first, last, today, tint, pick)
    }

    /// The chosen day's ground and its number: black and white, the other way
    /// round in the dark.
    private static let ground = Color.dynamic(light: .black, dark: .white), number = Color.dynamic(light: .white, dark: .black)

    private var shown: CalendarMonth? {
        if let turned, turned.from == day { return turned.to }
        return CalendarMonth(of: day)
    }

    /// Whether a month has a day that can be picked.
    private func offers(_ month: CalendarMonth) -> Bool {
        month.year > 0 && month.year < 10_000 && last.map { month.day(1) <= $0 } != false && first.map { month.day(month.length) >= $0 } != false
    }

    /// The month an arrow turns to, if there is one to pick in: the next, or
    /// with the year's months open the same one of the next year, or the
    /// nearest to it in that year.
    private func turned(from month: CalendarMonth, by step: Int) -> CalendarMonth? {
        let next = month.stepped(by: choosing ? 12 * step : step)
        if offers(next) || !choosing { return offers(next) ? next : nil }
        return (1..<12).lazy.flatMap { [next.stepped(by: -$0), next.stepped(by: $0)] }.first { $0.year == next.year && offers($0) }
    }

    /// An arrow 46 points wide, or the last of them, which ends at its edge.
    private func turn(_ symbol: String, _ name: String, to month: CalendarMonth?, last: Bool) -> some View {
        Button { if let month { turned = (day, month) } } label: {
            Image(systemName: symbol).font(.system(size: 20, weight: .medium)).foregroundColor(month != nil ? tint : .secondary.opacity(0.5))
                .frame(width: 28, height: 44)
                .padding(.leading, 9).padding(.trailing, last ? 0 : 9)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        ._switchedOff(month == nil)
        .accessibilityLabel(name)
    }

    @ViewBuilder package var body: some View {
        if let month = shown {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Button { choosing.toggle() } label: {
                        HStack(spacing: 6) {
                            Text(choosing ? String(month.year) : month.title).font(.system(size: 17, weight: .semibold))
                                .foregroundColor(choosing ? tint : .primary)
                            Image(systemName: choosing ? "chevron.down" : "chevron.right")
                                .font(.system(size: 13, weight: .semibold)).foregroundColor(tint)
                        }
                        .frame(height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Month")
                    .accessibilityValue(month.title)
                    Spacer(minLength: 0)
                    turn("chevron.left", choosing ? "Previous Year" : "Previous Month", to: turned(from: month, by: -1), last: false)
                    turn("chevron.right", choosing ? "Next Year" : "Next Month", to: turned(from: month, by: 1), last: true)
                }
                .padding(.leading, 12)
                .padding(.top, 12)
                if choosing { months(of: month) } else { days(of: month) }
            }
            .frame(minWidth: 280, maxWidth: .infinity)
        }
    }

    private func months(of month: CalendarMonth) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<4, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(1..<4, id: \.self) { column in
                        let one = month.stepped(by: row * 3 + column - month.month)
                        cell(String(CalendarMonth.names[one.month - 1].prefix(3)), name: one.title, on: one == month,
                             off: !offers(one), width: 88) {
                            turned = (day, one)
                            choosing = false
                        }
                    }
                }
                .frame(height: 60)
            }
        }
    }

    private func days(of month: CalendarMonth) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(CalendarMonth.weekdays, id: \.self) { name in
                    Text(name.uppercased()).font(.system(size: 13, weight: .semibold)).foregroundColor(.secondary)
                        .lineLimit(1).frame(maxWidth: .infinity)
                }
            }
            .frame(height: 17)
            .padding(.top, 12)
            .accessibilityHidden(true)
            let weeks = (month.firstWeekday + month.length + 6) / 7
            ForEach(0..<weeks, id: \.self) { week in
                // As tall as a day is wide.
                days(of: month, in: week).aspectRatio(7, contentMode: .fit)
            }
        }
    }

    private func days(of month: CalendarMonth, in week: Int) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { column in
                let number = week * 7 + column - month.firstWeekday + 1
                if number >= 1, number <= month.length {
                    let one = month.day(number)
                    cell(String(number), name: "\(CalendarMonth.weekdays[column]), \(CalendarMonth.names[month.month - 1]) \(number)",
                         on: one == day, isToday: one == today,
                         off: first.map { one < $0 } == true || last.map { one > $0 } == true, width: 44) { pick(one) }
                } else {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    /// A day or a month. The chosen one is on black, today on the tint, which
    /// is pale while another day is chosen.
    private func cell(_ words: String, name: String, on: Bool, isToday: Bool = false, off: Bool, width: CGFloat,
                      _ choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            Text(words)
                .font(.system(size: 20, weight: on ? .semibold : .regular))
                .foregroundColor(on ? (isToday ? .white : Self.number) : off ? .secondary.opacity(0.6) : isToday ? tint : .primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if on || isToday {
                        Capsule().fill(!on ? tint.opacity(0.12) : isToday ? tint : Self.ground).frame(maxWidth: width).frame(height: 44)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        ._switchedOff(off)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
