import Foundation
import Lanes
import Testing

/// The release's lanes: whatever the job is asked for, they can run.
struct ReleasePlanTests {
    static func plan(_ set: (inout ReleasePlan) -> Void) -> ReleasePlan {
        var plan = ReleasePlan(checkout: "/job/isomer/isomer", temporary: "/job/temp")!
        set(&plan)
        return plan
    }

    /// What each of the workflow's modes asks for.
    static let modes: [(name: String, plan: ReleasePlan)] = [
        ("verify", plan { $0.tests = true; $0.apksim = true }),
        ("proof", plan { $0.proof = true }),
        ("quick proof", plan { $0.proof = true; $0.kind = "quick" }),
        ("packages", plan { $0.apple = true; $0.simulator = true }),
        ("prerelease", plan { $0.packages = true; $0.apple = true }),
        ("release", plan { $0.tests = true; $0.proof = true; $0.packages = true; $0.apple = true; $0.simulator = true; $0.apksim = true }),
        ("release with Bazel 8.5", plan {
            $0.tests = true; $0.proof = true; $0.packages = true; $0.apple = true; $0.simulator = true; $0.apksim = true; $0.bazel8 = true
        }),
    ]

    func bash(_ arguments: [String], in folder: String? = nil) throws -> (status: Int32, output: String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = arguments
        if let folder { process.currentDirectoryURL = URL(fileURLWithPath: folder) }
        process.standardOutput = pipe
        process.standardError = pipe
        try start(process)
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }

    @Test(arguments: modes.map(\.name)) func everyModeIsAPlan(mode: String) throws {
        let plan = try #require(Self.modes.first { $0.name == mode }).plan
        let steps = try Plan(plan.steps).steps
        for step in steps {
            #expect(step.needs.isEmpty, "\(step.name) sees a secret")
            let (status, output) = try bash(["-n", "-c", step.command])
            #expect(status == 0, "\(step.name): \(output)")
            // macOS doesn't know the container's folders.
            for line in step.command.split(separator: "\n") where line.contains("juicebox-ci run --timeout") {
                #expect(!line.contains("/job/"), "\(step.name): \(line)")
            }
            // What is given as beside a step's checkout is in another of the run's.
            for path in step.command.matches(of: #/\.\./\.\./[^ )"]+/#) {
                let whole = URL(fileURLWithPath: step.directory).appendingPathComponent(String(path.0)).standardized.path
                #expect(whole.hasPrefix("/job/isomer/isomer/.ci/") || plan.checkouts.contains { whole.hasPrefix("/job/isomer/lanes/\($0)/isomer/.ci/") }, "\(whole)")
            }
            #expect(plan.checkouts.contains { step.directory.contains($0 == "linux" ? plan.checkout : "/lanes/\($0)/isomer") }, "\(step.directory)")
        }
        #expect(try bash(["-n", "-c", plan.checkoutScript]).status == 0)
    }

    /// One Bazel a checkout: two lanes' would wait for each other.
    @Test func noTwoLanesBuildInOneCheckout() throws {
        let release = try #require(Self.modes.last).plan
        let building = ["container_build.sh", "bazel ", "--stage build", "hosted_headful_test.sh android"]
        var lanes: [String: Set<String>] = [:]
        for step in release.steps where building.contains(where: step.command.contains) {
            let folder = step.directory.hasSuffix("/examples") ? String(step.directory.dropLast("/examples".count)) : step.directory
            lanes[folder, default: []].insert(step.lane)
        }
        #expect(lanes.values.allSatisfy { $0.count == 1 }, "\(lanes)")
    }

    /// The Storybook's own test stories are left to the proof's pictures where
    /// there is a proof, and only there.
    @Test func theTestStoriesAreOpenedWithoutAProof() throws {
        func stories(_ mode: String) throws -> [String] {
            try #require(Self.modes.first { $0.name == mode }).plan.steps.map(\.command).filter { $0.contains("hosted_apple_test.sh") }
        }
        #expect(try stories("verify").count == 2 && stories("verify").contains { $0.contains("HOSTED_APPLE_APPS=storybook,webview") })
        #expect(try stories("release").count == 1 && stories("release")[0].contains("HOSTED_APPLE_APPS=webview "))
    }

    /// A phone is one lane's, and its shares make a whole.
    @Test func thePhonesShareTheStories() throws {
        for (name, plan) in Self.modes where plan.proof {
            let shares = plan.steps.compactMap { step in
                step.command.firstMatch(of: #/--part (\S+) /#).map { (lane: step.lane, share: String($0.1)) }
            }
            #expect(shares.map(\.share) == (plan.tests ? ["1/8", "2-8/8"] : ["1/2", "2/2"]), "\(name)")
            #expect(Set(shares.map(\.lane)).count == 2)
        }
        for (_, plan) in Self.modes {
            var lanes: [String: Set<String>] = [:]
            for step in plan.steps {
                if let phone = step.command.firstMatch(of: #/HOSTED_SIM_KEPT=(\S+)/#) { lanes[String(phone.1), default: []].insert(step.lane) }
            }
            #expect(lanes.values.allSatisfy { $0.count == 1 })
        }
    }

    /// Nothing heavy begins beside an iPhone's first start but what the lanes
    /// wait for, and what taps in an app, or pictures one beside that, begins
    /// once the builds beside it are through.
    @Test func anIPhoneStartsInPeace() throws {
        for (name, plan) in Self.modes where plan.tests {
            let steps = plan.steps
            for waiting in ["The Windows targets built on Linux, and run under Wine", "The Storybooks with Bazel 8.5.0", "The tests that drive the Mac's app",
                            "The tests that need macOS, built", "The published Apple apps, by Xcode", "A second iPhone started"] {
                guard let step = steps.first(where: { $0.name == waiting }) else { #expect(waiting.contains("8.5") && !plan.bazel8 || !plan.proof, "\(name)"); continue }
                #expect(step.after.contains("An iPhone started"), "\(name): \(waiting)")
            }
            let second = steps.first { $0.lane == "The second iPhone" && $0.command.contains("--part") }
            #expect((second != nil) == plan.proof)
            for tapping in ["The tests that drive the iPhone's app, and those hosted in it", "The tests that drive the Mac's app"] + (second.map { [$0.name] } ?? []) {
                let after = try #require(steps.first { $0.name == tapping }).after
                for lane in ["Apple, on Linux", "Windows"] + (plan.bazel8 ? ["Bazel 8.5.0"] : []) {
                    #expect(after.contains { name in steps.contains { $0.name == name && $0.lane == lane && $0.command.contains("nice -n 10") } }, "\(name): \(tapping), \(lane)")
                }
            }
        }
    }

    /// The checkouts: the job's commit, its stamped files, its own settings.
    @Test func theCheckoutsAreTheJobsWithItsChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("release-plan-\(UUID().uuidString)").path
        let made = try bash(["-e", "-c", """
            mkdir -p "$0/job/isomer/examples" "$0/temp"; cd "$0/job/isomer"; git init -q .
            echo 1.0 > version; echo e > examples/file; git add .
            git -c user.name=t -c user.email=t@t commit -qm one; git remote add origin https://example.invalid/isomer.git
            git update-ref refs/remotes/origin/main HEAD
            echo 1.1 > version; echo "import /rc" | tee .bazelrc.user > examples/.bazelrc.user
            """, folder])
        #expect(made.status == 0, "\(made.output)")
        var plan = try #require(ReleasePlan(checkout: "\(folder)/job/isomer", temporary: "\(folder)/temp"))
        plan.tests = true
        #expect(plan.checkouts == ["linux", "apple", "windows", "android", "mac"])
        // (A stand-in for Bazel, that says where it was asked to end.)
        let (status, output) = try bash(["-c", "bazel() { echo \"$*\" >> \"$PWD/asked\"; }\n" + plan.checkoutScript], in: plan.checkout)
        #expect(status == 0, "\(output)")
        func file(_ path: String) -> String { (try? String(contentsOfFile: "\(folder)/job/\(path)", encoding: .utf8)) ?? "none" }
        for module in ["", "examples/"] { #expect(file("isomer/\(module)asked") == "shutdown\n") }
        for name in ["apple", "windows", "android", "mac"] {
            #expect(file("lanes/\(name)/isomer/version") == "1.1\n")
            #expect(try bash(["-c", "git rev-parse -q --verify origin/main && git remote get-url origin"], in: "\(folder)/job/lanes/\(name)/isomer").output
                .hasSuffix("\nhttps://example.invalid/isomer.git\n"))
        }
        for module in ["", "examples/"] {
            #expect(file("lanes/apple/isomer/\(module).bazelrc.user") == "import /rc\nbuild --jobs=6 --local_resources=cpu=6 --local_resources=memory=8000\n")
            #expect(file("isomer/\(module).bazelrc.user") == "import /rc\nbuild --jobs=10 --local_resources=cpu=10 --local_resources=memory=12000\n")
            #expect(file("lanes/mac/isomer/\(module).bazelrc.user") == """
                common --experimental_convenience_symlinks=ignore
                common --experimental_repository_downloader_retries=5
                build --jobs=6 --local_resources=cpu=6 --local_resources=memory=8000

                """)
        }
    }
}
