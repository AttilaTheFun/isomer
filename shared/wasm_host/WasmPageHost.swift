// Wasm pages over one shared runtime (docs/roadmap.md, "a root per
// feature"): an app whose screens are native SwiftUI pages and wasm pages,
// interleaved in one navigation stack or sheet chain, each wasm page a side
// module of its own over one runtime module (the shared platform code,
// launched once). `WasmPageHost` owns that engine. A page's view opens its
// page (`open`: the side module loaded off the main thread the first time,
// reused after, and started as a feature with a root of its own) and holds
// the `WasmPage` it answers: the page runs as long as that object lives,
// takes its frames, sends its events, size, appearance, size classes and
// visibility, and goes (its root and what it held; its module stays, for
// the page shown again) when the last reference to it does. A page pushed
// over, behind a tab or a cover, is only not shown: it goes to the
// background, its state kept.
//
// A side module can't be unloaded (its constructors register its Swift
// metadata, which the runtime can't unregister), so the modules loaded grow
// with each distinct page opened: past `moduleBudget`, the host launches the
// runtime anew the next time no page is open, which lets every module go.

import Foundation
import IsomerGuestAccess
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

    /// A setting of the system's a page asks for ("reduceMotion": "1" or
    /// "0"), as `WasmFeatureRuntime.hostValue`. Set it before a page opens.
    public var hostValue: ((String) -> String?)?

    private var engine: (any WasmFeatureEngine)?
    private var pages: [Int32: Frames] = [:]
    /// Frames that came under a handle before `open` gave it its page (a
    /// feature draws its first frame as it starts): handed over in order.
    private var early: [Int32: [[UInt8]]] = [:]
    private var renderScheduled: Set<Int32> = []
    /// Launches made (the first, and one per relaunch over budget). Handles
    /// start again with each, so a render scheduled before one is dropped.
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

    /// How a page is shown when it opens: its appearance and size classes
    /// set before its first frame is handed over, so the page never draws
    /// in the wrong ones first.
    public struct Traits: Sendable, Equatable {
        public var dark: Bool
        /// 0: worked out from the size; 1: compact; 2: regular.
        public var horizontalSizeClass: Int32
        public var verticalSizeClass: Int32

        public init(dark: Bool = false, horizontalSizeClass: Int32 = 0, verticalSizeClass: Int32 = 0) {
            self.dark = dark
            self.horizontalSizeClass = horizontalSizeClass
            self.verticalSizeClass = verticalSizeClass
        }
    }

    /// Opens `page` (a side module's bytes) at `width` × `height` points:
    /// its module loaded off the main thread the first time, then started
    /// on the main thread, its frames to `frames` while the answer lives.
    public func open(
        page: [UInt8], width: Double, height: Double, traits: Traits = Traits(), frames: @escaping Frames
    ) async throws -> WasmPage {
        let engine = try runningEngine()
        try await engine.prepareFeatureOffMain(sideModule: page)
        // Started when no other module's constructors run elsewhere (another
        // page's open); the runtime may have been let go meanwhile (another
        // page closed past budget): the module is then loaded again, here.
        var current = try runningEngine()
        while current.isBusyElsewhere {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                current.whenQuiet { done.resume() }
            }
            current = try runningEngine()
        }
        return try start(engine: current, page: page, width: width, height: height, traits: traits, frames: frames)
    }

    /// `open`, its module loaded on the main thread (a host that has none
    /// of its own: a test, a command). It throws while another page's
    /// module loads off the main thread (`open` waits for it).
    public func openNow(
        page: [UInt8], width: Double, height: Double, traits: Traits = Traits(), frames: @escaping Frames
    ) throws -> WasmPage {
        try start(engine: runningEngine(), page: page, width: width, height: height, traits: traits, frames: frames)
    }

    private func start(
        engine: any WasmFeatureEngine, page: [UInt8], width: Double, height: Double, traits: Traits,
        frames: @escaping Frames
    ) throws -> WasmPage {
        let handle: Int32
        do {
            handle = try engine.startFeature(sideModule: page, width: width, height: height)
        } catch {
            // An entry that trapped may have drawn under a handle it never
            // answered with: that feature is stopped, its frames dropped.
            for orphan in early.keys where pages[orphan] == nil {
                engine.stopFeature(orphan)
                early[orphan] = nil
            }
            throw error
        }
        pages[handle] = frames
        // Its traits before anything it drew is handed over, and a frame in
        // them: the first frames, handed over together, are the page as
        // shown.
        _ = try? engine.call("iso_hot_feature_set_color_scheme", [.i32(handle), .i32(traits.dark ? 1 : 0)])
        _ = try? engine.call(
            "iso_hot_feature_set_size_classes",
            [.i32(handle), .i32(traits.horizontalSizeClass), .i32(traits.verticalSizeClass)])
        _ = try? engine.call("iso_hot_feature_render", [.i32(handle)])
        engine.pumpGuestJobs()
        for frame in early.removeValue(forKey: handle) ?? [] { frames(frame) }
        return WasmPage(host: self, handle: handle, launch: launches)
    }

    /// Closes the page at `handle` (what `WasmPage` does when it goes): its
    /// root goes. With no page open and the modules loaded past
    /// `moduleBudget`, the runtime goes too (the next page launches it
    /// anew).
    func close(_ handle: Int32, launch: Int) {
        guard launch == launches else { return }
        early[handle] = nil
        guard pages.removeValue(forKey: handle) != nil else { return }
        guard let engine else { return }
        // Stopped, and the runtime let go, once no guest code runs elsewhere.
        engine.whenQuiet { [weak self] in
            guard let self, launch == self.launches else { return }
            self.stopClosed(handle)
        }
    }

    private func stopClosed(_ handle: Int32) {
        engine?.stopFeature(handle)
        if pages.isEmpty, modulesLoaded > moduleBudget {
            log("\(modulesLoaded) page modules loaded, past \(moduleBudget): the runtime is let go")
            engine?.release()
            engine = nil
            // Handles start again in the next runtime.
            early.removeAll()
            renderScheduled.removeAll()
        }
    }

    /// An event from the page's view (a tap, a field's text, a list's
    /// window); while another page's module loads, sent once it has.
    func send(_ handle: Int32, id: String, value: String) {
        guard pages[handle] != nil, let engine else { return }
        let launch = launches
        engine.whenQuiet { [weak self] in
            guard let self, launch == self.launches, self.pages[handle] != nil else { return }
            self.callWithStrings("iso_hot_feature_event", handle, id, value)
        }
    }

    /// A key the page's field may take (`.onKeyPress`): whether it did. Its
    /// answer is needed now, so while another page's module loads the key
    /// isn't taken (the field does what it does with a key not taken).
    func sendKey(_ handle: Int32, id: String, value: String) -> Bool {
        guard pages[handle] != nil, let engine, !engine.isBusyElsewhere else { return false }
        return callWithStrings("iso_hot_feature_key_event", handle, id, value)?.i32Value == 1
    }

    func resize(_ handle: Int32, width: Double, height: Double) {
        call("iso_hot_feature_resize", handle, [.f64(width), .f64(height)])
    }

    func setColorScheme(_ handle: Int32, dark: Bool) {
        call("iso_hot_feature_set_color_scheme", handle, [.i32(dark ? 1 : 0)])
    }

    func setSizeClasses(_ handle: Int32, horizontal: Int32, vertical: Int32) {
        call("iso_hot_feature_set_size_classes", handle, [.i32(horizontal), .i32(vertical)])
    }

    /// 0 active, 1 inactive, 2 background.
    func setScenePhase(_ handle: Int32, _ phase: Int32) {
        call("iso_hot_feature_set_scene_phase", handle, [.i32(phase)])
    }

    /// A frame for the page soon (once, however often asked before it runs).
    func render(_ handle: Int32) {
        guard renderScheduled.insert(handle).inserted else { return }
        let launch = launches
        DispatchQueue.main.async { [weak self] in
            guard let self, launch == self.launches, let engine = self.engine else { return }
            engine.whenQuiet { [weak self] in
                guard let self, launch == self.launches else { return }
                self.renderScheduled.remove(handle)
                guard self.pages[handle] != nil, let engine = self.engine else { return }
                _ = try? engine.call("iso_hot_feature_render", [.i32(handle)])
                engine.pumpGuestJobs()
            }
        }
    }

    /// The app's export `name` called in the runtime: what an async
    /// dependency answered by a host of another language (Kotlin's network
    /// hosts call `swift_ffi_async_resume`), its `scalars` then `payload`
    /// copied into the guest as a trailing (pointer, length), or (0, 0) for
    /// none. Then the guest's jobs run, and every open page draws a frame if
    /// it has one (the answer may resume any page's task). When no guest code
    /// runs elsewhere (another page's module loading): then, or once it has.
    /// Dropped when no runtime runs.
    public func callExport(_ name: String, scalars: [Int32], payload: [UInt8]) {
        guard let engine else { return }
        let launch = launches
        engine.whenQuiet { [weak self] in
            guard let self, launch == self.launches, let engine = self.engine else { return }
            var arguments = scalars.map { WasmScalar.i32($0) }
            do {
                if payload.isEmpty {
                    arguments += [.i32(0), .i32(0)]
                } else {
                    let pointer = try engine.call("swift_ffi_alloc", [.i32(Int32(payload.count))])?.u32Value ?? 0
                    engine.writeBytes(pointer, payload)
                    arguments += [.i32(Int32(bitPattern: pointer)), .i32(Int32(payload.count))]
                }
                _ = try engine.call(name, arguments)
            } catch {
                self.log("\(name): \(error)")
            }
            engine.pumpGuestJobs()
            for handle in self.pages.keys { self.render(handle) }
        }
    }

    // MARK: -

    /// A call into the page's feature, when no guest code runs elsewhere
    /// (another page's module loading): then, or once it has.
    private func call(_ name: String, _ handle: Int32, _ arguments: [WasmScalar]) {
        guard pages[handle] != nil, let engine else { return }
        let launch = launches
        engine.whenQuiet { [weak self] in
            guard let self, launch == self.launches, self.pages[handle] != nil, let engine = self.engine else { return }
            _ = try? engine.call(name, [.i32(handle)] + arguments)
            self.render(handle)
        }
    }

    private func runningEngine() throws -> any WasmFeatureEngine {
        if let engine { return engine }
        let made = makeEngine()
        var imports = WasmHostImports(
            onRenderTree: { _ in }, onLog: { [log] in log($0) }, epochMillis: { Date().timeIntervalSince1970 * 1000 },
            onScheduleRender: {},
            hostValue: { [weak self] key in GuestAccess.mayRead(hostValue: key) ? self?.hostValue?(key) ?? nil : nil })
        imports.onFeatureTree = { [weak self] handle, bytes in self?.deliver(handle, bytes) }
        imports.onFeatureScheduleRender = { [weak self] handle in self?.render(handle) }
        // The imports' names are fixed (swift_ffi v3): the prefix only names
        // the app's exports, so dependencies go in without one too.
        if !dependencies.isEmpty { made.installDependencies(prefix: ffiModulePrefix ?? "swift_ffi", dependencies) }
        do {
            try made.launch(wasm: runtimeModule, hostImports: imports)
        } catch {
            // What the launch claimed goes back.
            made.release()
            throw error
        }
        engine = made
        launches += 1
        return made
    }

    func deliver(_ handle: Int32, _ frame: [UInt8]) {
        if let page = pages[handle] {
            page(frame)
        } else {
            early[handle, default: []].append(frame)
        }
    }

    /// Whether a page's module is loading off the main thread now (calls
    /// into the pages wait for it).
    public var isLoading: Bool { engine?.isBusyElsewhere ?? false }

    /// Frames held for handles no page has taken yet (drawn as a feature
    /// started, before its page took them): none between opens.
    public var earlyFrames: Int { early.values.reduce(0) { $0 + $1.count } }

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

/// An open page: it runs as long as this lives, and goes with it (a view's
/// model holds it, so a page pushed over, behind a tab or a cover, keeps its
/// state; only when the view itself goes does the page). `isShown` and the
/// app's scene phase make the page's own.
@MainActor
public final class WasmPage {
    public let handle: Int32
    private let host: WasmPageHost
    private let closer: Closer
    private var shown = true
    private var appPhase: Int32 = 0

    init(host: WasmPageHost, handle: Int32, launch: Int) {
        self.host = host
        self.handle = handle
        closer = Closer(host: host, handle: handle, launch: launch)
    }

    /// Whether the page is on screen (a view's onAppear and onDisappear): a
    /// page not shown is in the background, its state kept.
    public var isShown: Bool {
        get { shown }
        set {
            guard newValue != shown else { return }
            shown = newValue
            host.setScenePhase(handle, phase)
        }
    }

    /// The app's scene phase (0 active, 1 inactive, 2 background); the
    /// page's is it while shown, background while not.
    public var appScenePhase: Int32 {
        get { appPhase }
        set {
            guard newValue != appPhase else { return }
            appPhase = newValue
            host.setScenePhase(handle, phase)
        }
    }

    /// The page's scene phase as told to it.
    public var phase: Int32 { shown ? appPhase : 2 }

    /// Closes the page now (an owner that knows when it's done with it):
    /// its root goes, and every call after does nothing. Going away closes
    /// it too.
    public func close() {
        closer.close()
    }

    public func send(id: String, value: String) { host.send(handle, id: id, value: value) }
    public func sendKey(id: String, value: String) -> Bool { host.sendKey(handle, id: id, value: value) }
    public func resize(width: Double, height: Double) { host.resize(handle, width: width, height: height) }
    public func setColorScheme(dark: Bool) { host.setColorScheme(handle, dark: dark) }
    /// 0: worked out from the size; 1: compact; 2: regular.
    public func setSizeClasses(horizontal: Int32, vertical: Int32) {
        host.setSizeClasses(handle, horizontal: horizontal, vertical: vertical)
    }

    /// Closes the page when the last reference to it goes (a nonisolated
    /// deinit can't touch the page's own state: this holds what closing
    /// needs).
    private final class Closer: @unchecked Sendable {
        let host: WasmPageHost
        let handle: Int32
        let launch: Int

        init(host: WasmPageHost, handle: Int32, launch: Int) {
            self.host = host
            self.handle = handle
            self.launch = launch
        }

        @MainActor func close() {
            host.close(handle, launch: launch)
        }

        deinit {
            let host = host, handle = handle, launch = launch
            if Thread.isMainThread {
                MainActor.assumeIsolated { host.close(handle, launch: launch) }
            } else {
                Task { @MainActor in host.close(handle, launch: launch) }
            }
        }
    }
}
