import Synchronization
#if canImport(WASILibc)
import WASILibc
import wasi_pthread
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// Threads in a WASI command (wasm32-unknown-wasip1-threads), run in headless
// Chrome on Web Workers (wasi_run_browser, served cross-origin isolated):
// eight POSIX threads that each sum a range, contend on an atomic and a
// mutex, one of them sleeping, all joined; then Swift's tasks on threads, a
// task group on a task executor over four POSIX threads (Swift's default
// executor runs every task on one thread there). Each line prints "ok" or
// what differed, then "ok".

let threadCount = 8
let iterations = 50_000

final class Shared: @unchecked Sendable {
    let counter = Atomic<Int>(0)
    let finished = Mutex<[Int]>([])
    var sums = [Int](repeating: 0, count: threadCount)
    var threadIDs = [Int](repeating: 0, count: threadCount)
}

final class Seen: Sendable {
    let threads = Mutex<Set<Int>>([])
}

final class Job {
    let index: Int
    let shared: Shared
    init(index: Int, shared: Shared) {
        self.index = index
        self.shared = shared
    }
}

nonisolated(unsafe) var failures = 0
func check(_ name: String, _ actual: String, _ expected: String) {
    if actual == expected {
        print("ok   \(name)")
    } else {
        failures += 1
        print("FAIL \(name): got \(actual), want \(expected)")
    }
}

func currentThread() -> Int {
    Int(bitPattern: pthread_self())
}

func threadMain(_ argument: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
    let job = Unmanaged<Job>.fromOpaque(argument!).takeRetainedValue()
    var sum = 0
    for i in 0..<iterations {
        sum &+= job.index &* iterations &+ i
        job.shared.counter.add(1, ordering: .relaxed)
    }
    // A sleep on a guest thread: its worker waits (Atomics.wait).
    if job.index == 0 { usleep(20_000) }
    job.shared.sums[job.index] = sum
    job.shared.threadIDs[job.index] = currentThread()
    job.shared.finished.withLock { $0.append(job.index) }
    return nil
}

/// A mutex and a condition, for the pool and for waiting on the pool.
final class Condition: @unchecked Sendable {
    private let mutex = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
    private let condition = UnsafeMutablePointer<pthread_cond_t>.allocate(capacity: 1)
    init() {
        pthread_mutex_init(mutex, nil)
        pthread_cond_init(condition, nil)
    }
    func lock() { pthread_mutex_lock(mutex) }
    func unlock() { pthread_mutex_unlock(mutex) }
    func wait() { pthread_cond_wait(condition, mutex) }
    func signal() { pthread_cond_signal(condition) }
}

/// A task executor over POSIX threads: the tasks that prefer it run on them.
final class ThreadPool: TaskExecutor, @unchecked Sendable {
    private let ready = Condition()
    private var jobs: [UnownedJob] = []

    init(threads: Int) {
        for _ in 0..<threads {
            var thread: pthread_t? = nil
            let context = Unmanaged.passRetained(self).toOpaque()
            let status = pthread_create(&thread, nil, { context in
                Unmanaged<ThreadPool>.fromOpaque(context!).takeUnretainedValue().work()
                return nil
            }, context)
            precondition(status == 0, "pthread_create: \(status)")
        }
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        ready.lock()
        jobs.append(job)
        ready.signal()
        ready.unlock()
    }

    private func work() {
        while true {
            ready.lock()
            while jobs.isEmpty { ready.wait() }
            let job = jobs.removeFirst()
            ready.unlock()
            job.runSynchronously(on: asUnownedTaskExecutor())
        }
    }
}

/// A result handed from a pool thread to the program's thread, which waits
/// for it (a command's `_start` runs in a worker of its own: it may block).
final class Handoff: @unchecked Sendable {
    private let condition = Condition()
    private var value: (sum: Int, threads: Int)?
    func put(_ result: (sum: Int, threads: Int)) {
        condition.lock()
        value = result
        condition.signal()
        condition.unlock()
    }
    func take() -> (sum: Int, threads: Int) {
        condition.lock()
        while value == nil { condition.wait() }
        let result = value!
        condition.unlock()
        return result
    }
}

@main
struct ThreadsCheck {
    static func main() {
        let shared = Shared()
        var threads: [pthread_t?] = []
        for index in 0..<threadCount {
            var thread: pthread_t? = nil
            let job = Unmanaged.passRetained(Job(index: index, shared: shared)).toOpaque()
            let created = pthread_create(&thread, nil, threadMain, job)
            check("pthread_create \(index)", "\(created)", "0")
            threads.append(thread)
        }
        for thread in threads {
            if let thread { _ = pthread_join(thread, nil) }
        }
        // Summed again here (wrapping as the threads' sums do: Int is 32 bits
        // on wasm32).
        let expected = (0..<threadCount).map { index in
            var sum = 0
            for i in 0..<iterations { sum &+= index &* iterations &+ i }
            return sum
        }
        check("each thread's sum", "\(shared.sums)", "\(expected)")
        check("the atomic counter", "\(shared.counter.load(ordering: .relaxed))", "\(threadCount * iterations)")
        check("every thread finished", "\(shared.finished.withLock { $0.sorted() })", "\(Array(0..<threadCount))")
        let distinct = Set(shared.threadIDs + [currentThread()]).count
        check("threads of their own", "\(distinct)", "\(threadCount + 1)")

        // Swift's tasks on threads: a task group preferring a task executor
        // over four POSIX threads, its result handed back to this thread.
        let pool = ThreadPool(threads: 4)
        let handoff = Handoff()
        Task(executorPreference: pool) {
            let seen = Seen()
            let total = await withTaskGroup(of: Int.self) { group in
                for task in 0..<32 {
                    group.addTask {
                        seen.threads.withLock { _ = $0.insert(currentThread()) }
                        usleep(2_000)
                        var sum = 0
                        for k in 0..<1_000 { sum &+= task * k }
                        return sum
                    }
                }
                var sum = 0
                for await part in group { sum += part }
                return sum
            }
            handoff.put((total, seen.threads.withLock { $0.count }))
        }
        let (total, poolThreads) = handoff.take()
        check("a task group's sum, on a task executor", "\(total)", "\((0..<32).reduce(0, +) * (1_000 * 999 / 2))")
        check("its tasks ran on more than one thread", "\(poolThreads > 1)", "true")
        print("     (the task group ran on \(poolThreads) of the pool's 4 threads)")
        if failures == 0 { print("ok") }
    }
}
