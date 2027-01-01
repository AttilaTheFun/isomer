import Foundation
import Lanes
import Testing

/// A pull request's lanes: they can run, and together they leave nothing out.
struct PullRequestPlanTests {
    let plan = PullRequestPlan(checkout: "/job/isomer/isomer", temporary: "/job/temp")!

    func bash(_ arguments: [String], in folder: String? = nil) throws -> (status: Int32, output: String) {
        try ReleasePlanTests().bash(arguments, in: folder)
    }

    @Test func itIsAPlan() throws {
        for step in try Plan(plan.steps).steps {
            #expect(step.needs.isEmpty, "\(step.name) sees a secret")
            let (status, output) = try bash(["-n", "-c", step.command])
            #expect(status == 0, "\(step.name): \(output)")
        }
        #expect(try bash(["-n", "-c", plan.checkouts.script(for: plan.steps)]).status == 0)
        #expect(plan.checkouts.used(by: plan.steps) == ["android", "web", "linux", "apple", "windows", "bazel8"])
    }

    /// Two Bazels in one checkout would wait for each other.
    @Test func aCheckoutIsOneLanes() {
        var lanes: [String: Set<String>] = [:]
        for step in plan.steps {
            lanes[step.directory.replacing("/examples", with: ""), default: []].insert(step.lane)
        }
        #expect(lanes.count == 6 && lanes.values.allSatisfy { $0.count == 1 }, "\(lanes)")
    }

    /// Every platform once, by the same script as before.
    @Test func everyPlatformIsALanes() {
        let built = plan.steps.filter { $0.command == "tools/ci/container_build.sh pr" }.compactMap { $0.environment["ISOMER_PLATFORMS"] }
        #expect(built.sorted() == ["android", "apple", "linux", "web", "windows"])
        // The job that is looked for by its step's name has these in it.
        #expect(plan.steps.contains { $0.name == "The Storybooks with Bazel 8.5.0" && $0.environment["USE_BAZEL_VERSION"] == "8.5.0" })
    }

    /// The check of every lane's tests: after all three, and red without one.
    @Test func aListThatIsMissingFails() throws {
        let check = try #require(plan.steps.first { $0.name == "No test of the examples forgotten" })
        #expect(try Plan(plan.steps).waits(of: check) == [
            "Android built and tested", "The web built and tested, and isomer's own tests", "Linux built and tested, and the headless tests",
        ])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pull-request-plan-\(UUID().uuidString)").path
        let own = try #require(PullRequestPlan(checkout: "\(folder)/isomer", temporary: folder))
        let command = try #require(own.steps.first { $0.name == check.name }).command
        let made = try bash(["-e", "-c", """
            mkdir -p "$0/bin" "$0/example-tests"; cd "$0"
            printf '#!/bin/bash\\necho "$*" >> "%s/given"\\n' "$0" > bin/swift; chmod +x bin/swift
            echo //a > example-tests/android; echo //b > example-tests/web
            """, folder])
        #expect(made.status == 0, "\(made.output)")
        func run() throws -> Int32 { try bash(["-e", "-c", "PATH=\"\(folder)/bin:$PATH\"\n" + command], in: folder).status }
        #expect(try run() != 0)
        #expect(!FileManager.default.fileExists(atPath: "\(folder)/given"))
        #expect(try bash(["-c", "echo '//c -//d' > \(folder)/example-tests/linux"]).status == 0)
        #expect(try run() == 0)
        #expect(try String(contentsOfFile: "\(folder)/given", encoding: .utf8)
            == "tools/ci/check_example_tests.swift //a //b //c -//d\ntools/ci/check_package_lists.swift\n")
    }

    /// Made from a pull request's checkout: two commits deep, on no branch.
    @Test func theCheckoutsAreMadeFromAShallowOne() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pull-request-plan-\(UUID().uuidString)").path
        let made = try bash(["-e", "-c", """
            mkdir -p "$0/up/examples" "$0/job" "$0/temp"; cd "$0/up"; git init -q .
            for n in 1 2 3; do echo $n > file; cp file examples/file; git add .; git -c user.name=t -c user.email=t@t commit -qm $n; done
            git clone -q --depth 2 "file://$0/up" "$0/job/isomer"; cd "$0/job/isomer"; git checkout -q --detach
            git update-ref -d refs/remotes/origin/HEAD || true
            for ref in $(git for-each-ref --format="%(refname)" refs/heads refs/remotes); do git update-ref -d "$ref"; done
            echo "import /rc" | tee .bazelrc.user > examples/.bazelrc.user
            """, folder])
        #expect(made.status == 0, "\(made.output)")
        let own = try #require(PullRequestPlan(checkout: "\(folder)/job/isomer", temporary: "\(folder)/temp"))
        let (status, output) = try bash(["-c", own.checkouts.script(for: own.steps)], in: own.checkouts.own)
        #expect(status == 0, "\(output)")
        for name in ["web", "linux", "apple", "windows", "bazel8"] {
            let file = try? String(contentsOfFile: "\(folder)/job/lanes/\(name)/isomer/examples/file", encoding: .utf8)
            #expect(file == "3\n", "\(name)")
        }
    }
}
