// Host views of the Isomer module drawn as Apple's own: the same views the
// Isomer module gives an app built against Apple's SwiftUI
// (apple/libraries/swift_ui), so a story is drawn alike either way.

import AVKit
import SwiftUI
import WebKit

/// `WebView(url:)` and `WebView(_ page:)` (host view "webview", its URL the
/// node's value): a WKWebView, as AppleWebView.swift's. A page's view
/// (params `page` "1") numbers its loads (`load`, `html`) and commands
/// (`command`), done here as the other hosts do them, and gets the web
/// view's state back as its value (android's IsomerPageWebView.kt has the
/// whole protocol).
struct TreeWebViewRequest {
    var url: String
    var page: Bool
    var load: String?
    var html: String?
    var command: String?
    /// Whether the web view keeps nothing its page stores.
    var ephemeral = false

    /// The request as a guest may make it: no page from the computer's
    /// files, nor an HTML string's that is taken for one of them.
    func ofGuest() -> TreeWebViewRequest {
        guard URL(string: url)?.scheme?.lowercased() == "file" else { return self }
        var request = self
        request.url = ""
        return request
    }
}

@MainActor
final class TreeWebViewHost: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    var report: (String) -> Void = { _ in }
    /// A page's: the load number done and the command seen (nil until the
    /// first update); a plain view's: the URL it loaded.
    private var load: String?
    private var command: String?
    private var loaded: String?
    private var reporting = false
    private var observations: [NSKeyValueObservation] = []

    init(ephemeral: Bool) {
        let configuration = WKWebViewConfiguration()
        if ephemeral { configuration.websiteDataStore = .nonPersistent() }
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        observations = [
            webView.observe(\.title) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.send(["title": web.title ?? "", "history": self?.history() ?? [:]]) }
            },
            webView.observe(\.estimatedProgress) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.send(["progress": web.estimatedProgress]) }
            },
        ]
    }

    func update(_ request: TreeWebViewRequest) {
        guard request.page else {
            reporting = false
            if !request.url.isEmpty, request.url != loaded, let url = URL(string: request.url) {
                loaded = request.url
                webView.load(URLRequest(url: url))
            }
            return
        }
        reporting = true
        let number = request.load ?? "0"
        if number != load {
            load = number
            if let html = request.html {
                webView.loadHTMLString(html, baseURL: URL(string: request.url))
            } else if !request.url.isEmpty, let url = URL(string: request.url) {
                webView.load(URLRequest(url: url))
            }
        }
        let next = request.command ?? ""
        if next != command {
            let first = command == nil
            command = next
            if !first, let colon = next.firstIndex(of: ":") { perform(String(next[next.index(after: colon)...])) }
        }
    }

    private func perform(_ verb: String) {
        switch verb {
        case "reload": webView.reload()
        case "reloadFromOrigin": webView.reloadFromOrigin()
        case "stop": webView.stopLoading()
        default:
            guard verb.hasPrefix("go:"), let steps = Int(verb.dropFirst(3)), steps != 0 else { return }
            let list = webView.backForwardList
            if let item = list.item(at: steps) { webView.go(to: item) }
        }
    }

    private func send(_ fields: [String: Any]) {
        guard reporting, let data = try? JSONSerialization.data(withJSONObject: fields),
              let text = String(data: data, encoding: .utf8) else { return }
        report(text)
    }

    private func history() -> [String: Any] {
        let list = webView.backForwardList
        let current = list.currentItem.map { [$0] } ?? []
        let items = (list.backList + current + list.forwardList).map {
            ["url": $0.url.absoluteString, "initialURL": $0.initialURL.absoluteString, "title": $0.title ?? ""]
        }
        return ["items": items, "index": current.isEmpty ? -1 : list.backList.count]
    }

    private func url() -> String { webView.url?.absoluteString ?? "" }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        send(["event": "start", "url": url()])
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        send(["event": "redirect", "url": url()])
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        send(["event": "commit", "url": url(), "history": history()])
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        send(["event": "finish", "url": url(), "title": webView.title ?? "", "history": history()])
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        send(["event": "fail", "error": error.localizedDescription])
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        send(["event": "fail", "error": error.localizedDescription])
    }
}

struct TreeWebView: View {
    let request: TreeWebViewRequest
    let report: (String) -> Void
    var body: some View {
        // A WKWebView keeps the data store it is made with, so a view whose
        // `ephemeral` changes gets another.
        TreeNativeWebView(request: request, report: report).id(request.ephemeral)
    }
}

#if os(iOS) || os(tvOS) || os(visionOS)
private struct TreeNativeWebView: UIViewRepresentable {
    let request: TreeWebViewRequest
    let report: (String) -> Void
    func makeCoordinator() -> TreeWebViewHost { TreeWebViewHost(ephemeral: request.ephemeral) }
    func makeUIView(context: Context) -> WKWebView { context.coordinator.webView }
    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.report = report
        context.coordinator.update(request)
    }
}
#elseif os(macOS)
private struct TreeNativeWebView: NSViewRepresentable {
    let request: TreeWebViewRequest
    let report: (String) -> Void
    func makeCoordinator() -> TreeWebViewHost { TreeWebViewHost(ephemeral: request.ephemeral) }
    func makeNSView(context: Context) -> WKWebView { context.coordinator.webView }
    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.report = report
        context.coordinator.update(request)
    }
}
#endif

/// `VideoPlayer(url:)` (host view "video", its URL the node's value): as
/// the Isomer module's on Apple (apple/libraries/swift_ui/IsomerBridge.swift):
/// AVKit's player on iOS, AppKit's AVPlayerView on the Mac (AVKit's SwiftUI
/// player aborts on macOS 27), black without a URL.
struct TreeVideoPlayer: View {
    let url: URL?

    var body: some View {
        if let url {
            #if os(macOS)
            TreeMacPlayerView(url: url)
            #else
            AVKit.VideoPlayer(player: AVPlayer(url: url))
            #endif
        } else {
            Color.black
        }
    }
}

#if os(macOS)
/// AppKit's player view, with its inline controls.
private struct TreeMacPlayerView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = AVPlayer(url: url)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if (view.player?.currentItem?.asset as? AVURLAsset)?.url != url {
            view.player = AVPlayer(url: url)
        }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
    }
}
#endif
