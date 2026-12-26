/// The component conventions used when a renderer draws its own controls.
/// Each root chooses its control style independently of the graphics API.
/// Android text metrics, rasterization and surface insets still follow the
/// process-wide ISO_COMPONENT_STYLE setting, even with an explicit root style.
public enum ComponentStyle: String, CaseIterable, Sendable {
    case swiftUI
    case jetpackCompose

    public static var platformDefault: Self {
        #if os(Android)
        .jetpackCompose
        #else
        .swiftUI
        #endif
    }
}
