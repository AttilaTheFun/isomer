// What a change costs, in instructions, over every story of the Storybook:
// opening it, drawing all of it again, and pressing its controls.
//
//   story_cost <old app> <new app> --stories <the stories' sources>
//   story_cost <app> --stories <sources> --save <costs.json>
//   story_cost <app> --stories <sources> --against <costs.json>
//
// Instructions, not time: the same on a busy machine, to some 0.1% a story.
// Counted by valgrind's callgrind, within `Runtime.renderFrame` (building the
// views, their layout, and the tree for the renderer; not the renderer's
// drawing, nor what an app does outside a frame). One run of an app a story:
// its frames until it answers; then, warmed up, two turns of the scene going
// inactive and active, which draw everything again; then two turns of
// pressing up to three of its controls, where each can be pressed and put
// back. Needs valgrind (apt's), and an app with its symbols.

import ArgumentParser
import Foundation
import Glibc

/// A story's cost, in instructions.
struct Cost: Codable {
    var open = 0, redraw = 0, press = 0
}

@main
struct StoryCost: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "story_cost",
        abstract: "What the Storybook's stories cost to open, draw again and press, in instructions.")

    @Argument(help: "The Storybook, headless: one, or the one before and the one after.")
    var apps: [String]

    @Option(help: "The folder of the stories' sources, which name them.")
    var stories: String

    @Option(parsing: .upToNextOption, help: "These stories alone.")
    var only: [String] = []

    @Option(help: "The window's width.")
    var width = 390

    @Option(help: "How many stories at a time.")
    var jobs = ProcessInfo.processInfo.activeProcessorCount

    @Option(help: "Writes the costs of the last app here.")
    var save: String?

    @Option(help: "Compares with the costs saved here.")
    var against: String?

    func validate() throws {
        guard apps.count == 2 || apps.count == 1 && (save ?? against) != nil else {
            throw ValidationError("Two apps, or one with --save or --against.")
        }
    }

    func run() throws {
        signal(SIGPIPE, SIG_IGN)
        let start = Date()
        let names = try only.isEmpty ? storyNames() : only
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("story_cost-\(getpid())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // What is pressed is asked of the first app, and is the same in both.
        let apps = apps.map { resolved($0).path }
        let plans = each(names) { try plan(apps[0], $0) }
        let work = names.flatMap { name in apps.indices.map { (name, $0) } }
        let costs = each(work) { name, app in
            try measure(apps[app], name, press: plans[names.firstIndex(of: name)!].get(), in: folder)
        }
        var results = apps.map { _ in [String: Cost]() }
        var failed: [String] = []
        for ((name, app), cost) in zip(work, costs) {
            switch cost {
            case .success(let cost): results[app][name] = cost
            case .failure(let error): failed.append("\(name): \(error)")
            }
        }
        if let save {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(results[results.count - 1]).write(to: resolved(save))
        }
        if let against { results.insert(try JSONDecoder().decode([String: Cost].self, from: Data(contentsOf: resolved(against))), at: 0) }
        if results.count > 1 { compare(results[0], results[results.count - 1]) }
        print("\(names.count) stories in \(Int(Date().timeIntervalSince(start))) s")
        for failure in failed { print("FAILED \(failure)") }
        if !failed.isEmpty { throw ExitCode.failure }
    }

    /// By the stories' own marks (`// story: <id>`).
    private func storyNames() throws -> [String] {
        let files = try FileManager.default.contentsOfDirectory(at: resolved(stories), includingPropertiesForKeys: nil)
        let names = try files.filter { $0.pathExtension == "swift" }.flatMap { file in
            try String(contentsOf: file, encoding: .utf8).matches(of: #/(?m)^// story: (\S+)$/#).map { String($0.1) }
        }
        guard !names.isEmpty else { throw Failure("no stories in \(stories)") }
        return names.sorted()
    }

    // MARK: A story

    private func measure(_ app: String, _ story: String, press: [Command], in folder: URL) throws -> Cost {
        let counts = folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: counts) }
        let app = try HeadlessStorybook(app, story: story, width: width, counts: counts)
        defer { app.end() }
        var cost = Cost()
        try app.send(["cmd": "ls"])
        cost.open = try app.counted()
        func turns(_ commands: [Command]) throws -> Int {
            if commands.isEmpty { return 0 }
            try app.count(false)
            for command in commands + commands { try app.send(command) }
            try app.count(true)
            for command in commands + commands where try !app.send(command).done {
                throw Failure("couldn't \(command.values.sorted().joined(separator: " "))")
            }
            return try app.counted()
        }
        cost.redraw = try turns([["cmd": "scene", "value": "inactive"], ["cmd": "scene", "value": "active"]])
        cost.press = try turns(press)
        return cost
    }

    /// Up to three controls of the story's first eight, each pressed and put back.
    private func plan(_ app: String, _ story: String) throws -> [Command] {
        let shown = try HeadlessStorybook(app, story: story, width: width)
        defer { shown.end() }
        var plan: [[Command]] = [], seen: Set<String> = [], tried = 0
        for element in try shown.send(["cmd": "ls"]).elements where plan.count < 3 && tried < 8 {
            guard let label = element.label, !label.isEmpty, label.count <= 60, element.disabled != true,
                  element.id != "BackButton", seen.insert(label).inserted else { continue }
            let options = element.options ?? []
            func each(_ name: String, _ key: String, _ values: [String]) -> [Command] {
                values.map { ["cmd": name, "target": label, key: $0] }
            }
            let tap = ["cmd": "tap", "target": label]
            let tries: [[Command]] = switch element.role {
            case "toggle": [each("set", "value", ["0", "1", "0", "1"])]
            case "slider": [each("set", "value", ["0.3", "0.6", "0.4", "0.5"])]
            case "textField": [each("type", "text", ["a", "ab", "a", ""])]
            case "picker", "segmented": options.count > 1 ? [each("select", "value", [1, 0, 1, 0].map { options[$0] })] : []
            // One that stays, or one that goes to a screen with a way back.
            case "button": element.menu != true && options.isEmpty
                ? [[tap, tap, tap, tap], [tap, ["cmd": "back"], tap, ["cmd": "back"]]] : []
            default: []
            }
            if !tries.isEmpty { tried += 1 }
            // After those before it, which may take it off the page (a calendar's next month).
            let before = plan.flatMap { $0 }
            if let works = tries.first(where: { works(before + $0, app, story) }) { plan.append(works) }
        }
        return plan.flatMap { $0 }
    }

    private func works(_ commands: [Command], _ app: String, _ story: String) -> Bool {
        guard let app = try? HeadlessStorybook(app, story: story, width: width) else { return false }
        defer { app.end() }
        return (try? app.send(["cmd": "ls"])) != nil && (commands + commands).allSatisfy { (try? app.send($0).done) == true }
    }

    // MARK: What came out

    private func compare(_ old: [String: Cost], _ new: [String: Cost]) {
        let names = old.keys.filter { new[$0] != nil }.sorted()
        func percent(_ a: Int, _ b: Int) -> String { a == 0 ? "" : String(format: "%+.2f%%", (Double(b) / Double(a) - 1) * 100) }
        func row(_ name: String, _ a: Int, _ b: Int) -> String {
            name.padding(toLength: 30, withPad: " ", startingAt: 0) + String(format: "%10.2f %10.2f  ", Double(a) / 1e6, Double(b) / 1e6) + percent(a, b)
        }
        for (what, part) in [("opening", \Cost.open), ("drawing again", \.redraw), ("pressing", \.press)] {
            print(row("\(what), millions", names.reduce(0) { $0 + old[$1]![keyPath: part] }, names.reduce(0) { $0 + new[$1]![keyPath: part] }))
            func change(_ name: String) -> Double {
                let a = old[name]![keyPath: part], b = new[name]![keyPath: part]
                return a == 0 ? 0 : abs(Double(b) / Double(a) - 1)
            }
            for name in names.sorted(by: { change($0) > change($1) }).prefix(8) where change(name) >= 0.005 {
                print("  " + row(name, old[name]![keyPath: part], new[name]![keyPath: part]))
            }
        }
    }

    /// `work` on each of `items`, `jobs` at a time, in their order.
    private func each<Item, Result>(_ items: [Item], _ work: @escaping (Item) throws -> Result) -> [Swift.Result<Result, any Error>] {
        var results = [Swift.Result<Result, any Error>?](repeating: nil, count: items.count)
        let lock = NSLock(), jobs = DispatchGroup()
        nonisolated(unsafe) var next = 0
        results.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let buffer = buffer
            nonisolated(unsafe) let items = items, work = work
            for _ in 0..<max(1, self.jobs) {
                jobs.enter()
                Thread.detachNewThread {
                    defer { jobs.leave() }
                    while true {
                        let index = lock.withLock { defer { next += 1 }; return next }
                        guard index < items.count else { return }
                        let result = Swift.Result { try work(items[index]) }
                        lock.withLock { buffer[index] = result }
                    }
                }
            }
            jobs.wait()
        }
        return results.map { $0! }
    }
}

/// A path given on the command line: relative to where `bazel run` was started.
func resolved(_ path: String) -> URL {
    let base = ProcessInfo.processInfo.environment["BUILD_WORKING_DIRECTORY"] ?? FileManager.default.currentDirectoryPath
    return URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: base)).absoluteURL
}
