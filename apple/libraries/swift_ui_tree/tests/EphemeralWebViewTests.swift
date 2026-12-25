import AppKit
import Isomer
@testable import IsomerTree
import SwiftUI
import WebKit
import XCTest

/// `WebView(url:ephemeral:)` chooses the data store its web view is made with,
/// and a view whose `ephemeral` changes, either way, gets a new web view.
@MainActor
final class EphemeralWebViewTests: XCTestCase {
    func testTheIsomerModulesWebView() throws {
        try check { WebView(url: URL(string: "about:blank"), ephemeral: $0) }
    }

    func testTheTreesWebView() throws {
        try check { ephemeral in
            TreeWebView(request: TreeWebViewRequest(url: "about:blank", page: false, ephemeral: ephemeral), report: { _ in })
        }
    }

    private func check(_ view: (Bool) -> some View, line: UInt = #line) throws {
        let host = NSHostingView(rootView: view(false))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        var last: WKWebView?
        for ephemeral in [false, true, false, false, true, true] {
            let same = last?.configuration.websiteDataStore.isPersistent == !ephemeral
            host.rootView = view(ephemeral)
            // SwiftUI puts the old view away and the new one in as it lays out.
            let end = Date(timeIntervalSinceNow: 5)
            while webViews(in: host).count != 1 || (!same && webViews(in: host).first === last), Date() < end {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            }
            let shown = try XCTUnwrap(webViews(in: host).first, "no web view", line: line)
            XCTAssertEqual(webViews(in: host).count, 1, line: line)
            XCTAssertEqual(shown.configuration.websiteDataStore.isPersistent, !ephemeral, line: line)
            XCTAssertEqual(shown === last, same, "a new web view only when `ephemeral` changes", line: line)
            last = shown
        }
    }

    private func webViews(in view: NSView) -> [WKWebView] {
        if let web = view as? WKWebView { return [web] }
        return view.subviews.flatMap(webViews)
    }
}
