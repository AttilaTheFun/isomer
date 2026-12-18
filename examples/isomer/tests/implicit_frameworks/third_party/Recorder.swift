// A third-party library that records from the microphone, written for
// Apple's platforms: it imports AVFoundation and its BUILD file names no
// dependency. An app that links it declares the microphone (`microphone` on
// isomer_android_app), as an iOS app declares it in its Info.plist.
import AVFoundation

/// The microphone's level, a tap's buffer at a time.
public final class Recorder {
    public let engine = AVAudioEngine()

    public init() {}

    /// The format a speech recognizer takes: mono Float32 at 16 kHz.
    public static var speechFormat: AVAudioFormat? {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
    }

    /// Starts recording, calling `level` with each buffer's peak.
    public func start(level: @escaping @Sendable (Float) -> Void) throws {
        let input = engine.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            guard let samples = buffer.floatChannelData?[0] else { return }
            var peak: Float = 0
            for index in 0..<Int(buffer.frameLength) { peak = max(peak, abs(samples[index])) }
            level(peak)
        }
        try engine.start()
    }
}
