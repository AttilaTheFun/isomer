/// A pull request's checks (.github/workflows/build.yml, `pr`) in lanes:
/// every target built, and the tests that draw nothing. Each lane's Bazel has
/// a checkout of its own. The workflow's step is found by its name, which says
/// that Bazel 8.5.0 is among the lanes (tools/android/apksim_storybook/reference).
public struct PullRequestPlan: JobPlan {
    /// The job's own is `android`: the steps before this one, which find the
    /// pictures to compare with, have built its tools there.
    public let checkouts: Checkouts

    public init?(checkout: String, temporary: String) {
        guard let checkouts = Checkouts(checkout: checkout, temporary: temporary, bazels: [
            ("android", 6, 7), ("web", 5, 6), ("linux", 5, 6), ("apple", 6, 6), ("windows", 4, 5), ("bazel8", 4, 5),
        ]) else { return nil }
        self.checkouts = checkouts
    }

    public var steps: [Step] {
        let temporary = checkouts.temporary, lists = "\(temporary)/example-tests"
        let build = "tools/ci/container_build.sh pr"
        func at(_ name: String) -> String { checkouts.at(name) }
        // What the examples' tests were, and Bazel's execution logs.
        func kept(_ platform: String, _ more: [String: String] = [:]) -> [String: String] {
            ["ISOMER_PLATFORMS": platform, "ISOMER_EXAMPLE_TESTS": lists,
             "ISOMER_EXECUTION_LOGS": "\(temporary)/execution-logs/\(platform)"].merging(more) { $1 }
        }
        return [
            Step("Android built and tested", lane: "Android", in: at("android"), minutes: 60,
                environment: kept("android", ["ISOMER_ANDROID_X86_64": "1"]), build),
            Step("The Android Storybook on apksim", lane: "Android", in: "\(at("android"))/examples", minutes: 20,
                """
                bazel run @isomer//tools/android/apksim_storybook -- \
                --apk-target //isomer/android/storybook_android_application:storybook_android_application_apk \
                --storybook isomer/storybook --out ../.ci/apksim --goldens "${GOLDENS:?}" --base "${MARKER:?}" \
                --expected-changes "\(temporary)/expected-changes.txt" --commit "${TREE:?}"
                """),
            Step("The web built and tested, and isomer's own tests", lane: "The web", in: at("web"), minutes: 60,
                environment: kept("web"), build),
            Step("Linux built and tested, and the headless tests", lane: "Linux", in: at("linux"), minutes: 60,
                environment: kept("linux"), build),
            // Each lane runs the tests of its own platform: one that none of them names fails here.
            Step("No test of the examples forgotten", lane: "Linux",
                after: ["Android built and tested", "The web built and tested, and isomer's own tests"], in: at("linux"), minutes: 10,
                """
                tests="$(cat "\(lists)/android" "\(lists)/web" "\(lists)/linux")"
                swift tools/ci/check_example_tests.swift $tests
                swift tools/ci/check_package_lists.swift
                """),
            // Nimbus serves Xcode's SDK, and Microsoft's archives, to its own runners alone.
            Step("The Apple targets built and tested, on Linux", lane: "Apple, on Linux", in: at("apple"), minutes: 60,
                environment: ["ISOMER_PLATFORMS": "apple"], build),
            Step("The Windows targets built on Linux, and run under Wine", lane: "Windows", in: at("windows"), minutes: 60,
                environment: ["ISOMER_PLATFORMS": "windows"], build),
            checkouts.oldestBazel(in: "bazel8"),
        ]
    }
}
