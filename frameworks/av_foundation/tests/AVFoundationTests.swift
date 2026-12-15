// AVFoundation's audio input over a microphone the test installs
// (IsomerAVFoundation): no microphone at all, formats and buffers, the
// converter (sample types, channels, a rate changed a buffer at a time, an
// input that runs dry), the engine's tap in the bus's format and in
// another, starting and stopping from off the main thread, a microphone that
// won't start, the session's audio focus and the permission.

import AVFoundation
import Foundation
import IsomerAVFoundation
import Testing

final class FakeMicrophone: IsomerAudioInputProvider, @unchecked Sendable {
    private let lock = NSLock()
    var authorization: IsomerAudioAuthorization
    let inputFormat: IsomerAudioInputFormat
    /// The answer to the next permission request.
    var grant: IsomerAudioAuthorization = .authorized
    var refusesToStart = false
    var refusesFocus = false
    private(set) var startedFrames: [Int] = []
    private(set) var stops = 0
    private(set) var activations: [Bool] = []
    private(set) var deactivations = 0
    private var samples: (@Sendable ([Float]) -> Void)?

    init(format: IsomerAudioInputFormat = .init(sampleRate: 16_000, channels: 1), authorization: IsomerAudioAuthorization = .authorized) {
        inputFormat = format
        self.authorization = authorization
    }

    func requestAuthorization(_ answer: @escaping @Sendable (IsomerAudioAuthorization) -> Void) {
        let granted = lock.withLock { () -> IsomerAudioAuthorization in
            authorization = grant
            return grant
        }
        DispatchQueue.global().async { answer(granted) }
    }

    func start(frames: Int, samples: @escaping @Sendable ([Float]) -> Void) -> Bool {
        lock.withLock {
            guard !refusesToStart else { return false }
            startedFrames.append(frames)
            self.samples = samples
            return true
        }
    }

    func stop() {
        lock.withLock {
            stops += 1
            samples = nil
        }
    }

    func activate(duckOthers: Bool) -> Bool {
        lock.withLock {
            activations.append(duckOthers)
            return !refusesFocus
        }
    }

    func deactivate() {
        lock.withLock { deactivations += 1 }
    }

    var isRecording: Bool { lock.withLock { samples != nil } }

    /// A chunk, as the platform's recording thread hands it over.
    func emit(_ chunk: [Float]) {
        let deliver = lock.withLock { samples }
        deliver?(chunk)
    }
}

/// What a tap was handed.
final class TapLog: @unchecked Sendable {
    private let lock = NSLock()
    private var buffers: [(format: AVAudioFormat, samples: [[Float]], time: AVAudioFramePosition)] = []

    var block: AVAudioNodeTapBlock {
        { buffer, time in
            let channels = Int(buffer.format.channelCount)
            let frames = Int(buffer.frameLength)
            var samples: [[Float]] = []
            if let data = buffer.floatChannelData {
                for channel in 0..<channels {
                    samples.append(Array(UnsafeBufferPointer(start: data[channel], count: frames)))
                }
            }
            self.lock.withLock { self.buffers.append((buffer.format, samples, time.sampleTime)) }
        }
    }

    var all: [(format: AVAudioFormat, samples: [[Float]], time: AVAudioFramePosition)] { lock.withLock { buffers } }
}

func chunk(_ frames: Int, _ value: (Int) -> Float) -> [Float] { (0..<frames).map(value) }

@Suite(.serialized)
struct AVFoundationTests {
    init() {
        IsomerAVFoundation.uninstall()
        IsomerAVFoundation.platformProvider = nil
    }

    @Test func noMicrophone() throws {
        let engine = AVAudioEngine()
        let format = engine.inputNode.inputFormat(forBus: 0)
        #expect(format.sampleRate == 0 && format.channelCount == 0)
        #expect(AVCaptureDevice.authorizationStatus(for: .audio) == .restricted)
        engine.inputNode.installTap(onBus: 0, bufferSize: 1600, format: nil) { _, _ in }
        #expect(throws: (any Error).self) { try engine.start() }
        #expect(!engine.isRunning)
    }

    @Test func formatsAndBuffers() throws {
        let a = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let b = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let c = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        #expect(a == b && a.isStandard)
        #expect(a != c && !c.isStandard)
        #expect(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 0) == nil)
        #expect(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 0, channels: 1, interleaved: false) == nil)

        let stereo = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 4))
        #expect(buffer.frameLength == 0 && buffer.stride == 1 && buffer.int16ChannelData == nil)
        let data = try #require(buffer.floatChannelData)
        data[0][3] = 0.5
        data[1][3] = -0.5
        buffer.frameLength = 10
        #expect(buffer.frameLength == 4)
        #expect(data[0][3] == 0.5 && data[1][3] == -0.5)
    }

    @Test func converterTypesAndChannels() throws {
        let int16 = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 2, interleaved: true))
        let mono = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let converter = try #require(AVAudioConverter(from: int16, to: mono))
        let input = try #require(AVAudioPCMBuffer(pcmFormat: int16, frameCapacity: 2))
        let samples = try #require(input.int16ChannelData)[0]
        // Interleaved: frame 0 (16384, 0), frame 1 (-32768, -32768).
        samples[0] = 16384; samples[1] = 0; samples[2] = -32768; samples[3] = -32768
        input.frameLength = 2
        let output = try #require(AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 8))
        try converter.convert(to: output, from: input)
        let out = try #require(output.floatChannelData)[0]
        #expect(output.frameLength == 2)
        #expect(abs(out[0] - 0.25) < 0.0001 && abs(out[1] + 1) < 0.0001)
        #expect(converter.inputFormat == int16 && converter.outputFormat == mono)
    }

    @Test func converterResamplesAStreamABufferAtATime() throws {
        let from = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let to = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let converter = try #require(AVAudioConverter(from: from, to: to))
        var made: [Float] = []
        var frame = 0
        // Three buffers of 480 frames (10 ms each), a ramp: frame n is n/10000
        // in both channels, so a sample's value says where it came from.
        for _ in 0..<3 {
            let input = try #require(AVAudioPCMBuffer(pcmFormat: from, frameCapacity: 480))
            let data = try #require(input.floatChannelData)
            for index in 0..<480 {
                data[0][index] = Float(frame + index) / 10_000
                data[1][index] = Float(frame + index) / 10_000
            }
            input.frameLength = 480
            frame += 480
            let output = try #require(AVAudioPCMBuffer(pcmFormat: to, frameCapacity: 200))
            var given = false
            var problem: NSError?
            let status = converter.convert(to: output, error: &problem) { _, status in
                if given {
                    status.pointee = .noDataNow
                    return nil
                }
                given = true
                status.pointee = .haveData
                return input
            }
            #expect(problem == nil && status == .haveData)
            made += Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
        }
        // A third of the frames (one kept back to interpolate with), each at
        // three times its index: the stream joins up across buffers.
        #expect(made.count >= 478 && made.count <= 480)
        for (index, value) in made.enumerated() {
            #expect(abs(value - Float(index * 3) / 10_000) < 0.0001)
        }
        // Nothing now: dry, and nothing made.
        let output = try #require(AVAudioPCMBuffer(pcmFormat: to, frameCapacity: 16))
        var problem: NSError?
        let status = converter.convert(to: output, error: &problem) { _, status in
            status.pointee = .noDataNow
            return nil
        }
        #expect(status == .inputRanDry && output.frameLength == 0)
    }

    @Test func converterRefusesAnotherFormat() throws {
        let from = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let to = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let converter = try #require(AVAudioConverter(from: from, to: to))
        let wrong = try #require(AVAudioPCMBuffer(pcmFormat: to, frameCapacity: 16))
        wrong.frameLength = 16
        let output = try #require(AVAudioPCMBuffer(pcmFormat: to, frameCapacity: 16))
        var problem: NSError?
        let status = converter.convert(to: output, error: &problem) { _, status in
            status.pointee = .haveData
            return wrong
        }
        #expect(status == .error && problem != nil)
    }

    @Test func tapInTheBusFormat() throws {
        let microphone = FakeMicrophone()
        IsomerAVFoundation.install(microphone)
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        #expect(format.sampleRate == 16_000 && format.channelCount == 1 && format.isStandard)
        let log = TapLog()
        input.installTap(onBus: 0, bufferSize: 1600, format: nil, block: log.block)
        engine.prepare()
        try engine.start()
        #expect(engine.isRunning && microphone.startedFrames == [1600])
        microphone.emit(chunk(1600) { Float($0) / 1600 })
        microphone.emit(chunk(800) { _ in 0.25 })
        let buffers = log.all
        #expect(buffers.count == 2)
        #expect(buffers[0].format == format && buffers[0].samples[0].count == 1600 && buffers[0].samples[0][800] == 0.5)
        #expect(buffers[1].samples[0] == Array(repeating: 0.25, count: 800))
        #expect(buffers[0].time == 0 && buffers[1].time == 1600)
        engine.stop()
        #expect(!engine.isRunning && microphone.stops == 1 && !microphone.isRecording)
        microphone.emit(chunk(10) { _ in 1 })
        #expect(log.all.count == 2)
        input.removeTap(onBus: 0)
    }

    @Test func tapInAnotherFormat() throws {
        let microphone = FakeMicrophone(format: .init(sampleRate: 48_000, channels: 2))
        IsomerAVFoundation.install(microphone)
        let engine = AVAudioEngine()
        let wanted = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let log = TapLog()
        engine.inputNode.installTap(onBus: 0, bufferSize: 4800, format: wanted, block: log.block)
        try engine.start()
        // Interleaved stereo: left 0.5, right -0.5, so the mono mean is 0.
        microphone.emit(chunk(4800 * 2) { $0 % 2 == 0 ? 0.5 : -0.5 })
        let buffers = log.all
        #expect(buffers.count == 1)
        #expect(buffers[0].format == wanted)
        #expect(buffers[0].samples[0].count >= 1598 && buffers[0].samples[0].count <= 1600)
        #expect(buffers[0].samples[0].allSatisfy { abs($0) < 0.0001 })
        engine.stop()
    }

    @Test func offTheMainThread() async throws {
        let microphone = FakeMicrophone()
        IsomerAVFoundation.install(microphone)
        let log = TapLog()
        let engine = AVAudioEngine()
        try await Task.detached {
            engine.inputNode.installTap(onBus: 0, bufferSize: 1600, format: nil, block: log.block)
            try engine.start()
        }.value
        await Task.detached { microphone.emit(chunk(1600) { _ in 0.1 }) }.value
        #expect(log.all.count == 1)
        await Task.detached { engine.stop() }.value
        #expect(microphone.stops == 1)
    }

    @Test func aTapPutOnOrTakenOffWhileRunning() throws {
        let microphone = FakeMicrophone()
        IsomerAVFoundation.install(microphone)
        let engine = AVAudioEngine()
        try engine.start()
        #expect(engine.isRunning && microphone.startedFrames.isEmpty)
        engine.inputNode.installTap(onBus: 0, bufferSize: 800, format: nil) { _, _ in }
        #expect(microphone.startedFrames == [800])
        engine.inputNode.removeTap(onBus: 0)
        #expect(microphone.stops == 1 && engine.isRunning)
        engine.stop()
    }

    @Test func aMicrophoneThatWontStart() throws {
        let microphone = FakeMicrophone()
        microphone.refusesToStart = true
        IsomerAVFoundation.install(microphone)
        let engine = AVAudioEngine()
        engine.inputNode.installTap(onBus: 0, bufferSize: 1600, format: nil) { _, _ in }
        #expect(throws: (any Error).self) { try engine.start() }
        #expect(!engine.isRunning)
    }

    @Test func sessionFocus() throws {
        let microphone = FakeMicrophone()
        IsomerAVFoundation.install(microphone)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        #expect(session.category == .record && session.mode == .measurement)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #expect(microphone.activations == [true])
        try session.setActive(false, options: .notifyOthersOnDeactivation)
        #expect(microphone.deactivations == 1)
        microphone.refusesFocus = true
        #expect(throws: (any Error).self) { try session.setActive(true) }
    }

    @Test func permission() async throws {
        let microphone = FakeMicrophone(authorization: .notDetermined)
        IsomerAVFoundation.install(microphone)
        #expect(AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined)
        #expect(AVAudioApplication.shared.recordPermission == .undetermined)
        #expect(AVCaptureDevice.authorizationStatus(for: .video) == .restricted)
        #expect(await AVCaptureDevice.requestAccess(for: .audio))
        #expect(AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
        #expect(AVAudioSession.sharedInstance().recordPermission == .granted)

        let refused = FakeMicrophone(authorization: .notDetermined)
        refused.grant = .denied
        IsomerAVFoundation.install(refused)
        #expect(!(await AVAudioApplication.requestRecordPermission()))
        #expect(AVCaptureDevice.authorizationStatus(for: .audio) == .denied)
    }

    @Test func anAppsOwnMicrophoneWins() throws {
        let platform = FakeMicrophone(format: .init(sampleRate: 44_100, channels: 1))
        IsomerAVFoundation.platformProvider = { platform }
        #expect(AVAudioEngine().inputNode.inputFormat(forBus: 0).sampleRate == 44_100)
        IsomerAVFoundation.install(FakeMicrophone(format: .init(sampleRate: 16_000, channels: 1)))
        #expect(AVAudioEngine().inputNode.inputFormat(forBus: 0).sampleRate == 16_000)
    }
}
