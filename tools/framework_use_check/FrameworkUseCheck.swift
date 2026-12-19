// Whether an app's libraries use a framework whose permission the app
// doesn't declare: CoreLocation's location manager without `location`,
// AVFoundation without `microphone` (isomer_android_app). Those frameworks
// are the Android toolchain's implicit dependencies, so any library can
// import them with no dependency named. The app declares the permission, as
// an iOS app declares it in its Info.plist, and AVFoundation links only
// then: a library that used it in an app that doesn't would otherwise stop
// the link at the framework's undefined symbols. This check runs first, and
// names the library, the framework and the attribute.
//
// CoreLocation links into every app. Only its manager needs the permission:
// its values (CLLocationCoordinate2D, CLLocation) don't, so a map can show
// coordinates without the app declaring a location. A gate limits the check
// to the declarations that need the permission.
//
//   framework_use_check @<params>
//
// The parameters file has one argument a line (Bazel's multiline format):
//
//   --app <the app's label> --rule <its macro>
//   --framework <Module>=<what to set>          (each undeclared framework)
//   --gate <Module>=<declaration>   (only uses of that declaration and the
//                                    ones it prefixes count, demangled:
//                                    CoreLocation=CoreLocation.CLLocationManager)
//   --library <owner's label>=<static library or object>   (each linked)
//   --output <file written when nothing uses them>
//   --expect <Module>        (each framework a test expects the check to
//                             stop on: then it passes, writing the message
//                             to the output, when exactly those are used)
//
// A library uses a framework when its objects name the framework's symbols:
// Swift's mangled names of a module's declarations start with
// `$s<length><Module>` (`$s12CoreLocation…`), whichever module refers to
// them. With a gate, such a name counts only when it demangles to the gate's
// declaration or one it prefixes (`CoreLocation.CLLocationManager` covers the
// manager and `CLLocationManagerDelegate`). The names are demangled because
// Swift abbreviates repeated words inside them, so `CLLocationManager` is not
// spelled out after `CoreLocation`. The framework's own libraries aren't
// passed.

import ArgumentParser
import Foundation

@main
struct FrameworkUseCheck: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "framework_use_check",
        abstract: "Fails when an app's libraries use a framework the app doesn't declare.")

    @Option(help: "The app's label.")
    var app: String

    @Option(help: "The macro that declares it (isomer_android_app).")
    var rule: String

    @Option(help: "An undeclared framework and what declares it: <Module>=<attribute> (repeatable).")
    var framework: [String] = []

    @Option(help: "Limits a framework to uses of a declaration: <Module>=<declaration> (repeatable).")
    var gate: [String] = []

    @Option(help: "A library the app links: <owner's label>=<path> (repeatable).")
    var library: [String] = []

    @Option(help: "Written when none of them uses an undeclared framework.")
    var output: String

    @Option(help: "A framework a test expects the check to stop on (repeatable): it passes when exactly these are used.")
    var expect: [String] = []

    static func main() {
        // Bazel passes the arguments in a file, `@<path>`, one a line.
        var arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.count == 1, arguments[0].hasPrefix("@") {
            let path = String(arguments[0].dropFirst())
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
                FileHandle.standardError.write(Data("framework_use_check: can't read \(path)\n".utf8))
                Foundation.exit(2)
            }
            arguments = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        }
        main(arguments)
    }

    func run() throws {
        let frameworks = try framework.map { try pair($0, "--framework") }
        let libraries = try library.map { try pair($0, "--library") }
        let gates = Dictionary(try gate.map { try pair($0, "--gate") }, uniquingKeysWith: { $1 })
        // Each framework's symbols' prefix: `$s` and the module's name with
        // its length, as Swift mangles it.
        let prefixes = frameworks.map {
            (module: $0.0, attribute: $0.1, bytes: Array("$s\($0.0.utf8.count)\($0.0)".utf8), gate: gates[$0.0])
        }

        var uses: [(library: String, module: String)] = []
        for (owner, path) in libraries {
            let data: Data
            do {
                data = try Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped)
            } catch {
                throw CheckError("can't read \(path) (\(owner)): \(error)")
            }
            for prefix in prefixes where usesFramework(data, prefix.bytes, gate: prefix.gate) {
                if !uses.contains(where: { $0.library == owner && $0.module == prefix.module }) {
                    uses.append((owner, prefix.module))
                }
            }
        }

        if uses.isEmpty && expect.isEmpty {
            try Data("none of \(libraries.count) libraries uses \(frameworks.map(\.0).joined(separator: " or "))\n".utf8)
                .write(to: URL(fileURLWithPath: output))
            return
        }
        var message = ""
        for prefix in prefixes {
            let users = uses.filter { $0.module == prefix.module }.map(\.library)
            guard !users.isEmpty else { continue }
            if let gate = prefix.gate {
                message += """
                    error: \(shown(app)) uses \(gate), which needs a permission it doesn't declare. \
                    Set `\(prefix.attribute)` on the app's \(rule): it declares the permission \
                    (docs/hermetic_toolchains.md). Used by:

                    """
            } else {
                message += """
                    error: \(shown(app)) uses \(prefix.module), which it doesn't declare. \
                    Set `\(prefix.attribute)` on the app's \(rule): it declares the permission \
                    and links Isomer's \(prefix.module) (docs/hermetic_toolchains.md). Used by:

                    """
            }
            for user in users { message += "  \(shown(user))\n" }
        }
        if !expect.isEmpty {
            let used = Set(uses.map(\.module))
            guard used == Set(expect) else {
                throw CheckError("expected the check to stop on \(expect.sorted().joined(separator: ", ")), but \(used.isEmpty ? "nothing is used" : "used: \(used.sorted().joined(separator: ", "))")")
            }
            try Data(message.utf8).write(to: URL(fileURLWithPath: output))
            return
        }
        FileHandle.standardError.write(Data(message.utf8))
        throw ExitCode(1)
    }

    /// `<key>=<value>`, split at the first `=`.
    private func pair(_ argument: String, _ option: String) throws -> (String, String) {
        guard let equals = argument.firstIndex(of: "=") else {
            throw CheckError("\(option) \(argument): expected <key>=<value>")
        }
        return (String(argument[..<equals]), String(argument[argument.index(after: equals)...]))
    }
}

/// A label as written in a BUILD file: the main repository's without its
/// `@@` (Bazel's canonical form of `//pkg:name`).
func shown(_ label: String) -> String {
    label.hasPrefix("@@//") ? String(label.dropFirst(2)) : label
}

/// Whether `data` names a symbol starting with `prefix` and, with a gate,
/// one that demangles to the gated declaration.
func usesFramework(_ data: Data, _ prefix: [UInt8], gate: String?) -> Bool {
    var found = false
    occurrences(of: prefix, in: data) { symbol in
        guard let gate else { return true }
        guard let name = demangled(symbol) else { return false }
        return names(name, gate)
    } stop: { found = true }
    return found
}

/// Whether a demangled symbol refers to `declaration` or a declaration whose
/// name it prefixes (`CoreLocation.CLLocationManager` and
/// `CoreLocation.CLLocationManagerDelegate`, not `CoreLocation.CLLocation`).
func names(_ demangled: String, _ declaration: String) -> Bool {
    var rest = demangled[...]
    while let range = rest.range(of: declaration) {
        // Not inside a longer qualified name (`Other.CoreLocation…`).
        if range.lowerBound == demangled.startIndex || !isIdentifier(demangled[demangled.index(before: range.lowerBound)]) {
            return true
        }
        rest = demangled[range.upperBound...]
    }
    return false
}

private func isIdentifier(_ character: Character) -> Bool {
    character.isLetter || character.isNumber || character == "_" || character == "."
}

/// Calls `matches` with each symbol in `data` that starts with `prefix` (the
/// prefix and the symbol characters after it), until it returns true; then
/// `stop`.
func occurrences(of prefix: [UInt8], in data: Data, _ matches: ([UInt8]) -> Bool, stop: () -> Void) {
    guard let first = prefix.first, data.count >= prefix.count else { return }
    data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
        let bytes = buffer.bindMemory(to: UInt8.self)
        let base = bytes.baseAddress!
        let last = bytes.count - prefix.count
        var index = 0
        while index <= last {
            // The next candidate: memchr for the prefix's first byte.
            guard let hit = memchr(base + index, Int32(first), last - index + 1) else { return }
            index = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
            if memcmp(base + index, prefix, prefix.count) == 0 {
                var end = index + prefix.count
                while end < bytes.count, isSymbolByte(bytes[end]) { end += 1 }
                if matches(Array(bytes[index..<end])) {
                    stop()
                    return
                }
                index = end
            } else {
                index += 1
            }
        }
    }
}

/// The bytes a mangled Swift name is made of.
private func isSymbolByte(_ byte: UInt8) -> Bool {
    switch byte {
    case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
         UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"), UInt8(ascii: "$"):
        return true
    default:
        return false
    }
}

/// The Swift runtime's demangler.
@_silgen_name("swift_demangle")
private func swiftDemangle(
    _ mangledName: UnsafePointer<CChar>?, _ mangledNameLength: Int,
    _ outputBuffer: UnsafeMutablePointer<CChar>?, _ outputBufferSize: UnsafeMutablePointer<Int>?,
    _ flags: UInt32
) -> UnsafeMutablePointer<CChar>?

/// `symbol` demangled, or nil when it isn't a Swift name.
func demangled(_ symbol: [UInt8]) -> String? {
    symbol.withUnsafeBufferPointer { buffer in
        buffer.withMemoryRebound(to: CChar.self) { name in
            guard let result = swiftDemangle(name.baseAddress, name.count, nil, nil, 0) else { return nil }
            defer { free(result) }
            return String(cString: result)
        }
    }
}

struct CheckError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
