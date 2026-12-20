# SwiftGPU

SwiftGPU is the compatibility layer for callers still using `GPUDevice` and
`GPURenderPass`. Phase 5 retires this adapter once the remaining hosts
use MetalRenderer directly. New drawing code can use the portable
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
| Apple | Migrated to the shared [MetalKit surface](../shared/metal_renderer/MetalTreeSurface.swift) |
| Android | Isomer Metal on GLES 3.1 or the GLES 2 fallback |
| Web | Migrated to [direct Metal](../wasm/libraries/metal_canvas/MetalCanvas.swift) |
| Windows | Migrated to [Isomer Metal on Direct3D 11](../metal/d3d11/D3D11MetalBackend.swift) |
| Linux | UI and maps use [direct Metal](../shared/metal_renderer/MetalWindow.swift). The headless GLES checks use the same drawing pipelines directly. |

## The API (swift_gpu/core)

- `GPUDevice`: RGBA8 textures from tightly packed bytes.
- `GPURenderPass`: one column-major 4x4 transform to clip space;
  `drawTextured` (stride-4 triangles, premultiplied-alpha blended),
  `drawColor` (stride-6, straight-alpha blended), `drawRects`
  (stride-11 SDF rounded rects: fills + centered strokes), and
  axis-aligned `setScissor`/`clearScissor`.

Deliberately small: enough for tile scenes (swift_map) and UI draw
lists (isomer's MetalRenderer), growing by need rather than
exposing raw pipeline objects.

## Remaining consumers

Android uses the adapter for UI and map drawing while retaining the GLES 2
fallback. New GPU backends belong under
[IsomerMetal](../metal/isomer_metal/backend/MetalBackend.swift).

The [graphics checks](../docs/graphics_architecture.md#checking-a-drawing-change)
use the production renderer sources directly. Their historical Bazel labels
still start with `//swift_gpu/`.
