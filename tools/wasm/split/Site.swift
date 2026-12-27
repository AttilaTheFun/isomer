// Which split a site has, and its addresses anew once it is split.

/// FNV-1a, 64 bits.
func hash(_ bytes: some Sequence<UInt8>, from start: UInt64 = 0xcbf2_9ce4_8422_2325) -> UInt64 {
    bytes.reduce(start) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
}

/// Which build a part is of: the module's bytes and which function is in which
/// part. Not the module's alone: what a first screen runs is found by running
/// it, so one module can be split in two ways.
func buildID(of module: [UInt8], split manifest: String) -> String {
    let digits = String(hash(manifest.utf8, from: hash(module)), radix: 16)
    return String(repeating: "0", count: 16 - digits.count) + digits
}

/// The site's stamp (`?v=<number>`, defs.bzl's static_site) in a page or a
/// module.
func stamp(in text: String) -> Substring? {
    text.firstMatch(of: /\?v=([0-9]+)/)?.1
}

/// The stamp a site has once it is split: the one it had is of what it held
/// before, and a browser would keep one split's app.wasm beside another's
/// parts.
func stamp(_ stamp: Substring, split build: String) -> String {
    String(hash(build.utf8, from: hash(stamp.utf8)))
}

/// A page or a module with the site's addresses at another stamp.
func restamped(_ text: String, from old: Substring, to new: String) -> String {
    text.replacing(/\?v=([0-9]+)/) { $0.1 == old ? "?v=" + new : String($0.0) }
}
