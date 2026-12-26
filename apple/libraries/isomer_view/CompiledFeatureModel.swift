// The compiled engine behind `IsomerView`: the exact in-process analogue
// of a `iso_hot` wasm reactor's glue (examples/isomer/wasm/*/HotReloadBridge.swift),
// with the wasm boundary deleted.
//
//   reactor                          | compiled engine (this file)
//   ---------------------------------+--------------------------------------
//   iso_hot_start → bind + start     | start(root:) → bind + installRootView + start
//   SwiftUIRenderer → render_tree()  | SwiftUIRenderer → FlatPatchTree.apply
//   iso_hot_event(id, value)         | send(id:value:) → hostViewEvent
//   iso_hot_render (host pump)       | before-waiting runloop observer → renderFrame
//
// The frame pump mirrors the compiled benchmark cells: state changes mark the
// frame dirty (`scheduleRender`), and a before-waiting runloop observer flushes
// `renderFrame` at the END of the turn that mutated state, so the resulting
// `@Published` tree lands in the same CA commit as any surrounding SwiftUI.
//
// This file deliberately does NOT import SwiftUI: `IsomerSwiftUICore` reexports
// the reimplementation's own View/StateObject/ObservableObject names, which
// collide with the real ones — the SwiftUI-facing half lives in
// IsomerView.swift, which conversely never imports the core. The two meet
// through `IsomerCoreView` and this model's published `tree`.

import Foundation
public import IsomerSwiftUI
// Scoped: only the observable-object machinery, not SwiftUI's view names
// (this file also sees the core module's).
import protocol SwiftUI.ObservableObject
import struct SwiftUI.Published
import IsomerTree
import IsomerSwiftUICore

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The core's view protocol, re-exported so SwiftUI-side code can reference
/// feature roots (`any IsomerCoreView`) without importing the core module.
public typealias IsomerCoreView = IsomerSwiftUICore.View

@MainActor
final class CompiledFeatureModel: ObservableObject {
    /// The retained render tree, advanced by each tree.proto Patch the core's
    /// `SwiftUIRenderer` emits (applied in arrival order, never coalesced).
    @Published private(set) var tree: PatchedNode?

    // An embedded card may live beside a linked feature and its GPU view.
    private lazy var runtime = IsomerSwiftUICore.Runtime()
    private var started = false
    private var renderScheduled = false
    private var inRender = false
    private var flushObserver: CFRunLoopObserver?

    nonisolated init() {}

    func start(root: @escaping @MainActor () -> any IsomerCoreView, width: Double, height: Double) {
        guard !started else { return }
        started = true
        IsomerSwiftUICore.Runtime.run(in: runtime) {
            runtime.installRootView(root)  // .embedded integration
            IsomerSwiftUICore.Renderer.bind(IsomerSwiftUICore.SwiftUIRenderer { [weak self] bytes in
                guard let self else { return }
                // Changed in place: published again only for a new root.
                let root = FlatPatchTree.apply(patch: bytes, to: self.tree)
                if root !== self.tree { self.tree = root }
            })
            runtime.start(
                host: EmbeddedCoreHost(model: self), width: width, height: height)
        }
        scheduleRender()
    }

    /// The `IsomerTreeView` event channel — same contract as the wasm
    /// runtime's `send` (a reactor's `iso_hot_event`).
    func send(id: String, value: String) {
        // The runtime asks for the render the event needs.
        IsomerSwiftUICore.Runtime.run(in: runtime) {
            runtime.hostViewEvent(id: id, value: value)
        }
    }

    func resize(width: Double, height: Double) {
        guard started else { return }
        IsomerSwiftUICore.Runtime.run(in: runtime) {
            runtime.resize(width: width, height: height)
        }
    }

    /// The host app's appearance, forwarded into the in-process core so the
    /// compiled feature's adaptive palette matches (the wasm tier's peer of
    /// `iso_hot_set_color_scheme`).
    func setColorScheme(dark: Bool) {
        IsomerSwiftUICore.Runtime.run(in: runtime) {
            runtime.setSystemColorScheme(dark: dark)
            runtime.setNeedsRender()
        }
    }

    /// The system's size classes (each 0 = none, 1 = compact, 2 = regular),
    /// into the in-process core (the wasm tier's `iso_hot_set_size_classes`).
    func setSizeClasses(horizontal: Int32, vertical: Int32) {
        func sizeClass(_ value: Int32) -> IsomerSwiftUICore.UserInterfaceSizeClass? {
            value == 1 ? .compact : value == 2 ? .regular : nil
        }
        IsomerSwiftUICore.Runtime.run(in: runtime) {
            runtime.setHostSizeClasses(horizontal: sizeClass(horizontal), vertical: sizeClass(vertical))
        }
    }

    /// The host app's scene phase (0 = active, 1 = inactive, 2 =
    /// background), into the in-process core (the wasm tier's
    /// `iso_hot_set_scene_phase`).
    func setScenePhase(_ phase: Int32) {
        guard started else { return }
        IsomerSwiftUICore.Runtime.run(in: runtime) {
            runtime.setScenePhase(phase == 2 ? .background : phase == 1 ? .inactive : .active)
        }
    }

    func scheduleRender() {
        renderScheduled = true
        if flushObserver == nil {
            let observer = CFRunLoopObserverCreateWithHandler(
                kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, true, 0
            ) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.flushIfNeeded() }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            flushObserver = observer
        }
        // A schedule arriving off the main runloop's active turn (a URLSession
        // completion hopping queues) still needs a wake-up.
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private func flushIfNeeded() {
        guard renderScheduled, !inRender else { return }
        renderScheduled = false
        inRender = true
        IsomerSwiftUICore.Runtime.run(in: runtime) {
            runtime.renderFrame()
        }
        inRender = false
    }

    deinit {
        if let flushObserver {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), flushObserver, .commonModes)
        }
    }
}

// MARK: - Host services

/// The `HostBridge` the embedded compiled core runs against. Under a
/// component-system renderer the core only builds and serializes trees — the
/// draw half inherits the core's no-op defaults; what remains is text
/// measurement (platform fonts), networking, and the render pump.
private final class EmbeddedCoreHost: IsomerSwiftUI.HostBridge {
    private weak var model: CompiledFeatureModel?

    init(model: CompiledFeatureModel) {
        self.model = model
    }

    // HostBridge geometry uses the CORE's CGSize/CGRect (the reimplementation
    // defines its own so non-Apple platforms don't need CoreGraphics);
    // CoreFoundation types are qualified where UIKit needs the real ones.
    func measureText(
        _ text: String, fontSize: Double, weight: Int, wrapWidth: Double?
    ) -> IsomerSwiftUICore.CGSize {
        let bounds = CoreFoundation.CGSize(
            width: wrapWidth ?? Double.greatestFiniteMagnitude,
            height: Double.greatestFiniteMagnitude)
        #if canImport(UIKit)
        let font = UIFont.systemFont(ofSize: fontSize, weight: Self.uiWeight(weight))
        #elseif canImport(AppKit)
        let font = NSFont.systemFont(ofSize: fontSize, weight: Self.nsWeight(weight))
        #endif
        let rect = (text as NSString).boundingRect(
            with: bounds, options: [.usesLineFragmentOrigin],
            attributes: [.font: font], context: nil)
        let lines = max(1.0, ((rect.height) / (fontSize * 1.2)).rounded())
        return IsomerSwiftUICore.CGSize(
            width: ceil(rect.width), height: lines * fontSize * 1.3)
    }

    func imageInfo(_ source: String, isRemote: Bool) -> IsomerSwiftUI.ImageStatus { .loading }


    func syncHostViews(_ viewsJSON: String) {}
    func beginTextInput(_ text: String, in rect: IsomerSwiftUICore.CGRect, fontSize: Double) {}
    func endTextInput() {}
    func rasterize(_ spec: String) -> [UInt8] { [] }

    func scheduleRender() {
        MainActor.assumeIsolated { model?.scheduleRender() }
    }

    /// The process's environment, as every host's, and the system's Reduce
    /// Motion.
    func hostValue(_ key: String) -> String? {
        if key.hasPrefix("env:") { return ProcessInfo.processInfo.environment[String(key.dropFirst(4))] }
        guard key == "reduceMotion" else { return nil }
        return MainActor.assumeIsolated {
            #if canImport(AppKit)
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? "1" : "0"
            #else
            UIAccessibility.isReduceMotionEnabled ? "1" : "0"
            #endif
        }
    }

    func now() -> Double { Foundation.Date().timeIntervalSince1970 }

    func log(_ message: String) { NSLog("[isomer-view] %@", message) }

    #if canImport(UIKit)
    private static func uiWeight(_ weight: Int) -> UIFont.Weight {
        switch weight {
        case ..<350: return .light
        case ..<450: return .regular
        case ..<550: return .medium
        case ..<650: return .semibold
        default: return .bold
        }
    }
    #elseif canImport(AppKit)
    private static func nsWeight(_ weight: Int) -> NSFont.Weight {
        switch weight {
        case ..<350: return .light
        case ..<450: return .regular
        case ..<550: return .medium
        case ..<650: return .semibold
        default: return .bold
        }
    }
    #endif
}
