// The hosts' side of Isomer's AVFoundation: the swift_ffi interface a host
// implements where the app's Swift can't reach the platform's microphone
// itself (Android's AudioRecord, in Kotlin), adapted into
// IsomerAVFoundation's provider. Android's runtime hands its host to
// `installIsomerAudioInputHost` before the runtime starts; an app's own
// provider, installed with `IsomerAVFoundation.install(_:)`, wins.
//
// The host is called from any thread (AVAudioEngine is used from an app's
// own audio actor), and hands its recording back through
// `isomerAudioInputReceived` from its recording thread: Float32 samples,
// little-endian, interleaved, as bytes.

import Foundation
import IsomerAVFoundation
import IsomerFFI

/// The key of Isomer's audio input host among the injected dependencies.
@ExportedEnum
public enum AudioInputHostKey: String {
    case isomerAudioInput
}

/// A platform's microphone. Called from any thread.
@ExportedInterface(namespace: "isomer")
public protocol AudioInputHost {
    /// An IsomerAudioAuthorization (AVAuthorizationStatus) raw value.
    func authorization() -> Int32
    /// Asks the user where the platform asks; answers the authorization after.
    func requestAuthorization() async -> Int32
    /// The rate the microphone records at, 0 without one.
    func inputSampleRate() -> Double
    /// Its channels, 0 without one.
    func inputChannels() -> Int32
    /// Starts recording, chunks of about `frames` frames handed back through
    /// `isomerAudioInputReceived`; false when it can't.
    func startInput(frames: Int32) -> Bool
    /// Stops recording; no chunk comes back after it returns.
    func stopInput()
    /// Takes the platform's audio focus for recording; false when refused.
    func requestFocus(duckOthers: Bool) -> Bool
    func abandonFocus()
}

/// A chunk of the recording: Float32 samples, little-endian, interleaved.
@ExportedFunction(namespace: "isomer")
public func isomerAudioInputReceived(samples: [UInt8]) {
    guard let receiver = HostAudioInputProvider.receiver else { return }
    let count = samples.count / 4
    var floats = [Float](repeating: 0, count: count)
    samples.withUnsafeBytes { bytes in
        for index in 0..<count {
            floats[index] = Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)))
        }
    }
    receiver(floats)
}

/// Installs the host as the platform's microphone (what Android's runtime
/// calls before it starts).
@ExportedFunction(namespace: "isomer")
public func installIsomerAudioInputHost(host: any AudioInputHost) {
    let box = HostBox(host)
    IsomerAVFoundation.platformProvider = { HostAudioInputProvider(box.host) }
}

/// Installs what the host injected under `AudioInputHostKey`'s key, keeping
/// a host already installed where it injected none.
public func installInjectedAudioInputHost() {
    let key = AudioInputHostKey.isomerAudioInput
    if let host = (dependencies[key] as? Lazy<any AudioInputHost>)?.value ?? dependencies[key] as? any AudioInputHost {
        installIsomerAudioInputHost(host: host)
    }
}

private final class HostBox: @unchecked Sendable {
    let host: any AudioInputHost
    init(_ host: any AudioInputHost) { self.host = host }
}

/// IsomerAVFoundation's provider over a host.
final class HostAudioInputProvider: IsomerAudioInputProvider, @unchecked Sendable {
    let host: any AudioInputHost

    private static let lock = NSLock()
    nonisolated(unsafe) private static var current: (@Sendable ([Float]) -> Void)?

    /// Who the recording's chunks go to: the engine recording now.
    static var receiver: (@Sendable ([Float]) -> Void)? { lock.withLock { current } }

    init(_ host: any AudioInputHost) {
        self.host = host
    }

    var authorization: IsomerAudioAuthorization {
        IsomerAudioAuthorization(rawValue: host.authorization()) ?? .restricted
    }

    func requestAuthorization(_ answer: @escaping @Sendable (IsomerAudioAuthorization) -> Void) {
        let box = HostBox(host)
        Task {
            let status = await box.host.requestAuthorization()
            answer(IsomerAudioAuthorization(rawValue: status) ?? .restricted)
        }
    }

    var inputFormat: IsomerAudioInputFormat {
        IsomerAudioInputFormat(sampleRate: host.inputSampleRate(), channels: Int(host.inputChannels()))
    }

    func start(frames: Int, samples: @escaping @Sendable ([Float]) -> Void) -> Bool {
        Self.lock.withLock { Self.current = samples }
        guard host.startInput(frames: Int32(clamping: frames)) else {
            Self.lock.withLock { Self.current = nil }
            return false
        }
        return true
    }

    func stop() {
        host.stopInput()
        Self.lock.withLock { Self.current = nil }
    }

    func activate(duckOthers: Bool) -> Bool {
        host.requestFocus(duckOthers: duckOthers)
    }

    func deactivate() {
        host.abandonFocus()
    }
}
