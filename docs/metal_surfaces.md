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

The web is the first host; Android's (a view of its own) follows. C++ written
against metal-cpp gets the same through `CA::MetalLayer` ("From C++").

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
  frames drawn and presented, and a pointer press through
  `Isomer::setSurfaceEventHandler`.

`//metal/quartz_core/tests` checks the frame rate pacing with a fake
clock: 30 a second at 60, 75, 120 and 144 Hz, 60 at 144 Hz, none skipped
when the maximum is the display's or above.