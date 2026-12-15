// AVFoundation's audio formats and buffers, as Apple's AVFAudio has them
// (AVFoundation re-exports AVFAudio, so `import AVFoundation` reaches them):
// linear PCM in Float32, Float64, Int16 or Int32, interleaved or not.

import Foundation

public typealias AVAudioFrameCount = UInt32
public typealias AVAudioPacketCount = UInt32
public typealias AVAudioChannelCount = UInt32
public typealias AVAudioFramePosition = Int64
public typealias AVAudioNodeBus = Int

/// A PCM sample's type (Apple's raw values).
public enum AVAudioCommonFormat: UInt, Sendable {
    case otherFormat = 0
    case pcmFormatFloat32 = 1
    case pcmFormatFloat64 = 2
    case pcmFormatInt16 = 3
    case pcmFormatInt32 = 4

    var bytesPerSample: Int {
        switch self {
        case .otherFormat: 0
        case .pcmFormatFloat32, .pcmFormatInt32: 4
        case .pcmFormatFloat64: 8
        case .pcmFormatInt16: 2
        }
    }
}

/// An audio format: its sample type, rate, channels and layout. Two formats
/// are equal when all of those are, as Apple's `isEqual(_:)` has it.
open class AVAudioFormat: NSObject, @unchecked Sendable {
    public let commonFormat: AVAudioCommonFormat
    public let sampleRate: Double
    public let channelCount: AVAudioChannelCount
    public let isInterleaved: Bool

    /// Nil for a format AVAudioFormat can't describe (no channels, a rate of
    /// 0, `.otherFormat`).
    public init?(commonFormat format: AVAudioCommonFormat, sampleRate: Double, channels: AVAudioChannelCount, interleaved: Bool) {
        guard format != .otherFormat, sampleRate > 0, channels > 0 else { return nil }
        commonFormat = format
        self.sampleRate = sampleRate
        channelCount = channels
        isInterleaved = interleaved
    }

    /// Float32, deinterleaved: the format Apple's engine works in.
    public convenience init?(standardFormatWithSampleRate sampleRate: Double, channels: AVAudioChannelCount) {
        self.init(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: channels, interleaved: false)
    }

    /// A format of no microphone (an input node's where there is none): 0 Hz
    /// and no channels, as Apple's input node reports it.
    init(none: Void) {
        commonFormat = .pcmFormatFloat32
        sampleRate = 0
        channelCount = 0
        isInterleaved = false
    }

    /// Float32 and deinterleaved.
    public var isStandard: Bool { commonFormat == .pcmFormatFloat32 && !isInterleaved }

    open override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? AVAudioFormat else { return false }
        return commonFormat == other.commonFormat && sampleRate == other.sampleRate
            && channelCount == other.channelCount && isInterleaved == other.isInterleaved
    }

    open override var hash: Int {
        var hasher = Hasher()
        hasher.combine(commonFormat)
        hasher.combine(sampleRate)
        hasher.combine(channelCount)
        hasher.combine(isInterleaved)
        return hasher.finalize()
    }

    open override var description: String {
        "<AVAudioFormat: \(channelCount) ch, \(sampleRate) Hz, \(commonFormat), \(isInterleaved ? "interleaved" : "deinterleaved")>"
    }
}

/// Audio data in a format.
open class AVAudioBuffer: NSObject, @unchecked Sendable {
    public let format: AVAudioFormat

    init(format: AVAudioFormat) {
        self.format = format
    }
}

/// PCM samples: `frameCapacity` frames of room, `frameLength` of them valid.
/// A deinterleaved format has one buffer per channel, an interleaved one a
/// single buffer whose frames are `stride` samples apart, as Apple's.
open class AVAudioPCMBuffer: AVAudioBuffer, @unchecked Sendable {
    public let frameCapacity: AVAudioFrameCount
    /// The valid frames (at most `frameCapacity`).
    public var frameLength: AVAudioFrameCount {
        get { length }
        set { length = min(newValue, frameCapacity) }
    }
    private var length: AVAudioFrameCount = 0

    /// Samples between one frame and the next in a channel's buffer.
    public var stride: Int { format.isInterleaved ? Int(format.channelCount) : 1 }

    private let buffers: Int
    private let samplesPerBuffer: Int
    private let storage: UnsafeMutableRawPointer
    private let pointers: UnsafeMutablePointer<UnsafeMutableRawPointer>

    public init?(pcmFormat format: AVAudioFormat, frameCapacity: AVAudioFrameCount) {
        guard format.channelCount > 0, format.commonFormat.bytesPerSample > 0 else { return nil }
        self.frameCapacity = frameCapacity
        buffers = format.isInterleaved ? 1 : Int(format.channelCount)
        samplesPerBuffer = Int(frameCapacity) * (format.isInterleaved ? Int(format.channelCount) : 1)
        let bytes = format.commonFormat.bytesPerSample
        storage = .allocate(byteCount: max(1, buffers * samplesPerBuffer * bytes), alignment: 16)
        storage.initializeMemory(as: UInt8.self, repeating: 0, count: max(1, buffers * samplesPerBuffer * bytes))
        pointers = .allocate(capacity: buffers)
        for index in 0..<buffers {
            pointers[index] = storage + index * samplesPerBuffer * bytes
        }
        super.init(format: format)
    }

    deinit {
        storage.deallocate()
        pointers.deallocate()
    }

    /// The channels' Float32 samples; nil unless the format is Float32.
    public var floatChannelData: UnsafePointer<UnsafeMutablePointer<Float>>? {
        channelData(.pcmFormatFloat32, Float.self)
    }

    /// The channels' Int16 samples; nil unless the format is Int16.
    public var int16ChannelData: UnsafePointer<UnsafeMutablePointer<Int16>>? {
        channelData(.pcmFormatInt16, Int16.self)
    }

    /// The channels' Int32 samples; nil unless the format is Int32.
    public var int32ChannelData: UnsafePointer<UnsafeMutablePointer<Int32>>? {
        channelData(.pcmFormatInt32, Int32.self)
    }

    private func channelData<T>(_ wanted: AVAudioCommonFormat, _: T.Type) -> UnsafePointer<UnsafeMutablePointer<T>>? {
        guard format.commonFormat == wanted else { return nil }
        return UnsafeRawPointer(pointers).assumingMemoryBound(to: UnsafeMutablePointer<T>.self)
    }

    /// Frame `frame`'s sample of `channel`, as a Float (-1…1).
    func sample(_ frame: Int, channel: Int) -> Float {
        let (buffer, index) = place(frame, channel)
        let base = pointers[buffer]
        switch format.commonFormat {
        case .pcmFormatFloat32: return base.assumingMemoryBound(to: Float.self)[index]
        case .pcmFormatFloat64: return Float(base.assumingMemoryBound(to: Double.self)[index])
        case .pcmFormatInt16: return Float(base.assumingMemoryBound(to: Int16.self)[index]) / 32768
        case .pcmFormatInt32: return Float(Double(base.assumingMemoryBound(to: Int32.self)[index]) / 2147483648)
        case .otherFormat: return 0
        }
    }

    /// Sets frame `frame`'s sample of `channel` from a Float (-1…1).
    func setSample(_ value: Float, _ frame: Int, channel: Int) {
        let (buffer, index) = place(frame, channel)
        let base = pointers[buffer]
        let clipped = max(-1, min(1, value))
        switch format.commonFormat {
        case .pcmFormatFloat32: base.assumingMemoryBound(to: Float.self)[index] = value
        case .pcmFormatFloat64: base.assumingMemoryBound(to: Double.self)[index] = Double(value)
        case .pcmFormatInt16: base.assumingMemoryBound(to: Int16.self)[index] = Int16((clipped * 32767).rounded())
        case .pcmFormatInt32: base.assumingMemoryBound(to: Int32.self)[index] = Int32((Double(clipped) * 2147483647).rounded())
        case .otherFormat: break
        }
    }

    private func place(_ frame: Int, _ channel: Int) -> (buffer: Int, index: Int) {
        format.isInterleaved ? (0, frame * Int(format.channelCount) + channel) : (channel, frame)
    }
}

/// A moment in an audio stream: a sample time at a rate, as a tap's
/// buffers carry it.
open class AVAudioTime: NSObject, @unchecked Sendable {
    public let sampleTime: AVAudioFramePosition
    public let sampleRate: Double
    public let hostTime: UInt64

    public init(sampleTime: AVAudioFramePosition, atRate sampleRate: Double) {
        self.sampleTime = sampleTime
        self.sampleRate = sampleRate
        hostTime = 0
    }

    init(sampleTime: AVAudioFramePosition, atRate sampleRate: Double, hostTime: UInt64) {
        self.sampleTime = sampleTime
        self.sampleRate = sampleRate
        self.hostTime = hostTime
    }

    public var isSampleTimeValid: Bool { sampleRate > 0 }
    public var isHostTimeValid: Bool { hostTime > 0 }
}
