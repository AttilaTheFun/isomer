import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation
// By its real name; under `SwiftUI` where the renderer tests compile this
// file into their binary over the test core (tests/renderer).
#if canImport(IsomerSwiftUICore)
import IsomerSwiftUICore
#else
import SwiftUI
#endif

// A web view: an `<iframe>` on the web and a native `android.webkit.WebView`
// on Android, bridged through the same host-view mechanism as Picker/Menu. On
// Apple the shim provides a `WKWebView`-backed implementation with the same
// API (apple/libraries/swift_ui/AppleWebView.swift).
//
// `WebView(url:)` shows a page and nothing more. `WebView(_ page:)` shows a
// `WebPage`: a strict subset of WebKit's (iOS 26, macOS 26) whose state
// (`url`, `title`, `isLoading`, `estimatedProgress`, `backForwardList`)
// follows what the host reports, and whose `load`, `reload` and
// `stopLoading` the host carries out. What each host can report is in
// docs/web_view.md (an iframe sees a cross-origin page's loads, not its
// title or address).

public struct WebView: PlatformViewRepresentable {
    let urlString: String
    let page: WebPage?
    /// Keep nothing this view's page stores (cookies, local storage) on disk.
    /// On Apple a non-persistent WKWebView data store; on Android a WebView
    /// profile of its own, or, where the device's WebView has none, the app's
    /// one store emptied before and after (EphemeralWebStorage.kt). Not
    /// followed yet on the web and Linux: a page there keeps what it
    /// stores, as in any other web view (docs/web_view.md).
    let ephemeral: Bool
    /// State of its own, which goes when the view does: the runtime ends the
    /// page of a host's own web view with it (`Runtime.embeddedWebViews`).
    /// (By hand: this module has no `SwiftUI` for `@State`'s macro to name.)
    private let _isThere = State(initialValue: true)

    public init(url: URL?, ephemeral: Bool = false) {
        self.urlString = url?.absoluteString ?? ""
        self.page = nil
        self.ephemeral = ephemeral
    }

    public init(urlString: String, ephemeral: Bool = false) {
        self.urlString = urlString
        self.page = nil
        self.ephemeral = ephemeral
    }

    /// The page's contents, loaded and driven through `page`.
    public init(_ page: WebPage) {
        self.urlString = ""
        self.page = page
        self.ephemeral = false
    }

    public var kind: String { "webview" }
    /// The URL travels in `value` (serialized into the host-view spec); a
    /// page's is its last request's, loaded when `load` (in `parameters`)
    /// changes.
    public var value: String { page?._request.url ?? urlString }
    public var parameters: [String: String] {
        var parameters = page?._hostParameters ?? [:]
        if ephemeral { parameters["ephemeral"] = "1" }
        return parameters
    }
    public func onValueChanged(_ value: String) { page?._hostReported(value) }
}

/// A web page's content and its navigation, shown by `WebView(_:)`: WebKit's
/// `WebPage` (a subset of it). Its properties follow the host's reports; a
/// load, a reload or a stop waits for the page's `WebView` to be on screen.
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

    private let configuration: Configuration

    /// The current page's address, from its commit.
    public private(set) var url: URL?
    /// The page's title (`""` until the host knows it).
    public private(set) var title: String = ""
    /// Whether a navigation is under way.
    public private(set) var isLoading: Bool = false
    /// How much of the current navigation has loaded, 0 to 1.
    public private(set) var estimatedProgress: Double = 0
    public private(set) var backForwardList = BackForwardList()

    /// What the page's `WebView` asks its host to load: the request's URL
    /// (or an HTML string's base), numbered so a second load of one URL is
    /// a new one.
    struct _Request: Equatable {
        var number = 0
        var url = ""
        var html: String?
    }

    var _request = _Request()
    /// A one-shot command (reload, stop, a step through the history),
    /// numbered likewise.
    var _command = (number: 0, verb: "")

    @ObservationIgnored private var navigation: AsyncThrowingStream<NavigationEvent, any Error>.Continuation?
    @ObservationIgnored private var nextItemID = 0

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Loads a request (only its URL travels to the host: its method,
    /// headers and body are the default GET's).
    @available(iOS 18, macOS 15, tvOS 18, watchOS 11, visionOS 2, *)
    @discardableResult
    public func load(_ request: URLRequest) -> some AsyncSequence<NavigationEvent, any Error> {
        load(request.url)
    }

    @available(iOS 18, macOS 15, tvOS 18, watchOS 11, visionOS 2, *)
    @discardableResult
    public func load(_ url: URL?) -> some AsyncSequence<NavigationEvent, any Error> {
        let events = begin()
        guard let url else {
            finish(throwing: .invalidURL)
            return events
        }
        _request = _Request(number: _request.number + 1, url: url.absoluteString)
        return events
    }

    @available(iOS 18, macOS 15, tvOS 18, watchOS 11, visionOS 2, *)
    @discardableResult
    public func load(html: String, baseURL: URL = URL(string: "about:blank")!) -> some AsyncSequence<NavigationEvent, any Error> {
        let events = begin()
        _request = _Request(number: _request.number + 1, url: baseURL.absoluteString, html: html)
        return events
    }

    /// Goes to an item of `backForwardList`: back or forward through the
    /// history, as many steps as it is from the current one.
    @available(iOS 18, macOS 15, tvOS 18, watchOS 11, visionOS 2, *)
    @discardableResult
    public func load(_ item: BackForwardList.Item) -> some AsyncSequence<NavigationEvent, any Error> {
        let events = begin()
        let list = backForwardList
        let all = list.backList + (list.currentItem.map { [$0] } ?? []) + list.forwardList
        guard let position = all.firstIndex(where: { $0.id == item.id }) else {
            finish(throwing: .invalidURL)
            return events
        }
        let offset = position - list.backList.count
        if offset == 0 {
            send("reload")
        } else {
            send("go:\(offset)")
        }
        return events
    }

    @available(iOS 18, macOS 15, tvOS 18, watchOS 11, visionOS 2, *)
    @discardableResult
    public func reload(fromOrigin: Bool = false) -> some AsyncSequence<NavigationEvent, any Error> {
        let events = begin()
        send(fromOrigin ? "reloadFromOrigin" : "reload")
        return events
    }

    public func stopLoading() {
        send("stop")
    }

    // MARK: The host's side

    /// The new navigation's events; the one before it ends (as WebKit's
    /// does when another navigation replaces it).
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

    private func send(_ verb: String) {
        _command = (_command.number + 1, verb)
    }

    /// The page's view's parameters: `page` (it reports its state), `load`
    /// (the request's number; `html` an HTML string's, loaded at `value`)
    /// and `command` ("<number>:<verb>": `reload`, `reloadFromOrigin`,
    /// `stop`, `go:<steps>`). A host does what a number it hasn't seen asks,
    /// except a command it finds when it makes its view.
    var _hostParameters: [String: String] {
        var parameters = ["page": "1", "load": "\(_request.number)"]
        if let html = _request.html { parameters["html"] = html }
        if _command.number > 0 { parameters["command"] = "\(_command.number):\(_command.verb)" }
        return parameters
    }

    /// A host's report: a JSON object with any of `url`, `title`, `progress`
    /// (0 to 1), `loading`, `history` (`{"items": [{"url", "initialURL",
    /// "title"}], "index": n}`, the current item's index, -1 for none) and
    /// `event` (`start`, `redirect`, `commit`, `finish`, `fail` with `error`),
    /// the event last.
    func _hostReported(_ report: String) {
        guard let json = parseJSON(report), json.object != nil else { return }
        if let address = json["url"].string {
            let reported = address.isEmpty ? nil : URL(string: address)
            if url != reported { url = reported }
        }
        if let title = json["title"].string, self.title != title { self.title = title }
        if let progress = json["progress"].double, estimatedProgress != progress {
            estimatedProgress = min(max(progress, 0), 1)
        }
        if let loading = json["loading"].bool, isLoading != loading { isLoading = loading }
        if json["history"].object != nil { updateHistory(json["history"]) }
        switch json["event"].string {
        case "start":
            if !isLoading { isLoading = true }
            if estimatedProgress >= 1 { estimatedProgress = 0 }
            navigation?.yield(.startedProvisionalNavigation)
        case "redirect":
            navigation?.yield(.receivedServerRedirect)
        case "commit":
            navigation?.yield(.committed)
        case "finish":
            if isLoading { isLoading = false }
            if estimatedProgress != 1 { estimatedProgress = 1 }
            navigation?.yield(.finished)
            finish()
        case "fail":
            if isLoading { isLoading = false }
            finish(throwing: .failedProvisionalNavigation(WebPageLoadError(description: json["error"].string ?? "")))
        default:
            break
        }
    }

    /// The host's history, its items keeping their ids where they stand
    /// with the same address as before (so an item the app holds still
    /// names its place).
    private func updateHistory(_ history: JSONValue) {
        let old = backForwardList.backList + (backForwardList.currentItem.map { [$0] } ?? []) + backForwardList.forwardList
        var items: [BackForwardList.Item] = []
        for (position, entry) in (history["items"].array ?? []).enumerated() {
            guard let address = entry["url"].string, let url = URL(string: address) else { continue }
            let initialURL = entry["initialURL"].string.flatMap { URL(string: $0) } ?? url
            let title = entry["title"].string.flatMap { $0.isEmpty ? nil : $0 }
            let id: BackForwardList.Item.ID
            if position < old.count, old[position].url == url {
                id = old[position].id
            } else {
                nextItemID += 1
                id = BackForwardList.Item.ID(value: nextItemID)
            }
            items.append(BackForwardList.Item(id: id, initialURL: initialURL, title: title, url: url))
        }
        let index = history["index"].int ?? (items.count - 1)
        let list: BackForwardList
        if index >= 0, index < items.count {
            list = BackForwardList(
                backList: Array(items[..<index]), currentItem: items[index],
                forwardList: Array(items[(index + 1)...]))
        } else {
            list = BackForwardList(backList: items)
        }
        if list != backForwardList { backForwardList = list }
    }
}

/// A navigation's failure as the host described it.
struct WebPageLoadError: Error, CustomStringConvertible {
    let description: String
}
