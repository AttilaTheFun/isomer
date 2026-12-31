// iphone_parity: the proof's iPhone pictures of the Storybook on Isomer's
// frameworks held to those on Apple's SwiftUI. Exit 1 when a story differs
// that differences.txt doesn't list, or by more than it lists.
//
//   iphone_parity <pictures> --list <differences.txt> --log <file> [--item <file>]
//
// <pictures> has <story>.png, Isomer's, and <story>.reference.png, Apple's
// (tools/proof/proof.py's review-ios-storybook-isomer, both painted over
// alike where masks.txt says). --item: the proof's tests item, as JSON, for
// proof_write.
import Foundation
import IPhoneParity

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("iphone_parity: \(message)\n".utf8))
    exit(1)
}

/// `bazel run` starts a program elsewhere: a path is the caller's.
func path(_ given: String) -> URL {
    URL(fileURLWithPath: given, relativeTo: ProcessInfo.processInfo.environment["BUILD_WORKING_DIRECTORY"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
    })
}

let usage = "usage: iphone_parity <pictures> --list <differences.txt> --log <file> [--item <file>]"
var arguments = Array(CommandLine.arguments.dropFirst())
guard let first = arguments.first, !first.hasPrefix("--") else { fail(usage) }
let pictures = path(arguments.removeFirst())
var options: [String: URL] = [:]
while !arguments.isEmpty {
    let option = arguments.removeFirst()
    guard ["--list", "--log", "--item"].contains(option), !arguments.isEmpty else { fail(usage) }
    options[option] = path(arguments.removeFirst())
}
guard let listFile = options["--list"], let log = options["--log"] else { fail(usage) }

let list: [Known]
do { list = try knownDifferences(String(contentsOf: listFile, encoding: .utf8)) } catch { fail("\(listFile.path): \(error)") }

let names = ((try? FileManager.default.contentsOfDirectory(atPath: pictures.path)) ?? [])
    .filter { $0.hasSuffix(".png") }.map { String($0.dropLast(".png".count)) }
let references = Set(names.filter { $0.hasSuffix(".reference") }.map { String($0.dropLast(".reference".count)) })
let stories = Set(names.filter { !$0.hasSuffix(".reference") })
guard !stories.isEmpty else { fail("no pictures in \(pictures.path)") }

func picture(_ name: String) -> Picture? {
    (try? Data(contentsOf: pictures.appendingPathComponent(name + ".png"))).flatMap { Picture(png: [UInt8]($0)) }
}

func compare(_ story: String) -> Compared {
    guard stories.contains(story) else { return .not("no picture on Isomer's frameworks") }
    guard references.contains(story) else { return .not("no picture on Apple's SwiftUI") }
    guard let isomer = picture(story), let apple = picture(story + ".reference") else { return .not("a picture can't be read") }
    guard let difference = Difference(apple, isomer) else {
        return .not("\(isomer.width) by \(isomer.height) pixels, Apple's \(apple.width) by \(apple.height)")
    }
    return .differs(difference)
}

let compared = await withTaskGroup(of: (String, Compared).self) { group in
    // A picture is 12 MB decoded: a few at a time.
    var waiting = stories.union(references).sorted()[...]
    var results: [String: Compared] = [:]
    for _ in 0..<4 { if let story = waiting.popFirst() { group.addTask { (story, compare(story)) } } }
    while let (story, result) = await group.next() {
        results[story] = result
        if let next = waiting.popFirst() { group.addTask { (next, compare(next)) } }
    }
    return results
}
let verdict = Verdict(compared, list: list)

var lines = ["\(compared.count) stories compared, a pixel counted when a channel is off by more than \(Difference.tolerance) of 255"]
func section(_ title: String, _ of: [String]) { if !of.isEmpty { lines += ["", title] + of.map { "  " + $0 } } }
section("Not Apple's, and not in \(listFile.lastPathComponent):", verdict.faults)
section("Known to differ:", verdict.known)
section("Apple's now; take out of \(listFile.lastPathComponent):", verdict.settled)
let text = lines.joined(separator: "\n") + "\n"
print(text, terminator: "")
for fault in verdict.faults { print("::error::the iPhone's \(fault)") }
for story in verdict.settled { print("::warning::the iPhone's \(story) is Apple's now: take its line out of \(listFile.lastPathComponent)") }

do {
    try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: log)
    if let item = options["--item"] {
        let json: [String: Any] = [
            "id": "tests/parity-ios", "kind": "tests", "title": "The iPhone Storybook on Isomer against Apple's SwiftUI",
            "result": verdict.faults.isEmpty ? "passed" : "failed", "tests": compared.count, "failures": verdict.faults.count,
            "log": "logs/\(log.lastPathComponent)",
        ]
        try JSONSerialization.data(withJSONObject: json).write(to: item)
    }
} catch { fail("\(error)") }
exit(verdict.faults.isEmpty ? 0 : 1)
