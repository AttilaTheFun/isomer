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
// POSIX mutex, one of them sleeping, all joined. Each line prints "ok" or what
// differed, then "ok". (Not Swift's tasks on a task executor over threads:
// in the threads SDK's runtime a program's thread blocked waiting for such
// tasks hangs now and then, under WasmKit as here; docs/web_threads.md.)

let threadCount = 8
let iterations = 50_000

/// A POSIX mutex. (Not Synchronization's `Mutex`: its wasm implementation in
/// the threads SDK's 6.4.2 runtime can lose a wakeup with two waiters or
/// more, a fix the SDK takes in a later release.)
final class Lock: @unchecked Sendable {
    private let mutex = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
    init() { pthread_mutex_init(mutex, nil) }
    func withLock<T>(_ body: () -> T) -> T {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        return body()
    }
}

final class Shared: @unchecked Sendable {
    let counter = Atomic<Int>(0)
    let lock = Lock()
    var finished: [Int] = []
    var sums = [Int](repeating: 0, count: threadCount)
    var threadIDs = [Int](repeating: 0, count: threadCount)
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
    job.shared.lock.withLock { job.shared.finished.append(job.index) }
    return nil
}

@main
struct ThreadsCheck {
    static func main() {
        // Twice: the second round's threads run on the workers the first
        // round's left waiting.
        for round in 1...2 {
            let shared = Shared()
            var threads: [pthread_t?] = []
            for index in 0..<threadCount {
                var thread: pthread_t? = nil
                let job = Unmanaged.passRetained(Job(index: index, shared: shared)).toOpaque()
                let created = pthread_create(&thread, nil, threadMain, job)
                check("round \(round): pthread_create \(index)", "\(created)", "0")
                threads.append(thread)
            }
            for thread in threads {
                if let thread { _ = pthread_join(thread, nil) }
            }
            // Summed again here (wrapping as the threads' sums do: Int is 32
            // bits on wasm32).
            let expected = (0..<threadCount).map { index in
                var sum = 0
                for i in 0..<iterations { sum &+= index &* iterations &+ i }
                return sum
            }
            check("round \(round): each thread's sum", "\(shared.sums)", "\(expected)")
            check("round \(round): the atomic counter", "\(shared.counter.load(ordering: .relaxed))", "\(threadCount * iterations)")
            check("round \(round): every thread finished", "\(shared.lock.withLock { shared.finished.sorted() })", "\(Array(0..<threadCount))")
            let distinct = Set(shared.threadIDs + [currentThread()]).count
            check("round \(round): threads of their own", "\(distinct)", "\(threadCount + 1)")
        }
        if failures == 0 { print("ok") }
    }
}
