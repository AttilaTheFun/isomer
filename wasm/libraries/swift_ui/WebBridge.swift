// The web host bridge, expressed as a swift_ffi surface.
//
// JavaScript implements `WebHost` (a plain object literal) and passes it into
// `isoStart`; Swift calls back out through the generated foreign proxy, and
// the browser drives the runtime through the exported functions. This
// replaces the hand-written `@_extern(wasm, …)` imports, `@_cdecl` exports,
// and staging-buffer plumbing that previously carried the same surface.

internal import IsomerSwiftUICore
internal import IsomerSwiftUI
package import IsomerFFI
internal import IsomerNetworkHost
internal import IsomerLocationHost
#if canImport(ImageIO) && !canImport(Darwin)
import ImageIO
#endif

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

/// The browser side of the host bridge. Under the MetalRenderer drawing
/// stays in Swift and this object supplies services (measurement,
/// rasterization, IME, host views); under the DOMRenderer it receives the
/// serialized tree through `renderTree`.
@ExportedInterface
package protocol WebHost {
    func measureText(text: String, fontSize: Double, weight: Int32, wrapWidth: Double, family: String, design: String) -> TextMetrics
    func caretPositions(text: String, fontSize: Double, weight: Int32, family: String, design: String,
                        offsets: [Int32]) -> [Double]
    func imageInfo(source: String, isRemote: Bool) -> ImageInfoValue
    // Drawing is MetalRenderer's job (it draws every pixel through Isomer's
    // WebGPU backend); the host only supplies the services below. The old
    // host-canvas drawing methods were removed with HostDrawnRenderer.
    func syncHostViews(viewsJSON: String)
    func beginTextInput(text: String, x: Double, y: Double, width: Double, height: Double, fontSize: Double,
                        secure: Bool, multiline: Bool, monospaced: Bool, drawn: Bool)
    func setTextSelection(text: String, start: Int32, end: Int32)
    func endTextInput()
    func scheduleRender()
    func setColorScheme(dark: Bool)
    func now() -> Double
    /// Rasterize content for the Metal renderer (spec JSON in, [w u32]
    /// [h u32][RGBA8...] out; empty when unavailable).
    func rasterize(spec: String) -> [UInt8]
    func log(message: String)
    func openURL(url: String)
    func platformCommand(key: String, value: String)
    func epochMillis() -> Double
    /// DOMRenderer path: render the serialized view tree (the tree.proto
    /// protobuf) as React components. Unused under the MetalRenderer.
    func renderTree(tree: [UInt8])
    /// An encoded picture's bytes for `source` (`IsomerImages`): the browser
    /// keeps them as a Blob and draws it by its object URL; empty bytes
    /// forget it.
    func registerImage(source: String, bytes: [UInt8])
}

/// The active host, installed by `isoStart`. The generated foreign proxy
/// retains the JavaScript object for as long as Swift holds this reference.
nonisolated(unsafe) var webHost: (any WebHost)?

/// Display name of the renderer `isoStart` bound (for the System screen).
package nonisolated(unsafe) var _boundRendererName = "None"

/// Bridge calls shared with the IsomerBridge module.
package enum _WebBridgeCalls {
    public static func log(_ message: String) { webHost?.log(message: message) }
    public static func openURL(_ url: String) { webHost?.openURL(url: url) }
    public static func epochMilliseconds() -> Int64 {
        Int64(webHost?.epochMillis() ?? 0)
    }
}

// MARK: - Exports (JavaScript -> Swift)

// The app's synthesized @main entry point, run once to install the App into
// the Runtime (the reactor is linked without a command _start). On wasm32 the
// two-argument C `main` is mangled to `__main_argc_argv`.
@_extern(c, "__main_argc_argv")
func _application_main(
    _ argc: Int32,
    _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32


/// Device pixels per point, for the Metal renderer's scissor clips.
nonisolated(unsafe) package private(set) var displayScale: Double = 1

@ExportedFunction
package func isoSetDisplayScale(scale: Double) {
    displayScale = scale
    MainActor.assumeIsolated {
        Runtime.shared.setDisplayScale(scale)
        for scene in KeyedScenes.all.values where scene.root !== Runtime.shared {
            Runtime.run(in: scene.root) { scene.root.setDisplayScale(scale) }
        }
    }
}

/// A picture ImageIO decoded goes from the page with the app's last reference
/// to it: its bytes, and what a renderer that draws made of them. After the
/// frame that no longer shows it, and on the page's thread (the reference may
/// have gone on any).
@MainActor
private func releasePictures() {
    #if canImport(ImageIO) && !canImport(Darwin)
    guard _ImageIOHost.release == nil, let host = Runtime.shared.host else { return }
    nonisolated(unsafe) let drawing = host
    _ImageIOHost.release = { source in
        Task { @MainActor in drawing.registerImage(source, bytes: []) }
    }
    #endif
}

@ExportedFunction
package func isoStart(host: any WebHost, renderer: String, width: Double, height: Double) {
    PlatformBridges.current = WebPlatformBridge()
    // A host entry point: the host calls it on the thread the main
    // executor drains, which is where views live.
    MainActor.assumeIsolated {
        webHost = host
        // Foundation's networking over the page's fetch and WebSocket (boot
        // injects them), before the app's `@main`, which may ask already.
        installInjectedNetworkHosts()
        // SecureStore over the page's storage (boot injects it).
        installInjectedSecureStore()
        // CoreLocation over the page's Geolocation (boot injects it).
        installInjectedLocationHost()
        if Runtime.shared.host == nil {
            _ = _application_main(0, nil)
        }
        defer { releasePictures() }
        // A head elsewhere, for a page serving the app's session
        // (runtime/session_host.js: web-view mode, docs/modes.md): the tree
        // goes out as the head's renderer takes it (Apple's tree renderer's,
        // Compose's) through `renderTree`, which the page sends on as the
        // session's patches, as RemoteSession binds them on a server.
        if renderer == "swiftui" || renderer == "compose" {
            let send: ([UInt8]) -> Void = { webHost?.renderTree(tree: $0) }
            if renderer == "swiftui" {
                _boundRendererName = "SwiftUI"
                Renderer.bind(SwiftUIRenderer(send: send))
            } else {
                _boundRendererName = "Compose"
                Renderer.bind(JetpackComposeRenderer(send: send))
            }
            Runtime.shared.start(host: WasmHostBridge(), width: width, height: height)
            _isoDriveAttach("Web", _boundRendererName)
            return
        }
        // The DOM renderer, by its name or its name until 0.51.
        if renderer == "dom" || renderer == "react" {
            _boundRendererName = "DOM"
            Renderer.bind(DOMRenderer { webHost?.renderTree(tree: $0) })
            #if canImport(SwiftMap)
            // The component system renders the tree as DOM, but the `Map` host
            // view still draws real SwiftMap tiles: the tree carries the map
            // node, and the page calls `isoMapSurfaceRender` to draw it into a
            // WebGPU canvas positioned over the map element.
            Renderer.hostRendersMaps = true
            #endif
            Runtime.shared.start(host: WasmHostBridge(), width: width, height: height)
            _isoDriveAttach("Web", "DOM")
            return
        }
        // The self-drawing renderer: Metal draws every pixel; the JS host
        // keeps the services half (measurement, rasterization, IME, host views).
        guard let gpuRenderer = MetalRenderer.canvas(services: WasmHostBridge(), scale: { displayScale }) else {
            fatalError("Connect the WebGPU executor before starting the Metal renderer")
        }
        _boundRendererName = "SwiftGPU"
        Renderer.bind(gpuRenderer)
        #if canImport(SwiftMap)
        Renderer.hostRendersMaps = true  // `Map` draws real SwiftMap tiles
        #endif
        Runtime.shared.start(host: gpuRenderer, width: width, height: height)
        _isoDriveAttach("Web", "SwiftGPU")

    }
}

/// The headful driver's start (drive/headful): dialling out when the app was
/// launched with ISO_DRIVER, in a build with --@isomer//drive:headful; a no-op
/// otherwise.
@_silgen_name("iso_drive_attach")
func _isoDriveAttach(_ platform: String, _ renderer: String)

@ExportedFunction
package func isoRender() {
    // A host entry point: the host calls it on the thread the main
    // executor drains, which is where views live.
    MainActor.assumeIsolated {
        Runtime.shared.renderFrame()
    }
}

#if canImport(SwiftMap)
@MainActor private var reportedMissingMapDevice = false
#endif

/// Draw one frame of the `Map` host view at `width`×`height` points.
/// No-op unless swift_map is linked (`--config=map`).
@ExportedFunction
package func isoMapSurfaceRender(
    id: String, camera: String, annotations: String, polygons: String,
    polylines: String, width: Double, height: Double
) {
    #if canImport(SwiftMap)
    MainActor.assumeIsolated {
        guard let webHost else { return }
        guard let renderer = MetalRenderer.mapCanvas(services: WasmHostBridge(host: webHost), scale: { displayScale }) else {
            if !reportedMissingMapDevice {
                _WebBridgeCalls.log("[map] No Metal device. Connect the WebGPU executor before drawing maps.")
                reportedMissingMapDevice = true
            }
            return
        }
        renderer.beginFrame(width: width, height: height)
        _ = renderer.drawHostView(
            id: id,
            kind: "map",
            value: camera,
            params: [
                "annotations": annotations,
                "polygons": polygons,
                "polylines": polylines,
            ],
            in: CGRect(x: 0, y: 0, width: width, height: height)
        )
        renderer.endFrame()
    }
    #endif
}

/// The page's visibility changed; "active" / "inactive" / "background" maps
/// to `@Environment(\.scenePhase)`.
@ExportedFunction
package func isoSetScenePhase(phase: String) {
    switch phase {
    case "background": Runtime.shared.setScenePhase(.background)
    case "inactive": Runtime.shared.setScenePhase(.inactive)
    default: Runtime.shared.setScenePhase(.active)
    }
}

/// The page's `prefers-color-scheme` (initial value and every change): maps
/// to the core's system scheme, so the semantic palette re-resolves and the
/// next frame renders dark/light.
@ExportedFunction
package func isoSetColorScheme(dark: Bool) {
    Runtime.shared.setSystemColorScheme(dark: dark)
}

/// The page's `prefers-reduced-motion` (initial value and every change), for
/// `@Environment(\.accessibilityReduceMotion)`.
@ExportedFunction
package func isoSetReduceMotion(on: Bool) {
    Runtime.shared.setReduceMotion(on)
}

/// A URL was delivered to the running app (launch URL / `iso:openurl`
/// event); dispatched to `.onOpenURL` handlers.
@ExportedFunction
package func isoOpenURL(url: String) {
    Runtime.shared.openURL(external: url)
}

/// The device was shaken (shake.js, listening while a view has the Isomer
/// module's `.onShake`).
@ExportedFunction
package func isoShake() {
    Runtime.shared.deviceShaken()
}

/// The system's back, from a head elsewhere (a session's `back`: Android's
/// gesture): the app's navigation pops, if it can.
@ExportedFunction
package func isoBack() {
    MainActor.assumeIsolated {
        _ = Runtime.shared.handleBackButton()
    }
}

@ExportedFunction
package func isoPointerEvent(kind: Int32, x: Double, y: Double) {
    Runtime.shared.pointerEvent(kind: Int(kind), x: x, y: y)
}

@ExportedFunction
package func isoWheelEvent(x: Double, y: Double, deltaX: Double, deltaY: Double) {
    Runtime.shared.wheelEvent(x: x, y: y, deltaX: deltaX, deltaY: deltaY)
}

@ExportedFunction
package func isoResize(width: Double, height: Double) {
    // A host entry point: the host calls it on the thread the main
    // executor drains, which is where views live.
    MainActor.assumeIsolated {
        Runtime.shared.resize(width: width, height: height)
    }
}

@ExportedFunction
package func isoTextChanged(text: String) {
    Runtime.shared.textChanged(text)
}

@ExportedFunction
package func isoTextSelectionChanged(start: Int32, end: Int32) {
    Runtime.shared.textSelectionChanged(start: Int(start), end: Int(end))
}

@ExportedFunction
package func isoTextSubmitted() {
    Runtime.shared.textSubmitted()
}

@ExportedFunction
package func isoTextEnded() {
    Runtime.shared.textInputEnded()
}

@ExportedFunction
package func isoHostEvent(id: String, value: String) {
    Runtime.shared.hostViewEvent(id: id, value: value)
}

/// A field's key (`.onKeyPress`): true when the app took it, so the
/// renderer keeps it from the field (`preventDefault`).
@ExportedFunction
package func isoKeyEvent(id: String, value: String) -> Bool {
    Runtime.shared.keyPressEvent(id: id, value: value)
}

/// The Isomer module's `Bridge` on the web (shared/isomer/Bridge.swift):
/// the page logs, keeps the clock and opens URLs.
struct WebPlatformBridge: PlatformBridge {
    var platformName: String { "Web (WebAssembly)" }
    var rendererName: String { _boundRendererName }
    func log(_ message: String) { _WebBridgeCalls.log(message) }
    func epochMilliseconds() -> Int64 { _WebBridgeCalls.epochMilliseconds() }
    func openURL(_ url: String) { _WebBridgeCalls.openURL(url) }
}
