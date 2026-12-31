# The iPhone Storybook on Isomer against Apple's SwiftUI

The proof's `tests/parity-ios` item builds the iPhone Storybook twice: against
Apple's SwiftUI, and against Isomer's (`examples/isomer/apple/storybook_isomer_ios_application`,
the guest's tree drawn by apple/libraries/swift_ui_tree with Apple's views). Every story's
two pictures should be the same, pixel for pixel (the owner, 2026-11-13). A story that
differs is Isomer's: a param the encoder drops, or the tree renderer ignores, or a
composite the core builds where Apple has a control.

A difference fails the proof, so no release is proposed with one, unless
[differences.txt](../../tools/proof/iphone_parity/differences.txt) knows the story: with
the most pixels that may differ, and why. The list only gets shorter. The pictures
are light, and three stories' dark too (`DARK_STORIES` in proof.py). A proof can be held to it again on Linux: unpack its `screens`, name Apple's
pictures `<story>.reference.png` beside Isomer's, and

    bazel run //tools/proof/iphone_parity -- <pictures> --list tools/proof/iphone_parity/differences.txt --log /tmp/parity.txt

At 0.51.1, 40 of 98 stories differed; after parts 1 to 3 (#182, #183), 19. Their causes, and where each stands:

| Cause | Stories | State |
| --- | --- | --- |
| Gradient stops in Isomer's RGBA table, not the system's colours | scrolling.horizontal, shapes.gradients, shapes.gradientstyles, shapes.elliptical, shapes.effects | stops carry the colour's name (`n`) |
| An app's shape drawn as a rectangle; curves as lines | shapes.basic, shapes.path, shapes.arcs, shapes.rotation | `pathExact`: the parts as added, replayed with the system's path calls |
| Font weights folded (light, heavy, black), designs and tracking ignored | text.weights, text.tracking | all nine weights, `design`, `tracking` |
| `.multilineTextAlignment` not applied to the lines | text.lines, lists.empty | `textAlign` |
| `.rotationEffect` never on the wire | animation.transforms, shapes.stroke | `rotation` param |
| A stack with no spacing given 8 | text.tracking (and more) | nil: the system's |
| `.progressViewStyle`, `.layoutPriority`, `.blur` ignored | controls.progressstyle, layout.priority, shapes.effects | applied |
| NavigationLink's chevron outside a row | navigation.links | the chevron is a row's |
| A tab's content at its top-leading corner | navigation.tabs | centred |
| Live content and the platform's own name | isomer.video, controls.progressstyle, isomer.platform | masked alike in both pictures |
| `.bold()` sent as weight 700 (iOS draws `.fontWeight(.bold)` heavier) | text.weights, text.decoration, layout.grid, scrolling.horizontal | `.bold()` its own trait (`boldTrait`), drawn with `Text.bold()` |
| Content exactly 1 px off | images.symbols, state.appstorage (controls.inline, layout.geometry and gestures.tap are equal since the identity effects went) | stays: the views are at the same place in both apps, exactly between two pixels, and the last bit of the sums decides. Not the opacity wrapper, the stacks or the page's slide; Apple's own app answers the other way with an invisible GeometryReader behind the views |
| The core's own Stepper, labelled ProgressView, DisclosureGroup, ContentUnavailableView | controls.stepper, controls.progress, lists.outline, lists.empty | tagged with their roles (`native`, parts by `part`) and drawn as the system's: the Stepper, a labelled ProgressView, ContentUnavailableView; DisclosureGroup and OutlineGroup open (in a List they are rows of their own) |
| `underline(color:)`, `strikethrough(color:)` colours dropped | text.decoration | kept (`runLines`) |
| `Text(Image(systemName:))` inline as a Unicode glyph | text.format | the run names its symbol (`runSymbols`), drawn as the system's |
| `.disabled` as opacity, not the control's own look | controls.toggle | open: the core dims a disabled subtree's colours (`env.opacity *= 0.45`) where SwiftUI dims only its controls, on every platform |
| `LazyVGrid`'s adaptive columns against the window's width | layout.lazygrid | its columns sent (`native` lazyvgrid), the system's grid on Apple |
| `adoptFixedSize` through padding; an image's corners rounded too | images.assets | the clip adopts the frame and the padding; an image inside padding keeps its corners |
| `@State` inherited by another view type at the same place | input.focus | another type at a path starts its state afresh |
| `.environment(\.colorScheme, .dark)` not reaching named colours | state.environment | host hint `scheme`, applied |
| Web view, video player and map drawn as placeholders | isomer.webview, isomer.video, isomer.map | the web view a WKWebView and the map SwiftMap's own view, as Apple's; the video's frame masked in both pictures |
| The toolbar's glass capsule about 1 pt wider | navigation.toolbar | open |

After #183's verify (19 stories), what the pictures showed and part 4's answers:

| Cause | Stories | State |
| --- | --- | --- |
| Identity `.scaleEffect(1)` / `.offset(0,0)` on every view: a half-pixel centring rounded the other way (+1 px), and a label centred over a wider line truncated (2048's "BEST" over 100 to 109 drawn "BE…": Apple's SwiftUI does the same to a Text inside those two identity effects; layout.centred holds it) | layout.lazygrid, controls.progressstyle, animation.transforms, layout.centred, controls.inline, layout.geometry, gestures.tap | applied only where the app's view has them (`fx`: "r", "s", "o") |
| No video player in the tree renderer (a placeholder outside the masked frame) | isomer.video | AVKit's, as the Isomer module's |
| Rotation rounded to two decimals of a radian | animation.transforms | full precision |
| `Color.gradient` as Isomer's guessed two stops | shapes.elliptical | the colour (`anyName`/`anyColor`), drawn as the system's own `.gradient` |
| ContentUnavailableView given an empty actions area (all 9 pt lower) | lists.empty | the initializer without actions when there are none |
| A bar item drawn as its symbol where the app has a Label | navigation.toolbar | `Label(title, systemImage:)` |
| A stroke's cap, join, dashes and `.trim` dropped | shapes.stroke | sent (`strokeStyle`) and applied |
| NavigationLink outside a row drawn as a tappable text, not a system button (glyph spacing) | navigation.links | open |
| The dark badge's border in the light scheme's secondary | state.environment | open: the `scheme` hint doesn't reach it (cause not found) |
| A CGPath ellipse replayed as curves; a rotated rounded rect as a path (antialiasing at a few pixels) | shapes.arcs, shapes.rotation | a path's ellipse stays one, and a shape's parts are added in its frame, not scaled there afterwards |
| Text on a material without its vibrancy | shapes.materials | the content is told the material behind it, as `.background(_:)` tells it |
