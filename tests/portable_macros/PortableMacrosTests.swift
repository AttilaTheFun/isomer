// Isomer's own SwiftUI code uses no @State or @Entry macro (BUILD.bazel).

import Foundation
import Testing

@Test func portableSourcesUseNoSwiftUIMacros() throws {
    let environment = ProcessInfo.processInfo.environment
    let root = URL(fileURLWithPath: try #require(environment["TEST_SRCDIR"])).appendingPathComponent("_main")
    let pattern = try Regex(#"^\s*@(State|Entry)\b"#).anchorsMatchLineEndings()
    var checked = 0
    var uses: [String] = []
    let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
    while let url = files?.nextObject() as? URL {
        guard url.pathExtension == "swift" else { continue }
        let text = try String(contentsOf: url, encoding: .utf8)
        checked += 1
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) where line.contains(pattern) {
            uses.append("\(url.path.replacingOccurrences(of: root.path + "/", with: "")): \(line)")
        }
    }
    #expect(checked > 50, "the portable sources were found (\(checked) files)")
    #expect(uses.isEmpty, "use @_PlainState, not the SwiftUI macros:\n\(uses.joined(separator: "\n"))")
}
