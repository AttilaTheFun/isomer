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
    bazel run //tools/bench -- --platform ios --app tap_counter --framework isomer --iphone <name> --team <team id>

The runner builds each app optimized (each framework's own release build),
installs it on the phone Nimbus lends, measures, and writes
`results/<platform>.json` and the table below. Android goes through adb
(`--serial`, the phone attached by default). The iPhone goes through
Nimbus' CLI, `sw`, where one is configured: the phone leased by its name
in Device Utility, each app's .ipa and its own zip of the XCUITest bundle
uploaded, the tests run there, the .xcresult read back. Without `sw` (an
agent's container) the runner prints those steps for Nimbus' MCP tools,
and `--ios-results <directory>` reads the results they downloaded.

## Results

Measured on lab phones lent by Nimbus. Medians;
each metric's method is below.

<!-- results -->
### Android (Pixel 3a, 2026-12-16)

| App | Framework | Size | Download | Startup | Tap† | Scroll | Open† | Back† | Search |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| tap_counter | Isomer | 16.8 MB | 15.8 MB | 326 ms | 7 ms |  |  |  |  |
| tap_counter | React Native | 15.3 MB | 6.3 MB | 253 ms | 21 ms |  |  |  |  |
| tap_counter | Valdi | 11.4 MB | 10.7 MB | 494 ms | 18 ms |  |  |  |  |
| tap_counter | Flutter | 14.8 MB | 7.0 MB | 324 ms | 22 ms |  |  |  |  |
| tap_counter | Kotlin Multiplatform | 0.8 MB | 0.7 MB | 234 ms | 7 ms |  |  |  |  |
| contacts | Isomer | 17.4 MB | 16.3 MB | 550 ms |  | 1.9% janky | 34 ms | 90 ms | 89 ms |
| contacts | React Native | 20.8 MB | 8.5 MB | 415 ms |  | 1.1% janky | 50 ms | 87 ms | 88 ms |
| contacts | Valdi | 11.9 MB | 11.2 MB | 593 ms |  | 11.3% janky | 33 ms | 42 ms | 90 ms |
| contacts | Flutter | 16.4 MB | 7.7 MB | 358 ms |  | 0.0% janky | 30 ms | 32 ms | 33 ms |
| contacts | Kotlin Multiplatform | 2.4 MB | 1.8 MB | 296 ms |  | 0.4% janky | 64 ms | 66 ms | 21 ms |

### iOS (iPhone XS, 2026-12-17)

| App | Framework | Size | Download | Startup | Tap† | Scroll | Open† | Back† | Search |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| tap_counter | Isomer | 0.1 MB* | 0.1 MB* | 228 ms | 17 ms |  |  |  |  |
| tap_counter | React Native | 5.5 MB | 5.5 MB | 248 ms | 18 ms |  |  |  |  |
| tap_counter | Valdi | 8.3 MB | 8.3 MB | 300 ms | 18 ms |  |  |  |  |
| tap_counter | Flutter | 6.1 MB | 6.1 MB | 258 ms | 18 ms |  |  |  |  |
| tap_counter | Kotlin Multiplatform | 8.6 MB | 8.6 MB | 289 ms | 3 ms (unverified) |  |  |  |  |
| contacts | Isomer | 0.2 MB* | 0.2 MB* | 320 ms |  | not measured on iOS 18 (harness) | 42 ms | 78 ms | not measured on iOS 18 (harness) |
| contacts | React Native | 6.9 MB | 6.8 MB | 292 ms |  | not measured on iOS 18 (harness) | 17 ms | 52 ms | not measured on iOS 18 (harness) |
| contacts | Valdi | 8.8 MB | 8.8 MB | 315 ms |  | not measured on iOS 18 (harness) | 17 ms | 18 ms | not measured on iOS 18 (harness) |
| contacts | Flutter | 6.9 MB | 6.9 MB | 273 ms |  | not measured on iOS 18 (harness) | 35 ms | 18 ms | not measured on iOS 18 (harness) |
| contacts | Kotlin Multiplatform | 11.4 MB | 11.2 MB | 302 ms |  | not measured on iOS 18 (harness) | 40 ms | 51 ms | not measured on iOS 18 (harness) |

\* Isomer on the iPhone is the app on Apple's own SwiftUI, in the system, so its size isn't like-for-like with the frameworks that ship their runtime in the app.

† Frame-aligned (host timing), not comparable across frameworks. The bench
host starts its clock when the touch ends and stops it at the first display
frame callback after the app reports the change (a `CADisplayLink` on the
iPhone, a `Choreographer` frame callback on Android), so these say which
frame the change was reported in (one frame is 16.7 ms on both phones), not
what it cost or when it reached the screen. Kept as measured until the hosts
report latency to the presented frame and the main thread's work instead.

<!-- /results -->

Android: the lab's Pixel 3a on Android 12 (API 32, build SP2A.220505.008),
measured on 2026-12-16. Each framework's release build for arm64-v8a (below,
"Builds"), compiled `speed` by ART before it was measured. Each median is of
10 cold starts, 20 taps, 10 opens and 10 backs, and 16 searches (each key of
"ma", "lee" and "sar" typed, then deleted); Scroll is the janky share of all
the frames presented over 10 flings (between 361 and 1165 frames an app).

iPhone: the lab's iPhone XS on iOS 18.7.10 (22H374), measured on
2026-12-17. Each framework's release build for arm64 (below, "Builds"),
built by CI's `bench-sign` run and signed for the phone. Each median is of
10 cold starts, 20 taps, and 10 opens and 10 backs. Search and Scroll are
not measured on iOS 18 for now (the harness), and Kotlin Multiplatform's
3 ms tap is unverified (every other framework's is about one frame, 17 ms):
those marks and the size note are written by hand, so a table `--report`
writes again leaves them out until the harness measures them. Search: XCUITest's queries timed out on this
phone once the keys were typed, in every framework's app, before the
searches were read back. Scroll: iOS 18 has no `XCTHitchMetric`, and the
scrolling signposts the test falls back on counted no frames for Isomer and
React Native (a ratio of 0 that measured nothing, which the runner doesn't
keep) and sent none for Valdi; Flutter's and Kotlin Multiplatform's flings
timed out in XCUITest's queries.

## What is measured, and how

Every app links the same small native **bench host** (`host/android`,
`host/ios`), which records when an input arrives and when the app says the
change it asked for is ready. The framework's code only reports
`changed(kind)` (Isomer directly; React Native through a native module;
Flutter through a method channel; Valdi through a native module; Kotlin
Multiplatform through an interface each platform's app implements); the host
times it to the start of the first frame after the report, so each
framework's own way of getting a change to the screen is inside the number.

| Metric | Android (an instrumentation on the phone, `harness/android_bench`) | iOS (XCUITest, `harness/ios_bench`) |
| --- | --- | --- |
| **App size** | the release APK for arm64-v8a, and gzip -9'd (Download: frameworks differ in whether the APK stores native libraries compressed) | the release .ipa for arm64, and gzip -9'd |
| **Startup** | cold start (`am force-stop`, `am start -W`): to the first content (the host's `reportFullyDrawn`), 10 runs | `XCTApplicationLaunchMetric` to the first content, 10 runs |
| **Tap** | the counter's button tapped 20 times: touch-up → first frame after the new count | the same, from the host's touch-up |
| **Scroll** | the contacts list flung 10 times: frames presented for the app's buffer layer (`dumpsys SurfaceFlinger --latency`), the share over 1.5 refresh intervals | `XCTHitchMetric` over the same flings (iOS 26 and later; before, UIKit's scrolling signposts, which a framework without a UIScrollView doesn't send) |
| **Navigation** | the first contact (a tap on its name) opened and closed 10 times: touch-up → first frame of the details (and of the list, back) | the same |
| **Search** | "ma", "lee", "sar" typed a key at a time: the query reaching the app's code → first frame with the results and suggestions | the same |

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
