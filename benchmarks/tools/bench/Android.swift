// Measuring on an Android phone: the app and the harness installed, then one
// `am instrument` runs the app's scenarios on the phone itself
// (//harness/android_bench, BenchScenarios.kt) and the results come back
// with `exec-out cat`. A phone leased from Nimbus (one adb call at a time)
// runs the same calls, and `--android-results` reads the files they pulled.

import Foundation

struct Adb {
    /// The phone's serial (`adb -s`), or nil for the one attached.
    let serial: String?

    @discardableResult
    func call(_ arguments: [String]) throws -> String {
        try run(["adb"] + (serial.map { ["-s", $0] } ?? []) + arguments)
    }

    @discardableResult
    func shell(_ command: String) throws -> String { try call(["shell", command]) }

    var model: String { (try? shell("getprop ro.product.model").trimmingCharacters(in: .whitespacesAndNewlines)) ?? "Android" }
}

struct AndroidBench {
    let adb: Adb
    let subject: Subject
    /// The harness APK (//harness/android_bench).
    let harness: String

    var package: String { subject.identifier }

    func install(_ apk: String) throws {
        try? adb.call(["uninstall", package])
        try adb.call(["install", "-r", "-g", apk])
        try adb.call(["install", "-r", "-g", "-t", harness])
        // Every app compiled ahead of time alike, as the earlier matrix did.
        try adb.shell("cmd package compile -m speed -f \(package)")
    }

    /// The harness's run of this app on the phone (`runs` measured
    /// interactions of each kind after `warmups`, `startups` cold starts,
    /// the app's scenarios or `scenarios`), its results saved under `tag`.
    /// Started without waiting (a whole run takes minutes, longer than one
    /// adb call should), then its results file waited for.
    func measure(runs: Int, warmups: Int, startups: Int, scenarios: [String]?, tag: String?,
                 keepFrames: Bool = false) throws -> Measurement {
        let file = "/sdcard/Android/media/dev.isomer.bench.harness/\(package)\(tag.map { ".\($0)" } ?? "").json"
        try adb.shell("rm -f \(file)")
        var extras = "-e package \(package) -e app \(subject.app.rawValue) -e runs \(runs) -e warmups \(warmups) -e startups \(startups)"
        if keepFrames { extras += " -e frames true" }
        if let scenarios { extras += " -e scenarios \(scenarios.joined(separator: ","))" }
        if let tag { extras += " -e tag \(tag)" }
        try adb.shell("am instrument \(extras) -e class dev.isomer.bench.harness.BenchScenarios "
            + "dev.isomer.bench.harness/androidx.test.runner.AndroidJUnitRunner")
        let deadline = Date().addingTimeInterval(40 * 60)
        while Date() < deadline {
            sleep(seconds: 10)
            if let json = try? adb.call(["exec-out", "cat", file]), json.hasPrefix("{") {
                return try Self.measurement(from: Data(json.utf8), name: package)
            }
            // The harness's process gone without its results: it failed.
            if (try? adb.shell("pidof dev.isomer.bench.harness"))?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? false {
                let crash = (try? adb.shell("logcat -d -b crash")) ?? ""
                throw CommandFailed(command: "am instrument \(package)", status: 1, output: crash)
            }
        }
        throw CommandFailed(command: "results of \(package)", status: 1, output: "none after 40 minutes")
    }

    /// A harness results file (BenchScenarios.kt) as a measurement.
    static func measurement(from data: Data, name: String) throws -> Measurement {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CommandFailed(command: "results of \(name)", status: 1, output: String(decoding: data, as: UTF8.self))
        }
        func numbers(_ key: String) -> [Double]? { (object[key] as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } }
        var measurement = Measurement()
        measurement.startupMs = numbers("startup") ?? []
        for interaction in Interaction.allCases {
            measurement[keyPath: interaction.latency] = numbers("\(interaction.key)LatencyMs")
            measurement[keyPath: interaction.work] = numbers("\(interaction.key)WorkMs")
            measurement[keyPath: interaction.idle] = numbers("\(interaction.key)IdleMsPerS")
            if let missed = object["\(interaction.key)Missed"] as? Int, missed > 0 {
                log("\(name): \(missed) \(interaction.key) interactions without a latency or a report")
            }
        }
        measurement.refreshMs = (object["refreshMs"] as? NSNumber)?.doubleValue
        measurement.scrollJank = (object["scrollJank"] as? NSNumber)?.doubleValue
        measurement.scrollFrames = (object["scrollFrames"] as? NSNumber)?.intValue
        return measurement
    }

    /// A results file another drove the phone for, from `directory`
    /// (`<package>[.<tag>].json`, as the harness names it).
    func read(from directory: String, tag: String?) throws -> Measurement {
        let path = "\(directory)/\(package)\(tag.map { ".\($0)" } ?? "").json"
        return try Self.measurement(from: Data(contentsOf: URL(fileURLWithPath: path)), name: package)
    }
}
