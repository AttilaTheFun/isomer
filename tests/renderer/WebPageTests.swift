// WebPage (the Isomer module's, shared/swift_ui_extensions/WebView.swift):
// what its WebView asks of the host, and its state following the host's
// reports.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

struct WebPageScreen: View {
    let page: WebPage

    var body: some View {
        VStack {
            Text(page.isLoading ? "Loading" : "Idle")
            Text("Title: \(page.title)")
            Text("Back: \(page.backForwardList.backList.count)")
            WebView(page)
        }
    }
}

/// The events a navigation's sequence gives, once it ends.
@MainActor
final class NavigationLog {
    var events: [WebPage.NavigationEvent] = []
    var ended = false
    var failed = false

    init<S: AsyncSequence>(_ sequence: S) where S.Element == WebPage.NavigationEvent {
        Task { @MainActor in
            do {
                for try await event in sequence { self.events.append(event) }
            } catch {
                self.failed = true
            }
            self.ended = true
        }
    }
}

/// Where Isomer draws the window, a WebView is the host's own browser if it
/// has one, else a card that opens the page.
@MainActor
private func checkDrawnWebView(_ previous: MockRenderer) {
    let drawing = LayingOutMockRenderer()
    Renderer.bind(drawing)
    defer { Renderer.bind(previous) }
    for embeds in [true, false] {
        let host = StubHost()
        host.embedsWebViews = embeds
        Runtime.shared.installRootView { VStack { WebView(url: URL(string: "https://example.org/")) }.id(embeds) }
        Runtime.shared.start(host: host, width: 390, height: 844)
        var count = 0
        while Runtime.shared.wantsFrame && count < 40 { Runtime.shared.renderFrame(); count += 1 }
        guard let tree = drawing.lastTree else { return expect(false, "a WebView renders") }
        expect(HostFrame(tree).shows("Open page") == !embeds, "a card only where the host has no browser")
        Runtime.shared.drawTree(root: tree)
        expect(host.webViews == (embeds ? ["https://example.org/ 390x844"] : []), "the host's browser and its place: \(host.webViews)")
    }
}

private enum Shown { case page, otherText, sheet, pushed }
nonisolated(unsafe) private var webShown = Shown.page

private struct WebHolder: View {
    var body: some View {
        NavigationStack(path: Binding(get: { webShown == .pushed ? [1] : [] }, set: { _ in })) {
            VStack {
                if webShown == .otherText { Text("No page") } else { WebView(url: URL(string: "https://example.org/")) }
            }
            .sheet(isPresented: Binding(get: { webShown == .sheet }, set: { _ in })) {
                WebView(url: URL(string: "https://example.net/"))
            }
            .navigationDestination(for: Int.self) { _ in Text("Pushed") }
        }
    }
}

private struct WebTabs: View {
    var body: some View {
        TabView(selection: Binding(get: { webShown == .page ? 0 : 1 }, set: { _ in })) {
            WebView(url: URL(string: "https://example.org/")).tabItem { Text("Page") }.tag(0)
            Text("Other").tabItem { Text("Other") }.tag(1)
        }
    }
}

/// A host's own web view ends when its view is gone, not when it is only out
/// of sight: behind a sheet, or a screen pushed over it.
@MainActor
private func checkWebViewsEnd(_ previous: MockRenderer) {
    let drawing = LayingOutMockRenderer(), host = StubHost()
    host.embedsWebViews = true
    Renderer.bind(drawing)
    defer { Renderer.bind(previous) }
    func show(_ shown: Shown) -> (synced: Set<String>, ended: Int) {
        webShown = shown
        Runtime.shared.setNeedsRender()
        host.webViews = []
        host.endedWebViews = []
        // (The host's clock moves on, for the sheet's and the push's animations.)
        for _ in 0..<40 {
            Runtime.shared.renderFrame()
            host.webViews = []
            Runtime.shared.drawTree(root: drawing.lastTree!)
            stubHostNow += 0.05
        }
        return (Set(host.webViews.map { String($0.split(separator: " ")[0]) }), host.endedWebViews.count)
    }
    webShown = .page
    Runtime.shared.installRootView { WebHolder() }
    Runtime.shared.start(host: host, width: 390, height: 844)
    let page = "https://example.org/", inSheet = "https://example.net/"
    expect(show(.page) == ([page], 0), "the page shows")
    expect(show(.sheet) == ([inSheet], 0), "a sheet's page shows alone, the one behind it goes on")
    expect(show(.page) == ([page], 1), "the sheet closed, its page ends")
    expect(show(.pushed) == ([], 0), "a page under a pushed screen goes on")
    expect(show(.page) == ([page], 0), "and shows again")
    expect(show(.otherText) == ([], 1), "a web view that is gone ends")
    expect(show(.page) == ([page], 0), "one put back is new")

    // Another tab, and back.
    Runtime.shared.installRootView { WebTabs() }
    Runtime.shared.start(host: host, width: 390, height: 844)
    expect(show(.page) == ([page], 0), "a tab's page shows")
    expect(show(.otherText) == ([], 0), "a page in a tab not shown goes on")
    expect(show(.page) == ([page], 0), "and shows again")
}

@MainActor
func checkWebPage(_ mock: MockRenderer) {
    checkWebViewsEnd(mock)
    checkDrawnWebView(mock)
    let settle = { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    let page = WebPage()
    Runtime.shared.installRootView { WebPageScreen(page: page) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    var frame = HostFrame(mock.lastTree!)
    var web = frame.hostViews("webview").first
    expect(web != nil, "WebView(page) is a webview host view")
    expect(web?.growW == true && web?.growH == true, "a web view takes the space it is offered, both ways")
    expect(web.flatMap { param($0, "page") } == "1" && web.flatMap { param($0, "load") } == "0",
           "a page's view asks for its reports and has loaded nothing")
    expect(web?.v ?? "" == "" && web.flatMap { param($0, "command") } == nil, "no URL and no command yet")

    // A load: the host is asked for the URL, numbered.
    let first = NavigationLog(page.load(URLRequest(url: URL(string: "https://example.com/a")!)))
    Runtime.shared.renderFrame()
    frame = HostFrame(mock.lastTree!)
    web = frame.hostViews("webview").first
    expect(web?.v == "https://example.com/a" && web.flatMap { param($0, "load") } == "1",
           "load(_:) asks the host for the request's URL (got \(web?.v ?? "nil"), \(web.flatMap { param($0, "load") } ?? "nil"))")

    // The host reports the navigation.
    frame.send(web?.edit, #"{"event":"start","url":""}"#)
    frame = HostFrame(mock.lastTree!)
    expect(page.isLoading && frame.shows("Loading"), "a start makes the page loading, and its view draws again")
    frame.send(frame.hostViews("webview").first?.edit, #"{"progress":0.5}"#)
    expect(page.estimatedProgress == 0.5, "progress follows the host (got \(page.estimatedProgress))")
    frame = HostFrame(mock.lastTree!)
    frame.send(frame.hostViews("webview").first?.edit, #"{"event":"commit","url":"https://example.com/a"}"#)
    expect(page.url == URL(string: "https://example.com/a"), "a commit sets the URL (got \(String(describing: page.url)))")
    frame = HostFrame(mock.lastTree!)
    frame.send(frame.hostViews("webview").first?.edit, #"{"title":"Page A"}"#)
    frame = HostFrame(mock.lastTree!)
    expect(page.title == "Page A" && frame.shows("Title: Page A"), "the title follows the host")
    frame.send(frame.hostViews("webview").first?.edit,
               #"{"event":"finish","url":"https://example.com/a","history":{"items":[{"url":"https://example.com/a","title":"Page A"}],"index":0}}"#)
    frame = HostFrame(mock.lastTree!)
    expect(!page.isLoading && page.estimatedProgress == 1 && frame.shows("Idle"), "a finish ends the loading")
    expect(page.backForwardList.currentItem?.url == URL(string: "https://example.com/a")
           && page.backForwardList.currentItem?.title == "Page A" && page.backForwardList.backList.isEmpty,
           "the history's current item is the page")
    let idA = page.backForwardList.currentItem?.id
    settle()
    expect(first.ended && !first.failed && first.events == [.startedProvisionalNavigation, .committed, .finished],
           "load's sequence gives the navigation's events and ends (got \(first.events), ended \(first.ended))")

    // A link the person follows in the page: the host's history grows.
    frame.send(frame.hostViews("webview").first?.edit, #"{"event":"start","url":"https://example.com/b"}"#)
    frame = HostFrame(mock.lastTree!)
    frame.send(frame.hostViews("webview").first?.edit,
               #"{"event":"finish","url":"https://example.com/b","title":"Page B","history":{"items":[{"url":"https://example.com/a","title":"Page A"},{"url":"https://example.com/b","title":"Page B"}],"index":1}}"#)
    frame = HostFrame(mock.lastTree!)
    let list = page.backForwardList
    expect(list.backList.map(\.url) == [URL(string: "https://example.com/a")!] && list.currentItem?.title == "Page B"
           && list.forwardList.isEmpty && frame.shows("Back: 1"), "a page followed in the view goes onto the history")
    expect(list[-1]?.url == URL(string: "https://example.com/a") && list[0] == list.currentItem && list[1] == nil,
           "the list's subscript counts from the current item")
    expect(idA != nil && list.backList.first?.id == idA, "an item keeps its id where it stands")

    // Going back: a step through the host's history, numbered.
    let back = NavigationLog(page.load(list.backList[0]))
    Runtime.shared.renderFrame()
    frame = HostFrame(mock.lastTree!)
    web = frame.hostViews("webview").first
    expect(web.flatMap { param($0, "command") } == "1:go:-1", "load(item) asks the host to go back one (got \(web.flatMap { param($0, "command") } ?? "nil"))")
    expect(web.flatMap { param($0, "load") } == "1", "going back is not a new load")
    frame.send(web?.edit, #"{"event":"start"}"#)
    frame = HostFrame(mock.lastTree!)
    frame.send(frame.hostViews("webview").first?.edit,
               #"{"event":"finish","url":"https://example.com/a","title":"Page A","history":{"items":[{"url":"https://example.com/a","title":"Page A"},{"url":"https://example.com/b","title":"Page B"}],"index":0}}"#)
    expect(page.backForwardList.backList.isEmpty && page.backForwardList.forwardList.map(\.title) == ["Page B"]
           && page.url == URL(string: "https://example.com/a") && page.title == "Page A",
           "back again: page B is forward, A current")
    expect(page.backForwardList.currentItem?.id == list.backList[0].id, "the item gone back to keeps its id")
    settle()
    expect(back.ended && back.events.last == .finished, "the step's sequence ends at its finish (got \(back.events))")

    // Reload and stop: commands, each numbered anew.
    page.reload()
    Runtime.shared.renderFrame()
    frame = HostFrame(mock.lastTree!)
    expect(frame.hostViews("webview").first.flatMap { param($0, "command") } == "2:reload", "reload() is a command")
    page.stopLoading()
    page.stopLoading()
    Runtime.shared.renderFrame()
    frame = HostFrame(mock.lastTree!)
    expect(frame.hostViews("webview").first.flatMap { param($0, "command") } == "4:stop", "each stop is a new command")

    // HTML: the string in the parameters, the base URL the value.
    page.load(html: "<h1>Hi</h1>", baseURL: URL(string: "https://example.com/")!)
    Runtime.shared.renderFrame()
    frame = HostFrame(mock.lastTree!)
    web = frame.hostViews("webview").first
    expect(web.flatMap { param($0, "html") } == "<h1>Hi</h1>" && web?.v == "https://example.com/"
           && web.flatMap { param($0, "load") } == "2", "load(html:baseURL:) sends the HTML at its base")

    // A failure ends the navigation's sequence with an error.
    let failing = NavigationLog(page.load(URL(string: "https://example.com/missing")))
    Runtime.shared.renderFrame()
    frame = HostFrame(mock.lastTree!)
    frame.send(frame.hostViews("webview").first?.edit, #"{"event":"start"}"#)
    frame = HostFrame(mock.lastTree!)
    frame.send(frame.hostViews("webview").first?.edit, #"{"event":"fail","error":"net::ERR_NAME_NOT_RESOLVED"}"#)
    settle()
    expect(!page.isLoading && failing.ended && failing.failed, "a failed load stops loading and its sequence throws")
    let invalid = NavigationLog(page.load(nil as URL?))
    settle()
    expect(invalid.ended && invalid.failed, "loading no URL throws at once")

    // WebView(url:) is as it was: the URL, no page parameters.
    Runtime.shared.installRootView { WebView(url: URL(string: "https://example.com/plain")) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    frame = HostFrame(mock.lastTree!)
    web = frame.hostViews("webview").first
    expect(web?.v == "https://example.com/plain" && web.flatMap { param($0, "page") } == nil,
           "WebView(url:) sends only its URL")
    expect(web.flatMap { param($0, "ephemeral") } == nil, "a plain WebView(url:) is not marked ephemeral")

    // WebView(url:ephemeral:) marks its view so the host keeps nothing it
    // stores on disk (Apple honors it with a non-persistent WKWebView store).
    Runtime.shared.installRootView { WebView(url: URL(string: "http://127.0.0.1/"), ephemeral: true) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    frame = HostFrame(mock.lastTree!)
    expect(frame.hostViews("webview").first.flatMap { param($0, "ephemeral") } == "1",
           "WebView(url:ephemeral:true) marks its view ephemeral")
}
