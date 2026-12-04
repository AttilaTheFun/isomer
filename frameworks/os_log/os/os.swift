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
        init(_ state: State) { self.state = state }
    }

    private let storage: Storage

    public init(uncheckedState initialState: State) {
        storage = Storage(initialState)
    }

    public init(initialState: State) where State: Sendable {
        storage = Storage(initialState)
    }

    public func withLockUnchecked<R>(_ body: (inout State) throws -> R) rethrows -> R {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return try body(&storage.state)
    }

    public func withLock<R>(_ body: @Sendable (inout State) throws -> R) rethrows -> R where R: Sendable {
        try withLockUnchecked(body)
    }

    public func withLockIfAvailableUnchecked<R>(_ body: (inout State) throws -> R) rethrows -> R? {
        guard storage.lock.try() else { return nil }
        defer { storage.lock.unlock() }
        return try body(&storage.state)
    }

    public func withLockIfAvailable<R>(_ body: @Sendable (inout State) throws -> R) rethrows -> R? where R: Sendable {
        try withLockIfAvailableUnchecked(body)
    }

    /// Whether the calling thread holds the lock: what a precondition
    /// checks. Accepted, not checked (NSLock doesn't say who holds it).
    public enum Ownership: Hashable, Sendable {
        case owner
        case notOwner
    }

    public func precondition(_ condition: Ownership) {}
}

extension OSAllocatedUnfairLock where State == () {
    public init() {
        storage = Storage(())
    }

    public func lock() { storage.lock.lock() }
    public func unlock() { storage.lock.unlock() }
    public func lockIfAvailable() -> Bool { storage.lock.try() }

    public func withLockUnchecked<R>(_ body: () throws -> R) rethrows -> R {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return try body()
    }

    public func withLock<R>(_ body: @Sendable () throws -> R) rethrows -> R where R: Sendable {
        try withLockUnchecked(body)
    }
}
