// The Storybook headless at one story: a command a line in, and an answer a
// line back (docs/headless.md), with valgrind counting, or without.

import Foundation
import Glibc

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// What `ls` says of an element, as far as it is pressed.
struct Element: Decodable {
    var role = "", label: String?, id: String?, options: [String]?, menu: Bool?, disabled: Bool?
}

private struct Answer: Decodable {
    struct Screen: Decodable { let elements: [Element]? }
    let ok: Bool?
    let screen: Screen?
}

/// A command as the app reads it: `["cmd": "tap", "target": "Add"]`.
typealias Command = [String: String]

final class HeadlessStorybook {
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private var unread = Data()
    /// Callgrind's file, its dumps beside it by number.
    private let counts: URL?
    private var dumps = 0
    private let limit: DispatchWorkItem

    /// Every frame counted, and nothing else: what the runtime's own
    /// `renderFrame` calls.
    private static let frame = "$s17IsomerSwiftUICore7RuntimeC11renderFrameyyF"

    init(_ app: String, story: String, width: Int, counts: URL? = nil) throws {
        self.counts = counts
        process.executableURL = URL(fileURLWithPath: counts == nil ? app : "/usr/bin/env")
        process.arguments = counts.map {
            ["valgrind", "--tool=callgrind", "--toggle-collect=\(Self.frame)", "--callgrind-out-file=\($0.path)", app]
        } ?? []
        process.environment = ProcessInfo.processInfo.environment.merging([
            "ISO_STORYBOOK_STORY": story,
            "ISO_HEADLESS_WIDTH": "\(width)",
            // A dictionary's order, and so its work, the same each time.
            "SWIFT_DETERMINISTIC_HASHING": "1",
        ]) { $1 }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let id = process.processIdentifier
        limit = DispatchWorkItem { kill(id, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: limit)
    }

    func end() {
        limit.cancel()
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
    }

    /// Whether the app did it, and what it shows then.
    @discardableResult
    func send(_ command: Command) throws -> (done: Bool, elements: [Element]) {
        input.fileHandleForWriting.write(try JSONEncoder().encode(command) + Data("\n".utf8))
        while true {
            while let end = unread.firstIndex(of: 10) {
                let line = unread[unread.startIndex..<end]
                unread = Data(unread[(end + 1)...])
                guard line.first == UInt8(ascii: "{") else { continue }
                let answer = try JSONDecoder().decode(Answer.self, from: line)
                return (answer.ok ?? false, answer.screen?.elements ?? [])
            }
            let more = output.fileHandleForReading.availableData
            if more.isEmpty { throw Failure("the app ended, or took more than two minutes") }
            unread += more
        }
    }

    /// Whether frames are counted from here on.
    func count(_ on: Bool) throws { try valgrind("instrumentation", on ? "on" : "off") }

    /// The instructions of the frames since the last time.
    func counted() throws -> Int {
        guard let counts else { throw Failure("nothing counts") }
        try valgrind("dump")
        dumps += 1
        let file = URL(fileURLWithPath: "\(counts.path).\(dumps)")
        defer { try? FileManager.default.removeItem(at: file) }
        // (Names in it need not be UTF-8.)
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        guard let total = text.matches(of: #/(?m)^totals: (\d+)/#).last.flatMap({ Int($0.1) }) else { throw Failure("no total in \(file.path)") }
        return total
    }

    private func valgrind(_ command: String...) throws {
        let control = Process()
        control.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        control.arguments = ["vgdb", "--pid=\(process.processIdentifier)"] + command
        control.standardInput = FileHandle.nullDevice
        control.standardOutput = FileHandle.nullDevice
        control.standardError = FileHandle.nullDevice
        try control.run()
        control.waitUntilExit()
        if control.terminationStatus != 0 { throw Failure("vgdb \(command.joined(separator: " ")) failed") }
    }
}
