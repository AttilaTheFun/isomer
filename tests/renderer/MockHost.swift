// The MockRenderer + stub services host, in a Foundation-free file so the
// core's CG stand-ins (CGSize/CGRect) resolve unambiguously (see
// tests/snapshot/RecordingHost.swift for the same split).

import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

/// Records every tree the runtime hands over — the test double any consumer
/// could write against the public `TreeRenderer` API.
final class MockRenderer: TreeRenderer {
    private(set) var renderCount = 0
    private(set) var lastTree: RenderNode?
    /// Whether it takes a lazy List's rows off screen as spans, as the
    /// Compose and web hosts do (read when bound).
    var rowSpans = false
    var rendersRowSpans: Bool { rowSpans }
    /// Whether it keeps a stack's levels under the top alive, as the
    /// Compose and web hosts will (read when bound).
    var navigationLevels = false
    var keepsNavigationLevels: Bool { navigationLevels }

    func render(tree: RenderNode) {
        renderCount += 1
        lastTree = tree
    }
}

/// A do-nothing services host: enough for build + serialize (no layout).
final class StubHost: HostBridge {
    var caretPositions: HostCaretPositions?
    /// Linux's window has no text field to show: false there.
    var showsTextInput = true
    var hearsKeys = false
    /// Linux's window embeds WebKitGTK: true there.
    var embedsWebViews = false
    var webViews: [String] = [], endedWebViews: [String] = []
    func endWebView(id: String) { endedWebViews.append(id) }
    func syncWebView(id: String, url: String, frame: CGRect) { webViews.append("\(url) \(Int(frame.width))x\(Int(frame.height))") }
    var textHeight: ((String, Double) -> Double)?
    func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize {
        CGSize(width: fontSize * 0.6 * Double(text.count), height: textHeight?(text, fontSize) ?? fontSize * 1.3)
    }
    func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus { .ready(imageSize) }
    var imageSize = CGSize(width: 1, height: 1)
    /// The host's settings, by `hostValue`'s keys.
    var values: [String: String] = [:]
    func hostValue(_ key: String) -> String? { values[key] }
    func beginFrame(width: Double, height: Double) { drawing = true }
    var darkWindowBackground: HostColor?
    var onRect: ((CGRect, HostColor) -> Void)?
    var onPanelLeft: ((Double) -> Void)?
    var onFilledPath: (([[CGPoint]]) -> Void)?
    func drawPath(_ subpaths: [[CGPoint]], closed: [Bool], fill: HostColor?, stroke: HostColor?, lineWidth: Double) {
        if fill != nil { onFilledPath?(subpaths) }
    }
    func fillRect(_ rect: CGRect, cornerRadius: Double, color: HostColor) {
        onRect?(rect, color)
        if cornerRadius == 20 { onPanelLeft?(Double(rect.minX)) }
    }
    func strokeRect(_ rect: CGRect, cornerRadius: Double, lineWidth: Double, color: HostColor) {}
    var onGradient: ((CGRect) -> Void)?
    func fillGradient(_ rect: CGRect, cornerRadius: Double, gradientJSON: String) { onGradient?(rect) }
    var onCast: ((CGRect, Double) -> Void)?
    func drawShadow(_ rect: CGRect, cornerRadius: Double, color: HostColor, radius: Double, x: Double, y: Double) {
        onCast?(rect, cornerRadius)
    }
    var onTextCenter: ((String, Double, Double) -> Void)?
    var onVisibleText: ((String) -> Void)?
    var onTextColors: ((String, [HostTextColor]) -> Void)?
    var onTextDesign: ((String, String?) -> Void)?
    var onInk: ((String, Int, HostColor) -> Void)?
    func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, family: String?,
                  design: String?, color: HostColor, colors: [HostTextColor]) {
        onTextColors?(text, colors)
        onTextDesign?(text, design)
        drawText(text, in: rect, fontSize: fontSize, weight: weight, color: color)
    }
    func drawText(_ text: String, in rect: CGRect, fontSize: Double, weight: Int, color: HostColor) {
        if rect.width > 0 && rect.height > 0 {
            onInk?(text, weight, color)
            onVisibleText?(text)
            onTextCenter?(text, Double(rect.midX), Double(rect.midY))
        }
    }
    var onImageClip: ((CGRect) -> Void)?
    var onImagePlace: ((String, CGRect, CGRect) -> Void)?
    var onImage: ((String) -> Void)?
    func drawImage(_ source: String, isRemote: Bool, in dest: CGRect, clip: CGRect, cornerRadius: Double, opacity: Double) {
        onImageClip?(clip)
        onImagePlace?(source, dest, clip)
        onImage?(source)
    }
    var onClip: ((CGRect) -> Void)?
    var onRound: ((CGRect, Double) -> Void)?
    func pushClip(_ rect: CGRect, cornerRadius: Double) {
        onClip?(rect)
        onRound?(rect, cornerRadius)
    }
    func popClip() {}
    func syncHostViews(_ viewsJSON: String) {}
    func endFrame() {}
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double) {}
    var drawing = false
    func beginHostViewSync() { drawing = false }
    var copied: String?
    func platformCommand(_ key: String, _ value: String) {
        if key == "copy" { copied = value }
    }
    var drawsInput: Bool?
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                        secure: Bool, multiline: Bool, monospaced: Bool, drawn: Bool) {
        drawsInput = drawn
        onInput?(secure, multiline, monospaced)
    }
    var onSelection: ((String, Int, Int) -> Void)?
    func setTextSelection(_ text: String, start: Int, end: Int) {
        onSelection?(text, start, end)
    }
    var onInput: ((Bool, Bool, Bool) -> Void)?
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                        secure: Bool, multiline: Bool, monospaced: Bool) {
        onInput?(secure, multiline, monospaced)
    }
    var onEndInput: (() -> Void)?
    func endTextInput() { onEndInput?() }
    /// How often the runtime asked for a frame (`Runtime.requestFrame`).
    private(set) var scheduledRenders = 0
    func scheduleRender() { scheduledRenders += 1 }
    func log(_ message: String) {
        hostLogs.append(message)
        // What a frame built in place got wrong (InPlace.swift).
        if message.hasPrefix("[partial]") { print(message) }
    }
    func openURL(_ url: String) { hostOpenedURLs.append(url) }
    func now() -> Double { stubHostNow }
}

/// The StubHost's clock, in seconds (for animations).
nonisolated(unsafe) var stubHostNow = 0.0

/// What the runtime said through a StubHost's log.
nonisolated(unsafe) var hostLogs: [String] = []

/// The URLs the runtime asked a StubHost to open outside the app.
nonisolated(unsafe) var hostOpenedURLs: [String] = []


// The tests read encoded trees as they did when the wire format was
// FlatBuffers: a buffer over the bytes, and its root as a node or a patch
// (IsomerSwiftUI's reading API, TreeReader.swift).
struct ByteBuffer {
    let bytes: [UInt8]
    init(bytes: [UInt8]) { self.bytes = bytes }
}

protocol TreeRoot {
    init(rootBytes: [UInt8])
}

extension IsoFlat_Node: TreeRoot {
    init(rootBytes: [UInt8]) { try! self.init(treeBytes: rootBytes) }
}

extension IsoFlat_Patch: TreeRoot {
    init(rootBytes: [UInt8]) { try! self.init(patchBytes: rootBytes) }
}

func getRoot<T: TreeRoot>(byteBuffer: inout ByteBuffer) -> T { T(rootBytes: byteBuffer.bytes) }
