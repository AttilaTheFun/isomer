import XCTest

@MainActor
final class TextPackingTests: XCTestCase {
    func testInterleavedTextPacking() throws {
        guard ProcessInfo.processInfo.environment["ISO_TEST_TEXT_PACKING"] == "1" else {
            throw XCTSkip("Install bench-text-packing.ipa and set ISO_TEST_TEXT_PACKING=1")
        }
        let app = XCUIApplication(bundleIdentifier: "com.LoganShire.Isomer.Benchmarks.textpacking")
        app.launchArguments = ["-compare-text-packing"]
        app.launch()
        defer { app.terminate() }
        let result = app.staticTexts["packing-results"]
        guard result.waitForExistence(timeout: 240) else { return XCTFail("Missing packing results") }
        let csv = try XCTUnwrap(result.value as? String)
        let attachment = XCTAttachment(string: csv)
        attachment.name = "packing.csv"
        attachment.lifetime = .keepAlways
        add(attachment)
        var seen = Set<String>()
        for row in csv.split(separator: "\n").dropFirst() {
            let fields = row.split(separator: ",")
            guard fields.count == 11 else { return XCTFail("Incomplete row: \(row)") }
            let count = try XCTUnwrap(Int(fields[9]))
            let packed = try XCTUnwrap(Int(fields[10]))
            XCTAssertGreaterThan(count, 0)
            XCTAssertTrue((0...count).contains(packed))
            if fields[2] == "0" { XCTAssertEqual(packed, 0) }
            else if fields[1] != "article" { XCTAssertGreaterThan(packed, 0) }
            XCTAssertTrue(seen.insert(fields.prefix(3).joined(separator: ",")).inserted)
        }
        for pair in 0..<12 {
            for name in ["article", "short", "reflow"] {
                for mode in 0...1 { XCTAssertTrue(seen.contains("\(pair),\(name),\(mode)")) }
            }
        }
    }
}
