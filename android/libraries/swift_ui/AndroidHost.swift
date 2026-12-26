// Android host bridge: the shared `HostBridge` implemented over the swift_ffi
// `AndroidHost` that Kotlin passed to `nativeStart` (see AndroidBridge.swift).
// Drawing is serialized into one byte array per frame (returned by the
// `nativeRender` export; see DrawListDecoder.kt for the format); everything
// else calls up through the generated JNI foreign proxy with real values.

internal import Foundation
internal import IsomerSwiftUICore
internal import IsomerSwiftUI

final class AndroidHostState {
    static let shared = AndroidHostState()

    var renderScheduled = false
}

func androidLog(_ message: String) {
    _ = message.withCString { cMessage in
        "Isomer".withCString { cTag in
            __android_log_write(Int32(ANDROID_LOG_INFO.rawValue), cTag, cMessage)
        }
    }
}

// MARK: - HostBridge implementation

struct AndroidHostBridge: HostBridge {
    /// Where its root's render requests go: the process's root's, or a
    /// scene's own (AndroidScene).
    var state: AndroidHostState = .shared
    var host: any AndroidHost { androidHost! }

    // Drawing is MetalRenderer's job — it wraps this bridge, draws every
    // pixel through Isomer Metal's GLES backend, and only calls the services half
    // below. The HostBridge drawing methods default to no-ops in the core, so
    // this bridge no longer implements them.

    func rasterize(_ spec: String) -> [UInt8] {
        androidHost?.rasterize(spec: spec) ?? []
    }

    func captureScreenshot() async -> [UInt8]? {
        guard let png = await androidHost?.captureScreen(), !png.isEmpty else { return nil }
        return png
    }

    func hostValue(_ key: String) -> String? {
        // The runtime's debug switches are the process's environment, as
        // every host's (HostBridge's default).
        if key.hasPrefix("env:") {
            return ProcessInfo.processInfo.environment[String(key.dropFirst(4))]
        }
        guard let value = androidHost?.hostValue(key: key), !value.isEmpty else { return nil }
        return value
    }

    func hostRequest(_ key: String, _ value: String) async -> String? {
        await androidHost?.hostRequest(key: key, value: value)
    }

    func registerImage(_ source: String, bytes: [UInt8]) {
        androidHost?.registerImage(source: source, bytes: bytes)
    }

    func measureText(_ text: String, fontSize: Double, weight: Int, wrapWidth: Double?) -> CGSize {
        measureText(text, fontSize: fontSize, weight: weight, family: nil, wrapWidth: wrapWidth)
    }

    /// `Font.custom`'s family: measured with the app's bundled typeface by
    /// that name (HostServices.bundledTypeface), the one Compose draws.
    func measureText(_ text: String, fontSize: Double, weight: Int, family: String?, wrapWidth: Double?) -> CGSize {
        measureText(text, fontSize: fontSize, weight: weight, family: family, design: nil, wrapWidth: wrapWidth)
    }

    func measureText(_ text: String, fontSize: Double, weight: Int, family: String?, design: String?,
                     wrapWidth: Double?) -> CGSize {
        let metrics = host.measureText(
            text: text, fontSize: fontSize, weight: Int32(weight), family: family ?? "", design: design ?? "",
            wrapWidth: wrapWidth ?? -1)
        return CGSize(width: metrics.width, height: metrics.height)
    }

    var caretPositions: HostCaretPositions? {
        { text, size, weight, family, design in
            // Choose grapheme boundaries here, with the same Swift Unicode
            // tables used for line breaking, then measure in context in Paint.
            var offsets: [Int32] = [0]
            var end: Int32 = 0
            for character in text {
                end += Int32(character.utf16.count)
                offsets.append(end)
            }
            return androidHost?.caretPositions(text: text, fontSize: size, weight: Int32(weight),
                                               family: family ?? "", design: design ?? "", offsets: offsets)
        }
    }

    func textLineHeight(fontSize: Double, weight: Int, family: String?, design: String?) -> Double {
        measureText("M", fontSize: fontSize, weight: weight, family: family,
                    design: design, wrapWidth: nil).height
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
        state.renderScheduled = true
    }

    func now() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000
    }

    /// Seconds since 1970 (the skim Foundation's `Date()`).
    func wallClock() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_REALTIME, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000
    }

    func log(_ message: String) {
        androidLog(message)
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
func _isoAndroidProcessHostRun() {}
