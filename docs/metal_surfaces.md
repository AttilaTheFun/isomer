# Metal surfaces outside SwiftUI

Code that draws with Metal on its own (a map renderer, a game loop, C++
written against metal-cpp) draws into a layer on a surface the host gives
it, and gets its frames and input from the host, as on Apple's platforms.
SwiftUI's `MetalView` is a separate path: it draws inside a SwiftUI scene.

- **QuartzCore** (`//metal/quartz_core`): a strict subset of Apple's, so
  code shared with Apple compiles unchanged:
  - `CALayer`: `bounds` and `contentsScale` only;
  - `CAMetalLayer`: `device`, `pixelFormat`, `drawableSize`,
    `maximumDrawableCount`, `framebufferOnly`, `allowsNextDrawableTimeout`,
    `nextDrawable()`;
  - `CAMetalDrawable`: `texture` and `layer`, presented by a command buffer;
  - `CAMetalDisplayLink` (iOS 17 and macOS 14 on Apple's platforms): its
    delegate's `metalDisplayLink(_:needsUpdate:)` once a display frame, with
    a drawable, `targetTimestamp` and `targetPresentationTimestamp`;
    `preferredFrameRateRange`, `isPaused`, `add(to:forMode:)`, `invalidate()`;
  - `CACurrentMediaTime()`, the clock the timestamps are on: monotonic (on
    the web, `performance.now()`, as WASI's monotonic clock is there; the
    realtime clock stays the epoch's).
- **IsomerSurfaceInput** (`//shared/isomer_surface_input`), Isomer's own,
  since Apple's platforms have UIKit's and AppKit's events instead: a
  surface's pointer and wheel events, to the handler set with
  `IsomerSurfaceInput.setHandler(surface:_:)`. It isn't Metal's: a GL or
  software renderer can use it too.

The hosts are the web's canvases ("On the web") and Android's views ("On
Android"). C++ written against metal-cpp gets the same through
`CA::MetalLayer` ("From C++").

## On the web

The page makes Isomer's Metal executor for a canvas and connects it before
the app draws; other canvases are numbered by `addSurface`:

```js
const metalHost = await createIsomerMetalHost(canvas);   // surface 1
metalHost.connect(bridge);
const minimap = metalHost.addSurface(otherCanvas);        // surface 2
```

The app binds a layer to a surface and drives it with a display link:

```swift
import IsomerMetalWeb   // CAMetalLayer(surface:)
import IsomerSurfaceInput
import QuartzCore

let layer = CAMetalLayer(surface: 1)
layer.device = MTLCreateSystemDefaultDevice()
let link = CAMetalDisplayLink(metalLayer: layer)
link.delegate = renderer          // metalDisplayLink(_:needsUpdate:)
link.add(to: .main, forMode: .default)
IsomerSurfaceInput.setHandler(surface: 1) { event in renderer.handle(event) }
```

- **Frames:** `requestAnimationFrame`, one asked for at a time while a
  display link of the surface is added and not paused. A hidden page gets
  none, and none are made up when it is shown again.
  `preferredFrameRateRange.maximum` paces them by the time accumulated
  against its period, so 30 a second comes out as 30 on a 60, 75, 120 or
  144 Hz display (a gap of more than a quarter second starts over). An added
  link is kept until `invalidate()`, as the run loop keeps Apple's; once
  invalidated it can't be added again.
- **Drawables:** one a task. A canvas's current texture is the task's; the
  next comes once the browser has presented it, when the task ends. A
  drawable used after its frame's task (kept for later) is refused: it
  draws into a texture no one sees, with a warning on the console, and is
  never bound to a later frame's texture.
- **Size and scale:**
  - `bounds` is the canvas's content box (inside its border and padding),
    in CSS pixels;
  - `contentsScale` is `devicePixelRatio`, watched through a `resolution`
    media query, so a zoom or another screen changes it;
  - `drawableSize` is the canvas's backing store (`canvas.width` and
    `height`). Until the app sets it, it follows the content box in device
    pixels (a ResizeObserver's `devicePixelContentBoxSize`, or the content
    box times `devicePixelRatio` where that is missing); once the app sets
    it, it is the app's. A size set while a frame's drawable is out
    applies from the next frame.
- **Input:** while the surface has a handler, the canvas takes its pointer
  and wheel events, and its touches (`touch-action: none`), rather than
  scroll the page. Locations are in points from the top left of the
  canvas's content box (inside its border and padding, before any CSS
  transform). Moves come as the browser coalesces them, one a frame, with
  how many each stands for. A trackpad's pinch is a wheel with `.control`
  held.

### When a web device is lost

Keep a `WebMetalDeviceObservation(device:onLoss:)` to hear about a loss even
when no command is pending. It reports `.deviceLost(reason:message:)` for a
browser loss and `.replaced` when the page disconnects or replaces the host.
A stopped device cannot resume drawing.

In a DOM-rendered app, a mounted SwiftUI `MetalView` stops receiving frames
and can stay blank. To ask for a new device, remove the view from the
hierarchy, let it unmount, then mount a new `MetalView` in a later update.
Leave its `device` argument unset and rebuild your resources using the new
frame's `device`. Updating the same mounted view does not restart it. A
mounted DOM `Map` falls back to image tiles on device loss.

If your page owns the executor, call `createIsomerMetalHost(canvas)` again
and connect the new host to the same bridge wrapper. Recreate additional
surfaces, layers and device resources on that connection.

## On Android

An `IsomerMetalSurfaceView` (dev.isomer.runtime,
//android/libraries/metal_surface) is the surface: a SurfaceView, usable in
any layout, numbered by its `surfaceID`. The app's Swift binds a layer to
it with `CAMetalLayer(surface:)` (//metal/android, IsomerMetalAndroid) and
drives it as on the web; the views' host (//metal/android:host,
IsomerMetalAndroidHost) is bound beside the app's Swift, and the view's
Kotlin compiled with it:

```starlark
isomer_android_library(
    name = "isomer",
    bound_libraries = ["@isomer//metal/android:host"],
    extra_kotlin_srcs = ["@isomer//android/libraries/metal_surface:kotlin"],
    swift_library = ":app_swift",
)
```

```kotlin
val surface = IsomerMetalSurfaceView(context)
layout.addView(surface)
SwiftUIBridge.startRenderer(surface.surfaceID)   // the app's own export
```

```swift
import IsomerMetalAndroid   // CAMetalLayer(surface:)

let layer = CAMetalLayer(surface: surface)
let link = CAMetalDisplayLink(metalLayer: layer)
link.delegate = renderer
link.add(to: .main, forMode: .default)
```

- **The context:** every view that draws with Isomer's GL, IsomerViews and
  Metal surface views alike, is a window surface of the process's one
  OpenGL ES 3.1 context (IsomerEGL, //android/libraries/egl), and shares
  its one Metal backend and device: what a surface view draws can use the
  same buffers and textures as anything else in the app. The context
  outlives activities. Lost (EGL_CONTEXT_LOST), or its display torn down
  while the app was in the background, it is made again: each view makes
  its window surface again, and the Metal backend and device are new, so
  `MTLCreateSystemDefaultDevice()` answers a new device; an app makes its
  resources again when it does. The display torn down can't be forced on
  Waydroid (its HWUI shares the default display, so `eglTerminate` aborts
  the app), so that path, the same recovery, is untested on a device.
- **Frames:** Choreographer's, one asked for at a time while a display
  link of the surface is added and not paused and the view is attached,
  shown and has its window. None come while it is hidden or detached, and
  none are made up after. `targetTimestamp` is the frame's vsync on
  `CACurrentMediaTime()`'s clock plus a frame.
- **Drawables:** one a frame, free again at the next. A frame is drawn
  into a drawable texture; presenting copies it into the view's window
  (scaled where `drawableSize` differs from the window) and swaps, putting
  back whatever surface was current (an IsomerView's), so the IsomerView's
  next frame draws into its own window.
- **Size and scale:** `bounds` is the view's size in points (pixels over
  the display's density), `contentsScale` the density, and `drawableSize`
  the window's pixels until the app sets one. A rotation or resize
  (surfaceChanged) shows in the next frame.
- **Input:** while the surface has a handler, the view takes its touches,
  mouse and pen: pointers with their ids, phases, kinds, buttons,
  pressure and modifiers, a move standing for its historical samples too
  (`coalesced`); and scrolls, as wheels in points. Otherwise they go to its
  parents. Locations are in points from the view's top left.
- **Lifecycle:** detached from its window, the view's input handler goes
  (as `removeSurface` on the web) and its frames stop; attached again its
  layers draw again, and the app sets a handler again.

Two IsomerViews at once each draw the app into their own window on the one
context (the app's one root, at the size the last one laid out).

## From C++

metal-cpp's `CA::MetalLayer` and `CA::MetalDrawable` (`QuartzCore/QuartzCore.hpp`)
are QuartzCore's layer and drawable. metal-cpp has no display link or input, so
Isomer's own header binds and drives them (`Isomer/IsomerSurface.hpp`):

```cpp
#include <Isomer/IsomerSurface.hpp>

CA::MetalLayer *layer = Isomer::layerForSurface(1);   // +1
layer->setDevice(device);
Isomer::DisplayLink link(layer, [&](CA::MetalDrawable *drawable, double target, double present) {
    // render into drawable->texture(), then
    // commandBuffer->presentDrawable(drawable); commandBuffer->commit();
});
Isomer::setSurfaceEventHandler(1, [&](const IsoSurfaceEvent &event) { /* … */ });
```

The link calls its function once a display frame on the main thread, as
`CAMetalDisplayLink` does, until it is destroyed or invalidated;
`setPaused` and `setPreferredFrameRate` are the Swift link's `isPaused` and
`preferredFrameRateRange.maximum`. Everything in "On the web" holds for it.

- A link may be destroyed, and a handler replaced or removed, from inside
  its own call (a link that resets itself when done, a handler that removes
  itself on a pointer's end): what runs lives until it returns.
- The host owns a handler once it is set, and lets it go when it is
  replaced or removed, or when its surface is (`removeSurface`).

## Presenting

A drawable is presented by a command buffer (`present(_:)`, metal-cpp's
`presentDrawable`) before it is committed, or by itself (`present()`: a
command buffer of its own, after the work already committed). A present on a
buffer already committed is refused, with a log, as Apple's raises.
`presentedTime` is when its command buffer completed, on
`CACurrentMediaTime()`'s clock, and its presented handlers run then.

Every present is shown with the next display frame (on the web when the
frame's task ends, on OpenGL ES when the window swaps), so the `atTime:` and
`afterMinimumDuration:` forms present then, whatever time they ask for. On
the web a canvas shows what was drawn into its current texture whether or
not it is presented; elsewhere, only what is presented is shown.

## Where it differs from Apple's

- **`nextDrawable()` never waits.** Apple's waits up to a second for a
  drawable to come free. Here the thread that would wait (a browser's,
  Android's main thread) is the one that frees them, so it answers nil at
  once and the frame is skipped; `allowsNextDrawableTimeout` changes
  nothing. Debug builds log it once a layer, the first time, so code
  written for Apple's waiting learns why its frames are skipped.
- **`CALayer`** has only what a Metal surface reads: no layer tree,
  animation or transactions.

## Checked

`//metal/tests/surface_web` in headless Chrome (`tools/metal/run_metal_check.js`
with the bundle and the reactor):
- a display link's frames, their timestamps increasing and on
  `CACurrentMediaTime()`'s clock, a second `nextDrawable` in a frame nil,
  one in a later task free again, and a drawable kept past its frame
  refused;
- a canvas sized by CSS alone: `drawableSize` following its content box, at
  `devicePixelRatio` 1 and 2 and after a resize; a size the app sets
  mid-frame applying from the next frame, and kept through a resize;
- on a bordered, padded, scaled canvas, a mouse's press, drag and release,
  a touch with shift, and a pinch's ctrl+wheel, each as the handler got
  it; a real drag's eight moves as the coalesced counts of its events;
- paused, no frames; resumed, frames again; at most 30 a second when asked;
- a page hidden for a second (another tab in front): no frames meanwhile, no
  burst of them when it's shown again, and frames at the display's rate
  after;
- `removeSurface` taking the surface's input handler away.
- C++ on a second canvas: a `CA::MetalLayer` bound to it, an `Isomer::DisplayLink`'s
  frames drawn and presented (a pixel of the presented drawable read back:
  the triangle's colour, and the clear colour around it), and a pointer
  press through `Isomer::setSurfaceEventHandler`;
- presenting before commit, by the drawable's own `present()`, and after
  commit (refused): the page's present count and each drawable's
  `presentedTime`;
- a handler removed from inside itself, a link destroyed in its own frame,
  and a handler released with its surface.

`examples/isomer/android/metal_surface_probe_android_application` on Android
(Waydroid): a surface view's frames, its taps in points, a rotation's
size in the next frame, an IsomerView and a surface view drawing every
frame with the current surface put back after each present, two IsomerViews
at once, and a context destroyed by hand recovered.

`//metal/quartz_core/tests` checks the frame rate pacing with a fake
clock: 30 a second at 60, 75, 120 and 144 Hz, 60 at 144 Hz, none skipped
when the maximum is the display's or above.