// Whether an app's libraries use a framework whose permission the app
// doesn't declare: CoreLocation without `location`, AVFoundation without
// `microphone` (isomer_android_app). Those frameworks are the Android
// toolchain's implicit dependencies, so any library can import them with no
// dependency named; the app links them only when it declares the
// permission, as an iOS app declares it in its Info.plist. A library that
// uses one in an app that doesn't would otherwise stop the link at the
// framework's undefined symbols: this check runs first, and names the
// library, the framework and the attribute.
//
//   framework_use_check @<params>
//
// The parameters file has one argument a line (Bazel's multiline format):
//
//   --app <the app's label> --rule <its macro>
//   --framework <Module>=<what to set>          (each undeclared framework)
//   --library <owner's label>=<static library or object>   (each linked)
//   --output <file written when nothing uses them>
//   --expect <Module>        (each framework a test expects the check to
//                             stop on: then it passes, writing the message
//                             to the output, when exactly those are used)
//
// A library uses a framework when its objects name the framework's symbols:
// Swift's mangled names of a module's declarations start with
// `$s<length><Module>` (`$s12CoreLocation…`), whichever module refers to
// them. The framework's own libraries aren't passed.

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
        // Each framework's symbols' prefix: `$s` and the module's name with
        // its length, as Swift mangles it.
        let prefixes = frameworks.map { (module: $0.0, attribute: $0.1, bytes: Array("$s\($0.0.utf8.count)\($0.0)".utf8)) }

        var uses: [(library: String, module: String)] = []
        for (owner, path) in libraries {
            let data: Data
            do {
                data = try Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped)
            } catch {
                throw CheckError("can't read \(path) (\(owner)): \(error)")
            }
            for prefix in prefixes where contains(data, prefix.bytes) {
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
            message += """
                error: \(shown(app)) uses \(prefix.module), which it doesn't declare. \
                Set `\(prefix.attribute)` on the app's \(rule): it declares the permission \
                and links Isomer's \(prefix.module) (docs/hermetic_toolchains.md). Used by:

                """
            for user in users { message += "  \(shown(user))\n" }
        }
        if !expect.isEmpty {
            let used = Set(uses.map(\.module))
            guard used == Set(expect) else {
                throw CheckError("expected the check to stop on \(expect.sorted().joined(separator: ", ")), but \(used.isEmpty ? "nothing is used" : "used: \(used.sorted().joined(separator: ", "))")")
            }
            print(message, terminator: "")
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

/// Whether `data` has `needle` in it.
func contains(_ data: Data, _ needle: [UInt8]) -> Bool {
    guard let first = needle.first, data.count >= needle.count else { return false }
    return data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Bool in
        let bytes = buffer.bindMemory(to: UInt8.self)
        let last = bytes.count - needle.count
        var index = 0
        while index <= last {
            // The next candidate: memchr for the needle's first byte.
            guard let found = memchr(bytes.baseAddress! + index, Int32(first), last - index + 1) else { return false }
            index = bytes.baseAddress!.distance(to: found.assumingMemoryBound(to: UInt8.self))
            if memcmp(bytes.baseAddress! + index, needle, needle.count) == 0 { return true }
            index += 1
        }
        return false
    }
}

struct CheckError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
