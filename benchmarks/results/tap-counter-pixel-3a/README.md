# Tap Counter on Pixel 3a

Compose showed the first response 5.8 ms sooner in order A and 7.2 ms
sooner in order B. MetalRenderer used less CPU over the measurement window.
The two paths did different amounts of work. Across all 20 measured taps
per renderer, Compose presented 48–50 frames after each report and
MetalRenderer presented one. The traces alone cannot identify the animation
or establish a per-frame speedup.

## Measurements

Each row links to the original samples. Startup lists all three cold starts
in milliseconds from Android's Fully drawn log. Other columns are medians
over ten taps after three warmups. No measured tap was missed.

| Order and renderer | Startup (ms) | Input to display (ms) | CPU (ms) | Last frame after report (ms) | Presents after report |
| --- | --- | ---: | ---: | ---: | ---: |
| [A1 Compose](compose-pA.json) | 293, 298, 297 | 53.8 | 177.0 | 803.8 | 49 |
| [A2 MetalRenderer](metal-pA.json) | 324, 320, 312 | 59.5 | 14.2 | 44.8 | 1 |
| [B1 MetalRenderer](metal-pB.json) | 266, 341, 275 | 52.2 | 14.6 | 37.0 | 1 |
| [B2 Compose](compose-pB.json) | 254, 256, 259 | 45.1 | 178.2 | 799.5 | 48.5 |

The [harness](../../harness/android_bench/kotlin/dev/isomer/bench/harness/BenchScenarios.kt)
times input to presentation of the first frame with a desired timestamp
after the app's report. CPU time subtracts measured idle work. To count
presents, take the distinct second timestamps in each tap's frame triples
across the recorded layers that exceed the report timestamp. A frame queued
earlier can contribute to this count. MetalRenderer tracks the SurfaceView.

## Visual comparison

| Count | Compose | MetalRenderer |
| --- | --- | --- |
| 0 | ![Compose before taps](compose-0.png) | ![Metal before taps](metal-0.png) |
| 13 | ![Compose after taps](compose-13.png) | ![Metal after taps](metal-13.png) |

Both orders produced byte-identical PNGs for each renderer and count.
The harness masked the top 77 pixels. Exclude system bars when comparing.
Compose places the stack near the upper left on a tinted background.
Its button moves 16 px right as the count widens. MetalRenderer keeps
the button centered on white. Its label and button edges appear softer.
These captures document differences and do not update reference images.

### Compose centering follow-up

The paired runs above predate [the Compose alignment change](https://github.com/AttilaTheFun/isomer/pull/620).
A [separate layout check](centered-compose.json) at 65c90df used the same
phone, display settings, locale and mask. Compare the [centered Compose
capture](centered-compose-0.png) with [MetalRenderer](metal-0.png) at
count zero. The detected left edges now agree at x = 388 px. Compose's
top edge is 2 px higher and its bottom edge is 6 px higher. The background
and text rendering still differ.

The Compose button stayed at the same bounds through [count four](centered-compose-4.png).
This short check included one warmup and three measured taps. It did
not reach a two-digit count or repeat the paired timing experiment.
The timing table and original captures above remain unchanged.

## Reproduction

Use Android 12 (SP2A.220505.008), portrait 1080 × 2220, 440 dpi, font
scale 1, en-US and light appearance. The fixture has no clock inputs.
[Startup messages](backend.txt) confirm Jetpack Compose and OpenGL ES 3.1
for both orders.

The counter APKs came from a local merge (e3e2e5c6) combining 54565a8,
58d313d and 731c354. To reconstruct the source, start at 54565a8 and
merge the other two revisions. Build the harness separately at 893d4d6.
Run the corresponding commands from each checkout's benchmarks directory.

    bazel build --config=android_release -c opt //tap_counter/isomer:tap_counter_android_apk //tap_counter/isomer:tap_counter_metal_renderer_android_apk
    bazel build --config=android_release -c opt //harness/android_bench:android_bench

Install the three APKs. Use the following command once per row in table
order. Set PACKAGE to isomer for Compose or metalrenderer for MetalRenderer
and TAG to pA or pB for the order.

    adb shell am instrument -w -e package dev.isomer.bench.tapcounter.$PACKAGE -e app tap_counter \
      -e scenarios startup,tap -e startups 3 -e runs 10 -e warmups 3 -e frames true -e tag $TAG \
      -e class dev.isomer.bench.harness.BenchScenarios dev.isomer.bench.harness/androidx.test.runner.AndroidJUnitRunner

See the [Android comparison instructions](../../README.md#comparing-android-rendering-paths)
for retrieving captures.
