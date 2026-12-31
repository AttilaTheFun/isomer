// `WasmKitRuntime` — a `WasmRuntime` on WasmKit, the Swift WebAssembly
// interpreter (MODULE.bazel's `wasmkit`, swiftwasm/WasmKit 0.5.0): the engine
// on every native host since 0.38, when it replaced WAMR. Apple's WasmView
// registers it as the default; an app that configures its own registers it
// before its first feature launches:
//
//     WasmRuntimeRegistry.register {
//         let runtime = WasmKitRuntime()
//         runtime.homeDirectory = NSHomeDirectory()
//         runtime.bundleIdentifier = Bundle.main.bundleIdentifier
//         return runtime
//     }
//
// What WAMR's C host did is done here in Swift:
//
//   • WASI (WasmKitWASI) with the guest's file system laid out as an app
//     container: /tmp a folder of the host's temporary directory,
//     /home/app the app's container (Documents, Library/Application Support,
//     Library/Caches), HOME, XDG_DATA_HOME, XDG_CACHE_HOME and
//     ISOMER_BUNDLE_IDENTIFIER in the environment with the host's ISO_*
//     variables.
//   • The six `iso_hot` render callbacks, each read positionally from the
//     module's own declared type (they are Swift-convention imports: two
//     trailing context words).
//   • The six fixed `swift_ffi` imports, from `SwiftFFIHostRuntime` (the
//     dependency table, the foreign registry, the job queue and async
//     answers), and the dependencies' register exports called at launch.
//   • The guest's Swift concurrency jobs drained on the main queue, held
//     while a tree the guest sent has yet to be drawn, with a frame after each drain that changed something.
//   • Side modules (`loadSideModule`): a feature linked as a wasm side
//     module over a runtime module launched here, placed in its memory and
//     table by `WasmDynamicLinker`. The runtime module's own `env` function
//     imports (the app's entry, `__main_argc_argv`, which it calls but
//     doesn't define) are bound to the side modules' exports when called.
//
// Threads: a reactor built for `wasm32-unknown-wasip1-threads` imports a
// shared memory and `wasi.thread-spawn`. Where WasmKit can make a shared
// memory (`canRunThreads`), its WASI Threads group gives every guest thread
// its own instance over that memory. The guest's main actor stays the
// thread that drives this runtime (the main thread): swift_ffi's executor
// sends main-actor jobs here, while the guest's other tasks run on its own
// thread pool. A host import a worker calls runs on the main thread: those
// that answer nothing are posted to it, those that answer wait for it.
// Guest threads live as long as the process (WasmKit's WASI Threads is
// process-scoped), so a threaded instance is kept, not torn down.

import Foundation
import IsomerGuestAccess
import IsomerWasmRuntime
import SwiftFFIWasmHost
@_spi(OnlyForCLI) import WasmKit
import WasmKitWASI
import WasmKitWASIThreads

// For `kill`/`errno`/`ESRCH` (clearing dead runs' temp folders); not on
// Windows, where the guest has no file system.
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Android)
    import Android
#endif

/// Wasm modules parsed once a process. Parsing is most of a launch (a 29 MB
/// runtime module takes WasmKit 230 to 300 ms on a Mac, longer on a phone),
/// and a parsed `Module` is stateless, instantiated afresh in each store: a
/// reload of the same build, or a second page over the same runtime module,
/// takes the one already parsed. The last two modules parsed are kept.
public enum WasmKitModules {
    /// The features every module here is parsed with: WasmKit's default,
    /// and threads (shared memory and atomics), which `WasmKitRuntime`
    /// enables and a single-threaded module simply doesn't use. (Kept in a
    /// configuration: their type is WasmParser's, which isn't imported here.)
    private static let parsing: EngineConfiguration = {
        var configuration = EngineConfiguration()
        configuration.features.insert(.threads)
        return configuration
    }()

    /// Gives `configuration` the features modules here are parsed with, as
    /// an engine that runs them needs.
    public static func useFeatures(in configuration: inout EngineConfiguration) {
        configuration.features = parsing.features
    }

    private final class Parsed: @unchecked Sendable {
        let lock = NSLock()
        // The most recent last. Array equality is a pointer check for the
        // same buffer, a memcmp otherwise: milliseconds against the parse.
        var entries: [(bytes: [UInt8], module: Module)] = []
        // The views showing a page now (viewOpened, viewClosed).
        var views = 0
    }
    private static let parsed = Parsed()
    private static let kept = 2

    /// How many parsed modules are kept now.
    public static var keptCount: Int {
        parsed.lock.lock()
        defer { parsed.lock.unlock() }
        return parsed.entries.count
    }

    /// Every parsed module dropped: they're kept only so the next launch
    /// needn't parse again, so they go when the system is short of memory
    /// (a memory warning, Android's trim) and when no view shows a page any
    /// more. A running instance keeps what it was made from.
    public static func forget() {
        parsed.lock.lock()
        parsed.entries.removeAll()
        parsed.lock.unlock()
    }

    /// A view that shows pages (Apple's and Android's WasmView) came and
    /// went: when the last goes, the parsed modules go with it.
    public static func viewOpened() {
        parsed.lock.lock()
        parsed.views += 1
        parsed.lock.unlock()
    }

    public static func viewClosed() {
        parsed.lock.lock()
        parsed.views = max(parsed.views - 1, 0)
        if parsed.views == 0 { parsed.entries.removeAll() }
        parsed.lock.unlock()
    }

    /// `bytes` parsed, or the module already parsed from the same bytes.
    public static func module(_ bytes: [UInt8]) throws -> Module {
        parsed.lock.lock()
        if let index = parsed.entries.lastIndex(where: { $0.bytes == bytes }) {
            let entry = parsed.entries.remove(at: index)
            parsed.entries.append(entry)
            parsed.lock.unlock()
            return entry.module
        }
        parsed.lock.unlock()
        // Parsed outside the lock: another thread may parse the same bytes
        // meanwhile, and the later one is kept; both are the same module.
        let module = try parseWasm(bytes: bytes, features: parsing.features)
        parsed.lock.lock()
        parsed.entries.removeAll { $0.bytes == bytes }
        parsed.entries.append((bytes, module))
        if parsed.entries.count > kept { parsed.entries.removeFirst(parsed.entries.count - kept) }
        parsed.lock.unlock()
        return module
    }

    /// Parses `bytes` on a thread of its own, so a launch on the main thread
    /// afterwards finds it parsed: `await WasmKitModules.prepare(bundle.wasm)`
    /// before `load(bundle:)`. A module that fails to parse is left for the
    /// launch to report.
    public static func prepare(_ bytes: [UInt8]) async {
        _ = try? await Task.detached(priority: .userInitiated) { try module(bytes) }.value
    }
}

public enum WasmKitRuntimeError: Error, CustomStringConvertible {
    case launchFailed(String)
    case missingExport(String)

    public var description: String {
        switch self {
        case .launchFailed(let reason): return "WasmKit launch failed: \(reason)"
        case .missingExport(let name): return "WasmKit: no export \(name)"
        }
    }
}

@MainActor
public final class WasmKitRuntime: WasmRuntime {
    /// The host directory the guest sees as its home (/home/app, with
    /// Documents, Library/Application Support and Library/Caches): where its
    /// FileManager directories and UserDefaults are kept. nil gives the guest
    /// none. Read at `launch`.
    public var homeDirectory: String?

    /// The guest's `Bundle.main.bundleIdentifier`. Read at `launch`.
    public var bundleIdentifier: String?

    /// The interpreter's stack for one call into the guest: its frames'
    /// locals and operands (the guest's own stack is in its memory). WAMR's
    /// host gave its interpreter 512 KiB; WasmKit's frames are larger.
    public var stackSize = 2 << 20

    /// Whether WasmKit can run a threaded reactor here: it makes a shared
    /// memory (an address-space reservation with guard pages, and the
    /// signal handling that traps out-of-bounds accesses through them).
    /// A host with a threaded and a single-threaded build of its reactor
    /// asks this to choose.
    public nonisolated static let canRunThreads: Bool = {
        var configuration = EngineConfiguration()
        configuration.features.insert(.threads)
        let engine = Engine(configuration: configuration)
        guard engine.configuration.memoryBoundsChecking == .mprotect else { return false }
        do {
            _ = try SharedMemory(
                engine: engine, type: MemoryType(min: 1, max: 1, shared: true),
                resourceLimiter: DefaultResourceLimiter())
            return true
        } catch {
            return false
        }
    }()

    /// `ISO_WASMKIT_TRACE` in the host's environment: each guest thread's
    /// instance and each swift_ffi import printed as it is made or called,
    /// with the thread it came on.
    nonisolated static let trace = ProcessInfo.processInfo.environment["ISO_WASMKIT_TRACE"] != nil

    private var engine: Engine?
    private var store: Store?
    private var instance: Instance?
    private var memory: Memory?
    private var wasi: WASIBridgeToHost?
    /// This run's private `/tmp` on disk, removed when the runtime goes.
    private var guestTemporaryDirectory: URL?
    private var threads: WASIThreads?
    private var exports: [String: Function] = [:]
    private var pendingDependencies: [String: SwiftFFIDependency] = [:]
    private var ffi: SwiftFFIHostRuntime?
    private var hostImports: WasmHostImports?
    private var linker: WasmDynamicLinker?
    /// The side modules' symbols the main module's `env` imports reach,
    /// looked up when first called (the side module is loaded after the
    /// main module is instantiated).
    private let lateSymbols = LateSymbols()

    /// Stacks for calls into the guest, reused: one is taken for each call
    /// and given back when it returns (a host import may call in again, on
    /// a stack of its own).
    private final class StackBox {
        var stack: ExecutionStack
        init(engine: Engine) { stack = ExecutionStack(engine: engine) }
    }
    private var freeStacks: [StackBox] = []

    /// Threaded instances (and their WASI) stay alive with the process: the
    /// guest's threads may still be using them.
    private static var keptAlive: [AnyObject] = []

    public init() {}

    /// Set before `launch`: the interpreter reports each call of the
    /// runtime module's functions to it (WasmKitFunctionProfile). Slower.
    public var profile: WasmKitFunctionProfile?

    deinit {
        // A single-threaded instance closes its WASI (WasmKit requires it
        // before the bridge goes) and removes its private /tmp with it. A
        // threaded one was kept (see `launch`): its WASI — and so its /tmp,
        // which the still-running guest uses — lives on to the process's end,
        // each run's own directory, so runs still never share one.
        if threads == nil {
            try? wasi?.close()
            if let guestTemporaryDirectory {
                try? FileManager.default.removeItem(at: guestTemporaryDirectory)
            }
        }
    }

    public func installDependencies(prefix: String, _ dependencies: [String: SwiftFFIDependency]) {
        pendingDependencies = dependencies
    }

    // MARK: - Launch

    public func launch(wasm: [UInt8], hostImports: WasmHostImports) throws {
        let launch = try prepareLaunch(wasm: wasm, hostImports: hostImports)
        adopt(try launch.instantiate())
        do {
            try launch.wasi.initialize(instance!)
        } catch {
            throw WasmKitRuntimeError.launchFailed("\(error)")
        }
        WasmLaunchSteps.step("_initialize")
        finishLaunch()
    }

    public func launchOffMain(wasm: [UInt8], hostImports: WasmHostImports) async throws {
        let launch = try prepareLaunch(wasm: wasm, hostImports: hostImports)
        // Jobs and frames the guest asks for meanwhile wait (`schedule`):
        // nothing runs it on this thread until it's launched.
        elsewhere += 1
        defer { leftElsewhere() }
        // The instance, made elsewhere, is this runtime's before `_initialize`
        // runs: the host imports it calls read its memory, on this thread.
        let made = try await Self.offMain { try launch.instantiate() }
        adopt(made)
        let instance = Unchecked(made.instance)
        do {
            try await Self.offMain {
                WasmLaunchSteps.begin()
                try launch.wasi.initialize(instance.value)
                WasmLaunchSteps.step("_initialize")
            }
        } catch {
            throw WasmKitRuntimeError.launchFailed("\(error)")
        }
        finishLaunch()
    }

    /// What `launch` makes before the instance, on the main thread: the
    /// engine, the parsed module (WasmKitModules), WASI, the swift_ffi host
    /// runtime and the imports' bindings.
    private func prepareLaunch(wasm: [UInt8], hostImports: WasmHostImports) throws -> PreparedLaunch {
        self.hostImports = hostImports
        WasmLaunchSteps.begin()
        var configuration = EngineConfiguration(stackSize: stackSize)
        WasmKitModules.useFeatures(in: &configuration)
        let engine = Engine(configuration: configuration, interceptor: profile)
        self.engine = engine
        let module: Module
        do {
            module = try WasmKitModules.module(wasm)
        } catch {
            throw WasmKitRuntimeError.launchFailed("parse: \(error)")
        }
        WasmLaunchSteps.step("parse (or the cached module)")
        let wasi = try makeWASI()
        self.wasi = wasi

        let ffi = SwiftFFIHostRuntime(engine: EngineAdapter(runtime: self))
        ffi.dependencies = pendingDependencies
        ffi.jobScheduler = { [weak self] work in self?.schedule(work) }
        ffi.onJobsDrained = { [weak self] in self?.renderPending() }
        self.ffi = ffi

        let bindings = Bindings(runtime: self, hostImports: hostImports, ffi: ffi)
        let declared = Self.importTypes(module)
        let lateSymbols = self.lateSymbols
        let makeImports: @Sendable (Store) throws -> Imports = { store in
            if WasmKitRuntime.trace {
                print("[wasmkit-trace] instance for a \(Thread.isMainThread ? "main" : "guest") thread")
            }
            var imports = Imports()
            wasi.link(to: &imports, store: store)
            bindings.link(to: &imports, store: store, declared: declared)
            lateSymbols.link(to: &imports, store: store, declared: declared)
            return imports
        }
        let store = Store(engine: engine)
        self.store = store
        return PreparedLaunch(engine: engine, module: module, wasi: wasi, store: store, makeImports: makeImports)
    }

    /// A launch's pieces, handed to the thread that instantiates them (one
    /// thread at a time uses them: the launch waits for it).
    private struct PreparedLaunch: @unchecked Sendable {
        let engine: Engine
        let module: Module
        let wasi: WASIBridgeToHost
        let store: Store
        let makeImports: @Sendable (Store) throws -> Imports

        struct Made: @unchecked Sendable {
            let instance: Instance
            let threads: WASIThreads?
        }

        /// The instance, its imports linked (a threaded reactor's through
        /// its thread group).
        func instantiate() throws -> Made {
            let threaded = module.imports.contains {
                if case .memory(let type) = $0.descriptor { return type.shared }
                return false
            }
            do {
                var threads: WASIThreads?
                let imports: Imports
                if threaded {
                    let group = try WASIThreads(
                        module: module, engine: engine,
                        processControl: .init(
                            terminateAfterMainReturn: { code in
                                fatalError("[wasmkit] the reactor's main thread returned (\(code))")
                            },
                            terminateAfterWorkerFailure: { error in
                                // A trap on a guest thread: as a crash on a
                                // native thread, the process ends.
                                fatalError("[wasmkit] a guest thread trapped: \(error)")
                            }),
                        childImports: makeImports)
                    threads = group
                    imports = try group.makeImports(store: store)
                } else {
                    imports = try makeImports(store)
                }
                WasmLaunchSteps.begin()
                let instance = try module.instantiate(store: store, imports: imports)
                WasmLaunchSteps.step("instantiate")
                return Made(instance: instance, threads: threads)
            } catch {
                throw WasmKitRuntimeError.launchFailed("\(error)")
            }
        }
    }

    /// The instance as this runtime's: its memory, its thread group.
    private func adopt(_ made: PreparedLaunch.Made) {
        instance = made.instance
        threads = made.threads
        profile?.attach(made.instance)
        memory = made.instance.exports[memory: "memory"]
    }

    /// After `_initialize`: a threaded instance kept, the dependencies'
    /// registers called.
    private func finishLaunch() {
        if let threads, let wasi {
            Self.keptAlive.append(threads)
            Self.keptAlive.append(wasi)
            hostImports?.onLog("[wasmkit] threaded reactor: guest threads on")
        }
        WasmLaunchSteps.begin()
        activateDependencies()
        WasmLaunchSteps.step("dependencies' registers")
    }

    /// A value handed to the thread a launch's guest code runs on.
    private struct Unchecked<Value>: @unchecked Sendable {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    /// `work` on a thread of its own (a stack as large as the main
    /// thread's: the host calls a guest makes nest on it), awaited.
    private nonisolated static func offMain<T>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let result = try await withCheckedThrowingContinuation {
            (done: CheckedContinuation<Unchecked<T>, any Error>) in
            let thread = Thread {
                do {
                    done.resume(returning: Unchecked(try work()))
                } catch {
                    done.resume(throwing: error)
                }
            }
            thread.stackSize = 8 << 20
            thread.name = "isomer.wasm-launch"
            thread.start()
        }
        return result.value
    }

    /// Loads `wasm`, a feature linked as a side module (wasm-ld
    /// `--experimental-pic -shared -Bsymbolic`) over the runtime module
    /// `launch` started, into its memory and table, and runs its
    /// constructors. Call it after `launch` and before the feature is
    /// started (`iso_hot_start` calls the side module's entry). The runtime
    /// module must export its table, `__stack_pointer` and its allocator
    /// (see `WasmDynamicLinker`). Not for a threaded runtime.
    public func loadSideModule(wasm: [UInt8]) throws {
        guard let instance, let store else {
            throw WasmKitRuntimeError.launchFailed("loadSideModule before launch")
        }
        try refuseWhileElsewhere("loadSideModule")
        guard threads == nil else {
            throw WasmKitRuntimeError.launchFailed("side modules over a threaded runtime aren't supported")
        }
        do {
            WasmLaunchSteps.begin()
            let linker = try self.linker ?? WasmDynamicLinker(main: instance, store: store)
            self.linker = linker
            lateSymbols.linker = linker
            try linker.load(wasm)
            WasmLaunchSteps.step("side module (its constructors)")
        } catch {
            throw WasmKitRuntimeError.launchFailed("side module: \(error)")
        }
    }

    /// Feature side modules loaded, by their bytes: one opened again
    /// (a page shown anew) reuses its module, not a second copy of it.
    private var featureModules: [[UInt8]: UInt32] = [:]
    /// Side modules loaded that have no entry: loaded once, refused after
    /// (a side module can't be unloaded: its constructors ran and its Swift
    /// metadata is registered, so a retry must not load another copy).
    private var entrylessModules: Set<[UInt8]> = []

    /// Starts a feature in this runtime (docs/roadmap.md, "a root per
    /// feature"): `wasm`, a side module, loaded over the launched runtime
    /// module (or the one already loaded from the same bytes), and its entry
    /// run in a root of its own at `width` × `height` points. Answers the
    /// feature's handle: its frames come to `onFeatureTree` under it, and
    /// the `iso_hot_feature_*` exports take it.
    public func startFeature(sideModule wasm: [UInt8], width: Double, height: Double) throws -> Int32 {
        guard let instance, let store else {
            throw WasmKitRuntimeError.launchFailed("startFeature before launch")
        }
        // Its entry (and a load, for a module not loaded yet) would run
        // guest code beside the constructors running elsewhere.
        try refuseWhileElsewhere("startFeature")
        let entry: UInt32
        if let known = featureModules[wasm] {
            entry = known
        } else if entrylessModules.contains(wasm) {
            throw WasmKitRuntimeError.launchFailed("the side module has no entry (__main_argc_argv)")
        } else {
            let linker = try self.linker ?? WasmDynamicLinker(main: instance, store: store)
            self.linker = linker
            lateSymbols.linker = linker
            let module: WasmDynamicLinker.LoadedModule
            do {
                module = try linker.load(wasm)
            } catch {
                throw WasmKitRuntimeError.launchFailed("side module: \(error)")
            }
            let found: UInt32?
            do {
                found = try linker.tableSlot(for: "__main_argc_argv", in: module)
            } catch {
                entrylessModules.insert(wasm)
                throw WasmKitRuntimeError.launchFailed("the side module's entry: \(error)")
            }
            guard let slot = found else {
                entrylessModules.insert(wasm)
                throw WasmKitRuntimeError.launchFailed("the side module has no entry (__main_argc_argv)")
            }
            entry = slot
            featureModules[wasm] = slot
        }
        let handle = try call("iso_hot_feature_start", [.i32(Int32(bitPattern: entry)), .f64(width), .f64(height)])
        guard let handle = handle?.i32Value, handle != 0 else {
            throw WasmKitRuntimeError.launchFailed("the feature didn't start")
        }
        return handle
    }

    /// Feature modules being loaded off the main thread, by their bytes: a
    /// second page of one module waits for the first's load.
    private var preparingFeatures: [[UInt8]: Task<Void, any Error>] = [:]

    /// The last load off the main thread asked for: each waits for the one
    /// before, so one module loads at a time on the one linker.
    private var loadTail: Task<Void, Never>?

    /// Runs `load` once every load asked for before it has finished.
    private func oneLoadAtATime(_ load: @escaping @MainActor () async throws -> Void) async throws {
        let previous = loadTail
        let task = Task { @MainActor in
            await previous?.value
            try await load()
        }
        loadTail = Task { @MainActor in _ = try? await task.value }
        try await task.value
    }

    private func refuseWhileElsewhere(_ what: String) throws {
        guard elsewhere == 0 else {
            throw WasmKitRuntimeError.launchFailed(
                "\(what) while a side module loads off the main thread: wait for it (whenQuiet, or an async open)")
        }
    }

    /// Loads `wasm`, a feature's side module, as `startFeature` would, its
    /// parse, instantiation and constructors on a thread of their own (as
    /// `loadSideModuleOffMain`), so a page's first open doesn't hold the
    /// main thread; its entry is found here, on the main thread. Nothing for
    /// a module loaded already. `startFeature` then starts it at once.
    public func prepareFeatureOffMain(sideModule wasm: [UInt8]) async throws {
        if featureModules[wasm] != nil || entrylessModules.contains(wasm) { return }
        if let running = preparingFeatures[wasm] {
            try await running.value
            return
        }
        let task = Task { @MainActor in
            try await self.oneLoadAtATime {
                // Loaded by a load before it, meanwhile: nothing to do.
                if self.featureModules[wasm] != nil || self.entrylessModules.contains(wasm) { return }
                try await self.loadFeatureOffMain(wasm)
            }
        }
        preparingFeatures[wasm] = task
        defer { preparingFeatures[wasm] = nil }
        try await task.value
    }

    private func loadFeatureOffMain(_ wasm: [UInt8]) async throws {
        guard let instance, let store else {
            throw WasmKitRuntimeError.launchFailed("startFeature before launch")
        }
        guard threads == nil else {
            throw WasmKitRuntimeError.launchFailed("side modules over a threaded runtime aren't supported")
        }
        let linker = try self.linker ?? WasmDynamicLinker(main: instance, store: store)
        self.linker = linker
        lateSymbols.linker = linker
        elsewhere += 1
        defer { leftElsewhere() }
        let load = Unchecked((linker, wasm))
        let module: WasmDynamicLinker.LoadedModule
        do {
            module = try await Self.offMain { Unchecked(try load.value.0.load(load.value.1)) }.value
        } catch {
            throw WasmKitRuntimeError.launchFailed("side module: \(error)")
        }
        let found: UInt32?
        do {
            found = try linker.tableSlot(for: "__main_argc_argv", in: module)
        } catch {
            entrylessModules.insert(wasm)
            throw WasmKitRuntimeError.launchFailed("the side module's entry: \(error)")
        }
        guard let slot = found else {
            entrylessModules.insert(wasm)
            throw WasmKitRuntimeError.launchFailed("the side module has no entry (__main_argc_argv)")
        }
        featureModules[wasm] = slot
    }

    /// How many side modules are loaded (a feature's started again reuses
    /// its own).
    public var sideModulesLoaded: Int { linker?.loaded.count ?? 0 }

    /// Stops feature `handle`: its root goes; its module stays, for the
    /// same feature started again.
    public func stopFeature(_ handle: Int32) {
        _ = try? call("iso_hot_feature_stop", [.i32(handle)])
    }

    /// Its `loadSideModuleOffMain` leaves the main thread.
    public var loadsSideModulesOffMain: Bool { true }

    /// `loadSideModule` with the side module's parse, instantiation and
    /// constructors on a thread of their own (as `callOffMain` runs an
    /// export): the host calls its constructors make are answered on the
    /// main thread, which waits without blocking; work that comes due
    /// meanwhile waits for it (`elsewhere`).
    public func loadSideModuleOffMain(wasm: [UInt8]) async throws {
        try await oneLoadAtATime { try await self.loadSideModuleOffMainNow(wasm: wasm) }
    }

    private func loadSideModuleOffMainNow(wasm: [UInt8]) async throws {
        guard let instance, let store else {
            throw WasmKitRuntimeError.launchFailed("loadSideModule before launch")
        }
        guard threads == nil else {
            throw WasmKitRuntimeError.launchFailed("side modules over a threaded runtime aren't supported")
        }
        let linker: WasmDynamicLinker
        do {
            linker = try self.linker ?? WasmDynamicLinker(main: instance, store: store)
        } catch {
            throw WasmKitRuntimeError.launchFailed("side module: \(error)")
        }
        self.linker = linker
        lateSymbols.linker = linker
        elsewhere += 1
        defer { leftElsewhere() }
        let load = Unchecked((linker, wasm))
        do {
            try await Self.offMain {
                WasmLaunchSteps.begin()
                try load.value.0.load(load.value.1)
                WasmLaunchSteps.step("side module (its constructors)")
            }
        } catch {
            throw WasmKitRuntimeError.launchFailed("side module: \(error)")
        }
    }

    /// The guest's environment and preopened directories: the host's ISO_*
    /// variables (no token), /tmp, and (with a home directory) /home/app.
    private func makeWASI() throws -> WASIBridgeToHost {
        var environment: [String: String] = [:]
        for (key, value) in ProcessInfo.processInfo.environment
        where GuestAccess.mayRead(environmentVariable: key) {
            environment[key] = value
        }
        var preopens: [WASIBridgeToHost.Preopen] = []
        let files = FileManager.default
        #if os(Windows)
        // WasmKit's WASI opens no directory on Windows (a preopen fails
        // with EACCES): the guest has no file system there.
        let home: String? = nil
        #else
        // A fresh private /tmp per run: one run's temp files never outlive it
        // or reach the next (a shared folder leaked them, most visibly on
        // Linux, whose guest gets no home and so writes only here). A single
        // folder right in the temp directory (no shared parent that another
        // user could own on a shared /tmp), named with this process's pid so a
        // later launch can clear what runs of dead processes left. Removed in
        // `deinit`; owner-only (0700); a failure to make it fails the launch,
        // since the guest must have its /tmp.
        Self.removeOrphanedGuestTemporaries(in: files.temporaryDirectory)
        // A second launch on one runtime isn't a supported pattern, but would
        // leak the first run's folder; remove it first.
        if let previous = guestTemporaryDirectory { try? files.removeItem(at: previous) }
        let temporary = files.temporaryDirectory.appendingPathComponent(
            "isomer-guest-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(
            at: temporary, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guestTemporaryDirectory = temporary
        preopens.append(.init(guestPath: "/tmp", hostPath: temporary.path))
        let home = homeDirectory
        #endif
        if let home, !home.isEmpty {
            // URL's path API, which every Foundation an app may link here
            // has: on Android the Swift SDK's is Isomer's, which has no NS
            // classes (NSString's string API is String's there).
            let homeURL = URL(fileURLWithPath: home, isDirectory: true)
            for made in ["Documents", "Library/Application Support", "Library/Caches"] {
                try? files.createDirectory(
                    at: homeURL.appendingPathComponent(made, isDirectory: true), withIntermediateDirectories: true)
            }
            preopens.append(.init(guestPath: "/home/app", hostPath: home))
            environment["HOME"] = "/home/app"
            environment["XDG_DATA_HOME"] = "/home/app/Library/Application Support"
            environment["XDG_CACHE_HOME"] = "/home/app/Library/Caches"
        }
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            environment["ISOMER_BUNDLE_IDENTIFIER"] = bundleIdentifier
        }
        do {
            return try WASIBridgeToHost(environment: environment, preopens: preopens)
        } catch {
            throw WasmKitRuntimeError.launchFailed("WASI: \(error)")
        }
    }

    #if !os(Windows)
    /// Remove `isomer-guest-<pid>-<uuid>` folders left by runs whose process
    /// is gone — a threaded reactor's (kept to its process's end) and a
    /// crash's. Never a folder of a process that is still running, nor this
    /// process's own. What a build before the per-pid name left (the old
    /// `isomer-guest` folder) is not ours to judge and is left alone; the
    /// system clears its temp directory.
    private static func removeOrphanedGuestTemporaries(in temporary: URL) {
        let files = FileManager.default
        let mine = ProcessInfo.processInfo.processIdentifier
        guard let entries = try? files.contentsOfDirectory(atPath: temporary.path) else { return }
        for entry in entries where entry.hasPrefix("isomer-guest-") {
            // "isomer-guest-<pid>-<uuid>": the pid is the field after the prefix.
            let fields = entry.dropFirst("isomer-guest-".count).split(separator: "-", maxSplits: 1)
            guard let field = fields.first, let pid = Int32(field), pid != mine else { continue }
            // kill(pid, 0) touches nothing: 0 means alive; it fails with ESRCH
            // only when no such process exists (EPERM means alive, not ours).
            if kill(pid, 0) == 0 || errno != ESRCH { continue }
            try? files.removeItem(at: temporary.appendingPathComponent(entry, isDirectory: true))
        }
    }
    #endif

    /// Calls each dependency's register export once, so the guest's proxy
    /// factories exist before its first lookup (the C host's
    /// `swift_ffi_host_activate_dependencies`).
    /// Register exports whose call failed, said once each a process.
    nonisolated(unsafe) private static var reportedRegisterFailures: Set<String> = []

    private func activateDependencies() {
        var seen: Set<String> = []
        for dependency in pendingDependencies.values.sorted(by: { $0.key < $1.key }) {
            let symbol = dependency.registerSymbol
            guard !symbol.isEmpty, seen.insert(symbol).inserted else { continue }
            do {
                try call(symbol, [])
            } catch {
                // A dependency the module wasn't built with (a runtime with
                // no IsomerNetworkHost has no register export for the
                // network hosts every host injects): said once a process,
                // not at every launch.
                if Self.reportedRegisterFailures.insert(symbol).inserted {
                    hostImports?.onLog("[wasmkit] register \(symbol): \(error) (said once)")
                }
            }
        }
    }

    /// Each imported function's declared type, by module and name.
    private static func importTypes(_ module: Module) -> [String: FunctionType] {
        var types: [String: FunctionType] = [:]
        for item in module.imports {
            guard case .function(let index) = item.descriptor,
                let type = module.functionType(at: index)
            else { continue }
            types[item.module + "." + item.name] = type
        }
        return types
    }

    // MARK: - Calls and memory

    @discardableResult
    public func call(_ name: String, _ args: [WasmScalar]) throws -> WasmScalar? {
        guard let instance, let engine else {
            hostImports?.onLog("[wasmkit] call \(name) after the instance is gone")
            return nil
        }
        let function: Function
        if let cached = exports[name] {
            function = cached
        } else {
            guard let found = instance.exports[function: name] else {
                throw WasmKitRuntimeError.missingExport(name)
            }
            exports[name] = found
            function = found
        }
        let box = freeStacks.popLast() ?? StackBox(engine: engine)
        defer { freeStacks.append(box) }
        let results = try function.invoke(args.map(Self.value), on: &box.stack)
        return results.first.map(Self.scalar)
    }

    @discardableResult
    public func callOffMain(_ name: String, _ args: [WasmScalar]) async throws -> WasmScalar? {
        guard let instance, let engine else {
            hostImports?.onLog("[wasmkit] call \(name) after the instance is gone")
            return nil
        }
        let function: Function
        if let cached = exports[name] {
            function = cached
        } else {
            guard let found = instance.exports[function: name] else {
                throw WasmKitRuntimeError.missingExport(name)
            }
            exports[name] = found
            function = found
        }
        let box = freeStacks.popLast() ?? StackBox(engine: engine)
        elsewhere += 1
        defer {
            freeStacks.append(box)
            leftElsewhere()
        }
        let call = Unchecked((function, box, args.map(Self.value)))
        let results = try await Self.offMain { try call.value.0.invoke(call.value.2, on: &call.value.1.stack) }
        return results.first.map(Self.scalar)
    }

    public func readBytes(_ ptr: UInt32, _ len: UInt32) -> [UInt8] {
        guard let memory, len > 0 else { return [] }
        return (try? memory.withUnsafeBufferPointer(offset: UInt(ptr), count: Int(len)) { Array($0) }) ?? []
    }

    public func writeBytes(_ ptr: UInt32, _ bytes: [UInt8]) {
        guard let memory, !bytes.isEmpty else { return }
        _ = try? memory.withUnsafeMutableBufferPointer(offset: UInt(ptr), count: bytes.count) { destination in
            bytes.withUnsafeBytes { destination.copyMemory(from: $0) }
        }
    }

    // MARK: - Jobs and frames

    public func pumpGuestJobs() {
        ffi?.runQueuedJobs()
    }

    public func renderPending() {
        do {
            try call("iso_hot_render_pending", [])
        } catch WasmKitRuntimeError.missingExport {
            _ = try? call("iso_hot_render", [])
        } catch {
            hostImports?.onLog("[wasmkit] render: \(error)")
        }
    }

    /// A tree has been handed to the host and not yet drawn; work that came
    /// due meanwhile waits for the run loop's next update, where the host
    /// lays the tree out (what that layout reports reaches the guest before
    /// its timers do).
    private var treeUndrawn = false
    private var heldWork: [() -> Void] = []
    /// Guest code running off the main thread (`launchOffMain`,
    /// `callOffMain`): work that comes due waits for it too.
    private var elsewhere = 0

    /// False drops what the guest's tasks queue when it comes due: for a
    /// test that compares two runtimes' frames byte for byte, where what a
    /// page draws on its own depends on the time.
    @_spi(Testing) public var runsGuestTasks = true

    private func schedule(_ work: @escaping () -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.runsGuestTasks else { return }
            if self.treeUndrawn || self.elsewhere > 0 {
                self.heldWork.append(work)
            } else {
                work()
            }
        }
    }

    /// Host calls into the guest that came while guest code ran elsewhere
    /// (a page's events, sizes, renders, its close): run, in order, once it
    /// has returned.
    private var quietWork: [@MainActor () -> Void] = []

    public var isBusyElsewhere: Bool { elsewhere > 0 }

    public func whenQuiet(_ work: @escaping @MainActor () -> Void) {
        if elsewhere == 0, quietWork.isEmpty {
            work()
        } else {
            quietWork.append(work)
        }
    }

    /// Guest code that ran elsewhere has returned: the host calls that
    /// waited for it run, then what came due meanwhile (unless a tree is
    /// still undrawn: then after it).
    private func leftElsewhere() {
        elsewhere -= 1
        while elsewhere == 0, !quietWork.isEmpty {
            quietWork.removeFirst()()
        }
        guard elsewhere == 0, !treeUndrawn, !heldWork.isEmpty else { return }
        let held = heldWork
        heldWork = []
        DispatchQueue.main.async {
            for work in held { work() }
        }
    }

    fileprivate func treeDelivered(_ bytes: [UInt8]) {
        hostImports?.onRenderTree(bytes)
        guard !treeUndrawn else { return }
        treeUndrawn = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.treeUndrawn = false
            guard self.elsewhere == 0 else { return }
            let held = self.heldWork
            self.heldWork = []
            for work in held { work() }
        }
    }

    // MARK: - Conversions

    nonisolated static func value(_ scalar: WasmScalar) -> Value {
        switch scalar {
        case .i32(let v): return .i32(UInt32(bitPattern: v))
        case .i64(let v): return .i64(UInt64(bitPattern: v))
        case .f32(let v): return .f32(v.bitPattern)
        case .f64(let v): return .f64(v.bitPattern)
        }
    }

    nonisolated static func scalar(_ value: Value) -> WasmScalar {
        switch value {
        case .i32(let v): return .i32(Int32(bitPattern: v))
        case .i64(let v): return .i64(Int64(bitPattern: v))
        case .f32(let v): return .f32(Float(bitPattern: v))
        case .f64(let v): return .f64(Double(bitPattern: v))
        default: return .i32(0)
        }
    }

    /// The swift_ffi host runtime's view of this engine (it stages strings
    /// and blobs through the guest's allocator and memory).
    private final class EngineAdapter: SwiftFFIWasmEngine {
        /// Weak: work the guest's tasks queued may still be on the main queue
        /// when the runtime goes. It then calls nothing.
        weak var runtime: WasmKitRuntime?
        init(runtime: WasmKitRuntime) { self.runtime = runtime }
        func instantiate(wasm: [UInt8], swiftFFIImports: [SwiftFFIImport]) throws {}
        func call(_ name: String, _ args: [SwiftFFIScalar]) throws -> SwiftFFIScalar? {
            // A trap here (a guest job's) is logged and answers nothing: the
            // swift_ffi runtime's own calls would otherwise end the app on
            // any guest trap.
            MainActor.assumeIsolated {
                guard let runtime else { return nil }
                do {
                    return try runtime.call(name, args)
                } catch {
                    runtime.hostImports?.onLog("[wasmkit] \(name): \(error)")
                    return nil
                }
            }
        }
        func readBytes(_ ptr: UInt32, _ len: UInt32) -> [UInt8] {
            MainActor.assumeIsolated { runtime?.readBytes(ptr, len) ?? [] }
        }
        func writeBytes(_ ptr: UInt32, _ bytes: [UInt8]) {
            MainActor.assumeIsolated { runtime?.writeBytes(ptr, bytes) }
        }
    }
}

// MARK: - Late-bound symbols

/// The main module's `env` function imports nothing else binds: symbols a
/// side module will define (a runtime module linked with
/// `--allow-undefined` imports the app's entry it calls). Each is bound to
/// a thunk that finds the symbol among the loaded side modules' exports when
/// it is first called.
private final class LateSymbols: @unchecked Sendable {
    var linker: WasmDynamicLinker?
    private var resolved: [String: Function] = [:]

    func link(to imports: inout Imports, store: Store, declared: [String: FunctionType]) {
        for (qualified, type) in declared where qualified.hasPrefix("env.") {
            let name = String(qualified.dropFirst(4))
            imports.define(module: "env", name: name, Function(store: store, type: type) { [self] _, args in
                guard let function = self.function(name) else {
                    throw WasmKitRuntimeError.launchFailed(
                        "env.\(name) called before a side module defining it was loaded")
                }
                return try function.invoke(args)
            })
        }
    }

    private func function(_ name: String) -> Function? {
        if let function = resolved[name] { return function }
        let function = linker?.loaded.lazy.compactMap { $0.instance.exports[function: name] }.first
        resolved[name] = function
        return function
    }
}

// MARK: - Host imports

/// The `iso_hot` and `swift_ffi` imports for every store of the instance
/// (the main thread's and each guest thread's). Everything they reach
/// lives on the main thread: called there, they run in place; called on a
/// guest thread, they run on the main thread (posted when they answer
/// nothing, waited for when they do).
private final class Bindings: @unchecked Sendable {
    weak var runtime: WasmKitRuntime?
    let hostImports: WasmHostImports
    let ffi: SwiftFFIHostRuntime
    let standard: [String: SwiftFFIImport]
    /// The patches handed out (the typing signposts' frame numbers).
    let framesDelivered = Counter()

    final class Counter: @unchecked Sendable {
        private var value = 0
        private let lock = NSLock()
        func add() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
    }

    @MainActor
    init(runtime: WasmKitRuntime, hostImports: WasmHostImports, ffi: SwiftFFIHostRuntime) {
        self.runtime = runtime
        self.hostImports = hostImports
        self.ffi = ffi
        var standard: [String: SwiftFFIImport] = [:]
        for item in ffi.standardImports() { standard[item.name] = item }
        self.standard = standard
    }

    /// `body` on the main thread: in place there; from a guest thread
    /// posted (`wait` false: nothing to answer) or waited for.
    private func onMain<T>(wait: Bool, _ fallback: T, _ body: @escaping @MainActor () -> T) -> T {
        if Thread.isMainThread { return MainActor.assumeIsolated(body) }
        if !wait {
            DispatchQueue.main.async { _ = MainActor.assumeIsolated(body) }
            return fallback
        }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
    }

    func link(to imports: inout Imports, store: Store, declared: [String: FunctionType]) {
        func define(_ module: String, _ name: String, _ body: @escaping Function.Implementation) {
            guard let type = declared[module + "." + name] else { return }
            imports.define(module: module, name: name, Function(store: store, type: type, body: body))
        }

        // iso_hot: (formal arguments…, context, error) — read positionally.
        define("iso_hot", "render_tree") { [self] caller, args in
            let bytes = try Self.read(caller, args[0], args[1])
            IsomerTypingSignposts.event("tree-delivered", "frame", self.framesDelivered.add(), bytes: bytes.count)
            _ = onMain(wait: false, ()) { [weak runtime] in runtime?.treeDelivered(bytes) }
            return []
        }
        define("iso_hot", "render_tree_for") { [self] caller, args in
            let handle = Int32(bitPattern: args[0].i32)
            let bytes = try Self.read(caller, args[1], args[2])
            let hostImports = self.hostImports
            _ = onMain(wait: false, ()) { hostImports.onFeatureTree(handle, bytes) }
            return []
        }
        define("iso_hot", "schedule_render_for") { [self] _, args in
            let handle = Int32(bitPattern: args[0].i32)
            let hostImports = self.hostImports
            _ = onMain(wait: false, ()) { hostImports.onFeatureScheduleRender(handle) }
            return []
        }
        define("iso_hot", "log") { [self] caller, args in
            let message = String(decoding: try Self.read(caller, args[0], args[1]), as: UTF8.self)
            let hostImports = self.hostImports
            _ = onMain(wait: false, ()) { hostImports.onLog(message) }
            return []
        }
        define("iso_hot", "epoch_millis") { [self] _, _ in
            [.f64(hostImports.epochMillis().bitPattern)]
        }
        define("iso_hot", "schedule_render") { [self] _, _ in
            let hostImports = self.hostImports
            _ = onMain(wait: false, ()) { hostImports.onScheduleRender() }
            return []
        }
        define("iso_hot", "platform_command") { [self] caller, args in
            let key = String(decoding: try Self.read(caller, args[0], args[1]), as: UTF8.self)
            let value = String(decoding: try Self.read(caller, args[2], args[3]), as: UTF8.self)
            let hostImports = self.hostImports
            _ = onMain(wait: false, ()) { hostImports.onPlatformCommand(key, value) }
            return []
        }
        define("iso_hot", "host_value") { [self] caller, args in
            // Its UTF-8 bytes into the guest's buffer when they fit; the full
            // length (the guest asks again with room), or -1 for none.
            let key = String(decoding: try Self.read(caller, args[0], args[1]), as: UTF8.self)
            let hostImports = self.hostImports
            let answer: String? = onMain(wait: true, nil) { hostImports.hostValue(key) }
            guard let answer else { return [.i32(UInt32(bitPattern: -1))] }
            let bytes = Array(answer.utf8)
            if bytes.count <= Int(args[3].i32) {
                try Self.write(caller, args[2], bytes)
            }
            return [.i32(UInt32(bytes.count))]
        }

        // swift_ffi: the host runtime's handlers, on the main thread.
        for (name, item) in standard {
            let answers = declared["swift_ffi." + name].map { !$0.results.isEmpty } ?? false
            define("swift_ffi", name) { [self] _, args in
                if WasmKitRuntime.trace {
                    print("[wasmkit-trace] swift_ffi.\(name) on \(Thread.isMainThread ? "the main thread" : "a guest thread") \(args)")
                }
                let scalars = args.map(WasmKitRuntime.scalar)
                let handler = item.handler
                let results: [SwiftFFIScalar] = onMain(wait: answers, []) { handler(scalars) }
                _ = self
                return results.map(WasmKitRuntime.value)
            }
        }
    }

    private static func memory(_ caller: borrowing Caller) throws -> Memory {
        guard let memory = caller.instance?.exports[memory: "memory"] else {
            throw WasmKitRuntimeError.launchFailed("the reactor exports no memory")
        }
        return memory
    }

    static func read(_ caller: borrowing Caller, _ pointer: Value, _ length: Value) throws -> [UInt8] {
        let memory = try memory(caller)
        let start = Int(pointer.i32), count = Int(length.i32)
        guard count > 0 else { return [] }
        guard start + count <= memory.byteCount else { return [] }
        return try memory.withUnsafeBufferPointer(offset: UInt(start), count: count) { Array($0) }
    }

    static func write(_ caller: borrowing Caller, _ pointer: Value, _ bytes: [UInt8]) throws {
        let memory = try memory(caller)
        let start = Int(pointer.i32)
        guard !bytes.isEmpty, start + bytes.count <= memory.byteCount else { return }
        try memory.withUnsafeMutableBufferPointer(offset: UInt(start), count: bytes.count) { destination in
            bytes.withUnsafeBytes { destination.copyMemory(from: $0) }
        }
    }
}

// MARK: - Features over a runtime module

/// `launch` then `loadSideModule`: a feature over a runtime module, for
/// `WasmFeatureRuntime`'s side-module bundles.
extension WasmKitRuntime: WasmSideModuleRuntime {}

extension WasmRuntimeModule {
    /// A runtime module interpreted by WasmKit (`WasmKitRuntime`), each
    /// launch a fresh one; `configure` sets one up before its launch (its
    /// home directory, its bundle identifier).
    public static func interpreted(
        name: String, source: WasmModuleSource,
        configure: @escaping @MainActor (WasmKitRuntime) -> Void = { _ in }
    ) -> WasmRuntimeModule {
        WasmRuntimeModule(name: name, source: source) {
            let runtime = WasmKitRuntime()
            configure(runtime)
            return runtime
        }
    }
}

// Pages over one runtime (`WasmPageHost`): features started by handle.
extension WasmKitRuntime: WasmFeatureEngine {}
