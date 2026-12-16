// The host view kinds Isomer's sources make, against IsomerHostViewKinds:
// each made kind is listed in exactly one sizing group (or matches one
// prefix family), and each listed kind is made somewhere.

import Foundation
import IsomerCore
import Testing

/// The directories of Isomer's sources that make host views (this test's data).
private let sourceDirectories = [
    "frameworks/photos_ui", "frameworks/quick_look", "shared/isomer_map_kit", "shared/swift_ui_core",
    "shared/swift_ui_extensions", "wasm/libraries/swift_ui",
]

/// The kinds made in Isomer's sources: literal ones (`kind: "picker"`,
/// `var kind: String { "video" }`) and prefixes of interpolated ones
/// (`var kind: String { "bridge:\(id)" }` gives "bridge:").
private func madeKinds() throws -> (literal: Set<String>, prefixes: Set<String>) {
    let root = (ProcessInfo.processInfo.environment["TEST_SRCDIR"] ?? ".") + "/"
        + (ProcessInfo.processInfo.environment["TEST_WORKSPACE"] ?? "_main") + "/"
    let literal = try NSRegularExpression(pattern: #"(?:\bkind: |var kind: String \{ )"([A-Za-z]+)""#)
    let prefixed = try NSRegularExpression(pattern: #"var kind: String \{ "([A-Za-z]+:)\\\("#)
    var kinds = Set<String>(), prefixes = Set<String>()
    for directory in sourceDirectories {
        let path = root + directory
        let files = try FileManager.default.contentsOfDirectory(atPath: path).filter { $0.hasSuffix(".swift") }
        #expect(!files.isEmpty, "no sources in \(path)")
        for file in files {
            let text = try String(contentsOfFile: path + "/" + file, encoding: .utf8)
            let range = NSRange(text.startIndex..., in: text)
            for match in literal.matches(in: text, range: range) {
                kinds.insert(String(text[Range(match.range(at: 1), in: text)!]))
            }
            for match in prefixed.matches(in: text, range: range) {
                prefixes.insert(String(text[Range(match.range(at: 1), in: text)!]))
            }
        }
    }
    return (kinds, prefixes)
}

@Suite struct HostViewKindsTests {
    @Test func everyKindIsomerMakesIsListedInOneGroup() throws {
        let made = try madeKinds()
        #expect(made.literal.count > 10, "the sources' kinds weren't found: \(made.literal)")
        for kind in made.literal {
            let groups = [IsomerHostViewKinds.keepHeight.contains(kind), IsomerHostViewKinds.fillHeight.contains(kind)]
            #expect(groups.filter { $0 }.count == 1, "host view kind \"\(kind)\" is made but not listed in exactly one of IsomerHostViewKinds' groups")
        }
        for prefix in made.prefixes {
            let families = IsomerHostViewKinds.keepHeightPrefixes + IsomerHostViewKinds.fillHeightPrefixes
            #expect(families.contains(prefix), "host view kinds \"\(prefix)…\" are made but their prefix isn't listed")
        }
    }

    @Test func everyListedKindIsMadeSomewhere() throws {
        let made = try madeKinds()
        for kind in IsomerHostViewKinds.keepHeight.union(IsomerHostViewKinds.fillHeight) {
            #expect(made.literal.contains(kind), "IsomerHostViewKinds lists \"\(kind)\", which no source makes")
        }
        for prefix in IsomerHostViewKinds.keepHeightPrefixes + IsomerHostViewKinds.fillHeightPrefixes {
            #expect(made.prefixes.contains(prefix), "IsomerHostViewKinds lists \"\(prefix)\", which no source makes")
        }
    }

    @Test func anAppsOwnKindFillsAndIsomersControlsKeepTheirHeight() {
        #expect(!IsomerHostViewKinds.isIsomers("mapSurface"))
        #expect(!hostViewKeepsItsHeight("mapSurface"), "an app's own kind fills")
        #expect(hostViewKeepsItsHeight("picker"))
        #expect(hostViewKeepsItsHeight("android:EditText"))
        #expect(!hostViewKeepsItsHeight("video"))
        #expect(!hostViewKeepsItsHeight("bridge:7"))
    }
}
