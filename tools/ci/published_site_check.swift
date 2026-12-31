// A deployed web site is the one its release carries: every file of the site
// asked for at its public address and compared, byte for byte. Pages' cache
// may still answer with the files before for some minutes, so those that
// differ are asked for again until they don't, or the time is up. When not
// one file can be fetched, twice in a row, it is this computer that can't
// reach the site (a proxy that refuses it), and waiting wouldn't help.
//
//   swift tools/ci/published_site_check.swift <the site's folder> <its address> [minutes to wait, 12]

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("published_site_check: \(message)\n".utf8))
    exit(1)
}

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
guard arguments.count == 3 || arguments.count == 4,
      let address = URL(string: arguments[2].hasSuffix("/") ? arguments[2] : arguments[2] + "/"),
      let minutes = arguments.count == 4 ? Double(arguments[3]) : 12
else { fail("usage: published_site_check.swift <the site's folder> <its address> [minutes to wait]") }
let root = URL(fileURLWithPath: arguments[1], isDirectory: true)

guard let found = FileManager.default.enumerator(atPath: root.path) else { fail("\(root.path) can't be read") }
let files = found.compactMap { $0 as? String }.filter { path in
    var isFolder: ObjCBool = false
    return FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &isFolder) && !isFolder.boolValue
}.sorted()
guard files.contains("index.html") else { fail("\(root.path) has no index.html") }

let configuration = URLSessionConfiguration.ephemeral
configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
configuration.timeoutIntervalForRequest = 60
let session = URLSession(configuration: configuration)

struct Difference {
    var path: String, why: String
    /// The site gave an answer, if not the right one.
    var answered = true
}

/// What is wrong with a file as it is served; nil when it is the release's.
func difference(_ path: String) async -> Difference? {
    do {
        let want = try Data(contentsOf: root.appendingPathComponent(path))
        let (got, answer) = try await session.data(from: address.appendingPathComponent(path))
        let status = (answer as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 { return Difference(path: path, why: "\(path): status \(status)") }
        return got == want ? nil : Difference(path: path, why: "\(path): \(got.count) bytes there, not the release's \(want.count)")
    } catch {
        return Difference(path: path, why: "\(path): \(error.localizedDescription)", answered: false)
    }
}

/// The files that differ, eight asked for at a time.
func differing(_ paths: [String]) async -> [Difference] {
    await withTaskGroup(of: Difference?.self) { group in
        var waiting = paths[...]
        func next() {
            if let path = waiting.popFirst() { group.addTask { await difference(path) } }
        }
        for _ in 0..<8 { next() }
        var wrong: [Difference] = []
        while let found = await group.next() {
            if let found { wrong.append(found) }
            next()
        }
        return wrong.sorted { $0.path < $1.path }
    }
}

let deadline = Date().addingTimeInterval(minutes * 60)
var wrong = await differing(files)
while !wrong.isEmpty, Date() < deadline {
    print("published_site_check: \(wrong.count) of \(files.count) files aren't the release's yet (\(wrong[0].why))")
    try await Task.sleep(nanoseconds: 30_000_000_000)
    let unreached = wrong.count == files.count && !wrong.contains(where: \.answered)
    wrong = await differing(wrong.map(\.path))
    if unreached, wrong.count == files.count, !wrong.contains(where: \.answered) {
        fail("\(address) can't be reached from here, so nothing was compared: \(wrong[0].why)")
    }
}
guard wrong.isEmpty else {
    fail("\(wrong.count) of \(files.count) files at \(address) aren't the release's:\n" + wrong.prefix(20).map { "  \($0.why)" }.joined(separator: "\n"))
}
print("published_site_check: all \(files.count) files at \(address) are the release's")
