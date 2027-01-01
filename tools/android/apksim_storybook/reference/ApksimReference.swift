// The Android pictures a pull request or a release compares with, for the CI
// step before apksim_storybook. That step builds it without the job's token
// and then runs it with the token, from the checkout's examples:
//
//   env -u GH_TOKEN bazel run --script_path=<file> @isomer//tools/android/apksim_storybook/reference
//   <file>
//
// A pull request compares with its base commit's pictures, a release with its
// own commit's: those a release run saved in the Actions cache for the commit
// (.ci/apksim-main, when CACHE_HIT is true), or else those the pull request
// merged as that commit kept of the same tree (Reference.swift says which
// count). Neither may be left: then kept is false, and the job's next step
// makes them in .ci/apksim-main from the commit itself. Pictures that are
// there and aren't what they are said to be fail this instead. A pull
// request's files go to a new folder of the runner's, never the checkout.
//
// It reads GitHub's own variables, BASE (the commit compared with), CACHE_HIT
// and GH_TOKEN (for gh). It writes a pull request's own list of changes to
// $RUNNER_TEMP/expected-changes.txt, empty when it has none, and five
// outputs: folder (the pictures), marker (what their commit.txt says), kept
// (whether they are there already), tree (this checkout's, for the
// pictures the pull request keeps) and bazel8 (for a release: whether it has to
// build the Storybooks with the oldest Bazel isomer supports, as no pull
// request's run is known to have passed them for this very tree).

import Foundation
import StorybookPictures

let listPath = "tools/android/apksim_storybook/expected-changes.txt"
let storybookPath = "examples/isomer/storybook"
/// In the name of the `pr` job's step that has passed when they have
/// (.github/workflows/build.yml; its lanes are tools/ci/lanes').
let bazel8Step = "The Storybooks with Bazel 8.5.0"

/// A program's output, as it is; its errors go where this one's do.
func output(_ arguments: [String], into file: FileHandle? = nil) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = file ?? pipe
    try process.run()
    let data = file == nil ? pipe.fileHandleForReading.readDataToEndOfFile() : Data()
    process.waitUntilExit()
    try require(process.terminationReason == .exit && process.terminationStatus == 0,
                "\(arguments.prefix(3).joined(separator: " ")) failed (\(process.terminationStatus))")
    return data
}

func text(_ data: Data) -> String {
    String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

struct Checkout {
    let root: String

    func git(_ arguments: String...) throws -> Data { try output(["git", "-C", root] + arguments) }

    /// The base's own Storybook's stories, which may be others than the
    /// checkout's.
    func stories(at commit: String, in temporary: URL) throws -> Set<String> {
        let folder = temporary.appendingPathComponent("storybook-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("stories"), withIntermediateDirectories: true)
        let files = text(try git("ls-tree", "--name-only", commit, "--", storybookPath + "/stories/")).split(separator: "\n").map(String.init)
        for file in [storybookPath + "/Story.swift"] + files.filter({ $0.hasSuffix(".swift") }) {
            try git("show", "\(commit):\(file)").write(to: folder.appendingPathComponent(String(file.dropFirst(storybookPath.count + 1))))
        }
        return Set(try StorybookPictures.stories(in: folder.path))
    }
}

func resolve() throws {
    let environment = ProcessInfo.processInfo.environment
    func variable(_ name: String) throws -> String {
        guard let value = environment[name], !value.isEmpty else { throw Refusal("\(name) isn't set") }
        return value
    }
    let base = try variable("BASE"), head = try variable("GITHUB_SHA")
    let temporary = URL(fileURLWithPath: try variable("RUNNER_TEMP"))
    let started = environment["BUILD_WORKING_DIRECTORY"] ?? FileManager.default.currentDirectoryPath
    let checkout = Checkout(root: text(try output(["git", "-C", started, "rev-parse", "--show-toplevel"])))
    func commit(_ name: String) throws -> String { text(try checkout.git("rev-parse", "--verify", name)) }

    var added: Set<String> = []
    if try variable("GITHUB_EVENT_NAME") == "pull_request" {
        try require(try commit(head + "^1") == base, "PR base changed")
        let list = try ownList(base: text(checkout.git("ls-tree", base, "--", listPath)), head: text(checkout.git("ls-tree", head, "--", listPath))) {
            try checkout.git("cat-file", "blob", $0)
        }
        try list.write(to: temporary.appendingPathComponent("expected-changes.txt"))
        added = Set(try expectedChanges(String(decoding: list, as: UTF8.self)).filter { $0.kind == .new }.map(\.story))
    } else {
        try require(base == head, "release must compare its own commit")
    }

    let tree = try commit(base + "^{tree}")
    let repository = "repos/" + (try variable("GITHUB_REPOSITORY")) + "/"
    guard let id = Int(try variable("GITHUB_REPOSITORY_ID")) else { throw Refusal("GITHUB_REPOSITORY_ID is no number") }
    let gitHub = GitHub(id: id) { try output(["gh", "api", repository + $0]) }
    // Not known, for whatever reason: built again.
    let isBazel8Passed = (try? gitHub.passed(step: bazel8Step, tree: tree, mergedAs: base)) ?? false
    // The commit's own, from the cache or made by the next step.
    var folder = checkout.root + "/.ci/apksim-main", marker = base, isKept = true
    if environment["CACHE_HIT"] == "true" {
        let saved = text(try Data(contentsOf: URL(fileURLWithPath: folder + "/commit.txt")))
        try require(saved == base, "wrong main commit")
        print("main's pictures of \(base)")
    } else {
        if let artifact = try gitHub.pictures(of: tree, mergedAs: base) {
            try require((1...largestArchive).contains(artifact.size_in_bytes), "bad artifact size")
            let kept = temporary.appendingPathComponent("apksim-reference-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: false)
            let zip = kept.appendingPathExtension("zip")
            defer { try? FileManager.default.removeItem(at: zip) }
            try require(FileManager.default.createFile(atPath: zip.path, contents: nil), "no file at \(zip.path)")
            let handle = try FileHandle(forWritingTo: zip)
            _ = try output(["gh", "api", repository + "actions/artifacts/\(artifact.id)/zip"], into: handle)
            try handle.close()
            let archive = try Data(contentsOf: zip)
            try require(archive.count == artifact.size_in_bytes, "wrong download size")
            let checksum = text(try output(["sha256sum", zip.path])).prefix(64)
            try require(artifact.digest == "sha256:" + checksum, "artifact digest mismatch")
            for file in try pictureFiles(in: Archive(archive), tree: tree, stories: checkout.stories(at: base, in: temporary), added: added) {
                try Data(file.contents).write(to: kept.appendingPathComponent(file.name))
            }
            folder = kept.path
            marker = tree
            print("Comparison only, PR run \(artifact.workflow_run?.id ?? 0) tree \(tree)")
        } else {
            isKept = false
            print("No pictures of \(base) are kept: made here, from that commit")
        }
    }

    let outputs = try FileHandle(forWritingTo: URL(fileURLWithPath: try variable("GITHUB_OUTPUT")))
    try outputs.seekToEnd()
    try outputs.write(contentsOf: Data("folder=\(folder)\nmarker=\(marker)\nkept=\(isKept)\ntree=\(commit(head + "^{tree}"))\nbazel8=\(!isBazel8Passed)\n".utf8))
    try outputs.close()
}

@main
enum ApksimReference {
    static func main() {
        do {
            try resolve()
        } catch {
            let base = ProcessInfo.processInfo.environment["BASE"] ?? "the base"
            print("::error::NOT COMPARED. No verified pictures for \(base). The log says which check they failed.")
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }
}
