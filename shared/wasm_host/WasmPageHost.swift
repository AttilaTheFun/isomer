// Wasm pages over one shared runtime (docs/roadmap.md, "a root per
// feature"): an app whose screens are native SwiftUI pages and wasm pages,
// interleaved in one navigation stack or sheet chain, each wasm page a side
// module of its own over one runtime module (the shared platform code,
// launched once). `WasmPageHost` owns that engine: a page view opens its
// page (`open`: the side module loaded, or reused when the same page was
// opened before, and started as a feature with a root of its own), takes
// the frames that come under its handle, sends its events, size and
// appearance under it, and closes it when the page leaves (`close`: its
// root and what it held go; its module stays, for the page shown again).
//
// A side module can't be unloaded (its constructors register its Swift
// metadata, which the runtime can't unregister), so the modules loaded grow
// with each distinct page opened: past `moduleBudget`, the host launches the
// runtime anew the next time no page is open, which lets every module go.

import Foundation
import IsomerWasmRuntime
import SwiftFFIWasmHost

@MainActor
public final class WasmPageHost {
    /// What a page's view is told: each frame (a tree.proto patch), from the
    /// first, which is a whole tree.
    public typealias Frames = ([UInt8]) -> Void

    /// The runtime module the pages run over, its bytes.
    private let runtimeModule: [UInt8]
    private let makeEngine: () -> any WasmFeatureEngine
    private let dependencies: [String: SwiftFFIDependency]
    private let ffiModulePrefix: String?
    private let log: (String) -> Void

    /// How many distinct page modules may be loaded before the runtime is
    /// launched anew (when no page is open).
    public var moduleBudget = 32

    private var engine: (any WasmFeatureEngine)?
    private var pages: [Int32: Frames] = [:]
    /// Frames that came under a handle before `open` gave it its page (a
    /// feature draws its first frame as it starts): handed over in order.
    private var early: [Int32: [[UInt8]]] = [:]
    private var renderScheduled: Set<Int32> = []
    /// Launches made (the first, and one per relaunch over budget).
    public private(set) var launches = 0

    public init(
        runtimeModule: [UInt8],
        engine: @escaping () -> any WasmFeatureEngine,
        dependencies: [String: SwiftFFIDependency] = [:],
        ffiModulePrefix: String? = nil,
        log: @escaping (String) -> Void = { print("[wasm-pages] \($0)") }
    ) {
        self.runtimeModule = runtimeModule
        self.makeEngine = engine
        self.dependencies = dependencies
        self.ffiModulePrefix = ffiModulePrefix
        self.log = log
    }

    /// The pages open now.
    public var openPages: Int { pages.count }
    /// The page modules loaded in the running runtime.
    public var modulesLoaded: Int { engine?.sideModulesLoaded ?? 0 }

    /// Opens `page` (a side module's bytes) at `width` × `height` points:
    /// its frames go to `frames` until it is closed. Its handle.
    public func open(page: [UInt8], width: Double, height: Double, frames: @escaping Frames) throws -> Int32 {
        let engine = try runningEngine()
        let handle = try engine.startFeature(sideModule: page, width: width, height: height)
        pages[handle] = frames
        for frame in early.removeValue(forKey: handle) ?? [] { frames(frame) }
        render(handle)
        return handle
    }

    /// Closes the page at `handle`: its root goes. With no page open and the
    /// modules loaded past `moduleBudget`, the runtime goes too (the next
    /// page launches it anew).
    public func close(_ handle: Int32) {
        early[handle] = nil
        guard pages.removeValue(forKey: handle) != nil else { return }
        engine?.stopFeature(handle)
        if pages.isEmpty, modulesLoaded > moduleBudget {
            log("\(modulesLoaded) page modules loaded, past \(moduleBudget): the runtime is let go")
            engine?.release()
            engine = nil
        }
    }

    /// An event from the page's view (a tap, a field's text, a list's window).
    public func send(_ handle: Int32, id: String, value: String) {
        guard pages[handle] != nil else { return }
        callWithStrings("iso_hot_feature_event", handle, id, value)
    }

    /// A key the page's field may take (`.onKeyPress`): whether it did.
    public func sendKey(_ handle: Int32, id: String, value: String) -> Bool {
        guard pages[handle] != nil else { return false }
        return callWithStrings("iso_hot_feature_key_event", handle, id, value)?.i32Value == 1
    }

    public func resize(_ handle: Int32, width: Double, height: Double) {
        guard pages[handle] != nil else { return }
        _ = try? engine?.call("iso_hot_feature_resize", [.i32(handle), .f64(width), .f64(height)])
        render(handle)
    }

    public func setColorScheme(_ handle: Int32, dark: Bool) {
        guard pages[handle] != nil else { return }
        _ = try? engine?.call("iso_hot_feature_set_color_scheme", [.i32(handle), .i32(dark ? 1 : 0)])
    }

    /// A frame for the page soon (once, however often asked before it runs).
    public func render(_ handle: Int32) {
        guard renderScheduled.insert(handle).inserted else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.renderScheduled.remove(handle)
            guard self.pages[handle] != nil, let engine = self.engine else { return }
            _ = try? engine.call("iso_hot_feature_render", [.i32(handle)])
            engine.pumpGuestJobs()
        }
    }

    // MARK: -

    private func runningEngine() throws -> any WasmFeatureEngine {
        if let engine { return engine }
        let made = makeEngine()
        var imports = WasmHostImports(
            onRenderTree: { _ in }, onLog: { [log] in log($0) }, epochMillis: { Date().timeIntervalSince1970 * 1000 },
            onScheduleRender: {})
        imports.onFeatureTree = { [weak self] handle, bytes in self?.deliver(handle, bytes) }
        imports.onFeatureScheduleRender = { [weak self] handle in self?.render(handle) }
        // The imports' names are fixed (swift_ffi v3): the prefix only names
        // the app's exports, so dependencies go in without one too.
        if !dependencies.isEmpty { made.installDependencies(prefix: ffiModulePrefix ?? "swift_ffi", dependencies) }
        try made.launch(wasm: runtimeModule, hostImports: imports)
        engine = made
        launches += 1
        return made
    }

    private func deliver(_ handle: Int32, _ frame: [UInt8]) {
        if let page = pages[handle] {
            page(frame)
        } else {
            early[handle, default: []].append(frame)
        }
    }

    @discardableResult
    private func callWithStrings(_ name: String, _ handle: Int32, _ first: String, _ second: String) -> WasmScalar? {
        guard let engine else { return nil }
        do {
            let a = Array(first.utf8), b = Array(second.utf8)
            let pa = try engine.call("iso_hot_alloc", [.i32(Int32(max(a.count, 1)))])?.u32Value ?? 0
            engine.writeBytes(pa, a)
            let pb = try engine.call("iso_hot_alloc", [.i32(Int32(max(b.count, 1)))])?.u32Value ?? 0
            engine.writeBytes(pb, b)
            let answer = try engine.call(name, [
                .i32(handle), .i32(Int32(bitPattern: pa)), .i32(Int32(a.count)),
                .i32(Int32(bitPattern: pb)), .i32(Int32(b.count)),
            ])
            _ = try? engine.call("iso_hot_free", [.i32(Int32(bitPattern: pa))])
            _ = try? engine.call("iso_hot_free", [.i32(Int32(bitPattern: pb))])
            engine.pumpGuestJobs()
            render(handle)
            return answer
        } catch {
            log("\(name): \(error)")
            return nil
        }
    }
}
