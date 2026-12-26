import Testing

@Suite struct SiteTests {
    let module: [UInt8] = [0, 0x61, 0x73, 0x6D, 1, 0, 0, 0]

    @Test func twoSplitsOfOneModuleAreTwoBuilds() {
        let one = buildID(of: module, split: "1\n4\n5\n"), other = buildID(of: module, split: "1\n4\n\n2\n5\n")
        #expect(one != other)
        #expect(one == buildID(of: module, split: "1\n4\n5\n"))
        #expect(one != buildID(of: module + [0], split: "1\n4\n5\n"))
        #expect(one.count == 16)
        #expect(stamp("123", split: one) != stamp("123", split: other))
        #expect(stamp("123", split: one) != stamp("124", split: one))
    }

    @Test func everyAddressOfTheSiteGetsTheNewStamp() {
        let page = #"<link href="./app.wasm?v=123"><script src="./main.js?v=123"></script><a href="/x?v=1234">"#
        #expect(stamp(in: page) == "123")
        #expect(restamped(page, from: "123", to: "77")
            == #"<link href="./app.wasm?v=77"><script src="./main.js?v=77"></script><a href="/x?v=1234">"#)
        #expect(stamp(in: "no address") == nil)
        let new = stamp("123", split: "00")
        #expect(Array(new.utf8).filter { !(48...57).contains($0) } == []) // digits, as prerender.mjs reads one
    }
}
