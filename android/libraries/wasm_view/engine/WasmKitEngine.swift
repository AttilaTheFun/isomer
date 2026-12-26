// Android's wasm engine: WasmKit, the Swift interpreter, under the
// platform-free core every native host drives (`WasmFeatureRuntime` over
// `WasmKitRuntime`, //shared/wasm_host). It is compiled into the app's own
// Swift library (one Swift runtime and one libdispatch a process), and its
// Kotlin face is the app's generated bridge: Kotlin's `WasmKitRuntime`
// (kotlin/.../WasmKitRuntime.kt) calls these functions, and implements
// `WasmKitHost` for the reactor's calls back (its frames, logs, and the app's
// dependency dispatch). Kotlin calls in on the main thread, and the guest's
// jobs are posted to libdispatch's main queue, which the main looper drains
// (NativeBridge.watchMainQueue). A launch's heavy steps (parse, instantiate,
// `_initialize`, the first build) run on a thread of their own when Kotlin
// asks for `wasmKitLaunchModuleOffMain`, which it awaits from the main thread
// (`WasmFeatureRuntime.loadOffMain`).

import Foundation
import IsomerFFI
import IsomerWasmHost
import IsomerWasmKitRuntime
import SwiftFFIWasmHost

/// What the running reactor calls back into: the Kotlin host.
@ExportedInterface(namespace: "wasm_engine")
public protocol WasmKitHost {
    /// A fresh serialized render tree (a tree.proto patch).
    func renderTree(tree: [UInt8])
    /// "Render again soon": the host calls `wasmKitRender` at its next frame.
    func scheduleRender()
    /// Guest log output.
    func log(message: String)
    /// A setting of the system's the guest asks for ("reduceMotion": "1" or
    /// "0"); empty for one the host doesn't answer.
    func hostValue(key: String) -> String
    /// One method call on the app's dependency at `index` (the order they
    /// were added): the argument blob in, the result blob out (empty for Void).
    func dispatchDependency(index: Int32, args: [UInt8]) -> [UInt8]
}

/// One reactor's host, by handle: the app's dependencies, then the running
/// core once launched.
@MainActor
private final class WasmKitEngine {
    let host: any WasmKitHost
    var dependencies: [String: SwiftFFIDependency] = [:]
    /// The runtime module side-module bundles run over: its name and source.
    var runtimeModule: (name: String, source: WasmModuleSource)?
    var running: WasmFeatureRuntime?
    /// A launch off the main thread is under way (`launchOffMain`): the
    /// app's calls into the guest that arrive meanwhile (an async
    /// dependency's answer, `wasmKitCall`) wait in `heldCalls` for the
    /// feature, then run in order.
    var launching = false
    var heldCalls: [(WasmFeatureRuntime) -> Void] = []

    init(host: any WasmKitHost) { self.host = host }

    static var engines: [Int: WasmKitEngine] = [:]
    static var nextHandle = 1
}

/// A reactor host for `host`; launch it with `wasmKitLaunch`. Returns its handle.
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitCreate(host: any WasmKitHost) -> Int {
    MainActor.assumeIsolated {
        let handle = WasmKitEngine.nextHandle
        WasmKitEngine.nextHandle += 1
        WasmKitEngine.engines[handle] = WasmKitEngine(host: host)
        return handle
    }
}

/// One of the app's swift_ffi dependencies, before launch: installed under
/// `key` in the guest's dictionary, as the interface `registryKey` names
/// (what the guest's proxy factory is filed under: `swift_ffi_isomer_HTTPHost`);
/// its calls go to the host's `dispatchDependency(index:args:)`.
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitAddDependency(
    handle: Int, index: Int32, key: String, registryKey: String, registerSymbol: String, factory: Bool
) {
    MainActor.assumeIsolated {
        guard let engine = WasmKitEngine.engines[handle] else { return }
        let host = engine.host
        engine.dependencies[key] = SwiftFFIDependency(key: registryKey, registerSymbol: registerSymbol, factory: factory) { args in
            host.dispatchDependency(index: index, args: args)
        }
    }
}

/// Instantiates `wasm` and starts it at `width` × `height` points: "" when it
/// runs, else why it does not. `homeDirectory` (may be empty) is the guest's
/// /home/app; `bundleIdentifier` its `Bundle.main.bundleIdentifier`.
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitLaunch(
    handle: Int, wasm: [UInt8], ffiPrefix: String, homeDirectory: String, bundleIdentifier: String,
    width: Double, height: Double, dark: Bool
) -> String {
    MainActor.assumeIsolated {
        launch(
            handle: handle, bundle: WasmServiceBundle(label: "reactor", wasm: wasm), ffiPrefix: ffiPrefix,
            homeDirectory: homeDirectory, bundleIdentifier: bundleIdentifier, width: width, height: height, dark: dark)
    }
}

/// A module's source as Kotlin hands it over: the file at `path` (its
/// `length` bytes from `offset`; -1, to its end) when `path` isn't empty, so
/// this library reads it and the JVM never holds it (an Android asset is
/// resolved to its APK's range, or a copy, by the Kotlin side); else `wasm`.
private func moduleSource(wasm: [UInt8], path: String, offset: Int, length: Int) -> WasmModuleSource {
    path.isEmpty ? .bytes(wasm) : .file(path: path, offset: offset, length: length < 0 ? nil : length)
}

/// The runtime module side-module bundles run over (`WasmFeatureRuntime.
/// runtimeModule`), before `wasmKitLaunchModule`: named `name`, its bytes
/// `wasm` or the file at `path` (see `moduleSource`), interpreted by WasmKit
/// (the engine's library has no mixed mode's native part).
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitSetRuntimeModule(handle: Int, name: String, wasm: [UInt8], path: String, offset: Int, length: Int) {
    MainActor.assumeIsolated {
        WasmKitEngine.engines[handle]?.runtimeModule = (name, moduleSource(wasm: wasm, path: path, offset: offset, length: length))
    }
}

/// `wasmKitLaunch` for a bundle's module from memory or a file (see
/// `moduleSource`): a reactor when `sideModuleOf` is empty, else a side
/// module over the runtime module of that name (`wasmKitSetRuntimeModule`).
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitLaunchModule(
    handle: Int, label: String, wasm: [UInt8], path: String, offset: Int, length: Int, sideModuleOf: String,
    ffiPrefix: String, homeDirectory: String, bundleIdentifier: String, width: Double, height: Double, dark: Bool
) -> String {
    MainActor.assumeIsolated {
        let bundle = WasmServiceBundle(
            label: label, module: moduleSource(wasm: wasm, path: path, offset: offset, length: length),
            kind: sideModuleOf.isEmpty ? .reactor : .sideModule(runtime: sideModuleOf))
        return launch(
            handle: handle, bundle: bundle, ffiPrefix: ffiPrefix, homeDirectory: homeDirectory,
            bundleIdentifier: bundleIdentifier, width: width, height: height, dark: dark)
    }
}

/// `wasmKitLaunchModule` with the launch's heavy steps (parse, instantiate,
/// `_initialize`, the first build) on a thread of their own, the main thread
/// free meanwhile: Kotlin awaits it from the main thread. "" when it runs,
/// else why not; "destroyed" when the engine went (`wasmKitDestroy`) meanwhile.
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitLaunchModuleOffMain(
    handle: Int, label: String, wasm: [UInt8], path: String, offset: Int, length: Int, sideModuleOf: String,
    ffiPrefix: String, homeDirectory: String, bundleIdentifier: String, width: Double, height: Double, dark: Bool
) async -> String {
    let bundle = WasmServiceBundle(
        label: label, module: moduleSource(wasm: wasm, path: path, offset: offset, length: length),
        kind: sideModuleOf.isEmpty ? .reactor : .sideModule(runtime: sideModuleOf))
    return await launchOffMain(
        handle: handle, bundle: bundle, ffiPrefix: ffiPrefix, homeDirectory: homeDirectory,
        bundleIdentifier: bundleIdentifier, width: width, height: height, dark: dark)
}

@MainActor
private func launchOffMain(
    handle: Int, bundle: WasmServiceBundle, ffiPrefix: String, homeDirectory: String, bundleIdentifier: String,
    width: Double, height: Double, dark: Bool
) async -> String {
    guard let engine = WasmKitEngine.engines[handle] else { return "no engine \(handle)" }
    let core = makeCore(
        engine: engine, ffiPrefix: ffiPrefix, homeDirectory: homeDirectory, bundleIdentifier: bundleIdentifier,
        width: width, height: height, dark: dark)
    engine.launching = true
    await core.loadOffMain(bundle: bundle)
    engine.launching = false
    let held = engine.heldCalls
    engine.heldCalls = []
    guard WasmKitEngine.engines[handle] === engine else {
        core.forceShutdown()
        if !held.isEmpty {
            engine.host.log(message: "[wasmkit] destroyed while launching: \(held.count) call(s) into the guest dropped")
        }
        return "destroyed"
    }
    guard core.engineRuntime != nil else {
        if !held.isEmpty {
            engine.host.log(message: "[wasmkit] launch failed (\(core.status)): \(held.count) call(s) into the guest dropped")
        }
        return core.status
    }
    engine.running = core
    for call in held { call(core) }
    return ""
}

/// Launches `bundle` in the engine at `handle`: "" when it runs, else why not.
@MainActor
private func launch(
    handle: Int, bundle: WasmServiceBundle, ffiPrefix: String, homeDirectory: String, bundleIdentifier: String,
    width: Double, height: Double, dark: Bool
) -> String {
    guard let engine = WasmKitEngine.engines[handle] else { return "no engine \(handle)" }
    let core = makeCore(
        engine: engine, ffiPrefix: ffiPrefix, homeDirectory: homeDirectory, bundleIdentifier: bundleIdentifier,
        width: width, height: height, dark: dark)
    core.load(bundle: bundle)
    guard core.engineRuntime != nil else { return core.status }
    engine.running = core
    return ""
}

/// The feature runtime for the engine's next launch: its engines made with
/// the guest's home and bundle identifier, the runtime module side-module
/// bundles run over, its callbacks, the app's dependencies, its size.
@MainActor
private func makeCore(
    engine: WasmKitEngine, ffiPrefix: String, homeDirectory: String, bundleIdentifier: String,
    width: Double, height: Double, dark: Bool
) -> WasmFeatureRuntime {
    // Each engine made for the feature, a reactor's or the runtime module's:
    // the guest's home and bundle identifier.
    let configure: @MainActor (WasmKitRuntime) -> Void = { runtime in
        if !homeDirectory.isEmpty {
            try? FileManager.default.createDirectory(atPath: homeDirectory, withIntermediateDirectories: true)
            runtime.homeDirectory = homeDirectory
        }
        if !bundleIdentifier.isEmpty { runtime.bundleIdentifier = bundleIdentifier }
    }
    let core = WasmFeatureRuntime(runtime: { _ in
        let runtime = WasmKitRuntime()
        configure(runtime)
        return runtime
    }, log: { [host = engine.host] line in host.log(message: line) })
    if let module = engine.runtimeModule {
        core.runtimeModule = .interpreted(name: module.name, source: module.source, configure: configure)
    }
    core.onTree = { [host = engine.host] bytes in host.renderTree(tree: bytes) }
    core.onScheduleRender = { [host = engine.host] in host.scheduleRender() }
    core.hostValue = { [host = engine.host] key in
        let value = host.hostValue(key: key)
        return value.isEmpty ? nil : value
    }
    core.ffiModulePrefix = ffiPrefix.isEmpty ? nil : ffiPrefix
    core.dependencies = engine.dependencies
    core.setColorScheme(dark: dark)
    core.resize(width: width, height: height)
    return core
}

/// A frame now, if the guest has one to build (the host's scheduled render).
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitRender(handle: Int) {
    MainActor.assumeIsolated { WasmKitEngine.engines[handle]?.running?.pumpRender() }
}

@ExportedFunction(namespace: "wasm_engine")
public func wasmKitResize(handle: Int, width: Double, height: Double) {
    MainActor.assumeIsolated { WasmKitEngine.engines[handle]?.running?.resize(width: width, height: height) }
}

/// The app's scene phase: 0 active, 1 inactive, 2 background.
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitSetScenePhase(handle: Int, phase: Int32) {
    MainActor.assumeIsolated { WasmKitEngine.engines[handle]?.running?.setScenePhase(phase) }
}

@ExportedFunction(namespace: "wasm_engine")
public func wasmKitSetColorScheme(handle: Int, dark: Bool) {
    MainActor.assumeIsolated { WasmKitEngine.engines[handle]?.running?.setColorScheme(dark: dark) }
}

/// A node's event (a tap, an edit) by id.
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitEvent(handle: Int, id: String, value: String) {
    MainActor.assumeIsolated { WasmKitEngine.engines[handle]?.running?.send(id: id, value: value) }
}

/// A WasmView came or went (WasmKitModules: the parsed modules go with the
/// last one).
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitViewOpened() {
    WasmKitModules.viewOpened()
}

@ExportedFunction(namespace: "wasm_engine")
public func wasmKitViewClosed() {
    WasmKitModules.viewClosed()
}

/// The system is short of memory (Android's trim): the parsed modules go,
/// which only spare the next launch its parse.
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitForgetModules() {
    WasmKitModules.forget()
}

/// A field's key (`.onKeyPress`) by node id: true when the page took it, so
/// the field doesn't type it.
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitKeyEvent(handle: Int, id: String, value: String) -> Bool {
    MainActor.assumeIsolated { WasmKitEngine.engines[handle]?.running?.sendKey(id: id, value: value) ?? false }
}

/// The app's export `name` called with `scalars` (little-endian Int32s) and,
/// when `payload` is not empty, the payload staged in the guest's memory as a
/// trailing (pointer, length): how an async dependency answers
/// (`swift_ffi_async_resume`). Then a frame. While a launch off the main
/// thread is under way it waits for the feature (`heldCalls`): an answer to a
/// request the guest made as it started would otherwise be lost.
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitCall(handle: Int, name: String, scalars: [UInt8], payload: [UInt8]) {
    MainActor.assumeIsolated {
        guard let engine = WasmKitEngine.engines[handle] else { return }
        if let core = engine.running {
            call(core, name: name, scalars: scalars, payload: payload, host: engine.host)
        } else if engine.launching {
            engine.heldCalls.append { core in call(core, name: name, scalars: scalars, payload: payload, host: engine.host) }
        }
    }
}

/// The app's export `name` called in `core`'s guest (see `wasmKitCall`), then
/// its jobs run and a frame.
@MainActor
private func call(_ core: WasmFeatureRuntime, name: String, scalars: [UInt8], payload: [UInt8], host: any WasmKitHost) {
    guard let runtime = core.engineRuntime else { return }
    var arguments: [WasmScalar] = []
    var offset = 0
    while offset + 4 <= scalars.count {
        var word: UInt32 = 0
        for byte in 0..<4 { word |= UInt32(scalars[offset + byte]) << UInt32(8 * byte) }
        arguments.append(.i32(Int32(bitPattern: word)))
        offset += 4
    }
    do {
        if !payload.isEmpty {
            let pointer = try runtime.call("swift_ffi_alloc", [.i32(Int32(payload.count))])?.u32Value ?? 0
            runtime.writeBytes(pointer, payload)
            arguments += [.i32(Int32(bitPattern: pointer)), .i32(Int32(payload.count))]
        } else {
            arguments += [.i32(0), .i32(0)]
        }
        try runtime.call(name, arguments)
    } catch {
        host.log(message: "[wasmkit] \(name): \(error)")
    }
    runtime.pumpGuestJobs()
    core.render()
}

/// Tears the reactor down; the handle is gone.
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitDestroy(handle: Int) {
    MainActor.assumeIsolated {
        WasmKitEngine.engines[handle]?.running?.forceShutdown()
        WasmKitEngine.engines[handle] = nil
    }
}

// MARK: - Dispatch's main queue

// WasmKit posts the guest's jobs to `DispatchQueue.main` (the Swift SDK's
// own libdispatch, linked into this library). Nothing in an Android process
// drains it, so the Kotlin side watches its wake handle (an eventfd) on the
// main looper and drains it when it fires, as CoreFoundation's run loop does
// on Linux.
#if hasFeature(Extern)
@_extern(c, "_dispatch_get_main_queue_handle_4CF")
private func _dispatchMainQueueHandle() -> Int32
@_extern(c, "_dispatch_main_queue_callback_4CF")
private func _dispatchMainQueueCallback(_ message: UnsafeMutableRawPointer?)
@_extern(c, "read")
private func _readHandle(_ handle: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int
@_extern(c, "poll")
private func _pollHandles(_ handles: UnsafeMutableRawPointer?, _ count: UInt, _ timeout: Int32) -> Int32
#endif

/// C's `struct pollfd`.
private struct _PollHandle {
    var fd: Int32
    var events: Int16
    var revents: Int16
}

private func _awaitWake(_ handle: Int32) -> Bool {
    guard handle >= 0 else { return false }
    #if hasFeature(Extern)
    var poll = _PollHandle(fd: handle, events: 0x1 /* POLLIN */, revents: 0)
    var failures = 0
    while withUnsafeMutablePointer(to: &poll, { _pollHandles($0, 1, -1) }) <= 0 {
        // Interrupted (EINTR): again; anything else, often, ends the watch.
        failures += 1
        if failures > 1000 { return false }
    }
    // POLLERR, POLLHUP, POLLNVAL: the handle is gone.
    if poll.revents & 0x38 != 0 { return false }
    var counter: UInt64 = 0
    _ = withUnsafeMutableBytes(of: &counter) { _readHandle(handle, $0.baseAddress, $0.count) }
    return true
    #else
    return false
    #endif
}

/// The main queue's wake handle, readable while work is queued (-1: none).
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitMainQueueHandle() -> Int32 {
    #if hasFeature(Extern)
    return _dispatchMainQueueHandle()
    #else
    return -1
    #endif
}

/// Runs the work queued on the main queue (on the main thread).
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitDrainMainQueue() {
    #if hasFeature(Extern)
    _dispatchMainQueueCallback(nil)
    #endif
}

/// Waits, blocking natively in poll(2), until the main queue's wake handle
/// (an eventfd) fires, then clears it (its counter read with read(2)), so
/// the caller can post the drain. Native, not Java's Os.poll/Os.read, which
/// a host may not implement (apksim's). False when there is no handle, or
/// it was closed: the watching thread ends. Off the main thread.
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitAwaitMainQueue() -> Bool {
    #if hasFeature(Extern)
    return _awaitWake(_dispatchMainQueueHandle())
    #else
    return false
    #endif
}

/// Queues a no-op on the main queue from another thread, which signals its
/// wake handle: the main-thread wake's startup check (MainThreadWake.kt).
@ExportedFunction(namespace: "wasm_engine")
public func wasmKitProbeMainQueue() {
    DispatchQueue.global().async { DispatchQueue.main.async {} }
}
