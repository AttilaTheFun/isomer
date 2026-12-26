# Pluggable renderers

For framework boundaries and GPU backend selection see the
[graphics architecture guide](graphics_architecture.md).

## Follow a frame

1. A platform bridge calls `Renderer.bind(_:)` before `Runtime.start`.
   [Renderer.swift](../shared/swift_ui_core/Renderer.swift) defines the
   package-scoped `TreeRenderer` protocol. Its capabilities include integration
   modes, semantic navigation, retained navigation levels and lazy row spans.
2. [Runtime.renderFrame()](../shared/swift_ui_core/Runtime.swift) resolves the
   view hierarchy and calls `Renderer.current.render(tree:)` on the main actor.
   The argument is a pre-layout `RenderNode`. The runtime retains the tree
   for reuse and schedules more frames while animations are active.
3. The bound renderer either sends a patch to a component host or draws the
   tree through the runtime's shared layout and drawing walk.

## Component hosts

[ComponentSystemRenderer](../shared/renderers/Renderers.swift) is the base
for DOMRenderer, JetpackComposeRenderer and SwiftUIRenderer. It calls
[TreeEncoder.encodePatch](../shared/renderers/TreeEncoder.swift), installs
event handlers and sends bytes to the host. The wire schema is
[tree.proto](../shared/wire/tree.proto). The host owns component layout and
drawing. Events return by node ID. The encoder keeps handlers for retained
subtrees even when a patch omits them.

## GPU hosts

Each drawn root can choose a `ComponentStyle` for control layout and
appearance. An explicit style takes precedence over `ISO_COMPONENT_STYLE`.
The default is `.jetpackCompose` on Android and `.swiftUI` elsewhere.

On Android, set `ISO_COMPONENT_STYLE` before launch to match the root.
The text service reads it once per process for line heights and text
rasterization. The generated activity also uses it on API 30 and later
to decide whether to pad the GPU surface for system bars, cutouts and the
keyboard. The default uses Material metrics and applies that padding.
`ISO_COMPONENT_STYLE=swiftUI` selects the other text metrics and omits
the extra padding. Two roots with different styles share those host settings.

[MetalRenderer](../shared/renderers/MetalRenderer.swift) accepts the local
tree directly. It supports whole surfaces (`.app`) and requests drawn chrome.
It calls `Runtime.drawTree(root:)`, which shares `layoutTree(root:)` with
the headless renderer. Drawing calls return to MetalRenderer through
`HostBridge`. The wrapped services host handles text measurement, input,
image loading and native overlays.

On the web, a tap on a drawn field creates an HTML input or textarea.
The host focuses it before the pointer event returns so a mobile browser
can open its keyboard. When replacing an embedded bundle, call the mounted
surface's `unmount()` to clear and remove its editor along with the canvas.

Both browser renderers pass a page-owned `surface` to
`window.isoSurfaceMount(name, element, send)`. The WebGPU host positions the
element over the canvas before calling the hook. It keeps the element across
frames and passes `null` on removal. A project runner can send `"stopped"`
back through the active surface to dismiss its cover.

A remote tree has an extra step. For example, Apple's
[GPUTreeView](../apple/libraries/gpu_tree_view/GPUTreeView.swift) applies
queued patches with `FlatTreeDecoder` before drawing the latest tree into
the view's current pass. When investigating frame time, measure decoding
separately from layout and GPU submission.

`MetalRenderSurface` connects the renderer to the host's frame lifecycle.
The iOS tree view, native Apple maps and Metal tap counters compile the direct Metal binding.
[MetalKitSurfaceView](../shared/metal_renderer/MetalTreeSurface.swift)
opens one encoder per drawable, lends it to the drawing walk and then ends
encoding, presents and commits. The runtime brackets the drawing walk with
`beginFrame` and `endFrame` once. The cache holds Metal textures directly.
The web uses the same drawing pipelines with a CAMetalLayer bound to a
WebGPU canvas. Linux draws into a GLES window through Isomer Metal.
Windows uses the Direct3D 11 backend of Isomer Metal.
Android uses Metal over GLES 3.1 with a private GLES 2 fallback.

The renderer batches adjacent rounded
rectangles, flushes before changes of drawing state and caches raster textures
by content and display scale. A device generation change invalidates textures from the old device.

In the draw walk, [SymbolPaths.swift](../shared/swift_ui_core/SymbolPaths.swift)
supplies a tinted antenna for fonts missing the radio symbol. Drawn and headless
layouts size this image from the font size and image scale. Its dimensions
approximate SwiftUI's macOS frames at 13, 17 and 24 pt within one point.
The path fits the centred square inside that frame. Other names keep their text fallback. Component
renderers still receive the symbol name and choose their own artwork.

Keep at most two renderers per platform. Apple uses SwiftUI and Metal,
Android uses Compose and OpenGL ES, and the web uses DOM and WebGPU.
Windows uses Direct3D and Linux uses OpenGL ES.

## Run targets (macOS)

Component-system renderers are the default run targets; each has a
MetalRenderer counterpart:

```sh
bazel run //isomer/web/storybook_web_application            # DOM (browser)
bazel run //isomer/web/example_full_webgpu_web_application           # MetalRenderer/WebGPU (browser)
bazel run //isomer/electron/example_full_react_electron_application  # DOM (Electron)
bazel run //isomer/electron/example_full_webgpu_electron_application # MetalRenderer/WebGPU (Electron)
bazel run //isomer/android/storybook_android_application # Jetpack Compose (emulator)
```

### Storybook renderer settings

In the native Apple Storybook, open Storybook → Settings on macOS or the
leading sidebar Settings button on iOS. Select SwiftUI or MetalRenderer,
quit and reopen, and check the active renderer. Repeat in reverse. The
process override `ISO_STORYBOOK_RENDERER=metal` or `component` takes
precedence without writing the preference. A host without a Metal device
uses SwiftUI. Story selection and control-file launch options still apply.

The two Apple paths compile the same catalog sources. SwiftUI runs the
native catalog directly. The Metal path links a separately named feature
against Isomer's SwiftUI and feeds its patches to GPUTreeView through
NativeFeatureRuntime. This needs no interpreter. The compiled feature
owns one process-wide tree. On macOS the Metal path disables New Window.
Native host views and platform services may differ from the SwiftUI path.

Open Settings at the leading edge of the sidebar on Android or in a browser
with storage and a WebGPU adapter. The sheet shows the current renderer and
a separate choice for the next launch. Pick MetalRenderer, then reload the
page or stop and restart the Android process. Reopen Settings to check the
active name. Repeat with DOM or Jetpack Compose. Android activity recreation
alone keeps the process renderer.

The Android launch extra `--es renderer openGL` or `--es renderer jetpackCompose`
and web query `?renderer=webGPU` or `?renderer=dom` win for one launch.
Open Settings under an override, leave the selection untouched and relaunch
without the override to verify the saved choice survives. A saved GPU choice
falls back to DOM when WebGPU is unavailable.

A full web app opts in by passing an app-specific `rendererPreferenceKey`
to `boot`. Opted-in pages start with DOM until the user saves a choice.
The `renderer` query parameter overrides it for one launch.
Android stores the choice in the app's private preferences. The hosts expose
`ISOMER_COMPONENT_RENDERER`, `ISOMER_RENDERER_ACTIVE` and `ISOMER_RENDERER_NEXT`
to Swift and accept a `nextRenderer` platform command with `metal` or
`component`. Embedded surfaces do not change the host's selection.

## Status / verification

| Renderer | Platform | Status |
| --- | --- | --- |
| MetalRenderer (WebGPU backend) | web | verified headless via CDP |
| MetalRenderer (OpenGL ES backend) | android | verified on emulator |
| MetalRenderer (Isomer Metal on OpenGL ES 3.1, SDL2 window) | linux | verified on a Linux host (WSL/Mesa): catalog + real SwiftMap tiles |
| MetalRenderer (D3D11 backend) | windows | compiled and wasm hosts share the Win32 surface, with hardware or WARP |
| DOMRenderer | web | web-native components (inputs/selects/modals), verified headless via CDP |
| JetpackComposeRenderer | android | Material 3 (TopAppBar/NavigationBar/Switch/DropdownMenu/ModalBottomSheet), verified on the emulator |
| SwiftUIRenderer | apple | real SwiftUI (`IsomerTreeView`, //apple/libraries/swift_ui_tree); verified via the wasm hot-reload host (below) |

### Wasm hot-reload example (SwiftUIRenderer)

`//isomer/apple/example_partial_wasm_macos_application` is a macOS host,
built once, that runs a demo app compiled to a wasm reactor under WasmKit
(vendored, macOS-only). The wasm binds `SwiftUIRenderer`, which serializes the
built tree to the tree.fbs FlatBuffer and ships the bytes to the host through a
slim `iso_hot` import ABI; the host decodes them with `IsomerTreeView` and
renders REAL SwiftUI. A file watcher rebuilds *only* the wasm when you edit
`//isomer/wasm/hot_demo_feature/HotDemo.swift` and re-instantiates it live — the host process is
never rebuilt or relaunched.

```
bazel run //isomer/apple/example_partial_wasm_macos_application
# then edit //isomer/wasm/hot_demo_feature/HotDemo.swift and save — the window re-renders
```

An `example_partial_wasm_ios_application` runs the identical demo in the iOS
Simulator (WasmKit + IsomerTreeView build for iOS too). Because the iOS
sandbox can't spawn a compiler, it doesn't build — it fetches the wasm over
the network instead.

**Two-process hot reload.** A `hot_reload_server` (macOS CLI, run in its own
shell) watches `HotDemo.swift`, runs `bazel build …:hot_demo.wasm` on each
edit, and serves the bytes over localhost HTTP (`/version` + `/wasm`, a version
counter). Any app with `ISO_HOT_RELOAD_SERVER` set starts a `HotReloadClient`
that polls the version and re-`load(bytes:)`s the runner when it bumps. The
same server drives the macOS host, the iOS Simulator, and real devices (point
the env var at the Mac's LAN address) — none of them run a compiler, and there
is no filesystem-sharing assumption. The macOS host also has a built-in
watcher for a zero-config single-process run.

The DOM/Compose interpreters cover the node kinds the serializer emits
(box/text/stack/spacer/divider/scroll/image/textField/slider/gradient/
progress/shape) plus the semantic chrome host views (navbar/tabbar/search/
picker/menu/datepicker/toggle) and presentation layers (sheet/alert), so the
component-system apps match the drawn paths feature-for-feature while
feeling native to their platform (Material on Android, web-idiomatic on the
web). The self-drawing renderers draw all of that chrome themselves (docs/
renderer_parity_plan.md) — the only native bridges left are app-authored
representables and the invisible IME-capture text input.

## iOS control compositing

On iOS, Metal can present an unobstructed capsule and its title in layers
above the drawing surface. An overlapping alert must bring them back into
the pass, and a partially scrolled button must respect the viewport clip.

Run the two readback checks from `examples/` on an Apple Silicon Mac
with an iPhone 17 simulator and iOS 26 or later.

```sh
bazel test --ios_multi_cpus=sim_arm64 --nocache_test_results \
    //isomer/headless/storybook_headless_application:capsule_ios_test
```

Each check compares the full RGBA image to one drawn entirely in the
Metal pass and checks for leftover layers. The reference values for
segmented controls and text compositing are in
[SwiftUIControlCalibration.swift](../shared/isomer_swift_ui/SwiftUIControlCalibration.swift).
