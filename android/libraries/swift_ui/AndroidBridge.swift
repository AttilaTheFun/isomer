// The Android host bridge, expressed as a swift_ffi surface.
//
// Kotlin implements `AndroidHost` (an object expression in NativeBridge.kt)
// and passes it into `nativeStart`; Swift calls back out through the
// generated JNI foreign proxy, and the main thread drives the runtime through
// the exported functions (under either renderer: MetalRenderer's GL
// context is current there, MainThreadGLSurface.kt). This replaces the ~500 lines of hand-written JNI
// (cached jmethodIDs, packed-jlong returns, version-script exports) that
// previously carried the same surface.

internal import IsomerSwiftUICore
internal import IsomerSwiftUI
import ImageIO
package import IsomerFFI
internal import IsomerNetworkHost
internal import IsomerAudioInputHost
internal import IsomerLocationHost
import Synchronization
internal import Dispatch
@_spi(ExperimentalCustomExecutors) import _Concurrency
@_spi(ExperimentalScheduling) import _Concurrency

import IsomerMetalGLES
import IsomerMetal
import IsomerGLES2Renderer
import IsomerMetalDrawing
import Metal
import IsomerGPURenderer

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

/// The Kotlin side of the host bridge. When MetalRenderer draws —
/// chrome included — stays in Swift (`nativeRender` returns an empty draw
/// list); measurement, app-authored representables (`syncHostViews`), and
/// services call up. Under the JetpackComposeRenderer the serialized tree
/// arrives through `renderTree`.
@ExportedInterface
package protocol AndroidHost {
    /// `family`: `Font.custom`'s name ("" for the system's font).
    func measureText(text: String, fontSize: Double, weight: Int32, family: String, design: String, wrapWidth: Double) -> TextMetrics
    /// Insertion points for a single shaped run, at UTF-16 offsets.
    func caretPositions(text: String, fontSize: Double, weight: Int32, family: String, design: String, offsets: [Int32]) -> [Double]
    func imageInfo(source: String, isRemote: Bool) -> ImageInfoValue
    func openURL(url: String)
    func platformCommand(key: String, value: String)
    func beginTextInput(text: String, x: Double, y: Double, width: Double, height: Double, fontSize: Double,
                        secure: Bool, multiline: Bool, monospaced: Bool, drawn: Bool)
    func setTextSelection(text: String, start: Int32, end: Int32)
    func endTextInput()
    func syncHostViews(viewsJSON: String)
    /// Rasterize content for MetalRenderer (spec JSON in, [w u32]
    /// [h u32][premultiplied RGBA8...] out; empty when unavailable).
    func rasterize(spec: String) -> [UInt8]
    /// JetpackComposeRenderer path: render the serialized view tree (the
    /// tree.proto message) as composables. Unused under the MetalRenderer.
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

/// Kotlin owns one EGL context and switches its current window per callback.
/// A rotation can replace a window without invalidating the device.
final class GLESViewSurface {
    var widthPx = 0
    var heightPx = 0
    var displayScale: Double = 1
    var size: (width: Int, height: Int)? {
        widthPx > 0 && heightPx > 0 ? (widthPx, heightPx) : nil
    }
}

final class GLESRendererSurface: MetalRenderSurface {
    static let shared = GLESRendererSurface()
    private var views: [Int32: GLESViewSurface] = [:]
    var drawing: Int32 = 0
    private var context: UnsafeMutableRawPointer?
    private var contextGeneration = -1
    private var frame: MetalFrameSurface?
    private(set) var deviceGeneration = 0
    private(set) var backendName = "waiting for EGL"

    func view(_ id: Int32) -> GLESViewSurface {
        if let view = views[id] { return view }
        let made = GLESViewSurface()
        views[id] = made
        GLESSurfaceRegistry.shared.set(id, .window { [weak made] in made?.size })
        if drawing == 0 { drawing = id }
        return made
    }

    func remove(_ id: Int32) {
        views[id] = nil
        GLESSurfaceRegistry.shared.remove(id)
        if drawing == id { drawing = views.keys.min() ?? 0 }
    }

    // Check before the renderer examines deviceGeneration or touches a cache.
    @discardableResult
    func check() -> Bool {
        guard let current = _eglGetCurrentContext() else { return false }
        if frame != nil, context == current, contextGeneration == glContextGeneration { return true }
        let device: any MTLDevice
        if GLESContextBackend.current(generation: glContextGeneration).backend != nil {
            guard let made = MTLCreateSystemDefaultDevice() else { return false }
            device = made
            backendName = "Metal (OpenGL ES 3.1)"
        } else {
            currentMetalBackend = nil
            device = makeGLES2RendererDevice { [weak self] id in self?.views[id]?.size }
            backendName = "OpenGL ES 2"
        }
        guard let made = MetalFrameSurface(device: device, next: { [weak self] in
            guard let self, let drawable = _isomerNextDrawable(
                device: device, surface: self.drawing, pixelFormat: .bgra8Unorm
            ) else { return nil }
            return (drawable, drawable.texture)
        }) else { fatalError("Cannot create Android drawing pipelines on \(backendName)") }
        frame = made
        context = current
        contextGeneration = glContextGeneration
        deviceGeneration &+= 1
        return true
    }

    var canDraw: Bool { check() && views[drawing]?.size != nil }
    var displayScale: Double { views[drawing]?.displayScale ?? 1 }
    var pipelines: MetalDrawingPipelines {
        guard let frame else { preconditionFailure("Map draw outside a current EGL frame") }
        return frame.pipelines
    }
    func openPass(width: Double, height: Double) -> MetalDrawingPass? {
        frame?.openPass(width: width, height: height)
    }
    func finishDrawing() { frame?.finishDrawing() }
    func endFrame() { frame?.endFrame() }
    func upload(width: Int, height: Int, rgba: [UInt8]) -> (any MTLTexture)? {
        frame?.upload(width: width, height: height, rgba: rgba)
    }
    func discard(_ texture: any MTLTexture) { frame?.discard(texture) }
}

@_extern(c, "eglGetCurrentContext")
private func _eglGetCurrentContext() -> UnsafeMutableRawPointer?

/// The GL context IsomerEGL made last, by number: a new one is new even when
/// EGL gives it a destroyed one's pointer.
nonisolated(unsafe) var glContextGeneration = 0

/// An IsomerView's window (`surface`, IsomerEGL's number for it): its
/// device-pixel size and density, for MetalRenderer.
@ExportedFunction
package func nativeSurfaceChanged(surface: Int32, widthPx: Int32, heightPx: Int32, density: Double, contextGeneration: Int32) {
    glContextGeneration = Int(contextGeneration)
    let view = GLESRendererSurface.shared.view(surface)
    view.widthPx = Int(widthPx)
    view.heightPx = Int(heightPx)
    view.displayScale = density
    GLESRendererSurface.shared.check()
}

/// An IsomerView gone (detached from its window): its window's state goes.
@ExportedFunction
package func nativeSurfaceRemoved(surface: Int32) {
    GLESRendererSurface.shared.remove(surface)
}

/// Renders a frame into the IsomerView `surface`'s window (its window
/// surface current): what its GL frame does.
@ExportedFunction
package func nativeRenderSurface(surface: Int32) -> [UInt8] {
    GLESRendererSurface.shared.drawing = surface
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

/// The wake the looper was asked for to run the timed jobs (TimedWake.swift).
private let timedWake = Mutex(TimedWake())

/// Keeps one looper wake set for the soonest timed job. The looper's delayed
/// callbacks can land a hair before a job's deadline (millisecond rounding);
/// every run re-arms for what is still waiting, so a job is never left
/// without a wake.
private func armTimedWake() {
    let now = ContinuousClock.now
    guard let soonest = timedJobs.withLock({ $0.map(\.due).min() }) else { return }
    let arm = timedWake.withLock { $0.shouldArm(for: soonest, now: now) }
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

/// The timed wake (`scheduleMainJobsAfter`'s post) has come, so none is
/// pending any more (TimedWake.came); then the main jobs, as
/// `nativeRunMainJobs`, whose drain asks again for timed jobs not yet due.
@ExportedFunction
package func nativeRunTimedMainJobs() -> Bool {
    timedWake.withLock { $0.came() }
    return nativeRunMainJobs()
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

/// Waits, blocking natively in poll(2), until the main queue's wake handle
/// (an eventfd) fires, then clears it (its counter read with read(2)), so
/// the caller can post the drain. Native, not Java's Os.poll/Os.read, which
/// a host may not implement (apksim's). False when there is no handle, or
/// it was closed: the watching thread ends. Off the main thread.
@ExportedFunction
package func nativeAwaitMainQueue() -> Bool {
    #if hasFeature(Extern)
    return _awaitWake(_dispatchMainQueueHandle())
    #else
    return false
    #endif
}

/// Queues a no-op on the main queue from another thread, which signals its
/// wake handle: the main-thread wake's startup check (MainThreadWake.kt)
/// sees whether the looper's file-descriptor events deliver it.
@ExportedFunction
package func nativeProbeMainQueue() {
    DispatchQueue.global().async { DispatchQueue.main.async {} }
}

/// Which way the main-thread wake came to be delivered, and why
/// (MainThreadWake.kt's check), for diagnostics: Bridge.mainThreadWake.
@ExportedFunction
package func nativeMainThreadWakeChosen(_ description: String) {
    mainThreadWakeDescription.withLock { $0 = description }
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
        // CoreLocation's provider: what an app injected, its own, over the
        // runtime's (handed to installIsomerLocationHost already).
        installInjectedLocationHost(appsOwn: true)
        // AVFoundation's microphone: what an app injected over the runtime's
        // own (handed to installIsomerAudioInputHost already).
        installInjectedAudioInputHost()
        installMainExecutorHook()
        Runtime.shared.displayScale = host.displayScale()
        // ImageIO decodes on whatever thread asks (the host's JNI attaches it).
        _ImageIOHost.decode = { source, bytes, maxPixelSize, orientation in
            guard let info = androidHost?.decodeImage(
                source: source, bytes: bytes, maxPixelSize: Int32(maxPixelSize), transform: orientation > 1),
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
            // Its IsoNavStack keeps a stack's levels under the top.
            Renderer.bind(JetpackComposeRenderer(keepsNavigationLevels: true) { androidHost?.renderTree(tree: $0) })
            Runtime.shared.start(host: AndroidHostBridge(), width: width, height: height)
            _isoDriveAttach("Android", "Compose")
            return
        }
        // The self-drawing renderer: MetalRenderer draws on the main thread. Kotlin
        // keeps the services half (measurement, raster, IME, host views).
        GLESRendererSurface.shared.check()
        let surface = GLESRendererSurface.shared
        let gpuRenderer = MetalRenderer(services: AndroidHostBridge(), surface: surface)
        // A picture's bitmap goes at once (above), its texture on the thread
        // that draws, where there is a context to delete it from.
        let releaseBitmap = _ImageIOHost.release
        _ImageIOHost.release = { source in
            releaseBitmap?(source)
            Task { @MainActor in
                if surface.check() { gpuRenderer.registerImage(source, bytes: []) }
            }
        }
        _boundRendererName = "SwiftGPU" // TODO: Rename alongside the drive matrix label.
        androidLog("MetalRenderer on \(surface.backendName)")
        Renderer.bind(gpuRenderer)
        #if canImport(SwiftMap)
        Renderer.hostRendersMaps = true  // `Map` draws real SwiftMap tiles
        #endif
        Runtime.shared.start(host: gpuRenderer, width: width, height: height)
        _isoDriveAttach("Android", "OpenGL")
    }
}

/// Renders a frame. The self-drawing renderer (MetalRenderer) draws HERE on the GL
/// thread through Metal; the component-system renderer (Jetpack Compose)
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
        let scenesAsked = androidSceneStates.values.contains { $0.renderScheduled }
        if AndroidHostState.shared.renderScheduled || !scenesAsked {
            AndroidHostState.shared.renderScheduled = false
            Runtime.shared.renderFrame()
        }
        // And each scene by key that asked for a frame: the host's one
        // frame loop drives them all.
        for (key, state) in androidSceneStates where state.renderScheduled {
            state.renderScheduled = false
            guard let scene = KeyedScenes.scene(key) else { continue }
            Runtime.run(in: scene.root) { scene.root.renderFrame() }
        }
        return []
    }
}

/// Whether the runtime wants another frame after the last render (a running
/// fling, animation, sheet transition, or spinner), in any root.
@ExportedFunction
package func nativeWantsRender() -> Bool {
    AndroidHostState.shared.renderScheduled || androidSceneStates.values.contains { $0.renderScheduled }
}

@ExportedFunction
package func nativePointer(kind: Int32, x: Double, y: Double) -> Bool {
    Runtime.shared.pointerEvent(kind: Int(kind), x: x, y: y)
    return AndroidHostState.shared.renderScheduled
}

@ExportedFunction
package func nativeWantsDocumentMenu() -> Bool {
    Runtime.shared.showDocumentMenu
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
package func nativeTextSelectionChanged(start: Int32, end: Int32) -> Bool {
    Runtime.shared.textSelectionChanged(start: Int(start), end: Int(end))
    return AndroidHostState.shared.renderScheduled
}

@ExportedFunction
package func nativeTextSubmitted() -> Bool {
    Runtime.shared.textSubmitted(endEditing: true)
    return AndroidHostState.shared.renderScheduled
}

@ExportedFunction
package func nativeHostEvent(id: String, value: String) -> Bool {
    // A scene's handlers carry its prefix: the event goes to its root.
    if let scene = KeyedScenes.scene(forHandle: id) {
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
    if let scene = KeyedScenes.scene(forHandle: id) {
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
    for scene in KeyedScenes.all.values {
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
    for scene in KeyedScenes.all.values {
        Runtime.run(in: scene.root) { scene.root.deviceShaken() }
    }
}

// MARK: - Scenes by key

/// Each scene by key's render flag (KeyedScenes in the core keeps the
/// scenes): where its root's render requests go. Main thread only.
nonisolated(unsafe) var androidSceneStates: [String: AndroidHostState] = [:]

/// Shows the scene `key` (Kotlin's `rememberIsomerScene(key)`, N18) at
/// `width` by `height` points, its frames sent to `host`'s renderTree; a
/// scene already shown is resized. After `nativeStart`: the app is
/// installed, and the process's services are.
@ExportedFunction
package func nativeSceneStart(key: String, host: any AndroidHost, width: Double, height: Double) {
    MainActor.assumeIsolated {
        if let scene = KeyedScenes.scene(key) {
            Runtime.run(in: scene.root) { scene.root.resize(width: width, height: height) }
            return
        }
        let state = AndroidHostState()
        let made = KeyedScenes.make(key) { scene, rootView in
            Renderer.bind(JetpackComposeRenderer(handlePrefix: scene.prefix, keepsNavigationLevels: true) { host.renderTree(tree: $0) })
            scene.root.installRootView(rootView)
            scene.root.start(host: AndroidHostBridge(state: state), width: width, height: height)
        }
        guard made != nil else {
            androidLog("scene \(key): no app installed yet (nativeStart first)")
            return
        }
        androidSceneStates[key] = state
        // Each lives until forgotten: many at once is a host that never
        // forgets them.
        if KeyedScenes.all.count > 8 {
            androidLog("\(KeyedScenes.all.count) scenes by key are alive; each lives until IsomerScenes.forget(key)")
        }
        androidLog("scene \(key) \(width)x\(height)")
    }
}

/// The system's back in the scene `key`: true when its navigation took it.
@ExportedFunction
package func nativeSceneBack(key: String) -> Bool {
    guard let scene = KeyedScenes.scene(key) else { return false }
    return Runtime.run(in: scene.root) { scene.root.handleBackButton() }
}

/// The scene's phase: "active" while it is shown in a resumed activity,
/// "inactive", or "background" (not shown, or its activity stopped). Its
/// tasks keep running in the background, as an app's do.
@ExportedFunction
package func nativeSceneSetScenePhase(key: String, phase: String) {
    guard let scene = KeyedScenes.scene(key) else { return }
    Runtime.run(in: scene.root) {
        switch phase {
        case "background": scene.root.setScenePhase(.background)
        case "inactive": scene.root.setScenePhase(.inactive)
        default: scene.root.setScenePhase(.active)
        }
    }
}

/// Ends the scene `key`: its root goes, with its state (nothing keeps it:
/// KeyedScenes.forget). Shown again, it starts anew.
@ExportedFunction
package func nativeSceneForget(key: String) {
    guard KeyedScenes.forget(key) != nil else { return }
    androidSceneStates.removeValue(forKey: key)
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
/// How the main-thread wake is delivered, and why (nativeMainThreadWakeChosen).
let mainThreadWakeDescription = Mutex("")

struct AndroidPlatformBridge: PlatformBridge {
    var platformName: String { "Android" }
    var rendererName: String { _boundRendererName }
    var mainThreadWake: String { mainThreadWakeDescription.withLock { $0 } }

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
