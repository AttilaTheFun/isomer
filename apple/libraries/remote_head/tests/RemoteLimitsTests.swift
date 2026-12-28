import Foundation
import IsomerRemoteHead
import IsomerServing
@testable import IsomerTree
import IsomerWire
import SwiftUI
import XCTest

/// An app at the far end of a session, played by the test.
private struct PlayedApp: IsomerConnection {
    let toApp = IsomerPipe<[UInt8]>()
    let toHead = IsomerPipe<[UInt8]>()

    func open(_ method: IsomerMethod, context: IsomerCallContext) async throws -> IsomerCall<[UInt8], [UInt8]> {
        IsomerCall(outbound: toApp.outbound, inbound: toHead.inbound, finish: { toApp.finish() })
    }

    func opens(_ address: String) async throws {
        try await toHead.outbound.write(try Wire_ServerMessage.with { $0.openURL = address }.serializedBytes())
    }
}

/// Takes a click in a window that isn't in front too, where AppKit would only
/// bring the window forward: other apps come forward beside a test.
private final class ClickedView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class RemoteLimitsTests: XCTestCase {
    @MainActor
    func testARemoteAppOpensLinksAndNoFiles() async throws {
        let app = PlayedApp()
        let session = IsomerRemoteSession(connection: app)
        var opened: [String] = []
        let last = expectation(description: "the last link")
        session.onOpenURL = { url in
            opened.append(url.absoluteString)
            if url.host == "last.example" { last.fulfill() }
        }
        session.start(width: 100, height: 100, displayScale: 1, dark: false)
        for address in ["https://example.com/a", "file:///System/Applications/Calculator.app", "/usr/bin/true",
                        "x-apple.systempreferences:", "mailto:a@example.com", "https://last.example/"] {
            try await app.opens(address)
        }
        await fulfillment(of: [last], timeout: 10)
        XCTAssertEqual(opened, ["https://example.com/a", "mailto:a@example.com", "https://last.example/"])
        session.close()
    }

    @MainActor
    func testARemoteAppLearnsNoToken() async throws {
        let app = PlayedApp()
        let session = IsomerRemoteSession(connection: app, environment: [
            "ISO_STORYBOOK_STORY": "text.styles", "ISO_DRIVER_TOKEN": "secret", "PATH": "/bin",
        ])
        session.start(width: 100, height: 100, displayScale: 1, dark: false)
        var messages = app.toApp.inbound.makeAsyncIterator()
        let first = try await messages.next()
        let start = try Wire_ClientMessage(serializedBytes: try XCTUnwrap(first)).start
        XCTAssertEqual(start.environment, ["ISO_STORYBOOK_STORY": "text.styles"])
        session.close()
    }

    /// SwiftUI opens a text's link by itself: clicked, a guest's goes to the
    /// app's own `openURL` only where a guest may open it.
    @MainActor
    func testALinkInAGuestsTextOpensNoFile() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        app.activate(ignoringOtherApps: true)
        /// Deals out the app's events, as its own loop does, until `done`;
        /// false if it isn't within half a minute.
        func runs(until done: () -> Bool) -> Bool {
            let deadline = Date(timeIntervalSinceNow: 30)
            while !done() {
                guard Date() < deadline else { return false }
                let step = Date(timeIntervalSinceNow: 0.02)
                if let event = app.nextEvent(matching: .any, until: step, inMode: .default, dequeue: true) {
                    app.sendEvent(event)
                }
            }
            return true
        }
        let web = "https://below.example/"
        /// What one click on a link to `address` opened. The link below it is
        /// clicked next, and must open: by then the first click was dealt with.
        func clicked(_ address: String, guest: Bool, line: UInt = #line) throws -> [String] {
            var opened: [String] = []
            func link(_ address: String) -> some View {
                var text = AttributedString(String(repeating: "link ", count: 40))
                text.link = URL(string: address)
                return Text(text).frame(width: 200, height: 100)
            }
            let links = VStack(spacing: 0) { link(address); link(web) }
            let root = Group { if guest { links.treeOfGuest() } else { links } }
                .environment(\.openURL, OpenURLAction { opened.append($0.absoluteString); return .handled })
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = ClickedView(rootView: root)
            window.makeKeyAndOrderFront(nil)
            defer { window.close() }
            XCTAssertTrue(runs { window.occlusionState.contains(.visible) }, "the window is on the screen", line: line)
            // Queued, and dealt out as the app's own loop does: a click is
            // followed from its press to its release.
            func click(y: CGFloat) throws {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    app.postEvent(try XCTUnwrap(NSEvent.mouseEvent(
                        with: type, location: CGPoint(x: 60, y: y), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)), atStart: false)
                }
            }
            try click(y: 150)
            try click(y: 50)
            XCTAssertTrue(runs { opened.last == web }, "the click after it reaches its link", line: line)
            return opened
        }
        let file = "file:///System/Applications/Calculator.app"
        XCTAssertEqual(try clicked(file, guest: false), [file, web], "the click reaches the link")
        XCTAssertEqual(try clicked("https://example.com/", guest: true), ["https://example.com/", web])
        XCTAssertEqual(try clicked(file, guest: true), [web])
        XCTAssertEqual(try clicked("x-apple.systempreferences:", guest: true), [web])
    }

    /// What the tree renderer opens with no command from the app.
    @MainActor
    func testAGuestsTreeNamesNoFiles() throws {
        func request(_ url: String, html: String? = nil) -> TreeWebViewRequest {
            TreeWebViewRequest(url: url, page: true, load: "1", html: html, command: nil).ofGuest()
        }
        XCTAssertEqual(request("https://example.com/").url, "https://example.com/")
        XCTAssertEqual(request("file:///etc/hosts").url, "")
        XCTAssertEqual(request("FILE:///etc/hosts").url, "")
        XCTAssertEqual(request("file:///", html: "<p>").html, "<p>")
        XCTAssertEqual(request("file:///", html: "<p>").url, "")

        let picked = try XCTUnwrap(IsomerPickedFiles.store(Data("a".utf8), name: "a.txt"))
        XCTAssertEqual(IsomerPickedFiles.guestURL(picked)?.lastPathComponent, "a.txt")
        for path in ["/etc/hosts", picked + "/../../../../a", IsomerPickedFiles.folder.app + "/../a", ""] {
            XCTAssertNil(IsomerPickedFiles.guestURL(path), path)
        }
        let link = IsomerPickedFiles.folder.host.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        defer { try? FileManager.default.removeItem(at: link) }
        XCTAssertNil(IsomerPickedFiles.guestURL(link.path), "a link out of the folder")
    }
}
