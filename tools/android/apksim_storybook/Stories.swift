import Foundation

/// The Storybook's stories in its sidebar's order: the areas as Story.swift
/// lists them, each area's stories as its file does (as tools/proof does).
/// The stories' code is marked by id (`// story: <id>`) for the pages that
/// show it: both must name the same ones, or a story would be left out unsaid.
package func stories(in storybook: String) throws -> [String] {
    let index = try String(contentsOfFile: storybook + "/Story.swift", encoding: .utf8)
    guard let list = index.firstMatch(of: #/areas: \[StoryArea\] = \[([^\]]*)\]/#) else {
        throw StorybookError(description: "no areas list in \(storybook)/Story.swift")
    }
    let order = list.1.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    var areas: [String: [String]] = [:]
    var marked: [String] = []
    let folder = storybook + "/stories"
    for name in try FileManager.default.contentsOfDirectory(atPath: folder) where name.hasSuffix(".swift") {
        let text = try String(contentsOfFile: folder + "/" + name, encoding: .utf8)
        marked += text.matches(of: #/(?m)^// story: (\S+)$/#).map { String($0.1) }
        guard let area = text.firstMatch(of: #/static let (\w+) = StoryArea\(/#) else { continue }
        areas[String(area.1)] = text.matches(of: #/\bStory\(\s*"([^"]+)", "[^"]+"/#).map { String($0.1) }
    }
    let found = order.flatMap { areas[$0] ?? [] }
    if found.isEmpty { throw StorybookError(description: "no stories found in \(storybook)") }
    if found.sorted() != marked.sorted() {
        let odd = Set(found).symmetricDifference(marked).sorted().joined(separator: ", ")
        throw StorybookError(description: "\(found.count) stories found, and the code of \(marked.count) marked: \(odd.isEmpty ? "one is there twice" : odd)")
    }
    return found
}

package struct StorybookError: Error, CustomStringConvertible {
    package let description: String
}
