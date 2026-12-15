// AVAudioEngine's input, as Apple's: the input node is the microphone (the
// platform's, IsomerAVFoundation's provider), a tap on it is handed the
// microphone's buffers as they come, on the recording thread, and the
// engine records while it runs. The engine is used from any thread (an
// app's own audio actor, say), as Apple's is.
//
// Only the input runs here: no output, mixer or player nodes.

import Foundation
import IsomerAVFoundation

public typealias AVAudioNodeTapBlock = (AVAudioPCMBuffer, AVAudioTime) -> Void

open class AVAudioNode: NSObject, @unchecked Sendable {
    let lock = NSLock()
    private var taps: [AVAudioNodeBus: Tap] = [:]

    struct Tap {
        let bufferSize: AVAudioFrameCount
        /// Nil: the bus's own format.
        let format: AVAudioFormat?
        let block: AVAudioNodeTapBlock
    }

    /// The format the node takes in on `bus`.
    open func inputFormat(forBus bus: AVAudioNodeBus) -> AVAudioFormat { AVAudioFormat(none: ()) }

    /// The format the node puts out on `bus`.
    open func outputFormat(forBus bus: AVAudioNodeBus) -> AVAudioFormat { AVAudioFormat(none: ()) }

    /// Hands `block` the node's output on `bus`, buffers of about
    /// `bufferSize` frames in `format` (nil: the bus's own), while the engine
    /// runs. One tap a bus.
    open func installTap(onBus bus: AVAudioNodeBus, bufferSize: AVAudioFrameCount, format: AVAudioFormat?,
                         block tapBlock: @escaping AVAudioNodeTapBlock) {
        lock.withLock { taps[bus] = Tap(bufferSize: bufferSize, format: format, block: tapBlock) }
        tapsChanged()
    }

    open func removeTap(onBus bus: AVAudioNodeBus) {
        lock.withLock { taps[bus] = nil }
        tapsChanged()
    }

    func tap(onBus bus: AVAudioNodeBus) -> Tap? {
        lock.withLock { taps[bus] }
    }

    func tapsChanged() {}
}

/// The microphone, as the engine's input node.
open class AVAudioInputNode: AVAudioNode, @unchecked Sendable {
    weak var engine: AVAudioEngine?

    /// The microphone's format: Float32, deinterleaved, at its rate and
    /// channels; 0 Hz and no channels where there is no microphone.
    open override func inputFormat(forBus bus: AVAudioNodeBus) -> AVAudioFormat {
        Self.format(of: IsomerAVFoundation.provider?.inputFormat ?? .none)
    }

    open override func outputFormat(forBus bus: AVAudioNodeBus) -> AVAudioFormat {
        inputFormat(forBus: bus)
    }

    static func format(of input: IsomerAudioInputFormat) -> AVAudioFormat {
        guard !input.isNone else { return AVAudioFormat(none: ()) }
        return AVAudioFormat(standardFormatWithSampleRate: input.sampleRate, channels: AVAudioChannelCount(input.channels))
            ?? AVAudioFormat(none: ())
    }

    override func tapsChanged() {
        engine?.inputTapsChanged()
    }
}

open class AVAudioEngine: NSObject, @unchecked Sendable {
    private let lock = NSLock()
    private var running = false
    /// The provider recording for the engine, while it runs with a tap.
    private var recording: (any IsomerAudioInputProvider)?

    /// The microphone.
    public let inputNode: AVAudioInputNode

    public override init() {
        inputNode = AVAudioInputNode()
        super.init()
        inputNode.engine = self
    }

    open var isRunning: Bool { lock.withLock { running } }

    /// Readies the engine to start (nothing to ready here).
    open func prepare() {}

    /// Starts the engine, and the microphone if its input node has a tap.
    /// Throws when the microphone can't record (no microphone, no
    /// permission, busy).
    open func start() throws {
        try lock.withLock {
            guard !running else { return }
            if inputNode.tap(onBus: 0) != nil { try startRecording() }
            running = true
        }
    }

    /// Stops the engine and the microphone; no tap is called after it returns.
    open func stop() {
        let stopping = lock.withLock {
            running = false
            return takeRecording()
        }
        // Outside the lock: the provider waits for a chunk it's handing a
        // tap, and the tap may ask the engine something.
        stopping?.stop()
    }

    open func pause() {
        stop()
    }

    open func reset() {}

    /// A tap put on or taken off the input while the engine runs starts or
    /// stops the microphone.
    func inputTapsChanged() {
        let stopping: (any IsomerAudioInputProvider)? = lock.withLock {
            guard running else { return nil }
            if inputNode.tap(onBus: 0) == nil { return takeRecording() }
            if recording == nil { try? startRecording() }
            return nil
        }
        stopping?.stop()
    }

    /// (Holding the lock.)
    private func startRecording() throws {
        guard let tap = inputNode.tap(onBus: 0) else { return }
        guard let provider = IsomerAVFoundation.provider, !provider.inputFormat.isNone else {
            throw AVAudioConverter.error("there is no microphone to record from")
        }
        let input = provider.inputFormat
        let delivery = TapDelivery(input: input, tap: tap)
        let frames = Int(tap.bufferSize > 0 ? tap.bufferSize : 4096)
        guard provider.start(frames: frames, samples: { delivery.deliver($0) }) else {
            throw AVAudioConverter.error("the microphone didn't start (no permission, or in use)")
        }
        recording = provider
    }

    /// The provider recording, no longer the engine's (holding the lock;
    /// the caller stops it after letting go).
    private func takeRecording() -> (any IsomerAudioInputProvider)? {
        defer { recording = nil }
        return recording
    }
}

/// The microphone's chunks, as the tap's buffers: in the bus's own format,
/// or converted to the tap's, with each buffer's sample time.
private final class TapDelivery: @unchecked Sendable {
    let input: IsomerAudioInputFormat
    let tap: AVAudioNode.Tap
    let busFormat: AVAudioFormat
    let converter: AVAudioConverter?
    var sampleTime: AVAudioFramePosition = 0

    init(input: IsomerAudioInputFormat, tap: AVAudioNode.Tap) {
        self.input = input
        self.tap = tap
        busFormat = AVAudioInputNode.format(of: input)
        if let wanted = tap.format, wanted != busFormat {
            converter = AVAudioConverter(from: busFormat, to: wanted)
        } else {
            converter = nil
        }
    }

    func deliver(_ samples: [Float]) {
        let channels = max(1, input.channels)
        let frames = samples.count / channels
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: busFormat, frameCapacity: AVAudioFrameCount(frames)) else { return }
        for frame in 0..<frames {
            for channel in 0..<channels {
                buffer.setSample(samples[frame * channels + channel], frame, channel: channel)
            }
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        let time = AVAudioTime(sampleTime: sampleTime, atRate: busFormat.sampleRate)
        sampleTime += AVAudioFramePosition(frames)
        guard let converter else {
            tap.block(buffer, time)
            return
        }
        let capacity = AVAudioFrameCount(Double(frames) * converter.outputFormat.sampleRate / busFormat.sampleRate) + 32
        guard let converted = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else { return }
        var given = false
        var problem: NSError?
        _ = converter.convert(to: converted, error: &problem) { _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return buffer
        }
        guard problem == nil, converted.frameLength > 0 else { return }
        tap.block(converted, AVAudioTime(sampleTime: time.sampleTime, atRate: converter.outputFormat.sampleRate))
    }
}
