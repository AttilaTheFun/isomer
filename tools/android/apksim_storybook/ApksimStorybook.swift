// The Android Storybook's stories on apksim (github.com/aglose/apksim, in
// CI's image at /opt/apksim): Android run headless in one JVM, no emulator.
// Each story is opened by its link (iso://story/<id>), left to settle (no
// frame wanted, nothing due on the main thread), and pictured; then, given
// main's pictures (--goldens), compared with them pixel for pixel.
//
//   apksim-storybook (--apk <Storybook .apk> | --apk-target <label>)
//                    --storybook <examples/isomer/storybook> --out <dir>
//                    [--goldens <dir> [--require-goldens] [--base <commit>]]
//                    [--commit <commit>] [--allow-changes] [--apksim <launcher>]
//                    [--only <id,…>] [--settle-ms <ms>]
//
// --commit records the commit the pictures are of (commit.txt beside them:
// main's job's, the reference later runs read). With --goldens the summary
// says which commit's pictures it compared against (and that it isn't
// --base, the pull request's base, when main's pictures of that were gone);
// with none there it says "no goldens: nothing compared", and fails under
// --require-goldens (the release, which compares with its own commit's).
//
// --apk-target builds the label with Bazel and takes its signed .apk (run by
// `bazel run` in the examples, as CI does). Relative paths are the caller's
// (bazel run's working directory). The launcher is /opt/apksim/apksim when
// the image has it, else `apksim` on PATH.
//
// apksim draws the same pictures run after run, so any difference from
// main's is the change's. It fails (exit 1) when the app ends, a story draws
// nothing, the control channel fails, or (unless --allow-changes) a settled
// story's picture differs from main's. A story that never settles (an
// indeterminate spinner) is pictured but not compared: its frame is the
// clock's. What apksim can't run (a web view's page, a GL surface, work that
// wakes the main thread from another: README.md here) stays on
// Waydroid; those stories are still pictured here, as apksim draws them.
//
// Writes android-<id>.png for each story, diff-<id>.png for each that
// changed, summary.md and apksim.log in --out.

import Foundation
import Glibc

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

/// A loopback port no one is listening on, as the system picks one: bound
/// at port 0, read back, released. (A port picked at random can be another
/// process's: apksim then can't listen, and its control channel answers
/// as someone else.)
func freePort() throws -> UInt16 {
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
func status(of process: Process) -> String {
    if process.isRunning { return "apksim is still running" }
    let how = process.terminationReason == .uncaughtSignal ? "signal" : "exit"
    return "apksim ended (\(how) \(process.terminationStatus))"
}

/// Whether apksim's own log shows it received `command` on its control
/// channel (`[apksim] control <time> <command>`), within `timeout`: the
/// proof that the answers come from the apksim launched, not from another
/// process that held the port first (an answer, or apksim still running at
/// that moment, proves nothing: its bind can fail a moment later).
func received(_ command: String, in path: String, timeout: TimeInterval = 5) -> Bool {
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
func logTail(_ path: String, _ count: Int = 20) -> String {
    let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(count).joined(separator: "\n")
}

struct Options {
    var apk = ""
    var apkTarget = ""
    var storybook = ""
    var out = ""
    var goldens: String?
    var requireGoldens = false
    var commit: String?
    var base: String?
    var allowChanges = false
    var apksim = "apksim"
    var only: [String] = []
    var settleMilliseconds = 15_000

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            func value() throws -> String {
                guard let next = rest.popFirst() else { throw Failure("\(argument) needs a value") }
                return next
            }
            switch argument {
            case "--apk": apk = try value()
            case "--apk-target": apkTarget = try value()
            case "--storybook": storybook = try value()
            case "--out": out = try value()
            case "--goldens": goldens = try value()
            case "--allow-changes": allowChanges = true
            case "--require-goldens": requireGoldens = true
            case "--commit": commit = try value()
            case "--base": base = try value()
            case "--apksim": apksim = try value()
            case "--only": only = try value().split(separator: ",").map(String.init)
            case "--settle-ms": settleMilliseconds = Int(try value()) ?? settleMilliseconds
            default: throw Failure("unknown option \(argument)")
            }
        }
        if (apk.isEmpty && apkTarget.isEmpty) || out.isEmpty || (storybook.isEmpty && only.isEmpty) {
            throw Failure("usage: apksim-storybook (--apk <apk> | --apk-target <label>) --storybook <dir> --out <dir> [--goldens <dir> [--require-goldens] [--base <commit>]] [--commit <commit>] [--allow-changes] [--apksim <launcher>] [--only <id,…>] [--settle-ms <ms>]")
        }
        // The caller's paths, as `bazel run` leaves its working directory.
        let base = ProcessInfo.processInfo.environment["BUILD_WORKING_DIRECTORY"] ?? FileManager.default.currentDirectoryPath
        func resolved(_ path: String) -> String {
            path.isEmpty || path.hasPrefix("/") ? path : URL(fileURLWithPath: base).appendingPathComponent(path).standardizedFileURL.path
        }
        apk = resolved(apk)
        storybook = resolved(storybook)
        out = resolved(out)
        goldens = goldens.map(resolved)
        if apksim == "apksim", FileManager.default.isExecutableFile(atPath: "/opt/apksim/apksim") {
            apksim = "/opt/apksim/apksim"
        }
    }
}

/// A program's standard output, or a failure naming it.
func output(_ arguments: [String], in directory: String) throws -> String {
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
func builtAPK(_ target: String) throws -> String {
    let workspace = ProcessInfo.processInfo.environment["BUILD_WORKING_DIRECTORY"] ?? FileManager.default.currentDirectoryPath
    _ = try output(["bazel", "build", target], in: workspace)
    let root = try output(["bazel", "info", "execution_root"], in: workspace).trimmingCharacters(in: .whitespacesAndNewlines)
    let files = try output(["bazel", "cquery", target, "--output=files"], in: workspace).split(whereSeparator: \.isNewline)
    guard let apk = files.first(where: { $0.hasSuffix(".apk") && !$0.hasSuffix("_unsigned.apk") }) else {
        throw Failure("\(target) built no signed .apk")
    }
    return root + "/" + apk
}

/// The Storybook's stories in its sidebar's order: the areas as Story.swift
/// lists them, each area's stories as its file does (as tools/proof does).
func stories(in storybook: String) throws -> [String] {
    let index = try String(contentsOfFile: storybook + "/Story.swift", encoding: .utf8)
    guard let list = index.firstMatch(of: #/areas: \[StoryArea\] = \[([^\]]*)\]/#) else {
        throw Failure("no areas list in \(storybook)/Story.swift")
    }
    let order = list.1.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    var areas: [String: [String]] = [:]
    let folder = storybook + "/stories"
    for name in try FileManager.default.contentsOfDirectory(atPath: folder) where name.hasSuffix(".swift") {
        let text = try String(contentsOfFile: folder + "/" + name, encoding: .utf8)
        guard let area = text.firstMatch(of: #/static let (\w+) = StoryArea\(/#) else { continue }
        areas[String(area.1)] = text.matches(of: #/(?m)^\s+"([a-z]+\.[a-z]+)", "[^"]+"/#).map { String($0.1) }
    }
    let found = order.flatMap { areas[$0] ?? [] }
    if found.isEmpty { throw Failure("no stories found in \(storybook)") }
    return found
}

/// apksim's control channel (--control PORT): one command a line, one answer
/// a line.
final class Control {
    private let socket: Int32
    private var buffer: [UInt8] = []

    init(port: UInt16, process: Process, timeout: TimeInterval = 60) throws {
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

    func send(_ command: String) throws -> String {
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
            guard count > 0 else { throw Failure("\(command): no answer (the app ended?)") }
            buffer += chunk[..<count]
        }
    }
}

struct Result {
    let story: String
    var seconds: Double
    var settled: Bool
    var problem: String?
    var changedPixels: Int?
    var golden: Bool
    /// Settled, with main's pictures at hand, but none of this story among
    /// them: a new story, or main's set is short.
    var noGolden = false
}

func run() throws -> Int32 {
    let options = try Options(Array(CommandLine.arguments.dropFirst()))
    let files = FileManager.default
    let out = URL(fileURLWithPath: options.out).standardizedFileURL
    try files.createDirectory(at: out, withIntermediateDirectories: true)
    let list = options.only.isEmpty ? try stories(in: options.storybook) : options.only
    let apk = options.apk.isEmpty ? try builtAPK(options.apkTarget) : options.apk
    // main's pictures, if any: a folder with android-<id>.png files and the
    // commit they are of (commit.txt, when main's job recorded it).
    let goldens: String? = options.goldens.flatMap { dir in
        let pictures = (try? files.contentsOfDirectory(atPath: dir))?.filter { $0.hasPrefix("android-") && $0.hasSuffix(".png") } ?? []
        return pictures.isEmpty ? nil : dir
    }
    let goldenCommit = goldens.flatMap {
        (try? String(contentsOfFile: $0 + "/commit.txt", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if goldens == nil && options.requireGoldens {
        throw Failure("no goldens: main's pictures of this commit are missing (\(options.goldens ?? "no --goldens")); main's apksim step failed, or its cache entry expired")
    }
    if let commit = options.commit {
        try (commit + "\n").write(to: out.appendingPathComponent("commit.txt"), atomically: true, encoding: .utf8)
    }
    let start = Date()

    // Launched on a free port, and again on another when apksim couldn't
    // listen on it (taken in the moment between): at most three tries.
    let logPath = out.appendingPathComponent("apksim.log").path
    var launch: (process: Process, control: Control, first: String)?
    for attempt in 1...3 {
        let port = try freePort()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [options.apksim, "--control", "\(port)", "--headless", "--timeout", "3600", apk]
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
            launch = (process, control, first)
            break
        } catch {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            let tail = logTail(logPath)
            let taken = tail.contains("Address already in use") || "\(error)".contains("another process holds the port")
            if taken, attempt < 3 {
                print("apksim-storybook: port \(port) was taken; launching again")
                try? files.removeItem(atPath: out.appendingPathComponent("apksim-attempt\(attempt).log").path)
                try? files.moveItem(atPath: logPath, toPath: out.appendingPathComponent("apksim-attempt\(attempt).log").path)
                continue
            }
            throw Failure("the launch failed: \(error); \(status(of: process)). apksim.log ends:\n\(tail)")
        }
    }
    guard let launch else { throw Failure("apksim never launched") }
    let (process, control, first) = (launch.process, launch.control, launch.first)
    defer { if process.isRunning { process.terminate() } }
    let launched = Date().timeIntervalSince(start)
    print("apksim-storybook: launched and settled in \(String(format: "%.1f", launched)) s (\(first))")

    var results: [Result] = []
    for story in list {
        let begun = Date()
        var result = Result(story: story, seconds: 0, settled: false, golden: false)
        defer {
            result.seconds = Date().timeIntervalSince(begun)
            results.append(result)
        }
        let picture = out.appendingPathComponent("android-\(story).png").path
        try? files.removeItem(atPath: picture)
        do {
            let opened = try control.send("open iso://story/\(story)")
            if opened.hasPrefix("error") { result.problem = "not opened: \(opened)"; continue }
            result.settled = try control.send("settle \(options.settleMilliseconds) 300").hasPrefix("settled")
            let shot = try control.send("shot \(picture)")
            if shot.hasPrefix("error") { result.problem = "not pictured: \(shot)"; continue }
        } catch {
            result.problem = process.isRunning
                ? "\(error)"
                : "\(error); \(status(of: process)). apksim.log ends:\n\(logTail(logPath))"
            break
        }
        guard process.isRunning else {
            result.problem = "the app ended: \(status(of: process)). apksim.log ends:\n\(logTail(logPath))"
            break
        }
        let size = (try? files.attributesOfItem(atPath: picture)[.size] as? Int) ?? 0
        if size < 20_000 { result.problem = "nothing drawn (\(size) bytes)"; continue }
        // A story that never settled is pictured, not compared: its frame is the clock's.
        if result.settled, let goldens {
            let golden = URL(fileURLWithPath: goldens).appendingPathComponent("android-\(story).png").path
            if files.fileExists(atPath: golden) {
                result.golden = true
                if !files.contentsEqual(atPath: golden, andPath: picture) {
                    let map = out.appendingPathComponent("diff-\(story).png").path
                    let answer = (try? control.send("diff \(golden) \(picture) \(map) 0")) ?? ""
                    result.changedPixels = answer.firstMatch(of: #/pixels=(\d+)/#).flatMap { Int($0.1) } ?? -1
                }
            } else {
                result.noGolden = true
            }
        }
        _ = try? control.send("back")
    }
    _ = try? control.send("quit")
    for _ in 0..<100 where process.isRunning { usleep(100_000) }
    // A quit apksim ends with 0; ending otherwise fails the run, with its
    // log's last lines. (Still saving its classes 10 s on is only said: the
    // defer below ends it.)
    let stillRunning = process.isRunning
    let badEnding: String? = stillRunning || (process.terminationStatus == 0 && process.terminationReason == .exit)
        ? nil
        : "after quit, \(status(of: process)). apksim.log ends:\n\(logTail(logPath))"
    let total = Date().timeIntervalSince(start)

    // The summary: problems first, then changes.
    let problems = results.filter { $0.problem != nil }
    let changed = results.filter { $0.problem == nil && $0.settled && ($0.changedPixels ?? 0) != 0 }
    let unsettled = results.filter { $0.problem == nil && !$0.settled }
    let missing = list.count - results.count
    let noGolden = results.filter { $0.problem == nil && $0.noGolden }
    let compared = results.filter { $0.golden }.count
    // With main's pictures at hand, a run must compare something: one that
    // compared nothing (no story settled, or main's set has none of the
    // stories run) proves nothing. A release (--require-goldens) must also
    // compare every settled story; a pull request may add stories main
    // hasn't pictured yet.
    let comparedNothing = goldens != nil && compared == 0
    let uncompared = options.requireGoldens ? noGolden : []
    var lines = ["# The Android Storybook on apksim", "",
                 "\(results.count) of \(list.count) stories in \(String(format: "%.1f", total)) s (launch \(String(format: "%.1f", launched)) s)."]
    if goldens != nil {
        var of = goldenCommit.map { "main's pictures of \($0)" } ?? "main's pictures (commit unrecorded)"
        if let base = options.base, let goldenCommit, goldenCommit != base {
            of += ", not of the base \(base): main's pictures of that are gone"
        }
        lines.append("\(compared) compared with \(of); \(changed.count) changed.")
        if comparedNothing { lines.append("- FAIL: nothing compared, so this run proves nothing.") }
    } else {
        lines.append("no goldens: nothing compared.")
    }
    if missing > 0 { lines.append("\(missing) not reached: the run stopped at \(results.last?.story ?? "the launch").") }
    for result in problems { lines.append("- FAIL \(result.story): \(result.problem!)") }
    if let badEnding { lines.append("- FAIL apksim: \(badEnding)") }
    if stillRunning { lines.append("- apksim was still running 10 s after quit; ended") }
    for result in uncompared { lines.append("- FAIL \(result.story): main's pictures have none of it, so it wasn't compared") }
    if !options.requireGoldens {
        for result in noGolden { lines.append("- new \(result.story): main's pictures have none of it yet, not compared") }
    }
    for result in changed { lines.append("- changed \(result.story): \(result.changedPixels!) pixels (diff-\(result.story).png)") }
    for result in unsettled { lines.append("- unsettled \(result.story): pictured, not compared") }
    let summary = lines.joined(separator: "\n") + "\n"
    try summary.write(to: out.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
    print(summary, terminator: "")
    if let path = ProcessInfo.processInfo.environment["GITHUB_STEP_SUMMARY"], let handle = FileHandle(forWritingAtPath: path) {
        handle.seekToEndOfFile()
        handle.write(Data(summary.utf8))
    }

    if !problems.isEmpty || missing > 0 || comparedNothing || !uncompared.isEmpty || badEnding != nil { return 1 }
    if !changed.isEmpty && !options.allowChanges {
        print("apksim-storybook: pictures changed from main's; a pull request that means to change them is labelled android-pictures-change")
        return 1
    }
    return 0
}

@main
enum ApksimStorybook {
    static func main() {
        do {
            exit(try run())
        } catch {
            FileHandle.standardError.write(Data("apksim-storybook: \(error)\n".utf8))
            // Said in the step's summary too: a failure before any story ran
            // (no goldens, no apksim) is never a quiet one.
            if let path = ProcessInfo.processInfo.environment["GITHUB_STEP_SUMMARY"], let handle = FileHandle(forWritingAtPath: path) {
                handle.seekToEndOfFile()
                handle.write(Data("# The Android Storybook on apksim\n\nFAIL: \(error)\n".utf8))
            }
            exit(1)
        }
    }
}
