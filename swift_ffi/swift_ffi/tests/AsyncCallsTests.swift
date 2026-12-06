import Foundation
import IsomerFFI
import Synchronization
import Testing

/// Async host calls: an answer is decoded on the thread it arrives on, before
/// the caller resumes (on Android every Swift job runs on the main thread, the
/// host answers on its own); one that came early, or the dispatch's own, on
/// the caller's.
@Suite struct AsyncCallsTests {
    /// Which threads `decode` ran on: the answering one is marked in its
    /// thread dictionary (a thread's name, on Linux, isn't the one it was
    /// given).
    final class Seen: Sendable {
        let threads = Mutex<[String]>([])
        func note() {
            let marked = Thread.current.threadDictionary["swift_ffi.test"] as? String
            threads.withLock { $0.append(marked ?? "another") }
        }
    }

    @Test func anAnswerIsDecodedWhereItArrives() async throws {
        let seen = Seen()
        let callId = SwiftFFIAsyncCalls.next()
        let answering = Thread {
            Thread.current.threadDictionary["swift_ffi.test"] = "host-answer"
            Thread.sleep(forTimeInterval: 0.2)
            SwiftFFIAsyncCalls.resume(callId, SwiftFFIBlob.encode(.string("tiles")))
        }
        answering.start()
        let value = try await SwiftFFIAsyncCalls.wait(callId, immediate: []) { bytes in
            seen.note()
            return try String(bridgeValue: SwiftFFIBlob.decode(bytes))
        }
        #expect(value == "tiles")
        #expect(seen.threads.withLock { $0 } == ["host-answer"])
    }

    @Test func anEarlyAnswerIsDecodedForTheCaller() async throws {
        let callId = SwiftFFIAsyncCalls.next()
        SwiftFFIAsyncCalls.resume(callId, SwiftFFIBlob.encode(.int32(7)))
        let value = try await SwiftFFIAsyncCalls.wait(callId, immediate: []) { bytes in
            try Int32(bridgeValue: SwiftFFIBlob.decode(bytes))
        }
        #expect(value == 7)
    }

    @Test func theDispatchesOwnAnswerIsTheAnswer() async throws {
        let callId = SwiftFFIAsyncCalls.next()
        let value = try await SwiftFFIAsyncCalls.wait(callId, immediate: SwiftFFIBlob.encode(.bool(true))) { bytes in
            try Bool(bridgeValue: SwiftFFIBlob.decode(bytes))
        }
        #expect(value)
    }

    @Test func anErrorAnswerThrows() async throws {
        let callId = SwiftFFIAsyncCalls.next()
        let answering = Thread {
            Thread.sleep(forTimeInterval: 0.1)
            SwiftFFIAsyncCalls.resume(callId, SwiftFFIBlob.encodeError("no tiles"))
        }
        answering.start()
        await #expect(throws: (any Error).self) {
            try await SwiftFFIAsyncCalls.wait(callId, immediate: []) { bytes in
                try String(bridgeValue: SwiftFFIBlob.decode(bytes))
            }
        }
    }

    @Test func aBadAnswerThrowsTheDecodersError() async throws {
        let callId = SwiftFFIAsyncCalls.next()
        let answering = Thread {
            Thread.sleep(forTimeInterval: 0.1)
            SwiftFFIAsyncCalls.resume(callId, SwiftFFIBlob.encode(.int(3)))
        }
        answering.start()
        await #expect(throws: (any Error).self) {
            try await SwiftFFIAsyncCalls.wait(callId, immediate: []) { bytes in
                try String(bridgeValue: SwiftFFIBlob.decode(bytes))
            }
        }
    }

    @Test func bytesStillComeAsTheyAre() async throws {
        let callId = SwiftFFIAsyncCalls.next()
        let blob = SwiftFFIBlob.encode(.bytes([1, 2, 3]))
        SwiftFFIAsyncCalls.resume(callId, blob)
        #expect(try await SwiftFFIAsyncCalls.wait(callId, immediate: []) == blob)
    }
}
