import ArgumentParser
import Foundation
import Lanes

/// What a job does beside itself: its steps in lanes, one container.
/// Exits with 0 only when every step ran and passed.
struct LanesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "lanes", abstract: "Runs a job's steps in lanes, side by side.",
        subcommands: [Run.self, PullRequest.self, Release.self])

    struct Run: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Runs the plan in a JSON file.")
        @Argument(help: "The steps: [{name, lane, directory, minutes, command, after?, environment?, needs?}].")
        var plan: String
        @Option(help: "The folder each step's log is kept in, whole.")
        var logs: String
        @Option(help: "Seconds that what is ended has before it is killed.")
        var patience = 30

        func run() throws {
            let steps = try JSONDecoder().decode([Step].self, from: Data(contentsOf: URL(fileURLWithPath: plan)))
            try LanesCommand.run(Plan(steps), logs: logs, patience: patience)
        }
    }

    /// What every job's lanes are told.
    struct Job: ParsableArguments {
        @Option(help: "The folder for what only Linux sees (default: RUNNER_TEMP).") var temporary: String?
        @Option(help: "The folder each step's log is kept in, whole.") var logs: String
        @Flag(help: "Prints the steps, and does nothing.") var dryRun = false

        func plan<Plan: JobPlan>(_ make: (_ checkout: String, _ temporary: String) -> Plan?) throws -> Plan {
            let environment = ProcessInfo.processInfo.environment
            let checkout = environment["BUILD_WORKSPACE_DIRECTORY"] ?? FileManager.default.currentDirectoryPath
            guard let temporary = temporary ?? environment["RUNNER_TEMP"] else { throw ValidationError("no --temporary, no RUNNER_TEMP") }
            guard let plan = make(checkout, temporary) else {
                throw ValidationError("a checkout is a folder named isomer, not \(checkout)")
            }
            return plan
        }

        func run(_ job: some JobPlan) throws {
            let plan = try Plan(job.steps), checkouts = job.checkouts, script = checkouts.script(for: plan.steps)
            if dryRun {
                print(script)
                for step in plan.steps {
                    print("== \(step.lane): \(step.name) (in \(step.directory)\(step.after.isEmpty ? "" : "; after \(step.after.joined(separator: ", "))"))")
                    print(step.environment.sorted { $0.key < $1.key }.map { "\($0)=\"\($1)\" " }.joined() + step.command)
                }
                return
            }
            guard !FileManager.default.fileExists(atPath: checkouts.lanes) else { throw ValidationError("\(checkouts.lanes) is there already") }
            let bash = Process()
            bash.executableURL = URL(fileURLWithPath: "/bin/bash")
            bash.arguments = ["-c", script]
            bash.currentDirectoryURL = URL(fileURLWithPath: checkouts.own)
            try bash.run()
            bash.waitUntilExit()
            guard bash.terminationStatus == 0 else { throw ValidationError("the lanes' checkouts weren't made") }
            try LanesCommand.run(plan, logs: logs, patience: 30)
        }
    }

    struct PullRequest: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "A pull request's builds and tests (PullRequestPlan.swift), from isomer's checkout, with GOLDENS, MARKER and TREE of the step before.")
        @OptionGroup var job: Job

        func run() throws { try job.run(job.plan(PullRequestPlan.init)) }
    }

    struct Release: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "The release job's builds, tests and pictures (ReleasePlan.swift), from isomer's checkout.")
        @Flag(help: "Every test, here and on Android 13, the iPhone and the Mac.") var tests = false
        @Flag(help: "The Storybook pictured on its platforms.") var proof = false
        @Option(help: "The proof's stories: full or quick.") var kind = "full"
        @Flag(help: "The published Android app and the site.") var packages = false
        @Flag(help: "The published Apple apps.") var apple = false
        @Flag(help: "The published iPhone app for the simulator.") var simulator = false
        @Flag(help: "The Storybooks with the oldest Bazel isomer supports.") var bazel8 = false
        @Flag(help: "Android's pictures on apksim against main's (GOLDENS, MARKER).") var apksim = false
        @OptionGroup var job: Job

        func run() throws {
            guard ["full", "quick"].contains(kind) else { throw ValidationError("--kind is full or quick") }
            var release = try job.plan(ReleasePlan.init)
            release.tests = tests
            release.proof = proof
            release.kind = kind
            release.packages = packages
            release.apple = apple
            release.simulator = simulator
            release.bazel8 = bazel8
            release.apksim = apksim
            try job.run(release)
        }
    }

    static func run(_ plan: Plan, logs: String, patience: Int) throws {
        let environment = ProcessInfo.processInfo.environment
        let report = try Runner(plan, logs: logs, environment: environment, patience: patience) {
            print($0)
            fflush(nil)
        }.run()
        print(report.summary)
        if let path = environment["GITHUB_STEP_SUMMARY"], let file = FileHandle(forWritingAtPath: path) {
            try file.seekToEnd()
            try file.write(contentsOf: Data(report.summary.utf8))
        }
        if !report.passed {
            print("::error::\(report.failure ?? "not every step passed")")
            throw ExitCode.failure
        }
    }
}

LanesCommand.main()
