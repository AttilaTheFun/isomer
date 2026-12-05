// `import os`, as on Apple platforms, where the os module re-exports OSLog
// (Logger, `os_log`, signposts): Isomer's OSLog (frameworks/os_log),
// re-exported; and os's own lock, OSAllocatedUnfairLock. Not here: activities,
// `os_unfair_lock`'s C functions, os_workgroup.

@_exported import OSLog
import Foundation

/// A lock over a value of its own, as Apple's: `withLock` hands the value
/// in, locked, to the closure. A reference: copies share one lock and one
/// value. Over NSLock, not an unfair lock (a lock's fairness is the
/// platform's).
public struct OSAllocatedUnfairLock<State>: @unchecked Sendable {
    private final class Storage {
        let lock = NSLock()
        var state: State
        /// The thread holding `lock` (`precondition`'s), guarded by a lock
        /// of its own so a check from another thread reads it whole.
        private let ownerLock = NSLock()
        private var owner: ObjectIdentifier?

        init(_ state: State) { self.state = state }

        func acquire() {
            lock.lock()
            setOwner(ObjectIdentifier(Thread.current))
        }

        func tryAcquire() -> Bool {
            guard lock.try() else { return false }
            setOwner(ObjectIdentifier(Thread.current))
            return true
        }

        func release() {
            setOwner(nil)
            lock.unlock()
        }

        var heldByCurrentThread: Bool {
            ownerLock.lock()
            defer { ownerLock.unlock() }
            return owner == ObjectIdentifier(Thread.current)
        }

        private func setOwner(_ thread: ObjectIdentifier?) {
            ownerLock.lock()
            owner = thread
            ownerLock.unlock()
        }
    }

    private let storage: Storage

    public init(uncheckedState initialState: State) {
        storage = Storage(initialState)
    }

    public init(initialState: State) where State: Sendable {
        storage = Storage(initialState)
    }

    public func withLockUnchecked<R>(_ body: (inout State) throws -> R) rethrows -> R {
        storage.acquire()
        defer { storage.release() }
        return try body(&storage.state)
    }

    public func withLock<R>(_ body: @Sendable (inout State) throws -> R) rethrows -> R where R: Sendable {
        try withLockUnchecked(body)
    }

    public func withLockIfAvailableUnchecked<R>(_ body: (inout State) throws -> R) rethrows -> R? {
        guard storage.tryAcquire() else { return nil }
        defer { storage.release() }
        return try body(&storage.state)
    }

    public func withLockIfAvailable<R>(_ body: @Sendable (inout State) throws -> R) rethrows -> R? where R: Sendable {
        try withLockIfAvailableUnchecked(body)
    }

    /// Whether the calling thread holds the lock: what a precondition
    /// checks.
    public enum Ownership: Hashable, Sendable {
        case owner
        case notOwner
    }

    /// Stops the program unless the calling thread holds the lock (`.owner`)
    /// or doesn't (`.notOwner`), as Apple's does.
    public func precondition(_ condition: Ownership) {
        let held = storage.heldByCurrentThread
        switch condition {
        case .owner: Swift.precondition(held, "OSAllocatedUnfairLock: not held by the calling thread")
        case .notOwner: Swift.precondition(!held, "OSAllocatedUnfairLock: held by the calling thread")
        }
    }
}

extension OSAllocatedUnfairLock where State == () {
    public init() {
        storage = Storage(())
    }

    public func lock() { storage.acquire() }
    public func unlock() { storage.release() }
    public func lockIfAvailable() -> Bool { storage.tryAcquire() }

    public func withLockUnchecked<R>(_ body: () throws -> R) rethrows -> R {
        storage.acquire()
        defer { storage.release() }
        return try body()
    }

    public func withLock<R>(_ body: @Sendable () throws -> R) rethrows -> R where R: Sendable {
        try withLockUnchecked(body)
    }
}
