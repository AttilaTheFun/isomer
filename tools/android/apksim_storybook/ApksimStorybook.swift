// The Android Storybook's stories on apksim (github.com/aglose/apksim, in
// CI's image at /opt/apksim): Android run headless in one JVM, no emulator.
// Each story is opened by its link (iso://story/<id>), left to settle (no
// frame wanted, nothing due on the main thread), and pictured; then, given
// main's pictures (--goldens), compared with them pixel for pixel.
//
//   apksim-storybook (--apk <Storybook .apk> | --apk-target <label>)
//                    --storybook <examples/isomer/storybook> --out <dir>
//                    [--goldens <dir> [--require-goldens] [--base <commit>]]
//                    [--commit <commit>] [--apksim <launcher>]
//                    [--expected-changes <file>]
//                    [--only <id,…>] [--settle-ms <ms>]
//
// --commit records the commit the pictures are of (commit.txt beside them:
// main's job's, the reference later runs read). With --goldens the summary
// says which commit's pictures it compared against; with none there it says
// "no goldens: nothing compared", and fails under --require-goldens (the
// release, which compares with its own commit's), as it does there for any
// difference at all. Under --base, a pull
// request's base commit, it compares with that commit's pictures alone: another
// commit's may differ by a change that isn't the pull request's. Without them
// it still pictures every story, then fails as not compared.
//
// --expected-changes is the list of what the pull request means to change, one
// "<kind> <story>" a line (PictureChanges.swift: changed, new, gone,
// unsettled). The run then fails unless that is exactly what it found, and
// says what the list should be.
//
// --apk-target builds the label with Bazel and takes its signed .apk (run by
// `bazel run` in the examples, as CI does). Relative paths are the caller's
// (bazel run's working directory). The launcher is /opt/apksim/apksim when
// the image has it, else `apksim` on PATH.
//
// apksim draws the same pictures run after run, so any difference from
// main's is the change's. It fails (exit 1) when the app ends, a story draws
// nothing, the control channel fails, two pictures can't be compared, or a
// settled story's picture differs from main's and isn't expected to. A story that never settles (an
// indeterminate spinner) is pictured but not compared: its frame is the
// clock's. What apksim can't run (a web view's page, a GL surface, work that
// wakes the main thread from another: README.md here) stays on
// Waydroid; those stories are still pictured here, as apksim draws them.
//
// Writes android-<id>.png for each story, diff-<id>.png for each that
// changed, unsettled.txt (the stories that never settled), summary.md and
// apksim.log in --out.

import Apksim
import Foundation
import Glibc

struct Options {
    var apk = ""
    var apkTarget = ""
    var storybook = ""
    var out = ""
    var goldens: String?
    var requireGoldens = false
    var commit: String?
    var base: String?
    var expectedChanges: String?
    var apksim = defaultLauncher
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
            case "--expected-changes": expectedChanges = try value()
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
            throw Failure("usage: apksim-storybook (--apk <apk> | --apk-target <label>) --storybook <dir> --out <dir> [--goldens <dir> [--require-goldens] [--base <commit>]] [--commit <commit>] [--expected-changes <file>] [--apksim <launcher>] [--only <id,…>] [--settle-ms <ms>]")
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
        expectedChanges = expectedChanges.map(resolved)
    }
}

/// The stories a folder has pictures of, and those that never settled there.
func pictureSet(in folder: String) -> PictureSet {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
    let stories = names.filter { $0.hasPrefix("android-") && $0.hasSuffix(".png") }.map { String($0.dropFirst(8).dropLast(4)) }
    let unsettled = try? String(contentsOfFile: folder + "/unsettled.txt", encoding: .utf8)
    return PictureSet(stories: Set(stories), unsettled: unsettled.map { Set($0.split(whereSeparator: \.isNewline).map(String.init)) })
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
    // Read first: a list that can't be read fails before the pictures.
    let expected = try options.expectedChanges.map { path in
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw Failure("no list of expected changes at \(path)") }
        return try expectedChanges(text)
    }
    let out = URL(fileURLWithPath: options.out).standardizedFileURL
    try files.createDirectory(at: out, withIntermediateDirectories: true)
    let list = options.only.isEmpty ? try stories(in: options.storybook) : options.only
    let apk = options.apk.isEmpty ? try builtAPK(options.apkTarget) : options.apk
    // main's pictures, if any: a folder with android-<id>.png files and the
    // commit they are of (commit.txt, when main's job recorded it).
    let found: String? = options.goldens.flatMap { dir in
        let pictures = (try? files.contentsOfDirectory(atPath: dir))?.filter { $0.hasPrefix("android-") && $0.hasSuffix(".png") } ?? []
        return pictures.isEmpty ? nil : dir
    }
    let goldenCommit = found.flatMap {
        (try? String(contentsOfFile: $0 + "/commit.txt", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    // Under --base, the base's pictures or none.
    let missingBase = options.base.flatMap { found != nil && goldenCommit == $0 ? nil : $0 }
    let goldens = missingBase == nil ? found : nil
    if goldens == nil && options.requireGoldens {
        throw Failure("no goldens: main's pictures of this commit are missing (\(options.goldens ?? "no --goldens")); main's apksim step failed, or its cache entry expired")
    }
    if let commit = options.commit {
        try (commit + "\n").write(to: out.appendingPathComponent("commit.txt"), atomically: true, encoding: .utf8)
    }
    let start = Date()

    let logPath = out.appendingPathComponent("apksim.log").path
    let launch = try launchApp(apk, on: options.apksim, log: logPath)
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
                    guard let pixels = differingPixels(answer) else {
                        result.problem = "not compared: apksim's diff with main's picture gave no answer (\(answer.prefix(200)))"
                        continue
                    }
                    result.changedPixels = pixels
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

    try results.filter { $0.problem == nil && !$0.settled }.map { $0.story + "\n" }.joined()
        .write(to: out.appendingPathComponent("unsettled.txt"), atomically: true, encoding: .utf8)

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
    // Every difference between main's set and this run's, compared or not.
    var changes: Set<PictureChange> = []
    if let goldens {
        var main = pictureSet(in: goldens)
        if !options.only.isEmpty { main.stories.formIntersection(list) }
        changes = pictureChanges(from: main, to: PictureSet(stories: Set(list), unsettled: Set(unsettled.map(\.story))),
                                 changed: Set(changed.map(\.story)))
    }
    // Held against the pull request's list once every story was compared: a
    // run that stopped, or a picture that failed, would make it look wrong.
    let unchecked = expected != nil && (goldens == nil || !problems.isEmpty || missing > 0)
    let unexpected = unchecked ? [] : expected.map { changes.subtracting($0) } ?? []
    let notFound = unchecked ? [] : expected.map { $0.subtracting(changes) } ?? []
    var lines = ["# The Android Storybook on apksim", "",
                 "\(results.count) of \(list.count) stories in \(String(format: "%.1f", total)) s (launch \(String(format: "%.1f", launched)) s)."]
    if goldens != nil {
        let of = goldenCommit.map { "main's pictures of \($0)" } ?? "main's pictures (commit unrecorded)"
        lines.append("\(compared) compared with \(of); \(changed.count) changed.")
        if comparedNothing { lines.append("- FAIL: nothing compared, so this run proves nothing.") }
    } else if let missingBase {
        lines.append("- FAIL: NOT COMPARED. main's pictures of the base commit \(missingBase) aren't there. "
            + "If main's run of it is still going, rerun this job once it has saved them. "
            + "If that run has ended, bring main into the branch, for a base that has them.")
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
    for change in changes.sorted() where change.kind == .gone { lines.append("- gone \(change.story): in main's pictures, not a story now") }
    for change in changes.sorted() where change.kind == .unsettled {
        lines.append("- stopped settling \(change.story): compared until now, not any more")
    }
    for result in changed { lines.append("- changed \(result.story): \(result.changedPixels!) pixels (diff-\(result.story).png)") }
    for result in unsettled { lines.append("- unsettled \(result.story): pictured, not compared") }
    for change in unexpected.sorted() { lines.append("- FAIL \(change): not in the pull request's list") }
    for change in notFound.sorted() { lines.append("- FAIL \(change): in the pull request's list, but not so") }
    if unchecked { lines.append("- FAIL: the pull request's list of changes wasn't checked, for want of all the pictures.") }
    if !(unexpected.isEmpty && notFound.isEmpty) {
        lines += ["", "What the list would be for these pictures, once each is looked at:", "", "```"]
            + changes.sorted().map(\.description) + ["```"]
    }
    let summary = lines.joined(separator: "\n") + "\n"
    try summary.write(to: out.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
    print(summary, terminator: "")
    if let path = ProcessInfo.processInfo.environment["GITHUB_STEP_SUMMARY"], let handle = FileHandle(forWritingAtPath: path) {
        handle.seekToEndOfFile()
        handle.write(Data(summary.utf8))
    }

    if !problems.isEmpty || missing > 0 || missingBase != nil || comparedNothing || !uncompared.isEmpty || badEnding != nil { return 1 }
    // Without a list any changed picture fails; a release's must be the same
    // stories, settled as they were, too.
    if unchecked || !unexpected.isEmpty || !notFound.isEmpty { return 1 }
    if expected == nil && changes.contains(where: { options.requireGoldens || $0.kind == .changed }) {
        print("apksim-storybook: not main's pictures; a pull request that means to change them lists them (README.md, \"Changing pictures on purpose\")")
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
