import AppKit
@testable import IsomerTree
import IsomerSwiftUI
import SwiftUI
import XCTest

/// A field in the tree is the system's own: a `SecureField` hides its text,
/// and a disabled one shows it and can't be typed into.
@MainActor
final class FieldHostTests: XCTestCase {
    func testAPlainFieldShowsItsText() throws {
        let field = try shown([:])
        XCTAssertFalse(field is NSSecureTextField)
        XCTAssertEqual(field.stringValue, "secret")
        XCTAssertTrue(field.isEnabled)
    }

    func testASecureFieldHidesItsText() throws {
        for style in ["plain", "roundedBorder"] {
            XCTAssertTrue(try shown(["secure": "1", "fieldStyle": style]) is NSSecureTextField, style)
        }
    }

    func testADisabledFieldKeepsItsText() throws {
        let field = try shown(["disabled": "1"])
        XCTAssertEqual(field.stringValue, "secret")
        XCTAssertFalse(field.isEnabled)
        let secure = try shown(["disabled": "1", "secure": "1"])
        XCTAssertTrue(secure is NSSecureTextField)
        XCTAssertFalse(secure.isEnabled)
    }

    private func shown(_ params: [String: String]) throws -> NSTextField {
        var node = Wire_Node()
        node.kind = .textfield
        node.v = "secret"
        node.placeholder = "Password"
        node.params = params.sorted { $0.key < $1.key }.map { key, value in
            var kv = Wire_KV()
            kv.key = key
            kv.value = value
            return kv
        }
        var op = Wire_PatchOp()
        op.path = ""
        op.node = node
        var patch = Wire_Patch()
        patch.ops = [op]
        let tree = try XCTUnwrap(FlatPatchTree.apply(patch: [UInt8](try patch.serializedData()), to: nil))
        let host = NSHostingView(rootView: IsomerTreeView(root: tree, send: { _, _ in }))
        host.frame = NSRect(x: 0, y: 0, width: 300, height: 60)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        let end = Date(timeIntervalSinceNow: 5)
        while fields(in: host).isEmpty, Date() < end {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        return try XCTUnwrap(fields(in: host).first, "no field")
    }

    private func fields(in view: NSView) -> [NSTextField] {
        if let field = view as? NSTextField { return [field] }
        return view.subviews.flatMap(fields)
    }
}
