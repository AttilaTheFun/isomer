// What a guest may ask of the computer it runs on. A guest can be code the
// app downloaded, with the network to send things to, so its platform
// channel (`iso_hot.host_value`, `iso_hot.platform_command`) and its WASI
// environment carry less than the app's own calls do. Every embedding gets
// these limits: `WasmFeatureRuntime` applies them before the host's
// `hostValue` and `onPlatformCommand`, `WasmKitRuntime` to the environment.

public enum WasmGuestAccess {
    /// Whether a guest may read this environment variable: Isomer's own
    /// switches (`ISO_FRAME_LOG`), none of them a token
    /// (`ISO_DRIVER_TOKEN`), and nothing else a person's session holds.
    public static func mayRead(environmentVariable name: String) -> Bool {
        name.hasPrefix("ISO_") && !name.uppercased().contains("TOKEN")
    }

    /// Whether the host answers this `hostValue` key for a guest: any but
    /// "env:<NAME>" of a variable it may not read.
    public static func mayRead(hostValue key: String) -> Bool {
        guard key.hasPrefix("env:") else { return true }
        return mayRead(environmentVariable: String(key.dropFirst(4)))
    }

    /// The address to open when a guest asks for `address`, nil for one it
    /// may not open: a web page, an email or a phone number. Windows and the
    /// Mac start whatever program or file they are given, so a path or a
    /// `file:` URL is never opened. With `customSchemes`, any other scheme
    /// is (an iPhone's links into apps).
    ///
    /// Spaces, control characters and quotes come back percent-encoded: a
    /// system may put the address on another program's command line.
    public static func link(_ address: String, customSchemes: Bool = false) -> String? {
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
