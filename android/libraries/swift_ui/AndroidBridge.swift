// The Android host bridge, expressed as a swift_ffi surface.
//
// Kotlin implements `AndroidHost` (an object expression in NativeBridge.kt)
// and passes it into `nativeStart`; Swift calls back out through the
// generated JNI foreign proxy, and the main thread drives the runtime through
// the exported functions (under either renderer: the SwiftGPU one's GL
// context is current there, MainThreadGLSurface.kt). This replaces the ~500 lines of hand-written JNI
// (cached jmethodIDs, packed-jlong returns, version-script exports) that
// previously carried the same surface.

internal import SwiftUI
internal import IsomerSwiftUI
import ImageIO
package import IsomerFFI
internal import IsomerNetworkHost
internal import IsomerLocationHost
import Synchronization
@_spi(ExperimentalCustomExecutors) import _Concurrency
@_spi(ExperimentalScheduling) import _Concurrency

#if canImport(SwiftGPU)
import IsomerMetalGLES
import SwiftGPU
import IsomerGPURenderer
#endif

@ExportedStruct
package struct TextMetrics {
    public let width: Double
    public let height: Double
}

@ExportedStruct
package struct ImageInfoValue {
    /// 0 loading, 1 ready, 2 failed.
    public let state: Int32
    public let width: Double
    public let height: Double
}

/// The Kotlin side of the host bridge. Under the SwiftGPURenderer drawing —
/// chrome included — stays in Swift (`nativeRender` returns an empty draw
/// list); measurement, app-authored representables (`syncHostViews`), and
/// services call up. Under the JetpackComposeRenderer the serialized tree
/// arrives through `renderTree`.
@ExportedInterface
package protocol AndroidHost {
    /// `family`: `Font.custom`'s name ("" for the system's font).
    func measureText(text: String, fontSize: Double, weight: Int32, family: String, wrapWidth: Double) -> TextMetrics
    func imageInfo(source: String, isRemote: Bool) -> ImageInfoValue
    func openURL(url: String)
    func platformCommand(key: String, value: String)
    func beginTextInput(text: String, x: Double, y: Double, width: Double, height: Double, fontSize: Double)
    func endTextInput()
    func syncHostViews(viewsJSON: String)
    /// Rasterize content for the SwiftGPU renderer (spec JSON in, [w u32]
    /// [h u32][premultiplied RGBA8...] out; empty when unavailable).
    func rasterize(spec: String) -> [UInt8]
    /// JetpackComposeRenderer path: render the serialized view tree (the
    /// tree.proto message) as composables. Unused under the SwiftGPURenderer.
    func renderTree(tree: [UInt8])
    /// An encoded picture's bytes for `source` (`IsomerImages`), decoded off
    /// the main thread; empty bytes forget it.
    func registerImage(source: String, bytes: [UInt8])
    /// ImageIO's thumbnail: decode `bytes` for `source` NOW, on the calling
    /// thread (any thread), no larger than `maxPixelSize` (0: whole),
    /// upright when `transform`; returns the decoded size (state 1) or
    /// failure (state 2).
    func decodeImage(source: String, bytes: [UInt8], maxPixelSize: Int32, transform: Bool) -> ImageInfoValue
    /// Device pixels per point.
    func displayScale() -> Double
    /// Main-actor work was queued (a `Task { @MainActor in }` body, an
    /// awaited service answer resuming): call `nativeRunMainJobs` on the
    /// thread that owns the runtime, then render.
    func scheduleMainJobs()
    /// A timed job (`Task.sleep`) is waiting: call `nativeRunMainJobs` on
    /// the runtime's thread after `milliseconds`, when it will be due.
    func scheduleMainJobsAfter(milliseconds: Int32)
    /// The app's window as it is on screen, a PNG (`IsomerScreenshot`);
    /// empty when it can't be taken.
    func captureScreen() async -> [UInt8]
    /// A value the host holds, read now (HostBridge's `hostValue`:
    /// "pasteboard", "package.installed:<id>"…); empty for none.
    func hostValue(key: String) -> String
    /// Something the host does and answers when done (HostBridge's
    /// `hostRequest`: "package.install"…).
    func hostRequest(key: String, value: String) async -> String
}

/// The active host, installed by `nativeStart`. The generated foreign proxy
/// holds a JNI global ref to the Kotlin object for as long as Swift keeps
/// this reference.
nonisolated(unsafe) var androidHost: (any AndroidHost)?

/// Display name of the renderer `nativeStart` bound (for the System screen).
package nonisolated(unsafe) var _boundRendererName = "None"

/// Bridge calls shared with the IsomerBridge module.
package enum _AndroidBridgeCalls {
    public static func openURL(_ url: String) {
        androidHost?.openURL(url: url)
    }
}

// MARK: - Exports (Kotlin -> Swift)

// The app's synthesized @main entry point, run once to install the App into
// the Runtime: called through application_main.c, which finds it in this
// library or as the app's library registered it.
@_extern(c, "iso_android_run_main")
func _application_main() -> Int32

#if canImport(SwiftGPU)
/// The process's GL devices for SwiftGPU on Android: swift_gpu's Metal
/// device over Isomer's Metal on OpenGL ES 3.1 (the backend every view on
/// the context shares, GLESContextBackend's), or, on a device without OpenGL
/// ES 3.1 (API 23 allows one: IsomerEGL then made an OpenGL ES 2 context),
/// swift_gpu's OpenGL ES 2 device, drawing into the window directly.
///
/// The devices are the GL context's: the process's one (Kotlin's IsomerEGL),
/// which every view's window surface shares and which outlives activities
/// (a rotation keeps it, and the devices and textures with it). It is made
/// again only when lost (or its display torn down in the background): a
/// frame notices the new context's generation (`check`) and the devices are
/// made again for it, a new Metal backend and device among them, and the
/// renderer its textures (`deviceGeneration`).
final class AndroidGL {
    static let shared = AndroidGL()

    /// Metal's device; nil on OpenGL ES 2.
    private(set) var metal: MetalGPUDevice?
    /// The OpenGL ES 2 device, where there is no OpenGL ES 3.1.
    private(set) var es2: GLESGPUDevice?
    /// The GL context the devices are for, and its number.
    private var context: UnsafeMutableRawPointer?
    private var contextGeneration = -1
    /// Bumped when the devices are new: the renderer's cached textures were
    /// the old ones'.
    private(set) var deviceGeneration = 0
    /// What `nativeStart` reports (the System screen, logs).
    var backendName: String { metal != nil ? "Metal (OpenGL ES 3.1)" : "OpenGL ES 2" }

    /// The devices for the current context, made when it is new (a context
    /// must be current).
    func check() {
        let current = _eglGetCurrentContext()
        guard current != nil, metal == nil && es2 == nil || current != context || glContextGeneration != contextGeneration
        else { return }
        let first = metal == nil && es2 == nil
        context = current
        contextGeneration = glContextGeneration
        let (backend, made) = GLESContextBackend.current(generation: glContextGeneration)
        if backend != nil {
            if made || metal == nil { metal = MetalGPUDevice() }
            es2 = nil
        } else {
            metal = nil
            es2 = GLESGPUDevice()
        }
        if !first {
            deviceGeneration += 1
            androidLog("SwiftGPU: a new GL context, on \(backendName)")
        }
    }
}

/// An IsomerView's window: its number among the process's surfaces (Kotlin's
/// IsomerEGL numbers them), its size and scale, and the Metal surface it is
/// in the registry.
final class GLESViewSurface {
    let id: Int32
    var widthPx = 0
    var heightPx = 0
    var displayScale: Double = 1
    private var window: MetalWindowSurface?

    init(id: Int32) {
        self.id = id
    }

    /// Its Metal surface on `device`, made again for a new one.
    func window(on device: MetalGPUDevice) -> MetalWindowSurface {
        if let window, window.device === device { return window }
        let made = MetalWindowSurface(surface: id, device: device) { [weak self] in
            guard let self, self.widthPx > 0, self.heightPx > 0 else { return nil }
            return (self.widthPx, self.heightPx)
        }
        window = made
        return made
    }

    var metalWindow: MetalWindowSurface? { window }
}

/// The SwiftGPU renderer's surface on Android, driven on the main thread
/// (frames render inside nativeRenderSurface): the IsomerView drawing now
/// (`drawing`), on the process's devices. Each IsomerView has its own window
/// and draws the one app into it; two at once share the devices, the Metal
/// backend and its resources, each frame copied into its own window.
final class GLESRendererSurface: SwiftGPURendererSurface {
    static let shared = GLESRendererSurface()

    private(set) var views: [Int32: GLESViewSurface] = [:]
    /// The view whose frame is being drawn (the last one to draw).
    var drawing: Int32 = 0

    func view(_ id: Int32) -> GLESViewSurface {
        if let view = views[id] { return view }
        let made = GLESViewSurface(id: id)
        views[id] = made
        if drawing == 0 { drawing = id }
        return made
    }

    /// A view gone: its window leaves the registry.
    func remove(_ id: Int32) {
        views[id] = nil
        GLESSurfaceRegistry.shared.remove(id)
        if drawing == id { drawing = views.keys.min() ?? 0 }
    }

    private var current: GLESViewSurface? { views[drawing] }

    var displayScale: Double { current?.displayScale ?? 1 }
    var device: GPUDevice {
        if let metal = AndroidGL.shared.metal { return metal }
        return AndroidGL.shared.es2!
    }
    var deviceGeneration: Int { AndroidGL.shared.deviceGeneration }
    var backendName: String { AndroidGL.shared.backendName }

    func beginFrame(clear: GPUColor, width: Double, height: Double) -> GPURenderPass? {
        AndroidGL.shared.check()
        guard let view = current else { return nil }
        if let metal = AndroidGL.shared.metal { return view.window(on: metal).beginFrame(clear: clear) }
        return AndroidGL.shared.es2?.beginFrame(widthPx: view.widthPx, heightPx: view.heightPx, clear: clear)
    }

    func finishDrawing() {
        current?.metalWindow?.present()
    }

    func endFrame() {
        if AndroidGL.shared.metal != nil {
            current?.metalWindow?.present()
        } else {
            AndroidGL.shared.es2?.endFrame()
        }
    }
}

@_extern(c, "eglGetCurrentContext")
private func _eglGetCurrentContext() -> UnsafeMutableRawPointer?
#endif

/// The GL context IsomerEGL made last, by number: a new one is new even when
/// EGL gives it a destroyed one's pointer.
nonisolated(unsafe) var glContextGeneration = 0

/// An IsomerView's window (`surface`, IsomerEGL's number for it): its
/// device-pixel size and density, for the SwiftGPU renderer.
@ExportedFunction
package func nativeSurfaceChanged(surface: Int32, widthPx: Int32, heightPx: Int32, density: Double, contextGeneration: Int32) {
    glContextGeneration = Int(contextGeneration)
    #if canImport(SwiftGPU)
    let view = GLESRendererSurface.shared.view(surface)
    view.widthPx = Int(widthPx)
    view.heightPx = Int(heightPx)
    view.displayScale = density
    AndroidGL.shared.check()
    #endif
}

/// An IsomerView gone (detached from its window): its window's state goes.
@ExportedFunction
package func nativeSurfaceRemoved(surface: Int32) {
    #if canImport(SwiftGPU)
    GLESRendererSurface.shared.remove(surface)
    #endif
}

/// Renders a frame into the IsomerView `surface`'s window (its window
/// surface current): what its GL frame does.
@ExportedFunction
package func nativeRenderSurface(surface: Int32) -> [UInt8] {
    #if canImport(SwiftGPU)
    GLESRendererSurface.shared.drawing = surface
    #endif
    return nativeRender()
}

// MARK: - Swift concurrency

// Swift concurrency's platform executors on Android are Dispatch's queues,
// and nothing drains the main one in an Android process (the main thread
// runs a Looper). Install an executor FACTORY (Swift 6.3) that routes every
// job — the MainActor's, the global executor's, resumed continuations' —
// into a queue the host drains on its runtime thread (`nativeRunMainJobs`),
// so `Task { @MainActor in }`, `MainActor.run`, `.task {}` bodies and the
// continuations of awaited platform services actually run. Single-threaded
// like the wasm executor in swift_ffi: async work that must block (network,
// disk) lives behind the injected services, which run on host threads.
final class AndroidHostExecutor: MainExecutor, TaskExecutor, @unchecked Sendable {
    static let shared = AndroidHostExecutor()

    func enqueue(_ job: consuming ExecutorJob) {
        let unowned = UnownedJob(job)
        mainJobs.withLock { $0.append(unowned) }
        androidHost?.scheduleMainJobs()
    }

    var isMainExecutor: Bool { true }
    func run() throws {}
    func runUntil(_ condition: () -> Bool) throws {}
    func stop() {}
    func checkIsolated() {}
    func asUnownedSerialExecutor() -> UnownedSerialExecutor { UnownedSerialExecutor(ordinary: self) }
}

/// Timed jobs (`Task.sleep`, timeouts) wait here with the time they are due;
/// the host is asked to drain again then (`scheduleMainJobsAfter`), and the
/// drain runs those that are due. Without this the stdlib has no executor to
/// hand a delayed job to, and traps.
extension AndroidHostExecutor: SchedulingExecutor {
    func enqueue<C: Clock>(_ job: consuming ExecutorJob, after delay: C.Duration,
                           tolerance: C.Duration?, clock: C) {
        let unowned = UnownedJob(job)
        var milliseconds: Int64 = 0
        if let duration = delay as? Duration {
            let (seconds, attoseconds) = duration.components
            milliseconds = seconds &* 1000 &+ (attoseconds + 999_999_999_999_999) / 1_000_000_000_000_000
        }
        let wait = max(0, milliseconds)
        let due = ContinuousClock.now.advanced(by: .milliseconds(wait))
        timedJobs.withLock { $0.append((unowned, due)) }
        armTimedWake()
    }
}

/// When the looper is set to run main jobs next for the timed ones (nil:
/// no wake pending).
private let armedWake = Mutex<ContinuousClock.Instant?>(nil)

/// Keeps one looper wake set for the soonest timed job. The looper's delayed
/// callbacks can land a hair before a job's deadline (millisecond rounding);
/// every run re-arms for what is still waiting, so a job is never left
/// without a wake.
private func armTimedWake() {
    let now = ContinuousClock.now
    guard let soonest = timedJobs.withLock({ $0.map(\.due).min() }) else { return }
    let arm = armedWake.withLock { armed -> Bool in
        if let armed, armed > now, armed <= soonest { return false }
        armed = soonest
        return true
    }
    guard arm else { return }
    let (seconds, attoseconds) = (soonest - now).components
    let milliseconds = max(0, seconds &* 1000 &+ (attoseconds + 999_999_999_999_999) / 1_000_000_000_000_000)
    androidHost?.scheduleMainJobsAfter(milliseconds: Int32(clamping: milliseconds + 1))
}

struct AndroidExecutorFactory: ExecutorFactory {
    static var mainExecutor: any MainExecutor { AndroidHostExecutor.shared }
    static var defaultExecutor: any TaskExecutor { AndroidHostExecutor.shared }
}

private let mainJobs = Mutex<[UnownedJob]>([])
private let timedJobs = Mutex<[(job: UnownedJob, due: ContinuousClock.Instant)]>([])
private nonisolated(unsafe) var executorInstalled = false

private func installMainExecutorHook() {
    guard !executorInstalled else { return }
    executorInstalled = true
    _createExecutors(factory: AndroidExecutorFactory.self)
}

/// Runs the queued main-actor jobs (on the runtime thread). Returns whether
/// any ran, so the caller knows to render.
@ExportedFunction
package func nativeRunMainJobs() -> Bool {
    var ran = false
    while true {
        // Timed jobs whose delay is up join the queue, soonest first.
        let now = ContinuousClock.now
        let due = timedJobs.withLock { timed -> [UnownedJob] in
            let ready = timed.filter { $0.due <= now }.sorted { $0.due < $1.due }.map(\.job)
            timed.removeAll { $0.due <= now }
            return ready
        }
        if !due.isEmpty { mainJobs.withLock { $0.append(contentsOf: due) } }
        let batch = mainJobs.withLock { jobs -> [UnownedJob] in
            defer { jobs.removeAll() }
            return jobs
        }
        if batch.isEmpty {
            armTimedWake()
            return ran
        }
        ran = true
        for job in batch {
            job.runSynchronously(on: AndroidHostExecutor.shared.asUnownedSerialExecutor())
        }
    }
}

// MARK: - Dispatch's main queue

// `DispatchQueue.main` is the Swift SDK's own Dispatch here (Apple's
// open-source libdispatch; Isomer adds none of its own). Nothing in an
// Android process drains its main queue, so the host watches the queue's
// wake handle (an eventfd) on the main looper and drains it when it fires,
// as CoreFoundation's run loop does on Linux.
#if hasFeature(Extern)
@_extern(c, "_dispatch_get_main_queue_handle_4CF")
private func _dispatchMainQueueHandle() -> Int32
@_extern(c, "_dispatch_main_queue_callback_4CF")
private func _dispatchMainQueueCallback(_ message: UnsafeMutableRawPointer?)
#endif

/// The main queue's wake handle, readable while work is queued (-1: none).
@ExportedFunction
package func nativeMainQueueHandle() -> Int32 {
    #if hasFeature(Extern)
    return _dispatchMainQueueHandle()
    #else
    return -1
    #endif
}

/// Runs the work queued on the main queue (on the main thread, which the
/// queue belongs to).
@ExportedFunction
package func nativeDrainMainQueue() {
    #if hasFeature(Extern)
    _dispatchMainQueueCallback(nil)
    #endif
}

@ExportedFunction
package func nativeStart(host: any AndroidHost, renderer: String, width: Double, height: Double) {
    PlatformBridges.current = AndroidPlatformBridge()
    // A host entry point: the host calls it on the thread the main
    // executor drains, which is where views live.
    MainActor.assumeIsolated {
        androidHost = host
        // Foundation's networking: what the Kotlin runtime injected (or
        // handed to installIsomerNetworkHosts already).
        installInjectedNetworkHosts()
        // SecureStore: what an app injected over the runtime's own (handed
        // to installIsomerSecureStore already).
        installInjectedSecureStore()
        // CoreLocation's provider: what an app injected over the runtime's
        // own (handed to installIsomerLocationHost already).
        installInjectedLocationHost()
        installMainExecutorHook()
        Runtime.shared.displayScale = host.displayScale()
        // ImageIO decodes on whatever thread asks (the host's JNI attaches it).
        _ImageIOHost.decode = { source, bytes, maxPixelSize, transform in
            guard let info = androidHost?.decodeImage(
                source: source, bytes: bytes, maxPixelSize: Int32(maxPixelSize), transform: transform),
                info.state == 1 else { return nil }
            return (Int(info.width), Int(info.height))
        }
        _ImageIOHost.release = { source in androidHost?.registerImage(source: source, bytes: []) }
        if Runtime.shared.host == nil {
            _ = _application_main()
        }
        androidLog("nativeStart \(renderer) \(width)x\(height)")
        if renderer == "jetpackCompose" {
            _boundRendererName = "Jetpack Compose"
            Renderer.bind(JetpackComposeRenderer { androidHost?.renderTree(tree: $0) })
            Runtime.shared.start(host: AndroidHostBridge(), width: width, height: height)
            _isoDriveAttach("Android", "Compose")
            return
        }
        #if canImport(SwiftGPU)
        // The self-drawing renderer: SwiftGPU draws on the main thread; Kotlin
        // keeps the services half (measurement, raster, IME, host views).
        AndroidGL.shared.check()
        let surface = GLESRendererSurface.shared
        let gpuRenderer = SwiftGPURenderer(services: AndroidHostBridge(), surface: surface)
        _boundRendererName = "SwiftGPU"
        androidLog("SwiftGPU on \(surface.backendName)")
        Renderer.bind(gpuRenderer)
        #if canImport(SwiftMap)
        Renderer.hostRendersMaps = true  // `Map` draws real SwiftMap tiles
        #endif
        Runtime.shared.start(host: gpuRenderer, width: width, height: height)
        _isoDriveAttach("Android", "OpenGL")
        #else
        #error("HostDrawnRenderer has been removed; SwiftGPU is now the only self-drawing renderer. Link swift_gpu (OpenGL ES) for Android — see docs/renderer_layers.md")
        #endif
    }
}

/// Renders a frame. The self-drawing renderer (SwiftGPU) draws HERE on the GL
/// thread through swift_gpu; the component-system renderer (Jetpack Compose)
/// ships its tree via `renderTree`. Either way there is no draw list to hand
/// back — the old host-drawn op-buffer path was removed with HostDrawnRenderer.
@ExportedFunction
package func nativeRender() -> [UInt8] {
    // A host entry point: the host calls it on the thread the main
    // executor drains, which is where views live.
    return MainActor.assumeIsolated {
        // The process's root: when it asked for a frame, or when no scene
        // did (the host's own reasons: a resize, an event of its own), as
        // always; not for a frame only a scene asked for.
        let scenesAsked = androidScenes.values.contains { $0.state.renderScheduled }
        if AndroidHostState.shared.renderScheduled || !scenesAsked {
            AndroidHostState.shared.renderScheduled = false
            Runtime.shared.renderFrame()
        }
        // And each scene by key that asked for a frame: the host's one
        // frame loop drives them all.
        for scene in androidScenes.values where scene.state.renderScheduled {
            scene.state.renderScheduled = false
            Runtime.run(in: scene.root) { scene.root.renderFrame() }
        }
        return []
    }
}

/// Whether the runtime wants another frame after the last render (a running
/// fling, animation, sheet transition, or spinner), in any root.
@ExportedFunction
package func nativeWantsRender() -> Bool {
    AndroidHostState.shared.renderScheduled || androidScenes.values.contains { $0.state.renderScheduled }
}

@ExportedFunction
package func nativePointer(kind: Int32, x: Double, y: Double) -> Bool {
    Runtime.shared.pointerEvent(kind: Int(kind), x: x, y: y)
    return AndroidHostState.shared.renderScheduled
}

@ExportedFunction
package func nativeWheel(x: Double, y: Double, deltaX: Double, deltaY: Double) -> Bool {
    Runtime.shared.wheelEvent(x: x, y: y, deltaX: deltaX, deltaY: deltaY)
    return AndroidHostState.shared.renderScheduled
}

@ExportedFunction
package func nativeResize(width: Double, height: Double) {
    // A host entry point: the host calls it on the thread the main
    // executor drains, which is where views live.
    MainActor.assumeIsolated {
        androidLog("nativeResize \(width)x\(height)")
        Runtime.shared.resize(width: width, height: height)
    }
}

@ExportedFunction
package func nativeTextChanged(text: String) -> Bool {
    Runtime.shared.textChanged(text)
    return AndroidHostState.shared.renderScheduled
}

@ExportedFunction
package func nativeTextSubmitted() -> Bool {
    Runtime.shared.textSubmitted()
    return AndroidHostState.shared.renderScheduled
}

@ExportedFunction
package func nativeHostEvent(id: String, value: String) -> Bool {
    // A scene's handlers carry its prefix: the event goes to its root.
    if let scene = androidScene(forHandle: id) {
        Runtime.run(in: scene.root) { scene.root.hostViewEvent(id: id, value: value) }
        return nativeWantsRender()
    }
    Runtime.shared.hostViewEvent(id: id, value: value)
    return AndroidHostState.shared.renderScheduled
}

/// A field's key (`.onKeyPress`): true when the app took it, so the
/// renderer keeps it from the field.
@ExportedFunction
package func nativeKeyEvent(id: String, value: String) -> Bool {
    if let scene = androidScene(forHandle: id) {
        return Runtime.run(in: scene.root) { scene.root.keyPressEvent(id: id, value: value) }
    }
    return Runtime.shared.keyPressEvent(id: id, value: value)
}

/// System back button/gesture: pop navigation or dismiss a sheet. Returns
/// true if the runtime handled it.
@ExportedFunction
package func nativeBack() -> Bool {
    Runtime.shared.handleBackButton()
}

/// Activity lifecycle mapped to `@Environment(\.scenePhase)`:
/// "active" (resumed) / "inactive" (paused) / "background" (stopped).
@ExportedFunction
package func nativeSetColorScheme(dark: Bool) {
    Runtime.shared.setSystemColorScheme(dark: dark)
    for scene in androidScenes.values {
        Runtime.run(in: scene.root) { scene.root.setSystemColorScheme(dark: dark) }
    }
}

@ExportedFunction
package func nativeSetScenePhase(phase: String) {
    switch phase {
    case "background": Runtime.shared.setScenePhase(.background)
    case "inactive": Runtime.shared.setScenePhase(.inactive)
    default: Runtime.shared.setScenePhase(.active)
    }
}

/// A URL delivered to the running app (a VIEW intent's data); dispatched to
/// `.onOpenURL` handlers.
@ExportedFunction
package func nativeOpenURL(url: String) {
    Runtime.shared.openURL(external: url)
}

/// The device was shaken (ShakeDetector.kt, listening while a view has the
/// Isomer module's `.onShake`).
@ExportedFunction
package func nativeShake() {
    Runtime.shared.deviceShaken()
    for scene in androidScenes.values {
        Runtime.run(in: scene.root) { scene.root.deviceShaken() }
    }
}

// MARK: - Scenes by key

/// A scene a host shows by its key (Kotlin's `rememberIsomerScene(key)`,
/// N18): a root of its own beside the process's, showing the app's window
/// group with that id (else its first), with its own state, navigation and
/// handlers. Its handler ids start with `prefix`, so events find it; its
/// frames go to its own tree (the host Kotlin made for it). It lives until
/// the host forgets it.
final class AndroidScene {
    let key: String
    let root: Runtime
    let prefix: String
    let state = AndroidHostState()

    init(key: String, root: Runtime, prefix: String) {
        self.key = key
        self.root = root
        self.prefix = prefix
    }
}

/// The scenes alive, by key. Main thread only, as the host's calls are.
nonisolated(unsafe) var androidScenes: [String: AndroidScene] = [:]
nonisolated(unsafe) private var androidScenesMade = 0

/// The scene whose handler `id` is ("s<n>_…"), nil for the process's root.
func androidScene(forHandle id: String) -> AndroidScene? {
    guard id.hasPrefix("s") else { return nil }
    return androidScenes.values.first { id.hasPrefix($0.prefix) }
}

/// Shows the scene `key` at `width` by `height` points, its frames sent to
/// `host`'s renderTree; a scene already shown is resized. After
/// `nativeStart`: the app is installed, and the process's services are.
@ExportedFunction
package func nativeSceneStart(key: String, host: any AndroidHost, width: Double, height: Double) {
    MainActor.assumeIsolated {
        if let scene = androidScenes[key] {
            Runtime.run(in: scene.root) { scene.root.resize(width: width, height: height) }
            return
        }
        guard let shown = Runtime.primary.sceneRootView(id: key) else {
            androidLog("scene \(key): no app installed yet (nativeStart first)")
            return
        }
        androidScenesMade += 1
        let scene = AndroidScene(key: key, root: Runtime(), prefix: "s\(androidScenesMade)_")
        androidScenes[key] = scene
        // Each lives until forgotten: many at once is a host that never
        // forgets them.
        if androidScenes.count > 8 {
            androidLog("\(androidScenes.count) scenes by key are alive; each lives until IsomerScenes.forget(key)")
        }
        let dark = Runtime.primary.systemColorScheme == .dark
        Runtime.run(in: scene.root) {
            let root = scene.root
            root.displayScale = Runtime.primary.displayScale
            root.setSystemColorScheme(dark: dark)
            Renderer.bind(JetpackComposeRenderer(handlePrefix: scene.prefix) { host.renderTree(tree: $0) })
            root.installRootView(shown.make)
            root.start(host: AndroidHostBridge(state: scene.state), width: width, height: height)
        }
        androidLog("scene \(key) \(width)x\(height)")
    }
}

/// The system's back in the scene `key`: true when its navigation took it.
@ExportedFunction
package func nativeSceneBack(key: String) -> Bool {
    guard let scene = androidScenes[key] else { return false }
    return Runtime.run(in: scene.root) { scene.root.handleBackButton() }
}

/// The scene's phase: "active" while it is shown in a resumed activity,
/// "inactive", or "background" (not shown, or its activity stopped). Its
/// tasks keep running in the background, as an app's do.
@ExportedFunction
package func nativeSceneSetScenePhase(key: String, phase: String) {
    guard let scene = androidScenes[key] else { return }
    Runtime.run(in: scene.root) {
        switch phase {
        case "background": scene.root.setScenePhase(.background)
        case "inactive": scene.root.setScenePhase(.inactive)
        default: scene.root.setScenePhase(.active)
        }
    }
}

/// Ends the scene `key`: its root goes, with its state. Shown again, it
/// starts anew.
@ExportedFunction
package func nativeSceneForget(key: String) {
    guard let scene = androidScenes.removeValue(forKey: key) else { return }
    Runtime.run(in: scene.root) { scene.root.setScenePhase(.background) }
    androidLog("scene \(key) forgotten")
}

/// Edge overscroll distance (logical points) for the native scroller `path`.
@ExportedFunction
package func nativeOverscroll(path: String, amount: Double) {
    Runtime.shared.nativeOverscroll(path: path, amount: amount)
}

/// The Isomer module's `Bridge` on Android (shared/isomer/Bridge.swift):
/// logging to logcat, the clock from POSIX time, URLs opened by Kotlin
/// through the swift_ffi AndroidHost.
struct AndroidPlatformBridge: PlatformBridge {
    var platformName: String { "Android" }
    var rendererName: String { _boundRendererName }

    func log(_ message: String) {
        _ = message.withCString { cMessage in
            "IsomerBridge".withCString { cTag in
                __android_log_write(Int32(ANDROID_LOG_INFO.rawValue), cTag, cMessage)
            }
        }
    }

    func epochMilliseconds() -> Int64 {
        var ts = timespec()
        clock_gettime(CLOCK_REALTIME, &ts)
        return Int64(ts.tv_sec) * 1000 + Int64(ts.tv_nsec) / 1_000_000
    }

    func openURL(_ url: String) { _AndroidBridgeCalls.openURL(url) }
}

/// The headful driver's start (drive/headful): dialling out when the app was
/// launched with ISO_DRIVER, in a build with --@isomer//drive:headful; a no-op
/// otherwise.
@_silgen_name("iso_drive_attach")
func _isoDriveAttach(_ platform: String, _ renderer: String)
