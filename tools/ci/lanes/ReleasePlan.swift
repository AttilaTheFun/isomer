/// The release job's builds, tests and pictures (.github/workflows/build.yml,
/// `release`) in lanes. What needs a secret (the version, the keys, the draft)
/// isn't here: it runs before or after them.
///
/// Every Bazel has a checkout of its own beside the job's (`checkouts`), so an
/// output base of its own: two in one checkout wait for each other. macOS
/// (juicebox) has one too, as its Bazel's settings are other ones; the phones,
/// the Mac's screen and that Bazel all run in its one boot.
public struct ReleasePlan: Sendable {
    /// Every test, here and on Android 13, the iPhone and the Mac.
    public var tests = false
    /// The Storybook pictured on its four platforms.
    public var proof = false
    /// `full`, or `quick`.
    public var kind = "full"
    /// The published Android app and the site.
    public var packages = false
    /// The published Apple apps.
    public var apple = false
    /// The published iPhone app for the simulator.
    public var simulator = false
    /// The Storybooks with the oldest Bazel isomer supports: where no pull
    /// request's run passed them for this very tree.
    public var bazel8 = false
    /// Android's pictures on apksim against main's (the workflow's steps
    /// before this name them: GOLDENS, MARKER).
    public var apksim = false

    /// The job's own checkout, `<folder>/isomer`; the lanes' are beside it, in
    /// `<folder>/lanes/<name>/isomer`.
    public var checkout: String
    public var lanes: String
    /// A folder of the job's for files only Linux sees.
    public var temporary: String

    /// A Bazel module's folder names it: the checkout's is `isomer`.
    public init?(checkout: String, temporary: String) {
        guard checkout.hasPrefix("/"), checkout.hasSuffix("/isomer") else { return nil }
        self.checkout = checkout
        lanes = checkout.dropLast("isomer".count) + "lanes"
        self.temporary = temporary
    }

    /// Of the container's processors, what each checkout's Bazel may use: the
    /// builds together more than there are, as they seldom all build at once.
    static let bazels: [(name: String, jobs: Int, gigabytes: Int)] =
        [("linux", 10, 12), ("apple", 6, 8), ("windows", 6, 8), ("android", 4, 4), ("bazel8", 4, 6), ("mac", 6, 8)]

    /// The checkouts this run needs.
    public var checkouts: [String] {
        let used = Set(steps.map(\.directory))
        return Self.bazels.map(\.name).filter { name in used.contains { $0 == at(name) || $0.hasPrefix(at(name) + "/") } }
    }

    func at(_ name: String) -> String { name == "linux" ? checkout : "\(lanes)/\(name)/isomer" }

    /// A file of `name`'s checkout, for macOS: it sees the folder a command is
    /// run in, and what is relative to it, not the container's own paths.
    private func seen(_ name: String, _ path: String) -> String {
        name == "linux" ? "../../../isomer/\(path)" : "../../\(name)/isomer/\(path)"
    }

    public var steps: [Step] {
        var steps: [Step] = []
        func add(_ present: Bool, _ step: Step) { if present { steps.append(step) } }
        func macOS(_ seconds: Int, _ command: String, phone: Int? = nil) -> String {
            let kept = phone.map { " HOSTED_SIM_KEPT=/tmp/isomer-simulator-\($0)" } ?? ""
            return "juicebox-ci run --timeout \(seconds) -- env -u RUNNER_TEMP\(kept) \(command)"
        }
        func one(_ name: String, _ pattern: String) -> String { "\"$(ls \(seen(name, pattern)) | head -1)\"" }
        func after(_ names: (Bool, String)...) -> [String] { names.filter(\.0).map(\.1) }
        // Builds give way to what is timed: the phones and the screens.
        let build = "nice -n 10 tools/ci/container_build.sh"
        let shoot = "tools/ci/proof.sh --stage shoot --kind \(kind)", make = "nice -n 10 tools/ci/proof.sh --stage build --kind \(kind)"
        let parts = ".ci/proof-parts", apps = ".ci/proof-apps"
        let mac = tests || proof || apple || simulator
        // An iPhone's first start is the slowest thing here while several builds begin beside it: the builds no other lane
        // waits for come after it.
        let calm = tests || proof ? ["An iPhone started"] : []
        // Beside all the builds at once an app doesn't answer a tap in its minute: what taps comes after them. It ends no
        // later, as it takes several times as long there.
        let quiet = calm + after((tests, "The Apple targets built and tested, on Linux"),
                                 (tests, "The Windows targets built on Linux, and run under Wine"),
                                 (bazel8, "The Storybooks with Bazel 8.5.0"))

        // --- Linux: the web, Linux and Android, in the job's own checkout. First what the other lanes wait for.
        let linux = at("linux")
        add(tests, Step("Android's test apps", lane: "Linux", in: linux, minutes: 40,
            environment: ["ISOMER_PLATFORMS": "android", "ISOMER_ANDROID_TEST_ABI": "arm64-v8a"], "\(build) apps"))
        add(proof, Step("The proof's web app", lane: "Linux", in: linux, minutes: 30,
            environment: ["ISOMER_PLATFORMS": "web"],
            "\(make) --platform web --apps \(apps) --review \(parts)/proof-part-build-web"))
        add(proof, Step("The proof's Android app", lane: "Linux", in: linux, minutes: 30,
            environment: ["PROOF_ANDROID_ABI": "arm64-v8a"],
            "\(make) --platform android --apps \(apps) --review \(parts)/proof-part-build-android"))
        add(tests, Step("The web, Linux and Android built and tested", lane: "Linux", in: linux, minutes: 90,
            environment: ["ISOMER_PLATFORMS": "web linux android", "ISOMER_ANDROID_TEST_ABI": "arm64-v8a",
                          "ISOMER_EXECUTION_LOGS": "\(temporary)/execution-logs"], "\(build) tests"))
        add(tests, Step("The tests that draw (the web in Chrome, Linux under Xvfb)", lane: "Linux", in: linux, minutes: 40,
            environment: ["ISOMER_PLATFORMS": "web linux", "ISOMER_EXECUTION_LOGS": "\(temporary)/execution-logs"],
            "tools/ci/container_build.sh headful"))
        add(tests && apksim, Step("The Android Storybook on apksim", lane: "Linux", in: "\(linux)/examples", minutes: 20,
            """
            bazel run @isomer//tools/android/apksim_storybook -- \
            --apk-target //isomer/android/storybook_android_application:storybook_android_application_apk \
            --storybook isomer/storybook --out ../.ci/apksim --goldens "${GOLDENS:?}" --base "${MARKER:?}" \
            --require-goldens --commit "$(git rev-parse HEAD)"
            """))
        add(packages, Step("The Android app and the site", lane: "Linux", in: linux, minutes: 30,
            environment: ["ISOMER_PLATFORMS": "android web"], "\(build) package .ci/packages --config=prod ${PUBLISHED_LINUX:?}"))

        // --- Apple's apps, built on Linux for the Mac's lanes, then their tests here.
        let onLinux = ["ISOMER_PLATFORMS": "apple"]
        add(tests, Step("The iPhone's and the Mac's test apps", lane: "Apple, on Linux", in: at("apple"), minutes: 40,
            environment: onLinux, "\(build) apps"))
        add(proof, Step("The proof's iPhone and Mac apps", lane: "Apple, on Linux", in: at("apple"), minutes: 30,
            environment: onLinux,
            "\(make) --platform ios,macos --apps \(apps) --review \(parts)/proof-part-build-apple"))
        add(apple || simulator, Step("The icons' tools", lane: "Apple, on Linux", in: "\(at("apple"))/examples", minutes: 20,
            """
            bazel build //tools/ci_tools:icons //tools/ci_tools:actool
            base="$(bazel info output_base)" root="$(bazel info execution_root)"
            for tool in icons actool; do
              path="$(bazel cquery --output=files "//tools/ci_tools:$tool" | head -1)"
              case "$path" in external/*) path="$base/$path" ;; *) path="$root/$path" ;; esac
              cp -L "$path" "\(temporary)/$tool"
            done
            """))
        add(tests, Step("The Apple targets built and tested, on Linux", lane: "Apple, on Linux", in: at("apple"), minutes: 60,
            environment: onLinux, "\(build) tests"))

        // --- Windows, under Wine.
        add(tests, Step("The Windows targets built on Linux, and run under Wine", lane: "Windows", after: calm, in: at("windows"), minutes: 60,
            environment: ["ISOMER_PLATFORMS": "windows"], build))

        // --- The oldest Bazel isomer supports.
        add(bazel8, Step("The Storybooks with Bazel 8.5.0", lane: "Bazel 8.5.0", after: calm, in: at("bazel8"), minutes: 60,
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
            """))

        // --- The web's pictures: several Chromes, no Bazel.
        add(proof, Step("The web pictured, in Chrome", lane: "The web's pictures", after: ["The proof's web app"], in: linux, minutes: 25,
            "\(shoot) --platform web --apps \(apps) --review \(parts)/proof-part-web"))

        // --- Android 13 (Waydroid).
        let apk = "\(linux)/.ci/platforms"
        add(tests, Step("The web view and the wasm page, on Android 13", lane: "Android 13", after: ["Android's test apps"],
            in: at("android"), minutes: 20,
            "tools/ci/hosted_android_test.sh \(apk)/android-arm64-v8a/storybook.apk \(linux)/.ci/platform-tests/android"))
        add(tests, Step("The Storybook's tests, headful on Android 13", lane: "Android 13", in: at("android"), minutes: 30,
            "tools/ci/hosted_headful_test.sh android \(apk)/headful/storybook-arm64-v8a.apk \(linux)/.ci/platform-tests/android/headful"))
        add(proof, Step("Android pictured, on Android 13", lane: "Android 13", after: ["The proof's Android app"], in: linux, minutes: 30,
            "\(shoot) --platform android --apps \(apps) --review \(parts)/proof-part-android"))

        // --- macOS (juicebox): one boot, an iPhone each for two lanes, the Mac's screen, Bazel.
        // The second iPhone boots once the first is up, beside the builds, and draws once they are through: not up by then
        // is a failure of its own.
        let results = seen("linux", ".ci/platform-tests/apple"), pictures = seen("linux", parts), proofApps = seen("apple", apps)
        func booted(_ phone: Int) -> String {
            macOS(1200, #"bash -c '. tools/ci/hosted_simulator.sh; hosted_sim_start "isomer-\#(phone)" true && hosted_sim_end'"#, phone: phone)
        }
        let phones = tests || proof
        // What draws macOS's windows gives up by itself after 30 s without work, and a slow start takes longer (0: never).
        // Its logs go with the tests' files.
        add(mac, Step("macOS started", lane: "The first iPhone", in: at("mac"), minutes: 20, environment: ["MTLVK_IDLE_EXIT": "0"],
            """
            mkdir -p "\(linux)/.ci/platform-tests"
            for log in macos-mtlvk.log iokitd.err; do ln -sfn "/tmp/$log" "\(linux)/.ci/platform-tests/$log"; done
            umask 022; juicebox-ci up
            """))
        // A macOS that draws nothing says so there alone: every picture is black, and no test minds.
        add(phones, Step("An iPhone started", lane: "The first iPhone", in: at("mac"), minutes: 25,
            """
            \(booted(1))
            if grep -a "no Metal host" /tmp/iokitd.err; then echo "::error::macOS started without its GPU: nothing would be drawn"; exit 1; fi
            """))
        add(tests, Step("The tests that drive the iPhone's app, and those hosted in it", lane: "The first iPhone",
            after: quiet + ["The iPhone's and the Mac's test apps"], in: at("mac"), minutes: 60,
            macOS(3400, #"HEADFUL_APPLE_PARTS="ios hosted" tools/ci/hosted_headful_test.sh apple "#
                + "\(one("apple", ".ci/platforms/headful/*storybook_ios*.ipa")) \(one("apple", ".ci/platforms/headful/*storybook_macos*.zip")) \(results)/headful-ios", phone: 1)))
        // The Storybook's own test stories are among the proof's pictures, in the same app: opened here without a proof alone.
        add(tests, Step("The iPhone's test stories", lane: "The first iPhone", in: at("mac"), minutes: 50,
            macOS(2800, "HOSTED_APPLE_PLATFORMS=ios HOSTED_APPLE_APPS=\(proof ? "webview" : "storybook,webview") tools/ci/hosted_apple_test.sh "
                + "\(one("apple", ".ci/platforms/*storybook_ios*.ipa")) '' \(results)/ios \(one("apple", ".ci/platforms/*webview_ios*.ipa"))", phone: 1)))
        func share(_ part: String, as name: String, phone: Int) -> String {
            macOS(3000, "\(shoot) --platform ios --part \(part) --apps \(proofApps) --review \(seen("linux", ".ci/proof-ios/\(name)"))", phone: phone)
        }
        // The first iPhone has the tests too, a quarter of an hour: fewer stories, so that both end together.
        let first = tests ? "1/8" : "1/2", second = tests ? "2-8/8" : "2/2"
        add(proof, Step("The iPhone's pictures, \(first)", lane: "The first iPhone", after: ["The proof's iPhone and Mac apps"],
            in: at("mac"), minutes: 55, share(first, as: "first", phone: 1)))
        add(proof, Step("A second iPhone started", lane: "The second iPhone",
            after: ["An iPhone started"], in: at("mac"), minutes: 15, booted(2)))
        add(proof, Step("The iPhone's pictures, \(second)", lane: "The second iPhone", after: quiet + ["The proof's iPhone and Mac apps"],
            in: at("mac"), minutes: 55, share(second, as: "second", phone: 2)))
        add(proof, Step("The iPhone's pictures together, and against SwiftUI's", lane: "Apple, on Linux",
            after: ["The iPhone's pictures, \(first)", "The iPhone's pictures, \(second)"], in: at("apple"), minutes: 15,
            """
            bazel run --noshow_progress //tools/proof/pictures -- join \(linux)/\(parts)/proof-part-ios \(linux)/.ci/proof-ios/first \(linux)/.ci/proof-ios/second
            bazel run --noshow_progress //tools/proof/iphone_parity -- \(linux)/\(parts)/proof-part-ios/review-ios-storybook-isomer \
            --list "$PWD/tools/proof/iphone_parity/differences.txt" --log \(temporary)/parity-ios.txt
            """))

        add(tests, Step("The tests that drive the Mac's app", lane: "The Mac's screen",
            after: quiet + ["The iPhone's and the Mac's test apps"], in: at("mac"), minutes: 60,
            // What keeps the processors busy meanwhile, for a tap that isn't answered in its minute.
            """
            (while :; do date -u; grep -E "^(allocstall_normal|allocstall_movable|pgscan_direct|pgmajfault) " /proc/vmstat; top -b -n 1 | head -n 20; sleep 15; done) > "\(linux)/.ci/platform-tests/busy.txt" 2>&1 &
            trap 'kill %1 || true' EXIT

            """
            + macOS(3400, "HEADFUL_APPLE_PARTS=macos tools/ci/hosted_headful_test.sh apple "
                + "\(one("apple", ".ci/platforms/headful/*storybook_ios*.ipa")) \(one("apple", ".ci/platforms/headful/*storybook_macos*.zip")) \(results)/headful-macos")))
        add(tests && !proof, Step("The Mac's test stories", lane: "The Mac's screen", in: at("mac"), minutes: 30,
            macOS(1600, "HOSTED_APPLE_PLATFORMS=macos tools/ci/hosted_apple_test.sh '' \(one("apple", ".ci/platforms/*storybook_macos*.zip")) \(results)/macos")))
        add(proof, Step("The Mac's pictures", lane: "The Mac's screen", after: calm + ["The proof's iPhone and Mac apps"],
            in: at("mac"), minutes: 55,
            macOS(3000, "\(shoot) --platform macos --apps \(proofApps) --review \(pictures)/proof-part-macos")))

        // The apps' icon exactly as Xcode draws it on a Mac, which juicebox's emulated GPU does to a level or two: the
        // images kept in the repository, put in by build_tools' `icons`, which refuses any other difference
        // (examples/isomer/storybook/artwork/storybook_icon/README.md).
        func put(_ folder: String, _ more: String = "") -> String {
            "\(temporary)/icons put --icon \"${ICON:?}\" --catalog examples/isomer/storybook/assets/Assets.xcassets --actool \(temporary)/actool \(more)\(folder)/*"
        }
        func packed(_ folder: String, _ arguments: String) -> String {
            macOS(5400, "ISOMER_PLATFORMS=apple tools/ci/container_build.sh package \(folder) \(arguments)")
        }
        let applePackages = seen("linux", ".ci/apple-packages"), simulatorApp = seen("linux", ".ci/simulator")
        add(apple, Step("The published Apple apps, by Xcode", lane: "Bazel in macOS",
            after: ["macOS started", "The icons' tools"] + calm, in: at("mac"), minutes: 90,
            packed(applePackages, "--config=prod ${PUBLISHED_APPLE:?}") + "\n" + put(applePackages)))
        add(simulator, Step("The published iPhone app for the simulator", lane: "Bazel in macOS",
            after: ["macOS started", "The icons' tools"] + calm, in: at("mac"), minutes: 90,
            packed(simulatorApp, "--compilation_mode=opt --ios_multi_cpus=sim_arm64 //isomer/apple/storybook_ios_application:storybook_ios_sim_application")
                + "\n" + put(simulatorApp, #"--codesign "juicebox-ci run --root -- codesign" "#)))
        // Built beside the other builds: most of the time is Bazel's, reading the packages. Run, some open windows, in
        // front of the Mac's pictures: after them.
        add(tests, Step("The tests that need macOS, built", lane: "Bazel in macOS",
            after: ["macOS started"] + calm, in: at("mac"), minutes: 90, macOS(5400, "tools/ci/container_build.sh mac-built")))
        add(tests, Step("Every test that needs macOS", lane: "Bazel in macOS",
            after: ["macOS started"] + after((proof, "The Mac's pictures"), (!proof, "The Mac's test stories")), in: at("mac"), minutes: 90,
            macOS(5400, "tools/ci/container_build.sh mac")))

        // Which pictures show nothing is known only once all are there.
        add(proof, Step("Something drawn in every picture", lane: "Apple, on Linux",
            after: ["The web pictured, in Chrome", "Android pictured, on Android 13", "The Mac's pictures"], in: at("apple"), minutes: 10,
            "bazel run --noshow_progress //tools/proof/pictures -- drawn "
                + ["ios", "macos", "android", "web"].map { "\(linux)/\(parts)/proof-part-\($0)" }.joined(separator: " ")))
        return steps
    }

    /// Makes the checkouts from the job's own, its stamped files and Bazel's
    /// settings too, and leaves what each lane's Bazel may use in them.
    public var checkoutScript: String {
        var lines = ["""
            set -euo pipefail
            head="$(git rev-parse HEAD)"
            git diff --binary HEAD > "\(temporary)/stamped.patch"
            limits() { printf 'build --jobs=%s --local_resources=cpu=%s --local_resources=memory=%s\\n' "$1" "$1" "$2"; }
            """]
        for name in checkouts where name != "linux" {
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
        for (name, jobs, gigabytes) in Self.bazels where checkouts.contains(name) {
            lines.append("for module in . examples; do limits \(jobs) \(gigabytes * 1000) >> \"\(at(name))/$module/.bazelrc.user\"; done")
        }
        // A Bazel server keeps the priority it was started with, and so does all it runs: the job's own, started by an
        // earlier step, would build above macOS. Each lane starts its own.
        lines.append("for module in . examples; do (cd \"$module\" && bazel shutdown); done")
        return lines.joined(separator: "\n") + "\n"
    }
}
