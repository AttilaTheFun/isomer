// The results: results/<platform>.json, and the README's tables (between its
// markers) from them: medians with their bootstrap 95% confidence intervals,
// the interleaved comparisons' differences, and the A/A noise floors.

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

    /// The README's tables, one set per platform measured.
    func write() throws {
        var text = ""
        for platform in Platform.allCases {
            guard let results = try? load(platform) else { continue }
            text += "### \(platform == .android ? "Android" : "iOS") (\(results.device), \(results.date.prefix(10)))\n\n"
            let subjects = AppName.allCases.flatMap { app in
                Framework.allCases.compactMap { framework -> (Subject, Measurement)? in
                    let subject = Subject(app: app, framework: framework)
                    return results.measurements[subject.label].map { (subject, $0) }
                }
            }
            if subjects.contains(where: { $0.1.hasInteractions }) {
                text += table(subjects, platform: platform)
            } else {
                text += legacyTable(subjects, platform: platform)
            }
            text += comparisons(results.comparisons ?? [])
            for note in results.notes ?? [] { text += note + "\n\n" }
        }
        let readme = "\(root)/README.md"
        var readmeText = try String(contentsOfFile: readme, encoding: .utf8)
        let begin = "<!-- results -->", end = "<!-- /results -->"
        guard let start = readmeText.range(of: begin), let stop = readmeText.range(of: end) else { return }
        readmeText.replaceSubrange(start.upperBound..<stop.lowerBound, with: "\n" + text)
        try readmeText.write(toFile: readme, atomically: true, encoding: .utf8)
    }

    /// An interaction's quiet window busier than the app's quietest
    /// interaction's by more than this (ms of CPU a second) wasn't quiet.
    static let notQuiet = 50.0

    // MARK: Tables

    /// Size, startup and scrolling; then each interaction's latency and work.
    private func table(_ subjects: [(Subject, Measurement)], platform: Platform) -> String {
        var text = "| App | Framework | Size | Download | Startup | Scroll |\n"
        text += "| --- | --- | ---: | ---: | ---: | ---: |\n"
        for (subject, m) in subjects {
            text += "| \(subject.app.rawValue) | \(subject.framework.title) "
                + "| \(note(m, "Size") ?? megabytes(m.sizeBytes)) | \(note(m, "Download") ?? megabytes(m.downloadBytes)) "
                + "| \(note(m, "Startup") ?? estimate(m.startupMs)) | \(note(m, "Scroll") ?? scroll(m)) |\n"
        }
        text += "\nLatency (from the input to the first frame after the app's report reaching the display) and work "
            + "(the process's CPU time over the interaction, less its quiet rate): medians, [95% confidence intervals], "
            + "interquartile ranges, and the latency in frames. \"Not quiet\": the app was still busy in the quiet window "
            + "(its median CPU rate there, against its quietest interaction's), so the work isn't measured.\n\n"
        text += "| App | Framework | Interaction | Latency | Frames | IQR | Work | IQR | Runs |\n"
        text += "| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |\n"
        for (subject, m) in subjects {
            // The app's own quiet rate: its quietest interaction's.
            let quiet = Interaction.allCases.compactMap { median(m[keyPath: $0.idle] ?? []) }.min()
            for interaction in Interaction.allCases {
                let latency = m[keyPath: interaction.latency] ?? [], work = m[keyPath: interaction.work] ?? []
                if latency.isEmpty && work.isEmpty && note(m, interaction.title) == nil { continue }
                if let note = note(m, interaction.title) {
                    text += "| \(subject.app.rawValue) | \(subject.framework.title) | \(interaction.title) | \(note) | | | | | |\n"
                    continue
                }
                let l = bootstrapMedian(latency), w = bootstrapMedian(work)
                let frames = l.flatMap { l in m.refreshMs.map { String(format: "%.1f", l.median / $0) } } ?? ""
                // Work whose quiet window wasn't quiet (the app still busy
                // 1.5 s after its report) is no measure of the interaction.
                var workCells = "\(interval(w)) | \(milliseconds(w?.interquartileRange))"
                if let idle = median(m[keyPath: interaction.idle] ?? []), let quiet, idle - quiet > Self.notQuiet {
                    workCells = String(format: "not quiet (%.0f ms/s) | ", idle)
                }
                text += "| \(subject.app.rawValue) | \(subject.framework.title) | \(interaction.title) "
                    + "| \(interval(l)) | \(frames) | \(milliseconds(l?.interquartileRange)) "
                    + "| \(workCells) | \(max(latency.count, work.count)) |\n"
            }
        }
        return text + "\n"
    }

    /// Results measured before latency and work: the frame-aligned times.
    private func legacyTable(_ subjects: [(Subject, Measurement)], platform: Platform) -> String {
        var text = "| App | Framework | Size | Download | Startup | Tap† | Scroll | Open† | Back† | Search |\n"
        text += "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |\n"
        for (subject, m) in subjects {
            let cells = [
                note(m, "Size") ?? megabytes(m.sizeBytes), note(m, "Download") ?? megabytes(m.downloadBytes),
                note(m, "Startup") ?? ms(m.startupMs), note(m, "Tap") ?? ms(m.tapMs ?? []), note(m, "Scroll") ?? scroll(m),
                note(m, "Open") ?? ms(m.openMs ?? []), note(m, "Back") ?? ms(m.backMs ?? []), note(m, "Search") ?? ms(m.searchMs ?? []),
            ]
            text += "| \(subject.app.rawValue) | \(subject.framework.title) | " + cells.joined(separator: " | ") + " |\n"
        }
        text += """

            † Frame-aligned (host timing), not comparable across frameworks: measured
            before the hosts timed latency to the presented frame and work. The host
            started its clock when the touch ended and stopped it at the first display
            frame callback after the app reported the change, so these say which frame
            the change was reported in (one frame is 16.7 ms), not what it cost or when
            it reached the screen.


            """
        return text
    }

    /// Each interleaved comparison's B − A with its interval, and the A/A
    /// runs' noise floors.
    private func comparisons(_ comparisons: [Comparison]) -> String {
        guard !comparisons.isEmpty else { return "" }
        var text = "Interleaved comparisons (B − A: the difference of the medians, [its 95% confidence interval]). "
            + "A difference is shown where its interval excludes 0 and it is larger than the metric's noise floor "
            + "(below): the interval pools the rounds' runs, so it misses what varies from one round to the next.\n\n"
        text += "| App | A | B | Rounds | Metric | A | B | B − A |\n"
        text += "| --- | --- | --- | ---: | --- | ---: | ---: | ---: |\n"
        var floors: [String: [Double]] = [:]
        for comparison in comparisons {
            for (name, a, b) in metrics(comparison) {
                guard let difference = bootstrapDifference(a, b) else { continue }
                text += "| \(comparison.app.rawValue) | \(comparison.a.title) | \(comparison.isNoiseFloor ? "\(comparison.b.title) (A/A)" : comparison.b.title) "
                    + "| \(comparison.rounds) | \(name) | \(milliseconds(median(a))) | \(milliseconds(median(b))) "
                    + "| \(signed(difference.median)) [\(signed(difference.low)), \(signed(difference.high))] |\n"
                if comparison.isNoiseFloor {
                    floors[name, default: []].append(max(abs(difference.low), abs(difference.high)))
                }
            }
        }
        if !floors.isEmpty {
            text += "\nNoise floor (A/A: the same app as both sides; the larger end of its B − A interval, "
                + "the smallest difference these runs can tell from none):\n\n"
            text += "| Metric | Noise floor |\n| --- | ---: |\n"
            for name in floors.keys.sorted() {
                text += "| \(name) | ±\(milliseconds(floors[name]!.max())) |\n"
            }
        }
        return text + "\n"
    }

    /// A comparison's metrics with both sides' runs.
    private func metrics(_ comparison: Comparison) -> [(String, [Double], [Double])] {
        var list: [(String, [Double], [Double])] = [("Startup", comparison.aRuns.startupMs, comparison.bRuns.startupMs)]
        for interaction in Interaction.allCases {
            list.append(("\(interaction.title) latency", comparison.aRuns[keyPath: interaction.latency] ?? [],
                         comparison.bRuns[keyPath: interaction.latency] ?? []))
            list.append(("\(interaction.title) work", comparison.aRuns[keyPath: interaction.work] ?? [],
                         comparison.bRuns[keyPath: interaction.work] ?? []))
        }
        return list.filter { !$0.1.isEmpty && !$0.2.isEmpty }
    }

    // MARK: Cells

    private func note(_ m: Measurement, _ column: String) -> String? { m.notes?[column] }

    private func scroll(_ m: Measurement) -> String {
        m.scrollJank.map { String(format: "%.1f%% janky", $0 * 100) } ?? ""
    }

    /// "41 ms [38, 44]".
    private func estimate(_ values: [Double]) -> String { interval(bootstrapMedian(values)) }

    private func interval(_ estimate: Estimate?) -> String {
        guard let estimate else { return "" }
        let digits = estimate.median < 10 ? 1 : 0
        func f(_ value: Double) -> String { String(format: "%.\(digits)f", value) }
        return "\(f(estimate.median)) ms [\(f(estimate.low)), \(f(estimate.high))]"
    }

    private func milliseconds(_ value: Double?) -> String {
        guard let value else { return "" }
        return String(format: abs(value) < 10 ? "%.1f ms" : "%.0f ms", value)
    }

    private func signed(_ value: Double) -> String { String(format: abs(value) < 10 ? "%+.1f" : "%+.0f", value) }

    private func ms(_ values: [Double]) -> String {
        guard let middle = median(values) else { return "" }
        return String(format: "%.0f ms", middle)
    }

    private func megabytes(_ bytes: Int?) -> String {
        guard let bytes else { return "" }
        return String(format: "%.1f MB", Double(bytes) / 1_000_000)
    }
}
