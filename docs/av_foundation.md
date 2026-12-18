# AVFoundation's audio input off Apple's platforms

`import AVFoundation` builds on Android, the web, Linux and Windows against
Isomer's AVFoundation (`frameworks/av_foundation`): Apple's API for recording
from the microphone, a strict subset of its interface, reading an audio input
provider that IsomerAVFoundation (`shared/isomer_av_foundation`) holds. On
Apple's platforms the same source builds against Apple's AVFoundation, so an
app's AVAudioEngine code runs everywhere unchanged.

    swift_library(
        name = "feature",
        srcs = ["Feature.swift"],
        deps = ["@isomer//:av_foundation"],   # Apple's on Apple's platforms
    )

On Android and the web, where the app's Swift toolchains register Isomer's
implicit frameworks (from 0.72), a library imports AVFoundation with no
dependency named, as against Apple's SDK; naming `@isomer//:av_foundation`
still works. On Android the app declares the microphone:
`isomer_android_app(microphone = True)` (or `isomer_android_aar(microphone =
True)`, or RECORD_AUDIO in an embedding app's own manifest with
`isomer_android_library(microphone = True)`), which also links Isomer's
AVFoundation. An app whose libraries use AVFoundation without it stops
before linking, naming the attribute (docs/hermetic_toolchains.md,
"CoreLocation and AVFoundation: linked by permission"). A web app links it
always, with no microphone yet.

## What's there

- **`AVAudioEngine`** and its **`inputNode`** (`AVAudioInputNode`):
  - `inputFormat(forBus:)` / `outputFormat(forBus:)`: the microphone's
    format, Float32 and deinterleaved; 0 Hz and no channels where there is
    no microphone (what an app checks before it taps);
  - `installTap(onBus:bufferSize:format:block:)` (`format: nil` is the bus's
    own; another format is converted to) and `removeTap(onBus:)`;
  - `prepare()`, `start()` (throws when the microphone can't record),
    `stop()`, `isRunning`.
- **`AVAudioFormat`** (equal by sample type, rate, channels and layout),
  **`AVAudioPCMBuffer`** (`frameCapacity`, `frameLength`,
  `floatChannelData`, `int16ChannelData`, `int32ChannelData`, `stride`),
  **`AVAudioTime`**, and the counts (`AVAudioFrameCount` and the rest).
- **`AVAudioConverter`**: `init?(from:to:)`, `inputFormat`, `outputFormat`,
  `reset()`, `convert(to:from:)` at one rate, and
  `convert(to:error:withInputFrom:)` with its input block's statuses
  (`.haveData`, `.noDataNow`, `.endOfStream`): sample types, channels (mono
  by the mean of many) and the rate (linear interpolation, its place kept
  from one call to the next).
- **`AVAudioSession`**: `sharedInstance()`, `setCategory(_:mode:options:)`,
  `setActive(_:options:)`, the categories, modes and options, and the
  (deprecated) `recordPermission` / `requestRecordPermission(_:)`.
- The microphone's permission: **`AVCaptureDevice`**'s
  `authorizationStatus(for: .audio)` and `requestAccess(for: .audio)`, and
  iOS 17's **`AVAudioApplication`** (`recordPermission`,
  `requestRecordPermission`).

Not here: playback, output, mixer and player nodes, files, the camera.

## Threads

Nothing is bound to the main actor, as on Apple's platforms: an engine is
made, started, tapped and stopped from any thread (an app's own audio
actor, say). A tap's block is called on the recording thread, a buffer at a
time; `stop()` returns once no tap will be called again.

## Providers

The provider is the process's microphone: Android's runtime installs one over
AudioRecord as it starts. An app with an audio stack of its own (canned
samples in a test, another capture library) installs its own before its
first engine starts, and the platform's isn't used:

    import IsomerAVFoundation

    IsomerAVFoundation.install(MyAudioInputProvider())

A provider (`IsomerAudioInputProvider`) answers the permission and its
format, and starts and stops recording, handing interleaved Float32 chunks
to the engine from its own thread. With no provider (the web, Linux, Windows)
there is no microphone.

## On Android

`AndroidAudioInputHost` (the runtime's Kotlin, over the swift_ffi interface
`AudioInputHost` in `shared/isomer_audio_host`):

- records mono Float32 at 16 kHz where the device allows it (what speech
  wants), else at 48 or 44.1 kHz, from `VOICE_RECOGNITION`, on a thread of
  its own;
- asks for RECORD_AUDIO through the hosting activity, as CoreLocation asks
  for location;
- makes `AVAudioSession.setActive(true)` Android's transient audio focus
  (others duck with `.duckOthers`, else pause), and `setActive(false)` give
  it back.

## Checked

`//frameworks/av_foundation/tests:av_foundation_test`, on Linux, with a
microphone the test installs: no microphone, formats and buffers, the
converter (sample types, channels, a rate changed a buffer at a time, input
that runs dry, a wrong format), taps in the bus's format and in another,
start and stop off the main thread, a tap added or removed while running, a
microphone that won't start, the session's focus, the permission, and an
app's own provider over the platform's.
