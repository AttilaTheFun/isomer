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
  is an `NS::Error` whose `localizedDescription()` says what and where. The calls that
  load a `.metallib` on Apple's platforms (`newLibrary` from data, a URL or a path) take
  the source's bytes here: "Shaders off Apple: source, not .metallib".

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
  WGSL `override`s: GLSL ES has none, a field or parameter that goes with its
  constant changes the shader's interface, and WGSL's overrides are scalars only.
- Each function is translated once for each set of values: the library keeps what
  `newFunction(name, constantValues, &error)` translated, by the function's name and
  the values its constants get (by name or by index, as Metal looks them up; a value
  for no constant changes nothing), so a second `newFunction` with the same values,
  from the same `FunctionConstantValues` or another, translates nothing. Each call
  still answers a function of its own. What a library keeps goes with it.
- Constants may be `bool`, `int`, `uint`, `float` and `half`, and their vectors of two
  to four (`bool2`…`bool4`, `int2`…, `uint2`…, `float2`…, `half2`…`half4`), given with
  `DataTypeHalf`, `DataTypeFloat3` and the like, laid out as MSL lays them out (a
  three-component vector takes four's room, also between `setConstantValues`' values).
  A `half` is a float in the translated shader, as the translator's halves are.
- A constant of another type (`short`, a matrix, an array) may be declared, as on
  Apple's: `newLibrary` takes it, and so does `newFunction` for a function that
  doesn't use it, given a value or not. A function that uses it fails, naming it and
  its type: `newFunction(name)` answers it unspecialized, as for a constant with no
  value, and `newFunction(name, constantValues, &error)` fails.
- A value of the wrong type, or a float or half that isn't finite (NaN, ±infinity),
  fails `newFunction`, naming the constant.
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

## Your C++ calling your Swift

C++ over metal-cpp inside a Swift app can call the app's Swift through Swift's
generated C++ header, on wasm too: docs/cxx_interop.md (the build, what crosses,
exceptions and threads, and why these headers use a C ABI instead).

## Shaders off Apple: source, not .metallib

A precompiled `.metallib` is Apple's GPU code and can't be loaded off Apple's
platforms. Run-time MSL source is the supported path: ship the `.metal` sources beside
(or instead of) the `.metallib`s. The calls that load a library from data, a URL or a
path take the source's bytes (UTF-8) off Apple's platforms and translate them as
`newLibrary(source, options, &error)` does, so the same code loads the `.metallib` on
Apple's platforms and the source elsewhere, with no `#if`; only what's shipped differs:

```cpp
// shaderBytes: the .metallib's bytes on Apple's platforms, the .metal source's elsewhere.
dispatch_data_t data = dispatch_data_create(shaderBytes, shaderLength, dispatch_get_main_queue(),
                                            DISPATCH_DATA_DESTRUCTOR_DEFAULT);
MTL::Library *library = device->newLibrary(data, &error);
dispatch_release(data);

// Or from a file: shaders.metallib on Apple's platforms, shaders.metal elsewhere.
MTL::Library *fromFile = device->newLibrary(NS::URL::fileURLWithPath(path), &error);
MTL::Library *fromPath = device->newLibrary(path, &error);   // metal-cpp's path overload
```

- Bytes that aren't MSL source fail with an `NS::Error` (`MTL::LibraryErrorUnsupported`):
  a `.metallib` (its `MTLB` header) says "the data is a compiled .metallib: a .metallib
  can't be loaded off Apple's platforms; ship the MSL source…", and bytes that aren't
  UTF-8 text say they aren't MSL source, the same way. Text that isn't valid MSL fails
  as source does (`MTL::LibraryErrorCompileFailure`), and a file that can't be read
  with `MTL::LibraryErrorFileNotFound`. A C string's terminating NUL and a UTF-8
  byte-order mark are taken off.
- `dispatch_data_t` is libdispatch's where `<dispatch/dispatch.h>` is found, as Apple's
  metal-cpp includes it. Where it isn't (the web, and the usual builds for Android and
  Linux), `Metal/Metal.hpp` brings Isomer's stand-in (`Isomer/IsomerDispatch.hpp`):
  `dispatch_data_create` (which copies the bytes, then lets the buffer go:
  `DISPATCH_DATA_DESTRUCTOR_DEFAULT` leaves it, `DISPATCH_DATA_DESTRUCTOR_FREE` frees
  it, a destructor of the caller's, a lambda since there are no blocks, is called),
  `dispatch_data_get_size`, `dispatch_data_create_map`, `dispatch_retain`,
  `dispatch_release`, `dispatch_data_empty`, and `dispatch_get_main_queue` /
  `dispatch_get_global_queue` for the queue argument. Its functions are inline C++, so
  they never clash with libdispatch's in a program that links it.
  `ISOMER_DISPATCH_STAND_IN` asks for the stand-in regardless.
- In Swift, `MTLDevice.makeLibrary(URL:)` and `makeLibrary(data:)` do the same.
  Apple's `makeLibrary(data:)` takes `__DispatchData`, which Dispatch has only on
  Apple's platforms; Isomer's takes any `DataProtocol`: `Data`, `[UInt8]`, and
  `DispatchData` where Dispatch has it (not on the web).

## What's there

What isn't listed isn't implemented: a call to it fails to compile, never at run time.

- **Foundation:** `NS::Object` (`retain`, `release`, `autorelease`, `retainCount`),
  `NS::String` (`string`, `alloc()->init`, `utf8String`, `cString`, `length`,
  `lengthOfBytes`, `isEqualToString`), `NS::URL` (`fileURLWithPath`,
  `alloc()->initFileURLWithPath`, `alloc()->init` from a string,
  `fileSystemRepresentation`), `NS::Error` (`code`, `domain`, `localizedDescription`),
  `NS::AutoreleasePool`, `NS::Range`, `NS::SharedPtr`, and `MTLSTR`; `dispatch_data_t`
  where libdispatch's isn't there ("Shaders off Apple").
- **The device:** `CreateSystemDefaultDevice`; `newCommandQueue`, `newBuffer` (by
  length, from bytes), `newTexture`, `newSamplerState`, `newDepthStencilState`,
  `newLibrary` (from source; from data, a URL or a path: "Shaders off Apple"),
  `newRenderPipelineState`; `name`, `supportsFamily`,
  `supportsTextureSampleCount`, `maxBufferLength`, `hasUnifiedMemory`, `registryID`,
  `currentAllocatedSize`.
- **Libraries and functions:** `newFunction` by name, and by name with
  `FunctionConstantValues` (`setConstantValue` by index or name,
  `setConstantValues`, `reset`); "Function constants". `MTL::LibraryError`'s codes.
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
  a function made without a value it needs, a value of the wrong type (a half for a
  bool) and one of a type Isomer doesn't take (a short) each fail, naming the constant.

Libraries from data, a URL and a path (`metal/cpp/tests/LibraryData.cpp`), with no GPU,
in CI's container (`//metal/cpp/tests:library_data_test`): MSL source as
`dispatch_data_t` (with the default, `FREE` and a caller's destructor), as an `NS::URL`
and as a path loads; a `.metallib`'s bytes, bytes that aren't text and a missing file
fail with an `NS::Error` saying why. The Swift side, and function constants' halves,
vectors, types not taken and translations kept, are `//metal/metal/tests:library_test`'s;
the translator's specializations of a shader set heavy with constants are
`//metal/isomer_metal/tests:translator_test`'s.

On both backends (manual, as the Swift Metal checks are):
- OpenGL ES 3.1: `//metal/cpp/tests:gles_metal_cpp_check`, on Linux with Mesa's EGL
  surfaceless platform (as `//metal/gles/tests:gles_metal_check`);
- WebGPU: `//metal/tests/web`'s check, which runs the C++ checks before the Swift ones,
  in headless Chrome (`tools/metal/run_metal_check.js`), its C++ built for
  wasm32-unknown-wasip1 without exceptions.

A surface from C++ (`metal/cpp/tests/SurfaceTriangle.cpp`), in `//metal/tests/surface_web`'s
check on a second canvas: a `CA::MetalLayer` bound to it, an `Isomer::DisplayLink`'s
frames drawn and presented, and a pointer press through `Isomer::setSurfaceEventHandler`.
