// The tree of a guest: a wasm bundle, or an app that runs on another
// computer. The tree renderer opens some things by itself, with no command
// from the app: a link in a text, a web view's page, a file's preview. A
// guest's are held to what it may ask (`GuestAccess`); a feature compiled
// into the app names its own files and links as it likes.

import IsomerGuestAccess
import SwiftUI

extension View {
    /// Everything `IsomerTreeView` draws in here is a guest's.
    public func treeOfGuest() -> some View { modifier(GuestTree()) }
}

private struct GuestTree: ViewModifier {
    /// What opens a link outside: the app's own action where it has one.
    @Environment(\.openURL) private var open

    func body(content: Content) -> some View {
        content
            .environment(\.isGuestTree, true)
            .environment(\.openURL, OpenURLAction { url in
                guard let link = GuestAccess.link(url.absoluteString), let allowed = URL(string: link) else { return .discarded }
                open(allowed)
                return .handled
            })
    }
}

private struct IsGuestTree: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Whether the tree drawn here is a guest's (`treeOfGuest`).
    var isGuestTree: Bool {
        get { self[IsGuestTree.self] }
        set { self[IsGuestTree.self] = newValue }
    }
}
