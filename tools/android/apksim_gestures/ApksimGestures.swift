// A drag lasts until its finger lifts, whatever the app moves under it.
//
// Compose cancels every gesture below a pointer node that goes while a finger
// is on it. This runs the gestures' test app
// (examples/isomer/tests/android_gestures), which sends itself real touches
// and says what the renderer told the app, on apksim.
//
//   apksim-gestures (--apk <apk> | --apk-target <label>) --out <dir>
//                   [--apksim <launcher>]
//
// It fails when a case is wrong, or when the app doesn't finish.

import Apksim
import Foundation

func run() throws -> Int32 {
    var apk = "", target = "", out = "", launcher = defaultLauncher
    var rest = CommandLine.arguments.dropFirst()
    while let argument = rest.popFirst() {
        guard let value = rest.popFirst() else { throw Failure("\(argument) needs a value") }
        switch argument {
        case "--apk": apk = value
        case "--apk-target": target = value
        case "--out": out = value
        case "--apksim": launcher = value
        default: throw Failure("unknown argument \(argument)")
        }
    }
    guard apk.isEmpty != target.isEmpty, !out.isEmpty else {
        throw Failure("usage: apksim-gestures (--apk <apk> | --apk-target <label>) --out <dir> [--apksim <launcher>]")
    }
    // The caller's paths, as `bazel run` leaves its working directory.
    let base = ProcessInfo.processInfo.environment["BUILD_WORKING_DIRECTORY"] ?? FileManager.default.currentDirectoryPath
    func resolved(_ path: String) -> String {
        path.hasPrefix("/") ? path : URL(fileURLWithPath: base).appendingPathComponent(path).standardizedFileURL.path
    }
    out = resolved(out)
    apk = apk.isEmpty ? try builtAPK(target) : resolved(apk)
    try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

    let log = out + "/apksim.log", mark = "IsomerGestures: "
    let (process, control, _) = try launchApp(apk, on: launcher, log: log)
    defer { if process.isRunning { process.terminate() } }
    let deadline = Date().addingTimeInterval(60)
    var said: [String] = []
    repeat {
        usleep(200_000)
        // Whole lines alone: the last may still be on its way.
        let lines = try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).dropLast()
        said = lines.filter { $0.hasPrefix(mark) }.map { String($0.dropFirst(mark.count)) }
    } while said.last != "DONE" && process.isRunning && Date() < deadline
    guard said.last == "DONE" else {
        throw Failure("the app didn't finish (\(status(of: process))); it said \(said)\n\(logTail(log))")
    }
    _ = try? control.send("quit")
    said.dropLast().forEach { print($0) }
    let wrong = said.count { $0.hasPrefix("FAIL ") }
    print("apksim-gestures: \(wrong == 0 ? "every gesture ended as it should" : "\(wrong) wrong")")
    return wrong == 0 && said.contains("PASS") ? 0 : 1
}

@main
enum ApksimGestures {
    static func main() {
        do {
            exit(try run())
        } catch {
            FileHandle.standardError.write(Data("apksim-gestures: \(error)\n".utf8))
            exit(1)
        }
    }
}
