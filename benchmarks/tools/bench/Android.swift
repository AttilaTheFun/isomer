// Measuring on an Android phone: the app and the harness installed, then one
// `am instrument` runs the app's scenarios on the phone itself
// (//harness/android_bench, BenchScenarios.kt) and the results come back
// with `exec-out cat`. A phone leased from Nimbus (one adb call at a time)
// runs the same three calls.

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

    func measure(_ measurement: inout Measurement) throws {
        let output = try adb.shell(
            "am instrument -w -e package \(package) -e app \(subject.app.rawValue) -e class dev.isomer.bench.harness.BenchScenarios "
                + "dev.isomer.bench.harness/androidx.test.runner.AndroidJUnitRunner")
        guard output.contains("OK (") else { throw CommandFailed(command: "am instrument \(package)", status: 1, output: output) }
        let json = try adb.call(["exec-out", "cat", "/sdcard/Android/media/dev.isomer.bench.harness/\(package).json"])
        guard let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw CommandFailed(command: "results of \(package)", status: 1, output: json)
        }
        measurement.startupMs = object["startup"] as? [Double] ?? []
        measurement.tapMs = object["tap"] as? [Double] ?? []
        measurement.openMs = object["open"] as? [Double] ?? []
        measurement.backMs = object["back"] as? [Double] ?? []
        measurement.searchMs = object["search"] as? [Double] ?? []
        measurement.scrollJank = object["scrollJank"] as? Double
        measurement.scrollFrames = object["scrollFrames"] as? Int
    }
}
