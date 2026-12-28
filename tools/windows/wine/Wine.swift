// Windows programs under Wine on Linux, for CI's checks of the Windows build
// (tools/windows/README.md, "Running it on Linux"): a fresh Wine prefix on an
// Xvfb display of its own, and the helpers that run programs in it.

import Foundation

public struct Failure: Error, CustomStringConvertible {
    public let description: String
    public init(_ message: String) { description = message }
}

/// A Linux path as Wine's Z: drive names it.
public func windowsPath(_ path: String) -> String {
    "Z:" + path.replacingOccurrences(of: "/", with: "\\")
}

/// Runs a program to its end, with its output into `log` when given.
@discardableResult
public func run(
    _ arguments: [String], environment: [String: String], directory: URL? = nil,
    log: URL? = nil, timeout: TimeInterval = 300
) throws -> Int32 {
    let process = try start(arguments, environment: environment, directory: directory, log: log)
    let deadline = Date().addingTimeInterval(timeout)
    while process.isRunning {
        if Date() > deadline {
            process.terminate()
            throw Failure("\(arguments.joined(separator: " ")) took more than \(Int(timeout)) s")
        }
        Thread.sleep(forTimeInterval: 0.1)
    }
    return process.terminationStatus
}

public func start(
    _ arguments: [String], environment: [String: String], directory: URL? = nil, log: URL? = nil
) throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = arguments
    process.environment = environment
    if let directory { process.currentDirectoryURL = directory }
    if let log {
        _ = FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        process.standardOutput = handle
        process.standardError = handle
    } else {
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
    }
    try process.run()
    return process
}

/// A program's standard output, trimmed ("" when it can't start).
public func output(_ arguments: [String], environment: [String: String]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = arguments
    process.environment = environment
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Xvfb on a display of its own and a fresh Wine prefix in `work`, booted;
/// `close()` ends Wine's server and the display. `environment` runs programs
/// there (DISPLAY, WINEPREFIX, Wine's errors but not its fixmes, no Mono or
/// Gecko).
public final class WineSession {
    public let environment: [String: String]
    private let xvfb: Process
    private var closed = false

    public init(work: URL, logs: URL) throws {
        var environment = ProcessInfo.processInfo.environment
        // Xvfb takes the first display that is free and writes its number once
        // it answers there. (With a number picked here, two sessions at once
        // could pick the same one, and the first to end took the other's away.)
        let xvfbLog = logs.appendingPathComponent("xvfb.log")
        xvfb = try start(["Xvfb", "-displayfd", "1", "-screen", "0", "1280x800x24", "-nolisten", "tcp"],
                         environment: environment, log: xvfbLog)
        var number: Int?
        for _ in 0..<100 where number == nil && xvfb.isRunning {
            Thread.sleep(forTimeInterval: 0.1)
            let written = (try? String(contentsOf: xvfbLog, encoding: .utf8)) ?? ""
            // A whole line: its last digits may still be coming.
            number = written.split(separator: "\n", omittingEmptySubsequences: false).dropLast().compactMap { Int($0) }.first
        }
        guard let number else {
            xvfb.terminate()
            throw Failure("Xvfb gave no display (xvfb.log)")
        }
        let display = ":\(number)"
        environment["DISPLAY"] = display
        environment["WINEPREFIX"] = work.appendingPathComponent("prefix").path
        environment["WINEDEBUG"] = "fixme-all"
        // No Mono or Gecko installers: their prompts wait for an answer forever.
        environment["WINEDLLOVERRIDES"] = "mscoree=;mshtml="
        self.environment = environment
        do {
            if try run(["wineboot", "-i"], environment: environment, log: logs.appendingPathComponent("wineboot.log")) != 0 {
                throw Failure("wineboot failed (wineboot.log)")
            }
        } catch {
            close()
            throw error
        }
    }

    public func close() {
        guard !closed else { return }
        closed = true
        _ = try? run(["wineserver", "-k"], environment: environment, timeout: 30)
        xvfb.terminate()
    }

    deinit { close() }
}
