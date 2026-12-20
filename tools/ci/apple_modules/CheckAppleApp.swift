import AppleModuleChecks
import Foundation

@main
struct CheckAppleApp {
    static func main() {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args.first == "--examples" {
                try applications(options: Array(args.dropFirst()))
                return
            }
            guard args.count >= 4 else {
                throw CheckFailure("usage: check-apple-app HOST ENTRY_OR_DASH AQUERY_JSON DEFINED_SYMBOLS [FEATURE_MODULE ...]")
            }
            let check = checker(host: args[0], entry: args[1], libraries: Array(args.dropFirst(4)))
            let data = try Data(contentsOf: URL(fileURLWithPath: args[2]))
            try check.check(JSONDecoder().decode(ActionGraph.self, from: data))
            try check.checkDefinitions(String(contentsOfFile: args[3], encoding: .utf8))
            print("Verified Apple module graph and linked definitions for \(check.host)")
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }

    static func checker(host: String, entry: String, libraries: [String]) -> AppleModuleCheck {
        var features = Set(libraries)
        if entry != "-" { features.insert(entry) }
        return AppleModuleCheck(features: features, host: host, entry: entry == "-" ? nil : entry)
    }

    // CI runs this in examples/ after the single-architecture build. Inspect
    // each app independently so two independent apps can share a module.
    static func applications(options: [String]) throws {
        // Bazel starts the tool in runfiles. Query the workspace it was called from.
        if let path = ProcessInfo.processInfo.environment["BUILD_WORKING_DIRECTORY"],
           !FileManager.default.changeCurrentDirectoryPath(path) {
            throw CheckFailure("Cannot enter " + path)
        }
        let root = String(decoding: try run(["bazel", "info"] + options + ["execution_root"]), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard root.hasPrefix("/") else { throw CheckFailure("Missing Bazel execution root") }
        // These are the host swift_library module names (including the two
        // generated from package and target names). Update the row when a
        // host is renamed so its SwiftCompile action can still be identified.
        // Keep this table in sync with the link downloads in tools/ci/container_build.sh.
        typealias App = (target: String, host: String, entry: String, libraries: [String])
        let ios: App = ("storybook_ios_application:storybook_ios_sim_application",
                        "isomer_apple_storybook_ios_application_storybook_ios_application_lib",
                        "StorybookMetalFeature", ["MetalStorybook"])
        // The driver build uses the same target and download pattern in a
        // separate configuration. Require the driver in that graph.
        let headful = options.contains("--@isomer//drive:headful")
        let apps: [App] = headful ? [ios] : [
            ("driver_probe_macos_application:driver_probe_macos_application",
             "DriverProbeMac", "-", []),
            ("storybook_macos_application:storybook_macos_application",
             "isomer_apple_storybook_macos_application_storybook_macos_application_lib",
             "StorybookMetalFeature", ["MetalStorybook"]),
            ios,
            ("storybook_isomer_ios_application:storybook_isomer_ios_application",
             "StorybookIsomerApp", "StorybookIsomer", ["MetalStorybook"]),
        ]
        for app in apps {
            let label = "//isomer/apple/" + app.target
            let check = checker(host: app.host, entry: app.entry, libraries: app.libraries)
            let query = "mnemonic(\"SwiftCompile\", deps(\(label))) + mnemonic(\"ObjcLink\", \(label))"
            let data = try run(["bazel", "aquery"] + options + ["--output=jsonproto", "--include_artifacts=false", query])
            let graph = try JSONDecoder().decode(ActionGraph.self, from: data)
            try check.check(graph, requireDriver: headful)
            let binary = root + "/" + (try graph.linkOutput(label))
            #if os(macOS)
            let command = ["xcrun", "nm", "-Uj", binary]
            #else
            // The same rules_applecross toolchain as examples/.bazelrc.
            let toolchain = root + "/external/rules_applecross++apple_cross_toolchain+apple_cross_toolchain/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain"
            let command = [toolchain + "/usr/bin/llvm-nm", "--defined-only", "-j", binary]
            #endif
            try check.checkDefinitions(String(decoding: run(command), as: UTF8.self))
            let variant = headful ? " (headful)" : ""
            print("Verified \(label)\(variant) module graph and linked definitions")
        }
    }

    static func run(_ arguments: [String]) throws -> Data {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        task.arguments = arguments
        let output = Pipe()
        task.standardOutput = output
        try task.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationReason == .exit, task.terminationStatus == 0 else {
            throw CheckFailure("Failed (\(task.terminationStatus)): \(arguments.joined(separator: " "))")
        }
        return data
    }
}
