# Metal as Isomer's GPU API

Isomer has two GPU layers today. `Metal` (metal/metal) is Apple's Metal
API, a strict subset of it, off Apple's platforms, over WebGPU in a browser.
SwiftGPU (swift_gpu) is a small API of Isomer's own (textures, textured
quads, rounded rectangles, scissors) with a device per platform: Apple's
Metal, Isomer's Metal on the web, OpenGL ES 2 on Android, OpenGL 3.3 on
Linux, Direct3D 11 on Windows. `SwiftGPURenderer`, the renderer that draws
SwiftUI itself, and SwiftMap draw through SwiftGPU.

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
  and hands it to a `MetalBackend`. WebGPU in a browser exists. OpenGL ES
  3.1 for Android (API 23, no Vulkan needed) and Linux comes next, then
  DirectX for Windows. 3.1 rather than 3.0: Metal's buffers are storage
  buffers, and its kernels compute shaders, which OpenGL ES has from 3.1
  (3.0's uniform blocks have their own layout and a 16 KB limit). A native WebGPU backend (Dawn or wgpu-native) is
  optional: it is not the default, which supersedes the plan in
  isomer_031_plan.md and MetalBackend.swift.
- **One shader language.** Shaders are MSL. The translator
  (metal/isomer_metal/translator) emits each backend's language: WGSL
  today, then GLSL ES 3.10, then HLSL. Its errors point at the MSL, and
  shaders an app ships are translated when it is built, not at launch.

## Where it stands

- Metal's API: devices, queues, buffers, textures, samplers, depth and
  stencil, render, compute and blit encoders, pipelines, `makeLibrary(source:)`.
  docs/parity/Metal.md lists what is missing (heaps, fences, argument
  buffers, indirect draws, function constants among them).
- The command stream carries Metal's own values, so it is the same for every
  backend. What is WebGPU's in it: `makeLibrary` always produces WGSL, the
  `createShader` command carries WGSL and its bindings as WebGPU's groups, and
  pipelines go as JSON.
- SwiftGPU's Metal device is already one source for Apple's Metal and
  Isomer's: the web's renderer draws through Isomer's Metal today.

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
   checks pass there. A GPU whose vertex shaders can't read storage buffers
   (OpenGL ES 3.1 allows none) gets them as uniform blocks where their layout
   allows, and says so where it doesn't.
3. **MetalRenderer.** SwiftGPU's Metal device and `SwiftGPURenderer` become
   one `MetalRenderer` over an `MTLDevice` and a drawable: `MTKView` or a
   `CAMetalLayer` on Apple's platforms, `IsomerMetalLayer` off them. The web,
   Apple's GPU tree view, Android and Linux move to it, with the same
   pictures as before, and SwiftGPU's OpenGL devices are deleted.
4. **Everything else off SwiftGPU.** SwiftMap's scene renderer and the
   Playground's GPU reactor (whose wasm guest calls OpenGL ES through
   imports today) move to Metal.
5. **DirectX.** An HLSL generator and a Direct3D backend; Windows moves to
   MetalRenderer, and swift_gpu is deleted. Until then Windows keeps
   SwiftGPU's Direct3D 11 device.

After these, as they are needed: capability tiers by backend
(`supportsFamily`), backends called directly rather than through the
stream where a benchmark shows it matters, a C++ entry compatible with
metal-cpp, rendering in a Worker through `OffscreenCanvas`, a Metal surface
for code that isn't SwiftUI, and GPU diagnostics.

## How each phase is checked

- The translator's checks (metal/isomer_metal/tests) run every generator
  over the same MSL, including a large real-world set of map shaders.
- The Metal checks (metal/tests) render the same scenes on each backend and
  compare the pictures, a headless render on Linux among them, with Apple's
  Metal on macOS as the reference.
- The proof's renderer pictures stay the same when the renderer moves onto
  Metal (phase 3), and change only where a backend's rasterization does.
