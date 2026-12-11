// `WasmRuntime` — the pluggable WebAssembly engine seam. It launches ONE wasm
// feature bundle, binds the host imports it needs, and lets the caller drive
// its exports and linear memory. `WasmFeatureRuntime` (the platform-free core)
// talks only to this protocol, so the concrete engine is user-replaceable:
//
//   • `WasmKitRuntime` (//shared/wasm_host:wasmkit_runtime) — WasmKit, the
//     Swift interpreter: the engine on every native host (macOS, iOS,
//     Android, Linux, Windows) since 0.38, threaded reactors included.
//   • `JSCRuntime`, `WasmEdgeRuntime` — experimental, for A/B tests.
//   • The web's `NativeWasmRuntime` — the browser's own `WebAssembly` APIs,
//     which the JS runtime already calls directly.
//
// The protocol is deliberately small: "launch a bundle with these host imports,
// then call exports / read+write memory / install the DI proxy." Everything
// engine-specific (the interpreter, the swift_ffi transport, WASI) lives inside
// the conforming type, never leaking here. This module carries NO interpreter
// dependency, so the engine and the driver share it without pulling one in.

import Foundation
import SwiftFFIWasmHost

/// A single WebAssembly scalar crossing the engine boundary. Reuses swift_ffi's
/// scalar (the transport all engines already share) under a neutral name.
public typealias WasmScalar = SwiftFFIScalar

/// The host callbacks a launched feature bundle imports through the `iso_hot`
/// render ABI. The engine binds each to its own linear memory; the values here
/// are already materialized (the engine reads `(ptr, len)` out of guest memory
/// before invoking `onRenderTree` / `onLog`), so this surface is engine-neutral.
///
/// Which thread calls them is the engine's: `WasmKitRuntime` calls each on
/// the thread that called into the guest (the main thread, as hosts drive
/// it), but `MixedWasmKitRuntime` runs its guest on a thread of its own and
/// calls `epochMillis` there, for speed (the rest it hands to the main
/// thread). So `epochMillis` must be callable from any thread: one that
/// asserts the main queue, or is a `@MainActor` closure, traps under the
/// mixed runtime.
public struct WasmHostImports {
    /// The reactor pushed a fresh serialized render tree (tree.proto).
    public var onRenderTree: ([UInt8]) -> Void
    /// Guest `log(...)` output.
    public var onLog: (String) -> Void
    /// Wall-clock milliseconds since the epoch (guest `epoch_millis`).
    public var epochMillis: () -> Double
    /// "Schedule a frame soon" — the guest asked for a render.
    public var onScheduleRender: () -> Void
    /// A platform command (`iso_hot.platform_command`): "copy" (text to the
    /// clipboard), "openURL", "share", … — the host does what it can.
    public var onPlatformCommand: (String, String) -> Void
    /// A value the host holds, read synchronously (`iso_hot.host_value`):
    /// "pasteboard", the clipboard's text; nil for none.
    public var hostValue: (String) -> String?
    /// A feature's frame (`iso_hot.render_tree_for`, a root started by
    /// `iso_hot_feature_start`): its handle and its serialized tree.
    public var onFeatureTree: (Int32, [UInt8]) -> Void = { _, _ in }
    /// A feature asked for a render (`iso_hot.schedule_render_for`): the
    /// host calls `iso_hot_feature_render` with its handle soon.
    public var onFeatureScheduleRender: (Int32) -> Void = { _ in }

    public init(
        onRenderTree: @escaping ([UInt8]) -> Void,
        onLog: @escaping (String) -> Void,
        epochMillis: @escaping () -> Double,
        onScheduleRender: @escaping () -> Void,
        onPlatformCommand: @escaping (String, String) -> Void = { _, _ in },
        hostValue: @escaping (String) -> String? = { _ in nil }
    ) {
        self.onRenderTree = onRenderTree
        self.onLog = onLog
        self.epochMillis = epochMillis
        self.onScheduleRender = onScheduleRender
        self.onPlatformCommand = onPlatformCommand
        self.hostValue = hostValue
    }
}

/// A pluggable engine that runs one wasm feature bundle. Drive it from the main
/// actor (a single instance per launched reactor; the call path is not
/// synchronized). Conform a type and hand it to `WasmFeatureRuntime` to swap the
/// engine.
@MainActor
public protocol WasmRuntime: AnyObject {
    /// Launch `wasm`: instantiate it, bind WASI + the swift_ffi dependency
    /// dispatchers + the `iso_hot` render callbacks in `hostImports`, and run the
    /// reactor's `_initialize`. After this, `call`/`readBytes`/`writeBytes`
    /// operate on the live instance.
    func launch(wasm: [UInt8], hostImports: WasmHostImports) throws

    /// Install the app's swift_ffi dependency dictionary: `prefix` is the app
    /// module's C-symbol prefix (e.g. `"swift_ffi_appservices_"`); the entries
    /// are runtime-generic `SwiftFFIDependency` values (built with the app's
    /// generated `Dependencies` builders). Call BEFORE `launch` — engines bind
    /// the DI imports at instantiation. Engines without the swift_ffi
    /// transport ignore it (features see an empty dictionary).
    func installDependencies(prefix: String, _ dependencies: [String: SwiftFFIDependency])

    /// Invoke an export; returns its single result slot (or nil for `Void`).
    @discardableResult
    func call(_ name: String, _ args: [WasmScalar]) throws -> WasmScalar?

    /// Copy `len` bytes out of guest linear memory at `ptr`.
    func readBytes(_ ptr: UInt32, _ len: UInt32) -> [UInt8]
    /// Copy `bytes` into guest linear memory at `ptr`.
    func writeBytes(_ ptr: UInt32, _ bytes: [UInt8])

    /// Run the guest's queued Swift concurrency jobs now (a `Task {}` the
    /// feature started, or a continuation an async service answer resumed).
    /// Engines normally drain on the main queue by themselves; tests and
    /// synchronous drivers call this explicitly.
    func pumpGuestJobs()

    /// A frame only if the guest has one to build (`iso_hot_render_pending`):
    /// the host's scheduled render, which a frame already built since may
    /// have made empty.
    func renderPending()

    /// Lets go of the feature: the host calls nothing on it after this. For
    /// an engine that holds what a process has one of (mixed mode's native
    /// part, `MixedWasmKitRuntime`), so the next engine made can have it:
    /// `WasmFeatureRuntime` releases the running engine before making the
    /// next on a reload. Engines with nothing of the kind do nothing (the
    /// default); they let go of everything when they are deinitialized.
    func release()

    /// `launch`, its guest code run off the main thread where the engine can
    /// (WasmKit's: the instantiation and `_initialize` on a thread of their
    /// own, the host imports they call coming back to the main thread), so
    /// a large module's launch doesn't hold the app's frames. The engine's
    /// own work (jobs it would drain, frames it is asked for) waits until it
    /// returns. Engines that can't do it launch here (the default).
    func launchOffMain(wasm: [UInt8], hostImports: WasmHostImports) async throws

    /// `call`, likewise: the export runs off the main thread where the engine
    /// can, here by default. For a call that may take long (the feature's
    /// first build, `iso_hot_start`); nothing else calls the engine
    /// meanwhile.
    @discardableResult
    func callOffMain(_ name: String, _ args: [WasmScalar]) async throws -> WasmScalar?
}

extension WasmRuntime {
    public func pumpGuestJobs() {}
    public func renderPending() { _ = try? call("iso_hot_render", []) }
    public func release() {}

    public func launchOffMain(wasm: [UInt8], hostImports: WasmHostImports) async throws {
        try launch(wasm: wasm, hostImports: hostImports)
    }

    @discardableResult
    public func callOffMain(_ name: String, _ args: [WasmScalar]) async throws -> WasmScalar? {
        try call(name, args)
    }
}

/// An engine that runs several features in one runtime (a root per
/// feature, `WasmPageHost`): `WasmKitRuntime`.
@MainActor
public protocol WasmFeatureEngine: WasmRuntime {
    /// Starts `wasm` (a side module, loaded or reused) as a feature; its handle.
    func startFeature(sideModule wasm: [UInt8], width: Double, height: Double) throws -> Int32
    /// Stops a feature: its root goes, its module stays.
    func stopFeature(_ handle: Int32)
    /// How many side modules are loaded.
    var sideModulesLoaded: Int { get }
    /// Loads `wasm` ahead of `startFeature`, off the main thread where the
    /// engine can (here, by default, nothing: `startFeature` loads it). One
    /// load at a time per engine.
    func prepareFeatureOffMain(sideModule wasm: [UInt8]) async throws
    /// Whether guest code runs off the main thread now (a module's
    /// constructors, as it loads): no other guest call may run meanwhile.
    var isBusyElsewhere: Bool { get }
    /// Runs `work` (which calls the guest) now when nothing runs elsewhere,
    /// else once that has returned, in the order asked.
    func whenQuiet(_ work: @escaping @MainActor () -> Void)
}

extension WasmFeatureEngine {
    public func prepareFeatureOffMain(sideModule wasm: [UInt8]) async throws {}
    public var isBusyElsewhere: Bool { false }
    public func whenQuiet(_ work: @escaping @MainActor () -> Void) { work() }
}

/// An engine that can run a feature linked as a side module over a runtime
/// module (docs/side_modules.md): `launch` starts the runtime module, then
/// `loadSideModule` places the feature in its memory and table and runs its
/// constructors, before the feature starts (`iso_hot_start`).
/// `WasmKitRuntime` (interpreted) and `MixedWasmKitRuntime` (mixed mode) are
/// two.
@MainActor
public protocol WasmSideModuleRuntime: WasmRuntime {
    /// Loads `wasm`, a side module, over the launched runtime module.
    func loadSideModule(wasm: [UInt8]) throws
    /// `loadSideModule`, its parse, instantiation and constructors off the
    /// main thread where the engine can (here by default); nothing else
    /// calls the engine meanwhile.
    func loadSideModuleOffMain(wasm: [UInt8]) async throws
    /// Whether `loadSideModuleOffMain` really leaves the main thread (false
    /// where it is the default, `loadSideModule` on the main thread): what
    /// a launch's timings say it did.
    var loadsSideModulesOffMain: Bool { get }
}

extension WasmSideModuleRuntime {
    public func loadSideModuleOffMain(wasm: [UInt8]) async throws {
        try loadSideModule(wasm: wasm)
    }

    public var loadsSideModulesOffMain: Bool { false }
}

/// The runtime module a host runs side-module features over (a bundle of
/// kind `.sideModule(runtime:)`), given to `WasmFeatureRuntime` (and the
/// views over it) once: its name, which a side module's bundle names; where
/// its bytes are; and the engine to make for each launch.
///
/// A side module can't be unloaded, so each bundle loaded (a reload too) is
/// a new engine with the runtime module launched again in it, and only the
/// side module differs. The engine modules make the usual ones:
/// `WasmRuntimeModule.interpreted(…)` (IsomerWasmKitRuntime) and
/// `.mixed(…)` (IsomerMixedRuntime: native code while the process's native
/// part is free, interpreted otherwise).
public struct WasmRuntimeModule {
    /// The runtime build's name: a side module's bundle names the runtime
    /// module it was linked against (`.sideModule(runtime:)`).
    public var name: String
    /// Where the runtime module's bytes are: read at each launch, not kept.
    public var source: WasmModuleSource
    /// Makes the engine for one launch, after the running engine was
    /// released (so one holding what a process has one of finds it free).
    public var makeEngine: @MainActor () -> any WasmSideModuleRuntime

    public init(
        name: String, source: WasmModuleSource, engine: @escaping @MainActor () -> any WasmSideModuleRuntime
    ) {
        self.name = name
        self.source = source
        self.makeEngine = engine
    }
}

/// The engine registration point: the host app picks the wasm engine once
/// (e.g. at startup), and everything that launches features
/// (`WasmFeatureRuntime`) makes fresh instances through it. Third-party
/// engines plug in by conforming to `WasmRuntime` and registering a factory:
///
///     WasmRuntimeRegistry.register { MyEngineRuntime() }
///
/// `registerDefault` is for host layers that ship a batteries-included
/// engine (isomer's Apple host registers WasmKit this way): it only takes
/// effect if the app hasn't registered its own.
@MainActor
public enum WasmRuntimeRegistry {
    private static var factory: (@MainActor () -> any WasmRuntime)?

    /// Registers the engine factory, replacing any previous registration.
    public static func register(_ make: @escaping @MainActor () -> any WasmRuntime) {
        factory = make
    }

    /// Registers `make` only if no engine is registered yet — the hook for a
    /// host layer's built-in default, called after the app had its chance.
    public static func registerDefault(_ make: @escaping @MainActor () -> any WasmRuntime) {
        if factory == nil { factory = make }
    }

    public static var isRegistered: Bool { factory != nil }

    /// Makes a fresh engine instance for one feature launch of `bundle`:
    /// the per-bundle factory `WasmFeatureRuntime` and `WasmViewModel` take
    /// by default. Every bundle goes to the registered engine; a host that
    /// picks an engine per bundle passes its own factory instead.
    public static func make(for bundle: [UInt8]) -> any WasmRuntime {
        make()
    }

    /// Makes a fresh engine instance for one feature launch.
    public static func make() -> any WasmRuntime {
        guard let factory else {
            preconditionFailure(
                "No WasmRuntime engine registered. Register one before launching a "
                    + "feature, e.g. WasmRuntimeRegistry.register { WasmKitRuntime() }.")
        }
        return factory()
    }
}

extension WasmRuntime {
    /// Engines without the swift_ffi DI transport run features that simply see
    /// an empty dependency dictionary.
    public func installDependencies(prefix: String, _ dependencies: [String: SwiftFFIDependency]) {}
}

/// The engines' launch steps, timed, as they run (parse, instantiate,
/// `_initialize`, a side module's load…): what a profile of a launch reads
/// (`take()`), on whichever thread the engine ran them. Process-wide, and
/// off until a profile turns it on (`isRecording`): an app's launches record
/// nothing.
public enum WasmLaunchSteps {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var recording = false
    nonisolated(unsafe) private static var steps: [(step: String, milliseconds: Double)] = []
    nonisolated(unsafe) private static var mark = ContinuousClock.now

    /// Whether launches' steps are recorded. Turning it off forgets what was.
    public static var isRecording: Bool {
        get { lock.lock(); defer { lock.unlock() }; return recording }
        set {
            lock.lock(); defer { lock.unlock() }
            recording = newValue
            if !newValue { steps = [] }
        }
    }

    /// A step's start: the next `step` is timed from here.
    public static func begin() {
        lock.lock(); defer { lock.unlock() }
        guard recording else { return }
        mark = .now
    }

    /// The step that ended now, timed from the last `begin` or `step`.
    public static func step(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        guard recording else { return }
        let now = ContinuousClock.now
        let (seconds, attoseconds) = (now - mark).components
        steps.append((name, Double(seconds) * 1000 + Double(attoseconds) / 1e15))
        mark = now
    }

    /// The steps recorded since the last `take`, and forgets them.
    public static func take() -> [(step: String, milliseconds: Double)] {
        lock.lock(); defer { lock.unlock() }
        defer { steps = [] }
        return steps
    }
}
