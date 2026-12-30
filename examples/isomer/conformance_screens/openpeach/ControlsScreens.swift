import SwiftUI

// MARK: - Shared Card Helper

private struct ConformanceCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
    }
}

// MARK: - 01 · TabView Liquid Glass Pill

struct TabViewLiquidGlassScreen: View {
    @State private var selectedTab: Int = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("01 · TabView Liquid Glass")
                            .font(.title2.bold())
                            .padding(.top, 4)

                        ForEach(0..<4, id: \.self) { index in
                            HStack(spacing: 14) {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(tabCardColor(index).gradient)
                                    .frame(width: 52, height: 52)
                                    .overlay {
                                        Image(systemName: tabCardIcon(index))
                                            .font(.title3.weight(.semibold))
                                            .foregroundStyle(.white)
                                    }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(tabCardTitle(index))
                                        .font(.headline)
                                    Text("Deterministic iOS 27.2 Liquid Glass tab bar reference item \(index + 1).")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(14)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Color(.secondarySystemBackground))
                            )
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
                .navigationTitle("Explore")
            }
            .tabItem {
                Label("Explore", systemImage: "safari.fill")
            }
            .tag(0)

            Text("Library")
                .tabItem {
                    Label("Library", systemImage: "square.grid.2x2.fill")
                }
                .tag(1)

            Text("Activity")
                .tabItem {
                    Label("Activity", systemImage: "bell.fill")
                }
                .tag(2)

            Text("Settings")
                .tabItem {
                    Label("Settings", systemImage: "gearshape.fill")
                }
                .tag(3)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conformance-screen-01-tabview-liquid-glass")
    }

    private func tabCardColor(_ index: Int) -> Color {
        switch index {
        case 0: return .blue
        case 1: return .indigo
        case 2: return .teal
        default: return .orange
        }
    }

    private func tabCardIcon(_ index: Int) -> String {
        switch index {
        case 0: return "sparkles"
        case 1: return "map.fill"
        case 2: return "cloud.sun.fill"
        default: return "bookmark.fill"
        }
    }

    private func tabCardTitle(_ index: Int) -> String {
        switch index {
        case 0: return "Liquid Glass Chrome"
        case 1: return "Floating Pill Geometry"
        case 2: return "Active Selection Capsule"
        default: return "Bottom Safe Area Inset"
        }
    }
}

// MARK: - 02 · NavigationStack & Toolbar

struct NavigationStackToolbarScreen: View {
    @State private var searchText: String = ""

    private let items: [(title: String, detail: String, icon: String, tint: Color)] = [
        ("Navigation Bar", "Large title with translucent edge", "rectangle.topthird.inset.filled", .blue),
        ("Toolbar Actions", "Leading & trailing bar items", "slider.horizontal.3", .indigo),
        ("Search Bar", "Integrated searchable field", "magnifyingglass", .teal),
        ("Disclosure Rows", "NavigationLink chevron alignment", "chevron.right.circle.fill", .orange),
        ("Badge Metrics", "Right-aligned tabular counters", "number.circle.fill", .green),
    ]

    var body: some View {
        NavigationStack {
            List {
                Section("Navigation Chrome") {
                    ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                        NavigationLink {
                            Text(item.title)
                                .navigationTitle(item.title)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: item.icon)
                                    .font(.title3)
                                    .foregroundStyle(item.tint)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.body.weight(.medium))
                                    Text(item.detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Text("\(idx + 1)")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .navigationTitle("Components")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $searchText, prompt: "Search components")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: {}) {
                        Image(systemName: "line.3.horizontal")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: {}) {
                        Image(systemName: "plus")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: {}) {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conformance-screen-02-navigation-stack-toolbar")
    }
}

// MARK: - 03 · List & Form Styles

struct ListFormStylesScreen: View {
    @State private var wifiEnabled: Bool = true
    @State private var bluetoothEnabled: Bool = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Label("Wi-Fi", systemImage: "wifi")
                        Spacer()
                        Text("OpenPeach-5G")
                            .foregroundStyle(.secondary)
                    }
                    Toggle(isOn: $wifiEnabled) {
                        Label("Auto-Join Hotspot", systemImage: "personalhotspot")
                    }
                    Toggle(isOn: $bluetoothEnabled) {
                        Label("Bluetooth", systemImage: "dot.radiowaves.left.and.right")
                    }
                } header: {
                    Text("Connectivity")
                } footer: {
                    Text("Inset grouped list with system separators, section headers, and footers.")
                }

                Section("Custom Row Insets") {
                    HStack {
                        Text("Compact Row")
                        Spacer()
                        Text("10pt vertical")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))

                    HStack {
                        Text("Spacious Row")
                        Spacer()
                        Text("18pt vertical")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .listRowInsets(EdgeInsets(top: 18, leading: 20, bottom: 18, trailing: 20))
                }

                Section("Status Summary") {
                    LabeledContent("Build", value: "iOS 27.2")
                    LabeledContent("Scale", value: "3x (1206×2622)")
                    LabeledContent("Mode", value: "Inset Grouped")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("List & Form")
            .navigationBarTitleDisplayMode(.inline)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conformance-screen-03-list-form-styles")
    }
}

// MARK: - 04 · Button Styles & Control Sizes

struct ButtonsStylesSizesScreen: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("04 · Button Styles & Sizes")
                    .font(.title2.bold())

                ConformanceCard(title: "Button Styles") {
                    HStack(spacing: 10) {
                        Button("Automatic", action: {})
                            .buttonStyle(.automatic)
                        Button("Plain", action: {})
                            .buttonStyle(.plain)
                        Button("Borderless", action: {})
                            .buttonStyle(.borderless)
                    }
                    HStack(spacing: 10) {
                        Button("Bordered", action: {})
                            .buttonStyle(.bordered)
                        Button("Prominent", action: {})
                            .buttonStyle(.borderedProminent)
                        Button("Glass", action: {})
                            .buttonStyle(.glass)
                    }
                }

                ConformanceCard(title: "Control Sizes (.borderedProminent)") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Button("Mini", action: {})
                                .buttonStyle(.borderedProminent)
                                .controlSize(.mini)
                            Button("Small", action: {})
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            Button("Regular", action: {})
                                .buttonStyle(.borderedProminent)
                                .controlSize(.regular)
                        }
                        HStack(spacing: 10) {
                            Button("Large", action: {})
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                            Button("Extra Large", action: {})
                                .buttonStyle(.borderedProminent)
                                .controlSize(.extraLarge)
                        }
                    }
                }

                ConformanceCard(title: "Border Shapes & Disabled States") {
                    HStack(spacing: 10) {
                        Button("Capsule", action: {})
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .tint(.indigo)
                        Button("Rounded", action: {})
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle(radius: 12))
                            .tint(.teal)
                    }
                    HStack(spacing: 10) {
                        Button("Disabled Prominent", action: {})
                            .buttonStyle(.borderedProminent)
                            .disabled(true)
                        Button("Disabled Bordered", action: {})
                            .buttonStyle(.bordered)
                            .disabled(true)
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conformance-screen-04-buttons-styles-sizes")
    }
}

// MARK: - 05 · Toggle & Stepper Controls

struct ToggleStepperScreen: View {
    @State private var toggleOn: Bool = true
    @State private var toggleOff: Bool = false
    @State private var toggleOrange: Bool = true
    @State private var toggleDisabledOn: Bool = true
    @State private var toggleDisabledOff: Bool = false

    @State private var stepperMid: Int = 5
    @State private var stepperMin: Int = 0
    @State private var stepperMax: Int = 10

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("05 · Toggle & Stepper")
                    .font(.title2.bold())

                ConformanceCard(title: "Toggle Variants") {
                    VStack(spacing: 12) {
                        Toggle("Notifications (On)", isOn: $toggleOn)
                        Divider()
                        Toggle("Airplane Mode (Off)", isOn: $toggleOff)
                        Divider()
                        Toggle(isOn: $toggleOrange) {
                            Label("Custom Tint", systemImage: "flame.fill")
                        }
                        .tint(.orange)
                        Divider()
                        Toggle("Disabled On", isOn: $toggleDisabledOn)
                            .disabled(true)
                        Divider()
                        Toggle("Disabled Off", isOn: $toggleDisabledOff)
                            .disabled(true)
                    }
                }

                ConformanceCard(title: "Stepper Variants") {
                    VStack(spacing: 12) {
                        Stepper("Mid-Range Value: \(stepperMid)", value: $stepperMid, in: 0...10)
                        Divider()
                        Stepper("At Minimum (0): \(stepperMin)", value: $stepperMin, in: 0...10)
                        Divider()
                        Stepper("At Maximum (10): \(stepperMax)", value: $stepperMax, in: 0...10)
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conformance-screen-05-toggle-stepper")
    }
}

// MARK: - 06 · Slider & ProgressView

struct SliderProgressScreen: View {
    @State private var sliderZero: Double = 0.0
    @State private var sliderLow: Double = 0.35
    @State private var sliderHigh: Double = 0.72
    @State private var sliderFull: Double = 1.0
    @State private var sliderDisabled: Double = 0.50

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("06 · Slider & ProgressView")
                    .font(.title2.bold())

                ConformanceCard(title: "Slider Values & Tints") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("0% · Default")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Slider(value: $sliderZero, in: 0...1)

                        Text("35% · Default Tint")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Slider(value: $sliderLow, in: 0...1)

                        Text("72% · Orange Tint")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Slider(value: $sliderHigh, in: 0...1)
                            .tint(.orange)

                        Text("100% · Green Tint")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Slider(value: $sliderFull, in: 0...1)
                            .tint(.green)

                        Text("50% · Disabled")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Slider(value: $sliderDisabled, in: 0...1)
                            .disabled(true)
                    }
                }

                ConformanceCard(title: "ProgressView Linear & Circular") {
                    VStack(alignment: .leading, spacing: 14) {
                        ProgressView(value: 0.25, total: 1.0) {
                            Text("Downloading Assets (25%)")
                                .font(.footnote)
                        }
                        .progressViewStyle(.linear)

                        ProgressView(value: 0.68, total: 1.0) {
                            Text("Compiling Shaders (68%)")
                                .font(.footnote)
                        }
                        .progressViewStyle(.linear)
                        .tint(.indigo)

                        ProgressView(value: 1.0, total: 1.0) {
                            Text("Completed (100%)")
                                .font(.footnote)
                        }
                        .progressViewStyle(.linear)
                        .tint(.green)

                        HStack(spacing: 16) {
                            ProgressView("Loading…")
                                .progressViewStyle(.circular)
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(.blue)
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conformance-screen-06-slider-progress")
    }
}

// MARK: - 07 · Picker Variants

struct PickerVariantsScreen: View {
    @State private var segmentedThree: Int = 1
    @State private var segmentedFour: Int = 2
    @State private var menuChoice: String = "Standard"
    @State private var inlineChoice: String = "Celsius (°C)"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("07 · Picker Variants")
                    .font(.title2.bold())

                ConformanceCard(title: "Segmented Picker (3 Segments)") {
                    Picker("View Mode", selection: $segmentedThree) {
                        Text("Day").tag(0)
                        Text("Week").tag(1)
                        Text("Month").tag(2)
                    }
                    .pickerStyle(.segmented)
                }

                ConformanceCard(title: "Segmented Picker (4 Segments)") {
                    Picker("Scale", selection: $segmentedFour) {
                        Text("1x").tag(0)
                        Text("2x").tag(1)
                        Text("3x").tag(2)
                        Text("Auto").tag(3)
                    }
                    .pickerStyle(.segmented)
                }

                ConformanceCard(title: "Menu Picker") {
                    HStack {
                        Text("Map Style")
                            .font(.body)
                        Spacer()
                        Picker("Map Style", selection: $menuChoice) {
                            Text("Standard").tag("Standard")
                            Text("Hybrid").tag("Hybrid")
                            Text("Satellite").tag("Satellite")
                        }
                        .pickerStyle(.menu)
                    }
                }

                ConformanceCard(title: "Inline Picker") {
                    Picker("Temperature Unit", selection: $inlineChoice) {
                        Text("Celsius (°C)").tag("Celsius (°C)")
                        Text("Fahrenheit (°F)").tag("Fahrenheit (°F)")
                        Text("Kelvin (K)").tag("Kelvin (K)")
                    }
                    .pickerStyle(.inline)
                }
            }
            .padding(16)
        }
        .background(Color(.systemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conformance-screen-07-picker-variants")
    }
}
