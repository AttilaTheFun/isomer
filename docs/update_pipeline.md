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

## Step 1 (isomer#519): reuse, and the encoder from the frame's changes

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

### What scaled with the tree still (after step 1)

- **Whole frames** (state read by the root view's own body, a root
  environment change, a presentation opened or closed): encoded by
  flattening and diffing from the root, every kept subtree replayed.
- **A kept flattening dropped above a change**: the next change whose
  nearest kept view was one of them encoded the tree whole once.
- **Self-drawing renderers** built every frame whole and laid out and drew
  the whole tree each frame.
- **The hosts** (Compose, the DOM renderer): another piece of work.

The first three are what step 2 does (below).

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

## Step 2: every frame from its changes, the arena, the self-drawing heads

### 1. Every frame from its changes (component renderers)

- **Registrations as a tree of records.** Each kept subtree's entry holds
  what its own nodes registered (handlers, appearances and disappearances,
  handler ids, live values) and the kept subtrees directly inside it. The
  tree's registrations are those of the entries held from the top, counted
  (`retain`, `release`): a subtree flattened again takes its old entry's
  place under the entry holding it, what came with it is registered, what
  left with the old one dropped, the rest untouched. Nothing above a change
  is dropped any more, and a kept subtree met again is not replayed.
- **Three kinds of pass** (`FlatTreeEncoder.lastPassKind`, and the render
  log's line):
  - *from the changes*: a frame built in place, its sites and moved nodes
    flattened where they stand. A node moved where it stands that no view
    keeps (an animated offset in the root view's own body) is flattened
    alone; the root is a unit like any view's.
  - *from the top*: a frame built whole (state read by the root view's own
    body, a scene phase, a presentation opened or closed, a resize): the
    root's own nodes flattened again, its kept subtrees taken as they are
    (by id, below), the registrations of those that came and went made and
    dropped. Also where a pass from changes gives up (a change under a
    decoration or a geometry reader, a size behaviour the nodes above read,
    a handler id collision): what it put in place is taken back first.
  - *whole*: everything flattened and registered again. Only for a tree new
    to the encoder, a driver's reveal and the drive's semantic encoder, and
    as the oracle: the renderer suite checks every other pass against a
    whole pass of the same tree (bytes, handlers, appearances,
    disappearances).
- What is inherent stays: a root body evaluated again that holds a
  thousand-row `List` rebuilds the list's node, whose rows the core reuses
  and the encoder takes by id, one by one. SwiftUI compares a re-evaluated
  `ForEach`'s identities too. A colour scheme flip re-sends the tree
  (colours are resolved as they are encoded), and a size class change
  rebuilds every view (they read it).

### 2. The encoder's retained tree as an arena

`FlatStore` (a `~Copyable` struct) owns every node of the retained tree in
contiguous storage, each addressed by a stable `Int32` id, children by
their ids. A kept subtree met again is its root's id: not copied, walked
or replayed. The diff skips an unchanged subtree by its id and reads both
trees in place (`FlatNode.sameOwnAttributes(_:_:)` on pointers into the
store: a node passed by value is a copy of each of its strings and arrays,
each retained, which made the diff 40 retains a node). A pass from changes
puts the new subtree's id in its parent's children; the subtrees replaced
are freed once the patch is written, down to the kept subtrees still held,
and their slots reused. The wire writer borrows the store. Patch ops carry
ids until they are written; the wire is unchanged. The drag bench checks
that the store holds the tree and no more after hundreds of frames.

Optimised build, encoder per drag frame (31 nodes flattened):

| | step 1 | step 2 |
|---|---|---|
| retains | 3,336 (107 a node) | 2,405 (77 a node) |
| object allocations | 279 (9 a node) | 166 (5 a node) |
| diff's retains | 228 | 203 |
| a frame of the root view's state beside a 1,000-row list: encoder retains | 28,969 | 10,535 |
| the same frame's time | 1,332 µs | 929 µs |

What remains is building the nodes (about 64 retains each: their strings,
parameter arrays, handler ids and closures), and the build's own work.

### 3. The self-drawing renderers

Measured with the same drag under a self-drawing renderer (as the SwiftGPU
heads, Android GL, the web's WebGPU, Linux and Windows, draw: the runtime
lays the tree out and draws it through its host), counting what is built,
measured, placed and drawn (debug build, a frame's median):

| per drag frame | before: cards alone | after: cards alone | before: beside 1,000 rows | after: beside 1,000 rows |
|---|---|---|---|---|
| frame | whole | in place | whole | in place |
| composites built | 2 | 1 | 2 | 1 |
| nodes measured | 489 | 56 | 12,488 | 56 |
| nodes placed | 225 | 32 | 7,225 | 33 |
| draws | 86 | 86 | 3,086 | 143 |
| Swift time, debug | 862 µs | 352 µs | 28,694 µs | 3,524 µs |
| Swift time, optimised | 135 µs | 130 µs | 7,391 µs | 1,133 µs |

A frame of the animation: the same counts (20 nodes placed), 146 µs to 90
µs alone and 7,650 µs to 1,082 µs beside the rows, optimised. What is left
beside the rows is the draw pass's walk (it registers every tap region and
appearance each frame, on screen or not) and the drawing itself; for the
cards alone, the drawing.

- **Built in place.** A self-drawing renderer's frames are built in place
  like a component renderer's. Their chrome is expanded into the tree as it
  is laid out, which a site built alone gets as any new subtree does (a
  site whose node an expansion replaced is no longer in the tree, and that
  frame is built whole). A drawn `NavigationStack` (or split view) builds
  purely while no transition is in flight, so the views holding it are no
  longer built every frame; a transition's frames are built whole.
- **Laid out where it changed.** `measure` and `place` keep their results
  on the nodes from frame to frame: a node whose subtree is as it was (its
  `contentEpoch` and in-place changes the same, the layout's inputs, the
  window and the scheme, the same) answers the same question as it did, and
  is placed by moving it with its subtree to its new place (or not at all)
  rather than placing it again. A subtree whose layout reads more than the
  tree (an image still loading, a geometry reader, a scroll's offset) is
  laid out again each frame, and so are the nodes above a scroll. The drawn
  chrome's expansion and the geometry reports' collection skip subtrees as
  they were.
- **Drawn where it can be seen.** The draw pass drops a draw wholly
  outside the window, or the scroll viewport clipping it (`_CullingHost`):
  a long list's rows off screen are no longer drawn each frame.
- **Not yet: damage.** Every backend clears and redraws the window each
  frame, so a frame still draws everything on screen. Drawing only what
  changed needs a backend that keeps its last frame (an offscreen texture
  drawn to and presented, or a preserved swap chain) and a damage region
  from the core: the union of the old and new frames of the nodes a frame
  changed, which the core knows (its sites and moved nodes, with their
  frames before and after layout). Next: the core computes that region
  (`Runtime.frameDamage`), the SwiftGPU backends that can keep their frame
  (Metal, Vulkan and D3D through an offscreen target; WebGPU by drawing to
  a texture it keeps and copying it to the canvas; GL with a preserved
  buffer) scissor to it and skip draws outside it, and the others go on
  drawing everything.
- The Apple tree head is a component renderer (it maps the patch onto
  SwiftUI views): it gets the encoder's work above, and an op reaches the
  one view of the node it names, its moves and fades that view's layer
  alone (docs/host_updates.md, "Apple now").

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
- **The encoder's retained tree first: done in step 2** (`FlatStore`,
  above). Nodes are `FlatNode` records in one array, children as arrays of
  ids per node rather than id ranges in one pool (a unit's new children are
  written in place; a pool would need compacting), read in place through
  the store. Next on it: children in one pool read as `Span<Int32>`, and the
  node's strings interned (its handler id and key are most of what a new
  node retains).
- **The patch buffer (not done).** `encodePatch` returns the bytes in one owned array
  written in place (`_TreeWire` measures, then writes into storage it
  keeps from frame to frame); the copy that remains is the transport's
  (the FFI call into Kotlin or JavaScript copies into the host's heap).
  Handing it on as a `consuming` buffer, and letting a reader take a
  `RawSpan` of it rather than a fresh `[UInt8]`, saves that copy where the
  transport can borrow (a JNI direct buffer, a wasm memory view).

### Next: ops addressed by id (a proposal)

The wire addresses a node by its position ("n.0.3.1"). The encoder works
the position out from the trail above each change (`place`), and a host
resolves it by walking down from its root. Since step 2 every node the
encoder retains has a stable id (its `FlatStore` slot), so ops could name
their node instead:

- **Wire** (tree.proto, a version both sides move to together): `Node`
  gains `uint32 id = 51` (written for every node a patch inserts);
  `PatchOp` gains `uint32 target = 7`, set instead of `path`. An `order`
  op's kept children stay indices into the target's old children. The
  first patch after a reset carries every node's id.
- **Ids on the wire are never reused while the host may hold them**: a slot
  freed and reused gets a new wire id (a generation per slot, or a counter
  the store keeps per node), and a patch lists the ids it removed
  (`repeated uint32 removed = 8`) so the host can drop them from its map.
- **Hosts** keep a map from id to their retained node (Compose's `UNode`,
  the DOM core's node): an op is one lookup, no walk; a subtree moved by a
  reorder keeps its id; and a host can apply ops to nodes deep in a long
  list without touching the path above them.
- **The encoder** stops computing positions for units (the trail is still
  needed to find the entry holding a unit), and the diff's paths (string
  building, about 5 retains a node diffed) go.

What it buys: a pass from changes over a deep tree no longer pays for the
path above each change, on either side; the cost of a frame becomes the
nodes it changed, plus a map lookup each. It is the clear next step on the
wire once the hosts' side (the other half of this work) is ready for it.
