// Views stay where they are when the window's insets change.
//
// Android tells Compose the window's insets just after the first frame, and
// again whenever a system bar or the keyboard comes or goes. A renderer that
// composes a view in another place then makes it anew: its state is lost, and
// a web view loads its page again (#734).
//
// This opens each screen of the insets probe
// (examples/isomer/android/insets_probe_android_application, one a
// container) on apksim, changes the insets, and compares the ids of the
// Compose nodes that show text. An id lasts as long as its node, so one that
// changes is a view made again.
//
//   apksim-insets (--apk <probe .apk> | --apk-target <label>) --out <dir>
//                 [--apksim <launcher>]
//
// The last screens hold navigation stacks where they have no size of their own
// (a grid's cell, a ViewThatFits, `.fixedSize()`): there the app must not end,
// and a stack given room must show its view (#743).
//
// It fails when a view is made again or goes, when a change of the insets
// didn't reach the app, when a screen didn't open, or when a text has no size
// where it should.

import Apksim
import Foundation

/// The probe's screens in its order (InsetsProbe.swift's `Screen`).
let screens = [
    "vstack", "hstack", "zstack", "nested", "frame", "overlay", "edges", "grid",
    "scroll", "form", "list", "inset", "navigation", "tabs",
    "gridstack", "fitsstack", "fixedstack",
]

/// The texts that must be there with a size, by their screen: the views of
/// the navigation stacks that have room.
let shown = [
    "navigation": ["Page"],
    "gridstack": ["Beside a short stack", "In a short row", "Beside a stack", "In a tall row"],
    "fitsstack": ["Fits"],
    "fixedstack": ["After the stacks"],
]

/// What changes the insets, and how the app then finds them: no bars, the
/// keyboard with no bars beside it, no bars, the bars again.
let steps: [(name: String, commands: [String])] = [
    ("the bars gone", ["bars status off nav off"]),
    ("the keyboard up", ["keyboard soft on", "keyboard show"]),
    ("the keyboard gone", ["keyboard hide", "keyboard soft off"]),
    ("the bars back", ["bars status on nav gesture"]),
]

/// The Compose nodes on screen that show text: the text, and their ids; and
/// the texts with a size, for `sized`.
func texts(_ control: Control, _ file: String, sized: inout Set<String>) throws -> [String: Set<String>] {
    let answer = try control.send("ui tree \(file)")
    if answer.hasPrefix("error") { throw Failure("ui tree: \(answer)") }
    let tree = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file)))
    var found: [String: Set<String>] = [:]
    func visit(_ value: Any) {
        guard let node = value as? [String: Any] else { return }
        if node["type"] as? String == "compose", node["attached"] as? Bool != false, let id = node["id"] as? String,
           let text = (node["semantics"] as? [String: Any])?["text"] as? String, !text.isEmpty {
            found[text, default: []].insert(id)
            // [left, top, right, bottom]
            if let bounds = node["bounds"] as? [Int], bounds.count == 4, bounds[2] > bounds[0], bounds[3] > bounds[1] {
                sized.insert(text)
            }
        }
        for child in node["children"] as? [Any] ?? [] { visit(child) }
    }
    for window in (tree as? [String: Any])?["windows"] as? [Any] ?? [] { visit(window) }
    return found
}

/// Every screen, through every change: what went wrong, and how many views
/// were watched.
func check(_ control: Control, _ out: String) throws -> (problems: [String], views: Int) {
    func send(_ command: String) throws {
        let answer = try control.send(command)
        if answer.hasPrefix("error") { throw Failure("\(command): \(answer)") }
    }
    // A caret's blink or a bar's animation may keep it from settling: the
    // nodes are there all the same.
    func settle() throws { _ = try control.send("settle 5000 200") }

    let tree = out + "/tree.json"
    var problems: [String] = []
    var views = 0
    for (index, screen) in screens.enumerated() {
        if index > 0 {
            let tapped = try control.send("tap-text Next")
            guard tapped.hasPrefix("tapped") else { throw Failure("\(screens[index - 1]): no Next button: \(tapped)") }
            try settle()
        }
        var sized: Set<String> = []
        let before = try texts(control, tree, sized: &sized)
        guard before["Screen \(screen)"] != nil else {
            throw Failure("the screen \(screen) didn't open: it shows \(before.keys.sorted())")
        }
        _ = try control.send("shot \(out)/\(screen).png")
        for text in shown[screen] ?? [] where !sized.contains(text) {
            problems.append("\(screen): \"\(text)\" \(before[text] == nil ? "isn't there" : "has no size")")
        }
        views += before.values.reduce(0) { $0 + $1.count }
        var insets = try control.send("insets")
        for step in steps {
            for command in step.commands { try send(command) }
            try settle()
            let now = try control.send("insets")
            if now == insets { problems.append("\(screen), \(step.name): the app's insets didn't change (\(now))") }
            insets = now
            let after = try texts(control, tree, sized: &sized)
            for (text, ids) in before.sorted(by: { $0.key < $1.key }) where after[text] != ids {
                problems.append("\(screen), \(step.name): \"\(text)\" was \(after[text] == nil ? "gone" : "made again")")
            }
        }
    }
    _ = try? control.send("quit")
    return (problems, views)
}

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
        default: throw Failure("unknown option \(argument)")
        }
    }
    if out.isEmpty || apk.isEmpty == target.isEmpty {
        throw Failure("usage: apksim-insets (--apk <apk> | --apk-target <label>) --out <dir> [--apksim <launcher>]")
    }
    // The caller's paths, as `bazel run` leaves its working directory.
    let base = ProcessInfo.processInfo.environment["BUILD_WORKING_DIRECTORY"] ?? FileManager.default.currentDirectoryPath
    func resolved(_ path: String) -> String {
        path.hasPrefix("/") ? path : URL(fileURLWithPath: base).appendingPathComponent(path).standardizedFileURL.path
    }
    out = resolved(out)
    apk = apk.isEmpty ? try builtAPK(target) : resolved(apk)
    try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

    let log = out + "/apksim.log"
    let (process, control, _) = try launchApp(apk, on: launcher, log: log)
    defer { if process.isRunning { process.terminate() } }
    let (problems, views) = try explained(process, log: log) { try check(control, out) }
    for problem in problems { print("FAIL \(problem)") }
    print("apksim-insets: \(views) views on \(screens.count) screens, \(steps.count) changes of the insets each: \(problems.isEmpty ? "every view stayed" : "\(problems.count) problems")")
    return problems.isEmpty ? 0 : 1
}

@main
enum ApksimInsets {
    static func main() {
        do {
            exit(try run())
        } catch {
            FileHandle.standardError.write(Data("apksim-insets: \(error)\n".utf8))
            exit(1)
        }
    }
}
