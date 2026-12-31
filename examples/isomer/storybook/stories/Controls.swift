// Controls: toggles, sliders, steppers, pickers, date pickers and progress.

import Foundation
import SwiftUI

extension StoryCatalog {
    static let controls = StoryArea(id: "controls", title: "Controls", symbol: "slider.horizontal.3", stories: [
        Story(
            "controls.toggle", "Toggle",
            summary: "An on-off switch bound to a Bool: a switch on iOS and Android, a checkbox or switch on the Mac, the page's own on the web."
        ) { ToggleStory() },
        Story(
            "controls.togglestyle", "ToggleStyle",
            summary: "How a toggle looks: the switch, a button that stays pressed while on, or a style of your own that makes the toggle from its label and binding."
        ) { ToggleStyleStory() },
        Story(
            "controls.slider", "Slider",
            summary: "A value picked from a range by dragging: a fraction by default, or any range."
        ) { SliderStory() },
        Story(
            "controls.stepper", "Stepper",
            summary: "A value raised and lowered one step at a time, within bounds."
        ) { StepperStory() },
        Story(
            "controls.picker", "Picker",
            summary: "One of several values, as segments or a menu. Each choice is tagged with the value it selects."
        ) { PickerStory() },
        Story(
            "controls.inline", "Inline picker",
            height: 300,
            summary: "A picker's choices laid out in its section, one row each: a checkmark on the chosen row on iOS, radio buttons on the Mac and Android."
        ) { InlinePickerStory() },
        Story(
            "controls.date", "DatePicker",
            summary: "A date, a time, or both, in the platform's own picker; from a range of dates, with any label."
        ) { DatePickerStory() },
        Story(
            "controls.datestyle", "DatePickerStyle",
            height: 420,
            summary: "The month in place with .graphical: its days, the months beside it, and the time under it."
        ) { DatePickerStyleStory() },
        Story(
            "controls.progress", "ProgressView",
            summary: "Work under way: a spinner when its length is unknown, a bar when it is."
        ) { ProgressStory() },
        Story(
            "controls.progressstyle", "ProgressViewStyle",
            summary: "How ProgressViews draw: .circular as a ring filled to the value, .linear as a bar, or an app's own ProgressViewStyle made from the fraction and the label."
        ) { ProgressStyleStory() },
        Story(
            "controls.groupbox", "GroupBox",
            summary: "A box around content that belongs together, with a title: the platform's own, a box in a box, or a style of your own."
        ) { GroupBoxStory() },
        Story(
            "controls.controlgroup", "ControlGroup",
            summary: "Buttons that belong together: one segmented control on a page, side by side in a menu, their symbols alone in a palette."
        ) { ControlGroupStory() },
    ])
}

// story: controls.toggle
struct ToggleStory: View {
    @State private var wifi = true
    @State private var bluetooth = false
    @State private var airplane = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Wi-Fi", isOn: $wifi)
            Toggle(isOn: $bluetooth) {
                Label("Bluetooth", systemImage: "antenna.radiowaves.left.and.right")
            }
            Toggle("Airplane mode (disabled)", isOn: $airplane)
                .disabled(true)
            Text("Wi-Fi \(wifi ? "on" : "off"), Bluetooth \(bluetooth ? "on" : "off")")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }
}
// end story

// story: controls.togglestyle
struct ToggleStyleStory: View {
    /// A checkbox: a box that fills when on, before the label.
    struct CheckboxStyle: ToggleStyle {
        func makeBody(configuration: Configuration) -> some View {
            Button { configuration.isOn.toggle() } label: {
                HStack {
                    Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                        .foregroundStyle(configuration.isOn ? Color.accentColor : Color.secondary)
                    configuration.label
                }
            }
            .buttonStyle(.plain)
        }
    }
    @State private var reminders = true
    @State private var nightLight = true
    @State private var sounds = false
    @State private var bold = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Reminders", isOn: $reminders).toggleStyle(.switch)
            Toggle("Night light, tinted orange", isOn: $nightLight).tint(.orange)
            Toggle("Sounds", isOn: $sounds).toggleStyle(CheckboxStyle())
            Toggle("Bold", isOn: $bold).toggleStyle(.button)
        }
    }
}
// end story

// story: controls.slider
struct SliderStory: View {
    @State private var volume = 0.6
    @State private var rating = 3.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Volume: \(Int(volume * 100))%")
            Slider(value: $volume)
            Text("Rating: \(Int(rating.rounded())) of 5")
            Slider(value: $rating, in: 1 ... 5)
                .tint(.orange)
        }
    }
}
// end story

// story: controls.stepper
struct StepperStory: View {
    @State private var quantity = 1
    @State private var temperature = 20.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Stepper("Quantity: \(quantity)", value: $quantity, in: 1 ... 10)
            Stepper("Temperature: \(String(format: "%.1f", temperature))°", value: $temperature, in: 10 ... 30, step: 0.5)
        }
    }
}
// end story

// story: controls.picker
struct PickerStory: View {
    enum Flavor: String, CaseIterable, Identifiable {
        case vanilla, chocolate, strawberry
        var id: Self { self }
    }

    @State private var flavor = Flavor.chocolate
    @State private var size = "Medium"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Flavor", selection: $flavor) {
                ForEach(Flavor.allCases) { flavor in
                    Text(flavor.rawValue.capitalized).tag(flavor)
                }
            }
            .pickerStyle(.segmented)
            Picker("Size", selection: $size) {
                ForEach(["Small", "Medium", "Large"], id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
            Picker("Size (automatic)", selection: $size) {
                ForEach(["Small", "Medium", "Large"], id: \.self) { Text($0).tag($0) }
            }
            Text("\(size) \(flavor.rawValue)")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }
}
// end story

// story: controls.inline
struct InlinePickerStory: View {
    @State private var delivery = "Standard"

    var body: some View {
        Form {
            Section {
                Picker("Delivery", selection: $delivery) {
                    ForEach(["Standard", "Express", "Pickup"], id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.inline)
            } header: {
                Text("Delivery")
            } footer: {
                Text("\(delivery) chosen.")
            }
        }
        .formStyle(.grouped)
    }
}
// end story

// story: controls.date
struct DatePickerStory: View {
    // A fixed day, so the page looks the same each time it is opened.
    @State private var date = Date(timeIntervalSince1970: 1_793_534_400)
    private let first = Date(timeIntervalSince1970: 1_793_534_400)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DatePicker("Day", selection: $date, displayedComponents: .date)
            DatePicker("Time", selection: $date, displayedComponents: .hourAndMinute)
            // From that day on, its label any view.
            DatePicker(selection: $date, in: first..., displayedComponents: .date) {
                Label("Due", systemImage: "calendar")
            }
        }
    }
}
// end story

// story: controls.datestyle
struct DatePickerStyleStory: View {
    // A fixed day, so the page looks the same each time it is opened.
    @State private var date = Date(timeIntervalSince1970: 1_794_139_200)
    private let first = Date(timeIntervalSince1970: 1_793_534_400)

    var body: some View {
        DatePicker("Due", selection: $date, in: first...)
            .datePickerStyle(.graphical)
    }
}
// end story

// story: controls.progress
struct ProgressStory: View {
    @State private var done = 3.0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ProgressView()
            ProgressView(value: 0.4)
            ProgressView("Uploading", value: done, total: 10)
            Stepper("Done: \(Int(done)) of 10", value: $done, in: 0 ... 10)
        }
    }
}
// end story

// story: controls.progressstyle
struct BatteryProgressStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        let fraction = configuration.fractionCompleted ?? 0
        HStack(spacing: 8) {
            configuration.label
            Text("\(Int(fraction * 100))%").monospacedDigit()
            Capsule().fill(.green).frame(width: 60 * fraction, height: 10)
        }
    }
}

struct ProgressStyleStory: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ProgressView(value: 0.6)
                .progressViewStyle(.circular)
            ProgressView(value: 0.3)
                .progressViewStyle(.linear)
            ProgressView("Charging", value: 0.75)
                .progressViewStyle(BatteryProgressStyle())
        }
    }
}
// end story

// story: controls.groupbox
struct GroupBoxStory: View {
    /// A line around the content, the label above it.
    struct OutlinedStyle: GroupBoxStyle {
        func makeBody(configuration: Configuration) -> some View {
            VStack(alignment: .leading, spacing: 6) {
                configuration.label.font(.caption).foregroundColor(.secondary)
                configuration.content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.gray, lineWidth: 1))
            }
        }
    }

    @State private var agreed = false

    var body: some View {
        VStack(spacing: 12) {
            GroupBox("Terms") {
                Text("The label is the box's title.")
                Toggle("I agree", isOn: $agreed)
            }
            GroupBox {
                GroupBox("Inside") { Text("A box in a box") }
            } label: {
                Label("Account", systemImage: "person.crop.circle")
            }
            GroupBox("A style of your own") { Text(agreed ? "Agreed" : "Not agreed yet") }
                .groupBoxStyle(OutlinedStyle())
        }
    }
}
// end story

// story: controls.controlgroup
struct ControlGroupStory: View {
    @State private var last = "nothing yet"
    @State private var bold = true

    @ViewBuilder private var edit: some View {
        Button("Cut", systemImage: "scissors") { last = "Cut" }
        Button("Copy", systemImage: "doc.on.doc") { last = "Copy" }
        Button("Delete", systemImage: "trash", role: .destructive) { last = "Delete" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ControlGroup { edit }
            ControlGroup {
                Button("Earlier") { last = "Earlier" }
                Button("Later") { last = "Later" }
            }
            ControlGroup { edit }.disabled(true)
            Menu("In a menu") {
                ControlGroup { edit }
                Button("Rename") { last = "Rename" }
                ControlGroup {
                    Toggle("Bold", systemImage: "bold", isOn: $bold)
                    Button("Star", systemImage: "star") { last = "Star" }
                }
                .controlGroupStyle(.palette)
            }
            ControlGroup("As a menu") { edit }.controlGroupStyle(.menu)
            Text("Last: \(last)").font(.footnote).foregroundColor(.secondary)
        }
    }
}
// end story
