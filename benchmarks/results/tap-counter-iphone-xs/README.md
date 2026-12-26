# Tap Counter on iPhone XS

The three renderers produced similar tap latency on this phone. The gaps
between paired medians were 0.22 ms and 0.54 ms. Running second shifted
median latency by about 1 ms in each group, so this run cannot reliably
rank the renderers by latency.

## Measurements

Medians on one iPhone XS running iOS 18.7.10 (22H374) on 20 December 2026.
Each row pools 12 process starts and 40 measured taps over four rounds.
The two MetalRenderer rows are independent measurements in different pairs.
All 16 rounds reached count 13 after three warmups and ten measured taps.

| Pair | Renderer | Startup (ms) | Tap latency (ms) | CPU per tap (ms) | Idle (ms/s) |
| --- | --- | ---: | ---: | ---: | ---: |
| First | SwiftUI | 205.51 | 24.53 | 34.79 | 22.87 |
| First | MetalRenderer | 220.46 | 24.75 | 16.48 | 22.28 |
| Second | Hand-written Metal | 217.85 | 23.79 | 13.60 | 21.72 |
| Second | MetalRenderer | 218.63 | 24.33 | 17.73 | 22.37 |

SwiftUI started about 15 ms sooner than MetalRenderer. Its median CPU time
per tap was about 18 ms higher. In the second pair MetalRenderer used about
4 ms more CPU per tap than the hand-written path. CPU includes all activity
in the measurement window, including interaction feedback. The two Metal
apps also differ in layout and how they reuse textures. These measurements
cannot isolate the cost of layout or predict performance in a larger app.

[BenchHost](../../host/ios/BenchHost.swift) measures startup from process
start to the display link callback after content is ready. Tap latency runs
from touch end to the first submission after the app reports the change,
rounded up to the display link grid (about 16.68 ms). SwiftUI uses a Core
Animation commit. Both Metal apps use drawable presentation. The display
can show the frame later. CPU covers touch-down through one second after
the report, less the estimated idle cost sampled 1.5–2 seconds after the report.

See the [round medians and order effects](rounds.md) and the raw samples
for the [SwiftUI pair](swiftui/) and [direct Metal pair](direct/).
In each directory the letter names the side and the number names the round.
Each JSON contains startup, latency and work in ms, idle in ms/s, the
viewport in points plus scale, and the presentation clock flag (1 for Metal).
The later MetalRenderer set shifted by −0.42 ms in latency and +1.24 ms in
CPU per tap relative to the earlier set. Device temperature and background
work were uncontrolled.

## Captures

| Count | SwiftUI | MetalRenderer | Hand-written Metal |
| --- | --- | --- | --- |
| 0 | ![SwiftUI at zero](swiftui-0.png) | ![MetalRenderer at zero](metalrenderer-0.png) | ![Direct Metal at zero](directmetal-0.png) |
| 13 | ![SwiftUI after tapping](swiftui-13.png) | ![MetalRenderer after tapping](metalrenderer-13.png) | ![Direct Metal after tapping](directmetal-13.png) |

**The SwiftUI pair ran with different appearances.** SwiftUI followed
the phone's dark appearance. The [compiled MetalRenderer host](https://github.com/AttilaTheFun/isomer/issues/634)
set a white background and omitted the system appearance update, leaving
the runtime in light mode. The hand-written Metal fixture clears to white
by design. These captures record the difference. For a matched follow-up,
pin light appearance before launching each app and test dark mode separately.

The phone reported 375 × 812 pt at 3×. XCTest exported 1124 × 2436 px.
For the images here, we removed 168 px at each end vertically to exclude
system bars. The width and scale are unchanged. Within each renderer and
count, all cropped images matched byte for byte across rounds. The following bounds
are inclusive in the original captures, measured from the top left.
Button pixels are within 12 per channel of #5957D6. Label pixels above
the button differ from the background by more than 50 in red and have
red and blue channels less than 25 apart. Antialiasing affects the edges.

| Renderer | Button x | Button y | Label y | Label width at 0 / 13 |
| --- | --- | --- | --- | --- |
| SwiftUI | 392–732 | 1239–1371 | 1108–1162 | 401 / 427 |
| MetalRenderer | 393–731 | 1240–1375 | 1106–1159 | 401 / 426 |
| Hand-written Metal | 392–732 | 1238–1371 | 1107–1161 | 401 / 426 |

The three button centers share x = 562 px. Their vertical centers are
within 3 px (1 pt). The MetalRenderer button is slightly taller, and
its label sits a few pixels higher. These images record the run and
leave existing visual references unchanged.

## Reproduction

The [original workflow run](https://github.com/AttilaTheFun/isomer/actions/runs/50608803141)
retained its artifacts for one day. Its `bench-sign` job is gone since. To
rebuild, build [ab2c560](https://github.com/AttilaTheFun/isomer/commit/ab2c5601bcaf227f2c5a650e4e0545548a121341)
with `--ios-unsigned-out` and sign the result for the test phone.
The three optimized apps and the test runner came from the same archive.
Keep one phone in portrait throughout. Launch in English with en_US.
The counter depends only on the tap count. Capture before and after
the taps, outside the measured windows.

Follow the [iPhone comparison instructions](../../README.md#comparing-iphone-rendering-paths)
from `benchmarks/` with these arguments for both preparation and import.

```sh
bazel run //tools/bench -- --platform ios --app tap_counter \
  --compare isomer,metal_renderer --ios-signed "$SIGNED" \
  --rounds 4 --startups 3 --warmups 3 --runs 10
bazel run //tools/bench -- --platform ios --app tap_counter \
  --compare direct_metal,metal_renderer --ios-signed "$SIGNED" \
  --rounds 4 --startups 3 --warmups 3 --runs 10
```

Run the SwiftUI pair first and the direct Metal pair second. For each pair,
A is the first named app and B is MetalRenderer. Run A1 B1 B2 A2 B3 A3 A4 B4.
Use only `testStartup` and `testTap` in BenchUITests. Wait 2.5 s between
taps. Save each result before starting the next run. Add `--ios-results`
with the corresponding pair's directory to import. A previous runner at
077ae30 rejected the one-pixel width discrepancy. Its failed run contributes
no samples here.
