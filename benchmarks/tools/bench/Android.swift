// Measuring on an Android phone over adb, the same for every framework's app
// (benchmarks/README.md): cold starts with `am start -W` to the host's
// reportFullyDrawn, the scenarios' inputs with `input`, their latencies from
// the bench host's logcat lines, and scrolling from the frames SurfaceFlinger
// presented for the app's layer.

import Foundation

struct Adb {
    /// The phone's serial (`adb -s`), or nil for the one attached.
    let serial: String?

    func call(_ arguments: [String]) throws -> String {
        try run(["adb"] + (serial.map { ["-s", $0] } ?? []) + arguments)
    }

    func shell(_ command: String) throws -> String { try call(["shell", command]) }

    var model: String { (try? shell("getprop ro.product.model").trimmingCharacters(in: .whitespacesAndNewlines)) ?? "Android" }
}

struct AndroidBench {
    let adb: Adb
    let subject: Subject

    var package: String { subject.identifier }

    func install(_ apk: String) throws {
        _ = try? adb.call(["uninstall", package])
        try adb.call(["install", "-r", "-g", apk])
        // Every app compiled ahead of time alike, as the earlier matrix did.
        try adb.shell("cmd package compile -m speed -f \(package)")
    }

    private var launcher: String {
        get throws {
            let resolved = try adb.shell("cmd package resolve-activity --brief -c android.intent.category.LAUNCHER \(package)")
            guard let line = resolved.split(separator: "\n").last(where: { $0.contains("/") }) else {
                throw CommandFailed(command: "resolve-activity \(package)", status: 1, output: resolved)
            }
            return String(line).trimmingCharacters(in: .whitespaces)
        }
    }

    /// The bench host's lines since the last clear: kind → milliseconds.
    private func benchLines() throws -> [(String, Double)] {
        let lines = try adb.call(["logcat", "-d", "-s", "Bench:I"])
        return lines.split(separator: "\n").compactMap { line in
            // "12-15 06:10:00.123  1234  1234 I Bench   : tap 12345"
            guard let tag = line.range(of: " Bench"), let colon = line[tag.upperBound...].range(of: ": ") else { return nil }
            let parts = line[colon.upperBound...].split(separator: " ")
            guard parts.count >= 2, let micros = Double(parts[parts.count - 1]) else { return nil }
            return (String(parts[parts.count - 2]), micros / 1000)
        }
    }

    private func clearLog() throws { try adb.call(["logcat", "-c"]) }

    private func waitFor(_ kind: String, count: Int, timeout: Double = 10) throws -> [Double] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let found = try benchLines().filter { $0.0 == kind }.map(\.1)
            if found.count >= count { return found }
            sleep(seconds: 0.2)
        }
        return try benchLines().filter { $0.0 == kind }.map(\.1)
    }

    /// Cold starts: the process stopped, then started, to the host's
    /// reportFullyDrawn ("Fully drawn … +Nms").
    func startups(_ runs: Int) throws -> [Double] {
        let activity = try launcher
        var times: [Double] = []
        _ = try adb.shell("am start -W -n \(activity)")  // a first launch, unmeasured
        sleep(seconds: 2)
        for _ in 0..<runs {
            try adb.shell("am force-stop \(package)")
            sleep(seconds: 1)
            try clearLog()
            _ = try adb.shell("am start -W -n \(activity)")
            let deadline = Date().addingTimeInterval(15)
            var drawn: Double?
            while drawn == nil, Date() < deadline {
                let log = try adb.call(["logcat", "-d", "-s", "ActivityTaskManager:I"])
                drawn = log.split(separator: "\n").reversed().compactMap { line -> Double? in
                    guard line.contains("Fully drawn"), line.contains(package),
                          let plus = line.range(of: "+", options: .backwards) else { return nil }
                    return parseDuration(String(line[plus.upperBound...]))
                }.first
                if drawn == nil { sleep(seconds: 0.2) }
            }
            if let drawn { times.append(drawn) }
        }
        return times
    }

    /// Launches the app and waits for its first content.
    func launch() throws {
        try adb.shell("am force-stop \(package)")
        try clearLog()
        _ = try adb.shell("am start -W -n \(try launcher)")
        _ = try waitFor("ready", count: 1)
        sleep(seconds: 1)
    }

    /// The tap counter's button, 20 times.
    func taps(_ count: Int = 20) throws -> [Double] {
        try launch()
        let button = try find(text: "Tap me")
        try clearLog()
        for _ in 0..<count {
            try adb.shell("input tap \(button.x) \(button.y)")
            sleep(seconds: 0.5)
        }
        return try waitFor("tap", count: count)
    }

    /// A contact opened and closed, `count` times.
    func navigation(_ count: Int = 10) throws -> (open: [Double], back: [Double]) {
        try launch()
        // The first row: just below the search field (no suggestions while
        // it is empty), whatever each framework's row height.
        let field = try bounds(text: "Search")
        let row = Point(x: field.x, y: field.bottom + Int(40 * (try density())))
        try clearLog()
        for _ in 0..<count {
            try adb.shell("input tap \(row.x) \(row.y)")
            sleep(seconds: 1.2)
            try adb.shell("input keyevent KEYCODE_BACK")
            sleep(seconds: 1.2)
        }
        return (try waitFor("open", count: count), try waitFor("back", count: count))
    }

    /// Queries typed a key at a time.
    func searches(_ queries: [String] = ["ma", "lee", "sar"]) throws -> [Double] {
        try launch()
        let field = try find(text: "Search")
        try adb.shell("input tap \(field.x) \(field.y)")
        sleep(seconds: 1)
        try clearLog()
        var typed = 0
        for query in queries {
            for character in query.uppercased() {
                try adb.shell("input keyevent KEYCODE_\(character)")
                typed += 1
                sleep(seconds: 0.6)
            }
            for _ in query {
                try adb.shell("input keyevent KEYCODE_DEL")
                sleep(seconds: 0.6)
            }
        }
        // Each key and each delete is a search.
        return try waitFor("search", count: typed * 2, timeout: 15)
    }

    /// The list flung `count` times: the share of the frames SurfaceFlinger
    /// presented for the app's layer that took longer than one refresh.
    func scrolling(_ count: Int = 10) throws -> (jank: Double, frames: Int) {
        try launch()
        let size = try screenSize()
        guard let layer = try appLayer() else { throw CommandFailed(command: "SurfaceFlinger --list", status: 1, output: "no layer for \(package)") }
        var intervals: [Double] = []
        var refresh = 1000.0 / 60
        for index in 0..<count {
            _ = try adb.shell("dumpsys SurfaceFlinger --latency-clear '\(layer)'")
            let (from, to) = index % 2 == 0 ? (size.height * 4 / 5, size.height / 5) : (size.height / 5, size.height * 4 / 5)
            try adb.shell("input swipe \(size.width / 2) \(from) \(size.width / 2) \(to) 120")
            sleep(seconds: 2)
            let latency = try adb.shell("dumpsys SurfaceFlinger --latency '\(layer)'").split(separator: "\n")
            if let period = latency.first.flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }), period > 0 {
                refresh = period / 1_000_000
            }
            let presents = latency.dropFirst().compactMap { line -> Double? in
                let columns = line.split(separator: "\t")
                guard columns.count == 3, let present = Double(columns[1]), present > 0, present < 9e18 else { return nil }
                return present / 1_000_000
            }
            intervals += zip(presents.dropFirst(), presents).map { $0 - $1 }.filter { $0 < 500 }
        }
        let janky = intervals.filter { $0 > refresh * 1.5 }.count
        return (intervals.isEmpty ? 0 : Double(janky) / Double(intervals.count), intervals.count + count)
    }

    // MARK: The screen

    struct Point { let x: Int; let y: Int }

    struct Bounds { let x: Int; let y: Int; let bottom: Int }

    /// Pixels a dp.
    private func density() throws -> Double {
        let output = try adb.shell("wm density")
        let numbers = output.split(whereSeparator: { !$0.isNumber }).compactMap { Double($0) }
        return (numbers.last ?? 420) / 160
    }

    private func screenSize() throws -> (width: Int, height: Int) {
        let output = try adb.shell("wm size")
        let numbers = output.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard numbers.count >= 2 else { return (1080, 2400) }
        return (numbers[numbers.count - 2], numbers[numbers.count - 1])
    }

    private func appLayer() throws -> String? {
        let layers = try adb.shell("dumpsys SurfaceFlinger --list").split(separator: "\n").map(String.init)
        let candidates = layers.filter { $0.contains(package) }
        // The app's own surface: a SurfaceView (Flutter's) over the window's.
        return candidates.first { $0.contains("SurfaceView") && !$0.contains("Background") }
            ?? candidates.first { !$0.contains("Background") }
    }

    private func find(text: String) throws -> Point {
        let found = try bounds(text: text)
        return Point(x: found.x, y: found.y)
    }

    /// The first element whose text, description or hint is `text`: its
    /// center and its bottom edge.
    private func bounds(text: String? = nil, textPrefix: String? = nil) throws -> Bounds {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            _ = try? adb.shell("uiautomator dump /sdcard/bench.xml")
            let xml = try adb.shell("cat /sdcard/bench.xml")
            for node in xml.components(separatedBy: "<node ").dropFirst() {
                let label = attribute("text", in: node) ?? ""
                let description = attribute("content-desc", in: node) ?? ""
                let hint = attribute("hint", in: node) ?? ""
                let matches = [label, description, hint].contains { value in
                    if let text, value == text { return true }
                    if let textPrefix, !textPrefix.isEmpty, value.hasPrefix(textPrefix) { return true }
                    return false
                }
                guard matches, let bounds = attribute("bounds", in: node) else { continue }
                let numbers = bounds.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                guard numbers.count == 4 else { continue }
                return Bounds(x: (numbers[0] + numbers[2]) / 2, y: (numbers[1] + numbers[3]) / 2, bottom: numbers[3])
            }
            sleep(seconds: 0.5)
        }
        throw CommandFailed(command: "find \(text ?? textPrefix ?? "")", status: 1, output: "not on screen")
    }

    private func attribute(_ name: String, in node: String) -> String? {
        guard let start = node.range(of: " \(name)=\"") ?? (node.hasPrefix("\(name)=\"") ? node.range(of: "\(name)=\"") : nil),
              let end = node[start.upperBound...].firstIndex(of: "\"") else { return nil }
        return String(node[start.upperBound..<end])
    }
}

/// "1s234ms", "456ms" (ActivityTaskManager's durations) in milliseconds.
func parseDuration(_ text: String) -> Double? {
    var total = 0.0
    var number = ""
    var found = false
    let characters = Array(text)
    var index = 0
    while index < characters.count {
        let character = characters[index]
        if character.isNumber {
            number.append(character)
        } else if character == "m", index + 1 < characters.count, characters[index + 1] == "s" {
            total += Double(number) ?? 0
            number = ""
            found = true
            index += 1
        } else if character == "s" {
            total += (Double(number) ?? 0) * 1000
            number = ""
            found = true
        } else if !number.isEmpty || found {
            break
        }
        index += 1
    }
    return found ? total : nil
}
