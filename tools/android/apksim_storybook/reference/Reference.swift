// Which of main's pictures a run compares with, and whether they are what
// they are said to be. The rules, and nothing of where they run: git, GitHub
// and the folders are given (ApksimReference.swift; ReferenceTests.swift).

import Foundation

/// Why there is nothing to compare with.
struct Refusal: Error, Equatable, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func require(_ holds: Bool, _ otherwise: String) throws {
    guard holds else { throw Refusal(otherwise) }
}

// What is read of GitHub's answers.

struct PullRequest: Decodable {
    struct Side: Decodable {
        struct Repository: Decodable { let id: Int }
        let ref: String
        let sha: String
        let repo: Repository?
    }
    let merged_at: String?
    let merge_commit_sha: String?
    let head: Side
    let base: Side
}

struct Artifact: Decodable {
    struct Source: Decodable {
        let id: Int
        let repository_id: Int?
        let head_repository_id: Int?
        let head_sha: String?
    }
    let id: Int
    let name: String
    let expired: Bool
    let size_in_bytes: Int
    let digest: String?
    let created_at: String
    let workflow_run: Source?
}

struct Artifacts: Decodable { let artifacts: [Artifact] }

struct WorkflowRun: Decodable {
    struct Repository: Decodable { let id: Int }
    let event: String
    let path: String
    let conclusion: String?
    let head_sha: String
    let repository: Repository
    let head_repository: Repository?
}

struct Jobs: Decodable {
    struct Step: Decodable {
        let name: String
        let conclusion: String?
    }
    struct Job: Decodable {
        let name: String
        let conclusion: String?
        let started_at: String?
        let completed_at: String?
        let steps: [Step]?
    }
    let jobs: [Job]
}

struct Commit: Decodable {
    struct Tree: Decodable { let sha: String }
    let tree: Tree
}

/// The repository on GitHub: its id, and its API's answer at a path under it.
struct GitHub {
    let id: Int
    let get: (String) throws -> Data

    fileprivate func read<T: Decodable>(_ path: String, as: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(T.self, from: get(path))
    }

    /// The pictures of `tree` that a pull request kept. Their name only says
    /// where to look: main must have merged that pull request as `base`, its
    /// branch must have had this very tree, and its `pr` job must have run
    /// and passed, and kept them while it did. None when there are no such
    /// pictures: they are kept for 14 days.
    func pictures(of tree: String, mergedAs base: String) throws -> Artifact? {
        try passed(tree, mergedAs: base)?.artifact
    }

    /// Whether that pull request's job ran this step of its and it passed, so
    /// that a release of the very same tree needn't run it again. `step`: what
    /// its name has in it, the version it checks among that.
    func passed(step: String, tree: String, mergedAs base: String) throws -> Bool {
        try passed(tree, mergedAs: base)?.job.steps?.contains { $0.name.contains(step) && $0.conclusion == "success" } ?? false
    }

    private func passed(_ tree: String, mergedAs base: String) throws -> (artifact: Artifact, job: Jobs.Job)? {
        let name = "apksim-tree-" + tree
        let kept: Artifacts = try read("actions/artifacts?name=\(name)&per_page=100")
        let merged: [PullRequest] = try read("commits/\(base)/pulls")
        let heads = Set(merged.filter {
            $0.merged_at != nil && $0.merge_commit_sha == base && $0.base.ref == "main"
                && $0.base.repo?.id == id && $0.head.repo?.id == id
        }.map(\.head.sha))
        for artifact in kept.artifacts {
            guard artifact.name == name, !artifact.expired, let source = artifact.workflow_run,
                  source.repository_id == id, source.head_repository_id == id,
                  let head = source.head_sha, heads.contains(head) else { continue }
            let run: WorkflowRun = try read("actions/runs/\(source.id)")
            guard run.event == "pull_request", run.path == ".github/workflows/build.yml", run.conclusion == "success",
                  run.head_sha == head, run.repository.id == id, run.head_repository?.id == id else { continue }
            let jobs: Jobs = try read("actions/runs/\(source.id)/jobs?filter=latest&per_page=100")
            guard let job = jobs.jobs.first(where: { job in
                guard job.name == "pr", job.conclusion == "success", let start = job.started_at, let end = job.completed_at else { return false }
                return start <= artifact.created_at && artifact.created_at <= end
            }) else { continue }
            let commit: Commit = try read("git/commits/\(head)")
            if commit.tree.sha == tree { return (artifact, job) }
        }
        return nil
    }
}

/// The largest archive read, and the largest files in one.
let largestArchive = 128 << 20
let largestPicture = 8 << 20
let largestText = 65536

/// The files of a kept set, by name: exactly the pictures of `stories`, the
/// tree they are of and the stories that never settled, each a plain file.
/// `added`: the stories the pull request lists as new, which the set must
/// not have. The base can have a story and no picture of it: one the check
/// only now looks for.
func pictureFiles(in archive: Archive, tree: String, stories: Set<String>, added: Set<String> = []) throws -> [(name: String, contents: [UInt8])] {
    let names = Set(stories.map { "android-\($0).png" }).union(["commit.txt", "unsettled.txt"])
    let given = archive.entries.map { String(decoding: $0.name, as: UTF8.self) }
    for story in added.sorted() {
        try require(!given.contains("android-\(story).png"), "\(story) is listed as new, and the base has a picture of it")
    }
    try require(given.count == Set(given).count && Set(given) == names.subtracting(added.map { "android-\($0).png" })
        && zip(given, archive.entries).allSatisfy { Array($0.utf8) == $1.name }, "incomplete or extra files")
    return try zip(given, archive.entries).map { name, entry in
        try require(entry.isPlain, "not a plain file: \(name)")
        let isPicture = name.hasSuffix(".png")
        try require(entry.size <= (isPicture ? largestPicture : largestText), "oversize \(name)")
        let contents = try archive.contents(of: entry)
        if isPicture {
            try require(isStorybookPicture(contents), "bad picture \(name)")
        } else if name == "commit.txt" {
            try require(contents == Array("\(tree)\n".utf8), "wrong tree marker")
        } else {
            let unsettled = String(decoding: contents, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
            try require(stories.isSuperset(of: unsettled), "unknown unsettled stories")
        }
        return (name, contents)
    }
}

/// A PNG of apksim's Storybook surface, 822 by 1782 (a deliberate change of
/// it changes this too), and not a blank one, which is far smaller.
func isStorybookPicture(_ bytes: [UInt8]) -> Bool {
    let start: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 0x03, 0x36, 0, 0, 0x06, 0xF6]
    return bytes.count >= 20_000 && bytes.starts(with: start)
}

/// The list of changes this pull request gives (PictureChanges.swift): the
/// file's committed contents where they aren't the base's, else none. `file`:
/// what git's ls-tree says of it at a commit.
func ownList(base: String, head: String, contents: (_ blob: String) throws -> Data) throws -> Data {
    func blob(_ entry: String) throws -> String? {
        if entry.isEmpty { return nil }
        let words = entry.split(whereSeparator: \.isWhitespace)
        try require(words.count == 4 && words[0] == "100644" && words[1] == "blob", "expected-changes.txt must be a regular text file")
        return String(words[2])
    }
    let old = try blob(base), new = try blob(head)
    guard let new, new != old else { return Data() }
    return try contents(new)
}
