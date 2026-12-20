// Each framework's optimized release build of each app, made the way the
// framework's own docs say to ship one (benchmarks/README.md): Isomer's with
// Bazel in this module, the others with their own tools in their projects
// (<app>/<framework>/). Answers the APK, or the iPhone's .ipa unsigned:
// CI's `bench-sign` job signs the iPhone's builds with the team's
// development profile (build_tools' `sign apple`), as no build machine of
// an agent's holds the team's keys.

import Foundation

struct Builder {
    /// This module's directory (BUILD_WORKSPACE_DIRECTORY under `bazel run`).
    let root: String

    /// The app's project: `<app>/<framework>/`, but Valdi's two apps are one
    /// workspace of their own (`valdi/`).
    func project(_ subject: Subject) -> String {
        subject.framework == .valdi ? "\(root)/valdi" : "\(root)/\(subject.app.rawValue)/\(subject.framework.rawValue)"
    }

    func build(_ subject: Subject, for platform: Platform) throws -> String {
        log("building \(subject.label) for \(platform.rawValue)")
        let directory = project(subject)
        try copyDatabase(subject)
        if subject.framework == .valdi { try copyBenchHost(into: directory) }
        switch (subject.framework, platform) {
        case (.directMetal, .ios), (.metalRenderer, .ios):
            return try bazelOutput("//tap_counter/isomer:tap_counter_\(subject.framework.rawValue)_ios",
                                   flags: ["-c", "opt", "--config=ci_device"], suffix: ".ipa")
        case (.metalRenderer, .android):
            return try bazelOutput("//tap_counter/isomer:tap_counter_metal_renderer_android_apk",
                                   flags: ["--config=android_release", "-c", "opt"], suffix: ".apk")
        case (.directMetal, .android):
            throw CommandFailed(command: subject.label, status: 1, output: "Requires the iOS tap counter")
        case (.isomer, .android):
            return try bazelOutput("//\(subject.app.rawValue)/isomer:\(subject.app.rawValue)_android_apk",
                                   flags: ["--config=android_release", "-c", "opt"], suffix: ".apk")
        case (.isomer, .ios):
            // Ad hoc with a placeholder profile (tools/ci_device), for CI to sign.
            return try bazelOutput("//\(subject.app.rawValue)/isomer:\(subject.app.rawValue)_ios",
                                   flags: ["-c", "opt", "--config=ci_device"], suffix: ".ipa")
        case (.flutter, .android):
            try run(["flutter", "build", "apk", "--release", "--split-per-abi", "--target-platform", "android-arm64"], in: directory, quiet: false)
            return "\(directory)/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk"
        case (.flutter, .ios):
            // The bench host is a pod (ios/Podfile): Flutter installs pods
            // only for an app with plugins, so they're installed first.
            try run(["flutter", "pub", "get"], in: directory, quiet: false)
            // The Podfile's post-install hook needs the engine's iOS
            // artifacts, which a fresh Flutter SDK hasn't downloaded yet.
            try run(["flutter", "precache", "--ios"], in: directory, quiet: false)
            try run(["pod", "install"], in: "\(directory)/ios", quiet: false)
            try run(["flutter", "build", "ios", "--release", "--no-codesign"], in: directory, quiet: false)
            return try ipa(of: "\(directory)/build/ios/iphoneos/Runner.app", named: subject)
        case (.reactNative, .android):
            try run(["npm", "ci"], in: directory, quiet: false)
            try run(["./gradlew", "assembleRelease", "-PreactNativeArchitectures=arm64-v8a"], in: "\(directory)/android", quiet: false)
            return "\(directory)/android/app/build/outputs/apk/release/app-release.apk"
        case (.reactNative, .ios):
            try run(["npm", "ci"], in: directory, quiet: false)
            try run(["pod", "install"], in: "\(directory)/ios", quiet: false)
            return try ipa(of: try xcodeBuild(workspace: try only(in: "\(directory)/ios", suffix: ".xcworkspace"), in: directory), named: subject)
        case (.kotlinMultiplatform, .android):
            try run(["./gradlew", ":androidApp:assembleRelease"], in: directory, quiet: false)
            return "\(directory)/androidApp/build/outputs/apk/release/androidApp-release.apk"
        case (.kotlinMultiplatform, .ios):
            if let sdk = ProcessInfo.processInfo.environment["ANDROID_HOME"] {
                try Data("sdk.dir=\(sdk)\n".utf8).write(to: URL(fileURLWithPath: "\(directory)/local.properties"))
            }
            try run(["xcodegen", "generate", "--spec", "\(directory)/iosApp/project.yml"], in: "\(directory)/iosApp", quiet: false)
            return try ipa(of: try xcodeBuild(project: try only(in: "\(directory)/iosApp", suffix: ".xcodeproj"), in: directory), named: subject)
        case (.valdi, .android):
            // Valdi's CLI's flags for an arm64 phone (its constants.ts).
            return try bazelOutput("//apps/\(subject.app.rawValue):\(subject.app.rawValue)_android",
                                   flags: ["-c", "opt", "--copt=-DANDROID_WITH_JNI", "--repo_env=VALDI_PLATFORM_DEPENDENCIES=android",
                                           "--define", "client_repo_arm64=true", "--android_platforms=@snap_platforms//os:android_arm64"],
                                   suffix: ".apk", in: directory)
        case (.valdi, .ios):
            // Ad hoc with a placeholder profile (valdi/tools), for CI to sign.
            return try bazelOutput("//apps/\(subject.app.rawValue):\(subject.app.rawValue)_ios",
                                   flags: ["-c", "opt", "--ios_multi_cpus=arm64", "--ios_signing_cert_name=-"],
                                   suffix: ".ipa", in: directory)
        }
    }

    /// The canned database where each framework's project bundles it from
    /// (copies, gitignored: Gradle and Flutter take assets from inside the
    /// project). Isomer's apps take it by its label.
    private func copyDatabase(_ subject: Subject) throws {
        guard subject.app == .contacts else { return }
        let database = "\(root)/contacts/data/contacts.sqlite"
        let directory = project(subject)
        let places: [String] = switch subject.framework {
        case .flutter: ["\(directory)/assets/contacts.sqlite"]
        // (On iOS the BenchHost pod's ContactsData subspec bundles it.)
        case .reactNative: ["\(directory)/android/app/src/main/assets/custom/contacts.sqlite"]
        case .valdi: ["\(directory)/data/contacts.sqlite"]
        // (On iOS its Xcode project takes contacts/data's by path.)
        case .kotlinMultiplatform: ["\(directory)/androidApp/src/main/assets/contacts.sqlite"]
        case .isomer, .directMetal, .metalRenderer: []
        }
        for place in places {
            try? FileManager.default.createDirectory(
                atPath: (place as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(atPath: place)
            try FileManager.default.copyItem(atPath: database, toPath: place)
        }
    }

    /// The bench host's two files, copied into Valdi's workspace (gitignored):
    /// a workspace of its own, it can't take them by label from this one.
    private func copyBenchHost(into directory: String) throws {
        for (file, place) in [("host/android/BenchHost.kt", "android"), ("host/ios/BenchHost.swift", "ios")] {
            let destination = "\(directory)/modules/bench_native/\(place)/\((file as NSString).lastPathComponent)"
            try? FileManager.default.removeItem(atPath: destination)
            try FileManager.default.copyItem(atPath: "\(root)/\(file)", toPath: destination)
        }
    }

    /// A Bazel target's output with `suffix`, built with `flags` in `workspace` (this module's by default).
    func bazelOutput(_ target: String, flags: [String], suffix: String, in workspace: String? = nil) throws -> String {
        let workspace = workspace ?? root
        // Its own Bazel (its .bazelversion; Valdi's workspace pins an 8.x),
        // through bazelisk (useBazeliskForBazel).
        let version = (try? String(contentsOfFile: "\(workspace)/.bazelversion", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let environment = version.map { ["USE_BAZEL_VERSION": $0] } ?? [:]
        try run(["bazel", "build"] + flags + [target], in: workspace, environment: environment, quiet: false)
        let files = try run(["bazel", "cquery", "--output=files"] + flags + [target], in: workspace, environment: environment)
        guard let file = files.split(separator: "\n").map(String.init)
            .first(where: { $0.hasSuffix(suffix) && !$0.contains("unsigned") }) else {
            throw CommandFailed(command: "cquery \(target)", status: 1, output: files)
        }
        // cquery's paths are the execution root's (bazel-out/…).
        // (`run` answers standard error too: Bazel's INFO lines around it.)
        let info = try run(["bazel", "info", "execution_root"] + flags, in: workspace, environment: environment)
        guard let root = info.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }).last(where: { $0.hasPrefix("/") }) else {
            throw CommandFailed(command: "bazel info execution_root", status: 1, output: info)
        }
        return file.hasPrefix("/") ? file : "\(root)/\(file)"
    }

    /// A Mac readied for the iPhone's builds (a fresh Xcode VM, say): the
    /// frameworks' tools installed where they're missing (Homebrew's node,
    /// CocoaPods, XcodeGen and JDK 21; Flutter's stable SDK; the Android
    /// SDK, whose platform Kotlin Multiplatform's Gradle configures even for
    /// the iPhone), and the environment the builds run in set.
    static func prepareMac() throws {
        let home = NSHomeDirectory()
        let tools = ["node", "cocoapods", "xcodegen", "openjdk@21"]
        try run(["brew", "install", "-q"] + tools, environment: ["HOMEBREW_NO_AUTO_UPDATE": "1"], quiet: false)
        let brew = try run(["brew", "--prefix", "openjdk@21"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let javaHome = "\(brew)/libexec/openjdk.jdk/Contents/Home"
        let flutter = "\(home)/flutter"
        if !FileManager.default.fileExists(atPath: "\(flutter)/bin/flutter") {
            try run(["git", "clone", "-q", "--depth", "1", "-b", "stable", "https://github.com/flutter/flutter.git", flutter], quiet: false)
        }
        let android = "\(home)/android-sdk"
        if !FileManager.default.fileExists(atPath: "\(android)/platforms/android-37.2") {
            let tools = "\(android)/cmdline-tools"
            try FileManager.default.createDirectory(atPath: tools, withIntermediateDirectories: true)
            try run(["curl", "-sfL", "-o", "\(tools)/tools.zip",
                     "https://dl.google.com/android/repository/commandlinetools-mac-13114758_latest.zip"])
            try run(["unzip", "-q", "-o", "tools.zip"], in: tools)
            try? FileManager.default.removeItem(atPath: "\(tools)/latest")
            try FileManager.default.moveItem(atPath: "\(tools)/cmdline-tools", toPath: "\(tools)/latest")
            let sdkmanager = "\(tools)/latest/bin/sdkmanager"
            try run(["sh", "-c", "yes | \"$0\" --licenses > /dev/null", sdkmanager], environment: ["JAVA_HOME": javaHome])
            try run([sdkmanager, "platforms;android-37.2", "build-tools;36.0.0"], environment: ["JAVA_HOME": javaHome], quiet: false)
        }
        setenv("JAVA_HOME", javaHome, 1)
        setenv("ANDROID_HOME", android, 1)
        setenv("PATH", "\(flutter)/bin:\(javaHome)/bin:" + (ProcessInfo.processInfo.environment["PATH"] ?? ""), 1)
    }

    /// An Xcode workspace's (or project's) app built for Release for an
    /// iPhone, not signed. Answers the .app.
    private func xcodeBuild(workspace: String? = nil, project: String? = nil, in directory: String) throws -> String {
        guard let container = workspace ?? project else { throw CommandFailed(command: "xcodeBuild", status: 1, output: "no project") }
        let scheme = URL(fileURLWithPath: container).deletingPathExtension().lastPathComponent
        let derived = "\(directory)/build/device"
        try run(["xcodebuild", "build", workspace != nil ? "-workspace" : "-project", container, "-scheme", scheme,
                 "-configuration", "Release", "-sdk", "iphoneos", "-destination", "generic/platform=iOS",
                 "-derivedDataPath", derived, "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "CODE_SIGN_IDENTITY="],
                in: directory, quiet: false)
        return try only(in: "\(derived)/Build/Products/Release-iphoneos", suffix: ".app")
    }

    /// An .app as an .ipa (Payload/<app>), as `sign apple` takes it.
    func ipa(of app: String, named subject: Subject) throws -> String {
        let work = "\(root)/.ci/ipa/\(subject.framework.idPart)-\(subject.app.idPart)"
        try? FileManager.default.removeItem(atPath: work)
        try FileManager.default.createDirectory(atPath: "\(work)/Payload", withIntermediateDirectories: true)
        try run(["cp", "-R", app, "\(work)/Payload/"])
        let out = "\(work).ipa"
        try? FileManager.default.removeItem(atPath: out)
        try run(["zip", "-qry", out, "Payload"], in: work)
        return out
    }

    private func only(in directory: String, suffix: String, recursive: Bool = false) throws -> String {
        let manager = FileManager.default
        let names = recursive
            ? (manager.enumerator(atPath: directory)?.compactMap { $0 as? String } ?? [])
            : ((try? manager.contentsOfDirectory(atPath: directory)) ?? [])
        guard let name = names.filter({ $0.hasSuffix(suffix) }).sorted().first else {
            throw CommandFailed(command: "find \(suffix) in \(directory)", status: 1, output: names.joined(separator: "\n"))
        }
        return "\(directory)/\(name)"
    }
}

/// A file's size in bytes.
func fileSize(_ path: String) -> Int? {
    (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue
}

/// A file's size gzip -9'd.
func compressedSize(_ path: String) -> Int? {
    let output = try? run(["sh", "-c", "gzip -9 -c \"$0\" | wc -c", path])
    return output.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
}
