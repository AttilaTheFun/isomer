import os

// `import os` alone gives Logger, `os_log`, signposts and
// OSAllocatedUnfairLock, as on Apple platforms (this file imports nothing
// else).

enum OSCheck {
    static func log() {
        Logger(subsystem: "dev.isomer.check", category: "os").notice("from import os")
        let log = OSLog(subsystem: "dev.isomer.check", category: "os")
        // The C-style forms, privacy marks dropped; a literal; an interpolation.
        os_log("os_log %{public}d of %d", log: log, type: .info, 3, 4)
        os_log(.error, log: log, "plain literal")
        os_log(.debug, log: log, "interpolated \(5)")
        // Signposts compile and run, recording nothing.
        let signposter = OSSignposter(subsystem: "dev.isomer.check", category: .pointsOfInterest)
        let state = signposter.beginInterval("work", id: signposter.makeSignpostID())
        signposter.endInterval("work", state)
        os_signpost(.event, log: .pointsOfInterest, name: "moment")
        let seven = signposter.withIntervalSignpost("calc") { 7 }
        // The lock over its own value, and a plain one.
        let counter = OSAllocatedUnfairLock(initialState: 0)
        counter.withLock { $0 += seven }
        let plain = OSAllocatedUnfairLock()
        plain.lock()
        plain.precondition(.owner)
        plain.unlock()
        plain.precondition(.notOwner)
        counter.withLockUnchecked { _ in counter.precondition(.owner) }
        Logger(log).notice("lock \(counter.withLock { $0 }) enabled \(signposter.isEnabled)")
    }
}
