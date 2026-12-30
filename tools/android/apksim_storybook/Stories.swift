import Foundation

/// The Storybook's stories in its sidebar's order: the areas as Story.swift
/// lists them, each area's stories as its file does (as tools/proof does).
package func stories(in storybook: String) throws -> [String] {
    let index = try String(contentsOfFile: storybook + "/Story.swift", encoding: .utf8)
    guard let list = index.firstMatch(of: #/areas: \[StoryArea\] = \[([^\]]*)\]/#) else {
        throw StorybookError(description: "no areas list in \(storybook)/Story.swift")
    }
    let order = list.1.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    var areas: [String: [String]] = [:]
    let folder = storybook + "/stories"
    for name in try FileManager.default.contentsOfDirectory(atPath: folder) where name.hasSuffix(".swift") {
        let text = try String(contentsOfFile: folder + "/" + name, encoding: .utf8)
        guard let area = text.firstMatch(of: #/static let (\w+) = StoryArea\(/#) else { continue }
        areas[String(area.1)] = text.matches(of: #/(?m)^\s+"([a-z]+\.[a-z]+)", "[^"]+"/#).map { String($0.1) }
    }
    let found = order.flatMap { areas[$0] ?? [] }
    if found.isEmpty { throw StorybookError(description: "no stories found in \(storybook)") }
    return found
}

package struct StorybookError: Error, CustomStringConvertible {
    package let description: String
}
