import ArgumentParser
import Foundation

@main
struct HeadlessFrames: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "headless_frames",
        abstract: "Frame times of the headless Storybook, one build against another.",
        discussion: """
            Runs the examples' headless Storybook (built with -c opt and
            --@isomer//headless) under ISO_RENDER_LOG, drives a few stories through
            the headless protocol (JSON lines on standard input and output), and
            reads each frame's render-log line: its kind, what it wrote and built,
            and its time, the build's and the renderer's apart (FrameLog.swift).
            Each binary given runs every workload once a round, in an order rotated
            each round, so a busy machine weighs on them alike; the paired figure
            is the median over rounds of each round's median against the first
            binary's.

              cd examples
              bazel build -c opt --@isomer//headless //isomer/headless/storybook_headless_application
              cp "$(bazel cquery -c opt --@isomer//headless --output=files \\
                  //isomer/headless/storybook_headless_application)" /tmp/storybook_base
              # ... the change, built again, copied to /tmp/storybook_new ...
              cd .. && bazel run //tools/bench/headless_frames -- \\
                  base=/tmp/storybook_base new=/tmp/storybook_new

            Workloads (--workloads, comma-separated; all by default):
              index       the Storybook's index at 1024 wide (a split view), taps
                          alternating between two stories
              form        lists.form: the Notifications toggle, off and on
              navigation  navigation.links: Mars pushed, then back
              search      lists.search: a query typed a letter at a time, then cleared

            (No scrolling: the driver's swipe drives drag gestures, not scroll
            views.) The headless head lays out each frame as the self-drawing
            renderer does (drawn chrome, whole builds); ISO_PARTIAL and the like
            pass through from the environment.
            """
    )

    @Argument(help: "name=path of a headless Storybook binary (a path alone is named by its file name).")
    var binaries: [String]

    @Option(help: "The workloads to run, comma-separated.")
    var workloads = Workload.all.map(\.name).joined(separator: ",")

    @Option(help: "Rounds, each running every binary through every workload once.")
    var rounds = 6

    @Option(help: "Measured cycles a launch.")
    var cycles = 12

    @Flag(help: "Every frame, not only those that wrote state.")
    var allFrames = false

    func run() throws {
        // A binary that dies mid-run must fail the command, not kill this
        // program on a write to its closed standard input.
        signal(SIGPIPE, SIG_IGN)

        let named: [(name: String, path: String)] = binaries.map { argument in
            guard let equals = argument.firstIndex(of: "=") else {
                return ((argument as NSString).lastPathComponent, Self.resolved(argument))
            }
            return (String(argument[..<equals]), Self.resolved(String(argument[argument.index(after: equals)...])))
        }
        let chosen = try workloads.split(separator: ",").map { name in
            guard let workload = Workload.all.first(where: { $0.name == name }) else {
                throw ValidationError("unknown workload \(name): \(Workload.all.map(\.name).joined(separator: ", "))")
            }
            return workload
        }

        // results[workload][binary]: each round's frames.
        var results: [String: [String: [[Frame]]]] = [:]
        for round in 0..<rounds {
            let shift = round % named.count
            let order = Array(named[shift...] + named[..<shift])
            for workload in chosen {
                for binary in order {
                    var frames = try Launch.measure(binary.path, workload: workload, cycles: cycles)
                    if !allFrames {
                        let wrote = frames.filter { $0.written > 0 }
                        if !wrote.isEmpty { frames = wrote }
                    }
                    results[workload.name, default: [:]][binary.name, default: []].append(frames)
                }
            }
            FileHandle.standardError.write(Data("round \(round + 1)/\(rounds)\n".utf8))
        }

        let base = named[0].name
        print("| workload | build | frames | built p50 | build µs p50 / p90 | render µs p50 / p90 | total µs p50 / p90 | paired total |")
        print("|---|---|---|---|---|---|---|---|")
        for workload in chosen {
            for binary in named {
                let rounds = results[workload.name]?[binary.name] ?? []
                let frames = rounds.flatMap { $0 }
                let build = frames.map(\.build)
                let render = frames.map(\.render)
                let total = frames.map(\.total)
                let built = frames.map(\.built)
                var ratios: [Double] = []
                for (mine, theirs) in zip(rounds, results[workload.name]?[base] ?? []) {
                    let a = mine.map(\.total), b = theirs.map(\.total)
                    if !a.isEmpty, !b.isEmpty, median(b) > 0 { ratios.append(median(a) / median(b)) }
                }
                let paired = ratios.isEmpty ? "-" : String(format: "%.2f", median(ratios))
                print("| \(workload.name) | \(binary.name) | \(frames.count) | \(percentile(built, 0.5)) "
                    + "| \(percentile(build, 0.5)) / \(percentile(build, 0.9)) "
                    + "| \(percentile(render, 0.5)) / \(percentile(render, 0.9)) "
                    + "| \(percentile(total, 0.5)) / \(percentile(total, 0.9)) | \(paired) |")
            }
        }
    }

    /// A path as given on the command line: `bazel run` runs this in its
    /// runfiles, so a relative one is from where it was run.
    static func resolved(_ path: String) -> String {
        guard !path.hasPrefix("/"),
              let directory = ProcessInfo.processInfo.environment["BUILD_WORKING_DIRECTORY"] else { return path }
        return (directory as NSString).appendingPathComponent(path)
    }
}

/// What a workload sends the app: a story to open (or the index), its
/// environment, and one cycle of commands, repeated.
struct Workload {
    var name: String
    var story: String?
    var environment: [String: String] = [:]
    var cycle: [[String: String]]

    static let all: [Workload] = [
        Workload(
            name: "index",
            environment: ["ISO_HEADLESS_WIDTH": "1024", "ISO_HEADLESS_HEIGHT": "768"],
            cycle: [["cmd": "tap", "target": "List and Section"], ["cmd": "tap", "target": "Form"]]),
        Workload(
            name: "form", story: "lists.form",
            cycle: [
                ["cmd": "set", "target": "Notifications", "value": "0"],
                ["cmd": "set", "target": "Notifications", "value": "1"],
            ]),
        Workload(
            name: "navigation", story: "navigation.links",
            cycle: [["cmd": "tap", "target": "Mars"], ["cmd": "back"]]),
        Workload(
            name: "search", story: "lists.search",
            cycle: ["L", "Lo", "Lon", "Lond", ""].map { ["cmd": "type", "target": "Search cities", "text": $0] }),
    ]
}

/// One frame's render-log line (FrameLog.swift).
struct Frame {
    var kind: String
    var written: Int
    var built: Int
    var build: Int
    var render: Int
    var total: Int { build + render }

    // [render] frame 41 partial (DraftSend) | written 1 | built 1 | diffed 12 nodes, 1 op | events text | 0.4 ms (build 312 µs, render 101 µs)
    private static let pattern = try! NSRegularExpression(pattern:
        #"\[render\] frame \d+ (?<kind>\w+).*?"#
        + #"(?:\| written (?<written>\d+) \| built (?<built>\d+) )?"#
        + #"\| diffed (?<diffed>\d+) nodes.*"#
        + #"\(build (?<build>\d+) µs, render (?<render>\d+) µs\)"#)

    init?(line: String) {
        let range = NSRange(line.startIndex..., in: line)
        guard let match = Self.pattern.firstMatch(in: line, range: range) else { return nil }
        func group(_ name: String) -> String? {
            let found = match.range(withName: name)
            guard found.location != NSNotFound, let bounds = Range(found, in: line) else { return nil }
            return String(line[bounds])
        }
        kind = group("kind") ?? ""
        written = group("written").flatMap { Int($0) } ?? 0
        built = group("built").flatMap { Int($0) } ?? 0
        build = group("build").flatMap { Int($0) } ?? 0
        render = group("render").flatMap { Int($0) } ?? 0
    }
}

/// One launch of a binary for a workload.
enum Launch {
    /// A warm-up cycle, then `cycles` measured: the measured commands' frames.
    static func measure(_ binary: String, workload: Workload, cycles: Int) throws -> [Frame] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        var environment = ProcessInfo.processInfo.environment
        environment["ISO_RENDER_LOG"] = "1"
        environment.merge(workload.environment) { $1 }
        if let story = workload.story { environment["ISO_STORYBOOK_STORY"] = story }
        process.environment = environment
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        // Standard error into the same pipe: each answer follows its frames' lines.
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
        } catch {
            throw ToolFailure("\(binary) couldn't start: \(error)")
        }
        let lines = LineReader(output.fileHandleForReading)
        defer { finish(process) }

        func send(_ command: [String: String]) throws -> [Frame] {
            let json = try JSONSerialization.data(withJSONObject: command, options: [.sortedKeys])
            do {
                try input.fileHandleForWriting.write(contentsOf: json + Data("\n".utf8))
            } catch {
                throw ToolFailure("\(workload.name): the app ended before \(command)")
            }
            var frames: [Frame] = []
            while let line = lines.next() {
                if line.hasPrefix("{") {
                    let answer = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
                    guard answer?["ok"] as? Bool == true else {
                        throw ToolFailure("\(workload.name): \(command) failed: \(answer?["error"] ?? line)")
                    }
                    return frames
                }
                if let frame = Frame(line: line) { frames.append(frame) }
            }
            process.waitUntilExit()
            throw ToolFailure("\(workload.name): the app ended (exit \(process.terminationStatus))")
        }

        _ = try send(["cmd": "ls"])
        for command in workload.cycle { _ = try send(command) }
        var measured: [Frame] = []
        for _ in 0..<cycles {
            for command in workload.cycle { measured += try send(command) }
        }
        try? input.fileHandleForWriting.write(contentsOf: Data("{\"cmd\":\"quit\"}\n".utf8))
        return measured
    }

    /// Waits up to ten seconds for the app to quit, then kills it.
    private static func finish(_ process: Process) {
        let deadline = Date().addingTimeInterval(10)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
    }
}

/// Lines from a pipe, read as they arrive.
final class LineReader {
    private let handle: FileHandle
    private var buffer = Data()

    init(_ handle: FileHandle) { self.handle = handle }

    func next() -> String? {
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...newline)
                return line
            }
            let chunk = handle.availableData
            if chunk.isEmpty {
                guard !buffer.isEmpty else { return nil }
                defer { buffer.removeAll() }
                return String(decoding: buffer, as: UTF8.self)
            }
            buffer.append(chunk)
        }
    }
}

struct ToolFailure: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

/// The value at quantile `q` of `values` (the nearest rank), or "nan" for none.
func percentile(_ values: [Int], _ q: Double) -> String {
    guard !values.isEmpty else { return "nan" }
    let sorted = values.sorted()
    return String(sorted[min(sorted.count - 1, Int(q * Double(sorted.count)))])
}

func median(_ values: [Int]) -> Double { median(values.map(Double.init)) }

func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    let middle = sorted.count / 2
    return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
}
