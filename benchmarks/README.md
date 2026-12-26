# Benchmarks

Isomer beside React Native, Valdi, Flutter and Kotlin Multiplatform
(Compose Multiplatform), on a phone of each platform:
two apps, each written the same way in every framework, measured the same
way whatever draws them.

- **Tap counter**: a "Tap me" button and a label counting taps.
- **Contacts**: 1000 contacts from a canned SQLite database
  (`contacts/data/contacts.sqlite`, written by `//tools/contacts_db`), in a
  list with a search field that filters it and suggests up to five names as
  you type; a row opens the contact's details.

This is a Bazel module of its own (as `examples/` is), taking isomer by
`local_path_override` on the parent checkout:

    cd benchmarks
    bazel run //tools/bench -- --platform android --app contacts --framework all
    bazel run //tools/bench -- --platform android --app contacts --compare isomer,kotlin_multiplatform --rounds 4 --runs 10
    bazel run //tools/bench -- --platform android --app contacts --compare isomer,isomer --rounds 4 --runs 10   # the noise floor
    bazel run //tools/bench -- --platform ios --app tap_counter --framework isomer --iphone <name> --ios-signed <signed-directory>

### Comparing Android rendering paths

See the [Pixel 3a comparison](results/tap-counter-pixel-3a/) for captures and frame traces.

Run the same Swift counter with Jetpack Compose and MetalRenderer on one
phone. Use portrait, light appearance, en-US, default font size and the
same resolution, display density and refresh rate throughout.

    bazel run //tools/bench -- --platform android --app tap_counter --compare isomer,metal_renderer --rounds 4 --runs 10
    adb pull /sdcard/Android/media/dev.isomer.bench.harness/ ./counter-captures/

The two release APKs have different package names and renderer defaults.
The harness checks the active layers, finds the indigo button in each
initial image and taps its center. For MetalRenderer it times presentations
on the SurfaceView. The fixture has no clock or network inputs. Screenshots
before warmup and after the last tap are outside the measurement windows.
The saved images mask the clock and notifications without cropping. The JSON
records the top mask height (`maskedTopPx`), initial button bounds (`button`),
physical tap coordinates (`tapPointPx`) and settled bounds (`finalButton`).
A change in label width can shift the stack, so inspect both bounds.
Keep each round's JSON and PNGs with the checkout revision and backend
startup log. Compare matching counts including warmups, excluding system
bars. Check for missed taps before interpreting latency or CPU results.

The Android runner requests per-layer frame timestamps for both sides of
this pair, in either order. For direct instrumentation pass `-e frames true`.
Use the raw `tapFrames` in each pulled JSON file. Each layer lists desired
presentation, actual presentation and ready times in nanoseconds. Compare
distinct presentation times after `report` to see how long each app keeps
drawing. Tap latency ends at the first presentation queued after the report.
CPU work includes all app threads from touch-down through one second after
the report, with idle work subtracted. Animations during that second count
even after the label has changed.

### Comparing iPhone rendering paths

See the [iPhone XS comparison](results/tap-counter-iphone-xs/) for paired timings, captures and the dark appearance difference.

The iOS tap counter has three rendering paths. `isomer` builds the shared
SwiftUI source against system SwiftUI. `metal_renderer` compiles it against
Isomer and draws with MetalRenderer. `direct_metal` uses a hand-written
Metal pipeline with two text quads and a rounded button. UIKit provides
font rasters and touch delivery. The direct path includes pipeline creation
at startup and a new count texture on each change. It reuses the button
label. Both Metal paths rasterize changed text on the CPU and upload it.
The comparison includes layout and tree processing as well as differences
in texture handling. Both draw on demand. The direct view requests display
on a change and the Isomer runtime schedules the renderer.
All three use BenchHost and the same XCUITest coordinate taps. Both Metal
views occupy the window's safe area so the content has the same viewport
as SwiftUI. The separate manual-draw benchmark keeps its full window.

After obtaining the signed benchmark artifact containing all three builds,
run from this directory on one iPhone in portrait, with light appearance,
standard text size and unchanged display zoom.

    bazel run //tools/bench -- --platform ios --app tap_counter --compare isomer,metal_renderer --iphone <name> --ios-signed <signed-directory> --rounds 4
    bazel run //tools/bench -- --platform ios --app tap_counter --compare direct_metal,metal_renderer --iphone <name> --ios-signed <signed-directory> --rounds 4

Install the signed app named in each side's instructions before running
the test archives. Keep each pair's results in a separate directory. When
importing with `--ios-results`, use the original `--rounds`, `--startups`,
`--warmups` and `--runs`. The runner checks sample counts for every round
before pooling them. Metal comparisons also check the tested bundle ID
and require the same viewport and screenshot scale across both captures,
both apps and every round. The pooled JSON keeps these as `counterViewport`
(width and height in points, then image scale). Use the matching test runner
when collecting new samples. Earlier archives lack the bundle-specific record.

The fixture has no time-dependent content. The harness requests English
and en_US. Keep the build revision, phone model, OS, viewport, scale and
sample counts with each result. The test attaches screenshots at count zero
and after all taps to each xcresult outside the timed intervals. The final
attachment uses the host's completed tap count. The three renderer cells
require a startup sample per launch and a latency, work and idle sample
per tap including warmups. A missed presentation fails the run. Check the
displayed count, compare matching images at native resolution excluding
system bars, and review differences before accepting any reference.
The latency estimate runs from touch end to the next display refresh
after the first submission following the app's report. The test logs
`BENCH metalClock [1]` for Metal presentation requests and `[0]` for Core
Animation commits. Both Metal counters require the presentation clock.
The estimate excludes subsequent display composition. The older manual
`ISO_BENCH` cells end at command submission and use a different clock.

The runner builds each app optimized (each framework's own release build),
installs it on the phone Nimbus lends, measures, and writes
`results/<platform>.json` and the table below. Android goes through adb
(`--serial`, the phone attached by default). The iPhone goes through
Nimbus' CLI, `nimbus`, where one is configured: the phone leased by its name
in Device Utility, each app's .ipa and its own zip of the XCUITest bundle
uploaded, the tests run there, the .xcresult read back. Without `nimbus` (an
agent's container) the runner prints those steps for Nimbus' MCP tools,
and `--ios-results <directory>` reads the results they downloaded;
`--android-results <directory>` does the same for the Android harness's
files (`<package>[.<tag>].json`) when another drove the phone.

## Results

Measured on lab phones lent by Nimbus. Medians with their 95% confidence
intervals; each metric's method, and how to read an interval, is below.

<!-- results -->
### Android (Pixel 3a, 2026-12-17)

| App | Framework | Size | Download | Startup | Scroll |
| --- | --- | ---: | ---: | ---: | ---: |
| tap_counter | Isomer | 16.8 MB | 15.8 MB | 328 ms [327, 338] |  |
| tap_counter | React Native | 15.3 MB | 6.3 MB | 246 ms [236, 250] |  |
| tap_counter | Valdi | 11.4 MB | 10.7 MB | 494 ms [489, 503] |  |
| tap_counter | Flutter | 14.8 MB | 7.0 MB | 320 ms [312, 326] |  |
| tap_counter | Kotlin Multiplatform | 0.8 MB | 0.7 MB | 236 ms [232, 241] |  |
| contacts | Isomer | 17.4 MB | 16.4 MB | 574 ms [565, 581] | 2.0% janky |
| contacts | React Native | 20.8 MB | 8.5 MB | 408 ms [384, 422] | 1.0% janky |
| contacts | Valdi | 11.9 MB | 11.2 MB | 589 ms [578, 607] | 11.0% janky |
| contacts | Flutter | 16.4 MB | 7.7 MB | 366 ms [350, 374] | 0.0% janky |
| contacts | Kotlin Multiplatform | 2.4 MB | 1.8 MB | 288 ms [284, 293] | 0.0% janky |

Latency (from the input to the first frame after the app's report reaching the display) and work (the process's CPU time over the interaction, less its quiet rate): medians, [95% confidence intervals], interquartile ranges, and the latency in frames. "Not quiet": the app was still busy in the quiet window (its median CPU rate there, against its quietest interaction's), so the work isn't measured.

| App | Framework | Interaction | Latency | Frames | IQR | Work | IQR | Runs |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| tap_counter | Isomer | Tap | 50 ms [48, 57] | 3.0 | 10 ms | 152 ms [152, 154] | 2.4 ms | 30 |
| tap_counter | React Native | Tap | 64 ms [63, 65] | 3.8 | 4.2 ms | 1.8 ms [0.0, 3.5] | 5.2 ms | 30 |
| tap_counter | Valdi | Tap | 45 ms [39, 51] | 2.7 | 16 ms | 17 ms [16, 18] | 2.3 ms | 30 |
| tap_counter | Flutter | Tap | 60 ms [59, 62] | 3.6 | 6.7 ms | 153 ms [152, 154] | 3.1 ms | 30 |
| tap_counter | Kotlin Multiplatform | Tap | 47 ms [46, 48] | 2.8 | 6.5 ms | 166 ms [162, 168] | 12 ms | 30 |
| contacts | Isomer | Open | 64 ms [62, 68] | 3.9 | 7.2 ms | 46 ms [45, 46] | 1.6 ms | 30 |
| contacts | Isomer | Back | 178 ms [175, 182] | 10.7 | 10 ms | 114 ms [113, 115] | 2.5 ms | 30 |
| contacts | Isomer | Search | 107 ms [77, 119] | 6.4 | 57 ms | 136 ms [88, 174] | 158 ms | 30 |
| contacts | React Native | Open | 80 ms [79, 80] | 4.8 | 1.4 ms | 88 ms [86, 91] | 11 ms | 30 |
| contacts | React Native | Back | 112 ms [107, 116] | 6.7 | 16 ms | not quiet (234 ms/s) |  | 30 |
| contacts | React Native | Search | 110 ms [89, 154] | 6.6 | 85 ms | 189 ms [106, 208] | 144 ms | 30 |
| contacts | Valdi | Open | 56 ms [55, 57] | 3.4 | 3.0 ms | 129 ms [125, 134] | 14 ms | 30 |
| contacts | Valdi | Back | 109 ms [106, 111] | 6.5 | 8.4 ms | 124 ms [122, 128] | 7.2 ms | 30 |
| contacts | Valdi | Search | 114 ms [79, 159] | 6.8 | 102 ms | 121 ms [58, 151] | 119 ms | 30 |
| contacts | Flutter | Open | 61 ms [57, 63] | 3.6 | 9.0 ms | 168 ms [164, 170] | 7.8 ms | 30 |
| contacts | Flutter | Back | 119 ms [109, 127] | 7.1 | 22 ms | 158 ms [156, 160] | 5.4 ms | 30 |
| contacts | Flutter | Search | 64 ms [57, 72] | 3.8 | 24 ms | 24 ms [16, 31] | 22 ms | 30 |
| contacts | Kotlin Multiplatform | Open | 62 ms [61, 63] | 3.7 | 2.9 ms | 216 ms [215, 217] | 3.2 ms | 30 |
| contacts | Kotlin Multiplatform | Back | 110 ms [107, 113] | 6.6 | 9.1 ms | 170 ms [169, 170] | 2.5 ms | 30 |
| contacts | Kotlin Multiplatform | Search | 56 ms [54, 59] | 3.4 | 7.4 ms | 17 ms [14, 22] | 9.8 ms | 30 |

Interleaved comparisons (B − A: the difference of the medians, [its 95% confidence interval]). A difference is shown where its interval excludes 0 and it is larger than the metric's noise floor (below): the interval pools the rounds' runs, so it misses what varies from one round to the next.

| App | A | B | Rounds | Metric | A | B | B − A |
| --- | --- | --- | ---: | --- | ---: | ---: | ---: |
| tap_counter | Isomer | Kotlin Multiplatform | 4 | Startup | 299 ms | 210 ms | -90 [-93, -84] |
| tap_counter | Isomer | Kotlin Multiplatform | 4 | Tap latency | 48 ms | 47 ms | -1.4 [-8.3, +1.8] |
| tap_counter | Isomer | Kotlin Multiplatform | 4 | Tap work | 157 ms | 165 ms | +8.1 [+1.8, +10] |
| contacts | Isomer | Kotlin Multiplatform | 4 | Startup | 554 ms | 266 ms | -288 [-294, -284] |
| contacts | Isomer | Kotlin Multiplatform | 4 | Open latency | 64 ms | 63 ms | -1.0 [-2.1, +0.5] |
| contacts | Isomer | Kotlin Multiplatform | 4 | Open work | 45 ms | 216 ms | +171 [+169, +173] |
| contacts | Isomer | Kotlin Multiplatform | 4 | Back latency | 177 ms | 109 ms | -68 [-70, -63] |
| contacts | Isomer | Kotlin Multiplatform | 4 | Back work | 114 ms | 170 ms | +56 [+55, +58] |
| contacts | Isomer | Kotlin Multiplatform | 4 | Search latency | 107 ms | 58 ms | -49 [-56, -18] |
| contacts | Isomer | Kotlin Multiplatform | 4 | Search work | 133 ms | 16 ms | -117 [-129, -52] |
| tap_counter | Isomer | Isomer (A/A) | 4 | Startup | 301 ms | 300 ms | -1.0 [-4.0, +5.5] |
| tap_counter | Isomer | Isomer (A/A) | 4 | Tap latency | 47 ms | 46 ms | -0.6 [-1.6, +0.9] |
| tap_counter | Isomer | Isomer (A/A) | 4 | Tap work | 159 ms | 159 ms | -0.0 [-2.5, +2.7] |
| contacts | Isomer | Isomer (A/A) | 4 | Startup | 548 ms | 544 ms | -3.0 [-7.0, +4.0] |
| contacts | Isomer | Isomer (A/A) | 4 | Open latency | 64 ms | 68 ms | +4.2 [+0.7, +7.3] |
| contacts | Isomer | Isomer (A/A) | 4 | Open work | 45 ms | 45 ms | -0.0 [-1.0, +1.3] |
| contacts | Isomer | Isomer (A/A) | 4 | Back latency | 178 ms | 178 ms | -0.3 [-3.0, +2.6] |
| contacts | Isomer | Isomer (A/A) | 4 | Back work | 114 ms | 115 ms | +1.5 [+0.6, +2.3] |
| contacts | Isomer | Isomer (A/A) | 4 | Search latency | 105 ms | 104 ms | -1.6 [-25, +28] |
| contacts | Isomer | Isomer (A/A) | 4 | Search work | 135 ms | 138 ms | +2.9 [-73, +75] |

Noise floor (A/A: the same app as both sides; the larger end of its B − A interval, the smallest difference these runs can tell from none):

| Metric | Noise floor |
| --- | ---: |
| Back latency | ±3.0 ms |
| Back work | ±2.3 ms |
| Open latency | ±7.3 ms |
| Open work | ±1.3 ms |
| Search latency | ±28 ms |
| Search work | ±75 ms |
| Startup | ±7.0 ms |
| Tap latency | ±1.6 ms |
| Tap work | ±2.7 ms |

### iOS (iPhone XS, 2026-12-17)

| App | Framework | Size | Download | Startup | Scroll |
| --- | --- | ---: | ---: | ---: | ---: |
| tap_counter | Isomer | 0.1 MB* | 0.1 MB* | 206 ms [199, 229] |  |
| tap_counter | React Native | 5.6 MB | 5.5 MB | 249 ms [238, 265] |  |
| tap_counter | Valdi | 8.4 MB | 8.3 MB | 302 ms [301, 316] |  |
| tap_counter | Flutter | 6.1 MB | 6.1 MB | 268 ms [267, 272] |  |
| tap_counter | Kotlin Multiplatform | 8.6 MB | 8.6 MB | 274 ms [264, 285] |  |
| contacts | Isomer | 0.2 MB* | 0.2 MB* | 306 ms [299, 320] | 0.0% janky |
| contacts | React Native | 6.9 MB | 6.9 MB | 301 ms [294, 304] | 0.0% janky |
| contacts | Valdi | 8.8 MB | 8.8 MB | 316 ms [311, 322] | 0.0% janky |
| contacts | Flutter | 7.0 MB | 6.9 MB | 288 ms [283, 302] | 0.0% janky |
| contacts | Kotlin Multiplatform | 11.4 MB | 11.3 MB | 295 ms [285, 298] | 4.8% janky |

Latency (from the input to the first frame after the app's report reaching the display) and work (the process's CPU time over the interaction, less its quiet rate): medians, [95% confidence intervals], interquartile ranges, and the latency in frames. "Not quiet": the app was still busy in the quiet window (its median CPU rate there, against its quietest interaction's), so the work isn't measured.

| App | Framework | Interaction | Latency | Frames | IQR | Work | IQR | Runs |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| tap_counter | Isomer | Tap | 24 ms [24, 27] | 1.5 | 6.3 ms | 36 ms [35, 37] | 2.8 ms | 30 |
| tap_counter | React Native | Tap | 26 ms [25, 28] | 1.6 | 5.6 ms | 18 ms [17, 19] | 2.6 ms | 30 |
| tap_counter | Valdi | Tap | 28 ms [27, 30] | 1.7 | 5.5 ms | 13 ms [13, 14] | 2.3 ms | 30 |
| tap_counter | Flutter | Tap |  |  |  | 98 ms [97, 100] | 6.0 ms | 30 |
| tap_counter | Kotlin Multiplatform | Tap | 25 ms [24, 27] | 1.5 | 6.9 ms | 87 ms [86, 91] | 7.7 ms | 30 |
| contacts | Isomer | Open | 66 ms [58, 77] | 4.0 | 22 ms | 93 ms [91, 98] | 11 ms | 30 |
| contacts | Isomer | Back | 93 ms [90, 109] | 5.6 | 23 ms | 104 ms [99, 109] | 12 ms | 30 |
| contacts | Isomer | Search | not measured (XCUITest’s typing, below) | | | | | |
| contacts | React Native | Open | 30 ms [22, 34] | 1.8 | 13 ms | 112 ms [110, 115] | 8.2 ms | 30 |
| contacts | React Native | Back | 67 ms [65, 72] | 4.0 | 12 ms | 119 ms [118, 124] | 8.2 ms | 30 |
| contacts | React Native | Search | not measured (XCUITest’s typing, below) | | | | | |
| contacts | Valdi | Open | 26 ms [25, 30] | 1.6 | 6.7 ms | 46 ms [44, 47] | 4.6 ms | 30 |
| contacts | Valdi | Back | 29 ms [25, 30] | 1.7 | 7.9 ms | 34 ms [33, 36] | 5.5 ms | 30 |
| contacts | Valdi | Search | not measured (XCUITest’s typing, below) | | | | | |
| contacts | Flutter | Open |  |  |  | 202 ms [196, 206] | 14 ms | 30 |
| contacts | Flutter | Back |  |  |  | 202 ms [198, 206] | 11 ms | 30 |
| contacts | Flutter | Search | not measured (XCUITest’s typing, below) | | | | | |
| contacts | Kotlin Multiplatform | Open | 59 ms [55, 63] | 3.5 | 10.0 ms | 243 ms [238, 247] | 11 ms | 30 |
| contacts | Kotlin Multiplatform | Back | 59 ms [56, 62] | 3.5 | 8.5 ms | 229 ms [227, 240] | 17 ms | 30 |
| contacts | Kotlin Multiplatform | Search | not measured (XCUITest’s typing, below) | | | | | |

Interleaved comparisons (B − A: the difference of the medians, [its 95% confidence interval]). A difference is shown where its interval excludes 0 and it is larger than the metric's noise floor (below): the interval pools the rounds' runs, so it misses what varies from one round to the next.

| App | A | B | Rounds | Metric | A | B | B − A |
| --- | --- | --- | ---: | --- | ---: | ---: | ---: |
| tap_counter | Isomer | Kotlin Multiplatform | 4 | Startup | 205 ms | 269 ms | +64 [+61, +67] |
| tap_counter | Isomer | Kotlin Multiplatform | 4 | Tap latency | 27 ms | 27 ms | +0.4 [-3.2, +3.9] |
| tap_counter | Isomer | Kotlin Multiplatform | 4 | Tap work | 36 ms | 87 ms | +51 [+49, +54] |
| contacts | Isomer | Kotlin Multiplatform | 4 | Startup | 300 ms | 292 ms | -7.9 [-18, -2.8] |
| contacts | Isomer | Kotlin Multiplatform | 4 | Open latency | 65 ms | 58 ms | -6.8 [-16, +1.3] |
| contacts | Isomer | Kotlin Multiplatform | 4 | Open work | 96 ms | 235 ms | +139 [+134, +145] |
| contacts | Isomer | Kotlin Multiplatform | 4 | Back latency | 92 ms | 62 ms | -30 [-41, -26] |
| contacts | Isomer | Kotlin Multiplatform | 4 | Back work | 104 ms | 230 ms | +126 [+120, +133] |
| tap_counter | Isomer | Isomer (A/A) | 4 | Startup | 206 ms | 204 ms | -2.7 [-8.6, +2.6] |
| tap_counter | Isomer | Isomer (A/A) | 4 | Tap latency | 24 ms | 27 ms | +2.9 [-2.1, +4.9] |
| tap_counter | Isomer | Isomer (A/A) | 4 | Tap work | 35 ms | 36 ms | +1.1 [-0.5, +2.8] |
| contacts | Isomer | Isomer (A/A) | 3 | Startup | 301 ms | 300 ms | -0.5 [-5.2, +4.5] |
| contacts | Isomer | Isomer (A/A) | 3 | Open latency | 63 ms | 60 ms | -2.4 [-20, +2.9] |
| contacts | Isomer | Isomer (A/A) | 3 | Open work | 96 ms | 92 ms | -4.2 [-22, -0.2] |
| contacts | Isomer | Isomer (A/A) | 3 | Back latency | 94 ms | 92 ms | -2.6 [-19, +9.8] |
| contacts | Isomer | Isomer (A/A) | 3 | Back work | 106 ms | 107 ms | +1.5 [-5.8, +6.6] |

Noise floor (A/A: the same app as both sides; the larger end of its B − A interval, the smallest difference these runs can tell from none):

| Metric | Noise floor |
| --- | ---: |
| Back latency | ±19 ms |
| Back work | ±6.6 ms |
| Open latency | ±20 ms |
| Open work | ±22 ms |
| Startup | ±8.6 ms |
| Tap latency | ±4.9 ms |
| Tap work | ±2.8 ms |

\* Isomer on the iPhone is the app on Apple's own SwiftUI, in the system, so its size isn't like-for-like with the frameworks that ship their runtime in the app.

<!-- /results -->

Android: the lab's Pixel 3a on Android 12 (API 32, build SP2A.220505.008),
measured on 2026-12-17 between 02:31 and 03:15 UTC, one app at a time.
Each framework's release build for arm64-v8a (below, "Builds"), compiled
`speed` by ART before it was measured. Each median is of 10 cold starts,
and 30 taps, 30 opens and 30 backs, and 30 searches (each key of "ma", "lee"
and "sar" typed, then deleted, and again), each after 3 unmeasured
warm-ups; Scroll is the janky share of all the frames presented over 10
flings (between 440 and 1152 frames an app). The interleaved
comparisons ran after them (4 rounds of 10 of each interaction a side,
after 2 warm-ups, and 5 cold starts).

iPhone: the lab's iPhone XS on iOS 18.7.10 (22H374), measured on
2026-12-17 between 05:07 and 06:12 UTC, one app at a time, with the
builds CI's `bench-sign` run signed from this method's hosts. (That job is
gone since: at the moment nothing in CI signs these builds, so measuring on
the iPhone again needs it back first, or the builds of `--ios-unsigned-out`
signed another way with build_tools' `sign apple`.) Each median is
of 10 cold starts, and 30 taps, 30 opens and 30 backs after 3 unmeasured
warm-ups; Scroll is the janky share of the bench host's frames over 10
flings. The interleaved comparisons ran after them, between 06:12 and
07:25 UTC: 4 rounds a side of 10 taps, opens and backs after 2 warm-ups,
and 10 cold starts (the signed tests take no BENCH_STARTUPS yet). The A/A
run of the contacts app has 3 rounds: one round's results were lost when
the lab's Nimbus restarted mid-run.

What the iPhone doesn't measure yet:

- Search: XCUITest's typing still fails on iOS 18. The predicate wait on the
  results label works, but with the keyboard up XCUITest's queries time out
  ("Timed out while evaluating UI query"), in typing itself (React Native's
  app, after 18 of 33 keys) or in the last read of the label (Isomer's,
  Valdi's), and Isomer's host had recorded only 23 searches of the 33 keys
  typed. Not run for Flutter and Kotlin Multiplatform. Typing from the app's
  side (the bench host inserting the text into the focused field) would
  avoid XCUITest's queries.
- Flutter's latency and scrolling: the bench host saw none of Flutter's
  frames presented on the iPhone (no latency, and no frames over the flings,
  so its "0.0%" scroll counted nothing), while its work is measured. The host
  hooks a CAMetalLayer drawable's present and the contents of a framework's
  own IOSurface layer (Compose Multiplatform's frames come through that way);
  this Flutter build presents some other way. To find on a simulator before
  the next run. Flutter's apps also report from a post-frame callback, after
  the frame with the change is built, which can time them a frame late.
- Every app's quiet rate on the iPhone is about 22 to 28 ms of CPU a second:
  mostly the bench host's own persistent display link and run loop observer,
  which the subtraction removes from the work.

## What is measured, and how

Every app links the same small native **bench host** (`host/android`,
`host/ios`), which notes each input before any framework sees it and is
told by the app when the change that input asked for is ready. The
framework's code only reports `changed(kind)` (and `begin(kind)` where the
span starts in its own code, as search's does): Isomer directly; React
Native through a native module; Flutter through a method channel; Valdi
through a native module; Kotlin Multiplatform through an interface each
platform's app implements. Where each app reports is its own (the counter
changed, the details appeared, the results were set), so each framework's
way of getting a change to the screen is inside the numbers.

Each tap, open, back and search is measured on its own, with nothing else
asked of the app until it is over, and gives two numbers:

- **Latency**: from the input to the first frame presented after the app's
  report, in milliseconds, and in frames at the phone's refresh rate. The
  end is the first frame after the report, not the first after the touch:
  a button's press and ripple animations present frames before the change.
  - Android: from the input's own event time (`MotionEvent`/`KeyEvent`
    event time; the touch's or the key's ACTION_UP, which is when a tap or
    Back acts), to when SurfaceFlinger presented the first frame the app
    queued after the report, on any of its buffer layers (the window's, or
    Flutter's SurfaceView): `dumpsys SurfaceFlinger --latency`, cleared
    before each interaction, whose lines give each frame's queue time (its
    desired present time, which no app here sets) and its actual present
    time, on the same clock as the input's. Not the first frame presented
    after the report: a press animation's frame queued just before the
    report is often presented just after it, without the change. An app
    that reports after its frame is built (Flutter's post-frame callbacks)
    can have that frame queued before its report reaches the host, and be
    timed to the next one. The input's time is UiAutomator's injection, so
    the touch panel's own latency isn't in it.
  - iOS: from the touch's end (`UITouch.timestamp`), to the first frame the
    app submitted after the report (a Core Animation commit: a main run
    loop observer after Core Animation's own; or, in an app that draws with
    Metal, as Flutter and Compose Multiplatform do, its Metal layer
    presenting a frame: a `CAMetalLayer` drawable presented, or, for a
    layer of the framework's own that presents IOSurfaces as its contents,
    as Compose Multiplatform's `CMPMetalLayer` does, its contents set;
    whichever the app draws with, as its first content showed), rounded up to the next vsync on a persistent
    `CADisplayLink`'s grid. An estimate of when the frame starts on its way
    to the display, not when it is lit: the render server's composition
    (about a frame) comes after it, alike for every framework.
  - Search starts where the query reaches the app's code (`begin`), on both,
    latency and work alike, so it is the search's own cost, not the
    keyboard's (a typed letter reaches an Android app through the
    keyboard's connection, not as a key event the host sees).
  - What it isn't: the touch panel's and the display's latency (the same for
    every framework on a phone), or how long the change took to compute
    (a change computed in 2 ms or 12 ms can make the same frame).
- **Work**, the number that compares what frameworks cost: the process's CPU
  time over all of its threads (so React Native's JavaScript thread,
  Flutter's raster and UI threads and Compose's render thread count), from
  the interaction's first input (the touch's or key's ACTION_DOWN; search:
  `begin`) to 1000 ms after the report (a press animation can go on for
  800 ms after it), less what the process spends doing nothing: its CPU rate
  over a quiet window from 1500 to 2000 ms after the report, scaled to the
  work's window.
  - Android: the first field of each thread's `/proc/self/task/<tid>/schedstat`
    (ns; the calling thread's own CPU clock for the thread reading it), each
    thread's difference summed (the host's own thread that reads them after
    the report left out). A thread that ends inside the window is lost;
    one running on another core as it is read lags by up to a scheduler tick.
  - iOS: `getrusage(RUSAGE_SELF)` (µs; every thread, ended ones too).
  - Work counts whatever the app draws for the interaction: a button's
    ripple (Isomer's, Flutter's and Compose's apps animate one for about
    0.6 to 0.8 s; React Native's and Valdi's don't) or an animated page
    transition (Compose's and Flutter's navigation animate; Isomer's on
    Android doesn't) costs CPU an app without one doesn't spend. Compare
    work between apps that show the same thing.
  - An app busy all the time pays its quiet rate in the window too, which
    the subtraction removes: React Native's apps' main thread runs at about
    55 to 75 ms of CPU a second while idle on the Pixel 3a (the others at
    about 0), so their work is the small difference of two large numbers.
    An interaction whose quiet window was busier than its app's quietest
    interaction's by more than 50 ms/s isn't given a work ("not quiet").
  - What it isn't: the system's work for the app (SurfaceFlinger's or the
    render server's composition, the input pipeline), or the GPU's. And
    UiAutomator and XCUITest turn accessibility on while they drive the
    app, so work includes each framework's accessibility updates, which a
    user without assistive technology doesn't pay for (Flutter, for one,
    builds its semantics tree only then).

Each interaction is run 3 times first, unmeasured (warm-ups), then 30 times.
The tables give each median with its **95% confidence interval** (a
percentile bootstrap: the runs resampled with replacement 10,000 times, the
interval the middle 95% of the resamples' medians span) and the
**interquartile range** (the middle half of single runs). The interval says
how well the median is known; the IQR how much single runs vary. Two
frameworks' medians differ by more than chance only where the interval of
their difference excludes 0, which the runner's interleaved comparison
gives (`--compare A,B`): A's runs and B's in alternating rounds (A B A B …,
so that whatever drifts over the run, the phone's temperature or what else
it does, falls on both alike), and the 95% interval of B's median less A's.
An A/A comparison (the same app as both sides) gives each metric's **noise
floor**: the smallest difference these runs can tell from none. Read a
difference as real only where its interval excludes 0 and it is larger than
that floor: the bootstrap pools the rounds' runs, so it misses variation
from one round to the next, and on the Pixel 3a two of the ten A/A
intervals (Open latency, +4.2 ms; Back work, +1.5 ms) excluded 0. Search's
floor is wide (±28 ms latency, ±75 ms work) because each key's query
differs in cost; resampling by key (each key's runs against the same key's)
would narrow it.

| Metric | Android (an instrumentation on the phone, `harness/android_bench`) | iOS (XCUITest, `harness/ios_bench`) |
| --- | --- | --- |
| **App size** | the release APK for arm64-v8a, and gzip -9'd (Download: frameworks differ in whether the APK stores native libraries compressed) | the release .ipa for arm64, and gzip -9'd |
| **Startup** | cold start (`am force-stop`, `am start -W`): to the first content (the host's `reportFullyDrawn`), 10 runs | the process's start to the first display frame after the first content, 10 runs |
| **Tap** | the counter's button tapped (a point found once) | the same, a coordinate tap |
| **Scroll** | the contacts list flung 10 times: frames presented for the app's buffer layer (`dumpsys SurfaceFlinger --latency`), the share over 1.5 refresh intervals | the same flings: the bench host's frames from each fling's touch to 1.5 s after it lifts (the display link's vsyncs, which a busy main thread misses, or a Metal app's presented drawables), the share of intervals over 1.5 refreshes |
| **Navigation** | the first contact (a tap on its name) opened, then Back | the same (the navigation bar's back button, the page's own Back, or the edge swipe) |
| **Search** | "ma", "lee", "sar" typed a key at a time, then deleted, over again until there are enough: each key a search | the same |

Builds: Isomer's apps with `--config=android_release` / `-c opt`; React
Native with Hermes, its release variant and R8; Flutter `--release`
(`--split-per-abi` on Android); Valdi's with `-c opt`; Kotlin Multiplatform's
release variant with R8 and a Release archive. ART compiles every
app `speed` before it is measured, as the earlier matrix did.

## Drag

A drag's frames, Isomer against plain Jetpack Compose on Android
(docs/host_updates.md says what Isomer's Compose host does with a frame):
`drag_cards/isomer` (DragCards.swift under the Compose renderer) and
`drag_cards/native_compose`, the same screen in Compose: a paged row of six
cards, each a column of text, an icon, a shaped background and five buttons
of a custom style, whose offset, scale and opacity follow one drag.

    bazel build //drag_cards/isomer:drag_cards_android_apk //drag_cards/native_compose:drag_cards_native_apk

On the phone (or a Waydroid lease), for each app: install it, start it,
`dumpsys gfxinfo <package> reset`, drag it back and forth with
`input swipe` (twenty swipes of 600 ms across the middle of the screen,
alternating direction), then read `dumpsys gfxinfo <package>`: the frames,
the janky share and the 50th and 90th percentiles. For Isomer,
`setprop log.tag.IsoStats DEBUG` before it starts logs, per patch, how many
nodes composed (`[iso-stats]` in logcat): a drag frame should compose none.

On the iPhone the same source is built twice: on Apple's own SwiftUI
(`drag_cards_native_ios`), and compiled against Isomer's frameworks with its
tree drawn by Apple's tree head, IsomerTreeView (`drag_cards_tree_ios`;
docs/host_updates.md, "Apple"). Both link the bench host, which records
each drag (a touch from down to up): the display frames' intervals (a
CADisplayLink on the main run loop) and the main thread's and the process's
CPU time per frame, with the tree head's own counters (`drag.nodeBodies`:
node views evaluated per frame).

    bazel build -c opt --ios_multi_cpus=sim_arm64 //drag_cards/isomer:drag_cards_native_ios //drag_cards/isomer:drag_cards_tree_ios

On a simulator (a macOS VM's), for each app: install it, then run
harness/ios_bench's `testDrag` with `BENCH_BUNDLE_ID` naming it (twenty
drags of 0.6 of the screen at 400 points a second, alternating); it prints
the bench host's results as `BENCH drag <json>`. `testDragHitches` measures
the same drags with `XCTHitchMetric` where the OS has it.

On the web the same pair is Isomer's against a page of plain DOM and script
(no framework): `drag_cards/isomer:drag_cards_web` (DragCards.swift under
the DOM renderer) and `drag_cards/plain_dom`, the same screen written by
hand as a tuned page moves things (the drag's values written once a frame
as transforms and opacities, on elements with `will-change`).
`@isomer//tools/testing/drag_bench` serves each page, opens it in headless
Chrome with the CPU slowed to a phone's, drags it back and forth through
Chrome's own input pipeline (twenty swipes of 600 ms, 300 px, alternating)
and reports the frames' intervals, the main thread's work per frame that
moved something (script, style, layout), long tasks and, for Isomer, how
each patch applied (`window.__isoPatchStats`):

    bazel build -c opt //drag_cards/isomer:drag_cards_web_site
    bazel run @isomer//tools/testing/drag_bench -- --chrome <chrome> --throttle 4 \
        --site isomer=<the site's folder>?renderer=dom --site plain=$PWD/drag_cards/plain_dom

docs/host_updates.md ("Web measured") has the results.

### DOM and MetalRenderer in the same browser

See the [paired SwiftShader runs and captures](results/drag-cards-swiftshader/README.md)
for an example of software WebGPU and DOM results in both orders.

Use the same optimized site for both paths. Supply the Chrome binary and
the absolute site directory from the build above. An odd swipe count
leaves the second card centered for the final capture.

    bazel run @isomer//tools/testing/drag_bench -- --chrome "$CHROME" \
        --site "dom=$SITE?renderer=dom" --site "metal=$SITE?renderer=webGPU" \
        --throttle 1 --width 800 --height 600 --swipes 5 --swipe-ms 600 \
        --revision "$(git rev-parse HEAD)" --captures "$PWD/drag-images" --json "$PWD/drag.json"

The fixture uses fixed cards without clock-dependent content. The harness
requests en-US, UTC, light appearance, sRGB and scale 1. Each page opens
in a fresh browser profile. Images 0 and 1 follow site order. Compare the
initial and settled images separately. Repeat with reversed site order
and a fresh output directory. Keep the browser version, device, graphics
driver and revision with the output. A software adapter measures a software
path and should be reported separately.

Startup measures navigation through the animation callback after the
first observed DOM content or GPU submission. Frame intervals measure
browser animation callbacks. A frame counts as active when it includes a
DOM mutation or at least one WebGPU queue submission. Neither signal
proves display presentation. Main-thread work excludes GPU execution.
The screenshots sit outside the timing window. On a Linux test host
requiring explicit WebGPU enablement, append
`--chrome-flag --enable-unsafe-webgpu --chrome-flag --enable-features=Vulkan`
for both sites. For a headless software run on Linux arm64, Chromium 156
also needed `--chrome-flag --use-angle=swiftshader --chrome-flag --use-vulkan=swiftshader`
to composite the canvas into screenshots. Use the same flags in both
orders and label the results as SwiftShader. Inspect the captures before
comparing them. A blank canvas despite queue submissions can indicate
that screenshot compositing failed.

The earlier measurements (Isomer's delivery modes, 2025's frameworks on a
Pixel 3a and an iPhone, desktop hosts) are kept in [history.md](history.md).

## Layout

| Path | What |
| --- | --- |
| `tap_counter/<framework>/`, `contacts/<framework>/` | each app, in `isomer`, `react_native`, `flutter`, `kotlin_multiplatform` (each non-Bazel app's README says how it builds) |
| `valdi/` | Valdi's two apps, one Valdi workspace (its own Bazel module), and their native module |
| `tap_counter/isomer/<platform>/…` | Isomer's earlier counter cells: compiled, wasm, JavaScriptCore, Metal, native, desktop |
| `drag_cards/isomer/`, `drag_cards/native_compose/`, `drag_cards/plain_dom/` | the drag repro, Isomer's (Android and the web), plain Compose's (Android) and plain DOM's (the web), and on the iPhone Isomer's tree head and Apple's SwiftUI (`drag_cards/isomer/apple/`) |
| `contacts/data/` | the canned database |
| `host/` | the native bench host every app links |
| `harness/` | the earlier harnesses (Jetpack Macrobenchmark, XCUITest) and the iOS in-app signposts |
| `isomer/` | Isomer-only benchmarks: the wasm engines' iOS app, headless frames |
| `tools/` | the runner, the database's writer, and the module's own tools |
