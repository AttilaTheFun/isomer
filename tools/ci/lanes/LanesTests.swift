import Foundation
import Lanes
import Testing

private let starting = NSLock()

/// Starts a process, one at a time: one started while another is being started
/// inherits what Foundation sees that other one's end by, and `waitUntilExit`
/// then waits for both.
func start(_ process: Process) throws {
    try starting.withLock { try process.run() }
}

/// The tool run as a job runs it, on small plans.
struct LanesTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lanes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// A step that runs in the test's own folder.
    func step(_ name: String, lane: String, after: [String] = [], minutes: Int = 5, needs: [String] = [], _ command: String) -> Step {
        Step(name, lane: lane, after: after, in: folder.path, minutes: minutes, needs: needs, command)
    }

    func run(_ steps: [Step], environment: [String: String] = [:], patience: Int = 5) throws -> (status: Int32, output: String) {
        let plan = folder.appendingPathComponent("plan.json"), output = folder.appendingPathComponent("output.txt")
        try JSONEncoder().encode(steps).write(to: plan)
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "tools/ci/lanes/lanes")
        process.arguments = ["run", plan.path, "--logs", folder.appendingPathComponent("logs").path, "--patience", "\(patience)"]
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardOutput = try FileHandle(forWritingTo: output)
        process.standardError = process.standardOutput
        try start(process)
        process.waitUntilExit()
        return (process.terminationStatus, try String(contentsOf: output, encoding: .utf8))
    }

    func text(_ name: String) -> String {
        (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? ""
    }

    /// The one log of a step.
    func log(_ part: String) throws -> String {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("logs").path)
        let found = names.filter { $0.contains(part) }
        #expect(found.count == 1, "\(names)")
        return text("logs/\(found.first ?? "")")
    }

    func runs(_ id: String) -> Bool {
        // A zombie has ended: its command line is empty.
        !((try? Data(contentsOf: URL(fileURLWithPath: "/proc/\(id.trimmingCharacters(in: .whitespacesAndNewlines))/cmdline"))) ?? Data()).isEmpty
    }

    @Test func lanesRunSideBySideAndTheirStepsInOrder() throws {
        // Each lane's first step ends only once the other's has begun.
        let wait = { (own: String, other: String) in "echo \(own) >> order; touch \(own); until [ -e \(other) ]; do sleep 0.05; done" }
        let (status, output) = try run([
            step("one", lane: "a", wait("one", "two")), step("two", lane: "b", wait("two", "one")),
            step("three", lane: "a", "echo three >> order"), step("four", lane: "b", after: ["three"], "echo four >> order"),
        ])
        #expect(status == 0, "\(output)")
        #expect(text("order").split(separator: "\n").suffix(2) == ["three", "four"])
    }

    @Test func aFailureEndsTheOtherLanesAndStartsNothingMore() throws {
        let (status, output) = try run([
            step("slow", lane: "a", "echo $$ > slow; echo begun; exec sleep 600"), step("next", lane: "a", "touch next"),
            step("fails", lane: "b", "until [ -s slow ]; do sleep 0.05; done; echo why it failed; exit 7"),
            step("after it", lane: "c", after: ["fails"], "touch after"),
        ])
        #expect(status != 0)
        #expect(!runs(text("slow")))
        #expect(text("next").isEmpty && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("next").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("after").path))
        #expect(output.contains("| a | next |  |  | 0:00 | never started |"))
        #expect(output.contains("**b: fails failed (7)**"))
        // The failed step's log is the last one.
        let order = ["a: slow, ended with the run", "==== b: fails, failed (7)", "why it failed", "| Lane | Step |"]
            .map { output.range(of: $0)?.lowerBound }
        #expect(order.allSatisfy { $0 != nil } && order.compactMap(\.self) == order.compactMap(\.self).sorted(), "\(output)")
    }

    @Test func aStoppedStepThatReturnsNothingWrongIsStillAFailure() throws {
        let (status, output) = try run([
            step("polite", lane: "a", "trap 'echo told; exit 0' TERM; touch ready; while :; do sleep 0.05; done"),
            step("fails", lane: "b", "until [ -e ready ]; do sleep 0.05; done; exit 1"),
        ])
        #expect(status != 0)
        #expect(output.contains(#/\| a \| polite \| 0:00 \| 0:0[0-2] \| 0:0[0-2] \| ended with the run \|/#), "\(output)")
        #expect(try log("polite").contains("told"))
    }

    @Test func everythingTheStepsStartedIsEndedAndNothingElse() throws {
        let stranger = Process()
        stranger.executableURL = URL(fileURLWithPath: "/bin/sleep")
        stranger.arguments = ["600"]
        try start(stranger)
        // Not terminate(): a test's thread has its signals blocked, and so has what it starts.
        defer { kill(stranger.processIdentifier, SIGKILL) }
        // A server left behind in a session of its own by a step that passed,
        // and one that doesn't end when it is told to.
        let (status, output) = try run([
            step("leaves a server", lane: "a", "setsid bash -c 'echo $$ > server; exec sleep 600' & until [ -s server ]; do sleep 0.05; done"),
            step("stubborn", lane: "b", "trap '' TERM; echo $$ > stubborn; while :; do sleep 0.05; done"),
            step("fails", lane: "c", after: ["leaves a server"], "until [ -s stubborn ]; do sleep 0.05; done; exit 1"),
        ], patience: 1)
        #expect(status != 0)
        #expect(!text("server").isEmpty && !runs(text("server")), "\(output)")
        #expect(!text("stubborn").isEmpty && !runs(text("stubborn")), "\(output)")
        #expect(stranger.isRunning)
        #expect(!output.contains("Still running"))
    }

    @Test func aStepThatTakesTooLongFailsByItsName() throws {
        let (status, output) = try run([step("endless", lane: "a", minutes: 0, "sleep 600"), step("other", lane: "b", "sleep 600")])
        #expect(status != 0)
        #expect(output.contains("was still running after 0 minutes"), "\(output)")
    }

    @Test func secretsReachOnlyTheStepsThatNameThem() throws {
        let secrets = ["NIMBUS_GRANT": "g", "GH_TOKEN": "t", "SOME_API_KEY": "k", "SOME_PRIVATE_KEY": "p", "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "i", "ACTIONS_ID_TOKEN_REQUEST_URL": "u"]
        let print = "env | grep -cE '^(NIMBUS_GRANT|GH_TOKEN|SOME_|ACTIONS_ID_TOKEN)' || true; env | grep -o '^GH_TOKEN' || true; echo \"$PLAIN\""
        let (status, output) = try run(
            [step("plain", lane: "a", print), step("asks", lane: "b", needs: ["GH_TOKEN"], print)],
            environment: secrets.merging(["PLAIN": "seen"]) { $1 })
        #expect(status == 0, "\(output)")
        #expect(try log("plain") == "0\nseen\n")
        #expect(try log("asks") == "1\nGH_TOKEN\nseen\n")
        // One that isn't there is found before anything starts.
        let missing = try run([step("first", lane: "a", "touch started"), step("asks", lane: "b", needs: ["NO_SUCH_TOKEN"], "true")])
        #expect(missing.status != 0 && missing.output.contains("NO_SUCH_TOKEN"))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("started").path))
    }

    @Test func everyLogIsKeptWhole() throws {
        let (status, _) = try run([step("long", lane: "a", "seq 200000"), step("fails", lane: "b", after: ["long"], "echo out; echo error >&2; exit 1")])
        #expect(status != 0)
        #expect(try log("long").split(separator: "\n").count == 200_000)
        #expect(try log("fails") == "out\nerror\n")
    }

    /// What ran beside what: a tap left unanswered may have been beside a build.
    @Test func theSummarySaysWhenEachStepRan() throws {
        let (status, output) = try run([step("first", lane: "a", "sleep 2"), step("second", lane: "b", after: ["first"], "sleep 1")])
        #expect(status == 0)
        let second = try #require(output.firstMatch(of: #/\| b \| second \| 0:0(\d) \| 0:0(\d) \|/#), "\(output)")
        let first = try #require(output.firstMatch(of: #/\| a \| first \| 0:00 \| 0:0(\d) \|/#), "\(output)")
        #expect(second.1 >= first.1 && second.2 > second.1 && first.1 >= "1", "\(output)")
    }

    /// The summary says how near the container was to its limit, and with what.
    @Test func theMostMemoryIsSaid() throws {
        // 300 MB of a program's own for two seconds, in a step beside an idle one.
        let (status, output) = try run([
            step("idle", lane: "a", "sleep 3"),
            step("large", lane: "b", "head -c 300000000 /dev/zero | tail -c 300000000 | (sleep 2; cat > /dev/null)"),
        ])
        #expect(status == 0, "\(output)")
        guard FileManager.default.fileExists(atPath: "/sys/fs/cgroup/memory.stat") else {
            #expect(output.contains("Memory: not known here."), "\(output)")
            return
        }
        #expect(output.contains(#/Memory: at most \d+\.\d GB( of \d+\.\d GB)?, with (idle|large|idle; large)\./#), "\(output)")
    }

    @Test func aPlanThatCantRunIsRefused() throws {
        #expect(throws: PlanError.self) { try Plan([]) }
        #expect(throws: PlanError.self) { try Plan([step("one", lane: "a", "true"), step("one", lane: "b", "true")]) }
        #expect(throws: PlanError.self) { try Plan([step("one", lane: "a", after: ["none"], "true")]) }
        #expect(throws: PlanError.self) {
            try Plan([step("one", lane: "a", after: ["two"], "true"), step("two", lane: "a", "true")])
        }
    }
}
