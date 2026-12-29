import SwiftUI

// MARK: - 08 · Sheet & Alert Presentations

struct SheetAlertPresentationsScreen: View {
    @State private var isSheetPresented: Bool = true

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.14, green: 0.25, blue: 0.45), Color(red: 0.24, green: 0.42, blue: 0.66)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 14) {
                Text("08 · Sheet & Alert Presentations")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                Text("Underlying parent view dimmed behind a medium-detent iOS 27.2 sheet.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
            }
            .padding(20)
        }
        .sheet(isPresented: $isSheetPresented) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Presentation Details")
                        .font(.headline)
                    Spacer()
                    Button("Done", action: {})
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }

                Text("Medium detent sheet with continuous squircle corners, drag indicator, and structured action buttons.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                VStack(spacing: 10) {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("Detent: .medium")
                            .font(.body)
                        Spacer()
                    }
                    Divider()
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("Alert & Confirmation Dialog Ready")
                            .font(.body)
                        Spacer()
                    }
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )

                HStack(spacing: 12) {
                    Button("Cancel", role: .cancel, action: {})
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                    Button("Confirm", action: {})
                        .buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity)
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conformance-screen-08-sheet-alert-presentations")
    }
}

// MARK: - 09 · ScrollView & SafeArea Insets

struct ScrollViewSafeAreaScreen: View {
    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.94, green: 0.96, blue: 1.0), Color(red: 0.88, green: 0.93, blue: 0.99)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Measured GeometryProxy.safeAreaInsets")
                                .font(.headline)
                            HStack(spacing: 16) {
                                Text("top: \(Int(proxy.safeAreaInsets.top.rounded()))")
                                Text("bottom: \(Int(proxy.safeAreaInsets.bottom.rounded()))")
                                Text("leading: \(Int(proxy.safeAreaInsets.leading.rounded()))")
                                Text("trailing: \(Int(proxy.safeAreaInsets.trailing.rounded()))")
                            }
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color(.systemBackground))
                        )

                        ForEach(1...8, id: \.self) { row in
                            HStack {
                                Circle()
                                    .fill(Color.blue.opacity(0.18))
                                    .frame(width: 34, height: 34)
                                    .overlay {
                                        Text("\(row)")
                                            .font(.subheadline.bold().monospacedDigit())
                                            .foregroundStyle(.blue)
                                    }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Scrollable Row \(row)")
                                        .font(.body.weight(.medium))
                                    Text("Positioned cleanly between top and bottom safeAreaInset bars")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color(.systemBackground))
                            )
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .safeAreaInset(edge: .top) {
                    HStack {
                        Text("09 · ScrollView & SafeArea")
                            .font(.headline)
                        Spacer()
                        Text("Pinned Top")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.blue)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.bar)
                }
                .safeAreaInset(edge: .bottom) {
                    HStack {
                        Text("Pinned Bottom Safe Area Bar")
                            .font(.footnote.weight(.medium))
                        Spacer()
                        Text("Inset Active")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(.bar)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conformance-screen-09-scrollview-safearea")
    }
}

// MARK: - 10 · Liquid Glass & Materials

struct LiquidGlassMaterialsScreen: View {
    var body: some View {
        ZStack {
            // Vivid geometric backdrop so backdrop blur, tint, and specular rim are clearly measurable
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.14, blue: 0.36),
                    Color(red: 0.36, green: 0.15, blue: 0.56),
                    Color(red: 0.85, green: 0.32, blue: 0.28),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            Circle()
                .fill(Color.cyan.opacity(0.65))
                .frame(width: 240, height: 240)
                .offset(x: -100, y: -220)

            Circle()
                .fill(Color.yellow.opacity(0.55))
                .frame(width: 220, height: 220)
                .offset(x: 110, y: 60)

            Circle()
                .fill(Color.pink.opacity(0.55))
                .frame(width: 200, height: 200)
                .offset(x: -80, y: 260)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("10 · Liquid Glass & Materials")
                        .font(.title2.bold())
                        .foregroundStyle(.white)

                    GlassEffectContainer(spacing: 12) {
                        VStack(spacing: 12) {
                            HStack {
                                Image(systemName: "sparkles")
                                    .font(.title2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Glass .regular")
                                        .font(.headline)
                                    Text("iOS 26+ Liquid Glass surface")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(16)
                            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                            HStack(spacing: 12) {
                                Label("Clear Pill", systemImage: "drop.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                    .glassEffect(.clear, in: Capsule())

                                Label("Tinted Blue", systemImage: "cloud.rain.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                    .glassEffect(.regular.tint(.blue), in: Capsule())
                            }
                        }
                    }

                    VStack(spacing: 10) {
                        materialRow("ultraThinMaterial", material: .ultraThinMaterial)
                        materialRow("thinMaterial", material: .thinMaterial)
                        materialRow("regularMaterial", material: .regularMaterial)
                        materialRow("thickMaterial", material: .thickMaterial)
                        materialRow("ultraThickMaterial", material: .ultraThickMaterial)
                    }
                }
                .padding(16)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conformance-screen-10-liquid-glass-materials")
    }

    private func materialRow(_ name: String, material: Material) -> some View {
        HStack {
            Text(name)
                .font(.subheadline.weight(.semibold))
            Spacer()
            Text("Backdrop Blur")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(material, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - 11 · Typography Weights & Tracking

struct TypographyWeightsTrackingScreen: View {
    private let weights: [(name: String, weight: Font.Weight)] = [
        ("UltraLight", .ultraLight),
        ("Thin", .thin),
        ("Light", .light),
        ("Regular", .regular),
        ("Medium", .medium),
        ("Semibold", .semibold),
        ("Bold", .bold),
        ("Heavy", .heavy),
        ("Black", .black),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("11 · Typography & Tracking")
                    .font(.title2.bold())

                VStack(alignment: .leading, spacing: 6) {
                    Text("All 9 System Font Weights (18pt)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(weights, id: \.name) { item in
                        HStack {
                            Text(item.name)
                                .font(.system(size: 18, weight: item.weight))
                            Spacer()
                            Text("AaBbCc 0123456789")
                                .font(.system(size: 16, weight: item.weight))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text("Optical Size & Tracking")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("Display 40pt")
                        .font(.system(size: 40, weight: .light))
                    Text("Tight Tracking (-0.5pt) — OpenPeach CoreText")
                        .font(.system(size: 15, weight: .regular))
                        .tracking(-0.5)
                    Text("Default Tracking (0.0pt) — OpenPeach CoreText")
                        .font(.system(size: 15, weight: .regular))
                    Text("Wide Tracking (+1.5pt) — OpenPeach CoreText")
                        .font(.system(size: 15, weight: .regular))
                        .tracking(1.5)
                    Text("Monospaced Digits: 09:41 · 123,456.78")
                        .font(.system(size: 16, weight: .medium))
                        .monospacedDigit()
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )

                VStack(alignment: .leading, spacing: 6) {
                    Text("Multi-Run Styled Text")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    (
                        Text("Bold Lead ")
                            .font(.system(size: 16, weight: .bold))
                        + Text("Accent Blue ")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.blue)
                        + Text("and subtle secondary caption.")
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(.secondary)
                    )
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
            }
            .padding(16)
        }
        .background(Color(.systemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conformance-screen-11-typography-weights-tracking")
    }
}

// MARK: - 12 · CJK Korean & Japanese Typography

struct CJKKoreanJapaneseScreen: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("12 · CJK Korean & Japanese")
                    .font(.title2.bold())

                VStack(alignment: .leading, spacing: 8) {
                    Text("한국어 (Korean · Hangul)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("서울특별시 성동구")
                        .font(.system(size: 26, weight: .bold))
                    Text("오늘의 날씨와 미세먼지 예보를 확인하세요. 오후에는 맑고 선선한 바람이 불겠습니다.")
                        .font(.system(size: 15, weight: .regular))
                    HStack(spacing: 12) {
                        Text("가나다 Regular")
                            .font(.system(size: 14, weight: .regular))
                        Text("가나다 Medium")
                            .font(.system(size: 14, weight: .medium))
                        Text("가나다 Bold")
                            .font(.system(size: 14, weight: .bold))
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text("日本語 (Japanese · Kanji / Kana)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("東京都千代田区")
                        .font(.system(size: 26, weight: .bold))
                    Text("現在地 · 雨 · 降水確率 80% · 最高9° / 最低4°。夕方にかけて傘が必要です。")
                        .font(.system(size: 15, weight: .regular))
                    HStack(spacing: 12) {
                        Text("あいう Regular")
                            .font(.system(size: 14, weight: .regular))
                        Text("アイウ Semibold")
                            .font(.system(size: 14, weight: .semibold))
                        Text("漢字 Bold")
                            .font(.system(size: 14, weight: .bold))
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )

                VStack(alignment: .leading, spacing: 6) {
                    Text("Mixed CJK + Latin + Tabular Numerals")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("Seoul 성동구 09:41 · Tokyo 千代田区 09:41 · 6°C / 24°C")
                        .font(.system(size: 15, weight: .medium))
                        .monospacedDigit()
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
            }
            .padding(16)
        }
        .background(Color(.systemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conformance-screen-12-cjk-korean-japanese")
    }
}

// MARK: - 13 · SF Symbols Multicolor & Rendering Modes

struct SFSymbolsMulticolorScreen: View {
    private let weatherSymbols: [String] = [
        "sun.max.fill",
        "cloud.sun.fill",
        "cloud.rain.fill",
        "cloud.bolt.rain.fill",
        "cloud.snow.fill",
        "wind",
        "thermometer.sun.fill",
        "drop.fill",
    ]

    private let systemSymbols: [String] = [
        "location.fill",
        "chevron.up.chevron.down",
        "bell.badge.fill",
        "checkmark.circle.fill",
        "exclamationmark.triangle.fill",
        "heart.fill",
        "star.fill",
        "gearshape.fill",
    ]

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("13 · SF Symbols Modes")
                    .font(.title2.bold())
                    .foregroundStyle(.white)

                symbolSection(title: "Multicolor (Weather)") {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(weatherSymbols, id: \.self) { name in
                            VStack(spacing: 6) {
                                Image(systemName: name)
                                    .symbolRenderingMode(.multicolor)
                                    .font(.system(size: 28))
                                    .frame(height: 34)
                                Text(name)
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }

                symbolSection(title: "Multicolor (System & Controls)") {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(systemSymbols, id: \.self) { name in
                            VStack(spacing: 6) {
                                Image(systemName: name)
                                    .symbolRenderingMode(.multicolor)
                                    .font(.system(size: 28))
                                    .frame(height: 34)
                                Text(name)
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }

                symbolSection(title: "Hierarchical vs Palette vs Monochrome") {
                    HStack(spacing: 20) {
                        VStack(spacing: 6) {
                            Image(systemName: "cloud.sun.rain.fill")
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(.cyan)
                                .font(.system(size: 30))
                            Text("Hierarchical")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        VStack(spacing: 6) {
                            Image(systemName: "cloud.rain.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .cyan)
                                .font(.system(size: 30))
                            Text("Palette")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        VStack(spacing: 6) {
                            Image(systemName: "cloud.rain.fill")
                                .symbolRenderingMode(.monochrome)
                                .foregroundStyle(.white)
                                .font(.system(size: 30))
                            Text("Monochrome")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(16)
        }
        .background(Color(red: 0.08, green: 0.10, blue: 0.15).ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conformance-screen-13-sf-symbols-multicolor")
    }

    private func symbolSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(0.08))
        )
    }
}
