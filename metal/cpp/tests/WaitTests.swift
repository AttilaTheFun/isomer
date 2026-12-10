// MTL::CommandBuffer::waitUntilCompleted()/waitUntilScheduled() through the
// C ABI (isomerMetalWaitFailure): kept where the backend completes as it
// commits (OpenGL ES), refused where it completes later (WebGPU, which
// can't block): a wait there would read results not yet there. Backends of
// the tests' own stand for both, so no GPU is needed.

import IsomerMetal
import IsomerMetalCABI
import Metal
import Testing

/// Completes each stream's work as it performs it, as OpenGL ES does.
final class AtOnceBackend: MetalBackend {
    var name: String { "at once" }
    var performsAtOnce: Bool { true }
    func perform(_ commands: [UInt8], completion: ((MetalReadback) -> Void)?) { completion?(MetalReadback()) }
    func drawableSize(surface: Int32) -> (width: Int, height: Int)? { nil }
}

/// Completes nothing until told, as WebGPU completes on the page's event loop.
final class LaterBackend: MetalBackend {
    var name: String { "later" }
    var held: [(MetalReadback) -> Void] = []
    func perform(_ commands: [UInt8], completion: ((MetalReadback) -> Void)?) {
        if let completion { held.append(completion) }
    }
    func drawableSize(surface: Int32) -> (width: Int, height: Int)? { nil }
    func completeAll() {
        let completions = held
        held = []
        for completion in completions { completion(MetalReadback()) }
    }
}

/// A committed command buffer on `backend`.
private func committedBuffer(on backend: any MetalBackend) throws -> any MTLCommandBuffer {
    currentMetalBackend = backend
    let device = try #require(MTLCreateSystemDefaultDevice())
    let buffer = try #require(device.makeCommandQueue()?.makeCommandBuffer())
    buffer.commit()
    return buffer
}

@Suite(.serialized) struct WaitTests {
    @Test func aWaitOnABackendThatCompletesAtOnceReturns() throws {
        let buffer = try committedBuffer(on: AtOnceBackend())
        #expect(isomerMetalWaitFailure(buffer, until: .completed) == nil)
        #expect(isomerMetalWaitFailure(buffer, until: .scheduled) == nil)
    }

    @Test func aWaitOnABackendThatCompletesLaterIsRefusedNamingTheHandler() throws {
        let backend = LaterBackend()
        let buffer = try committedBuffer(on: backend)
        let failure = try #require(isomerMetalWaitFailure(buffer, until: .completed))
        #expect(failure.contains("addCompletedHandler"), "\(failure)")
        // Scheduled it is, as it commits: that wait is kept.
        #expect(isomerMetalWaitFailure(buffer, until: .scheduled) == nil)
        // Once its work completes, the wait is kept too.
        backend.completeAll()
        #expect(isomerMetalWaitFailure(buffer, until: .completed) == nil)
    }

    @Test func aWaitBeforeCommitIsRefused() throws {
        currentMetalBackend = AtOnceBackend()
        let device = try #require(MTLCreateSystemDefaultDevice())
        let buffer = try #require(device.makeCommandQueue()?.makeCommandBuffer())
        let failure = try #require(isomerMetalWaitFailure(buffer, until: .completed))
        #expect(failure.contains("commit"), "\(failure)")
    }
}
