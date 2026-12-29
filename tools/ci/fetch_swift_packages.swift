// The Swift packages of the Bazel module in the current directory, all got
// ready at the same time.
//
//   swift <isomer>/tools/ci/fetch_swift_packages.swift
//
// A build asks for one, isomer's own, and rules_swift_package_manager reads a
// file of each package it depends on before it goes on: each one is
// downloaded and read before the next is asked for. With nothing kept that
// took 40 s on Linux against 6 s here, and most of the three minutes a Mac's
// first build spent before it compiled anything. Naming them all does the
// same work at once, into the same repositories. A head start only: a build
// gets by itself whatever isn't there.

import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("fetch_swift_packages: \(message)\n".utf8))
    exit(1)
}

struct Resolved: Decodable {
    struct Pin: Decodable { let identity: String }
    let pins: [Pin]
}

let list = "third_party/swift_packages/Package.resolved"
guard let data = FileManager.default.contents(atPath: list), let resolved = try? JSONDecoder().decode(Resolved.self, from: data) else {
    fail("no \(list) to read in \(FileManager.default.currentDirectoryPath)")
}
// The repositories as rules_swift_package_manager names them; isomer's own
// package is taken by path, so it isn't pinned.
let repositories = (["isomer"] + resolved.pins.map(\.identity)).map {
    let name = $0.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
    return "--repo=@@rules_swift_package_manager++swift_deps+swiftpkg_\(name)"
}
// Bazel in this process' place: a server it starts outlives it.
var arguments = (["bazel", "fetch"] + repositories).map { strdup($0) } + [nil]
execvp("bazel", &arguments)
fail("bazel: \(String(cString: strerror(errno)))")
