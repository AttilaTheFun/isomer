import CZlib
import Foundation
import Testing

private let tree = String(repeating: "7", count: 40)
private let base = String(repeating: "b", count: 40)
private let head = String(repeating: "c", count: 40)

/// GitHub's answers for one pull request merged as `base`, with the pictures
/// it kept; a test changes one thing in them.
private struct Answers {
    var artifact: [String: Any] = [
        "id": 5, "name": "apksim-tree-" + tree, "expired": false, "size_in_bytes": 100, "digest": "sha256:00", "created_at": "2026-12-30T10:30:00Z",
        "workflow_run": ["id": 9, "repository_id": 1, "head_repository_id": 1, "head_sha": head],
    ]
    var merged: [String: Any] = [
        "merged_at": "2026-12-30T11:00:00Z", "merge_commit_sha": base,
        "head": ["ref": "change", "sha": head, "repo": ["id": 1]], "base": ["ref": "main", "sha": base, "repo": ["id": 1]],
    ]
    var run: [String: Any] = [
        "event": "pull_request", "path": ".github/workflows/build.yml", "conclusion": "success", "head_sha": head,
        "repository": ["id": 1], "head_repository": ["id": 1],
    ]
    var job: [String: Any] = [
        "name": "pr", "conclusion": "success", "started_at": "2026-12-30T10:00:00Z", "completed_at": "2026-12-30T10:31:00Z",
    ]
    var headTree = tree

    func artifact(earlier: [[String: Any]] = []) throws -> Artifact? {
        try gitHub(earlier: earlier).pictures(of: tree, mergedAs: base)
    }

    func gitHub(earlier: [[String: Any]] = []) -> GitHub {
        GitHub(id: 1) { path in
            let answer: Any
            switch path {
            case "actions/artifacts?name=apksim-tree-\(tree)&per_page=100": answer = ["artifacts": earlier + [artifact]]
            case "commits/\(base)/pulls": answer = [merged]
            case "actions/runs/9": answer = run
            case "actions/runs/9/jobs?filter=latest&per_page=100": answer = ["jobs": [["name": "main", "conclusion": "skipped"], job]]
            case "git/commits/\(head)": answer = ["tree": ["sha": headTree]]
            default: throw Refusal("not asked for: " + path)
            }
            return try JSONSerialization.data(withJSONObject: answer)
        }
    }
}

@Suite struct ArtifactTests {
    @Test func theMergedPullRequestsPicturesAreFound() throws {
        #expect(try Answers().artifact()?.id == 5)
        // An expired one of the same name before it doesn't hide it.
        var old = Answers().artifact
        old["id"] = 4
        old["expired"] = true
        #expect(try Answers().artifact(earlier: [old])?.id == 5)
    }

    /// A release runs its Bazel 8 step again unless this tree's passed it.
    @Test func aStepIsPassedOnlyIfThisTreesRunPassedIt() throws {
        func passed(_ steps: Any?, _ change: (inout Answers) -> Void = { _ in }) throws -> Bool {
            var answers = Answers()
            answers.job["steps"] = steps
            change(&answers)
            return try answers.gitHub().passed(step: "Bazel 8", tree: tree, mergedAs: base)
        }
        let steps = [["name": "Before", "conclusion": "success"], ["name": "Bazel 8", "conclusion": "success"]]
        #expect(try passed(steps))
        #expect(try passed([["name": "Every check: Bazel 8 too", "conclusion": "success"]]))
        #expect(try !passed(nil))
        #expect(try !passed([steps[0]]))
        #expect(try !passed([["name": "Bazel 8", "conclusion": "skipped"]]))
        #expect(try !passed([["name": "Bazel 8", "conclusion": NSNull()]]))
        #expect(try !passed(steps) { $0.headTree = base })
        #expect(try !passed(steps) { $0.run["conclusion"] = "failure" })
    }

    fileprivate static let refused: [(String, @Sendable (inout Answers) -> Void)] = [
        ("expired", { $0.artifact["expired"] = true }),
        ("another name", { $0.artifact["name"] = "apksim-tree-0" }),
        ("no run", { $0.artifact["workflow_run"] = NSNull() }),
        ("another repository's artifact", { $0.artifact["workflow_run"] = ["id": 9, "repository_id": 2, "head_repository_id": 1, "head_sha": head] }),
        ("a fork's artifact", { $0.artifact["workflow_run"] = ["id": 9, "repository_id": 1, "head_repository_id": 2, "head_sha": head] }),
        ("another head's artifact", { $0.artifact["workflow_run"] = ["id": 9, "repository_id": 1, "head_repository_id": 1, "head_sha": base] }),
        ("not merged", { $0.merged["merged_at"] = NSNull() }),
        ("merged as another commit", { $0.merged["merge_commit_sha"] = head }),
        ("merged elsewhere", { $0.merged["base"] = ["ref": "release-1", "sha": base, "repo": ["id": 1]] }),
        ("merged into another repository", { $0.merged["base"] = ["ref": "main", "sha": base, "repo": ["id": 2]] }),
        ("from a fork", { $0.merged["head"] = ["ref": "change", "sha": head, "repo": ["id": 2]] }),
        ("from a deleted fork", { $0.merged["head"] = ["ref": "change", "sha": head, "repo": NSNull()] }),
        ("another event", { $0.run["event"] = "workflow_dispatch" }),
        ("another workflow", { $0.run["path"] = ".github/workflows/other.yml" }),
        ("a failed run", { $0.run["conclusion"] = "failure" }),
        ("a run going on", { $0.run["conclusion"] = NSNull() }),
        ("a run of another head", { $0.run["head_sha"] = base }),
        ("a run of another repository", { $0.run["repository"] = ["id": 2] }),
        ("a run of a fork", { $0.run["head_repository"] = ["id": 2] }),
        ("a run of no repository", { $0.run["head_repository"] = NSNull() }),
        ("pr skipped", { $0.job["conclusion"] = "skipped" }),
        ("another job", { $0.job["name"] = "release" }),
        ("kept by an earlier attempt", { $0.job["started_at"] = "2026-12-30T10:30:01Z" }),
        ("kept after the job", { $0.job["completed_at"] = "2026-12-30T10:29:59Z" }),
        ("a job going on", { $0.job["completed_at"] = NSNull() }),
        ("a head of another tree", { $0.headTree = head }),
    ]

    @Test(arguments: refused.map(\.0)) func nothingElseCounts(_ name: String) throws {
        var answers = Answers()
        Self.refused.first { $0.0 == name }!.1(&answers)
        #expect(try answers.artifact() == nil)
    }

    @Test func anAnswerThatCannotBeReadIsAnError() {
        #expect(throws: (any Error).self) { try GitHub(id: 1) { _ in Data("{}".utf8) }.pictures(of: tree, mergedAs: base) }
        #expect(throws: Refusal("no net")) { try GitHub(id: 1) { _ in throw Refusal("no net") }.pictures(of: tree, mergedAs: base) }
    }
}

/// A file for a zip, and what a test makes its entry say.
private struct File {
    var name: String
    var contents: [UInt8]
    var mode: UInt32 = 0o100644
    var packed = true
    var size: Int?
}

private func bytes(_ value: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(value >> (8 * $0) & 0xFF) } }

private func deflated(_ contents: [UInt8]) -> [UInt8] {
    // zlib's own form, without its two bytes before and four after.
    var length = compressBound(uLong(contents.count))
    var out = [UInt8](repeating: 0, count: Int(length))
    #expect(compress(&out, &length, contents, uLong(contents.count)) == Z_OK)
    return Array(out[2..<(Int(length) - 4)])
}

private func zipped(_ files: [File]) -> [UInt8] {
    var body: [UInt8] = [], directory: [UInt8] = []
    for file in files {
        let packed = file.packed ? deflated(file.contents) : file.contents
        let sums = bytes(Int(crc32(0, file.contents, uInt(file.contents.count))), 4) + bytes(packed.count, 4) + bytes(file.size ?? file.contents.count, 4)
        let name = Array(file.name.utf8), offset = body.count
        // As GitHub's are written: sums of 0 here, the directory's count.
        body += bytes(0x0403_4B50, 4) + bytes(20, 2) + bytes(8, 2) + bytes(file.packed ? 8 : 0, 2) + bytes(0, 4) + bytes(0, 12) + bytes(name.count, 2) + bytes(0, 2) + name + packed
        directory += bytes(0x0201_4B50, 4) + bytes(0x0314, 2) + bytes(20, 2) + bytes(8, 2) + bytes(file.packed ? 8 : 0, 2) + bytes(0, 4)
        directory += sums + bytes(name.count, 2) + bytes(0, 8) + bytes(Int(file.mode) << 16, 4) + bytes(offset, 4) + name
    }
    let end = bytes(0x0605_4B50, 4) + bytes(0, 4) + bytes(files.count, 2) + bytes(files.count, 2) + bytes(directory.count, 4) + bytes(body.count, 4) + bytes(0, 2)
    return body + directory + end
}

private func picture(_ seed: UInt8, width: UInt8 = 0x36, count: Int = 30_000) -> [UInt8] {
    // As good as random, as a picture's bytes are: packed, no smaller.
    var state = UInt32(seed)
    return [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 0x03, width, 0, 0, 0x06, 0xF6]
        + (24..<count).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return UInt8(state >> 24)
        }
}

@Suite struct PictureFilesTests {
    let stories: Set<String> = ["a.one", "b.spin"]
    private var files: [File] {
        [File(name: "android-a.one.png", contents: picture(1)), File(name: "android-b.spin.png", contents: picture(2), packed: false),
         File(name: "commit.txt", contents: Array((tree + "\n").utf8)), File(name: "unsettled.txt", contents: Array("b.spin\n".utf8))]
    }

    private func read(_ files: [File]) throws -> [String: [UInt8]] {
        Dictionary(uniqueKeysWithValues: try pictureFiles(in: Archive(Data(zipped(files))), tree: tree, stories: stories).map { ($0.name, $0.contents) })
    }

    @Test func aKeptSetIsReadAsItWas() throws {
        #expect(try read(files) == Dictionary(uniqueKeysWithValues: files.map { ($0.name, $0.contents) }))
        var settled = files
        settled[3].contents = []
        settled[3].mode = 0
        #expect(try read(settled)["unsettled.txt"] == [])
    }

    @Test func onlyAStoryListedAsNewMayBeMissing() throws {
        func names(_ files: [File], added: Set<String>) throws -> [String] {
            try pictureFiles(in: Archive(Data(zipped(files))), tree: tree, stories: stories, added: added).map(\.name)
        }
        let without = Array(files.dropFirst())
        #expect(try names(without, added: ["a.one"]) == without.map(\.name))
        #expect(throws: Refusal("a.one is listed as new, and the base has a picture of it")) { try names(files, added: ["a.one"]) }
        let refusal = Refusal("incomplete or extra files")
        #expect(throws: refusal) { try names(without, added: []) }
        #expect(throws: refusal) { try names(without, added: ["c.new"]) }
        #expect(throws: refusal) { try names(Array(without.dropLast()), added: ["a.one"]) }
    }

    private func refusal(_ change: (inout [File]) -> Void) -> String? {
        var changed = files
        change(&changed)
        do { _ = try read(changed); return nil } catch { return "\(error)" }
    }

    @Test func aSetThatIsNotWhatItSaysIsRefused() {
        #expect(refusal { $0[2].contents = Array((head + "\n").utf8) } == "wrong tree marker")
        #expect(refusal { $0[2].contents = Array(tree.utf8) } == "wrong tree marker")
        #expect(refusal { $0[3].contents = Array("c.other\n".utf8) } == "unknown unsettled stories")
        #expect(refusal { $0.removeFirst() } == "incomplete or extra files")
        #expect(refusal { $0.append(File(name: "more.txt", contents: [])) } == "incomplete or extra files")
        #expect(refusal { $0[0].name = "../android-a.one.png" } == "incomplete or extra files")
        #expect(refusal { $0[1].name = "android-a.one.png" } == "incomplete or extra files")
        #expect(refusal { $0[0].name = "android-a.one.png\0" } == "incomplete or extra files")
        #expect(refusal { $0[2].mode = 0o120777 } == "not a plain file: commit.txt")
        #expect(refusal { $0[0].mode = 0o040755 } == "not a plain file: android-a.one.png")
        #expect(refusal { $0[0].contents = picture(1, count: 19_999) } == "bad picture android-a.one.png")
        #expect(refusal { $0[0].contents = picture(1, width: 0x37) } == "bad picture android-a.one.png")
        #expect(refusal { $0[0].size = largestPicture + 1 } == "oversize android-a.one.png")
        #expect(refusal { $0[3].size = largestText + 1 } == "oversize unsettled.txt")
        #expect(refusal { $0[0].size = 29_999 } == "a broken file: android-a.one.png")
        #expect(refusal { $0[0].size = 30_001 } == "a broken file: android-a.one.png")
        #expect(refusal { $0[1].size = 29_999 } == "a broken file: android-b.spin.png")
    }

    @Test func aBrokenZipIsRefused() throws {
        let whole = zipped(files)
        for broken in [[], Array("no zip".utf8), Array(whole.dropLast()), Array(whole.dropFirst(100)), whole + [0]] {
            #expect(throws: Refusal.self) { try pictureFiles(in: Archive(Data(broken)), tree: tree, stories: stories) }
        }
        // Any byte of a picture changed: seen by its checksum, or before.
        for at in stride(from: 60, to: 29_000, by: 997) {
            var broken = whole
            broken[at] ^= 0x10
            #expect(throws: Refusal.self) { try pictureFiles(in: Archive(Data(broken)), tree: tree, stories: stories) }
        }
    }
}

@Suite struct OwnListTests {
    private func list(_ base: String, _ head: String) throws -> String {
        String(decoding: try ownList(base: base, head: head) { Data("list \($0)".utf8) }, as: UTF8.self)
    }

    @Test func onlyAListThatDiffersFromTheBasesCounts() throws {
        #expect(try list("100644 blob 11\tlist.txt", "100644 blob 22\tlist.txt") == "list 22")
        #expect(try list("", "100644 blob 22\tlist.txt") == "list 22")
        #expect(try list("100644 blob 11\tlist.txt", "100644 blob 11\tlist.txt") == "")
        #expect(try list("100644 blob 11\tlist.txt", "") == "")
        #expect(try list("", "") == "")
    }

    @Test(arguments: ["120000 blob 22\tlist.txt", "100755 blob 22\tlist.txt", "040000 tree 22\tlist.txt", "160000 commit 22\tlist.txt"])
    func anythingButAPlainFileIsRefused(_ entry: String) {
        #expect(throws: Refusal("expected-changes.txt must be a regular text file")) { try list("100644 blob 11\tlist.txt", entry) }
    }
}
