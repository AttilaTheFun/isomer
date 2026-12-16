# How a host applies an update

The goal on every platform: a state change costs in proportion to what
changed, and a drag or an animation is at least as smooth as the platform's
own toolkit draws it (Jetpack Compose on Android, SwiftUI on Apple's). The
Swift core's side of that is a patch that names only what changed
(shared/wire/tree.proto's `Patch`: attribute ops on the few nodes a frame
touches). This page is the host's side: what a host does with that patch.

## Android today (before this change)

How a frame reaches Compose: the runtime's render (`NativeBridge.render`,
on the main thread) builds, diffs and encodes a `Patch`, and the host's
`renderTree` hands the bytes to `ComposeTreeState.applyPatch`
(ComposeRenderer.kt). That decodes the patch against the retained tree
(`FlatTree.applyPatch`) and sets `ComposeTreeState.tree`, a `MutableState`
that `IsoTree` (IsomerComposable.kt) reads; the next frame recomposes what
read it.

**A patch op to changed `UNode`s.** `FlatTree.applyPatch` reads each
`PatchOp`. Its `Node` was decoded into a new `UNode` holding a
`JSONObject` of the node's attributes: a `LinkedHashMap` with every number
boxed, every colour a `JSONArray` of four boxed doubles, the params a
nested `JSONObject`. The path ("n.0.3.1") was split into strings and
parsed, and `replaceAt` copied the children list of every node from the
root down to the target and made a new `UNode` for each of them. An
attributes-only op always made a new node, even when its attributes were
the ones already shown: nothing compared them.

**What recomposes for one attribute deep in the tree.** The root is a new
instance, so `IsoTree` recomposes, then `IsoRoot`, `IsoRootContent` and
`SafeAreaScreen` (which walks the content again for its edges), then the
`IsoNode` of every ancestor on the path. Each of those runs `baseModifier`
again (some thirty JSON lookups, most of them `optJSONObject("params")`
followed by another lookup) and builds a new modifier chain; a stack's
`Layout` gets a new measure policy, so it measures again. The changed node
recomposes the same way. A `.offset`, `.scaleEffect` or `.opacity` change is
no cheaper: the values were captured into a new `graphicsLayer` (or
`alpha`) modifier when the node composed.

**Unchanged subtrees.** They kept their `UNode` instances (copy-on-write),
`UNode` was `@Immutable`, and children are keyed by their identity
(`childKey`: the node's key, else its position), so an off-path sibling's
`IsoNode` skipped, as long as the `extra` modifier its parent passed was
equal to the last one. One wasn't: a `List` row got a new
`onSizeChanged { }` lambda every time the list composed, so every visible
row composed again with it.

**What a node costs.** Decoding: a `JSONObject`, its map entries, a boxed
value per attribute, a `JSONArray` per colour. Reading: each `opt…` hashes
the key, looks it up and coerces the value (`optDouble` of a number,
`optString` of anything); `IsoNode` and `baseModifier` do that a few dozen
times per node per composition. A profile of a drag on a Pixel 3a puts
about 30% of the main thread there: `JSONObject.opt*`, `HashMap.getNode`,
`FlatTree.replaceAt`, `baseModifier`, and Compose's composer and
`RectManager` for the recompositions.

## Android now

- **Typed, immutable nodes.** `FlatTree` decodes a `Node` into `NodeAttrs`
  (UNode.kt): typed fields, colours as four floats, the params a small flat
  map (`Params`: two arrays and the keys' hashes, searched in order). The
  renderer reads fields (`n.attrs.spacing`, `n.attrs.params.str("inset")`);
  nothing on the drawing path touches `org.json` (an app's host-view
  factory still gets its node as JSON: `AppHostViews` is public API).
- **A persistent tree, proportional to the patch.** An op rebuilds only the
  nodes on its path, and only when what is below them changed: an
  attributes op whose attributes equal the node's keeps the node, so the
  path above it keeps its instances too, and nothing recomposes.
- **Geometry and opacity in the draw phase.** A node with `.offset`,
  `.scaleEffect`, `.rotationEffect` or `.opacity` has a `NodeLayer` of
  float states, read only inside `graphicsLayer {}` blocks. An attributes
  op that changes only those writes the layer and keeps the node: the frame
  is a draw-phase change, with no composition and no layout, the way
  Compose's own animations run. Animation frames of those attributes take
  the same path. The opacity is the node's own (the core sends a box's
  `.opacity` as its `opacity` field) and fades the whole node, its
  background too, with `CompositingStrategy.ModulateAlpha`: each drawing
  faded on its own, no offscreen layer, so overlapping content inside a
  faded view looks as it does on iOS. (A view floated into a popup, the `float` param, is the
  exception: it draws a copy of itself, so its changes make a new node.)
  `.rotationEffect` (the `rotation` param) is drawn now too.
- **Skipping.** `UNode` is `@Stable` (its layer is the one live part);
  children are keyed by identity; a `List` row's modifier is remembered per
  row, so an unchanged row skips.

Debugging: `adb shell setprop log.tag.IsoStats DEBUG` before the app starts
logs, for each patch, how its attribute ops applied (`layer`: the layer
written in place; `unchanged`; `other`: a new node) and how many `IsoNode`s
composed since the patch before.

## Measured

The drag repro (benchmarks/drag_cards: six cards, each a column of text,
an icon, a shaped background and five buttons of a custom style, offset,
scale and opacity from one drag) in Isomer and in plain Jetpack Compose,
dragged by `adb shell input swipe`, frames from `dumpsys gfxinfo`.
benchmarks/README.md ("Drag") has the procedure.

<!-- results -->
On a Waydroid lease (Android 13, arm64; a desktop-class CPU, so the
absolute times are far below a Pixel 3a's, but the comparison holds),
three runs of twenty swipes each, `--config=android_release`, with the
core's frame work (a fade sent as the box's own `opacity`, a drag frame's
patch down to about ten attribute ops) in both Isomer rows. "UI thread"
is each frame's main-thread work from `dumpsys gfxinfo framestats`
(input to sync: the drag event, Isomer's Swift render and patch, the
composition, layout and draw recording); "frame" is gfxinfo's own, which
on Waydroid also carries its render thread.

| App | frame p50 / p90, janky | UI thread p50 / p90 | `IsoNode`s composed a drag frame |
| --- | --- | --- | --- |
| Jetpack Compose | 5–6 / 11 ms, 0% | 0.42–0.45 / 0.60–0.62 ms | (graphicsLayer: none) |
| Isomer, the core's change alone | 12 / 14–15 ms, 0.2–0.4% | 1.09–1.14 / 1.71–1.87 ms | the changed nodes and their paths |
| Isomer, with this host | 5 / 11–12 ms, 0.1–0.2% | 0.58–0.68 / 0.80–0.94 ms | 0 |

With this host a drag frame's patch applies as layer writes alone (five a
frame: the row's offset, the cards' scale and opacity), nothing composes,
and the frame is drawn as Compose's own is: the frame times match plain
Compose's, and the main thread's work is within a quarter of a
millisecond of it (the rest is the Swift side's render of the frame).
Before either change (main, the cards' opacity folded into every
descendant's colours) the same drag composed 74 `IsoNode`s a frame, at
2.4 / 7.4 ms UI thread p50 / p90.
<!-- /results -->

## Web today (before this change)

How a frame reaches the DOM: the runtime's render (`isoRender`, in an
animation frame, or at once inside a tap's event) builds, diffs and encodes
a `Patch`; boot.js's `renderTree` hands the bytes to `applyPatch`
(runtime/flat_tree.js), then the retained tree to the DOM renderer
(runtime/dom_renderer.js), whose components run on Isomer's DOM core
(runtime/dom_core.js: React's model, elements, function components, `memo`
and a reconciler, without React).

**A patch op to changed nodes.** `applyPatch` decodes each op's `Node` into
a plain object (`{k, v, ch, …}`: a colour an array of four numbers, the
params an object, the padding an array) and splices it in copy-on-write:
every ancestor on the op's path is copied (`{...node}` and its
`ch.slice()`), so unchanged subtrees keep their objects. An attributes-only
op always made a new node, and so a new path, even when its attributes were
the ones already shown.

**What renders for one attribute deep in the tree.** All of it. `render`
walked the whole retained tree at once: `renderNode` for every node, each
building a new style object (`baseStyle`, then copied again by each modifier
`interactive` adds to it), its props, new closures for its handlers (a
drag's four pointer handlers, a tap's click), a key string and an element.
Only a `List` row sat behind a memo (`ListCell`), skipped when its node
object was unchanged. Then the DOM core reconciled the whole element tree:
for every element it compared every prop and every style property with the
last ones (`applyProps`), swapped every handler, matched the children by
key through a `Map` and checked their order through a `Set` (`place`). What
reached the DOM was only what differed, so the browser's own work followed
the change: no ancestor's inline style was written, nothing was laid out
for an offset or a scale (a `transform`) or an opacity, and a node's
children were already keyed by their identity (`k<key>|<kind>`, else their
place). The script's work followed the tree: every frame of the drag repro
rendered and diffed all of its 228 nodes for the handful of values that
changed (about five ops a patch).

**When it lands.** `render` scheduled its commit as React does, in a task
after the animation frame that made the patch (a `MessageChannel`
message), unless inside a tap's event.

**What a node costs.** Decoding: an object, an array per colour, an object
for its params. Rendering, every node every frame: a style object of ten to
twenty properties (copied again by each modifier that adds to it), a props
object, an element, its children's array, a key string, a closure per
handler. Reconciling: its props compared one by one, an array of its
children (`normalize`), a `Map` of the old ones and a `Set` for their order.

Two smaller things: the core's change sends a view's `.opacity` as its
box's `opacity`, which the renderer already set as CSS `opacity` (so the web
fades a view as one group since that change; before it, the opacity was in
every leaf's colours); and `.rotationEffect` (the `rotation` param) wasn't
drawn on the web at all.

## Web now

- **An op touches its node alone.** `applyPatch` compares an attributes
  op's attributes with its node's. Equal: nothing is done, and no path is
  copied. Only the visual transforms and the opacity changed: they are
  written into the retained node in place and onto its element's style by
  the renderer (`layers`), so the tree keeps its root and `render`, given
  the same tree on the same page, renders nothing: no element, no diff, no
  layout. The element is the one the node's box or stack rendered to (a ref
  keeps it), when its transform and opacity are exactly the node's (not the
  root's wrapper, nor a `.position`ed view, whose transform also centres
  it); otherwise, and while a commit is still to come, the op goes the
  long way below. A drag frame of the repro is about five such writes.
- **Anything else: the node and its path.** Each child renders behind a
  memo (`NodeView`), keyed by its node object and by what the walk carries
  down to it (the list style, the sidebar, the frame around it, its depth,
  the page's size and appearance), so an op renders the changed node (and
  its new subtree, if it has one) and its ancestors' own elements, never an
  unchanged sibling's subtree. The ancestors render again because a parent
  reads its children's frames, grow flags and params for its own flex
  rules; their unchanged styles aren't written. Two places keep the walk's
  order and render their children at once: the two levels under a tab view
  whose pill waits for its navigation stack, and a desktop column whose
  stack is found by the order of the walk.
- **In the compositor.** The transforms are one CSS `transform`:
  `translate(offset) rotate(rotation) scale(scale)`, about the element's
  centre (transform-origin's default, SwiftUI's default anchor; the wire
  carries no other), translated last as SwiftUI and Compose's `graphicsLayer`
  do. The opacity is `opacity`. Neither lays anything out. While an element
  moves it has `will-change: transform, opacity` (dropped 200 ms after its
  last write), which keeps it on a compositor layer of its own so its
  content isn't painted again each frame. `.rotationEffect` is drawn now.
- **Opacity fades a group.** CSS `opacity` fades an element and everything
  in it as one picture; SwiftUI fades each view drawn inside (unless the app
  asks for `.compositingGroup()`), which differs only where faded content
  overlaps inside the faded view: where a faded card's text lies over the
  card's own background, SwiftUI blends the faded text with the faded
  background under it, and the web blends the card's finished picture with
  the page, so the text there is a little paler. Android's host matches SwiftUI with
  `ModulateAlpha`; CSS has nothing like it, and fading each descendant
  instead would write every element under the view each frame, a cost
  proportional to the subtree, not the change. The web keeps the group.
- **A mouse's drag doesn't select text.** A view with a drag gesture is
  `user-select: none`, as one with a long press was: a selection left by one
  drag was dragged away by the browser at the next press (HTML drag and
  drop), and that drag never reached the view.

Debugging: `window.__isoPatchStats` counts, since the page started, the
patches and how their ops applied (`same`; `layer`, written in place;
`other`, rebuilt), the nodes the renderer rendered, and the milliseconds in
the runtime's frames and in the host's part of them.

## Web measured

<!-- web-results -->
The drag repro on the web (benchmarks/README.md, "Drag"): DragCards.swift
under the DOM renderer (`-c opt`), and the same screen as a page of plain
DOM and script, no framework, written as a tuned page moves things (the
drag's values written once a frame as transforms and opacities, on elements
with `will-change`). tools/testing/drag_bench drags each in headless
Chrome 157 (a Linux arm64 container) through Chrome's input pipeline, twenty
swipes of 600 ms across 300 px, alternating, with the settling animation
after each, the CPU slowed 4x and 8x (Chrome's own throttling, for a
phone's CPU). Medians of three runs; the main thread's work is per frame
that changed the DOM (about 1,780 of them a run), from Chrome's own
counters; "frame" is the runtime's whole `isoRender` (the Swift render and
patch, and the host applying it), "host" the host's part of it (the patch
applied, the tree rendered; the DOM core's commit, a task later, before
this change, isn't in it but is in the script's time).

| Page | main thread / frame, 4x | script | style | frames over 25 ms, 8x | Isomer frame / host, 4x | nodes rendered a frame |
| --- | --- | --- | --- | --- | --- | --- |
| Isomer, main (neither change) | 13.5 ms | 10.0 ms | 0.56 ms | 38.6% | 7.8 / 1.6 ms | all 222 |
| Isomer, the core's change alone | 9.5 ms | 5.8 ms | 0.32 ms | 0.8% | 3.4 / 1.5 ms | all 228 |
| Isomer, with this host | 5.0 ms | 2.9 ms | 0.34 ms | 0.0% | 2.3 / 0.47 ms | 0 |
| plain DOM | 1.75 ms | 0.19 ms | 0.22 ms | 0.0% | | |

At 4x every page's frames came at the display's 16.7 ms (p50, p90 and p99;
one of main's three runs missed 5% of its frames); at 8x main's p90 was 33 ms and its
p99 50 ms, with long tasks, the core's change alone missed a frame in a
hundred, and this host and plain DOM none. Layout ran in one frame in three
hundred with this host (one in twenty-two before it) and never in plain
DOM's.

With this host a drag frame's patch (about five attribute ops) is applied
as style writes on five elements, and no node renders: the host's part is
under half a millisecond at 4x (about a tenth unthrottled), and what is left
between Isomer and plain DOM is the Swift side's frame (about 1.8 ms at 4x:
the drag's state change, the in-place build, the patch) and the patch's
decoding. Before it, a frame rendered and reconciled the whole tree: 1.5 ms
in the walk and about as much again in the DOM core's commit a task later,
at 4x.
<!-- /web-results -->
