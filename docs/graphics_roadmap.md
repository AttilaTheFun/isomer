# Graphics and portable development roadmap

The goal is to open Playground on any device, edit a Swift application,
interact with it, and ship it from the same source. Keep platform decisions
in the host bindings. Application code should need no platform conditionals.
Apple-named modules must remain [strict interface subsets](parity/superset.md).

M1–M6 below describe user-visible milestones. The [Metal GPU plan](metal_gpu_plan.md)
tracks the backend work in detail. Each milestone ends with a demonstration
that can be repeated on a fresh checkout.

## M1. Compare native and GPU rendering

Finish the [renderer consolidation](graphics_architecture.md). Use a single
MetalRenderer over native Metal on Apple, Isomer Metal over OpenGL ES on
Android and Linux, WebGPU in the browser, and Direct3D 11 on Windows.
Exercise real command submission, presentation and readback. Preserve the
Android GLES 2 and Windows fallback coverage while removing SwiftGPU and
its remaining dependencies.

In both Storybook and Playground, let users choose the platform component
renderer or MetalRenderer in Settings. Use the macOS menu bar and a leading
sidebar toolbar item elsewhere. Persist the choice for the next launch.
Keep explicit launch overrides available for automation. Offer a choice
only where both renderers work. Single-renderer platforms still participate
in graphics checks.

Compare the same scenes on the same device against SwiftUI, Jetpack
Compose and the DOM where available. Include a hand-written Metal baseline
on Apple to isolate renderer overhead. Fix the fixtures, clock, locale,
viewport and display scale for captures. Review image differences before
changing any reference. Extend the [benchmarks](../benchmarks/README.md)
with repeatable runs and record the build, device, backend, sample counts,
startup and frame timings alongside the images.

**Demonstration.** Select each renderer in both apps, relaunch and verify
which path drew the frame. Reproduce a visual difference and a performance
comparison from the recorded settings and inputs.

## M2. Lay out and edit text across platforms

Implement the CoreText and TextKit subsets needed for attributed text,
shaping, line breaking, selection, hit testing, editing and exclusion paths.
Keep text layout reusable across frames. Cache glyphs in GPU atlases and
integrate the same layout and drawing work into SwiftUI.

**Demonstration.** Drag a shape through an editable document. Text reflows
around it while selection and the caret track the underlying text.

## M3. Build Living Typography inside Playground

Ship an editable Playground example that projects a bouncing ray-traced
glass sphere onto a text plane. Use its silhouette for exclusion, with
reflection, refraction, physics and pointer interaction.

**Demonstration.** Edit the document and move the sphere while it renders.
Run the same Swift source on Apple, Android and a WebGPU browser.

## M4. Edit the running example with an agent

Reuse Playground's agent UI and Swift-to-Wasm compiler. Cache prebuilt
frameworks, rebuild changed code incrementally, and replace the preview
while preserving compatible state. Return diagnostics and visual feedback
to the editor. Keep a working preview when compilation fails.

**Demonstration.** Ask the agent to make the sphere follow the pointer
and change its refractive index. Review the diff and interact with the
updated scene without leaving the browser.

## M5. Develop Playground inside Playground

Open Playground's own application sources as a project. Consume the
compiler and frameworks as prebuilt dependencies. Run a changed version
in isolation, retain the previous working version and support rollback.

**Demonstration.** Add an editor feature from inside Playground, test it in
a second instance, then adopt it and use it to edit another example.

## M6. Make the build environment portable

Separate preview execution from producing native packages. Use browser
Wasm where available. On iOS, evaluate interpreted Wasm with stable code
compiled ahead of time and a web view preview. Keep native builds available
through local or remote workers.

Evaluate rules_applecross for Apple builds, a macOS compatibility layer
for tools and reference previews, and a remote build and device service.
Measure memory use and latency in a separate browser-hosted kernel prototype.
Browser-hosted simulation remains an experiment. Keep signing credentials
outside editable previews and verify distribution on the target device.

**Demonstration.** From a browser on an Android tablet, edit and preview
an application, compare it with an Apple reference, and produce an
installable native package from that revision.

## Parallel work

Prioritize M1 through M4. Framework parity and layout, Playground compiler
latency, Apple reference environments and cross-build tooling can advance
in parallel. Use small browser-hosting experiments to guide M6 without
holding up the earlier demonstrations.
