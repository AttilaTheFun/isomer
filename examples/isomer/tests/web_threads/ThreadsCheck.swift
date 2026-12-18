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
// mutex, one of them sleeping, all joined; then a task group on the
// Concurrency pool. Each line prints "ok" or what differed, then "ok".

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

@main
struct ThreadsCheck {
    static func main() async {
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

        // Swift's Concurrency on the guest's pool (swiftlang/swift#92018).
        let seen = Seen()
        let total = await withTaskGroup(of: Int.self) { group in
            for task in 0..<32 {
                group.addTask {
                    seen.threads.withLock { _ = $0.insert(currentThread()) }
                    var sum = 0
                    for k in 0..<1_000 { sum &+= task * k }
                    return sum
                }
            }
            var sum = 0
            for await part in group { sum += part }
            return sum
        }
        check("a task group's sum", "\(total)", "\((0..<32).reduce(0, +) * (1_000 * 999 / 2))")
        print("     (the task group ran on \(seen.threads.withLock { $0.count }) thread(s))")
        if failures == 0 { print("ok") }
    }
}
