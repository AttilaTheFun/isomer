// Runs an app on apksim (github.com/aglose/apksim, in CI's image at
// /opt/apksim: Android headless in one JVM, no emulator) and drives it by its
// control channel: what the checks here share (apksim_storybook,
// apksim_insets, apksim_gestures).

import Foundation
import Glibc

package struct Failure: Error, CustomStringConvertible {
    package let description: String
    package init(_ message: String) { description = message }
}

/// A loopback port no one is listening on, as the system picks one: bound
/// at port 0, read back, released. (A port picked at random can be another
/// process's: apksim then can't listen, and its control channel answers
/// as someone else.)
package func freePort() throws -> UInt16 {
    let fd = Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
    guard fd >= 0 else { throw Failure("no socket for a free port") }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer -> Int32 in
            guard Glibc.bind(fd, pointer, size) == 0 else { return -1 }
            return getsockname(fd, pointer, &size)
        }
    }
    guard bound == 0 else { throw Failure("no free loopback port") }
    return UInt16(bigEndian: address.sin_port)
}

/// How apksim stands: running, or how it ended.
package func status(of process: Process) -> String {
    if process.isRunning { return "apksim is still running" }
    let how = process.terminationReason == .uncaughtSignal ? "signal" : "exit"
    return "apksim ended (\(how) \(process.terminationStatus))"
}

/// Whether apksim's own log shows it received `command` on its control
/// channel (`[apksim] control <time> <command>`), within `timeout`: the
/// proof that the answers come from the apksim launched, not from another
/// process that held the port first (an answer, or apksim still running at
/// that moment, proves nothing: its bind can fail a moment later).
package func received(_ command: String, in path: String, timeout: TimeInterval = 5) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        if text.split(separator: "\n").contains(where: { $0.hasPrefix("[apksim] control ") && $0.hasSuffix(" " + command) }) {
            return true
        }
        usleep(50_000)
    } while Date() < deadline
    return false
}

/// The last `count` lines of apksim's log, for a failure's message.
package func logTail(_ path: String, _ count: Int = 20) -> String {
    let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(count).joined(separator: "\n")
}

/// A program's standard output, or a failure naming it.
package func output(_ arguments: [String], in directory: String) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = arguments
    process.currentDirectoryURL = URL(fileURLWithPath: directory)
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw Failure("\(arguments.joined(separator: " ")) failed (exit \(process.terminationStatus))")
    }
    return String(decoding: data, as: UTF8.self)
}

/// The signed .apk a label builds: built with Bazel in the caller's workspace.
package func builtAPK(_ target: String) throws -> String {
    let workspace = ProcessInfo.processInfo.environment["BUILD_WORKING_DIRECTORY"] ?? FileManager.default.currentDirectoryPath
    _ = try output(["bazel", "build", target], in: workspace)
    let root = try output(["bazel", "info", "execution_root"], in: workspace).trimmingCharacters(in: .whitespacesAndNewlines)
    let files = try output(["bazel", "cquery", target, "--output=files"], in: workspace).split(whereSeparator: \.isNewline)
    guard let apk = files.first(where: { $0.hasSuffix(".apk") && !$0.hasSuffix("_unsigned.apk") }) else {
        throw Failure("\(target) built no signed .apk")
    }
    return root + "/" + apk
}

/// apksim's control channel (--control PORT): one command a line, one answer
/// a line.
package final class Control {
    private let socket: Int32
    private var buffer: [UInt8] = []

    package init(port: UInt16, process: Process, timeout: TimeInterval = 60) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let fd = Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Glibc.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if connected == 0 {
                var limit = timeval(tv_sec: 120, tv_usec: 0)
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
                socket = fd
                return
            }
            close(fd)
            guard process.isRunning else { throw Failure("apksim ended before its control channel opened (apksim.log)") }
            guard Date() < deadline else { throw Failure("apksim's control channel never opened (apksim.log)") }
            usleep(50_000)
        }
    }

    deinit { close(socket) }

    package func send(_ command: String) throws -> String {
        let line = Array((command + "\n").utf8)
        let sent = line.withUnsafeBytes { Glibc.send(socket, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL)) }
        guard sent == line.count else { throw Failure("\(command): the control channel closed") }
        while true {
            if let end = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let answer = String(decoding: buffer[..<end], as: UTF8.self)
                buffer.removeSubrange(...end)
                return answer
            }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let count = chunk.withUnsafeMutableBytes { recv(socket, $0.baseAddress, $0.count, 0) }
            guard count > 0 else {
                let slow = count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)
                throw Failure("\(command): \(slow ? "no answer in 120 s" : "no answer, apksim closed the channel")")
            }
            buffer += chunk[..<count]
        }
    }
}

/// What `work` gives, or its failure with how apksim stands and the end of
/// its log: that is where an app that ended says why.
package func explained<T>(_ process: Process, log: String, _ work: () throws -> T) throws -> T {
    do {
        return try work()
    } catch {
        // One that is ending writes its last lines.
        for _ in 0..<40 where process.isRunning { usleep(50_000) }
        throw Failure("\(error); \(status(of: process)). \(ending(of: log))")
    }
}

/// Why apksim ended, in its own words (`[apksim] exit 11: the main thread did
/// not answer for …`, with that thread's stack), or the end of its log where
/// it says nothing.
package func ending(of log: String) -> String {
    let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    guard let exit = lines.lastIndex(where: { $0.hasPrefix("[apksim] exit ") }) else { return "\(log) ends:\n\(logTail(log, 40))" }
    return "\(log) says:\n\(lines[exit...].prefix(40).joined(separator: "\n"))"
}

/// The launcher: CI's image's, else `apksim` on PATH.
package let defaultLauncher = FileManager.default.isExecutableFile(atPath: "/opt/apksim/apksim") ? "/opt/apksim/apksim" : "apksim"

/// `apk` running on apksim, its log at `logPath`: launched on a free port,
/// and again on another when apksim couldn't listen on it (taken in the
/// moment between), at most three tries. `first` is what it answered to the
/// first `settle`. An app whose main thread doesn't answer for a minute is
/// ended, with every thread's stack in the log: apksim's own 5 s are the
/// clock's, and count its work for `ui tree`, so on a full machine an app
/// that is well went by them.
package func launchApp(_ apk: String, on launcher: String, log logPath: String) throws -> (process: Process, control: Control, first: String) {
    let files = FileManager.default
    for attempt in 1...3 {
        let port = try freePort()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [launcher, "--control", "\(port)", "--headless", "--timeout", "3600", "--anr-timeout", "60", apk]
        _ = files.createFile(atPath: logPath, contents: nil)
        let log = try FileHandle(forWritingTo: URL(fileURLWithPath: logPath))
        process.standardOutput = log
        process.standardError = log
        try process.run()
        do {
            let control = try Control(port: port, process: process)
            let first = try control.send("settle 30000 300")
            // The answer must be apksim's: its own log shows the command.
            guard received("settle 30000 300", in: logPath) else {
                throw Failure("port \(port) answered, but apksim's log never showed the command: another process holds the port")
            }
            return (process, control, first)
        } catch {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            let tail = logTail(logPath), why = ending(of: logPath)
            let taken = tail.contains("Address already in use") || "\(error)".contains("another process holds the port")
            if taken, attempt < 3 {
                let attemptPath = URL(fileURLWithPath: logPath).deletingPathExtension().path + "-attempt\(attempt).log"
                print("apksim: port \(port) was taken; launching again")
                try? files.removeItem(atPath: attemptPath)
                try? files.moveItem(atPath: logPath, toPath: attemptPath)
                continue
            }
            throw Failure("the launch failed: \(error); \(status(of: process)). \(why)")
        }
    }
    throw Failure("apksim never launched")
}
