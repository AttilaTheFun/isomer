import AppKit
import IsomerTree
import IsomerWire
import SwiftUI
import Testing

/// A guest's button in a style of its own, pressed with the mouse: a real
/// button, held as long as it takes and let go off it, whose style is told
/// of the press when it shows it. (One at a time: each needs its window in
/// front.)
@MainActor @Suite(.serialized)
struct ButtonHostTests {
    /// Where the pointer goes: down, on the button and off it, and up.
    enum Step { case down, on, off, up, upOff, disable }

    @Test(arguments: [
        ([Step.down, .up], ["press=1", "tap=", "press=0"]),
        ([.down, .off, .on, .up], ["press=1", "press=0", "press=1", "tap=", "press=0"]),
        ([.down, .off, .upOff], ["press=1", "press=0"]),
    ])
    func press(_ steps: [Step], _ expected: [String]) async throws {
        let events = try await events(of: steps, params: ["pressable": "1", "press": "press"])
        #expect(events == expected)
    }

    @Test func pressNotShown() async throws {
        let events = try await events(of: [.down, .up], params: ["pressable": "1"])
        #expect(events == ["tap="])
    }

    @Test func disabledButton() async throws {
        let events = try await events(of: [.down, .up], params: ["pressable": "1", "press": "press", "disabled": "1"])
        #expect(events.isEmpty)
    }

    @Test func disabledDuringPress() async throws {
        let events = try await events(of: [.down, .disable, .up], params: ["pressable": "1", "press": "press"])
        #expect(events == ["press=1", "press=0"])
    }

    private final class Log { var events: [String] = [] }

    private func events(of steps: [Step], params: [String: String]) async throws -> [String] {
        var words = Wire_Node()
        words.kind = .text
        words.v = "Go"
        var button = Wire_Node()
        button.kind = .box
        button.tap = "tap"
        button.width = 200
        button.height = 40
        button.ch = [words]
        button.params = params.sorted { $0.key < $1.key }.map { key, value in
            var pair = Wire_KV()
            pair.key = key
            pair.value = value
            return pair
        }
        var op = Wire_PatchOp()
        op.path = ""
        op.node = button
        var patch = Wire_Patch()
        patch.ops = [op]
        let tree = try #require(FlatPatchTree.apply(patch: [UInt8](try patch.serializedData()), to: nil))
        let log = Log()
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: IsomerTreeView(root: tree, send: { log.events.append("\($0)=\($1)") }).frame(width: 200, height: 100))
        // (SwiftUI's buttons are pressed only in a window that is shown.)
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        for step in steps {
            let type: NSEvent.EventType
            switch step {
            case .down: type = .leftMouseDown
            case .on, .off: type = .leftMouseDragged
            case .up, .upOff: type = .leftMouseUp
            case .disable:
                // Keep the pressed view and its label across the guest's update.
                #expect(log.events == ["press=1"])
                var disabled = Wire_KV()
                disabled.key = "disabled"
                disabled.value = "1"
                button.params.append(disabled)
                button.ch = []
                op.node = button
                op.attrsOnly = true
                patch.ops = [op]
                let updated = FlatPatchTree.apply(patch: [UInt8](try patch.serializedData()), to: tree)
                try #require(updated === tree)
                try await Task.sleep(for: .milliseconds(150))
                continue
            }
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 100, y: step == .off || step == .upOff ? 95 : 50), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
            // The style hears of it on a later turn of the main queue.
            try await Task.sleep(for: .milliseconds(150))
        }
        return log.events
    }
}
