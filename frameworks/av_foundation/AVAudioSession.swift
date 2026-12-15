// AVAudioSession and the microphone's permission, as Apple's iPhone has
// them, over the platform's microphone (IsomerAVFoundation's provider). A
// session made active takes the platform's audio focus (Android's), and
// gives it back when made inactive; its category and mode are kept as set.

import Foundation
import IsomerAVFoundation

open class AVAudioSession: NSObject, @unchecked Sendable {
    public struct Category: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let ambient = Category(rawValue: "AVAudioSessionCategoryAmbient")
        public static let soloAmbient = Category(rawValue: "AVAudioSessionCategorySoloAmbient")
        public static let playback = Category(rawValue: "AVAudioSessionCategoryPlayback")
        public static let record = Category(rawValue: "AVAudioSessionCategoryRecord")
        public static let playAndRecord = Category(rawValue: "AVAudioSessionCategoryPlayAndRecord")
        public static let multiRoute = Category(rawValue: "AVAudioSessionCategoryMultiRoute")
    }

    public struct Mode: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let `default` = Mode(rawValue: "AVAudioSessionModeDefault")
        public static let voiceChat = Mode(rawValue: "AVAudioSessionModeVoiceChat")
        public static let videoChat = Mode(rawValue: "AVAudioSessionModeVideoChat")
        public static let gameChat = Mode(rawValue: "AVAudioSessionModeGameChat")
        public static let videoRecording = Mode(rawValue: "AVAudioSessionModeVideoRecording")
        public static let measurement = Mode(rawValue: "AVAudioSessionModeMeasurement")
        public static let moviePlayback = Mode(rawValue: "AVAudioSessionModeMoviePlayback")
        public static let spokenAudio = Mode(rawValue: "AVAudioSessionModeSpokenAudio")
        public static let voicePrompt = Mode(rawValue: "AVAudioSessionModeVoicePrompt")
    }

    public struct CategoryOptions: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }

        public static let mixWithOthers = CategoryOptions(rawValue: 0x1)
        public static let duckOthers = CategoryOptions(rawValue: 0x2)
        public static let allowBluetooth = CategoryOptions(rawValue: 0x4)
        public static let defaultToSpeaker = CategoryOptions(rawValue: 0x8)
        public static let interruptSpokenAudioAndMixWithOthers = CategoryOptions(rawValue: 0x11)
        public static let allowBluetoothA2DP = CategoryOptions(rawValue: 0x20)
        public static let allowAirPlay = CategoryOptions(rawValue: 0x40)
        public static let overrideMutedMicrophoneInterruption = CategoryOptions(rawValue: 0x80)
    }

    public struct SetActiveOptions: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }

        public static let notifyOthersOnDeactivation = SetActiveOptions(rawValue: 1)
    }

    private static let shared = AVAudioSession()

    public static func sharedInstance() -> AVAudioSession { shared }

    private let lock = NSLock()
    private var currentCategory = Category.soloAmbient
    private var currentMode = Mode.default
    private var currentOptions: CategoryOptions = []
    private var active = false

    open var category: Category { lock.withLock { currentCategory } }
    open var mode: Mode { lock.withLock { currentMode } }
    open var categoryOptions: CategoryOptions { lock.withLock { currentOptions } }

    open func setCategory(_ category: Category) throws {
        try setCategory(category, mode: mode, options: [])
    }

    open func setCategory(_ category: Category, options: CategoryOptions = []) throws {
        try setCategory(category, mode: mode, options: options)
    }

    open func setCategory(_ category: Category, mode: Mode, options: CategoryOptions = []) throws {
        lock.withLock {
            currentCategory = category
            currentMode = mode
            currentOptions = options
        }
    }

    open func setMode(_ mode: Mode) throws {
        lock.withLock { currentMode = mode }
    }

    /// Takes the platform's audio focus (quieting others' sound for
    /// `.duckOthers`), or gives it back. Throws when the platform refuses it.
    open func setActive(_ active: Bool, options: SetActiveOptions = []) throws {
        let provider = IsomerAVFoundation.provider
        if active {
            let duck = categoryOptions.contains(.duckOthers)
            guard provider?.activate(duckOthers: duck) ?? true else {
                throw AVAudioConverter.error("the platform didn't give the session its audio focus")
            }
        } else {
            provider?.deactivate()
        }
        lock.withLock { self.active = active }
    }

    /// Whether the microphone may be used, as AVAudioSession's (deprecated)
    /// recordPermission had it.
    public enum RecordPermission: UInt, Sendable {
        case undetermined = 1970168948
        case denied = 1684369017
        case granted = 1735552628
    }

    open var recordPermission: RecordPermission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined: .undetermined
        case .authorized: .granted
        case .denied, .restricted: .denied
        }
    }

    open func requestRecordPermission(_ response: @escaping @Sendable (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio, completionHandler: response)
    }
}

public struct AVMediaType: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let audio = AVMediaType(rawValue: "soun")
    public static let video = AVMediaType(rawValue: "vide")
}

public enum AVAuthorizationStatus: Int, Sendable {
    case notDetermined = 0
    case restricted = 1
    case denied = 2
    case authorized = 3
}

/// Capture devices' permission, as Apple's AVCaptureDevice asks it. Only
/// audio is here (the microphone); video is `.restricted`.
open class AVCaptureDevice: NSObject, @unchecked Sendable {
    open class func authorizationStatus(for mediaType: AVMediaType) -> AVAuthorizationStatus {
        guard mediaType == .audio, let provider = IsomerAVFoundation.provider else { return .restricted }
        return AVAuthorizationStatus(rawValue: Int(provider.authorization.rawValue)) ?? .restricted
    }

    /// Asks the user where the platform asks (only while undetermined) and
    /// answers whether the app may record, from any thread.
    open class func requestAccess(for mediaType: AVMediaType, completionHandler handler: @escaping @Sendable (Bool) -> Void) {
        guard mediaType == .audio, let provider = IsomerAVFoundation.provider else {
            handler(false)
            return
        }
        switch provider.authorization {
        case .authorized: handler(true)
        case .denied, .restricted: handler(false)
        case .notDetermined: provider.requestAuthorization { handler($0 == .authorized) }
        }
    }

    open class func requestAccess(for mediaType: AVMediaType) async -> Bool {
        await withCheckedContinuation { continuation in
            requestAccess(for: mediaType) { continuation.resume(returning: $0) }
        }
    }
}

/// The app's audio, as iOS 17's AVAudioApplication: the microphone's permission.
open class AVAudioApplication: NSObject, @unchecked Sendable {
    public enum RecordPermission: Int, Sendable {
        case undetermined = 1970168948
        case denied = 1684369017
        case granted = 1735552628
    }

    public static let shared = AVAudioApplication()

    open var recordPermission: RecordPermission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined: .undetermined
        case .authorized: .granted
        case .denied, .restricted: .denied
        }
    }

    open class func requestRecordPermission(completionHandler response: @escaping @Sendable (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio, completionHandler: response)
    }

    open class func requestRecordPermission() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }
}
