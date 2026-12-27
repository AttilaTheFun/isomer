// Exercise the Swift half of GPUDevice.lost through the same exported
// callbacks the browser calls. The host leaves every submission pending.
import Foundation
import IsomerMetalWeb
import IsomerSurfaceInput
import Metal
import QuartzCore
import Testing

private final class Host: MetalWebHost {
    var tokens: [Int32] = []
    var frames: [Int32] = []
    var watches: [Int32] = []
    var sizes: [Int32] = []
    var draws: [Int32] = []

    func metalPerform(commands: [UInt8], token: Int32) { tokens.append(token) }
    func metalAdapterName() -> String { "test" }
    func metalSurfaceWidth(surface: Int32) -> Int32 { 8 }
    func metalSurfaceHeight(surface: Int32) -> Int32 { 8 }
    func metalSurfacePointWidth(surface: Int32) -> Double { 8 }
    func metalSurfacePointHeight(surface: Int32) -> Double { 8 }
    func metalSurfaceScale(surface: Int32) -> Double { 1 }
    func metalSetSurfaceSize(surface: Int32, width: Int32, height: Int32) { sizes.append(surface) }
    func metalTakeDrawable(surface: Int32) -> Bool { draws.append(surface); return true }
    func metalRequestFrame(surface: Int32) { frames.append(surface) }
    func metalWatchInput(surface: Int32, watch: Bool) { watches.append(surface) }
}

// The callbacks are @Sendable but all run synchronously on the test's thread.
private final class Log: @unchecked Sendable {
    var states: [MTLCommandBufferStatus] = []
    var codes: [MTLCommandBufferError.Code?] = []
    var presentations = 0

    func record(_ buffer: any MTLCommandBuffer) {
        states.append(buffer.status)
        codes.append((buffer.error as? MTLCommandBufferError)?.code)
    }
}

private func closeTestConnection(_ id: Int32, lost: Bool = true) {
    metalConnectionClosed(connection: id, lost: lost, reason: "unknown", message: "GPU stopped")
}

@MainActor
@Suite(.serialized)
struct DeviceLossTests {
    typealias Event = WebMetalDeviceObservation.Event

    @Test func lossFinishesCommandsWithoutPresenting() throws {
        let host = Host()
        metalConnect(host: host)
        let id = metalConnectionID()
        defer { closeTestConnection(id) }
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let first = try #require(queue.makeCommandBuffer())
        let second = try #require(queue.makeCommandBuffer())
        let after = try #require(queue.makeCommandBuffer())
        let drawable = try #require(IsomerMetalLayer(surface: 3).nextDrawable())
        let log = Log()
        drawable.addPresentedHandler { _ in log.presentations += 1 }
        first.present(drawable)
        first.addCompletedHandler { log.record($0) }
        second.addCompletedHandler { log.record($0) }
        first.commit()
        second.commit()
        #expect(first.status == .scheduled)
        #expect(second.status == .scheduled)
        let token = try #require(host.tokens.first)
        closeTestConnection(id)
        first.addCompletedHandler { log.record($0) }
        after.commit()
        closeTestConnection(id, lost: false)
        metalFinished(connection: id, token: token, readback: [], failure: "")
        #expect(host.tokens.count == 2)
        #expect(after.status == .error)
        #expect(log.states == [.error, .error, .error])
        #expect(log.codes == [.deviceRemoved, .deviceRemoved, .deviceRemoved])
        #expect(log.presentations == 0)
        let error = try #require(first.error as? MTLCommandBufferError)
        #expect(error.code == MTLCommandBufferError.deviceRemoved)
        #expect(error.errorCode == Int(error.code.rawValue))
        #expect(MTLCommandBufferError.errorDomain == MTLCommandBufferErrorDomain)
        let detail = try #require(error.userInfo["NSLocalizedDescription"] as? String)
        #expect(detail.contains("unknown"))
        #expect(detail.contains("GPU stopped"))
    }

    @Test func oneFailureLeavesTheDeviceUsable() throws {
        let host = Host()
        metalConnect(host: host)
        let id = metalConnectionID()
        defer { closeTestConnection(id) }
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let first = try #require(queue.makeCommandBuffer())
        let second = try #require(queue.makeCommandBuffer())
        var events: [Event] = []
        let observer = try #require(WebMetalDeviceObservation(device: device) { events.append($0) })
        let log = Log()
        first.addCompletedHandler { log.record($0) }
        first.commit()
        let token = try #require(host.tokens.last)
        metalFinished(connection: id, token: token, readback: [], failure: "wait failed")
        metalFinished(connection: id, token: token, readback: [], failure: "")
        #expect(log.states == [.error])
        #expect(log.codes == [.internal])
        let error = try #require(first.error as? MTLCommandBufferError)
        #expect(error.code == MTLCommandBufferError.internal)
        #expect(error.userInfo["NSLocalizedDescription"] as? String == "wait failed")
        let drawable = try #require(IsomerMetalLayer(surface: 3).nextDrawable())
        drawable.addPresentedHandler { _ in log.presentations += 1 }
        second.present(drawable)
        second.commit()
        let next = try #require(host.tokens.last)
        metalFinished(connection: id, token: next, readback: [], failure: "")
        second.addCompletedHandler { log.record($0) }
        #expect(events.isEmpty)
        observer.cancel()
        closeTestConnection(id)
        #expect(log.presentations == 1)
        #expect(log.states == [.error, .completed])
        #expect(second.error == nil)
        #expect(events.isEmpty)
    }

    @Test func idleObserversAreWeakOneShotAndSeeAnEarlierLoss() throws {
        metalConnect(host: Host())
        let id = metalConnectionID()
        let old = try #require(MTLCreateSystemDefaultDevice())
        var events: [Event] = []
        var released = WebMetalDeviceObservation(device: old) { _ in Issue.record("released observation fired") }
        weak var weakObservation = released
        released = nil
        #expect(weakObservation == nil)
        let cancelled = try #require(WebMetalDeviceObservation(device: old) { _ in Issue.record("cancelled observation fired") })
        cancelled.cancel()
        var kept = WebMetalDeviceObservation(device: old) { events.append($0) }
        weak var weakKept = kept
        let other = try #require(WebMetalDeviceObservation(device: old) { events.append($0) })
        closeTestConnection(id)
        closeTestConnection(id, lost: false)
        let loss = Event.deviceLost(reason: "unknown", message: "GPU stopped")
        #expect(events == [loss, loss])
        #expect(MTLCreateSystemDefaultDevice() == nil)
        kept = nil
        #expect(weakKept == nil)
        other.cancel()
        metalConnect(host: Host())
        defer { closeTestConnection(metalConnectionID()) }
        let late = try #require(WebMetalDeviceObservation(device: old) { events.append($0) })
        #expect(events == [loss, loss, loss])
        late.cancel()
    }

    @Test func aRetainedObservationDoesNotKeepTheRetiredDeviceOrHost() throws {
        var host: Host? = Host()
        weak var oldHost = host
        metalConnect(host: try #require(host))
        var device = MTLCreateSystemDefaultDevice()
        weak var oldDevice = device
        var events: [Event] = []
        let token = WebMetalDeviceObservation(device: try #require(device)) { events.append($0) }
        let kept = try #require(token)
        host = nil
        device = nil
        closeTestConnection(metalConnectionID(), lost: false)
        #expect(oldDevice == nil)
        #expect(oldHost == nil)
        #expect(events == [.replaced])
        kept.cancel()
    }

    @Test func aRetainedLayerCannotUseARecycledSurfaceNumber() throws {
        metalConnect(host: Host())
        let old = IsomerMetalLayer(surface: 3)
        let pinned = IsomerMetalLayer(surface: 3)
        pinned.device = try #require(MTLCreateSystemDefaultDevice())
        #expect(old.drawableSize.width == 8)
        let replacement = Host()
        metalConnect(host: replacement)
        defer { closeTestConnection(metalConnectionID()) }

        #expect(old.drawableSize == .zero)
        old.drawableSize = CGSize(width: 16, height: 16)
        #expect(old.nextDrawable() == nil)
        #expect(pinned.nextDrawable() == nil)
        let lateLink = CAMetalDisplayLink(metalLayer: old)
        lateLink.add(to: .main, forMode: .default)
        defer { lateLink.invalidate() }
        #expect(replacement.frames.isEmpty)
        #expect(replacement.sizes.isEmpty)
        #expect(replacement.draws.isEmpty)

        let current = IsomerMetalLayer(surface: 3)
        #expect(current.drawableSize.width == 8)
        current.drawableSize = CGSize(width: 8, height: 8)
        #expect(current.nextDrawable() != nil)
        #expect(replacement.sizes == [3])
        #expect(replacement.draws == [3])
    }

    @Test func replacementRetiresOnlyTheOldConnection() throws {
        let first = Host()
        metalConnect(host: first)
        let oldID = metalConnectionID()
        let old = try #require(MTLCreateSystemDefaultDevice())
        let command = try #require(old.makeCommandQueue()?.makeCommandBuffer())
        let link = CAMetalDisplayLink(metalLayer: IsomerMetalLayer(surface: 3))
        link.add(to: .main, forMode: .default)
        defer { link.invalidate() }
        IsomerSurfaceInput.setHandler(surface: 3) { _ in }
        #expect(first.frames == [3])
        #expect(first.watches == [3])
        var events: [Event] = []
        let kept = try #require(WebMetalDeviceObservation(device: old) { events.append($0) })
        command.commit()
        let second = Host()
        metalConnect(host: second)
        let newID = metalConnectionID()
        defer { closeTestConnection(newID, lost: false) }
        #expect(oldID != newID)
        #expect(events == [.replaced])
        #expect(command.status == .error)
        #expect((command.error as? MTLCommandBufferError)?.code == .deviceRemoved)
        #expect(second.frames.isEmpty)
        #expect(second.watches.isEmpty)
        #expect(!IsomerSurfaceInput.hasHandler(surface: 3))
        kept.cancel()
        let device = try #require(MTLCreateSystemDefaultDevice())
        let next = try #require(device.makeCommandQueue()?.makeCommandBuffer())
        next.commit()
        let token = try #require(second.tokens.last)
        closeTestConnection(oldID)
        metalFinished(connection: oldID, token: token, readback: [], failure: "stale")
        metalCompleted(token: try #require(first.tokens.last), readback: [])
        #expect(next.status == .scheduled)
        metalFinished(connection: newID, token: token, readback: [], failure: "")
        #expect(next.status == .completed)
    }
}
