// What Swift's tasks do only when they happen to meet in a certain way, all of
// it once: a task awaited before it has finished by one more urgent, cancelled
// while it sleeps, and so on. A web app that comes in parts (tools/wasm/split)
// has in its first part what the build saw its first screen run, and whether
// that includes these is a matter of timing: called for the first time in a
// visitor's browser, one had the page wait for a whole part to arrive.
//
// Only the build calls this, on the copy of the module that notes what it
// runs. In an app's page nothing does.
#if os(WASI)

private struct Rehearsed: Error {}

private enum RehearsedValue {
    @TaskLocal static var value = 0
}

private actor Stage {
    private var entrances = 0
    func enter() { entrances += 1 }
    func wait(for task: Task<Int, Never>) async -> Int { await task.value }
}

/// A continuation kept until another task resumes it.
private final class Cue<Failure: Error>: @unchecked Sendable {
    var continuation: UnsafeContinuation<Int, Failure>?
}

/// Lets every task that can go on do so, `count` times over.
private func turns(_ count: Int = 3) async {
    for _ in 0..<count { await Task.yield() }
}

private func awaitTheLessUrgent() async {
    // Not started yet.
    let idle = Task(priority: .background) { 1 }
    _ = await idle.value
    // Waiting for another, itself between two turns.
    let last = Task(priority: .background) { await turns(12); return 1 }
    let middle = Task(priority: .background) { await last.value }
    await turns()
    _ = await middle.value
    // Waiting for a continuation, with someone to tell of the urgency.
    let cue = Cue<Never>()
    let held = Task(priority: .background) {
        await withTaskPriorityEscalationHandler {
            await withUnsafeContinuation { cue.continuation = $0 }
        } onPriorityEscalated: { _, _ in }
    }
    await turns()
    Task(priority: .background) { await turns(); cue.continuation?.resume(returning: 1) }
    _ = await held.value
    // Asleep.
    let asleep = Task(priority: .background) { try? await Task.sleep(nanoseconds: 1_000_000) }
    await turns()
    await asleep.value
    // Waiting for its children, and on an actor.
    let parent = Task(priority: .background) {
        await withTaskGroup(of: Int.self) { group in
            for _ in 0..<2 { group.addTask { await turns(12); return 1 } }
            async let own = RehearsedValue.value
            var sum = await own
            for await one in group { sum += one }
            return sum
        }
    }
    await turns()
    _ = await parent.value
    let stage = Stage()
    let slow = Task(priority: .background) { await turns(12); return 1 }
    let onStage = Task(priority: .background) { await stage.wait(for: slow) }
    await turns()
    for priority in [TaskPriority.background, .high] {
        Task(priority: priority) { await stage.enter() }
    }
    _ = await onStage.value
}

private func resumeAndThrow() async {
    // Resumed at once, later, and with an error.
    _ = await withCheckedContinuation { $0.resume(returning: 1) }
    let cue = Cue<any Error>()
    let failing = Task { try await withUnsafeThrowingContinuation { cue.continuation = $0 } }
    await turns()
    cue.continuation?.resume(throwing: Rehearsed())
    _ = try? await failing.value
    let checked = Task { try await withCheckedThrowingContinuation { (it: CheckedContinuation<Int, any Error>) in
        Task { it.resume(throwing: Rehearsed()) }
    } }
    _ = try? await checked.value
    await RehearsedValue.$value.withValue(1) { await Task { await turns(1) }.value }
    await Task.detached { await MainActor.run {} }.value
}

private func cancelEverything() async {
    let sleep: UInt64 = 50_000_000
    // While it sleeps, before it starts, and with a handler set.
    let asleep = Task { try await Task.sleep(nanoseconds: sleep) }
    let handled = Task {
        await withTaskCancellationHandler { await turns(12) } onCancel: {}
        try Task.checkCancellation()
    }
    await turns()
    let idle = Task { await withTaskCancellationHandler { await turns(1) } onCancel: {} }
    asleep.cancel()
    handled.cancel()
    idle.cancel()
    _ = try? await asleep.value
    _ = try? await handled.value
    await idle.value
    // With children: a group's, one that failed among them, and an
    // `async let` that nothing awaits.
    let parent = Task {
        try await withThrowingTaskGroup(of: Int.self) { group in
            group.addTask { throw Rehearsed() }
            group.addTask { try await Task.sleep(nanoseconds: sleep); return 1 }
            async let _ = turns(12)
            _ = group.addTaskUnlessCancelled { 1 }
            do { for try await _ in group {} } catch { group.cancelAll(); throw error }
        }
    }
    _ = try? await parent.value
    let discarding = Task {
        try await withThrowingDiscardingTaskGroup { group in
            group.addTask { try await Task.sleep(nanoseconds: sleep) }
            group.addTask { await turns(); throw Rehearsed() }
        }
    }
    _ = try? await discarding.value
    let whole = Task {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await turns(12) }
            await group.waitForAll()
        }
    }
    await turns()
    whole.cancel()
    await whole.value
    // The host wakes the sleepers all the same, once their time is up.
    try? await Task.sleep(nanoseconds: 2 * sleep)
}

/// The last word of the rehearsal: 1 once all of it has run.
private nonisolated(unsafe) var rehearsed: Int32 = 0

/// Starts it, and answers whether it has ended.
@c(swift_ffi_task_rehearse)
public func swiftFFITaskRehearse(_ start: Int32) -> Int32 {
    guard start != 0 else { return rehearsed }
    swiftFFIInstallExecutor()
    Task(priority: .high) {
        await awaitTheLessUrgent()
        await resumeAndThrow()
        await cancelEverything()
        rehearsed = 1
    }
    return 0
}

#endif  // os(WASI)
