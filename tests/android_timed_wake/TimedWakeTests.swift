import XCTest

/// The bridge's sequence, with a host of the test's own: AndroidBridge's
/// nativeRunTimedMainJobs (the wake came; then the drain) and armTimedWake
/// (the drain asks again for timed jobs not yet due), over TimedWake.
private struct Host {
    let start = ContinuousClock.now
    /// How fast the host's clock runs against ContinuousClock: 1.01 fires a
    /// delayed post 1% early, as apksim's clock, ahead of real time, does.
    let speed: Double
    var wake = TimedWake()
    var timedJobs: [ContinuousClock.Instant] = []
    var posts: [ContinuousClock.Instant] = []
    var ran = 0
    var wakes = 0

    init(speed: Double) { self.speed = speed }

    mutating func sleep(_ delay: Duration) {
        timedJobs.append(start + delay)
        arm(now: start)
    }

    /// armTimedWake: ask for a wake at the soonest job (+1 ms, as the
    /// bridge rounds up), unless one is pending.
    mutating func arm(now: ContinuousClock.Instant) {
        guard let soonest = timedJobs.min(), wake.shouldArm(for: soonest, now: now) else { return }
        let delay = (soonest - now) + .milliseconds(1)
        posts.append(now + delay / speed)
    }

    /// The host runs its posts in order; each is nativeRunTimedMainJobs.
    mutating func run(cameNotes: Bool = true) {
        while let next = posts.min() {
            posts.removeAll { $0 == next }
            wakes += 1
            if cameNotes { wake.came() }
            let due = timedJobs.filter { $0 <= next }
            timedJobs.removeAll { $0 <= next }
            ran += due.count
            arm(now: next)
        }
    }
}

final class TimedWakeTests: XCTestCase {
    /// A device: the post comes when it was asked for, and the job runs.
    func testWakeOnTime() {
        var host = Host(speed: 1)
        host.sleep(.milliseconds(400))
        host.run()
        XCTAssertEqual(host.ran, 1)
        XCTAssertEqual(host.wakes, 1)
    }

    /// A host whose clock runs ahead: the post comes before the job is due.
    /// The wake counts as come, the drain asks again, and the job runs on the
    /// second wake. Without `came()` (the bug: the first wake still counted
    /// as pending) nothing asks again and the job is never run.
    func testEarlyWakeArmsAgain() {
        var host = Host(speed: 1.01)
        host.sleep(.milliseconds(400))
        host.run()
        XCTAssertEqual(host.ran, 1, "a Task.sleep job was stranded by an early wake")
        XCTAssertEqual(host.wakes, 2)
    }

    /// The bug itself, kept as a check that the test can see it: without
    /// noting the wake came, an early wake strands the job.
    func testEarlyWakeWithoutCameStrands() {
        var host = Host(speed: 1.01)
        host.sleep(.milliseconds(400))
        host.run(cameNotes: false)
        XCTAssertEqual(host.ran, 0)
    }

    /// A later job doesn't push back a sooner wake that is pending, and a
    /// sooner one asks for its own.
    func testSoonerJobAsksForItsOwnWake() {
        var host = Host(speed: 1)
        host.sleep(.milliseconds(400))
        host.sleep(.milliseconds(800))
        host.sleep(.milliseconds(100))
        host.run()
        XCTAssertEqual(host.ran, 3)
    }
}
