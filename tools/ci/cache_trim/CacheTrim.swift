// CI's Bazel caches cut to what GitHub keeps before main's populate jobs
// save them: a repository has 10 GB of GitHub's cache, and past that GitHub
// evicts what was used least long ago, the entries just saved too
// (tools/ci/ci_bazel.sh, bazel_cache_save).
//
//   cache_trim disk <dir> --gigabytes <GB>
//     The disk cache cut to <GB>, its newest files kept.
//   cache_trim repository <dir> [--report] [--largest-megabytes <MB>]
//     The repository cache without Bazel's repository contents cache
//     (<dir>/contents: repositories already extracted, made again from
//     their downloads) and without any download bigger than <MB> (256: SDKs,
//     the NDK, toolchains, fetched again from their mirrors first). With
//     --report, what that is, nothing removed.

import ArgumentParser
import Foundation

@main
struct CacheTrim: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cache_trim",
        abstract: "CI's Bazel caches cut to what GitHub keeps, before they are saved.",
        subcommands: [Disk.self, Repository.self])
}

/// A directory given on the command line: relative to where `bazel run`
/// was started (BUILD_WORKING_DIRECTORY), not to the runfiles.
func resolved(_ path: String) -> URL {
    if path.hasPrefix("/") || path.dropFirst().hasPrefix(":") { return URL(fileURLWithPath: path) }
    let base = ProcessInfo.processInfo.environment["BUILD_WORKING_DIRECTORY"] ?? FileManager.default.currentDirectoryPath
    return URL(fileURLWithPath: base).appendingPathComponent(path)
}

/// A regular file under a directory: its path, size and modification time.
struct Entry {
    let url: URL
    let size: Int
    let modified: Date
}

/// Every regular file under `root` (symbolic links not followed).
func files(under root: URL) -> [Entry] {
    let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
    guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
    var entries: [Entry] = []
    for case let url as URL in walk {
        guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
        entries.append(Entry(url: url, size: values.fileSize ?? 0, modified: values.contentModificationDate ?? .distantPast))
    }
    return entries
}

func sizeText(_ bytes: Int) -> String { String(format: "%.2f GB", Double(bytes) / Double(1 << 30)) }

func isDirectory(_ url: URL) -> Bool {
    var directory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
}

struct Disk: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "The disk cache cut to a size, its newest files kept.")

    @Argument(help: "The disk cache's directory.")
    var directory: String

    @Option(help: "Its size at most, in whole gigabytes.")
    var gigabytes: Int

    func run() throws {
        let root = resolved(directory)
        guard isDirectory(root) else {
            print("cache_trim: no disk cache in \(root.path)")
            return
        }
        let limit = gigabytes << 30
        var kept = 0, removed = 0
        for entry in files(under: root).sorted(by: { $0.modified > $1.modified }) {
            if kept + entry.size <= limit {
                kept += entry.size
            } else {
                try? FileManager.default.removeItem(at: entry.url)
                removed += entry.size
            }
        }
        print("cache_trim: the disk cache is \(sizeText(kept)) (\(sizeText(removed)) of its oldest entries removed)")
    }
}

struct Repository: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "The repository cache without the repository contents cache or its biggest downloads.")

    @Argument(help: "The repository cache's directory.")
    var directory: String

    @Flag(help: "Say what would be removed, and remove nothing.")
    var report = false

    @Option(help: "Downloads bigger than this, in megabytes, are removed.")
    var largestMegabytes = 256

    func run() throws {
        let root = resolved(directory)
        guard isDirectory(root) else {
            print("cache_trim: no repository cache in \(root.path)")
            return
        }
        let before = files(under: root).reduce(0) { $0 + $1.size }
        let contents = root.appendingPathComponent("contents")
        let contentsSize = isDirectory(contents) ? files(under: contents).reduce(0) { $0 + $1.size } : 0
        // A download: content_addressable/<hash kind>/<hash>/file.
        let downloads = files(under: root.appendingPathComponent("content_addressable"))
            .filter { $0.url.lastPathComponent == "file" }
            .sorted { $0.size > $1.size }
        let big = downloads.filter { $0.size > largestMegabytes << 20 }
        print("cache_trim: the repository cache is \(sizeText(before)): repository contents \(sizeText(contentsSize)), "
            + "\(downloads.count) downloads \(sizeText(downloads.reduce(0) { $0 + $1.size })), "
            + "\(big.count) of them over \(largestMegabytes) MB (\(sizeText(big.reduce(0) { $0 + $1.size })))")
        for download in downloads.prefix(15) {
            let name = String(download.url.deletingLastPathComponent().lastPathComponent.prefix(16))
            let megabytes = "\(download.size >> 20)"
            print("  " + String(repeating: " ", count: max(0, 8 - megabytes.count)) + megabytes + " MB  " + name)
        }
        guard !report else { return }
        try? FileManager.default.removeItem(at: contents)
        for download in big { try? FileManager.default.removeItem(at: download.url.deletingLastPathComponent()) }
        let after = files(under: root).reduce(0) { $0 + $1.size }
        print("cache_trim: the repository cache trimmed to \(sizeText(after))")
    }
}
