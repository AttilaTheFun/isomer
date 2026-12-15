// AVAudioConverter, as Apple's: PCM from one format to another, its sample
// type, channels (mono from many by their mean; more from fewer by copying)
// and rate (linear interpolation, its place kept from one call to the next,
// so a stream converted a buffer at a time joins up).

import Foundation

public enum AVAudioConverterInputStatus: Int, Sendable {
    case haveData = 0
    case noDataNow = 1
    case endOfStream = 2
}

public enum AVAudioConverterOutputStatus: Int, Sendable {
    case haveData = 0
    case inputRanDry = 1
    case endOfStream = 2
    case error = 3
}

public typealias AVAudioConverterInputBlock = (AVAudioPacketCount, UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer?

open class AVAudioConverter: NSObject, @unchecked Sendable {
    public let inputFormat: AVAudioFormat
    public let outputFormat: AVAudioFormat

    /// Input frames not yet past, by output channel.
    private var pending: [[Float]]
    /// Where the next output frame falls among `pending`'s frames.
    private var position = 0.0
    private var ended = false

    /// Nil when either format isn't PCM.
    public init?(from fromFormat: AVAudioFormat, to toFormat: AVAudioFormat) {
        guard fromFormat.commonFormat != .otherFormat, toFormat.commonFormat != .otherFormat,
              fromFormat.sampleRate > 0, toFormat.sampleRate > 0,
              fromFormat.channelCount > 0, toFormat.channelCount > 0 else { return nil }
        inputFormat = fromFormat
        outputFormat = toFormat
        pending = Array(repeating: [], count: Int(toFormat.channelCount))
    }

    /// Forgets what it was converting, to start a stream anew.
    open func reset() {
        pending = Array(repeating: [], count: Int(outputFormat.channelCount))
        position = 0
        ended = false
    }

    /// Input frames per output frame.
    private var ratio: Double { inputFormat.sampleRate / outputFormat.sampleRate }

    /// Converts without changing the rate: as many of `inputBuffer`'s frames
    /// as `outputBuffer` has room for.
    open func convert(to outputBuffer: AVAudioPCMBuffer, from inputBuffer: AVAudioPCMBuffer) throws {
        guard inputBuffer.format == inputFormat, outputBuffer.format == outputFormat,
              inputFormat.sampleRate == outputFormat.sampleRate else {
            throw Self.error("convert(to:from:) converts between the converter's formats at one sample rate")
        }
        let frames = min(Int(inputBuffer.frameLength), Int(outputBuffer.frameCapacity))
        for frame in 0..<frames {
            for channel in 0..<Int(outputFormat.channelCount) {
                outputBuffer.setSample(mixed(inputBuffer, frame, channel), frame, channel: channel)
            }
        }
        outputBuffer.frameLength = AVAudioFrameCount(frames)
    }

    /// Fills `outputBuffer` (up to its capacity) with input pulled from
    /// `inputBlock` as it needs it. `.haveData` when it made frames;
    /// `.inputRanDry` when the block had none now and nothing was made;
    /// `.endOfStream` once the stream ended and all of it is out.
    open func convert(to outputBuffer: AVAudioBuffer, error outError: UnsafeMutablePointer<NSError?>?,
                      withInputFrom inputBlock: AVAudioConverterInputBlock) -> AVAudioConverterOutputStatus {
        guard let output = outputBuffer as? AVAudioPCMBuffer, output.format == outputFormat else {
            outError?.pointee = Self.error("the output buffer isn't in the converter's output format")
            return .error
        }
        let capacity = Int(output.frameCapacity)
        let channels = Int(outputFormat.channelCount)
        var made = 0
        var dry = false
        while made < capacity {
            if let frame = nextFrame() {
                for channel in 0..<channels { output.setSample(frame[channel], made, channel: channel) }
                made += 1
                continue
            }
            if ended || dry { break }
            var status = AVAudioConverterInputStatus.haveData
            let wanted = AVAudioPacketCount(max(1, Int((Double(capacity - made) * ratio).rounded(.up))))
            let given = inputBlock(wanted, &status)
            switch status {
            case .haveData, .endOfStream:
                if let given {
                    guard let input = given as? AVAudioPCMBuffer, input.format == inputFormat else {
                        output.frameLength = AVAudioFrameCount(made)
                        outError?.pointee = Self.error("the input block's buffer isn't in the converter's input format")
                        return .error
                    }
                    append(input)
                }
                if status == .endOfStream { ended = true }
            case .noDataNow:
                dry = true
            }
        }
        output.frameLength = AVAudioFrameCount(made)
        dropPast()
        if made > 0 { return .haveData }
        return ended ? .endOfStream : .inputRanDry
    }

    /// The next output frame, by output channel, when the input has reached
    /// it (one frame past it, to interpolate; at the stream's end, its last).
    private func nextFrame() -> [Float]? {
        let count = pending.first?.count ?? 0
        let index = Int(position)
        let fraction = Float(position - Double(index))
        guard index < count else { return nil }
        let frame: [Float]
        if fraction == 0 || index + 1 < count {
            frame = pending.map { samples in
                fraction == 0 ? samples[index] : samples[index] * (1 - fraction) + samples[index + 1] * fraction
            }
        } else if ended {
            frame = pending.map { $0[index] }
        } else {
            return nil
        }
        position += ratio
        return frame
    }

    private func append(_ input: AVAudioPCMBuffer) {
        for frame in 0..<Int(input.frameLength) {
            for channel in 0..<pending.count {
                pending[channel].append(mixed(input, frame, channel))
            }
        }
    }

    /// Forgets the frames the next output frame is past.
    private func dropPast() {
        let past = min(Int(position), pending.first?.count ?? 0)
        guard past > 0 else { return }
        for channel in pending.indices { pending[channel].removeFirst(past) }
        position -= Double(past)
    }

    /// Output channel `channel`'s sample of `buffer`'s frame `frame`.
    private func mixed(_ buffer: AVAudioPCMBuffer, _ frame: Int, _ channel: Int) -> Float {
        let inputs = Int(buffer.format.channelCount)
        let outputs = Int(outputFormat.channelCount)
        if inputs == outputs { return buffer.sample(frame, channel: channel) }
        if outputs == 1 {
            var sum: Float = 0
            for input in 0..<inputs { sum += buffer.sample(frame, channel: input) }
            return sum / Float(inputs)
        }
        return buffer.sample(frame, channel: min(channel, inputs - 1))
    }

    static func error(_ description: String) -> NSError {
        NSError(domain: "com.apple.coreaudio.avfaudio", code: -50, userInfo: [NSLocalizedDescriptionKey: description])
    }
}
