// Apple's half of the Isomer module's `WebView` and `WebPage`: a native
// WKWebView, so app code writes `WebView(url:)` and `WebView(_ page:)` on
// every platform. `WebPage` is the subset of WebKit's (iOS 26, macOS 26)
// that the other platforms have, over a WKWebView here (iOS 17, macOS 14:
// it's Observable, so it and `WebView(_ page:)` say so, while `WebView(url:)`
// keeps the module's minimum, iOS 16 and macOS 13);
// an app that imports WebKit too names Isomer's (`Isomer.WebPage`).

import Observation
import SwiftUI
import WebKit

#if os(iOS) || os(tvOS) || os(visionOS)
public struct WebView: UIViewRepresentable {
    let url: URL?
    /// A `WebPage` (iOS 17, macOS 14): held untyped, so `WebView(url:)`
    /// keeps the module's minimum (iOS 16, macOS 13).
    let page: AnyObject?
    /// Keep nothing this view's page stores (cookies, local storage) on
    /// disk: a non-persistent data store, gone when the view is.
    let ephemeral: Bool
    public init(url: URL?, ephemeral: Bool = false) {
        self.url = url
        self.page = nil
        self.ephemeral = ephemeral
    }
    /// The page's contents, loaded and driven through `page`.
    @available(iOS 17.0, macOS 14.0, tvOS 17.0, visionOS 1.0, *)
    public init(_ page: WebPage) {
        self.url = nil
        self.page = page
        self.ephemeral = false
    }
    public func makeUIView(context: Context) -> WKWebView {
        if #available(iOS 17.0, macOS 14.0, tvOS 17.0, visionOS 1.0, *), let page = page as? WebPage {
            return page.webView
        }
        return WebViewSupport.make(ephemeral: ephemeral)
    }
    public func updateUIView(_ webView: WKWebView, context: Context) {
        guard page == nil, let url, webView.url != url else { return }
        webView.load(URLRequest(url: url))
    }
}
#elseif os(macOS)
public struct WebView: NSViewRepresentable {
    let url: URL?
    /// A `WebPage` (iOS 17, macOS 14): held untyped, so `WebView(url:)`
    /// keeps the module's minimum (iOS 16, macOS 13).
    let page: AnyObject?
    /// Keep nothing this view's page stores (cookies, local storage) on
    /// disk: a non-persistent data store, gone when the view is.
    let ephemeral: Bool
    public init(url: URL?, ephemeral: Bool = false) {
        self.url = url
        self.page = nil
        self.ephemeral = ephemeral
    }
    /// The page's contents, loaded and driven through `page`.
    @available(iOS 17.0, macOS 14.0, tvOS 17.0, visionOS 1.0, *)
    public init(_ page: WebPage) {
        self.url = nil
        self.page = page
        self.ephemeral = false
    }
    public func makeNSView(context: Context) -> WKWebView {
        if #available(iOS 17.0, macOS 14.0, tvOS 17.0, visionOS 1.0, *), let page = page as? WebPage {
            return page.webView
        }
        return WebViewSupport.make(ephemeral: ephemeral)
    }
    public func updateNSView(_ webView: WKWebView, context: Context) {
        guard page == nil, let url, webView.url != url else { return }
        webView.load(URLRequest(url: url))
    }
}
#endif

/// Shared across the iOS and macOS `WebView`s: making a plain `WKWebView`,
/// optionally with a non-persistent data store, and clearing what a
/// persistent one kept on disk for a given host. Main-actor: `WKWebView`'s
/// init and `WKWebsiteDataStore` are.
@MainActor
public enum WebViewSupport {
    static func make(ephemeral: Bool) -> WKWebView {
        guard ephemeral else { return WKWebView() }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: configuration)
    }

    /// Removes every kind of website data WebKit's default (on-disk) store
    /// kept for `host`, and only that host. For clearing what earlier,
    /// persistent web views left before a view used an ephemeral store.
    /// `host` is matched as WebKit groups records (by host, e.g. "127.0.0.1"),
    /// so every scheme and port under it goes. Returns once the removal is
    /// done, so a caller can record that it ran only after it succeeded.
    public static func removePersistedData(forHost host: String) async {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let matching = await store.dataRecords(ofTypes: types).filter { $0.displayName == host }
        guard !matching.isEmpty else { return }
        await store.removeData(ofTypes: types, for: matching)
    }
}

/// A web page's content and its navigation, shown by `WebView(_:)`: WebKit's
/// `WebPage` (the subset Isomer has everywhere), over a WKWebView. Observable
/// (Observation), so iOS 17 and macOS 14, where the module's minimum is lower.
@available(iOS 17.0, macOS 14.0, tvOS 17.0, visionOS 1.0, *)
@MainActor
@Observable
public final class WebPage {
    /// The page's settings (none of WebKit's yet).
    public struct Configuration {
        public init() {}
    }

    /// A step of a navigation, as `load` reports it.
    public enum NavigationEvent: Hashable, Sendable {
        case startedProvisionalNavigation
        case receivedServerRedirect
        case committed
        case finished
    }

    /// Why a navigation failed.
    public enum NavigationError: Error, Sendable {
        case failedProvisionalNavigation(any Error)
        case invalidURL
        case pageClosed
        case webContentProcessTerminated
    }

    /// The pages visited, around the current one.
    public struct BackForwardList: Equatable, Sendable {
        public struct Item: Equatable, Identifiable, Sendable {
            public struct ID: Hashable, Sendable {
                let value: Int
            }

            public let id: ID
            public let initialURL: URL
            public let title: String?
            public let url: URL
        }

        public let backList: [Item]
        public let currentItem: Item?
        public let forwardList: [Item]

        init(backList: [Item] = [], currentItem: Item? = nil, forwardList: [Item] = []) {
            self.backList = backList
            self.currentItem = currentItem
            self.forwardList = forwardList
        }

        /// The item `index` steps from the current one (negative back,
        /// positive forward), if there is one.
        public subscript(_ index: Int) -> Item? {
            if index == 0 { return currentItem }
            if index < 0 { return index >= -backList.count ? backList[backList.count + index] : nil }
            return index <= forwardList.count ? forwardList[index - 1] : nil
        }
    }

    public private(set) var url: URL?
    public private(set) var title: String = ""
    public private(set) var isLoading: Bool = false
    public private(set) var estimatedProgress: Double = 0
    public private(set) var backForwardList = BackForwardList()

    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private let configuration: Configuration
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var delegate: NavigationDelegate?
    @ObservationIgnored private var navigation: AsyncThrowingStream<NavigationEvent, any Error>.Continuation?
    /// Each history item's id, by the WKWebView's item (held, so its
    /// identity isn't another's).
    @ObservationIgnored private var itemIDs: [ObjectIdentifier: (item: WKBackForwardListItem, id: Int)] = [:]
    @ObservationIgnored private var nextItemID = 0

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        webView = WKWebView(frame: .zero)
        let delegate = NavigationDelegate()
        delegate.page = self
        self.delegate = delegate
        webView.navigationDelegate = delegate
        observations = [
            webView.observe(\.url) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.url = web.url }
            },
            webView.observe(\.title) { [weak self] web, _ in
                MainActor.assumeIsolated {
                    self?.title = web.title ?? ""
                    self?.updateHistory()
                }
            },
            webView.observe(\.isLoading) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.isLoading = web.isLoading }
            },
            webView.observe(\.estimatedProgress) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.estimatedProgress = web.estimatedProgress }
            },
        ]
    }

    @discardableResult
    public func load(_ request: URLRequest) -> AsyncThrowingStream<NavigationEvent, any Error> {
        let events = begin()
        webView.load(request)
        return events
    }

    @discardableResult
    public func load(_ url: URL?) -> AsyncThrowingStream<NavigationEvent, any Error> {
        guard let url else {
            let events = begin()
            finish(throwing: .invalidURL)
            return events
        }
        return load(URLRequest(url: url))
    }

    @discardableResult
    public func load(html: String, baseURL: URL = URL(string: "about:blank")!) -> AsyncThrowingStream<NavigationEvent, any Error> {
        let events = begin()
        webView.loadHTMLString(html, baseURL: baseURL)
        return events
    }

    @discardableResult
    public func load(_ item: BackForwardList.Item) -> AsyncThrowingStream<NavigationEvent, any Error> {
        let events = begin()
        guard let entry = itemIDs.values.first(where: { $0.id == item.id.value }) else {
            finish(throwing: .invalidURL)
            return events
        }
        webView.go(to: entry.item)
        return events
    }

    @discardableResult
    public func reload(fromOrigin: Bool = false) -> AsyncThrowingStream<NavigationEvent, any Error> {
        let events = begin()
        if fromOrigin { webView.reloadFromOrigin() } else { webView.reload() }
        return events
    }

    public func stopLoading() {
        webView.stopLoading()
    }

    // MARK: The web view's side

    private func begin() -> AsyncThrowingStream<NavigationEvent, any Error> {
        navigation?.finish()
        let (stream, continuation) = AsyncThrowingStream<NavigationEvent, any Error>.makeStream()
        navigation = continuation
        return stream
    }

    private func finish(throwing error: NavigationError? = nil) {
        if let error { navigation?.finish(throwing: error) } else { navigation?.finish() }
        navigation = nil
    }

    fileprivate func navigated(_ event: NavigationEvent) {
        navigation?.yield(event)
        if event == .committed || event == .finished { updateHistory() }
        if event == .finished { finish() }
    }

    fileprivate func failed(_ error: NavigationError) {
        finish(throwing: error)
    }

    private func updateHistory() {
        let list = webView.backForwardList
        func item(_ entry: WKBackForwardListItem) -> BackForwardList.Item {
            let key = ObjectIdentifier(entry)
            let id: Int
            if let known = itemIDs[key] {
                id = known.id
            } else {
                nextItemID += 1
                id = nextItemID
                itemIDs[key] = (entry, id)
            }
            return BackForwardList.Item(
                id: BackForwardList.Item.ID(value: id), initialURL: entry.initialURL,
                title: entry.title.flatMap { $0.isEmpty ? nil : $0 }, url: entry.url)
        }
        let next = BackForwardList(
            backList: list.backList.map(item), currentItem: list.currentItem.map(item),
            forwardList: list.forwardList.map(item))
        // Forget the items the web view no longer has.
        let kept = Set((list.backList + list.forwardList + (list.currentItem.map { [$0] } ?? [])).map(ObjectIdentifier.init))
        itemIDs = itemIDs.filter { kept.contains($0.key) }
        if next != backForwardList { backForwardList = next }
    }
}

/// The WKWebView's navigation, told to its page.
@available(iOS 17.0, macOS 14.0, tvOS 17.0, visionOS 1.0, *)
@MainActor
private final class NavigationDelegate: NSObject, WKNavigationDelegate {
    weak var page: WebPage?

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        page?.navigated(.startedProvisionalNavigation)
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        page?.navigated(.receivedServerRedirect)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        page?.navigated(.committed)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        page?.navigated(.finished)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        page?.failed(.failedProvisionalNavigation(error))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        page?.failed(.failedProvisionalNavigation(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        page?.failed(.webContentProcessTerminated)
    }
}
