import SwiftUI

/// The SwiftUI screens of OpenPeach's conformance suite, one at a time, as
/// their Swift files are (BUILD.bazel). The page's address names the screen,
/// `?screen=05-toggle-stepper`; without a name it is a list of them.
@main
struct ConformanceScreensApp: App {
    var body: some Scene {
        WindowGroup {
            ConformanceScreensView()
        }
    }
}

struct ConformanceScreen: Identifiable {
    let id: String
    var dark = false
    let view: () -> AnyView

    static let all = [
        ConformanceScreen(id: "01-tabview-liquid-glass") { AnyView(TabViewLiquidGlassScreen()) },
        ConformanceScreen(id: "02-navigation-stack-toolbar") { AnyView(NavigationStackToolbarScreen()) },
        ConformanceScreen(id: "03-list-form-styles") { AnyView(ListFormStylesScreen()) },
        ConformanceScreen(id: "04-buttons-styles-sizes") { AnyView(ButtonsStylesSizesScreen()) },
        ConformanceScreen(id: "05-toggle-stepper") { AnyView(ToggleStepperScreen()) },
        ConformanceScreen(id: "06-slider-progress") { AnyView(SliderProgressScreen()) },
        ConformanceScreen(id: "07-picker-variants") { AnyView(PickerVariantsScreen()) },
        ConformanceScreen(id: "08-sheet-alert-presentations") { AnyView(SheetAlertPresentationsScreen()) },
        ConformanceScreen(id: "09-scrollview-safearea") { AnyView(ScrollViewSafeAreaScreen()) },
        ConformanceScreen(id: "10-liquid-glass-materials", dark: true) { AnyView(LiquidGlassMaterialsScreen()) },
        ConformanceScreen(id: "11-typography-weights-tracking") { AnyView(TypographyWeightsTrackingScreen()) },
        ConformanceScreen(id: "12-cjk-korean-japanese") { AnyView(CJKKoreanJapaneseScreen()) },
        ConformanceScreen(id: "13-sf-symbols-multicolor", dark: true) { AnyView(SFSymbolsMulticolorScreen()) },
    ]
}

struct ConformanceScreensView: View {
    @State private var chosen: String?

    var body: some View {
        Group {
            if let screen = ConformanceScreen.all.first(where: { $0.id == chosen }) {
                screen.view()
                    .preferredColorScheme(screen.dark ? .dark : .light)
            } else {
                List(ConformanceScreen.all) { screen in
                    Button(screen.id) { chosen = screen.id }
                }
            }
        }
        .onOpenURL { url in
            let items = (url.query ?? "").split(separator: "&")
            chosen = items.first { $0.hasPrefix("screen=") }.map { String($0.dropFirst("screen=".count)) }
        }
    }
}
