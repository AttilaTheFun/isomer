import Glibc
import LanesReaper

/// Runs a plan: every lane's next step as soon as what it waits for has
/// passed. The first step that fails ends the run: what the steps started is
/// ended and waited for, and nothing more starts.
public struct Runner {
    public var plan: Plan
    /// Where each step's log goes, whole: `<n>-<lane>-<name>.log`.
    public var logs: String
    public var environment: [String: String]
    /// How long what is ended has for its own cleaning up before it is killed.
    public var patience: Int
    public var say: (String) -> Void

    public init(
        _ plan: Plan, logs: String, environment: [String: String], patience: Int = 30,
        say: @escaping (String) -> Void = { print($0) }
    ) {
        self.plan = plan
        self.logs = logs
        self.environment = environment
        self.patience = patience
        self.say = say
    }

    public func run() throws -> Report {
        // Before anything starts: every secret a step names is there.
        for step in plan.steps { _ = try Environment.of(step, from: environment) }
        guard mkdir(logs, 0o755) == 0 || errno == EEXIST else { throw PlanError(description: "no folder \(logs)") }
        let adopted = lanes_adopt_orphans()
        guard adopted == 0 else { throw PlanError(description: "can't look after what the steps start: \(String(cString: strerror(adopted)))") }
        Signals.block()

        var lines = plan.steps.enumerated().map { index, step in
            Report.Line(step: step, ending: .neverStarted, seconds: 0, log: "\(logs)/\(Self.file(index, step))")
        }
        var running: [pid_t: (line: Int, began: Int)] = [:]
        var passed = Set<String>()
        var failure: String?
        var failedLine: Int?
        let started = Self.now()
        var told = started
        var memory = Memory()

        func end(_ index: Int, _ ending: Ending, began: Int) {
            lines[index].ending = ending
            lines[index].began = began - started
            lines[index].seconds = Self.now() - began
            let step = lines[index].step
            switch ending {
            case .passed:
                passed.insert(step.name)
                show(lines[index])
            case .failed(let status):
                fail("\(step.lane): \(step.name) failed (\(status))", index)
            case .tooLong:
                fail("\(step.lane): \(step.name) was still running after \(step.minutes) minutes", index)
            case .stopped, .neverStarted:
                break
            }
        }
        func fail(_ why: String, _ index: Int?) {
            guard failure == nil else { return }
            failure = why
            failedLine = index
            say("== \(why): the other lanes are ended")
        }

        while failure == nil {
            for (index, line) in lines.enumerated() where line.ending == .neverStarted {
                let step = line.step
                guard !running.values.contains(where: { $0.line == index }), plan.waits(of: step).isSubset(of: passed) else { continue }
                do {
                    let id = try Processes.start(
                        step.command, in: step.directory, environment: Environment.of(step, from: environment), log: line.log)
                    running[id] = (index, Self.now())
                    say("== \(Self.clock(Self.now() - started)) \(step.lane): \(step.name)")
                } catch {
                    fail("\(step.lane): \(step.name) didn't start: \(error)", nil)
                    break
                }
            }
            guard failure == nil, !running.isEmpty else { break }
            if let signal = Signals.wait(milliseconds: 500), signal != SIGCHLD {
                fail("told to end (signal \(signal))", nil)
            }
            while failure == nil, let (id, status) = Processes.ended() {
                guard let (index, began) = running.removeValue(forKey: id) else { continue }   // an orphan's end
                end(index, status == 0 ? .passed : .failed(status), began: began)
            }
            for (id, (index, began)) in running where Self.now() - began >= lines[index].step.minutes * 60 {
                _ = id
                end(index, .tooLong, began: began)
            }
            memory.look { running.values.map(\.line).sorted().map { lines[$0].step.name } }
            if Self.now() - told >= 60 {
                told = Self.now()
                say("== \(Self.clock(told - started)), \(Memory.now.map(Memory.words) ?? "memory unknown"), still: " + running.values.sorted { $0.line < $1.line }
                    .map { "\(lines[$0.line].step.name) (\(Self.clock(told - $0.began)))" }.joined(separator: ", "))
            }
        }

        var left: [pid_t] = []
        if failure != nil {
            left = stop()
            for (index, began) in running.values where lines[index].ending == .neverStarted {
                end(index, .stopped, began: began)
            }
            for line in lines where line.ending == .stopped { show(line) }
            if let failedLine { show(lines[failedLine]) }
        }
        return Report(lines: lines, failure: failure, left: left, memory: Self.words(memory))
    }

    /// Ends everything the steps started, and waits for it: what won't end.
    private func stop() -> [pid_t] {
        for (signal, seconds) in [(SIGTERM, patience), (SIGKILL, 10)] {
            let until = Self.now() + seconds
            var told = Set<pid_t>()
            while true {
                while Processes.ended() != nil {}
                let living = Processes.descendants()
                if living.isEmpty { return [] }
                // Each once: some clean up when told, and start others to do it.
                for id in living where told.insert(id).inserted { kill(id, signal) }
                guard Self.now() < until else { break }
                _ = Signals.wait(milliseconds: 200)
            }
        }
        return Processes.descendants()
    }

    /// A step's whole log, folded in GitHub's; the one that failed is open.
    private func show(_ line: Report.Line) {
        let failed = line.ending != .passed && line.ending != .stopped
        let title = "\(line.step.lane): \(line.step.name), \(Self.words(line.ending)), \(Self.clock(line.seconds))"
        say(failed ? "==== \(title)" : "::group::\(title)")
        if let file = fopen(line.log, "r") {
            defer { fclose(file) }
            var bytes = [UInt8](repeating: 0, count: 65536)
            var text: [UInt8] = []
            while case let count = fread(&bytes, 1, bytes.count, file), count > 0 { text += bytes[..<count] }
            if text.last == 10 { text.removeLast() }
            say(String(decoding: text, as: UTF8.self))
        }
        if !failed { say("::endgroup::") }
    }

    static func words(_ ending: Ending) -> String {
        switch ending {
        case .passed: "passed"
        case .failed(let status): "failed (\(status))"
        case .tooLong: "took too long"
        case .stopped: "ended with the run"
        case .neverStarted: "never started"
        }
    }

    private static func words(_ memory: Memory) -> String {
        guard let peak = memory.peak else { return "Memory: not known here." }
        let limit = Memory.limit.map { " of \(Memory.words($0))" } ?? ""
        return "Memory: at most \(Memory.words(peak.bytes))\(limit), with \(peak.steps.joined(separator: "; "))."
    }

    static func clock(_ seconds: Int) -> String {
        let rest = seconds % 60
        return "\(seconds / 60):\(rest < 10 ? "0" : "")\(rest)"
    }

    private static func file(_ index: Int, _ step: Step) -> String {
        let name = "\(step.lane)-\(step.name)".lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return "\(index < 9 ? "0" : "")\(index + 1)-\(String(name).prefix(80)).log"
    }

    private static func now() -> Int {
        var time = timespec()
        clock_gettime(CLOCK_MONOTONIC, &time)
        return time.tv_sec
    }
}

extension Report {
    /// The run in a table, as GitHub's summary shows one: with when each step
    /// began and ended, so that what ran beside one that failed is there.
    public var summary: String {
        var text = "| Lane | Step | From | To | Time | |\n|---|---|---|---|---|---|\n"
        for line in lines {
            let (from, to) = line.began.map { (Runner.clock($0), Runner.clock($0 + line.seconds)) } ?? ("", "")
            text += "| \(line.step.lane) | \(line.step.name) | \(from) | \(to) | \(Runner.clock(line.seconds)) | \(Runner.words(line.ending)) |\n"
        }
        text += "\n\(memory)\n"
        if let failure { text += "\n**\(failure)**\n" }
        if !left.isEmpty { text += "\nStill running: \(left.map(String.init).joined(separator: ", "))\n" }
        return text
    }
}
