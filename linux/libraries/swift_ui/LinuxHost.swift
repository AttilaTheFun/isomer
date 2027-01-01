// Native Linux host bridge.
//
// Implements `HostBridge` by calling the flat C renderer API (`renderer.h`,
// imported through `linux_bridge.h`), and owns the SDL2 window + event/render
// loop. Like the native Windows host — and unlike wasm (JavaScript drives the
// loop) or Android (the JVM does) — the Linux app is a real ELF that owns its
// process, so the entry point itself creates the window and runs the loop.

import Foundation
import ImageIO
package import IsomerSwiftUI
import IsomerSymbolOutlines
internal import IsomerSwiftUICore

package func withUTF8Pointer(_ string: String, _ body: (UnsafePointer<CChar>?, Int32) -> Void) {
    var copy = string
    copy.withUTF8 { buffer in
        buffer.withMemoryRebound(to: CChar.self) { rebound in
            body(rebound.baseAddress, Int32(rebound.count))
        }
    }
}

/// Text for the C renderer to measure, draw or copy, which it reads as a C
/// string: without the NULs that would end it early (`withoutNULs`).
private func withCText(_ text: String, _ body: (UnsafePointer<CChar>?, Int32) -> Void) {
    withUTF8Pointer(text.withoutNULs, body)
}

/// A long text's lines, found without drawing it. SDL2_ttf measures by
/// drawing, and one picture can't be taller than the GPU's largest texture
/// (some 960 lines at 13 points).
private struct LongText {
    /// Lines in a block, a picture of about 1,100 pixels at 13 points.
    static let blockLines = 64

    var size: CGSize
    var blocks: [HostTextBlock]

    /// nil for a text short enough to be drawn as one picture.
    init?(_ text: String, fontSize: Double, weight: Int, monospaced: Bool, wrapWidth: Double?) {
        var long = false
        withUTF8Pointer(text) { long = iso_long_text($0, $1, fontSize, Int32(weight), monospaced ? 1 : 0, wrapWidth ?? -1) != 0 }
        guard long else { return nil }
        var utf8 = Array(text.withoutNULs.utf8)
        var lines: UnsafePointer<Int32>?
        var width = 0.0, height = 0.0, advance = 0.0
        let count = utf8.withUnsafeMutableBufferPointer { buffer in
            buffer.withMemoryRebound(to: CChar.self) {
                Int(iso_text_lines($0.baseAddress, Int32($0.count), fontSize, Int32(weight),
                                   monospaced ? 1 : 0, wrapWidth ?? -1, &lines, &width, &height, &advance))
            }
        }
        guard count > 0, let lines else { return nil }
        size = CGSize(width: width, height: Double(count - 1) * advance + height)
        let places = (0..<count).map { Int(lines[$0 * 2])..<Int(lines[$0 * 2 + 1]) }
        blocks = HostTextBlock.blocks(of: utf8, lines: places, count: Self.blockLines, advance: advance, height: height)
    }
}

/// The long texts measured last: one is measured at a few widths, then its
/// blocks are asked for in every frame.
@MainActor
private enum LongTexts {
    struct Key: Equatable {
        var text: String, fontSize: Double, weight: Int, monospaced: Bool, wrapWidth: Double?, scale: Double

        /// The same text byte for byte: equal strings can spell an accent in
        /// one character or two, and a block's places count them.
        static func == (one: Key, other: Key) -> Bool {
            one.fontSize == other.fontSize && one.weight == other.weight && one.monospaced == other.monospaced
                && one.wrapWidth == other.wrapWidth && one.scale == other.scale && one.text.utf8.elementsEqual(other.text.utf8)
        }
    }
    static var kept: [(key: Key, found: LongText?)] = []

    static func find(_ text: String, fontSize: Double, weight: Int, monospaced: Bool, wrapWidth: Double?) -> LongText? {
        // Most texts are short: no key to make, nothing to keep.
        guard text.utf8.count > LongText.blockLines else { return nil }
        let key = Key(text: text, fontSize: fontSize, weight: weight, monospaced: monospaced, wrapWidth: wrapWidth,
                      scale: iso_window_scale())
        if let at = kept.firstIndex(where: { $0.key == key }) { return kept[at].found }
        guard let found = LongText(text, fontSize: fontSize, weight: weight, monospaced: monospaced, wrapWidth: wrapWidth) else { return nil }
        if kept.count >= 16 { kept.removeFirst() }
        kept.append((key, found))
        return found
    }
}

struct LinuxHostBridge: HostBridge, SymbolOutlining {
    func symbolOutline(_ name: String) -> SymbolOutline? { SymbolOutlines.named(name) }

    // A monospaced text has a face of its own; every family and other design
    // is drawn in the one sans serif, so it is measured in that, too.
    func textBlocks(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?, wrapWidth: Double) -> [HostTextBlock] {
        MainActor.assumeIsolated {
            LongTexts.find(text, fontSize: fontSize, weight: weight, monospaced: design == "monospaced",
                           wrapWidth: wrapWidth)?.blocks ?? []
        }
    }

    func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize {
        measureText(text, fontSize: fontSize, weight: weight, family: nil, design: nil, wrapWidth: wrapWidth)
    }

    func measureText(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?, wrapWidth: Double?) -> CGSize {
        let monospaced = design == "monospaced"
        if let long = MainActor.assumeIsolated({
            LongTexts.find(text, fontSize: fontSize, weight: weight, monospaced: monospaced, wrapWidth: wrapWidth)
        }) { return long.size }
        var width: Double = 0
        var height: Double = 0
        withCText(text) { ptr, length in
            iso_measure_text(ptr, length, fontSize, Int32(weight), monospaced ? 1 : 0, wrapWidth ?? -1, &width, &height)
        }
        return CGSize(width: width, height: height)
    }

    /// A picture an app decoded through ImageIO, its bytes at its first draw.
    func registerImage(_ source: String, bytes: [UInt8]) {
        withUTF8Pointer(source) { ptr, length in
            if bytes.isEmpty { return iso_forget_image(ptr, length) }
            bytes.withUnsafeBufferPointer { iso_register_image(ptr, length, $0.baseAddress, Int32($0.count)) }
        }
    }

    func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus {
        var width: Double = 0
        var height: Double = 0
        var status: Int32 = 0
        withUTF8Pointer(source) { ptr, length in
            status = iso_image_info(ptr, length, isRemote ? 1 : 0, &width, &height)
        }
        switch status {
        case 1: return .ready(CGSize(width: width, height: height))
        case 2: return .failed
        default: return .loading
        }
    }

    // Drawing is MetalRenderer's job — it wraps this bridge, draws every
    // pixel through Isomer Metal on GLES, and only calls the services half.
    // The HostBridge drawing methods default to no-ops in the core, so this
    // bridge no longer implements them. (The C renderer keeps its drawQuad
    // vocabulary only for the native-control cards and popups it draws itself.)

    // The Metal renderer's raster service: text via SDL2_ttf, gradients
    // and shadows on the CPU, images from the retained stb decodes —
    // [w u32 LE][h u32 LE][premultiplied RGBA], empty when unavailable.
    func rasterize(_ spec: String) -> [UInt8] {
        var result: [UInt8] = []
        withCText(spec) { ptr, length in
            var payloadLength: Int32 = 0
            guard let payload = iso_rasterize(ptr, length, &payloadLength),
                  payloadLength > 0 else { return }
            result = Array(UnsafeBufferPointer(start: payload, count: Int(payloadLength)))
        }
        return result
    }

    // The nav bar and tab bar are drawn into the display list; the host views
    // needing real widgets (Picker/Menu/DatePicker/WebView) are reconciled
    // through the structured hooks below, which the renderer draws into the GL
    // frame and hit-tests (see renderer.c).
    func syncHostViews(_ viewsJSON: String) {}

    func beginHostViewSync() { iso_host_sync_begin() }

    /// WebKitGTK's, where it is installed and the window is an X11 one.
    var embedsWebViews: Bool { iso_webviews_embedded() != 0 }

    func syncWebView(id: String, url: String, frame: CGRect) {
        withUTF8Pointer(id) { idPtr, idLen in
            withUTF8Pointer(url) { urlPtr, urlLen in
                iso_webview_sync(
                    idPtr, idLen, urlPtr, urlLen,
                    frame.minX, frame.minY, frame.width, frame.height)
            }
        }
    }

    func endWebView(id: String) {
        withUTF8Pointer(id) { iso_webview_end($0, $1) }
    }

    func syncNativeControl(
        id: String, kind: String, value: String, options: [String], frame: CGRect
    ) {
        let joined = options.joined(separator: "\n")
        withUTF8Pointer(id) { idPtr, idLen in
            withUTF8Pointer(kind) { kindPtr, kindLen in
                withUTF8Pointer(value) { valPtr, valLen in
                    withUTF8Pointer(joined) { optPtr, optLen in
                        iso_control_sync(
                            idPtr, idLen, kindPtr, kindLen, valPtr, valLen, optPtr, optLen,
                            frame.minX, frame.minY, frame.width, frame.height)
                    }
                }
            }
        }
    }

    func endHostViewSync() { iso_host_sync_end() }

    /// The window has no text field to lay over the drawn one: the runtime
    /// draws the text being edited, and takes what is typed (below).
    var showsTextInput: Bool { false }

    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double) {
        iso_begin_text_input()
    }

    func endTextInput() {
        iso_end_text_input()
    }

    func openURL(_ url: String) {
        withUTF8Pointer(url) { iso_bridge_open_url($0, $1) }
    }

    /// The desktop's clipboard (`Clipboard.string`, Copy on selected text).
    func platformCommand(_ key: String, _ value: String) {
        switch key {
        case "copy": withCText(value) { iso_clipboard_set($0, $1) }
        case "openURL": openURL(value)
        default: break
        }
    }

    func hostValue(_ key: String) -> String? {
        if key.hasPrefix("env:") { return ProcessInfo.processInfo.environment[String(key.dropFirst(4))] }
        if key == "reduceMotion" { return iso_bridge_reduce_motion() == 1 ? "1" : "0" }
        guard key == "pasteboard" else { return nil }
        var length: Int32 = 0
        guard let text = iso_clipboard_text(&length) else { return nil }
        return text.withMemoryRebound(to: UInt8.self, capacity: Int(length)) {
            String(decoding: UnsafeBufferPointer(start: $0, count: Int(length)), as: UTF8.self)
        }
    }

    // Render on demand: the runtime calls this when a frame is needed (input,
    // an async load completing, or an animation in flight). The loop renders
    // only when this flag is set, so an idle window uses ~no CPU.
    func scheduleRender() { linuxRenderScheduled = true }

    func now() -> Double { iso_bridge_epoch_millis() / 1000.0 }

    func fetch(_ url: String, completion: @escaping (String?) -> Void) {
        let id = linuxNextFetchID
        linuxNextFetchID += 1
        linuxFetchCompletions[id] = completion
        withUTF8Pointer(url) { ptr, length in
            iso_fetch(id, ptr, length)
        }
    }

    func log(_ message: String) {
        withUTF8Pointer(message) { ptr, length in
            iso_bridge_log(ptr, length)
        }
    }
}

// MARK: - Render scheduling

// Set by `scheduleRender()` (and the initial frame); the loop renders only when
// it is set, then clears it. An in-flight animation keeps it set because the
// runtime re-calls `scheduleRender()` from each frame while animating.
// `package`: the wasm cell (IsomerLinuxWasmCell) runs the same loop.
nonisolated(unsafe) package var linuxRenderScheduled = true

// MARK: - Async fetch bookkeeping

nonisolated(unsafe) var linuxNextFetchID: Int32 = 1
nonisolated(unsafe) var linuxFetchCompletions: [Int32: (String?) -> Void] = [:]

func linuxFetchComplete(_ id: Int32, _ ok: Int32, _ body: UnsafePointer<CChar>?, _ len: Int32) {
    guard let completion = linuxFetchCompletions.removeValue(forKey: id) else { return }
    if ok != 0, let body, len > 0 {
        let text = body.withMemoryRebound(to: UInt8.self, capacity: Int(len)) { p in
            String(decoding: UnsafeBufferPointer(start: p, count: Int(len)), as: UTF8.self)
        }
        completion(text)
    } else if ok != 0 {
        completion("")
    } else {
        completion(nil)
    }
    Runtime.shared.setNeedsRender()
}

// MARK: - Text input callbacks

func linuxTextInput(_ utf8: UnsafePointer<CChar>?) {
    guard let utf8 else { return }
    Runtime.shared.insertText(String(cString: utf8))
}

func linuxTextKey(_ name: UnsafePointer<CChar>?, _ shift: Int32, _ control: Int32) {
    guard let name else { return }
    Runtime.shared.fieldKey(String(cString: name), shift: shift != 0, control: control != 0)
}

func linuxKeyPress(_ utf8: UnsafePointer<CChar>?) -> Int32 {
    guard let utf8 else { return 0 }
    return Runtime.shared.focusedKeyPress(String(cString: utf8)) ? 1 : 0
}

// MARK: - Native control change callback

func linuxControlChanged(
    _ id: UnsafePointer<CChar>?, _ idLen: Int32,
    _ value: UnsafePointer<CChar>?, _ valueLen: Int32
) {
    func decode(_ ptr: UnsafePointer<CChar>?, _ len: Int32) -> String {
        guard let ptr, len > 0 else { return "" }
        return ptr.withMemoryRebound(to: UInt8.self, capacity: Int(len)) { p in
            String(decoding: UnsafeBufferPointer(start: p, count: Int(len)), as: UTF8.self)
        }
    }
    // The runtime asks for the render the event needs.
    Runtime.shared.hostViewEvent(id: decode(id, idLen), value: decode(value, valueLen))
}

import IsomerGPURenderer

/// Submit before the host draws control cards. Swap once after native drawing.
package func linuxMakeHost() -> HostBridge {
    PlatformBridges.current = LinuxPlatformBridge()
    #if canImport(SwiftMap)
    Renderer.hostRendersMaps = true  // `Map` draws real SwiftMap tiles
    #endif
    guard let renderer = MetalRenderer.window(services: LinuxHostBridge(),
        scale: { iso_window_scale() }, swap: { iso_end_frame() },
        size: {
            var width = 0.0, height = 0.0
            iso_window_size_px(&width, &height)
            return width > 0 && height > 0 ? (Int(width), Int(height)) : nil
        }
    ) else { fatalError("Cannot create a Metal surface on the current GLES 3.1 context") }
    Renderer.bind(renderer)
    return renderer
}

/// How ImageIO reaches `host`. A thumbnail is decoded and made small on the
/// thread that asks for it; a whole picture at its first draw. Either goes,
/// its bytes and its texture, with the app's last reference to it: on any
/// thread, while both are the main one's.
private func connectImageIO(to host: HostBridge) {
    nonisolated(unsafe) let host = host
    _ImageIOHost.decode = { source, bytes, maxPixelSize, orientation in
        guard maxPixelSize > 0 || orientation > 1 else { return nil }
        var width: Int32 = 0, height: Int32 = 0
        var decoded: Int32 = 0
        withUTF8Pointer(source) { ptr, length in
            decoded = bytes.withUnsafeBufferPointer {
                iso_decode_thumbnail(ptr, length, $0.baseAddress, Int32($0.count),
                                     Int32(clamping: maxPixelSize), Int32(orientation), &width, &height)
            }
        }
        return decoded == 1 ? (Int(width), Int(height)) : nil
    }
    _ImageIOHost.release = { source in
        DispatchQueue.main.async { host.registerImage(source, bytes: []) }
    }
}

/// Owns the native window and the render loop. `@main` on Linux calls
/// `LinuxApp.run()` after installing the app (see `App.main()`).
enum LinuxApp {
    static func run() {
        iso_set_pointer_callback { kind, x, y in
            Runtime.shared.pointerEvent(kind: kind == 0 ? 4 : Int(kind), x: x, y: y)
        }
        iso_set_wheel_callback { x, y, dx, dy in
            Runtime.shared.wheelEvent(x: x, y: y, deltaX: dx, deltaY: dy)
        }
        iso_set_resize_callback { width, height in
            // The host loop runs on the main thread, where views live: say so to
            // the runtime, which is main-actor isolated as SwiftUI is.
            MainActor.assumeIsolated { Runtime.shared.resize(width: width, height: height) }
        }
        iso_set_fetch_callback(linuxFetchComplete)
        iso_set_text_input_callback(linuxTextInput)
        iso_set_text_key_callback(linuxTextKey)
        iso_set_key_press_callback(linuxKeyPress)
        iso_set_control_changed_callback(linuxControlChanged)

        // The app's `WindowGroup` title (installed before run()), else Isomer.
        let title = MainActor.assumeIsolated { Runtime.shared.windowTitle }
        let ok = (title.isEmpty ? "Isomer" : title).withCString { titlePtr in
            iso_window_create(1100, 720, titlePtr)
        }
        guard ok != 0 else {
            iso_bridge_log("failed to create window", 23)
            return
        }

        var width: Double = 0
        var height: Double = 0
        iso_window_size(&width, &height)

        let host = linuxMakeHost()
        connectImageIO(to: host)
        MainActor.assumeIsolated {
            Runtime.shared.setSystemColorScheme(dark: iso_bridge_dark() != 0)
            Runtime.shared.start(host: host, width: width, height: height)
        }
        _isoDriveAttach("Linux", "OpenGL")
        isoWatchMainQueue()
        while true {
            // While a render is pending (animation / fresh input) don't block,
            // so animations run at the full frame rate; otherwise sleep until an
            // event, the main queue's work or a short timeout (a `Timer`'s
            // time), so an idle window costs ~no CPU.
            let timeout: Int32 = linuxRenderScheduled ? 0 : 32
            if iso_pump_events(timeout) == 0 { break }

            MainActor.assumeIsolated { Runtime.shared.setSystemColorScheme(dark: iso_bridge_dark() != 0) }
            isoRunMainQueue()
            let fetched = iso_drain_fetches()
            let imaged = iso_drain_images()
            if fetched > 0 || imaged > 0 { linuxRenderScheduled = true }
            DesktopBench.shared?.tick()
            // Host widgets (popups, slider drag) request frames out of band.
            if iso_take_render_request() != 0 { linuxRenderScheduled = true }

            if linuxRenderScheduled {
                linuxRenderScheduled = false
                MainActor.assumeIsolated { Runtime.shared.renderFrame() }
                DesktopBench.shared?.framePresented()
                isoFrameWait()  // cap continuous (animating) frames to ~60 fps
            }
        }
    }
}

/// Runs the main queue's pending work — main-actor jobs (a `.task`, an
/// `await` coming back from the network) are dispatched there, and this
/// host's loop is the main thread: without a turn of the run loop here they
/// never ran, and an app's async work stayed where it started. A turn takes
/// what was queued when it began; what that work queues in its turn (an actor
/// left and come back to) has more turns, until the window's events and next
/// frame are due.
package func isoRunMainQueue() {
    let start = DispatchTime.now().uptimeNanoseconds
    repeat {
        _ = RunLoop.main.run(mode: .default, before: Date())
    } while iso_main_queue_waits() != 0 && DispatchTime.now().uptimeNanoseconds - start < 8_000_000
}

/// The main queue's descriptor, as CoreFoundation's run loop waits on it.
@_silgen_name("_dispatch_get_main_queue_handle_4CF")
private func mainQueueDescriptor() -> Int32

/// From here the queue's work ends the loop's waits (main_work.h).
package func isoWatchMainQueue() {
    iso_watch_main_queue(mainQueueDescriptor())
}

/// Waits for the next frame's time, the main queue's work done meanwhile.
package func isoFrameWait() {
    while iso_frame_wait() != 0 { isoRunMainQueue() }
}

/// The Linux host's process (shared/swift_ui_core/App.swift): its SDL window and render loop, until the window closes.
@_silgen_name("iso_process_host_run")
func _isoLinuxProcessHostRun() {
    MainActor.assumeIsolated { LinuxApp.run() }
}

/// The Isomer module's `Bridge` on Linux (shared/isomer/Bridge.swift): the
/// C renderer's host logs, keeps the clock and opens URLs (`renderer.h`).
struct LinuxPlatformBridge: PlatformBridge {
    var platformName: String { "Linux" }
    var rendererName: String { "OpenGL" }

    func log(_ message: String) {
        var copy = message
        copy.withUTF8 { buffer in
            buffer.withMemoryRebound(to: CChar.self) { rebound in
                iso_bridge_log(rebound.baseAddress, Int32(rebound.count))
            }
        }
    }

    func epochMilliseconds() -> Int64 { Int64(iso_bridge_epoch_millis()) }

    func openURL(_ url: String) {
        var copy = url
        copy.withUTF8 { buffer in
            buffer.withMemoryRebound(to: CChar.self) { rebound in
                iso_bridge_open_url(rebound.baseAddress, Int32(rebound.count))
            }
        }
    }
}

/// The headful driver's start (drive/headful): dialling out when the app was
/// launched with ISO_DRIVER, in a build with --@isomer//drive:headful; a no-op
/// otherwise.
@_silgen_name("iso_drive_attach")
func _isoDriveAttach(_ platform: String, _ renderer: String)
