# Graphics architecture

Start with the API the application calls. For a SwiftUI frame, follow
[renderer selection and layout](renderer_layers.md). For a custom Metal
command buffer, start at [Device.swift](../metal/metal/Device.swift).
Both paths can reach the same GPU backend.

## Framework boundaries

Apple-named modules expose subsets of Apple's Swift interfaces. Check the
[interface reports](parity/superset.md) when adding declarations, signatures
or conformances. Keep provider registration outside these interfaces.

| Framework | Responsibility | Implementation boundary |
| --- | --- | --- |
| CoreGraphics | Portable CPU geometry, colors and paths | No GPU or provider required. CPU drawing belongs here as coverage grows. |
| CoreLocation | Location requests and authorization | [IsomerCoreLocation](../shared/isomer_core_location/LocationProvider.swift) installs the host provider. |
| Metal | GPU rendering and compute | [IsomerMetal](../metal/isomer_metal/backend/MetalBackend.swift) supplies the backend off Apple platforms. |
| SwiftUI | View construction, state, layout and rendering | [IsomerSwiftUI](../shared/isomer_swift_ui/IsomerRuntime.swift) connects the host. The package binds a renderer. |
| [MapKit](mapkit.md) | Region values, camera state and SwiftUI maps | The SwiftUI overlay sends a map node to the bound renderer. MapKit has no provider registry. |

Apple apps use the SDK. Elsewhere, [MapKit](../frameworks/map_kit/base/Region.swift)
defines regions and spans over CoreLocation. The `_MapKit_SwiftUI` overlay
adds [camera values](../frameworks/map_kit/overlay/Camera.swift) and
[Map](../frameworks/map_kit/overlay/Map.swift). SwiftUI can build without
MapKit. For a bound camera, follow `Map(position:)` through
[Viewport.swift](../frameworks/map_kit/overlay/Viewport.swift) to the
renderer’s map node. The host needs a map engine to display tiles.

The [legacy IsomerMapKit view](../shared/isomer_map_kit/Map.swift) and its
[Apple implementation](../apple/libraries/isomer_map_kit/Map.swift) still
serve zoom-based cameras and annotations. Retiring these and SwiftMap
depends on covering their remaining callers and reviewing the migration.

## How MetalRenderer draws text

[Layout.swift](../shared/swift_ui_core/Layout.swift) asks the host to
measure text in points. For drawing, [MetalRenderer](../shared/renderers/MetalRenderer.swift)
looks up a texture for the string, font size, weight, wrap width, color
and display scale. A cache hit can reuse the texture at a different position.
Changing the string, as the tap counter does, can require a fresh raster.

On a miss, [HostBridge.rasterize](../shared/isomer_swift_ui/HostBridge.swift)
returns the pixel width and height followed by premultiplied RGBA8 pixels.
The renderer uploads the result and draws a textured quad at its natural
size in points, clipping overflow. The [textured pipeline](../shared/metal_renderer/MetalDrawing.swift)
uses a source RGB blend factor of one because the pixel colors already
include alpha. A device generation change clears the texture cache.

For a wrapping mismatch, compare the font and width used by the host for
measurement and rasterization. For blurry text, compare the raster’s pixel
size with the display scale. When profiling, separate layout, host raster
time and texture upload from GPU drawing.

## Where a pixel comes from

* For a curved path inspect [CGPath](../core_graphics/Path.swift), conversion
  and subdivision in [Shapes.swift](../shared/swift_ui_core/Shapes.swift),
  then [PathRaster](../shared/renderers/PathRaster.swift). Today the renderer
  calculates polygon coverage on the CPU and uploads a texture. Rounded
  rectangles use the signed-distance shader instead. Rounded clipping still
  uses a rectangular scissor.
* For a missing tile follow [MetalMapScene](../shared/metal_renderer/MetalMapScene.swift) and [MapDrawing](../swift_map/swift_map/renderer/MapDrawing.swift).
  It draws tiles and overlay geometry in map coordinates, then switches to the
  screen transform for markers. Check the texture cache after context loss.
* For shader errors start at `makeLibrary(source:options:)` and the
  [MSL translator](../metal/isomer_metal/translator). For missing writes or
  stale readbacks inspect [commit()](../metal/metal/CommandBuffer.swift).
  It joins pending resource operations and encoder commands, submits the
  stream to the backend and applies readbacks before completion handlers.

## Identify the active device

| Host | Current route |
| --- | --- |
| Apple GPU tree view and iOS Metal tap counters | MetalKitSurfaceView → system Metal |
| Apple standalone SwiftMap | MetalKitSurfaceView → system Metal |
| Android with GLES 3.1 | MetalGPUDevice → Isomer Metal → GLES |
| Android fallback | SwiftGPU GLESGPUDevice → GLES 2 |
| Linux | MetalWindow.swift → Isomer Metal → GLES 3.1 |
| Browser | MetalCanvas.swift → Isomer Metal → WebGPU executor |
| Windows | SwiftGPU DirectXGPUDevice → Direct3D 11 |

On the web, [MetalCanvas.swift](../wasm/libraries/metal_canvas/MetalCanvas.swift)
binds the layer to the shared [frame surface](../shared/metal_renderer/MetalFrameSurface.swift). The full-page renderer,
DOM map canvas and standalone map all use it. The optional map engine
provides geometry without linking a GPU library. [MapDrawing.swift](../swift_map/swift_map/renderer/MapDrawing.swift)
applies the same tile UVs and paint order to direct and legacy passes.
The driver still reports the historical `SwiftGPU` label for compatibility.

Linux binds the same frame surface to the SDL window with
[MetalWindow.swift](../shared/metal_renderer/MetalWindow.swift). The host
reports the current pixel size at drawable acquisition. `finishDrawing()`
submits before native overlays. `endFrame()` submits if necessary and
swaps once. The standalone map draws its attribution in the same pass.

The [migration plan](metal_gpu_plan.md) tracks removal of SwiftGPU.
Native Apple Metal already works. Executing a wasm guest's Isomer Metal
stream on Apple Metal is a separate backend project. Vulkan is prospective.

## Verification entry points

* [Apple snapshots](../swift_map/apple/tools/map_snapshot/main.swift) and
  [pixel tests](../swift_gpu/tests/MetalBackendTests.swift) share the
  [offscreen Metal path](../shared/metal_renderer/MetalReadback.swift).
  A live tile fetch can change over time. Use fixed textures for pixel assertions.

* [Metal checks](../metal/tests/checks/MetalChecks.swift) exercise compute,
  pixel readback, texture sampling and renderer pipelines on GLES and WebGPU.
* [Renderer tests](../tests/renderer) exercise the runtime contract.
  The [proof tool](../tools/proof) records Storybook’s iOS comparisons in `logs/parity-ios.txt`. Identify
  which renderer each fixture uses before attributing a difference.
* [Benchmarks](../benchmarks/README.md) has its own Bazel module. The
  [iOS tap counter](../benchmarks/tap_counter/isomer/apple) includes compiled
  and wasm Metal targets. The [runner](../benchmarks/tools/bench/Model.swift)
  currently identifies subjects by app and framework, without a renderer axis.

## Checking a drawing change

[DrawingShaders.swift](../shared/metal_renderer/DrawingShaders.swift) supplies
the MSL to the renderer and to `//metal/isomer_metal/tests:translator_test`.
That test checks generated source. For pixel coverage, the Apple
[Metal tests](../swift_gpu/tests/MetalBackendTests.swift) and the Linux
[GLES checks](../swift_gpu/gles/tests/main.swift) draw the same four scenes
through the production pipelines and synchronous readback. They cover a
triangle over a clear, texture sampling, rounded corners with scissoring
and alpha blending.

On a Linux lease with Mesa and EGL, run
`EGL_PLATFORM=surfaceless bazel run //swift_gpu/gles/tests:gles_swift_gpu_check`.
The PR build compiles the binary. Running it requires a driver. Browser
readback is asynchronous and needs its own check.

The canvas reads display scale on every frame. A lost WebGPU device still
requires host recreation. The executor has no automatic recovery path yet.

## Drawing libraries

The Bazel library `//shared/metal_renderer:drawing` owns the pipeline,
pass, surface protocol and frame submission types. Hosts and checks import
`IsomerMetalDrawing` within the Isomer package. Apple builds use system
Metal. Other platforms link Isomer’s Metal. The fallback devices can depend
on `//shared/metal_renderer:geometry` alone for rectangle expansion.
SwiftGPU forwards its old geometry functions while those devices remain.

The browser binding lives in `//wasm/libraries/metal_canvas`. It creates a
layer for the selected canvas and supplies a drawable to the shared frame
surface. Map scene sources still compile beside the optional map engine.
The SwiftMap XCFramework embeds drawing and geometry sources because its
distribution rule requires a single Swift module with no Swift dependencies.
