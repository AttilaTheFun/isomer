/// The component conventions used when a renderer draws its own controls.
/// Independent of the graphics API and of other roots in the same process.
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
