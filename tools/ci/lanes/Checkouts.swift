/// What a job does in lanes: its steps, and the checkouts they run in.
public protocol JobPlan: Sendable {
    var steps: [Step] { get }
    var checkouts: Checkouts { get }
}

/// A plan's checkouts of isomer, one for each Bazel that runs beside another:
/// an output base is a checkout's, and two Bazels in one wait for each other.
public struct Checkouts: Sendable {
    /// The job's own, `<folder>/isomer`, which is the first of `bazels`; the
    /// others are beside it, in `<folder>/lanes/<name>/isomer`.
    public let own: String
    public let lanes: String
    /// A folder of the job's for files only Linux sees.
    public let temporary: String
    /// Of the container's processors, what each checkout's Bazel may use: the
    /// builds together more than there are, as they seldom all build at once.
    let bazels: [(name: String, jobs: Int, gigabytes: Int)]

    /// A Bazel module's folder names it: the checkout's is `isomer`.
    init?(checkout: String, temporary: String, bazels: [(name: String, jobs: Int, gigabytes: Int)]) {
        guard checkout.hasPrefix("/"), checkout.hasSuffix("/isomer"), !bazels.isEmpty else { return nil }
        own = checkout
        lanes = checkout.dropLast("isomer".count) + "lanes"
        self.temporary = temporary
        self.bazels = bazels
    }

    func at(_ name: String) -> String { name == bazels[0].name ? own : "\(lanes)/\(name)/isomer" }

    /// Those these steps need.
    public func used(by steps: [Step]) -> [String] {
        let used = Set(steps.map(\.directory))
        return bazels.map(\.name).filter { name in used.contains { $0 == at(name) || $0.hasPrefix(at(name) + "/") } }
    }

    /// The Storybooks with the oldest Bazel isomer supports, in a checkout of
    /// that Bazel's own.
    func oldestBazel(in name: String) -> Step {
        let build = "nice -n 10 tools/ci/container_build.sh"
        return Step("The Storybooks with Bazel 8.5.0", lane: "Bazel 8.5.0", in: at(name), minutes: 60,
            environment: ["USE_BAZEL_VERSION": "8.5.0"],
            """
            ISOMER_PLATFORMS="web linux android" \(build) \
            //isomer/web/storybook_web_application:storybook_web_application \
            //isomer/linux/storybook_linux_application:storybook_linux_application \
            //isomer/android/storybook_android_application:storybook_android_application_apk
            ISOMER_PLATFORMS=apple \(build) --ios_multi_cpus=sim_arm64 \
            //isomer/apple/storybook_ios_application:storybook_ios_sim_application \
            //isomer/apple/storybook_isomer_ios_application \
            //isomer/apple/storybook_macos_application:storybook_macos_application
            for module in . examples; do (cd "$module" && bazel shutdown); done
            """)
    }

    /// Makes the checkouts from the job's own, its stamped files and Bazel's
    /// settings too, and leaves what each lane's Bazel may use in them.
    public func script(for steps: [Step]) -> String {
        let checkouts = used(by: steps)
        var lines = ["""
            set -euo pipefail
            head="$(git rev-parse HEAD)"
            git diff --binary HEAD > "\(temporary)/stamped.patch"
            limits() { printf 'build --jobs=%s --local_resources=cpu=%s --local_resources=memory=%s\\n' "$1" "$1" "$2"; }
            """]
        for name in checkouts where name != bazels[0].name {
            lines.append("""
                mkdir -p "\(lanes)/\(name)"
                git clone --quiet --local --no-checkout . "\(at(name))"
                git -C "\(at(name))" remote set-url origin "$(git remote get-url origin)"
                git -C "\(at(name))" fetch --quiet --no-tags "$PWD" '+refs/remotes/origin/*:refs/remotes/origin/*'
                git -C "\(at(name))" checkout --quiet --detach "$head"
                [ ! -s "\(temporary)/stamped.patch" ] || git -C "\(at(name))" apply --binary "\(temporary)/stamped.patch"
                """)
            if name == "mac" {
                // Xcode's own toolchain there, not rules_applecross's. No import: juicebox's macOS has none of the runner's
                // paths, and .bazelrc's try-import passes over the rest of a file from an import it can't read, without a
                // word. Left out: Nimbus' downloader config, whose placeholders only Linux's builds ask for.
                lines.append("""
                    printf 'common --%s\\n' experimental_convenience_symlinks=ignore experimental_repository_downloader_retries=5 \
                    | tee "\(at(name))/.bazelrc.user" > "\(at(name))/examples/.bazelrc.user"
                    """)
            } else {
                lines.append("for module in . examples; do cp \"$module/.bazelrc.user\" \"\(at(name))/$module/.bazelrc.user\"; done")
            }
        }
        for (name, jobs, gigabytes) in bazels where checkouts.contains(name) {
            lines.append("for module in . examples; do limits \(jobs) \(gigabytes * 1000) >> \"\(at(name))/$module/.bazelrc.user\"; done")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
