// WebAssembly host bridge: the shared `HostBridge` implemented over the
// swift_ffi `WebHost` the browser passed to `isoStart` (see WebBridge.swift).
// Values copy at the boundary — strings both ways, structs field-wise — so
// there is no staging-buffer plumbing here.

internal import IsomerSwiftUICore
package import IsomerSwiftUI

package func projectServices(_ host: any WebHost) -> any HostBridge {
    WasmHostBridge(host: host)
}

struct WasmHostBridge: HostBridge {
    // A decoded project has its own canvas, render callback and editor.
    let host: any WebHost

    init(host: any WebHost = webHost!) {
        self.host = host
    }

    func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize {
        measureText(text, fontSize: fontSize, weight: weight, family: nil, design: nil, wrapWidth: wrapWidth)
    }

    func measureText(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?, wrapWidth: Double?) -> CGSize {
        let metrics = host.measureText(
            text: text, fontSize: fontSize, weight: Int32(weight), wrapWidth: wrapWidth ?? -1,
            family: family ?? "", design: design ?? "")
        return CGSize(width: metrics.width, height: metrics.height)
    }

    var caretPositions: HostCaretPositions? {
        { text, size, weight, family, design in
            var offsets: [Int32] = [0]
            var end: Int32 = 0
            for character in text {
                end += Int32(character.utf16.count)
                offsets.append(end)
            }
            return host.caretPositions(text: text, fontSize: size, weight: Int32(weight),
                                       family: family ?? "", design: design ?? "", offsets: offsets)
        }
    }

    func imageInfo(_ source: String, isRemote: Bool) -> ImageStatus {
        let info = host.imageInfo(source: source, isRemote: isRemote)
        switch info.state {
        case 1:
            return .ready(CGSize(width: info.width, height: info.height))
        case 2:
            return .failed
        default:
            return .loading
        }
    }

    func syncHostViews(_ viewsJSON: String) {
        host.syncHostViews(viewsJSON: viewsJSON)
    }

    func registerImage(_ source: String, bytes: [UInt8]) {
        host.registerImage(source: source, bytes: bytes)
    }

    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double) {
        beginTextInput(text, in: rect, fontSize: fontSize, secure: false, multiline: false, monospaced: false)
    }

    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                        secure: Bool, multiline: Bool, monospaced: Bool) {
        beginTextInput(text, in: rect, fontSize: fontSize, secure: secure,
                       multiline: multiline, monospaced: monospaced, drawn: false)
    }
    func beginTextInput(_ text: String, in rect: CGRect, fontSize: Double,
                        secure: Bool, multiline: Bool, monospaced: Bool, drawn: Bool) {
        host.beginTextInput(
            text: text, x: rect.minX, y: rect.minY, width: rect.width, height: rect.height,
            fontSize: fontSize, secure: secure, multiline: multiline, monospaced: monospaced, drawn: drawn)
    }

    func setTextSelection(_ text: String, start: Int, end: Int) {
        host.setTextSelection(text: text, start: Int32(clamping: start), end: Int32(clamping: end))
    }

    func endTextInput() {
        host.endTextInput()
    }

    func scheduleRender() {
        host.scheduleRender()
    }

    func setColorScheme(dark: Bool) {
        host.setColorScheme(dark: dark)
    }

    func now() -> Double {
        host.now()
    }

    /// The page's `Date.now()` (the frame clock is `performance.now()`).
    func wallClock() -> Double {
        Double(_WebBridgeCalls.epochMilliseconds()) / 1000
    }

    func rasterize(_ spec: String) -> [UInt8] {
        host.rasterize(spec: spec)
    }

    func log(_ message: String) {
        host.log(message: message)
    }

    func openURL(_ url: String) {
        host.openURL(url: url)
    }

    func platformCommand(_ key: String, _ value: String) {
        host.platformCommand(key: key, value: value)
    }
}

/// This host's process (shared/swift_ui_core/App.swift): nothing to run
/// from `App.main`, which returns; the host drives the runtime from outside.
@_silgen_name("iso_process_host_run")
func _isoWebProcessHostRun() {}
