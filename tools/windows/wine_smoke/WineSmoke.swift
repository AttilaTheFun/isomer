// The Windows Storybook under Wine, on Linux: a launch smoke for CI's
// Windows build (tools/windows/README.md, "Running it on Linux"). It shows
// that the app starts, opens each story and draws something in its window;
// it compares no pixels (that is the pixel checks' job).
//
// It stages the app (the .exe cross-built with --config=windows_on_linux, its
// runfiles' assets and the Swift runtime's DLLs) in one folder, starts Xvfb
// and a fresh Wine prefix, launches the app once and switches it through the
// stories by ISO_STORYBOOK_CONTROL, as the proof does. Each story's window is
// captured with window-shot (the whole display only where window-shot isn't
// installed) into this run's own folder, checked for having drawn (more than
// one colour) with the app still running, and only then copied to --out. Wine draws Windows' text and controls with its own
// DirectWrite and fonts, so this checks that the app runs and draws, never
// what Windows draws.
//
//   wine-smoke --exe <app.exe> --runtime <dir of the Swift runtime's DLLs>
//              --out <dir> [--wine <wine>] <story>…
//
// Needs Wine (Staging 11.16 or later for a headful app), Xvfb and ImageMagick,
// as CI's image has them.

import Foundation
import WineSession

struct Options {
    var exe = ""
    var runtime = ""
    var out = ""
    var wine = "wine"
    var stories: [String] = []

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            func value() throws -> String {
                guard let next = rest.popFirst() else { throw Failure("\(argument) needs a value") }
                return next
            }
            switch argument {
            case "--exe": exe = try value()
            case "--runtime": runtime = try value()
            case "--out": out = try value()
            case "--wine": wine = try value()
            default:
                if argument.hasPrefix("--") { throw Failure("unknown option \(argument)") }
                stories.append(argument)
            }
        }
        if exe.isEmpty || runtime.isEmpty || out.isEmpty || stories.isEmpty {
            throw Failure("usage: wine-smoke --exe <app.exe> --runtime <dir> --out <dir> [--wine <wine>] <story>…")
        }
    }
}

/// The app, its assets and the runtime's DLLs in one folder, with a runfiles
/// manifest naming the assets by Windows paths. Returns the staged .exe and
/// the manifest.
func stage(_ options: Options, into folder: URL) throws -> (exe: URL, manifest: URL) {
    let files = FileManager.default
    let exe = URL(fileURLWithPath: options.exe)
    let staged = folder.appendingPathComponent(exe.lastPathComponent)
    try files.copyItem(at: exe, to: staged)
    let runtime = URL(fileURLWithPath: options.runtime)
    let dlls = try files.contentsOfDirectory(atPath: runtime.path).filter { $0.lowercased().hasSuffix(".dll") }
    if dlls.isEmpty { throw Failure("no DLLs in \(runtime.path)") }
    for dll in dlls {
        try files.copyItem(at: runtime.appendingPathComponent(dll), to: folder.appendingPathComponent(dll))
    }
    // Bazel's manifest beside the .exe: "<runfiles path> <real path>" lines.
    // Its assets, copied in and renamed by Windows paths.
    var lines: [String] = []
    let source = exe.path + ".runfiles_manifest"
    if let manifest = try? String(contentsOfFile: source, encoding: .utf8) {
        let assets = folder.appendingPathComponent("runfiles")
        for line in manifest.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, files.fileExists(atPath: parts[1]) else { continue }
            let target = assets.appendingPathComponent(parts[0])
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: URL(fileURLWithPath: parts[1]), to: target)
            lines.append("\(parts[0]) \(windowsPath(target.path))")
        }
    }
    let manifest = folder.appendingPathComponent("runfiles_manifest")
    try (lines.joined(separator: "\n") + "\n").write(to: manifest, atomically: true, encoding: .utf8)
    return (staged, manifest)
}

/// How an app that ended by itself did, and the last of what it and Wine
/// wrote: a CI job's own files go with its machine. Of a crash Wine writes
/// about 150 lines, what it was in the first of them. The status is the last
/// byte of Windows' (5 of 0xC0000005, an access fault).
func ending(of process: Process, log: URL) -> String {
    let how = process.terminationReason == .uncaughtSignal ? "signal" : "exit"
    let data = (try? Data(contentsOf: log)) ?? Data()
    let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).suffix(200)
    return " (\(how) \(process.terminationStatus)). The end of its log:\n" + lines.joined(separator: "\n")
}

func smoke() throws {
    let options = try Options(Array(CommandLine.arguments.dropFirst()))
    let files = FileManager.default
    let out = URL(fileURLWithPath: options.out)
    try files.createDirectory(at: out, withIntermediateDirectories: true)
    let work = files.temporaryDirectory.appendingPathComponent("wine-smoke-\(UUID().uuidString)")
    try files.createDirectory(at: work, withIntermediateDirectories: true)
    let app = work.appendingPathComponent("app")
    try files.createDirectory(at: app, withIntermediateDirectories: true)
    let (exe, manifest) = try stage(options, into: app)

    let wine = try WineSession(work: work, logs: out)
    var appProcess: Process?
    defer {
        appProcess?.terminate()
        wine.close()
        try? files.removeItem(at: work)
    }
    let environment = wine.environment

    let control = work.appendingPathComponent("control")
    var appEnvironment = environment
    appEnvironment["RUNFILES_MANIFEST_FILE"] = windowsPath(manifest.path)
    // A path starting "/" is absolute to the Storybook (others are its
    // home's), and Wine resolves it through the Z: drive, the Linux root.
    appEnvironment["ISO_STORYBOOK_CONTROL"] = control.path
    let log = out.appendingPathComponent("storybook.log")
    let process = try start([options.wine, exe.path], environment: appEnvironment, log: log)
    appProcess = process

    var failures: [String] = []
    for story in options.stories {
        try story.write(to: control, atomically: true, encoding: .utf8)
        let shownFile = control.path + ".shown"
        var shown = ""
        for _ in 0..<240 {
            shown = (try? String(contentsOfFile: shownFile, encoding: .utf8)) ?? ""
            if shown == story || !process.isRunning { break }
            Thread.sleep(forTimeInterval: 0.25)
        }
        guard process.isRunning else {
            throw Failure("the Storybook ended at \(story)\(ending(of: process, log: log))")
        }
        guard shown == story else {
            failures.append("\(story): never shown")
            continue
        }
        Thread.sleep(forTimeInterval: 2)
        // Captured into this run's folder: a picture from an earlier run in
        // --out never stands in for this one.
        let picture = work.appendingPathComponent("windows-\(story).png").path
        if output(["which", "window-shot"], environment: environment).isEmpty {
            _ = try run(["import", "-window", "root", picture], environment: environment, timeout: 30)
        } else if try run(["window-shot", "Storybook", picture], environment: environment, timeout: 30) != 0
                    || !files.fileExists(atPath: picture) {
            failures.append("\(story): no Storybook window to capture")
            continue
        }
        guard process.isRunning else {
            throw Failure("the Storybook ended while \(story) was captured\(ending(of: process, log: log))")
        }
        let colours = Int(output(["identify", "-format", "%k", picture], environment: environment)) ?? 0
        if colours <= 1 {
            failures.append("\(story): nothing drawn")
            continue
        }
        let kept = out.appendingPathComponent("windows-\(story).png")
        try? files.removeItem(at: kept)
        try files.copyItem(at: URL(fileURLWithPath: picture), to: kept)
        print("wine-smoke: \(story) (\(colours) colours)")
    }
    if !failures.isEmpty {
        throw Failure("wine-smoke: " + failures.joined(separator: "; "))
    }
    print("wine-smoke: \(options.stories.count) stories opened and drawn under Wine (a launch smoke, not a pixel check)")
}

@main
enum WineSmoke {
    static func main() {
        do {
            try smoke()
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }
}
