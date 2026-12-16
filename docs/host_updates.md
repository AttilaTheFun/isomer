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
