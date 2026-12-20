# DragCards on software WebGPU and the DOM

On this four-CPU Linux container, the DOM had fewer long frame intervals
in both run orders. With WebGPU, SwiftShader executes graphics work on
the CPU. These runs cannot predict how a physical GPU performs. Startup
changed rank between the two orders, so there is no clear startup winner.

## Timing samples

Each row is one fresh browser profile running five alternating swipes.
Times are milliseconds. The interval columns summarize all animation
callback intervals, including the pauses between swipes.

| Run order | Path | Startup | Callbacks | Active | p50 | p90 | p99 | Over 25 ms | Main thread per active callback |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| [DOM first](dom-first/drag.json) | DOM | 1105.5 | 495 | 436 | 16.7 | 33.3 | 100.0 | 10.9% | 2.90 |
| DOM first | MetalRenderer via WebGPU | 1578.6 | 469 | 316 | 16.7 | 50.0 | 83.3 | 40.4% | 31.57 |
| [MetalRenderer first](metal-first/drag.json) | MetalRenderer via WebGPU | 1446.7 | 459 | 298 | 33.3 | 83.4 | 200.0 | 52.6% | 53.72 |
| MetalRenderer first | DOM | 2053.6 | 503 | 432 | 16.7 | 16.8 | 50.0 | 4.6% | 3.23 |

An active callback follows a DOM mutation or WebGPU queue submission.
The harness divides the browser's total main-thread task time during the
drag sequence by that count. Activity differs by renderer, so the last
column includes work outside individual draws. Startup runs through the
animation callback after the fixture detects its first content or submit.
Neither metric measures physical display presentation. The zero DOM
patch counters for WebGPU mean the DOM instrumentation does not apply.

## Capture review

| Phase | DOM | MetalRenderer via WebGPU |
| --- | --- | --- |
| Initial | ![DOM with Morning centered](dom-first/0-initial.png) | ![WebGPU with Morning centered](dom-first/1-initial.png) |
| Settled | ![DOM with Weather centered](dom-first/0-settled.png) | ![WebGPU with Weather centered](dom-first/1-settled.png) |

Both paths start on Morning and settle on Weather. The center card is
260 px wide on both. Its vertical extent is approximately 109–491 px
on the DOM and 96–503 px on WebGPU. The WebGPU buttons are about 2 px
taller each. The side cards have fainter text and button backgrounds on
WebGPU. The sun appears as a dot on the DOM and has rays on WebGPU.
The cloud and lightning bolt also have different outlines.

The reverse run captured [WebGPU initially](metal-first/0-initial.png)
and [after settling](metal-first/0-settled.png), then [DOM initially](metal-first/1-initial.png)
and [after settling](metal-first/1-settled.png). Both initial files and the
settled WebGPU file match their counterparts byte for byte. The two
settled DOM captures differ slightly around the side cards. These images
record observations and do not replace any reference image.

## Reproduction

Use revision `423259d4f45f5494d920a92a4d9262293e3ad19c` and the
[paired browser procedure](../../README.md#dom-and-metalrenderer-in-the-same-browser).
Build `//drag_cards/isomer:drag_cards_web_site` with `-c opt` in the
benchmarks workspace. Both renderer choices use the same Wasm build.

- The host ran Ubuntu 24.04 arm64 with four CPUs and headless Chromium
  156.0.8078.149. The reduced browser user agent in the JSON reports
  x86_64. The host architecture comes from the run environment.
- ANGLE used Vulkan 1.3.0 and SwiftShader 5.0.0 with LLVM 16.0.0.
  Use the Linux SwiftShader flags in the procedure for canvas capture.
  The JSON records the original isolated container's full launch flags.
  Keep browser sandboxing enabled on a normal workstation.
- The viewport was 800 × 600 at scale 1, with light appearance, sRGB,
  en-US and UTC. The cards contain no clock-dependent values.
- CPU throttling was off. Each requested swipe covered 300 px over
  600 ms with a 450 ms settling pause. Synchronous input dispatch can
  stretch the actual duration. Captures were outside the timed loop.
