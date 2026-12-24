// What a guest may ask of the computer it is shown on: a wasm bundle, which
// can be code the app downloaded, with the network to send things to, or an
// app that runs on another computer (a remote session). Its platform channel
// and its launch environment carry less than the app's own calls do.
// `WasmFeatureRuntime` applies these limits before a host's `hostValue` and
// `onPlatformCommand`, `WasmKitRuntime` to the guest's WASI environment,
// `IsomerRemoteSession` to a session, and Apple's tree renderer to what a
// guest's tree opens by itself (`treeOfGuest`).

public enum GuestAccess {
    /// Whether a guest may read this environment variable: Isomer's own
    /// switches (`ISO_FRAME_LOG`), none of them a secret by its name
    /// (`ISO_DRIVER_TOKEN`), and nothing else a person's session holds.
    public static func mayRead(environmentVariable name: String) -> Bool {
        guard name.hasPrefix("ISO_") else { return false }
        let upper = name.uppercased()
        return !["TOKEN", "KEY", "SECRET", "PASSWORD"].contains { upper.contains($0) }
    }

    /// Whether the host answers this `hostValue` key for a guest: any but
    /// "env:<NAME>" of a variable it may not read.
    public static func mayRead(hostValue key: String) -> Bool {
        guard key.hasPrefix("env:") else { return true }
        return mayRead(environmentVariable: String(key.dropFirst(4)))
    }

    /// Whether a guest may open any scheme but `file:` here, unless its host
    /// says otherwise. On a phone a link opens an app and starts no program;
    /// a desktop's opens what the scheme names.
    #if os(macOS) || os(Linux) || os(Windows)
    public static let opensCustomSchemes = false
    #else
    public static let opensCustomSchemes = true
    #endif

    /// The address to open when a guest asks for `address`, nil for one it
    /// may not open: a web page, an email or a phone number. Windows and the
    /// Mac start whatever program or file they are given, so a path or a
    /// `file:` URL is never opened. With `customSchemes`, any other scheme
    /// is (a phone's links into apps).
    ///
    /// Spaces, control characters and quotes come back percent-encoded: a
    /// system may put the address on another program's command line.
    public static func link(_ address: String, customSchemes: Bool = opensCustomSchemes) -> String? {
        guard let colon = address.firstIndex(of: ":") else { return nil }
        let scheme = address[..<colon].lowercased()
        // A scheme's own characters (RFC 3986); one letter is a drive.
        guard scheme.utf8.count > 1, let first = scheme.utf8.first, (0x61...0x7A).contains(first),
              scheme.utf8.allSatisfy({ (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || "+-.".utf8.contains($0) })
        else { return nil }
        guard ["http", "https", "mailto", "tel"].contains(scheme) || (customSchemes && scheme != "file") else { return nil }
        let digits = Array("0123456789ABCDEF".unicodeScalars)
        var link = String.UnicodeScalarView()
        for scalar in address.unicodeScalars {
            if scalar.value <= 0x20 || scalar.value == 0x7F || scalar == "\"" {
                link.append(contentsOf: ["%", digits[Int(scalar.value >> 4)], digits[Int(scalar.value & 15)]])
            } else {
                link.append(scalar)
            }
        }
        return String(link)
    }
}
