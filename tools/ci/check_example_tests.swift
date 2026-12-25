// Every test of the examples runs in CI, or tools/ci/example_tests_elsewhere.txt
// says where it runs instead. The examples' tests are named one by one in
// tools/ci/container_build.sh, as each platform takes flags of its own, so a
// new test that nobody named would be skipped and nothing would say so.
//
//   swift tools/ci/check_example_tests.swift <what bazel test was given>…
//   swift tools/ci/check_example_tests.swift --at mac   # the labels run there

import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("check_example_tests: \(message)\n".utf8))
    exit(1)
}

let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let listName = "tools/ci/example_tests_elsewhere.txt"
let places = ["apple", "mac", "release", "hand", "nowhere"]

/// The list: each label with its place.
func elsewhere() -> [String: String] {
    guard let text = try? String(contentsOf: root.appendingPathComponent(listName), encoding: .utf8) else {
        fail("no \(listName)")
    }
    var found: [String: String] = [:]
    for line in text.split(separator: "\n") where !line.hasPrefix("#") {
        let words = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard words.count == 3, places.contains(String(words[0])), words[1].hasPrefix("//") else {
            fail("\(listName): not \"<\(places.joined(separator: "|"))> <label> <why>\": \(line)")
        }
        guard found.updateValue(String(words[0]), forKey: String(words[1])) == nil else {
            fail("\(listName): \(words[1]) is there twice")
        }
    }
    return found
}

/// The labels a query in the examples' module finds.
///
/// Started and waited for by hand, its output in a file: a Bazel server
/// started here outlives the command and holds what it inherited, a pipe's
/// end or the one Foundation's `Process` waits on, so either would wait for
/// as long as the server lives.
func query(_ expression: String) -> Set<String> {
    let output = FileManager.default.temporaryDirectory.appendingPathComponent("example_tests.\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: output) }
    guard FileManager.default.changeCurrentDirectoryPath(root.appendingPathComponent("examples").path) else {
        fail("no examples in \(root.path)")
    }
    #if canImport(Darwin)
    var files: posix_spawn_file_actions_t?
    #else
    var files = posix_spawn_file_actions_t()
    #endif
    posix_spawn_file_actions_init(&files)
    defer { posix_spawn_file_actions_destroy(&files) }
    posix_spawn_file_actions_addopen(&files, 1, output.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
    var words: [UnsafeMutablePointer<CChar>?] = ["bazel", "query", "--noshow_progress", expression].map { strdup($0) } + [nil]
    defer { words.forEach { free($0) } }
    var pid: pid_t = 0
    let started = posix_spawnp(&pid, "bazel", &files, nil, &words, environ)
    guard started == 0 else { fail("bazel didn't start: \(String(cString: strerror(started)))") }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1 {
        guard errno == EINTR else { fail("bazel was lost: \(String(cString: strerror(errno)))") }
    }
    guard status == 0 else { fail("bazel query failed: \(expression)") }
    guard let text = try? String(contentsOf: output, encoding: .utf8) else { fail("nothing read from \(output.path)") }
    return Set(text.split(separator: "\n").map(String.init))
}

let arguments = Array(CommandLine.arguments.dropFirst())
let list = elsewhere()

if arguments.first == "--at" {
    guard arguments.count == 2, places.contains(arguments[1]) else { fail("--at takes one of \(places)") }
    print(list.filter { $0.value == arguments[1] }.keys.sorted().joined(separator: "\n"))
    exit(0)
}

// Flags aside. A pattern takes no manual test, as in `bazel test`; a label
// takes the test it names; what is excluded (-//…) doesn't run.
let given = arguments.filter { $0.hasPrefix("//") }
let patterns = given.filter { $0.hasSuffix("/...") || $0.hasSuffix(":all") }
let labels = given.filter { !patterns.contains($0) }
let excluded = arguments.filter { $0.hasPrefix("-//") }.map { String($0.dropFirst()) }
guard !given.isEmpty else { fail("no tests given") }

let all = query("tests(//...)")
var run = Set<String>()
if !labels.isEmpty { run.formUnion(query("tests(set(\(labels.joined(separator: " "))))")) }
if !patterns.isEmpty {
    let tests = "tests(set(\(patterns.joined(separator: " "))))"
    run.formUnion(query("\(tests) except attr(tags, manual, \(tests))"))
}
if !excluded.isEmpty { run.subtract(query("tests(set(\(excluded.joined(separator: " "))))")) }

let listed = Set(list.keys)
var problems: [String] = []
func report(_ tests: Set<String>, _ what: String) {
    if !tests.isEmpty { problems.append(([what] + tests.sorted()).joined(separator: "\n  ")) }
}
report(all.subtracting(run).subtracting(listed),
       "no job runs these; run them in tools/ci/container_build.sh, or say in \(listName) where they run and why:")
report(run.intersection(listed), "these run on a pull request; take them out of \(listName):")
report(listed.subtracting(all), "\(listName) names these, which are no longer tests:")
guard problems.isEmpty else { fail(problems.joined(separator: "\n")) }
print("check_example_tests: \(all.count) tests: \(run.count) run here, \(listed.count) elsewhere (\(listName))")
