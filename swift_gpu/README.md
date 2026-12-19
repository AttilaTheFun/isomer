# SwiftGPU

SwiftGPU is the compatibility layer for callers still using `GPUDevice` and
`GPURenderPass`. New drawing code can use the portable
[Metal drawing sources](../shared/metal_renderer/MetalDrawing.swift) directly.
The caller supplies an `MTLDevice` for pipeline creation and an active
`MTLRenderCommandEncoder` per pass. It owns encoding completion and presentation.

The adapter in [MetalGPUDevice.swift](metal/MetalGPUDevice.swift) owns the
queue, wraps textures for older clients and supplies frames. Both onscreen
and offscreen frames use the same drawing implementation. The
[backend pixel checks](../metal/tests/checks/MetalChecks.swift) compile it
without SwiftGPU. See the [migration plan](../docs/metal_gpu_plan.md).

| Platform | Route |
| --- | --- |
| Apple | System Metal |
| Android | Isomer Metal on GLES 3.1 or the GLES 2 fallback |
| Web | Isomer Metal on WebGPU |
| Windows | Direct3D 11 through the SwiftGPU C shim |
| Linux | Isomer Metal on GLES 3.1 |

## The API (swift_gpu/core)

- `GPUDevice`: RGBA8 textures from tightly packed bytes.
- `GPURenderPass`: one column-major 4x4 transform to clip space;
  `drawTextured` (stride-4 triangles, premultiplied-alpha blended),
  `drawColor` (stride-6, straight-alpha blended), `drawRects`
  (stride-11 SDF rounded rects: fills + centered strokes), and
  axis-aligned `setScissor`/`clearScissor`.

Deliberately small: enough for tile scenes (swift_map) and UI draw
lists (isomer's SwiftGPURenderer), growing by need rather than
exposing raw pipeline objects.

## Bringing your own backend

The core is backend-free by construction: `swift_gpu/core` is the
`GPUDevice` / `GPURenderPass` protocol surface plus the shared drawing
logic, with no Metal/GLES/WebGPU dependency — each platform package
compiles `//swift_gpu/core:srcs` together with its device into its own
`SwiftGPU` module. A third-party backend plugs in the same way:

1. Implement `GPUDevice` (and its render pass) over your API.
2. Compile `@isomer//swift_gpu/core:srcs` + your device into a
   `SwiftGPU` module for your platform.
3. Hand your device to the consumer's renderer surface (isomer's
   `SwiftGPURenderer` takes the device through its surface — it never
   constructs one).

## Consumers

- **swift_map** renders its map scenes through this API on all three
  platforms (one `MapSceneRenderer`).
- **isomer**'s `SwiftGPURenderer` is the single low-level UI
  renderer (shapes SDF-drawn; text/gradients/shadows/images rasterized
  by the platform host into textures).

Verification: `bazel test //swift_gpu/tests:metal_backend_tests` asserts
pixels offscreen (clear/blend/texture-sampling/SDF-corners/scissor);
cross-compiles: `bazel build //swift_gpu/{android,wasm}:swift_gpu
--platforms=//tools/platforms:{android_arm64,wasm32}`.
