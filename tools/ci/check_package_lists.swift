// The three modules here (isomer's own, the examples', the benchmarks') name
// the same Swift packages at the same versions. Each package's repository
// depends on the names of all of them (rules_swift_package_manager), so with
// one name more or less in a module, Bazel fetches every package again there.
//
//   swift tools/ci/check_package_lists.swift

import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("check_package_lists: \(message)\n".utf8))
    exit(1)
}

struct Resolved: Decodable {
    struct Pin: Decodable {
        struct State: Decodable { var revision: String; var version: String? }
        var identity: String
        var location: String
        var state: State
    }
    var pins: [Pin]
}

let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let file = "third_party/swift_packages/Package.resolved"

/// Each package a module resolves, with where from and which version.
func packages(_ path: String) -> [String: String] {
    do {
        let resolved = try JSONDecoder().decode(Resolved.self, from: Data(contentsOf: root.appendingPathComponent(path)))
        return Dictionary(resolved.pins.map { pin in
            (pin.identity, "\(pin.state.version ?? "no version") (\(pin.state.revision.prefix(8)), \(pin.location))")
        }, uniquingKeysWith: { first, _ in first })
    } catch {
        fail("\(path) can't be read: \(error)")
    }
}

let own = packages(file)
guard !own.isEmpty else { fail("\(file) names no package") }
var differences: [String] = []
for module in ["examples", "benchmarks"] {
    let theirs = packages("\(module)/\(file)")
    for name in Set(own.keys).union(theirs.keys).sorted() where own[name] != theirs[name] {
        differences.append("  \(name): \(own[name] ?? "missing") here, \(theirs[name] ?? "missing") in \(module)")
    }
}
guard differences.isEmpty else {
    fail("""
    the modules' Swift packages differ:
    \(differences.joined(separator: "\n"))
    Give all three Package.swift the same packages, run `swift package resolve` in \
    third_party/swift_packages, copy its Package.resolved over the other two, and resolve in each of them too.
    """)
}
print("check_package_lists: \(own.count) packages, the same in all three modules")
