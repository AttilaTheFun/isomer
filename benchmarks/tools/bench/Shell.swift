// Running the tools the runner drives (bazel, the frameworks' CLIs, adb,
// xcodebuild): their output, and a clear error when one fails.

import Foundation

struct CommandFailed: Error, CustomStringConvertible {
    let command: String
    let status: Int32
    let output: String

    var description: String { "`\(command)` exited \(status):\n\(output.suffix(4000))" }
}

@discardableResult
func run(_ arguments: [String], in directory: String? = nil, environment: [String: String] = [:], quiet: Bool = true) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = arguments
    if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    var output = Data()
    let handle = pipe.fileHandleForReading
    while true {
        let chunk = handle.availableData
        if chunk.isEmpty { break }
        output.append(chunk)
        if !quiet { FileHandle.standardError.write(chunk) }
    }
    process.waitUntilExit()
    let text = String(decoding: output, as: UTF8.self)
    guard process.terminationStatus == 0 else {
        throw CommandFailed(command: arguments.joined(separator: " "), status: process.terminationStatus, output: text)
    }
    return text
}

func log(_ line: String) {
    FileHandle.standardError.write(Data("[bench] \(line)\n".utf8))
}

func sleep(seconds: Double) {
    Thread.sleep(forTimeInterval: seconds)
}

/// `bazel` as bazelisk again for the commands the runner runs: under `bazel
/// run`, bazelisk puts the Bazel it chose for this module first on PATH (its
/// downloads/…/bin), so another workspace (Valdi's, which pins an 8.x)
/// would be built by this module's Bazel, not its own.
func useBazeliskForBazel() {
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    let kept = path.split(separator: ":").filter { !$0.contains("/bazelisk/downloads/") }
    setenv("PATH", kept.joined(separator: ":"), 1)
    unsetenv("BAZELISK_SKIP_WRAPPER")
}
