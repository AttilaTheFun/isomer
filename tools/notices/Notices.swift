import ArgumentParser
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The notices every app built with Isomer carries
// (shared/notices/IsomerThirdPartyNotices.txt), from shared/notices/parts.json.
//
//   bazel run --symlink_prefix=/ //tools/notices -- write "$PWD"
//
// `write` fetches each part's own license and notice files at the version the
// apps have, so no text is typed by hand. `check` (//tools/notices:check_test)
// needs no network: it fails when a dependency is added or moves and the list
// doesn't follow. `carries` opens built apps and fails for one without its
// notices (examples/isomer/tests/notices).

struct Manifest: Decodable {
    /// Licenses many parts share, printed once at the end.
    var shared: [Shared]
    var parts: [Part]
    var leftOut: [LeftOut]
}

struct Shared: Decodable {
    var name: String
    var url: String
    var before: String?
}

struct Part: Decodable {
    var name: String
    var version: String
    var use: String
    var platforms: [String]
    /// How the apps have it, where that needs saying.
    var `where`: String?
    var license: String
    var texts: [Text]
    /// What `check` holds its version to: a Swift package, a Bazel module or
    /// archive of MODULE.bazel's, or the Maven artifacts so prefixed.
    var package: String?
    var module: String?
    var maven: [String]?
}

struct Text: Decodable {
    /// An https URL, or `file:` and a path in this repository.
    var url: String
    /// Only what follows this line of it (its license is a shared one with an
    /// addition, or it is a source file with the notice in a comment) …
    var after: String?
    /// … and only what precedes this one.
    var before: String?
    var comment: Bool?
}

struct LeftOut: Decodable {
    var package: String?
    var maven: String?
    var why: String
}

struct Failure: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

let folder = "shared/notices"
let output = "\(folder)/IsomerThirdPartyNotices.txt"

func readManifest(in root: URL) throws -> Manifest {
    try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: root.appendingPathComponent("\(folder)/parts.json")))
}

@main
struct Notices: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "The third-party notices that apps built with Isomer carry.",
        subcommands: [Write.self, Check.self, Carries.self])
}

struct Write: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Fetches each part's own texts and writes the file.")
    @Argument(help: "Isomer's checkout.") var root: String

    func run() async throws {
        let root = URL(fileURLWithPath: root)
        let manifest = try readManifest(in: root)
        var urls = Set(manifest.shared.map(\.url))
        for part in manifest.parts { urls.formUnion(part.texts.map(\.url)) }
        let texts = try await withThrowingTaskGroup(of: (String, String).self) { group in
            for url in urls { group.addTask { (url, try await fetch(url, root: root)) } }
            var found: [String: String] = [:]
            for try await (url, text) in group { found[url] = text }
            return found
        }
        let shared = try manifest.shared.map { shared in
            (shared, try cut(texts[shared.url]!, after: nil, before: shared.before, of: shared.url))
        }
        let rule = String(repeating: "=", count: 78)
        var out = """
            Third-party notices for apps built with Isomer
            (https://github.com/AttilaTheFun/isomer)

            Isomer itself is under the Apache License 2.0, with its own copyright. It
            includes, or is built on, the parts below. Every app carries this one list,
            whatever it uses: not every part is in every app. The app's own notices, and
            those of anything it adds itself, are not here.

            This file is written by Isomer's tools/notices.


            """
        for part in manifest.parts {
            out += "- \(part.name) (\(part.version)): \(part.license)\n"
        }
        for part in manifest.parts {
            out += "\n\(rule)\n\(part.name)\n\(rule)\n\n"
            out += "Version: \(part.version)\nFor: \(part.use)\nIn apps for: \(part.platforms.joined(separator: ", "))\n"
            if let place = part.where { out += "Where: \(place)\n" }
            out += "License: \(part.license)\n"
            if let shared = manifest.shared.first(where: { part.license.hasPrefix($0.name) }) {
                out += "(\(shared.name): in full at the end of this file.)\n"
            }
            for text in part.texts {
                var found = try cut(texts[text.url]!, after: text.after, before: text.before, of: text.url)
                if text.comment == true { found = uncommented(found) }
                out += "\n\(found)\n"
            }
        }
        for (shared, text) in shared {
            out += "\n\(rule)\n\(shared.name)\n\(rule)\n\n\(text)\n"
        }
        try Data(out.utf8).write(to: root.appendingPathComponent(output))
        print("\(output): \(manifest.parts.count) parts, \(out.utf8.count) bytes")
    }

    private func fetch(_ url: String, root: URL) async throws -> String {
        let data: Data
        if url.hasPrefix("file:") {
            data = try Data(contentsOf: root.appendingPathComponent(String(url.dropFirst(5))))
        } else {
            let (body, response) = try await URLSession.shared.data(from: URL(string: url)!)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("\(url): \(response)") }
            data = body
        }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw Failure("\(url): not text")
        }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// `text` between two of its lines, without the blank lines around it.
    private func cut(_ text: String, after: String?, before: String?, of url: String) throws -> String {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        func index(_ marker: String) throws -> Int {
            guard let found = lines.firstIndex(where: { $0.contains(marker) }) else {
                throw Failure("\(url) has no line \"\(marker)\"")
            }
            return found
        }
        if let after { lines.removeFirst(try index(after) + 1) }
        if let before { lines.removeSubrange(try index(before)...) }
        func blank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }
        while let first = lines.first, blank(first) { lines.removeFirst() }
        while let last = lines.last, blank(last) { lines.removeLast() }
        guard !lines.isEmpty else { throw Failure("\(url): nothing between its markers") }
        return lines.map { line in
            var line = line
            while line.last?.isWhitespace == true { line.removeLast() }
            return line
        }.joined(separator: "\n")
    }

    /// A C comment's text, without its stars.
    private func uncommented(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let line = line.drop(while: { $0 == " " || $0 == "/" }).drop(while: { $0 == "*" || $0 == "-" })
            return String(line.first == " " ? line.dropFirst() : line)
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct Check: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Fails when the file or its list doesn't match what apps are built from.")
    @Argument(help: "Isomer's checkout.") var root: String
    @Option(help: "The Android libraries' lock file.") var androidLock = "android/maven_module/isomer_maven_install.json"

    func run() throws {
        let root = URL(fileURLWithPath: root)
        func read(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        let manifest = try readManifest(in: root)
        var wrong: [String] = []

        let written = try read(output)
        for part in manifest.parts where !written.contains("- \(part.name) (\(part.version)): \(part.license)\n") {
            wrong.append("\(output) hasn't \(part.name) \(part.version)")
        }

        struct Resolved: Decodable {
            struct Pin: Decodable {
                struct State: Decodable { var version: String?; var revision: String }
                var identity: String
                var state: State
            }
            var pins: [Pin]
        }
        let resolved = try JSONDecoder().decode(
            Resolved.self, from: Data(contentsOf: root.appendingPathComponent("third_party/swift_packages/Package.resolved")))
        for pin in resolved.pins where !manifest.leftOut.contains(where: { $0.package == pin.identity }) {
            guard let part = manifest.parts.first(where: { $0.package == pin.identity }) else {
                wrong.append("the Swift package \(pin.identity) isn't listed: is it in an app?")
                continue
            }
            if part.version != pin.state.version {
                wrong.append("\(part.name) is listed at \(part.version), and Package.resolved has \(pin.state.version ?? "none")")
            }
            // The texts are of the commit the build takes.
            for text in part.texts where !text.url.contains(pin.state.revision) {
                wrong.append("\(part.name)'s text isn't from \(pin.state.revision): \(text.url)")
            }
        }

        struct Lock: Decodable {
            struct Artifact: Decodable { var version: String }
            var artifacts: [String: Artifact]
        }
        let lock = try JSONDecoder().decode(
            Lock.self, from: Data(contentsOf: URL(fileURLWithPath: androidLock, relativeTo: root)))
        for (artifact, found) in lock.artifacts.sorted(by: { $0.key < $1.key })
        where !manifest.leftOut.contains(where: { $0.maven == artifact }) {
            guard let part = manifest.parts.first(where: { $0.maven?.contains(where: artifact.hasPrefix) == true }) else {
                wrong.append("the Maven artifact \(artifact) isn't listed: is it in an app?")
                continue
            }
            // Its version, when the part has one of its own, is that of its
            // first artifact's line (kotlin-stdlib, not the empty -common).
            if part.version.first?.isNumber == true, part.maven?.contains(artifact) == true, part.version != found.version {
                wrong.append("\(part.name) is listed at \(part.version), and the lock file has \(found.version)")
            }
        }

        let module = try read("MODULE.bazel")
        for part in manifest.parts {
            guard let name = part.module else { continue }
            let named = module.components(separatedBy: "\n\n").contains { block in
                block.contains("\"\(name)\"") && block.contains(part.version)
            }
            if !named { wrong.append("MODULE.bazel hasn't \(name) at \(part.version)") }
        }

        guard wrong.isEmpty else {
            throw Failure("""
                \(wrong.joined(separator: "\n"))
                Put it right in \(folder)/parts.json, then: bazel run --symlink_prefix=/ //tools/notices -- write "$PWD"
                """)
        }
        print("\(manifest.parts.count) parts listed, \(manifest.leftOut.count) left out with a reason")
    }
}

struct Carries: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Fails when a built app (an .apk, .aar, .ipa or .zip, or a web site's folder) lacks a notices file.")
    @Option(help: "Bazel's zipper.") var zipper: String?
    @Option(help: "A file each app has, once and whole.") var file: [String] = []
    @Option(help: "A file's name the test's own runfiles have, brought by a program among them.") var runfile: String?
    @Argument var apps: [String] = []

    func run() throws {
        var wrong: [String] = []
        if let runfile {
            let folder = ProcessInfo.processInfo.environment["TEST_SRCDIR"] ?? "."
            if try files(in: URL(fileURLWithPath: folder), named: runfile).isEmpty {
                wrong.append("the program's runfiles have no \(runfile)")
            }
        }
        // An app's target has other outputs too: an unsigned APK, a script that runs it.
        let apps = apps.filter { app in
            isFolder(app) || !app.hasSuffix("_unsigned.apk") && [".apk", ".aar", ".ipa", ".zip"].contains(where: app.hasSuffix)
        }
        guard runfile != nil || !apps.isEmpty else { throw Failure("no apps given") }
        for app in apps {
            for file in file {
                let expected = URL(fileURLWithPath: file)
                let name = expected.lastPathComponent
                var folder = URL(fileURLWithPath: app)
                if !isFolder(app) {
                    folder = try unpacked(app, named: name)
                }
                let found = try files(in: folder, named: name)
                if found.isEmpty {
                    wrong.append("\(app) has no \(name)")
                } else if try found.contains(where: { try Data(contentsOf: $0) != Data(contentsOf: expected) }) {
                    wrong.append("\(app) has another \(name)")
                } else {
                    print("\(app): \(name)")
                }
            }
        }
        guard wrong.isEmpty else {
            throw Failure(wrong.joined(separator: "\n") + "\n(docs/third_party_notices.md)")
        }
    }

    private func isFolder(_ path: String) -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: path)) != nil
    }

    private func files(in folder: URL, named name: String) throws -> [URL] {
        guard let all = FileManager.default.enumerator(atPath: folder.path) else {
            throw Failure("no folder \(folder.path)")
        }
        return all.compactMap { $0 as? String }
            .filter { $0 == name || $0.hasSuffix("/" + name) }
            .map { folder.appendingPathComponent($0) }
    }

    /// The files of that name in an archive, in a folder of their own.
    private func unpacked(_ archive: String, named name: String) throws -> URL {
        guard let zipper else { throw Failure("--zipper opens \(archive)") }
        // The zipper extracts into the folder it is run in.
        let program = URL(fileURLWithPath: zipper), archive = URL(fileURLWithPath: archive).path
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let entries = try zip(program, ["v", archive], in: folder).split(separator: "\n")
            .compactMap { $0.split(separator: " ", maxSplits: 2).last.map(String.init) }
            .filter { $0 == name || $0.hasSuffix("/" + name) }
        if !entries.isEmpty { _ = try zip(program, ["x", archive] + entries, in: folder) }
        return folder
    }

    private func zip(_ zipper: URL, _ arguments: [String], in folder: URL) throws -> String {
        let process = Process()
        process.executableURL = zipper
        process.currentDirectoryURL = folder
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let read = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure("zipper \(arguments.prefix(2).joined(separator: " ")): exit status \(process.terminationStatus)")
        }
        return String(decoding: read, as: UTF8.self)
    }
}
