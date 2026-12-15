// Isomer's committed version, which is the next release's (AGENTS.md,
// "Versions"): `module(version = …)` in MODULE.bazel and the platform
// modules (android/module, android/maven_module, apple/module), each one's
// and the examples' `bazel_dep` on them, and the Storybook's own (its
// Info.plists' CFBundleShortVersionString, Android's version_name, the web
// page's isomer-version). A release's run builds this version and its tag
// is cut at the commit that has it, so the tag's MODULE.bazel says the
// release's version.
//
//   swift tools/ci/bump_version.swift <version>   # every place moved to it
//   swift tools/ci/bump_version.swift --check     # every place the same (CI)
//   swift tools/ci/bump_version.swift --print     # the committed version
//
// A version is MAJOR.MINOR.N, N from 1 (the line's first release). The
// places are found by what is written there, so a place added without a
// rule here fails --check by having no version at all.

import Foundation

struct Place {
    let file: String
    /// The line the version is on, and the version in it.
    let pattern: String
    /// Only within the file's `module(` call (MODULE.bazel has other
    /// `version = ` lines).
    var inModule = false
}

/// Every place the committed version is written: the file, and a regular
/// expression whose one group is the version.
let places: [Place] = [
    // The modules' own versions: module( … version = "…" on its own line,
    // which these files keep within their module() calls.
    Place(file: "MODULE.bazel", pattern: #"^    version = "([^"]+)",$"#, inModule: true),
    Place(file: "android/module/MODULE.bazel", pattern: #"^    version = "([^"]+)",$"#, inModule: true),
    Place(file: "android/maven_module/MODULE.bazel", pattern: #"^    version = "([^"]+)",$"#, inModule: true),
    Place(file: "apple/module/MODULE.bazel", pattern: #"^    version = "([^"]+)",$"#, inModule: true),
    Place(file: "frameworks/module/MODULE.bazel", pattern: #"^    version = "([^"]+)",$"#, inModule: true),
    // Their dependencies on each other, and the examples' on them.
    Place(file: "MODULE.bazel", pattern: #"bazel_dep\(name = "isomer_android", version = "([^"]+)""#),
    Place(file: "MODULE.bazel", pattern: #"bazel_dep\(name = "isomer_android_maven", version = "([^"]+)""#),
    Place(file: "MODULE.bazel", pattern: #"bazel_dep\(name = "isomer_frameworks", version = "([^"]+)""#),
    Place(file: "android/module/MODULE.bazel", pattern: #"bazel_dep\(name = "isomer", version = "([^"]+)"\)"#),
    Place(file: "android/maven_module/MODULE.bazel", pattern: #"bazel_dep\(name = "isomer", version = "([^"]+)"\)"#),
    Place(file: "apple/module/MODULE.bazel", pattern: #"bazel_dep\(name = "isomer", version = "([^"]+)"\)"#),
    Place(file: "examples/MODULE.bazel", pattern: #"bazel_dep\(name = "isomer", version = "([^"]+)"\)"#),
    Place(file: "examples/MODULE.bazel", pattern: #"bazel_dep\(name = "isomer_android", version = "([^"]+)"\)"#),
    Place(file: "examples/MODULE.bazel", pattern: #"bazel_dep\(name = "isomer_android_maven", version = "([^"]+)"\)"#),
    Place(file: "examples/MODULE.bazel", pattern: #"bazel_dep\(name = "isomer_apple", version = "([^"]+)"\)"#),
    Place(file: "examples/MODULE.bazel", pattern: #"bazel_dep\(name = "isomer_frameworks", version = "([^"]+)"\)"#),
    Place(file: "benchmarks/MODULE.bazel", pattern: #"bazel_dep\(name = "isomer", version = "([^"]+)"\)"#),
    Place(file: "benchmarks/MODULE.bazel", pattern: #"bazel_dep\(name = "isomer_android", version = "([^"]+)"\)"#),
    Place(file: "benchmarks/MODULE.bazel", pattern: #"bazel_dep\(name = "isomer_android_maven", version = "([^"]+)"\)"#),
    Place(file: "benchmarks/MODULE.bazel", pattern: #"bazel_dep\(name = "isomer_apple", version = "([^"]+)"\)"#),
    Place(file: "benchmarks/MODULE.bazel", pattern: #"bazel_dep\(name = "isomer_frameworks", version = "([^"]+)"\)"#),
    // The Storybook's.
    Place(file: "examples/isomer/apple/storybook_ios_application/Info.plist", pattern: #"^    <string>([0-9][^<]*)</string>$"#),
    Place(file: "examples/isomer/apple/storybook_macos_application/Info.plist", pattern: #"^    <string>([0-9][^<]*)</string>$"#),
    Place(file: "examples/isomer/android/storybook_android_application/BUILD.bazel", pattern: #"version_name = "([^"]+)""#),
    Place(file: "examples/isomer/web/storybook_web_application/index.html", pattern: #"<meta name="isomer-version" content="([^"]+)">"#),
]

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("bump_version: \(message)\n".utf8))
    exit(1)
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

func isVersion(_ text: String) -> Bool {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return false }
    return Int(parts[2])! >= 1
}

/// The Info.plists' version is the <string> after CFBundleShortVersionString:
/// the line after the key's.
func lines(of file: String) -> [String] {
    guard let text = try? String(contentsOf: root.appendingPathComponent(file), encoding: .utf8) else {
        fail("can't read \(file)")
    }
    return text.components(separatedBy: "\n")
}

/// Each place's line index and version.
func found(_ place: Place) -> [(line: Int, version: String, range: Range<String.Index>)] {
    let regex = try! NSRegularExpression(pattern: place.pattern)
    var result: [(Int, String, Range<String.Index>)] = []
    let all = lines(of: place.file)
    var inModule = false
    for (index, line) in all.enumerated() {
        if line.hasPrefix("module(") { inModule = true }
        defer { if inModule, line.hasPrefix(")") { inModule = false } }
        if place.inModule && !inModule { continue }
        if place.file.hasSuffix("Info.plist"), index == 0 || !all[index - 1].contains("<key>CFBundleShortVersionString</key>") {
            continue
        }
        let range = NSRange(line.startIndex..., in: line)
        if let match = regex.firstMatch(in: line, range: range), let group = Range(match.range(at: 1), in: line) {
            result.append((index, String(line[group]), group))
        }
    }
    return result
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 1 else { fail("usage: bump_version.swift <version> | --check | --print") }

// Every place and what it says.
var versions: [(place: Place, version: String)] = []
for place in places {
    let matches = found(place)
    guard matches.count == 1 else {
        fail("\(place.file): \(matches.count) versions where /\(place.pattern)/ expects one")
    }
    versions.append((place, matches[0].version))
}
let committed = versions[0].version

switch arguments[0] {
case "--print":
    print(committed)
case "--check":
    var bad = false
    for (place, version) in versions where version != committed {
        FileHandle.standardError.write(Data("bump_version: \(place.file) says \(version), MODULE.bazel \(committed)\n".utf8))
        bad = true
    }
    if !isVersion(committed) {
        fail("the committed version, \(committed), is not MAJOR.MINOR.N with N from 1 (the next release's)")
    }
    if bad { fail("the committed versions differ: swift tools/ci/bump_version.swift <version> moves them together") }
    print("bump_version: \(committed) in all \(places.count) places")
case let version:
    guard isVersion(version) else { fail("\(version) is not MAJOR.MINOR.N with N from 1") }
    var files: [String: [String]] = [:]
    for place in places {
        var content = files[place.file] ?? lines(of: place.file)
        for (index, _, range) in found(place) {
            var line = content[index]
            // The same line as read (a file's places are on separate lines).
            let start = line.distance(from: line.startIndex, to: range.lowerBound)
            let end = line.distance(from: line.startIndex, to: range.upperBound)
            let lower = line.index(line.startIndex, offsetBy: start), upper = line.index(line.startIndex, offsetBy: end)
            line.replaceSubrange(lower..<upper, with: version)
            content[index] = line
        }
        files[place.file] = content
    }
    for (file, content) in files {
        try! content.joined(separator: "\n").write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
    }
    print("bump_version: \(committed) → \(version) in \(places.count) places")
}
