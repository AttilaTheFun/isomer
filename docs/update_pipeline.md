# The update pipeline: what a state change costs

A frame should cost in proportion to what changed, not to the size of the
tree: a card dragged across a screen moves that card, whatever else the
screen holds, as it does under Apple's SwiftUI and under Compose. This
document says how a change travels from a `@State` write to the patch a
host applies, where its cost used to follow the tree, what changed, and
what is left.

Measured with tests/renderer/DragBench.swift (a benchmark-style check in
`//tests/renderer:mock_renderer_test`): a horizontally paged row of six
cards over a full-screen host view, each card a stack of text, an icon, a
shape background and five buttons in an app's own `ButtonStyle`, placed by
hand with `.frame`, `.scaleEffect`, `.opacity` and `.offset`, dragged with
a `.highPriorityGesture(DragGesture(…))` whose `onChanged` writes one
`@State` of the view holding the row. Each drag frame writes that state
once. The same with a 1,000-row `List` beside the cards, and with a
one-second `withAnimation` of the same value.

## Today (0.68, before this change)

### What a write invalidates

Not the root. The core already tracks dependencies at the granularity of a
composite view (a `struct: View` with a body):

- A `@State` write calls `Runtime.stateDidChange(key:)` with the state's
  key (`<view path>#<property>`), which goes into `dirtyStateKeys` and asks
  for a frame. Each composite's build records the states its body read
  (`noteStateReads`, kept in `stateReaders`): a write marks the views that
  read the state, not the view that owns it (a binding passed down marks
  the child reading it, not the parent).
- An `@Observable` model read in a body is tracked by
  `withObservationTracking` around that body (`_trackingObservation`,
  ObservationSupport.swift); a change marks that composite. An
  `ObservableObject`'s `objectWillChange` marks the views observing it.
- An animation in flight marks the value's key each frame; a transform
  that is animating (`_AnimatableBoxModifier`) is moved where it stands
  instead (`moveAnimatedBoxes`).
- A build that read runtime state it can't track (a control reading its
  binding, `@AppStorage`) is volatile: its composite is built again every
  frame.

### How a frame is built

`Runtime.renderFrame` → `buildFrameTree`:

1. `planPartialFrame` turns the dirty keys into rebuild sites: for each
   reader, the nearest composite at or above it that can be built alone
   (InPlace.swift: one that registers nothing a container above reads, and
   whose node no modifier around it changed in a way that can't be made
   again). It refuses, and the frame is built whole from the root, when the
   root's environment changed, a reader is the root's own body, a
   navigation transition runs, or the renderer draws its own chrome (the
   self-drawing GPU renderer and the headless head).
2. `buildInPlace` builds each site's body again in the context it was built
   in (its environment, style stacks, navigation). Each child the body
   produces goes through `buildCompositeReusing`: a composite whose stored
   properties equal last frame's (`reuseEqual`, by a per-type plan:
   field-wise, `==` for an `Equatable` view whose fields can't all be
   compared cheaply), under an equal environment and context, with no
   dirty state below it, hands back its previous subtree unbuilt
   (Reuse.swift). The new node replaces the old one in the retained
   `RenderNode` tree, and the nodes above it are marked changed
   (`contentEpoch`).
3. A whole frame does the same from the root: every composite is compared
   with its last value and reused or built.

### How the tree reaches the host

`ComponentSystemRenderer.render` (Compose, the DOM renderer, the Apple tree
head) → `FlatTreeEncoder.encodePatch`:

1. `flattenRoot` turns the `RenderNode` tree into `FlatNode`s, the
   encoder's retained mirror of what the host holds, from the root down.
   A kept subtree (a reused composite's node, or a site's) whose
   `contentEpoch` and live values held is replayed: its `FlatNode` and its
   registrations (handlers, appearances, probes) are taken from a cache
   rather than walked.
2. `diff` compares the new `FlatNode` tree with last frame's from the root:
   a subtree with the same cache token is skipped, every other node's own
   attributes are compared (`sameOwnAttributes`) and its children matched
   by key.
3. The ops are written as one protobuf `Patch` (shared/wire/tree.proto),
   positional paths ("n.0.3"). Every frame the renderer installed all of
   the tree's handlers and reconciled all of its appearances.

### Where cost followed the tree

Measured on the drag (debug build, per frame, the median of 20):

| | cards alone (183 nodes) | beside 1,000 rows (1,425 nodes) |
|---|---|---|
| frame | partial (the row of cards) | partial |
| card bodies evaluated | 6 | 6 |
| buttons built | 30 | 30 |
| composites built | 8 | 8 |
| nodes flattened | 183 | 185 |
| cached subtrees replayed | 0 | 1,000 (the rows) |
| nodes diffed | 183 | 185 |
| patch ops | 36 | 36 |
| patch bytes | 3,972 | 3,972 |
| Swift time (build + encode) | 3.8 ms | 6.6 ms |

The invalidation was right (one site, the view holding the drag), but
everything below it was built again, and the encoder's work grew with the
tree:

- **Reuse broke under the cards.** Three causes, each enough on its own:
  - `.opacity(_:)` was an environment value multiplied into every leaf's
    colour (`env.opacity`). A card faded as it moves is a card under a
    different environment, so `_sameForReuse` failed and it was built
    again, its buttons and its style's bodies included. SwiftUI's opacity
    is a render effect on the view, not an input of its children.
  - `HostViewPrimitive` (what a `PlatformViewRepresentable` builds: the
    full-screen surface) didn't say it builds purely, so the view holding
    it was volatile: built again every frame, never reused.
  - An app's `ButtonStyle` builds the button's label through
    `ButtonStyleConfiguration.Label`, which didn't say it builds purely
    either: every view holding a custom-styled button was volatile.
- **Finding a site's node** (`_trail(to:in:)`) searched the whole tree
  from the root, once per site and once per animated value, every frame.
- **The encoder flattened from the root** each frame: every node not in a
  kept subtree was described again, and every kept subtree replayed (its
  handlers re-registered), so a long list beside the change cost its rows
  each frame.
- **The diff walked from the root**, comparing the attributes of every
  node not in a kept subtree, and matching the children of every node on
  the way (a list's thousand).
- **Handlers and appearances** were rebuilt for the whole tree each frame.

And one correctness gap: an app's button style was compared by its type
alone, so a view reused under a style whose inputs changed (a tint) kept
its old buttons.

## The target model (SwiftUI's)

- Each body, and each `DynamicProperty` and Observation read, records what
  it read. A write marks only those views dirty.
- The next frame evaluates just the dirty bodies, at their places in the
  retained tree, in the context they were built in. Nothing above them is
  evaluated or compared.
- Where a body produces a child, the child's inputs are compared
  (field-wise, or `==` for an `Equatable` view or `.equatable()`): an
  unchanged child is kept, its body skipped, with its whole subtree.
- The encoder works from the dirty set: it emits ops only for the nodes
  whose own attributes or children changed, and never flattens or diffs
  from the root.
- Animations and gesture-driven changes take the same path: a frame of an
  animation touches only the animated attributes.

How it maps onto what exists:

- **RenderNode tree.** The retained tree is the tree last handed to the
  renderer (`Runtime.retainedTree`). A rebuilt site's node replaces the
  old one in its parent; the nodes above are untouched (their
  `contentEpoch` moves on, for the encoder's caches).
- **BuildContext.** A site keeps the context it was built in
  (`_RebuildSite`: path, environment, navigation, style stacks), so it is
  built again alone exactly as a whole build would build it there.
- **Reuse.swift.** The input comparison where a re-evaluated parent produces
  a child: `reusedSubtree` and its cache entries. Built-in views say
  whether their build is pure (`_ReusableBuild`); a volatile build blocks
  reuse of what holds it.
- **Frame effects.** Registrations a container reads after building its
  content (titles, toolbar items) are replayed when the view around them is
  reused, and compared when a site is built alone; a site whose
  registrations reach above it, not comparably, is built with the views
  around it.
- **Environment changes** invalidate what they reach: a reused subtree
  must have been built under an equal environment. That is why opacity
  can't be one: it changes every frame of a fade.
- **GeometryReader** builds its content at flatten time, for the size the
  host measured: its subtree is flattened again when the size it read
  changes (a live value, see below), and otherwise kept.
- **Self-drawing renderers** (the GPU renderer, the headless head) lay out
  and draw the retained tree themselves, with their chrome expanded into
  it; their frames are built whole by design today (see "What is left").

## What this change does

1. **Reuse holds under a drag.**
   - `.opacity(_:)` is a render effect on its node (`_AnimatableBoxModifier`
     setting `RenderNode.opacity`, which the wire already carries as a
     node's `opacity`, field 36). The views inside are not built again when
     it changes, and an animation of it moves the node alone, like an
     offset. The self-drawing renderer fades what it draws under such a
     node (`RenderPass.pushOpacity` through a `_FadingHost`), one
     primitive at a time as SwiftUI's opacity applies to each view.
   - `HostViewPrimitive`, `ButtonStyleConfiguration.Label` and
     `PrimitiveButtonStyleConfiguration.Label` build purely.
   - An app's button style is compared by value (`ButtonStyleOption`'s
     `customValue`, through `reuseEqual`), as part of what a reused
     subtree must have been built under.
   - `EquatableView` and `.equatable()` (Apple's API, a strict subset):
     the view is compared by its `==` alone, whatever its fields.
2. **A site's node is found by way of the sites above it**
   (`Runtime.trail(to:path:in:)`): the trail to the nearest site above,
   then that view's own nodes, never the views beside it (a list's rows),
   with the trails found kept for the frame's other searches. The whole
   tree is searched only where that fails.
3. **The encoder works from the frame's changes.** A frame built in place
   records what it changed (`Runtime.frameChanges`: each site put in for
   another, each animated box moved, with the trail of nodes above it).
   `encodePatch`, when it encoded the frame before (`frameSerial`) and the
   root is the same, takes each change's nearest kept subtree (its unit),
   works out where it stands in the retained `FlatNode` tree from the
   trail (`place`, the same layout `flattenNode` makes: decorations before
   and after the children), flattens just that subtree (the kept subtrees
   inside it replayed), diffs it against what was there, and writes it in.
   Handlers, appearances, handler ids and live values are kept for the
   whole tree and replaced for the units flattened; the renderer reconciles
   appearances only when they changed. Live values (a field's text, a
   scroll request, a reader's size) are checked for the whole tree each
   frame; one that changed outside the units has the subtree that read it
   flattened too (a keystroke in a field whose text only another view
   reads). Anything it can't place that way (a change under a decoration
   or a geometry reader, a change of size behaviour the nodes above read,
   a handler id collision, no kept flattening for a unit) encodes the tree
   whole, as before; `FrameStats` and the render log say which and why.
   The wire format is unchanged: the same ops, the same positional paths.
4. **Checks.** Every pass from changes in the renderer suite is compared
   with a whole pass of the same tree (`FlatTreeEncoder.verifyIncremental`,
   on for every encoder in `mock_renderer_test`): the trees' bytes and the
   handler ids must match. Every drag frame's patch, applied, must equal a
   full encode. DragBench's assertions lock the gains in (below), and its
   card checks lock in what must still rebuild.

### After

Debug build, per drag frame (median of 20):

| | cards alone (189 nodes) | beside 1,000 rows (1,431 nodes) |
|---|---|---|
| card bodies evaluated | 0 | 0 |
| buttons built | 0 | 0 |
| composites built | 1 (the row) | 1 |
| nodes flattened | 31 | 31 |
| cached subtrees replayed | 7 (the cards, the surface) | 7 |
| nodes diffed | 31 | 31 |
| patch ops | 10 | 10 |
| patch bytes | 440 | 440 |
| Swift time (build + encode) | 0.6 ms | 0.7 ms |

The animation (a frame of a one-second `withAnimation` of the drag value):
no view built, 31 nodes flattened and diffed, 12 ops, 525 bytes, with or
without the thousand rows. (The tree grew by six nodes: each card's
opacity is a node of its own now, as its offset and scale were.)

Optimised build, per drag frame (`-c opt`, the same frames):

| | before: cards alone | after: cards alone | before: beside 1,000 rows | after: beside 1,000 rows |
|---|---|---|---|---|
| Swift time (build + encode) | 478 µs | 109 µs | 1,077 µs | 149 µs |
| a frame of the animation | 579 µs | 90 µs | 1,645 µs | 106 µs |

(The optimised build's counts of bodies, nodes, ops and bytes are the debug
build's.)

DragBench asserts: no card body, no button and no row built; at most one
composite built; nodes flattened and diffed at most 6 per card + 12; ops at
most 4 per card; under 100 bytes per card; the same for the animation; and
that a card's own model, a card's own state, the button style's input and
the environment each still rebuild exactly what they reach (one card; one
card; every card; every card). A keystroke frame
(`checkTextEditFrames`) is now encoded from its changes too.

### What scales with the tree still

- **Whole frames.** A change the core can't place (state read by the root
  view's own body, a change of the root's environment, a navigation
  transition, a presentation opened or closed, the size class) builds the
  frame from the root, and the encoder flattens and diffs from the root:
  reused subtrees are replayed, but a long list's rows are each still
  visited. Next: the root as a site of its own (built alone like any other
  composite), and a whole frame recording its changes as the sites it
  rebuilt rather than "everything".
- **A kept flattening dropped above a change.** When a subtree is
  flattened again, the kept flattenings of the views above it no longer
  hold (their registrations list the old subtree's), so they are dropped;
  the next change whose nearest kept view is one of them encodes the tree
  whole once (after tapping inside a card, the next drag frame). Next:
  registrations kept as a tree of records (each kept subtree's own, plus its
  inner subtrees by reference) instead of copied up into every ancestor, so
  replacing one inner record updates every view above it for free.
- **Self-drawing renderers** build every frame whole (their chrome is
  expanded into the tree) and lay out and draw the whole tree each frame.
  Next: layout results kept per node and invalidated by the same changes,
  and the drawn chrome expanded once per node.
- **The hosts.** Compose and the DOM renderer apply the patch and
  recompose what it touches; their side is another piece of work.

### Opacity on the hosts

`.opacity(_:)` now reaches the hosts as the `opacity` of the box around the
view (a field every host already reads), rather than as the alpha of each
colour inside it. SwiftUI applies opacity to each view it reaches (two
overlapping views at half opacity show each other; `.compositingGroup()`
makes it one layer). The Apple tree head applies SwiftUI's own
`.opacity`, and the self-drawing renderer fades each primitive: both are
exact. Compose's `Modifier.alpha` and CSS `opacity` composite the subtree
as one layer, which differs where views inside it overlap. On Compose,
`Modifier.graphicsLayer(alpha = …, compositingStrategy =
CompositingStrategy.ModulateAlpha)` applies the alpha to each drawing
instead, as SwiftUI does, and skips the offscreen layer.

## Non-copyable types and a node arena

The owner asked for `~Copyable`, borrowing and spans where they measurably
cut ARC traffic or copies. What this change measured, and what follows.

### Where the retains are

The drag bench counts the Swift runtime's retains, releases and object
allocations per frame through the runtime's own instrumentation hooks
(`_swift_retain` and its siblings, found in the program's symbol table:
the test links the runtime statically).

Optimised build, per drag frame:

| | before: cards alone | after: cards alone | before: beside 1,000 rows | after: beside 1,000 rows |
|---|---|---|---|---|
| retains | 27,481 | 6,043 | 62,180 | 6,067 |
| of them the encoder's | 15,596 | 3,336 | 47,743 | 3,356 |
| releases | 34,883 | 10,227 | 74,712 | 10,259 |
| object allocations | 3,544 | 704 | 3,571 | 707 |
| of them the encoder's | 1,367 | 279 | 1,391 | 282 |

A frame of the animation beside the 1,000 rows: 114,027 retains before (a
search of the whole tree for each animated value), 5,127 after.

The encoder's retains after, by phase (cards alone): flattening the row
2,775, diffing it 228, writing the patch 39, the rest under 300.

The debug build's counts (73,000 retains a drag frame after, 65,800 of them
the encoder's, 57,800 in its diff of 31 nodes) are dominated by copies the optimiser would
remove (a `FlatNode`, some fifty fields, a dozen of them reference-counted,
copied whole at every array subscript); only the optimised counts mean
anything. There, with the work proportional to the change, what remains
is a few thousand retains a frame: about 90 per flattened node (building a
`FlatNode`: its strings, its parameter array, its handler id) and a similar
amount in the build (the row's body, the modifiers' boxes, the reuse
comparisons of six cards). That is the next thing to cut, and where an
arena pays.

### The design: a node arena

- **One store, owned.** `struct NodeStore: ~Copyable` owns the retained
  tree's nodes in contiguous storage (a few column arrays: kind, the
  attributes as a compact record, the first child and the next sibling as
  `NodeID`s, the build path's interned id), and is borrowed by every walk.
  Children are read as a `Span<NodeID>` (or by sibling links), so a walk
  touches no reference count at all.
- **Stable IDs.** `NodeID` (an `Int32` and a generation) is the node's
  identity across frames: what the dependency tracking keys on (a state's
  readers as node ids rather than path strings), what the encoder keys its
  kept flattenings on (today `ObjectIdentifier` with the node held
  strongly), and what a patch op could address (below).
- **The class graph stays at the edges.** `RenderNode` is what views and
  modifiers build today, and the self-drawing layout writes frames into
  it; a frame's build would write into the store (a builder handing out
  ids), and `RenderNode` would become a thin handle (store, id) for the
  code that reads it. Public API (views, `@Observable` models, the
  environment) is untouched.
- **The encoder's retained tree first.** The `FlatNode` tree is internal to
  the encoder, already value-typed, and the most copied: the first step
  is to store it as an arena (attributes in a `[FlatRecord]` indexed by
  `NodeID`, children as id ranges), so `place`, `diff` and the in-place
  write of a unit take borrowed spans instead of copying `FlatNode`s and
  their children arrays along the path. The wire writer already walks
  with `~Copyable` sinks and `borrowing FlatNode`.
- **The patch buffer.** `encodePatch` returns the bytes in one owned array
  written in place (`_TreeWire` measures, then writes into storage it
  keeps from frame to frame); the copy that remains is the transport's
  (the FFI call into Kotlin or JavaScript copies into the host's heap).
  Handing it on as a `consuming` buffer, and letting a reader take a
  `RawSpan` of it rather than a fresh `[UInt8]`, saves that copy where the
  transport can borrow (a JNI direct buffer, a wasm memory view).

### Next: ops addressed by id

The wire addresses a node by its position ("n.0.3.1"), which the encoder
has to work out from the trail above a change, and which a host resolves
by walking from its root. With stable ids, an op could name its node
(`id: 4711`), the host keeping a map from id to its retained node: no
positional path, no walk, and a moved subtree (a reorder) addressed the
same as before it moved. It is a wire change, so it is left for a version
both sides move to together; nothing in this change depends on it.
