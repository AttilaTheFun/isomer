import IsomerFFI
import Synchronization
#if canImport(WASILibc)
import WASILibc
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// A threaded reactor (wasm32-unknown-wasip1-threads) as a page loads it
// through swift_ffi's bindings (threads_page.html): threads started from the
// page's thread, which never waits for them (the page polls), and a task
// group whose result comes back to the page from a guest thread.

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
    for i in 0..<job.work.iterations { sum &+= job.index * job.work.iterations + i }
    job.work.total.add(sum, ordering: .relaxed)
    job.work.finished.add(1, ordering: .releasing)
    return nil
}

/// Starts `count` detached threads, each summing its own range; answers how
/// many started.
@ExportedFunction
public func startThreads(_ count: Int, _ iterations: Int) -> Int {
    work = Work(iterations: iterations)
    var started = 0
    for index in 0..<count {
        var thread: pthread_t? = nil
        let job = Unmanaged.passRetained(Job(index: index, work: work)).toOpaque()
        guard pthread_create(&thread, nil, threadMain, job) == 0, let thread else {
            Unmanaged<Job>.fromOpaque(job).release()
            continue
        }
        pthread_detach(thread)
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
    (0..<count).reduce(0) { $0 + $1 * iterations * iterations + iterations * (iterations - 1) / 2 }
}

/// A task group's sum, on the Concurrency pool's threads.
@ExportedFunction
public func parallelSum(_ tasks: Int) async -> Int {
    await withTaskGroup(of: Int.self) { group in
        for task in 0..<tasks {
            group.addTask {
                var sum = 0
                for k in 0..<10_000 { sum &+= task * k }
                return sum
            }
        }
        return await group.reduce(0, +)
    }
}
