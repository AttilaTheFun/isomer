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
        case .isomer: []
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
        try run(["bazel", "build"] + flags + [target], in: workspace, quiet: false)
        let files = try run(["bazel", "cquery", "--output=files"] + flags + [target], in: workspace)
        guard let file = files.split(separator: "\n").map(String.init)
            .first(where: { $0.hasSuffix(suffix) && !$0.contains("unsigned") }) else {
            throw CommandFailed(command: "cquery \(target)", status: 1, output: files)
        }
        // cquery's paths are the execution root's (bazel-out/…).
        let root = try run(["bazel", "info", "execution_root"] + flags, in: workspace)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return file.hasPrefix("/") ? file : "\(root)/\(file)"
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
