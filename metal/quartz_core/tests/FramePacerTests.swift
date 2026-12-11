// CAFramePacer, which decides which display frames a CAMetalDisplayLink with
// a maximum frame rate takes: the rate asked for comes out at each display
// rate, from the frames' timestamps alone.

import QuartzCore
import Testing

/// How many of `seconds` worth of display frames at `hertz` the pacer takes
/// for `maximum` a second, with the timestamps a little jittered as a
/// browser's are.
private func taken(hertz: Double, maximum: Double, seconds: Double = 10) -> Int {
    var pacer = CAFramePacer()
    let frames = Int(hertz * seconds)
    var count = 0
    for index in 0..<frames {
        let jitter = Double((index * 7919) % 11 - 5) / 10_000 // ±0.5 ms
        if pacer.shouldFire(at: 100 + Double(index) / hertz + jitter, maximum: maximum) { count += 1 }
    }
    return count
}

@Suite struct FramePacerTests {
    @Test(arguments: [60.0, 75.0, 120.0, 144.0])
    func thirtyASecondAtEachDisplayRate(hertz: Double) {
        let count = taken(hertz: hertz, maximum: 30)
        #expect(abs(count - 300) <= 3, "\(count) frames in 10 s at \(hertz) Hz for 30 a second")
    }

    @Test(arguments: [60.0, 75.0, 120.0, 144.0])
    func everyFrameWithNoMaximum(hertz: Double) {
        #expect(taken(hertz: hertz, maximum: 0) == Int(hertz * 10))
    }

    @Test(arguments: [60.0, 75.0, 120.0, 144.0])
    func aMaximumAboveTheDisplaysRateTakesEveryFrame(hertz: Double) {
        let count = taken(hertz: hertz, maximum: 240)
        #expect(count == Int(hertz * 10), "\(count) of \(Int(hertz * 10))")
    }

    @Test func sixtyAt144Hz() {
        let count = taken(hertz: 144, maximum: 60)
        #expect(abs(count - 600) <= 6, "\(count) frames in 10 s")
    }

    @Test func aGapStartsOver() {
        var pacer = CAFramePacer()
        // Hidden for two seconds between 10 + 1/60 and 12: the first frame
        // after is taken, and no burst follows.
        let frame = 1.0 / 60
        let timestamps: [Double] = [10, 10 + frame, 12, 12 + frame, 12 + 2 * frame]
        let fired = timestamps.map {
            pacer.shouldFire(at: $0, maximum: 30)
        }
        #expect(fired == [true, false, true, false, true])
    }
}
