import IsomerWasmHost
import IsomerWasmRuntime
import SwiftFFIWasmHost
import Testing

/// An engine that runs no wasm: it keeps the imports a guest would call.
@MainActor
private final class AskingEngine: WasmRuntime {
    var imports: WasmHostImports?
    func launch(wasm: [UInt8], hostImports: WasmHostImports) throws { imports = hostImports }
    func installDependencies(prefix: String, _ dependencies: [String: SwiftFFIDependency]) {}
    func call(_ name: String, _ args: [WasmScalar]) throws -> WasmScalar? { nil }
    func readBytes(_ ptr: UInt32, _ len: UInt32) -> [UInt8] { [] }
    func writeBytes(_ ptr: UInt32, _ bytes: [UInt8]) {}
}

/// A host that answers every key and runs every command, and what reached it
/// from a guest.
@MainActor
private final class OpenHost {
    let engine = AskingEngine()
    let feature: WasmFeatureRuntime
    var asked: [String] = []
    var commands: [[String]] = []

    init(customSchemes: Bool = false) {
        let engine = engine
        feature = WasmFeatureRuntime(runtime: { _ in engine }, log: { _ in })
        feature.opensCustomSchemes = customSchemes
        feature.hostValue = { [unowned self] key in
            asked.append(key)
            return "answered"
        }
        feature.onPlatformCommand = { [unowned self] key, value in commands.append([key, value]) }
        feature.load(bundle: WasmBundle(label: "asks", wasm: []))
    }

    func guestReads(_ key: String) -> String? { engine.imports?.hostValue(key) }

    /// What the host opens when the guest opens `address`.
    func guestOpens(_ address: String) -> [String] {
        commands = []
        engine.imports?.onPlatformCommand("openURL", address)
        return commands.map { $0[1] }
    }
}

@MainActor
@Suite struct WasmGuestAccessTests {
    @Test func aGuestReadsIsomersSwitchesAlone() {
        let host = OpenHost()
        #expect(host.guestReads("env:ISO_FRAME_LOG") == "answered")
        #expect(host.guestReads("pasteboard") == "answered")
        for key in ["env:PATH", "env:HOME", "env:GITHUB_TOKEN", "env:", "env:iso_frame_log", "env: ISO_FRAME_LOG",
                    "env:ISO_DRIVER_TOKEN", "env:ISO_DRIVE_TOKEN", "env:ISO_DRIVE_TOKEN_FILE", "env:ISO_drive_token",
                    "env:ISO_APP_API_KEY", "env:ISO_APP_SECRET", "env:ISO_APP_PASSWORD"] {
            #expect(host.guestReads(key) == nil, "\(key)")
        }
        #expect(host.asked == ["env:ISO_FRAME_LOG", "pasteboard"], "the host was asked for more")
    }

    @Test func aGuestOpensPagesMailAndPhoneNumbersAlone() {
        let host = OpenHost()
        for address in ["https://example.com/a?b=c#d", "HTTP://example.com", "mailto:a@example.com", "tel:+15551234"] {
            #expect(host.guestOpens(address) == [address])
        }
        for address in Self.neverOpened + ["myapp://page", "ms-settings:", "x-apple.systempreferences:"] {
            #expect(host.guestOpens(address) == [], "\(address)")
        }
    }

    @Test func customSchemesNeverMeanFiles() {
        let host = OpenHost(customSchemes: true)
        #expect(host.guestOpens("myapp://page") == ["myapp://page"])
        for address in Self.neverOpened {
            #expect(host.guestOpens(address) == [], "\(address)")
        }
    }

    static let neverOpened = [
        "file:///Applications/Calculator.app", "FILE:///C:/Windows/System32/calc.exe", " file:///tmp/a", "file\n:///tmp/a",
        "/usr/bin/true", "C:\\Windows\\System32\\calc.exe", "C:/Windows/System32/calc.exe", "\\\\server\\share\\a.exe",
        "calc.exe", "../a", "", ":", "://example.com",
    ]

    /// An address can end up on another program's command line.
    @Test func aLinkCarriesNoSpaceOrQuote() {
        #expect(OpenHost().guestOpens("https://example.com/\" --flag\n\u{0}\u{7F}é") == [
            "https://example.com/%22%20--flag%0A%00%7Fé",
        ])
    }

    @Test func otherCommandsPassAsTheyAre() {
        let host = OpenHost()
        host.engine.imports?.onPlatformCommand("copy", "file:///a \"b\"")
        #expect(host.commands == [["copy", "file:///a \"b\""]])
    }
}
