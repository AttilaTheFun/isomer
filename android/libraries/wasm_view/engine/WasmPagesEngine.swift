// Wasm pages over one shared runtime on Android (docs/side_modules.md,
// "Pages over one runtime"): Kotlin's `WasmPageHost` (kotlin/.../WasmPageHost.kt)
// drives a `WasmPageHost` (//shared/wasm_host) through these functions, as
// Apple's `WasmPageView` drives one in Swift. The runtime module is launched
// once, on WasmKit, and each page is a side module of its own started as a
// feature with a root of its own. Kotlin names each page by a request number
// of its choosing, so the frames a page draws as it starts, before `open`
// answers, already have somewhere to go.
//
// Called on the main thread, as the reactor engine's functions are; the
// guest's jobs go to libdispatch's main queue, which the main looper drains.

import Foundation
import IsomerFFI
import IsomerWasmHost
import IsomerWasmKitRuntime
import SwiftFFIWasmHost

/// What a page host calls back into: the Kotlin host.
@ExportedInterface(namespace: "wasm_engine")
public protocol WasmPagesHost {
    /// A frame for the page Kotlin opened as `request` (a tree.proto patch;
    /// the first is a whole tree).
    func frame(request: Int32, tree: [UInt8])
    /// Log output: the host's and the guest's.
    func log(message: String)
    /// A setting of the system's a page asks for (`WasmKitHost.hostValue`).
    func hostValue(key: String) -> String
    /// One method call on the app's dependency at `index` (the order they
    /// were added): the argument blob in, the result blob out (empty for Void).
    func dispatchDependency(index: Int32, args: [UInt8]) -> [UInt8]
}

/// One page host, by handle: the app's dependencies and runtime module until
/// the first page opens, then the host, and its open pages by request.
@MainActor
private final class WasmPagesEngine {
    let host: any WasmPagesHost
    var dependencies: [String: SwiftFFIDependency] = [:]
    var runtimeModule: [UInt8] = []
    var ffiPrefix: String?
    var homeDirectory = ""
    var bundleIdentifier = ""
    var moduleBudget = 32
    private(set) var pageHost: WasmPageHost?
    /// The pages open, by Kotlin's request number.
    var pages: [Int32: WasmPage] = [:]
    /// Requests closed while they opened: their page goes as it arrives.
    var closedWhileOpening: Set<Int32> = []

    init(host: any WasmPagesHost) { self.host = host }

    /// The host, made the first time a page opens (with what was set before).
    func running() -> WasmPageHost {
        if let pageHost { return pageHost }
        let configure: @MainActor (WasmKitRuntime) -> Void = { [homeDirectory, bundleIdentifier] runtime in
            if !homeDirectory.isEmpty {
                try? FileManager.default.createDirectory(atPath: homeDirectory, withIntermediateDirectories: true)
                runtime.homeDirectory = homeDirectory
            }
            if !bundleIdentifier.isEmpty { runtime.bundleIdentifier = bundleIdentifier }
        }
        let made = WasmPageHost(
            runtimeModule: runtimeModule,
            engine: {
                let runtime = WasmKitRuntime()
                configure(runtime)
                return runtime
            },
            dependencies: dependencies, ffiModulePrefix: ffiPrefix,
            log: { [host] line in host.log(message: "[wasm-pages] \(line)") })
        made.moduleBudget = moduleBudget
        made.hostValue = { [host] key in
            let value = host.hostValue(key: key)
            return value.isEmpty ? nil : value
        }
        // The host holds the module's bytes from here: Kotlin's copy can go.
        runtimeModule = []
        pageHost = made
        return made
    }

    static var engines: [Int: WasmPagesEngine] = [:]
    static var nextHandle = 1
}

/// A page host for `host`; set its runtime module (`wasmPagesSetRuntimeModule`)
/// and dependencies, then open pages. Returns its handle.
@ExportedFunction(namespace: "wasm_engine")
public func wasmPagesCreate(host: any WasmPagesHost) -> Int {
    MainActor.assumeIsolated {
        let handle = WasmPagesEngine.nextHandle
        WasmPagesEngine.nextHandle += 1
        WasmPagesEngine.engines[handle] = WasmPagesEngine(host: host)
        return handle
    }
}

/// One of the app's swift_ffi dependencies, before the first page opens:
/// installed under `key` in the guest's dictionary, as `wasmKitAddDependency`.
@ExportedFunction(namespace: "wasm_engine")
public func wasmPagesAddDependency(
    handle: Int, index: Int32, key: String, registryKey: String, registerSymbol: String, factory: Bool
) {
    MainActor.assumeIsolated {
        guard let engine = WasmPagesEngine.engines[handle] else { return }
        let host = engine.host
        engine.dependencies[key] = SwiftFFIDependency(key: registryKey, registerSymbol: registerSymbol, factory: factory) { args in
            host.dispatchDependency(index: index, args: args)
        }
    }
}

/// The runtime module the pages run over, before the first page opens: its
/// bytes `wasm`, or the file at `path` (its `length` bytes from `offset`; -1,
/// to its end) when `path` isn't empty, read here so the JVM never holds it.
/// "" when it's set, else why not. `ffiPrefix` names the app's exports (""
/// for none); `homeDirectory` and `bundleIdentifier` (each may be empty) are
/// the guest's /home/app and `Bundle.main.bundleIdentifier`.
@ExportedFunction(namespace: "wasm_engine")
public func wasmPagesSetRuntimeModule(
    handle: Int, wasm: [UInt8], path: String, offset: Int, length: Int, ffiPrefix: String,
    homeDirectory: String, bundleIdentifier: String, moduleBudget: Int32
) -> String {
    MainActor.assumeIsolated {
        guard let engine = WasmPagesEngine.engines[handle] else { return "no page host \(handle)" }
        guard engine.pageHost == nil else { return "a page is open: the runtime module is set" }
        if path.isEmpty {
            engine.runtimeModule = wasm
        } else {
            switch readModule(path: path, offset: offset, length: length) {
            case .success(let bytes): engine.runtimeModule = bytes
            case .failure(let error): return "can't read \(path): \(error)"
            }
        }
        engine.ffiPrefix = ffiPrefix.isEmpty ? nil : ffiPrefix
        engine.homeDirectory = homeDirectory
        engine.bundleIdentifier = bundleIdentifier
        if moduleBudget > 0 { engine.moduleBudget = Int(moduleBudget) }
        return ""
    }
}

/// `length` bytes of the file at `path` from `offset` (-1: to its end).
private func readModule(path: String, offset: Int, length: Int) -> Result<[UInt8], any Error> {
    Result(catching: {
        guard let file = FileHandle(forReadingAtPath: path) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        defer { try? file.close() }
        try file.seek(toOffset: UInt64(max(offset, 0)))
        let data = length < 0 ? try file.readToEnd() ?? Data() : try file.read(upToCount: length) ?? Data()
        return [UInt8](data)
    })
}

/// Opens a page, its side module's bytes `page` or the file at `path` (as
/// `wasmPagesSetRuntimeModule`), as `request`, at `width` × `height` points
/// in its traits (`hClass`/`vClass`: 0 from the size, 1 compact, 2
/// regular). Its module loads off the main thread the first time; its frames
/// go to the host's `frame(request:tree:)` from the first. "" when it's open,
/// else why not ("closed" when Kotlin closed it meanwhile).
@ExportedFunction(namespace: "wasm_engine")
public func wasmPagesOpen(
    handle: Int, request: Int32, page: [UInt8], path: String, offset: Int, length: Int,
    width: Double, height: Double, dark: Bool, hClass: Int32, vClass: Int32
) async -> String {
    await openPage(
        handle: handle, request: request, page: page, path: path, offset: offset, length: length,
        width: width, height: height, dark: dark, hClass: hClass, vClass: vClass)
}

@MainActor
private func openPage(
    handle: Int, request: Int32, page: [UInt8], path: String, offset: Int, length: Int,
    width: Double, height: Double, dark: Bool, hClass: Int32, vClass: Int32
) async -> String {
    guard let engine = WasmPagesEngine.engines[handle] else { return "no page host \(handle)" }
    let bytes: [UInt8]
    if path.isEmpty {
        bytes = page
    } else {
        switch readModule(path: path, offset: offset, length: length) {
        case .success(let read): bytes = read
        case .failure(let error): return "can't read \(path): \(error)"
        }
    }
    let host = engine.host
    do {
        let opened = try await engine.running().open(
            page: bytes, width: width, height: height,
            traits: WasmPageHost.Traits(dark: dark, horizontalSizeClass: hClass, verticalSizeClass: vClass),
            frames: { tree in host.frame(request: request, tree: tree) })
        // Closed, or its host destroyed, while it opened: it goes now.
        if engine.closedWhileOpening.remove(request) != nil || WasmPagesEngine.engines[handle] !== engine {
            opened.close()
            return "closed"
        }
        engine.pages[request] = opened
        return ""
    } catch {
        engine.closedWhileOpening.remove(request)
        return "\(error)"
    }
}

/// A node's event on the page opened as `request`.
@ExportedFunction(namespace: "wasm_engine")
public func wasmPageEvent(handle: Int, request: Int32, id: String, value: String) {
    MainActor.assumeIsolated { WasmPagesEngine.engines[handle]?.pages[request]?.send(id: id, value: value) }
}

/// A field's key (`.onKeyPress`): true when the page took it.
@ExportedFunction(namespace: "wasm_engine")
public func wasmPageKeyEvent(handle: Int, request: Int32, id: String, value: String) -> Bool {
    MainActor.assumeIsolated { WasmPagesEngine.engines[handle]?.pages[request]?.sendKey(id: id, value: value) ?? false }
}

/// The page's size, in points.
@ExportedFunction(namespace: "wasm_engine")
public func wasmPageResize(handle: Int, request: Int32, width: Double, height: Double) {
    MainActor.assumeIsolated { WasmPagesEngine.engines[handle]?.pages[request]?.resize(width: width, height: height) }
}

/// The page's appearance and size classes (0 from the size, 1 compact, 2 regular).
@ExportedFunction(namespace: "wasm_engine")
public func wasmPageTraits(handle: Int, request: Int32, dark: Bool, hClass: Int32, vClass: Int32) {
    MainActor.assumeIsolated {
        guard let page = WasmPagesEngine.engines[handle]?.pages[request] else { return }
        page.setColorScheme(dark: dark)
        page.setSizeClasses(horizontal: hClass, vertical: vClass)
    }
}

/// Whether the page is on screen (a page pushed over, behind a tab or a
/// cover, isn't: it goes to the background, its state kept), and the app's
/// scene phase (0 active, 1 inactive, 2 background).
@ExportedFunction(namespace: "wasm_engine")
public func wasmPageVisibility(handle: Int, request: Int32, shown: Bool, appScenePhase: Int32) {
    MainActor.assumeIsolated {
        guard let page = WasmPagesEngine.engines[handle]?.pages[request] else { return }
        page.isShown = shown
        page.appScenePhase = appScenePhase
    }
}

/// Closes the page opened as `request`: its root goes, its module stays for
/// the page shown again. A page still opening goes as it opens.
@ExportedFunction(namespace: "wasm_engine")
public func wasmPageClose(handle: Int, request: Int32) {
    MainActor.assumeIsolated {
        guard let engine = WasmPagesEngine.engines[handle] else { return }
        if let page = engine.pages.removeValue(forKey: request) {
            page.close()
        } else {
            engine.closedWhileOpening.insert(request)
        }
    }
}

/// The app's export `name` called in the pages' runtime, its `scalars`
/// (little-endian 32-bit words) and `payload` as `wasmKitCall` takes them:
/// how an async dependency answers (`swift_ffi_async_resume`). Then the open
/// pages draw what changed.
@ExportedFunction(namespace: "wasm_engine")
public func wasmPagesCall(handle: Int, name: String, scalars: [UInt8], payload: [UInt8]) {
    MainActor.assumeIsolated {
        guard let host = WasmPagesEngine.engines[handle]?.pageHost else { return }
        var words: [Int32] = []
        var offset = 0
        while offset + 4 <= scalars.count {
            var word: UInt32 = 0
            for byte in 0..<4 { word |= UInt32(scalars[offset + byte]) << UInt32(8 * byte) }
            words.append(Int32(bitPattern: word))
            offset += 4
        }
        host.callExport(name, scalars: words, payload: payload)
    }
}

/// How many pages are open, and how many runtime launches and page modules
/// the host has made: "<open> <launches> <modules>".
@ExportedFunction(namespace: "wasm_engine")
public func wasmPagesStatus(handle: Int) -> String {
    MainActor.assumeIsolated {
        guard let engine = WasmPagesEngine.engines[handle] else { return "" }
        let host = engine.pageHost
        return "\(host?.openPages ?? 0) \(host?.launches ?? 0) \(host?.modulesLoaded ?? 0)"
    }
}

/// Lets the host go: its pages close, and the runtime with them.
@ExportedFunction(namespace: "wasm_engine")
public func wasmPagesDestroy(handle: Int) {
    MainActor.assumeIsolated {
        guard let engine = WasmPagesEngine.engines.removeValue(forKey: handle) else { return }
        for page in engine.pages.values { page.close() }
        engine.pages = [:]
    }
}
