# Metal as Isomer's GPU API

Isomer has two GPU layers today. `Metal` (metal/metal) is Apple's Metal
API, a strict subset of it, off Apple's platforms: over WebGPU in a browser
and OpenGL ES 3.1 on Android and Linux. SwiftGPU (swift_gpu) is a small API
of Isomer's own (textures, textured quads, rounded rectangles, scissors).
The iOS tree view, iOS Metal tap counters, Linux and browser now draw directly
through Metal. The Apple map views, snapshots and XCFramework use the same drawing sources.
Android and Windows still consume SwiftGPU. See the [graphics guide](graphics_architecture.md)
for the current routes.

This plan makes `Metal` the one GPU API and removes SwiftGPU:

```
SwiftUI   SwiftUIRenderer | ComposeRenderer | DOMRenderer | MetalRenderer
Metal     Apple's Metal (Apple's platforms)
          Isomer's Metal elsewhere: WebGPUBackend | OpenGLESBackend | DirectXBackend
```

- **One API.** Code that draws with the GPU (the renderer, maps, an app's
  own `MTKView` or `MetalView`) is written once against Metal, and runs on
  Apple's Metal on Apple's platforms and on Isomer's everywhere else.
- **Backends beneath Isomer's Metal.** A device records what it is asked to
  do as a command stream (metal/isomer_metal/backend/MetalCommands.swift)
  and hands it to a `MetalBackend`: WebGPU in a browser (metal/web), and
  OpenGL ES 3.1 on Android (API 23, no Vulkan needed) and Linux
  (metal/gles). DirectX for Windows comes next. 3.1 rather than 3.0: Metal's buffers are storage
  buffers, and its kernels compute shaders, which OpenGL ES has from 3.1
  (3.0's uniform blocks have their own layout and a 16 KB limit). A native WebGPU backend (Dawn or wgpu-native) is
  optional: it is not the default, which supersedes the plan in
  isomer_031_plan.md and MetalBackend.swift.
- **One shader language.** Shaders are MSL. The translator
  (metal/isomer_metal/translator) emits each backend's language: WGSL and
  GLSL ES 3.10, then HLSL. Its errors point at the MSL, and
  shaders an app ships are translated when it is built, not at launch.

## Where it stands

- Metal's API: devices, queues, buffers, textures, samplers, depth and
  stencil, render, compute and blit encoders, pipelines, `makeLibrary(source:)`.
  Function constants are there (bool, int, uint, float and half and their
  vectors, specialized when the function is made, once for each set of
  values; docs/metal_cpp.md, "Function constants"). Libraries from data, a
  URL or a path take MSL source off Apple's platforms (docs/metal_cpp.md,
  "Shaders off Apple").
  docs/parity/Metal.md lists what is missing (heaps, fences, argument
  buffers, indirect draws among them).
- The command stream carries Metal's own values, so it is the same for every
  backend. `makeLibrary` translates MSL to the backend's language
  (`MetalBackend`'s), and `createShader` carries that and its bindings in the
  backend's scheme; pipelines go as JSON.
- Phases 1 to 4 below are done:
  - GLSL ES 3.10 beside WGSL;
  - the OpenGL ES 3.1 backend, passing the Metal checks;
  - the renderer on Linux and Android over Isomer's Metal, Android keeping
    OpenGL ES 2 where a device has no 3.1;
  - SwiftMap on Metal;
  - the GPU reactor removed.
- SwiftGPU's Metal device is one source for Apple's Metal and Isomer's: the
  web's, Linux's and Android's renderers draw through it. Windows (and
  Android's OpenGL ES 2 fallback) still draw through SwiftGPU's own devices,
  until phase 5.
- Phase 5 (DirectX, then one `MetalRenderer`) is what's left, with the
  items after it, as needed. metal-cpp's API over Isomer's Metal has begun
  (docs/metal_cpp.md).

## Phases

The renderer moves onto Metal once, when Metal runs where it draws: until
then SwiftGPU's devices stay beneath it, and the backends come first.

1. **Shaders per backend.** The translator gets a generator per language
   behind one protocol, and `createShader` carries the backend's language,
   with a binding scheme per backend (GL's uniform blocks and texture units
   in place of WebGPU's groups; a texture and the sampler it is sampled
   with combined, as GLSL's `sampler2D` is). A GLSL ES 3.10 generator joins
   WGSL's, checked against the same shaders and by Khronos' validator.
2. **The OpenGL ES 3.1 backend.** A `MetalBackend` in Swift that performs
   the command stream on OpenGL ES 3.1: pipelines and state, the Y flip and
   scissor origin, MSAA resolve, fences for `waitUntilCompleted`, and a lost
   EGL context restored. `Metal` builds for Android and Linux, and the Metal
   checks pass there. A GPU whose vertex or fragment shaders can't read
   storage buffers (OpenGL ES 3.1 allows none) doesn't make a pipeline whose
   functions read buffers, and says so, and its device claims no GPU family
   (docs/parity/Metal.md, "Capabilities"). Uniform blocks in their place,
   where the layout allows, are not done.
3. **Android and Linux on Metal.** SwiftGPU's Metal device, already the
   web's and Apple's, runs over Isomer's Metal on OpenGL ES 3.1
   (`//swift_gpu/gles`, `MetalWindowSurface`), and the Linux host and
   Android's GPU renderer draw through it, with the same pictures as
   before. Linux's OpenGL 3.3 device is deleted. Android keeps its OpenGL
   ES 2 device as the fallback where a device has no OpenGL ES 3.1 (API 23
   allows one).
4. **Everything else off SwiftGPU's own devices.** SwiftMap draws through
   Metal on every platform but Windows: its Android library takes an
   OpenGL ES 3.1 context with the same fallback. The Playground's GPU
   reactor, whose wasm guest called OpenGL ES 2 through imports and which
   no host has run since 0.38, is removed (its last commit is 14ef9b2), and
   with it `//swift_gpu/android`'s module.
5. **Direct3D and direct Metal rendering.** The shared renderer is now named
   `MetalRenderer`. The iOS tree view, Linux and web have migrated to direct Metal.
   Add HLSL generation and a Direct3D backend, then move Windows to Metal.
   Preserve Android fallback coverage when replacing the GLES 2 device.
   Move the renderer and map drawing to Metal devices, textures and command
   encoders. Migrate offscreen snapshots, examples and benchmark hosts too.
   Remove swift_gpu once the last consumer has moved. The proposed migration
   puts map drawing behind MapKit while keeping SwiftUI independent of it.

Done beside the phases: a Metal surface for code that isn't SwiftUI
(QuartzCore's `CAMetalLayer` and `CAMetalDisplayLink` with
`IsomerSurfaceInput`, #463; metal-cpp's `CA::MetalLayer`, #464;
`IsomerMetalSurfaceView` on Android, #467) and metal-cpp's API over
Isomer's Metal (docs/metal_cpp.md), whose gaps (pixel formats, compressed
textures, argument buffers, heaps, fences and events among them) come
next. Capability tiers by backend are done: a device's `supportsFamily`,
sample counts and limits are its backend's, and docs/parity/Metal.md lists
each backend's gaps and how it differs from Apple's Metal. After those, as
they are needed: backends called directly rather than through the
stream where a benchmark shows it matters, rendering in a Worker through
`OffscreenCanvas`, and GPU diagnostics.

## How each phase is checked

- The translator's checks (metal/isomer_metal/tests) run every generator
  over the same MSL, including a large real-world set of map shaders.
- The Metal checks (metal/tests) render the same scenes on each backend and
  compare the pictures, a headless render on Linux among them, with Apple's
  Metal on macOS as the reference.
- The proof's renderer pictures stay the same when the renderer moves onto
  Metal (phase 3), and change only where a backend's rasterization does.

## Direct3D shader bring-up

[The HLSL generator](../metal/isomer_metal/translator/ShaderGenerator+HLSL.swift)
lowers the renderer's vertex and fragment subset from the parsed MSL tree.
Use `--print-hlsl` on `//metal/isomer_metal/tests:translator_check` to inspect
the six entry points. The [golden programs](../metal/isomer_metal/tests/RendererHLSLGolden.swift)
are compared in full by the portable translator test. Each program uses `main` and targets Shader Model 5.
The [semantics](https://learn.microsoft.com/en-us/windows/win32/direct3dhlsl/dx-graphics-hlsl-semantics)
are `SV_VertexID`, `SV_InstanceID`, `SV_Position`, `TEXCOORDn` varyings
assigned by field name across one MSL library and `SV_Target0`. Column-major transforms multiply column vectors.

| Metal argument | HLSL register | Reflection kind |
| --- | --- | --- |
| Read-only device float array at n | t[n] | read-only-storage |
| Constant float4x4 at n | b[n] | uniform |
| Sampled float 2D texture at n | t[32 + n] | texture |
| Sampler at n | s[n] | sampler |

The register namespace depends on the resource kind. Keep each stage's
bindings separate. The initial subset excludes compute, writable resources,
vertex descriptors, global declarations and multiple color targets.
Use feature level 11_0 for vertex-stage structured buffers. Link stages from
the same translation unit using the same vertex result and fragment
`[[stage_in]]` struct. This preserves signature register order. Integer varyings use flat interpolation. Boolean
varyings, half literals, matrix indexing, right-hand matrix operands, struct
constructors, loops, ternaries and non-float textures are rejected.
The translator checks exercise source and reflection. The Windows SDK build
compiles all six generated programs with `fxc` through
`//metal/isomer_metal/tests:renderer_sm5` (`vs_5_0` and `ps_5_0`). The plain Windows CI
build runs `//metal/isomer_metal/tests:renderer_sm5_pixels`, which takes
those six bytecode files in pairs and draws into a 32×32 BGRA8 texture on
D3D11 WARP at feature level 11_0. It runs the same checks on a fresh
device using the [runtime shader compiler](../metal/d3d11/native/Shaders.cpp)
to compile the generated HLSL directly. Both paths use the same shader
creation and binding code. The [buffer helpers](../metal/d3d11/native/Buffers.cpp)
bind vertices at byte offset 12 via a structured view and copy the matrix at
offset 256 into a dedicated D3D11.0 constant buffer. The test also rejects
misaligned offsets and truncated data. Readback checks the transform, vertex
fetch, interpolated texture coordinates, linear sampling, triangle color,
rounded-rectangle coverage and untouched background. Only the interpolated
RGB sample allows a one-step UNORM difference. Alpha and all other pixels
are exact. Blending is disabled
so the test can inspect fragment alpha directly. The app still uses its
existing Direct3D device. The command executor and swapchain presentation
need separate coverage before switching the host.

The [native D3D11 executor](../metal/d3d11/native/Executor.cpp) owns one
device and immediate context per backend. Windowed devices use a BGRA8
flip-discard swapchain. Presentation resizes to match the drawable, copies
the completed texture to the current back buffer and presents it. The
hardware device falls back to WARP when feature level 11_0 is unavailable.
Each stage and constant slot reuses a dynamic matrix buffer with discard
mapping. A single structured upload can feed multiple vertex offsets.

The Windows pixel action also drives this native interface on WARP with a
hidden window. It checks both renderer blend conventions, scissor boundaries,
shader lifetime, readback and two presentations after a resize. The straight
half-alpha blend allows one RGB step for the UNORM tie. This checks the
native calls directly. A Swift Metal submission through the command reader
and a visible window smoke test are separate integration checks.

[Direct3D argument binding](../metal/d3d11/Bindings.swift) decodes the HLSL
reflection in each shader creation command. One table per render encoder
retains Metal arguments across pipeline changes. At draw time the shader
selects just the slots it reads. Buffer offsets stay in bytes, including
offsets into the command buffer's inline data arena. Unbinding a resource
removes it from the table so a later draw cannot reuse it accidentally.

The active shader determines buffer alignment. Direct constant ranges
start at multiples of 256 bytes (16 constants), matching the Metal
encoder's inline arena. Structured float buffers start at multiples of
four bytes. Binding rejects other offsets before passing them to the
native register callback. No offset is rounded down.

`//metal/isomer_metal/tests:command_reader_test` exercises the register
mapping with the six production shaders through the wire format. This
covers the Swift side of binding and recovery after a failed draw.

[RenderStream](../metal/d3d11/RenderStream.swift) decodes the renderer's
single-sample BGRA8 passes. Pipeline creation retains each stage's binding
layout even after the shader handle is released. The executor must retain
the corresponding native shaders with the pipeline. Each draw resolves
both stages before issuing the draw. Starting another pass clears the
argument table. Unsupported pipeline states and commands throw. The
portable stream test records the resulting actions across submissions,
including pipeline changes and presentation.

[D3D11MetalBackend](../metal/d3d11/D3D11MetalBackend.swift) connects the
stream to the immediate context. IsomerDevice.makeID assigns a single
namespace to shaders, pipelines and data resources. Pipelines retain their
native shader references. A failed submission clears context bindings and
discards its remaining commands and inline bytes. Earlier immediate draws
cannot be rolled back. A completion waits for the GPU event on success.

The plain Windows build runs `//metal/d3d11:renderer_pixels` through the
Swift Metal API on WARP. It deliberately fails a draw without a pipeline
and then renders two frames on that backend. Each uses all three production
pipelines, both inline and separate buffers, scissoring and RGBA readback.
This backend currently accepts the renderer subset only, including its
float4x4 uniforms and linear clamp sampler. It has no compute support.
