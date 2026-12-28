// `Link` — a control that opens a URL. It is a button, as SwiftUI's draws
// one (its label tinted as a button's is, a row in a Form), whose tap hands
// the URL to the environment's `openURL`: an app's own handler, else the
// host, which opens it the system's way (the browser on Android, the
// system's handler on Apple). On a web page it is an `<a href>` (the node's
// `linkDestination`), so a browser and a search engine see a link: a press
// asks `openURL` as anywhere, and an address on the page's own site then
// opens in the same tab, any other in a new one.

#if canImport(Foundation)
import Foundation

public struct Link<Label: View> {
    let destination: URL
    let label: Label
    @Environment(\.openURL) private var openURL

    public init(destination: URL, @ViewBuilder label: () -> Label) {
        self.destination = destination
        self.label = label()
    }
}

extension Link where Label == Text {
    /// A link whose label is the text of `titleKey`.
    public init(_ titleKey: LocalizedStringKey, destination: URL) {
        self.init(destination: destination) { Text(titleKey) }
    }

    /// A link whose label is `title`, verbatim.
    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, destination: URL) {
        self.init(destination: destination) { Text(title) }
    }
}

extension Link: View {
    public var body: some View {
        let url = destination, open = openURL
        var button = Button(action: { open(url) }) { label }
        button.linkDestination = url.absoluteString
        return button
    }
}
#endif
