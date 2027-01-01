// pictures: what proof.py's pictures have to be before they are a proof's.
//
//   pictures join <out> <review>…   parts of one platform (proof.py --part)
//                                   made one review folder: every story once
//   pictures drawn <review>…        every picture shows something
//
// Exit 1, with the story's name, when they aren't.
import Foundation
import IPhoneParity

func fail(_ message: String) -> Never {
    print("::error::pictures: \(message)")
    exit(1)
}

/// `bazel run` starts a program elsewhere: a path is the caller's.
func path(_ given: String) -> URL {
    URL(fileURLWithPath: given, relativeTo: ProcessInfo.processInfo.environment["BUILD_WORKING_DIRECTORY"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
    })
}

let files = FileManager.default

func cells(of review: URL) -> [String] {
    ((try? files.contentsOfDirectory(atPath: review.path)) ?? []).filter { $0.hasPrefix("review-") }.sorted()
}

func manifest(_ cell: URL) -> [String: Any] {
    guard let data = try? Data(contentsOf: cell.appendingPathComponent("manifest.json")),
          let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any], manifest["items"] is [[String: Any]]
    else { fail("no manifest in \(cell.path)") }
    return manifest
}

func join(_ reviews: [URL], into out: URL) throws {
    guard !files.fileExists(atPath: out.path) else { fail("\(out.path) is there already") }
    let names = cells(of: reviews[0])
    guard !names.isEmpty else { fail("no pictures in \(reviews[0].path)") }
    for review in reviews where cells(of: review) != names { fail("\(review.path) has other cells than \(reviews[0].path)") }
    for name in names {
        let folders = reviews.map { $0.appendingPathComponent(name) }, manifests = folders.map(manifest)
        let items = manifests.map { $0["items"] as! [[String: Any]] }
        let parts = zip(reviews, zip(manifests, items)).map { review, of in
            Part(name: review.lastPathComponent, expected: of.0["expected"] as? [String] ?? [], captures: of.1.compactMap { $0["capture"] as? String })
        }
        let joined: [(capture: String, part: Int)]
        do { joined = try IPhoneParity.joined(parts) } catch { fail("\(name): \(error)") }
        let folder = out.appendingPathComponent(name)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for (capture, part) in joined {
            // Apple's picture beside Isomer's, where the cell has them.
            let reference = capture.replacingOccurrences(of: ".png", with: ".reference.png")
            try files.copyItem(at: folders[part].appendingPathComponent(capture), to: folder.appendingPathComponent(capture))
            if files.fileExists(atPath: folders[part].appendingPathComponent(reference).path) {
                try files.copyItem(at: folders[part].appendingPathComponent(reference), to: folder.appendingPathComponent(reference))
            }
        }
        var whole = manifests[0]
        whole["expected"] = nil
        whole["items"] = joined.map { capture, part in items[part].first { $0["capture"] as? String == capture }! }
        try JSONSerialization.data(withJSONObject: whole, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appendingPathComponent("manifest.json"))
        print("\(name): \(joined.count) pictures of \(reviews.count) parts")
    }
    // What the apps wrote, and the pictures refused at first.
    var refused: [String: (platform: String, refusals: [Any])] = [:]
    for review in reviews {
        let logs = review.appendingPathComponent("logs")
        for log in (try? files.contentsOfDirectory(atPath: logs.path)) ?? [] {
            try files.createDirectory(at: out.appendingPathComponent("logs"), withIntermediateDirectories: true)
            try files.copyItem(at: logs.appendingPathComponent(log), to: out.appendingPathComponent("logs/\(review.lastPathComponent)-\(log)"))
        }
        for name in (try? files.contentsOfDirectory(atPath: review.path)) ?? [] where name.hasPrefix("refused-") {
            guard let told = try JSONSerialization.jsonObject(with: Data(contentsOf: review.appendingPathComponent(name))) as? [String: Any],
                  let platform = told["platform"] as? String, let refusals = told["refusals"] as? [Any] else { fail("\(name) in \(review.path)") }
            refused[name, default: (platform, [])].refusals += refusals
        }
    }
    for (name, told) in refused {
        try JSONSerialization.data(withJSONObject: ["platform": told.platform, "refusals": told.refusals]).write(to: out.appendingPathComponent(name))
    }
}

func drawn(_ reviews: [URL]) async {
    var pictures: [URL] = []
    for review in reviews {
        for cell in cells(of: review) {
            let folder = review.appendingPathComponent(cell)
            pictures += (manifest(folder)["items"] as! [[String: Any]]).compactMap { ($0["capture"] as? String).map(folder.appendingPathComponent) }
        }
    }
    guard !pictures.isEmpty else { fail("no pictures in \(reviews.map(\.path).joined(separator: ", "))") }
    let empty = await withTaskGroup(of: URL?.self) { group in
        var waiting = pictures[...], empty: [URL] = []
        func next() {
            guard let url = waiting.popFirst() else { return }
            group.addTask {
                guard let data = try? Data(contentsOf: url), let picture = Picture(png: [UInt8](data)) else { return url }
                return picture.showsNothing ? url : nil
            }
        }
        for _ in 0..<4 { next() }
        while let url = await group.next() { if let url { empty.append(url) }; next() }
        return empty
    }
    for url in empty.sorted(by: { $0.path < $1.path }) {
        print("::error::\(url.deletingLastPathComponent().lastPathComponent.dropFirst("review-".count)), \(url.deletingPathExtension().lastPathComponent): nothing is drawn")
    }
    print("\(pictures.count) pictures, \(empty.count) with nothing drawn")
    if !empty.isEmpty { exit(1) }
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "join" where arguments.count >= 3: try join(arguments[2...].map(path), into: path(arguments[1]))
case "drawn" where arguments.count >= 2: await drawn(arguments[1...].map(path))
default: fail("usage: pictures join <out> <review>… | pictures drawn <review>…")
}
