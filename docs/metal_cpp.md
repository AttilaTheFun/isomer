# Metal from C++: metal-cpp's API off Apple's platforms

C++ written against Apple's [metal-cpp](https://developer.apple.com/metal/cpp/) builds
off Apple's platforms against Isomer's own headers (`//metal/cpp:metal_cpp`) and draws
through Isomer's Metal: WebGPU on the web, OpenGL ES 3.1 on Android and Linux, and the
backends after them. The same source builds on Apple's platforms against Apple's
metal-cpp, where Isomer isn't involved.

    cc_library(
        name = "renderer",
        srcs = ["Renderer.cpp"],
        deps = select({
            "@platforms//os:macos": ["//third_party:apple_metal_cpp"],   # Apple's
            "@platforms//os:ios": ["//third_party:apple_metal_cpp"],
            "//conditions:default": ["@isomer//metal/cpp:metal_cpp"],     # Isomer's
        }),
    )

```cpp
#include <Foundation/Foundation.hpp>
#include <Metal/Metal.hpp>

NS::SharedPtr<MTL::Device> device = NS::TransferPtr(MTL::CreateSystemDefaultDevice());
NS::SharedPtr<MTL::CommandQueue> queue = NS::TransferPtr(device->newCommandQueue());
NS::Error *error = nullptr;
NS::SharedPtr<MTL::Library> library = NS::TransferPtr(
    device->newLibrary(NS::String::string(source, NS::UTF8StringEncoding), nullptr, &error));
```

## How it works

- **The headers** (`metal/cpp/include`): `Foundation/Foundation.hpp` and
  `Metal/Metal.hpp`, with metal-cpp's namespaces (`NS::`, `MTL::`), class and member
  names, signatures, enum names and values, and ownership rules. They are written for
  Isomer from metal-cpp's public interface, not copied from metal-cpp: metal-cpp's own
  headers send Objective-C messages, and these call a C ABI. Everything is inline, so
  `NS_PRIVATE_IMPLEMENTATION` and `MTL_PRIVATE_IMPLEMENTATION` may be defined or not.
- **The C ABI** (`metal/cpp/c/IsomerMetalC.h`, implemented in Swift by
  `metal/cpp/IsomerMetalC.swift`): each object is an opaque pointer to an object of
  Isomer's Metal, counted with Swift's own reference count.
- **Ownership is metal-cpp's.**
  - `new…`, `alloc()->init()` and `MTL::CreateSystemDefaultDevice()` answer the object
    retained (+1).
  - Getters answer it unretained (+0), owned by their receiver.
  - Command buffers, encoders, `NS::String::string`, `texture2DDescriptor`,
    `renderPassDescriptor`, `vertexDescriptor` and errors answer it autoreleased: it is
    held by the innermost `NS::AutoreleasePool` until the pool's `release()` (or
    `drain()`). An object autoreleased with no pool in place is kept for good, and the
    first such object is logged.
  - `NS::SharedPtr`, `NS::TransferPtr` and `NS::RetainPtr` are there, as metal-cpp
    has them.
- **Shaders are Metal Shading Language source.** `Device::newLibrary(source, options,
  &error)` translates them for the backend when the library is made (WGSL on the web,
  GLSL ES on OpenGL ES; the translator's limits are docs/parity/Metal.md's). A failure
  is an `NS::Error` whose `localizedDescription()` says what and where.

## Waiting

`MTL::CommandBuffer::waitUntilCompleted()` can't block on the web: WebGPU finishes a
command buffer's work later, on the page's event loop, which a blocked call would hold.
So the wait is kept only where it can be:

- **OpenGL ES** (Android, Linux) completes a command buffer as it commits: the wait
  returns, and what it guards (`getBytes`, a buffer's `contents()`) is there.
- **WebGPU**: a wait on a buffer not yet complete stops the program, saying so, rather
  than returning and letting the code read results that aren't there yet. Read them in
  a completed handler instead, which works on every backend:

```cpp
commandBuffer->addCompletedHandler([target](MTL::CommandBuffer *buffer) {
    target->getBytes(pixels, bytesPerRow, region, 0);   // the frame is there
});
commandBuffer->commit();
```

`waitUntilScheduled()` returns once the buffer is committed, on every backend: Isomer's
`commit()` hands the buffer's commands to the backend and marks it scheduled before it
returns, WebGPU's included (only completion comes later there). Either wait before
`commit()` stops the program too. (Swift's Isomer Metal itself returns at
once from both on WebGPU, its documented behaviour; this check is the C++ entry's.)

## Function constants

`constant bool fog [[function_constant(0)]];` takes its value when the function is made,
as on Apple's: `Library::newFunction(name, constantValues, &error)` translates the
function for those values, keeping only the branches they take
(`is_function_constant_defined`, `if (fog)`), and the struct fields and parameters
marked `[[function_constant(fog)]]` when `fog` is true.

- The values are written into the translated shader as constants. They are not
  WGSL `override`s: GLSL ES has none, and a field or parameter that goes with its
  constant changes the shader's interface.
- Constants may be `bool`, `int`, `uint` and `float`. Another type (`half`, a vector)
  fails `newLibrary`, naming the constant, even when nothing uses it. That is stricter
  than Apple's Metal, which takes such a library.
- A value of the wrong type, or a float that isn't finite (NaN, ±infinity), fails
  `newFunction`, naming the constant.
- `a && false` and `a || true` fold away only when `a` has no side effects (no call,
  assignment or increment): a helper's call or an atomic in `a` still runs.
- A constant used with no value fails too. `newFunction(name)` alone answers the
  function unspecialized, and the pipeline made with it fails, naming the constant
  that needs a value.
- Nothing gets a default.

## On the web: C++ exceptions

The headers throw nothing, but C++ compiled with exceptions on needs the C++ exception
runtime to link (`__cxa_begin_catch`). The plain wasm SDKs have none: compile C++ for
them with `-fno-exceptions`, or register the `…_wasm-exceptions` SDK (README, "Isomer's
Swift SDKs") where the code needs exceptions.

## Shaders off Apple: source, not .metallib

A precompiled `.metallib` is Apple's GPU code and can't be loaded off Apple's
platforms. Run-time MSL source is the supported path: ship the `.metal` sources beside
(or instead of) the `.metallib`s, and make the library from source off Apple:

```cpp
#if defined(__APPLE__)
MTL::Library *library = device->newLibrary(MTLSTR("shaders.metallib"), &error);  // Apple's
#else
MTL::Library *library = device->newLibrary(shaderSource, nullptr, &error);       // Isomer's
#endif
```

## What's there

What isn't listed isn't implemented: a call to it fails to compile, never at run time.

- **Foundation:** `NS::Object` (`retain`, `release`, `autorelease`, `retainCount`),
  `NS::String` (`string`, `alloc()->init`, `utf8String`, `cString`, `length`,
  `lengthOfBytes`, `isEqualToString`), `NS::Error` (`code`, `domain`,
  `localizedDescription`), `NS::AutoreleasePool`, `NS::Range`, `NS::SharedPtr`, and
  `MTLSTR`.
- **The device:** `CreateSystemDefaultDevice`; `newCommandQueue`, `newBuffer` (by
  length, from bytes), `newTexture`, `newSamplerState`, `newDepthStencilState`,
  `newLibrary` (from source), `newRenderPipelineState`; `name`, `supportsFamily`,
  `supportsTextureSampleCount`, `maxBufferLength`, `hasUnifiedMemory`, `registryID`,
  `currentAllocatedSize`.
- **Libraries and functions:** `newFunction` by name, and by name with
  `FunctionConstantValues` (`setConstantValue` by index or name,
  `setConstantValues`, `reset`); "Function constants".
- **Command queues and buffers:** `commandBuffer` (also with a
  `CommandBufferDescriptor`, and `commandBufferWithUnretainedReferences`); `renderCommandEncoder`,
  `blitCommandEncoder`, `commit`, `waitUntilCompleted` and `waitUntilScheduled` ("Waiting"),
  `addCompletedHandler`, `addScheduledHandler` (`std::function`), `status`, `error`,
  `label`.
- **Render encoders:** pipeline and depth-stencil states; vertex and fragment buffers,
  buffer offsets, bytes, textures and samplers; viewport, scissor, winding, cull mode,
  depth clip, depth bias, fill mode, blend color, stencil reference values;
  `drawPrimitives` and `drawIndexedPrimitives` (instances, base vertex and instance);
  `endEncoding` and debug groups.
- **Blit encoders:** copies buffer to buffer, buffer to texture, texture to buffer,
  texture to texture; `fillBuffer`, `generateMipmaps`, `synchronizeResource`.
- **Layers and drawables** (`QuartzCore/QuartzCore.hpp`): `CA::MetalLayer` (`device`,
  `pixelFormat`, `framebufferOnly`, `drawableSize`, `nextDrawable`, which never waits),
  `CA::MetalDrawable` (`texture`, `layer`), `MTL::Drawable` and
  `CommandBuffer::presentDrawable`. A layer is bound to a host's surface, and driven,
  through Isomer's own `Isomer/IsomerSurface.hpp` (metal-cpp has no display link):
  `Isomer::layerForSurface`, `Isomer::DisplayLink` and
  `Isomer::setSurfaceEventHandler` (docs/metal_surfaces.md, "From C++").
- **Buffers and textures:** `contents`, `length`, `didModifyRange`; a texture's size,
  format, type, usage, `replaceRegion`, `getBytes`, `newTextureView`.
- **Descriptors:** texture (with `texture2DDescriptor`), sampler, stencil,
  depth-stencil, compile options, vertex (attributes, layouts), render pipeline (color
  attachments with blending), render pass (color, depth and stencil attachments, clear
  values). The texture and stencil descriptors can be copied; the others not yet.

Not yet: compute (`ComputeCommandEncoder`, compute pipelines), argument buffers,
heaps, fences and events, indirect commands and `NS::Array`/`NS::Dictionary`.
Autorelease pools are one stack a process: code that draws from two threads at once
isn't supported yet.

## Checked

C++ written as it would be against metal-cpp (`metal/cpp/tests/Triangle.cpp`):
- Metal's render check, the left half red over a blue clear, drawn into a texture and
  read back through `getBytes` in the command buffer's completed handler;
- NS::Object's counting: retain, release, an inner pool's drain, `NS::SharedPtr`, and
  a label round-tripped through `NS::String`;
- function constants: the render check's fragment function takes its red from two,
  one given by index and one by name, so a value lost or misread changes the picture;
  a function made without a value it needs, a value of the wrong type and one of a type
  Isomer doesn't take each fail, naming the constant.

On both backends (manual, as the Swift Metal checks are):
- OpenGL ES 3.1: `//metal/cpp/tests:gles_metal_cpp_check`, on Linux with Mesa's EGL
  surfaceless platform (as `//metal/gles/tests:gles_metal_check`);
- WebGPU: `//metal/tests/web`'s check, which runs the C++ checks before the Swift ones,
  in headless Chrome (`tools/metal/run_metal_check.js`), its C++ built for
  wasm32-unknown-wasip1 without exceptions.

A surface from C++ (`metal/cpp/tests/SurfaceTriangle.cpp`), in `//metal/tests/surface_web`'s
check on a second canvas: a `CA::MetalLayer` bound to it, an `Isomer::DisplayLink`'s
frames drawn and presented, and a pointer press through `Isomer::setSurfaceEventHandler`.
