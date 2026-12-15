// IsomerAVFoundation: what Isomer's AVFoundation reads of the platform's
// microphone, off Apple's platforms. An audio input provider (Android's
// AudioRecord, through Isomer's runtime; an app's own) is installed once per
// process, and AVAudioEngine's input node, AVAudioSession and
// AVCaptureDevice's permission read it. AVFoundation's API is Apple's alone;
// installing a provider, and what a provider does, is this module's.
//
// An app with an audio stack of its own (a test's canned samples, another
// capture library) installs its provider before its first engine starts,
// and Isomer's platform provider is not used:
//
//     IsomerAVFoundation.install(MyAudioInputProvider())
//
// With no provider (the web, Linux, Windows, a headless test with none
// installed) there is no microphone: the input node's format has no sample
// rate and no channels, the permission is `.restricted`, and an engine with
// a tap on its input fails to start. Nothing makes up a sound.
//
// Unlike Isomer's CoreLocation, nothing here is bound to the main actor:
// AVAudioEngine is used from any thread (an app's audio actor, say), and a
// provider hands its samples over on a thread of its own, as Apple's
// engine calls a tap on its render thread.

import Foundation

/// Whether the app may record, as Apple's AVAuthorizationStatus counts it.
public enum IsomerAudioAuthorization: Int32, Sendable {
    case notDetermined = 0
    case restricted = 1
    case denied = 2
    case authorized = 3
}

/// What a provider records: interleaved Float32 samples at `sampleRate`.
/// A format with no sample rate or no channels is no microphone.
public struct IsomerAudioInputFormat: Sendable, Equatable {
    public var sampleRate: Double
    public var channels: Int

    public init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = channels
    }

    /// No microphone.
    public static let none = IsomerAudioInputFormat(sampleRate: 0, channels: 0)

    public var isNone: Bool { sampleRate <= 0 || channels <= 0 }
}

/// A platform's microphone. Called from any thread.
public protocol IsomerAudioInputProvider: AnyObject, Sendable {
    var authorization: IsomerAudioAuthorization { get }
    /// Asks the user where the platform asks, and answers the authorization
    /// after (from any thread).
    func requestAuthorization(_ answer: @escaping @Sendable (IsomerAudioAuthorization) -> Void)
    /// The format it records in, `.none` without a microphone.
    var inputFormat: IsomerAudioInputFormat { get }
    /// Starts recording: `samples` gets each chunk (interleaved, in
    /// `inputFormat`, about `frames` frames) as it comes, on a thread of the
    /// provider's. False when it can't (no permission, no microphone, the
    /// microphone busy).
    func start(frames: Int, samples: @escaping @Sendable ([Float]) -> Void) -> Bool
    /// Stops recording; no chunk is handed over after it returns.
    func stop()
    /// Takes the platform's audio focus for recording (AVAudioSession's
    /// active state), quieting others' sound where `duckOthers`. False when
    /// the platform refuses it.
    func activate(duckOthers: Bool) -> Bool
    func deactivate()
}

/// The process's audio input provider.
public enum IsomerAVFoundation {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var appProvider: (any IsomerAudioInputProvider)?
    nonisolated(unsafe) private static var madePlatformProvider: (any IsomerAudioInputProvider)?
    nonisolated(unsafe) private static var makePlatformProvider: (@Sendable () -> any IsomerAudioInputProvider)?

    /// The platform's provider, made the first time one is asked for: what
    /// a platform's runtime installs (Android's, over AudioRecord). An app's
    /// own provider (`install(_:)`) wins over it.
    public static var platformProvider: (@Sendable () -> any IsomerAudioInputProvider)? {
        get { lock.withLock { makePlatformProvider } }
        set {
            lock.withLock {
                makePlatformProvider = newValue
                madePlatformProvider = nil
            }
        }
    }

    /// An app's own provider, in place of the platform's.
    public static func install(_ provider: any IsomerAudioInputProvider) {
        lock.withLock { appProvider = provider }
    }

    /// Removes an app's own provider (a test's, between tests).
    public static func uninstall() {
        lock.withLock { appProvider = nil }
    }

    /// The provider AVFoundation reads: the app's, else the platform's, else
    /// none.
    public static var provider: (any IsomerAudioInputProvider)? {
        lock.withLock {
            if let appProvider { return appProvider }
            if madePlatformProvider == nil, let makePlatformProvider { madePlatformProvider = makePlatformProvider() }
            return madePlatformProvider
        }
    }
}
