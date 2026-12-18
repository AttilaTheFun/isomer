import IsomerFFI
import Synchronization
#if canImport(WASILibc)
import WASILibc
import wasi_pthread
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// A threaded reactor (wasm32-unknown-wasip1-threads) as a page loads it
// through swift_ffi's bindings (threads_page.html): threads started from the
// page's thread, which never waits for them (the page polls), and an async
// export (a task group; in a reactor Swift's tasks run on the page's
// thread, swift_ffi's executor).

final class Work: @unchecked Sendable {
    let finished = Atomic<Int>(0)
    let total = Atomic<Int>(0)
    let iterations: Int
    init(iterations: Int) { self.iterations = iterations }
}

nonisolated(unsafe) var work = Work(iterations: 0)

final class Job {
    let index: Int
    let work: Work
    init(index: Int, work: Work) {
        self.index = index
        self.work = work
    }
}

private func threadMain(_ argument: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
    let job = Unmanaged<Job>.fromOpaque(argument!).takeRetainedValue()
    var sum = 0
    for i in 0..<job.work.iterations { sum &+= job.index &* job.work.iterations &+ i }
    job.work.total.wrappingAdd(sum, ordering: .relaxed)
    job.work.finished.add(1, ordering: .releasing)
    return nil
}

/// A thread started detached: nothing on the page's thread joins it (a join,
/// or `pthread_detach` of a thread that has already ended, which joins it,
/// would wait there, and a page's thread can't).
func startDetached(_ body: @convention(c) (UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?,
                   _ argument: UnsafeMutableRawPointer?) -> Bool {
    var attributes = pthread_attr_t()
    pthread_attr_init(&attributes)
    defer { pthread_attr_destroy(&attributes) }
    pthread_attr_setdetachstate(&attributes, Int32(PTHREAD_CREATE_DETACHED))
    var thread: pthread_t? = nil
    return pthread_create(&thread, &attributes, body, argument) == 0
}

/// Starts `count` detached threads, each summing its own range; answers how
/// many started.
@ExportedFunction
public func startThreads(_ count: Int, _ iterations: Int) -> Int {
    work = Work(iterations: iterations)
    var started = 0
    for index in 0..<count {
        let job = Unmanaged.passRetained(Job(index: index, work: work)).toOpaque()
        guard startDetached(threadMain, job) else {
            Unmanaged<Job>.fromOpaque(job).release()
            continue
        }
        started += 1
    }
    return started
}

/// How many of the threads have finished.
@ExportedFunction
public func finishedThreads() -> Int {
    work.finished.load(ordering: .acquiring)
}

/// What the threads summed, together.
@ExportedFunction
public func threadsTotal() -> Int {
    work.total.load(ordering: .relaxed)
}

/// What they should have.
@ExportedFunction
public func expectedTotal(_ count: Int, _ iterations: Int) -> Int {
    // Summed as the threads sum (wrapping: Int is 32 bits on wasm32).
    var total = 0
    for index in 0..<count {
        var sum = 0
        for i in 0..<iterations { sum &+= index &* iterations &+ i }
        total &+= sum
    }
    return total
}

/// A task group's sum, resolved on the page.
@ExportedFunction
public func parallelSum(_ tasks: Int) async -> Int {
    await withTaskGroup(of: Int.self) { group in
        for task in 0..<tasks {
            group.addTask {
                var sum = 0
                for k in 0..<1_000 { sum &+= task * k }
                return sum
            }
        }
        var sum = 0
        for await part in group { sum += part }
        return sum
    }
}

// Contention on the page's thread: threads that allocate (malloc's lock)
// while the page's thread allocates too.

let allocating = Atomic<Int>(0)

private func allocatorMain(_ argument: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
    var kept: [[Int]] = []
    while allocating.load(ordering: .relaxed) == 1 {
        kept.append(Array(repeating: kept.count, count: 64))
        if kept.count > 256 { kept.removeAll(keepingCapacity: false) }
    }
    return nil
}

/// Starts `count` threads that allocate until `stopAllocators()`.
@ExportedFunction
public func startAllocators(_ count: Int) -> Int {
    allocating.store(1, ordering: .relaxed)
    var started = 0
    for _ in 0..<count where startDetached(allocatorMain, nil) {
        started += 1
    }
    return started
}

@ExportedFunction
public func stopAllocators() {
    allocating.store(0, ordering: .relaxed)
}

/// Allocates `iterations` small arrays on the calling thread (the page's).
@ExportedFunction
public func allocateHere(_ iterations: Int) -> Int {
    var total = 0
    for i in 0..<iterations {
        let array = Array(repeating: i, count: 64)
        total &+= array.count
    }
    return total
}

// The page's thread waiting (threads SDK isomer-6.4.2.10's wasi-libc: on a
// thread marked unable to block, which swift_ffi's `load()` marks, futex
// waits poll rather than `memory.atomic.wait32`).

private func sleeperMain(_ argument: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
    usleep(30_000)
    return UnsafeMutableRawPointer(bitPattern: 42)
}

/// Starts a thread that sleeps 30 ms and joins it on the calling thread (the
/// page's); answers what it returned (42), or -1.
@ExportedFunction
public func joinHere() -> Int {
    var thread: pthread_t? = nil
    guard pthread_create(&thread, nil, sleeperMain, nil) == 0, let thread else { return -1 }
    var result: UnsafeMutableRawPointer? = nil
    guard pthread_join(thread, &result) == 0 else { return -1 }
    return Int(bitPattern: result)
}
