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
  - `CACurrentMediaTime()`, the clock the timestamps are on.
- **IsomerSurfaceInput** (`//shared/isomer_surface_input`), Isomer's own,
  since Apple's platforms have UIKit's and AppKit's events instead: a
  surface's pointer and wheel events, to the handler set with
  `IsomerSurfaceInput.setHandler(surface:_:)`. It isn't Metal's: a GL or
  software renderer can use it too.

The web is the first host. Android's (a view of its own) and metal-cpp's
`CA::MetalLayer` follow.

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
  `preferredFrameRateRange.maximum` skips frames to stay under it.
- **Drawables:** one a task. A canvas's current texture is the task's; the
  next comes once the browser has presented it, when the task ends.
- **Size and scale:**
  - `drawableSize` is the canvas's backing store (`canvas.width` and
    `height`), and setting it sets them;
  - `bounds` is its CSS size;
  - `contentsScale` is `devicePixelRatio`.

  A ResizeObserver tells the layer when they change; the app reads them at
  its next update and sets `drawableSize` itself, as with a CAMetalLayer.
- **Input:** while the surface has a handler, the canvas takes its pointer
  and wheel events, and its touches (`touch-action: none`), rather than
  scroll the page. Locations are in points from the canvas's top left.
  Moves come as the browser coalesces them, one a frame, with how many each
  stands for. A trackpad's pinch is a wheel with `.control` held.

## Where it differs from Apple's

- **`nextDrawable()` never waits.** Apple's waits up to a second for a
  drawable to come free. Here the thread that would wait (a browser's,
  Android's main thread) is the one that frees them, so it answers nil at
  once and the frame is skipped; `allowsNextDrawableTimeout` changes
  nothing. Debug builds log it once a layer, the first time, so code
  written for Apple's waiting learns why its frames are skipped.
- **`drawableSize` isn't changed for the app** when the surface is resized,
  as with a CAMetalLayer of Apple's (MTKView's `autoResizeDrawable` is
  MetalKit's, and not here).
- **`CALayer`** has only what a Metal surface reads: no layer tree,
  animation or transactions.

## Checked

`//metal/tests/surface_web` in headless Chrome (`tools/metal/run_metal_check.js`
with the bundle and the reactor):
- a display link's frames, their timestamps increasing, and a second
  `nextDrawable` in a frame nil;
- `drawableSize`, `bounds` and `contentsScale` as the canvas has them, after
  a resize too, and `drawableSize` set by the app;
- a mouse's press, drag and release, a touch with shift, and a pinch's
  ctrl+wheel, each as the handler got it;
- paused, no frames; resumed, frames again; at most 30 a second when asked;
- a page hidden for a second (another tab in front): no frames meanwhile, no
  burst of them when it's shown again, and frames at the display's rate
  after.
