import IsomerSwiftUI
import IsomerTree
import IsomerWire
import SwiftUI
import Testing

/// A field in the tree is the system's own: a `SecureField` hides its text,
/// and a disabled one shows it and can't be typed into. The checks, for the
/// Mac (FieldHostTests) and the iPhone (the examples' hosted tests).
struct FieldHostCheck: Sendable, CustomTestStringConvertible {
    var testDescription: String
    var params: [String: String]
    var secure = false
    var enabled = true

    static let all = [
        FieldHostCheck(testDescription: "a field", params: [:]),
        FieldHostCheck(testDescription: "a disabled field", params: ["disabled": "1"], enabled: false),
        FieldHostCheck(testDescription: "a plain secure field", params: ["secure": "1", "fieldStyle": "plain"], secure: true),
        FieldHostCheck(testDescription: "a bordered secure field", params: ["secure": "1", "fieldStyle": "roundedBorder"], secure: true),
        FieldHostCheck(testDescription: "a disabled secure field", params: ["secure": "1", "disabled": "1"], secure: true, enabled: false),
    ]

    /// Shows the field in a window of its own and looks at the system's field in it.
    @MainActor
    func run() async throws {
        var node = Wire_Node()
        node.kind = .textField
        node.v = "secret"
        node.placeholder = "Password"
        node.params = params.sorted { $0.key < $1.key }.map { key, value in
            var pair = Wire_KV()
            pair.key = key
            pair.value = value
            return pair
        }
        var op = Wire_PatchOp()
        op.path = ""
        op.node = node
        var patch = Wire_Patch()
        patch.ops = [op]
        let tree = try #require(FlatPatchTree.apply(patch: [UInt8](try patch.serializedData()), to: nil))
        let window = FieldWindow(IsomerTreeView(root: tree, send: { _, _ in }))
        defer { window.close() }
        // SwiftUI makes the field on a later turn of the main queue.
        let clock = ContinuousClock(), end = clock.now + .seconds(10)
        while window.field == nil, clock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        let field = try #require(window.field, "no field")
        #expect(field.secure == secure)
        #expect(field.enabled == enabled)
        #expect(field.text == "secret")
    }
}

#if canImport(AppKit)
import AppKit

@MainActor
private struct FieldWindow {
    private let window: NSWindow

    init(_ view: some View) {
        let frame = NSRect(x: 0, y: 0, width: 300, height: 60)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
    }

    var field: (secure: Bool, enabled: Bool, text: String)? {
        window.contentView?.layoutSubtreeIfNeeded()
        return window.contentView.flatMap(find).map { ($0 is NSSecureTextField, $0.isEnabled, $0.stringValue) }
    }

    func close() { window.close() }

    private func find(_ view: NSView) -> NSTextField? {
        (view as? NSTextField) ?? view.subviews.lazy.compactMap(find).first
    }
}
#else
import UIKit

@MainActor
private struct FieldWindow {
    private let window: UIWindow

    init(_ view: some View) {
        let scene = UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first
        window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
    }

    var field: (secure: Bool, enabled: Bool, text: String)? {
        window.layoutIfNeeded()
        return find(window).map { ($0.isSecureTextEntry, $0.isEnabled, $0.text ?? "") }
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }

    private func find(_ view: UIView) -> UITextField? {
        (view as? UITextField) ?? view.subviews.lazy.compactMap(find).first
    }
}
#endif
