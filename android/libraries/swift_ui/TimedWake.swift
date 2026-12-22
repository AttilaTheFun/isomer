// When the host was asked to run main jobs again for the timed ones
// (`Task.sleep`, timeouts: AndroidHostExecutor's SchedulingExecutor), and
// whether that wake is still to come. Plain Swift, with no Android in it, so
// //tests/android_timed_wake runs it on Linux.

/// The pending timed wake: the instant it was asked for, until it comes.
struct TimedWake: Sendable {
    /// The instant the pending wake was asked for; nil: none pending.
    private(set) var armed: ContinuousClock.Instant?

    /// Whether to ask the host for a wake at `soonest`, the soonest timed
    /// job's due time: not when one is still pending at or before it.
    mutating func shouldArm(for soonest: ContinuousClock.Instant, now: ContinuousClock.Instant) -> Bool {
        if let armed, armed > now, armed <= soonest { return false }
        armed = soonest
        return true
    }

    /// The pending wake came (`scheduleMainJobsAfter`'s post), so none is
    /// pending any more, even when it came before `ContinuousClock` says its
    /// job is due (a host whose clock runs ahead, apksim's; a millisecond's
    /// rounding on a device): the drain after it asks again for the rest.
    mutating func came() {
        armed = nil
    }
}
