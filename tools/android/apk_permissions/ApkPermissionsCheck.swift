// A built APK's manifest checked for the permissions an app needs (and for
// those it must not ask for), as aapt2 reads them from the APK itself:
// what the device sees, whatever merged the manifest.
//
//   apk_permissions_check --aapt2 <aapt2> --apk <app.apk> \
//       [--require <permission>]… [--forbid <permission>]…
//
// Each option may also come from the environment, as
// isomer_android_permissions_test (@isomer_android//:defs.bzl) passes them:
// ISOMER_AAPT2, ISOMER_APK, and ISOMER_REQUIRE / ISOMER_FORBID (comma-
// separated). Exits 1, naming what is wrong, when a required permission is
// missing or a forbidden one is there.

import ArgumentParser
import Foundation

@main
struct ApkPermissionsCheck: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "apk_permissions_check",
        abstract: "Checks the permissions a built APK's manifest declares.")

    @Option(help: "aapt2, which reads the APK's manifest.")
    var aapt2: String = environment("ISOMER_AAPT2")

    @Option(help: "The APK.")
    var apk: String = environment("ISOMER_APK")

    @Option(help: "A permission the manifest must declare (repeatable).")
    var require: [String] = environment("ISOMER_REQUIRE").split(separator: ",").map(String.init)

    @Option(help: "A permission the manifest must not declare (repeatable).")
    var forbid: [String] = environment("ISOMER_FORBID").split(separator: ",").map(String.init)

    mutating func validate() throws {
        if aapt2.isEmpty { throw ValidationError("no aapt2: --aapt2 or ISOMER_AAPT2") }
        if apk.isEmpty { throw ValidationError("no APK: --apk or ISOMER_APK") }
        if require.isEmpty && forbid.isEmpty { throw ValidationError("nothing to check: --require or --forbid") }
    }

    func run() throws {
        let declared = try permissions()
        var failures = 0
        for permission in require {
            if declared.contains(permission) {
                print("ok: \(permission) is declared")
            } else {
                print("FAIL: \(apk) doesn't declare \(permission)")
                failures += 1
            }
        }
        for permission in forbid {
            if declared.contains(permission) {
                print("FAIL: \(apk) declares \(permission), which it must not")
                failures += 1
            } else {
                print("ok: \(permission) isn't declared")
            }
        }
        if failures > 0 {
            print("The manifest declares: \(declared.isEmpty ? "no permissions" : declared.sorted().joined(separator: ", "))")
            throw ExitCode(1)
        }
    }

    /// The permissions the APK's manifest asks for (`<uses-permission>`
    /// and `<uses-permission-sdk-23>`), by name.
    private func permissions() throws -> Set<String> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: aapt2)
        process.arguments = ["dump", "permissions", apk]
        let output = Pipe()
        // Its errors go to a file, read once it has exited: a second pipe
        // read after the first could fill while aapt2 waits on it.
        let errorsURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("apk_permissions-\(UUID().uuidString).err")
        guard FileManager.default.createFile(atPath: errorsURL.path, contents: nil) else {
            throw CheckError("couldn't create \(errorsURL.path)")
        }
        defer { try? FileManager.default.removeItem(at: errorsURL) }
        let errors = try FileHandle(forWritingTo: errorsURL)
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try errors.close()
        let errorData = (try? Data(contentsOf: errorsURL)) ?? Data()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw CheckError("aapt2 couldn't read \(apk)'s manifest (exit \(process.terminationStatus)): \(message)")
        }
        // "uses-permission: name='android.permission.INTERNET'" (and
        // "uses-permission-sdk-23: …"); "permission: …" lines are the
        // permissions the app defines, not ones it asks for.
        var names: Set<String> = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard line.hasPrefix("uses-permission"), let start = line.range(of: "name='") else { continue }
            let rest = line[start.upperBound...]
            if let end = rest.firstIndex(of: "'") { names.insert(String(rest[..<end])) }
        }
        return names
    }
}

/// An option's value from the environment ("" when it isn't set).
func environment(_ name: String) -> String {
    ProcessInfo.processInfo.environment[name] ?? ""
}

struct CheckError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
