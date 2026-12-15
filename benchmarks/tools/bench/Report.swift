// The results: results/<platform>.json, and the README's table (between its
// markers) from them.

import Foundation

struct Report {
    let root: String

    private func path(_ platform: Platform) -> String { "\(root)/results/\(platform.rawValue).json" }

    func load(_ platform: Platform) throws -> Results {
        try JSONDecoder().decode(Results.self, from: Data(contentsOf: URL(fileURLWithPath: path(platform))))
    }

    func save(_ results: Results) throws {
        try FileManager.default.createDirectory(atPath: "\(root)/results", withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(results).write(to: URL(fileURLWithPath: path(results.platform)))
    }

    /// The README's table, one per platform measured.
    func write() throws {
        var table = ""
        for platform in Platform.allCases {
            guard let results = try? load(platform) else { continue }
            table += "### \(platform == .android ? "Android" : "iOS") (\(results.device), \(results.date.prefix(10)))\n\n"
            table += "| App | Framework | Size | Download | Startup | Tap | Scroll | Open | Back | Search |\n"
            table += "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |\n"
            for app in AppName.allCases {
                for framework in Framework.allCases {
                    let subject = Subject(app: app, framework: framework)
                    guard let m = results.measurements[subject.label] else { continue }
                    let scroll = m.scrollJank.map {
                        platform == .android ? String(format: "%.1f%% janky", $0 * 100) : String(format: "%.1f ms/s", $0)
                    } ?? ""
                    table += "| \(app.rawValue) | \(framework.title) | \(megabytes(m.sizeBytes)) | \(megabytes(m.downloadBytes)) | \(ms(m.startupMs)) | \(ms(m.tapMs)) | \(scroll) | \(ms(m.openMs)) | \(ms(m.backMs)) | \(ms(m.searchMs)) |\n"
                }
            }
            table += "\n"
        }
        let readme = "\(root)/README.md"
        var text = try String(contentsOfFile: readme, encoding: .utf8)
        let begin = "<!-- results -->", end = "<!-- /results -->"
        guard let start = text.range(of: begin), let stop = text.range(of: end) else { return }
        text.replaceSubrange(start.upperBound..<stop.lowerBound, with: "\n" + table)
        try text.write(toFile: readme, atomically: true, encoding: .utf8)
    }

    private func ms(_ values: [Double]) -> String {
        guard let middle = median(values) else { return "" }
        return String(format: "%.0f ms", middle)
    }

    private func megabytes(_ bytes: Int?) -> String {
        guard let bytes else { return "" }
        return String(format: "%.1f MB", Double(bytes) / 1_000_000)
    }
}
