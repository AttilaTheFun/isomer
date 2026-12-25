// A toolbar's menu on a host with no menus in its bar: its symbol in the
// bar, its rows' titles in the dialog, which opens at each press and closes
// at each of its buttons. And the other values the runtime keeps for a view
// with no binding for them (a disclosure group's being open, a tab view's
// tab): a host's event that changes one shows it in the next frame, though
// nothing else asks for that frame to build anything.

import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

nonisolated(unsafe) var ownStateCalls: [String] = []

/// Where a toolbar's menu is written.
enum MenuPlace: String, CaseIterable {
    /// In a view of the app's own, which a frame can build again alone,
    /// without the toolbar item around it. First: the runtime keeps a menu's
    /// being open by its place, the same for all three, and one that another
    /// left open would hide that this one never opens.
    case ownView = "a menu in a view of its own"
    case item = "a toolbar item's menu", group = "a toolbar group's menu"
}

struct ToolbarMenuScreen: View {
    let place: MenuPlace

    var body: some View {
        NavigationStack {
            Text("Hello").toolbar {
                switch place {
                case .item: ToolbarItem(placement: .primaryAction) { callMenu() }
                case .group: ToolbarItemGroup(placement: .primaryAction) { callMenu() }
                case .ownView: ToolbarItem(placement: .primaryAction) { CallMenu() }
                }
            }
        }
    }
}

struct CallMenu: View {
    @State private var calling = false

    var body: some View {
        if calling { Text("Calling") } else { callMenu() }
    }
}

@MainActor
func callMenu() -> some View {
    Menu {
        Button("Audio Call", systemImage: "phone") { ownStateCalls.append("audio") }
        Button("Video Call", systemImage: "video") { ownStateCalls.append("video") }
    } label: { Label("Call", systemImage: "phone") }
}

struct WordedMenuScreen: View {
    var body: some View {
        NavigationStack {
            Text("Hello").toolbar {
                ToolbarItem(placement: .primaryAction) { Menu("Sort") { Button("Name") {} } }
                ToolbarItem(placement: .primaryAction) {
                    Menu { Button("New") {} } label: { Image(systemName: "plus") }
                }
            }
        }
    }
}

struct DisclosureScreen: View {
    var body: some View {
        VStack { DisclosureGroup("Details") { Text("Inside") } }
    }
}

struct TabsScreen: View {
    var body: some View {
        TabView {
            Text("First page").tabItem { Text("First") }
            Text("Second page").tabItem { Text("Second") }
        }
    }
}

@MainActor
func checkOwnState(_ mock: MockRenderer) {
    Renderer.bind(levelsRenderer(keeps: false, SentPatches()))
    // As an app's frames are: checked against a whole build, a frame shows
    // that build, and what a frame alone misses isn't seen.
    let verified = Runtime.shared.verifyPartialFrames
    Runtime.shared.verifyPartialFrames = false
    defer {
        Runtime.shared.verifyPartialFrames = verified
        Renderer.bind(mock)
    }
    func start<V: View>(_ view: @escaping () -> V) -> HostFrame {
        Runtime.shared.installRootView(view)
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        settleLevels()
        return HostFrame(Runtime.shared.retainedTree!)
    }
    /// A host's event, and the frames it asks for: nothing else asks for one.
    func after(_ frame: HostFrame, _ id: String?, _ value: String = "") -> HostFrame {
        guard let id else {
            expect(false, "own state: something to press")
            return frame
        }
        Runtime.shared.installTreeHandlers(frame.encoder.handlers)
        Runtime.shared.hostViewEvent(id: id, value: value)
        settleLevels()
        return HostFrame(Runtime.shared.retainedTree!)
    }

    for menu in MenuPlace.allCases {
        let place = menu.rawValue
        ownStateCalls = []
        var frame = start { ToolbarMenuScreen(place: menu) }
        let bar = (frame.hostViews("navbar") + frame.hostViews("navstack")).first
        expect(findParam(frame.root, key: "trailingSymbols") == "phone", "\(place) shows its label's symbol (\(findParam(frame.root, key: "trailingSymbols") ?? "nil"))")
        expect(findParam(frame.root, key: "trailingItems") != "Menu", "\(place) isn't called Menu")
        expect(findParam(frame.root, key: "trailingLabels") == "Call", "\(place) is read by its label's title")
        expect(findParam(frame.root, key: "trailingMenus") == "Audio Call\u{1F}Video Call", "\(place) has its rows' titles (\(findParam(frame.root, key: "trailingMenus") ?? "nil"))")
        // Pressed again and again: it opens each time, and each way out
        // closes it.
        for (row, called) in [("Audio Call", ["audio"]), ("Cancel", ["audio"]), ("Video Call", ["audio", "video"])] {
            expect(!frame.shows("Cancel"), "\(place) is closed before the press for \(row)")
            frame = after(frame, bar?.edit, "trailingItem:0")
            expect(frame.shows("Cancel"), "\(place) opens when pressed, for \(row)")
            expect(frame.shows("Audio Call") && frame.shows("Video Call"), "\(place) opens with its rows' titles, for \(row)")
            frame = after(frame, frame.tapTarget(row))
            expect(!frame.shows("Cancel"), "\(place) closes after \(row)")
            expect(ownStateCalls == called, "\(place): \(row) did its action (\(ownStateCalls))")
        }
    }

    var frame = start { WordedMenuScreen() }
    expect(findParam(frame.root, key: "trailingSymbols") == "\nplus", "a menu's words, and another's symbol (\(findParam(frame.root, key: "trailingSymbols") ?? "nil"))")
    expect(findParam(frame.root, key: "trailingItems")?.hasPrefix("Sort\n") == true, "a worded menu shows its words")

    frame = start { DisclosureScreen() }
    expect(!frame.shows("Inside"), "a disclosure group starts closed")
    frame = after(frame, frame.tapTarget("Details"))
    expect(frame.shows("Inside"), "a disclosure group without a binding opens")
    frame = after(frame, frame.tapTarget("Details"))
    expect(!frame.shows("Inside"), "and closes")

    frame = start { TabsScreen() }
    expect(frame.shows("First page"), "a tab view starts on its first tab")
    frame = after(frame, (frame.hostViews("tabs") + frame.hostViews("tabbar")).first?.edit, "1")
    expect(frame.shows("Second page"), "a tab view without a selection changes its tab")
}
