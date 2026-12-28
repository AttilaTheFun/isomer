# The four adoption levels

Isomer is the top of a stack you can step onto at any rung. Each level
trades control for convenience; each is useful on its own.

## Level 1 — rules_swift: Swift *runs* on your platform

[rules_swift](https://github.com/bazelbuild/rules_swift)'s Swift-SDK
toolchains cross-compile plain `swift_library`/`swift_binary` targets to
wasm32 and Android (see `//tools/platforms`). No interop niceties: you call
Swift through raw JNI, wasm exports, or C functions, and marshal everything
yourself.

Use it when you're building your own abstractions or need maximum control.

## Level 2 — swift_ffi: Swift is *easy* on your platform

[swift_ffi](../swift_ffi/) generates idiomatic
bindings around annotated Swift: `@ExportedFunction`/`@ExportedInterface`
become real Kotlin objects/interfaces (JNI underneath) and TypeScript
modules (wasm underneath), with strings/structs/async/`Result` crossing the
boundary as values. You pay a bit of marshaling overhead to get interfaces
each side would have written by hand.

Use it to share business logic, or to build higher-level systems — Isomer
itself is a swift_ffi consumer (`WebHost`/`AndroidHost` +
`isoStart`/`nativeStart` are its entire FFI surface).

## Level 3 — embedded Isomer: one SwiftUI feature in your app

The platform equivalent of `UIHostingController`: drop a SwiftUI surface
into an app you already have. The Swift side decides what renders (its
`@main App`, or whatever `IsomerHostingController(rootView:)`
installs); the host owns the screen around it.

| Host | Embed with | Example |
| --- | --- | --- |
| Jetpack Compose (compiled Swift) | `Isomer(modifier)` composable | `//isomer/android/example_partial_compiled_android_application` |
| Jetpack Compose (wasm bundle) | `WasmView(provider)` composable | `//isomer/android/example_partial_wasm_android_application` |
| React | `<Isomer wasmURL renderer />` (`runtime/react_embed.js`) | `//isomer/web/example_partial_react_web_application` |
| Any web page | `mountIsomer(container, { renderer })` | `//isomer/web/example_partial_webgpu_web_application` |

```kotlin
// Android (Compose host) — the card's contents are SwiftUI:
Card { Isomer(Modifier.height(340.dp)) }
```

```js
// Web (React host):
root.render(React.createElement(Isomer, { wasmURL: "./app.wasm", renderer: "react" }));
```

Build the embeddable pieces with `isomer_android_library`
(android/module/defs.bzl) or `isomer_web_app` (tools/wasm/defs.bzl)
around a `swift_library` holding your SwiftUI code. Embedded surfaces
forward the host lifecycle to `@Environment(\.scenePhase)` but never
reconfigure the host's window/page (no title changes).

### On Android: what an embedded scene keeps

The Swift runtime starts once per process, and the app's scene lives as long
as the process: its root, with every `@State`, `@Observable` model and
navigation path in it. Under `Isomer()`, the scene's Compose state lives
beside it: every `rememberSaveable` under the composable, which covers scroll
positions, lazy lists and fields. It's kept when the composition showing the
scene goes, and restored when the next one shows it. It's forgotten when the
hosting activity finishes for good, and it joins the host's
`savedInstanceState` where its values can be saved there. Each level of a
`NavigationStack` keeps its own.

| What happens to the host | Swift state (`@State`, models, `NavigationStack` path) | Scroll positions, text field state | App host views made with `AppHostViews.KeptAndroidView` |
| --- | --- | --- | --- |
| The view showing `Isomer()` is destroyed and made again (a tab switched with Fragment `replace`, a pager page recycled) | kept | kept | kept (the same `View`) |
| The activity is recreated (rotation, a configuration change it doesn't handle) | kept | kept | made again (a `View` holds its activity) |
| A pushed view is popped (back) | kept | kept (each level's, while a deeper one shows) | not measured |
| The app goes to the background and comes back | kept | kept | not measured |
| The activity finishes (back at the root) and is opened again | kept | started afresh | made again |
| The process ends (Android reclaims it) | lost: the app starts afresh | restored from the host's saved instance state, where it saved one (not measured) | made again |

Measured with `//isomer/android/scene_keep_probe_android_application`,
whose host switches a SwiftUI tab with Fragment `replace`; its activity count
after ten recreations is the baseline's. A host built as in "Tabs or pages with
Fragments" (below) gets the table's behaviour. A pop keeps a level's scroll
positions and fields since a navigation stack keeps each level's saved state
while a deeper one shows (`rememberSaveable`, `rememberLazyListState` and
`rememberScrollState` included); a pop forgets the levels below the one it
shows, so a later push to that depth starts fresh.

What a host does about it:
- **Nothing, for Swift state:** a rebuilt page shows the same scene, where it
  was. Don't install a new root per page: that is what would start it over.
- **One `Isomer()` at a time** shows the default scene; two on screen at once
  share its saved state. Two places that each need their own (two tabs, a
  pager's pages) show scenes by key (below).
- **A host view with state of its own** (a map, a player): make its Android
  `View` with `AppHostViews.KeptAndroidView(key = edit, …)` in its factory. A
  `SurfaceView`'s surface is still destroyed and made again as it leaves the
  window and comes back, as Android does: a GL view binds its new surface. On
  an activity's recreation the `View` is made again, so keep what must
  survive that (a camera) in a model of the app's.
- **A theme change can recreate the activity, even one that handles
  `uiMode`.** Switching dark mode can change more of the configuration with
  it: the screen size and layout (the system bars' insets change with the
  theme, so the usable height moves) and the app's asset paths (a theme
  overlay). An activity that declares only `android:configChanges="uiMode"`
  is then recreated anyway, once or more per switch, and its host views are
  made again. (Seen on Android 13 with the Scene Keep Probe: a switch
  changed `uiMode`, then the screen size, then the asset paths, with up to
  three recreations.) The trade-off:
  - Declare `uiMode|screenSize|smallestScreenSize|screenLayout` to handle
    the size changes too. The activity is then not recreated for them, and
    its views must follow the new size themselves (`Isomer()` does: it reads
    the configuration and resizes the scene).
  - An asset-paths change can't be declared: Android recreates the activity
    for it whatever the manifest says. A host view that must survive
    anything keeps what matters in a model of the app's, as above.
  - SwiftUI's `colorScheme` follows the theme either way (#447), and the
    scene's Swift state is kept.

`@Environment(\.scenePhase)` follows the host's lifecycle (`Isomer()`
observes its `LifecycleOwner`): `.active` when resumed, `.inactive` when
paused, `.background` when stopped. A scene in the background keeps running:
its tasks, timers and network requests go on while the process lives, as on
iOS until the system suspends the app. Pause what shouldn't run unseen
(polling, animations, location updates) on `.background`.


### On Android: scenes by key

A host that shows the app in more than one place, each with state of its
own (a tab per feature, a pager of the same screen), shows a scene by key
in each:

```kotlin
val scene = rememberIsomerScene("profile")
Isomer(scene = scene, modifier = Modifier.fillMaxSize())
```

- **What it shows:** the app's window group with that id, else its first
  (the same app again):

  ```swift
  @main
  struct MyApp: App {
      var body: some Scene {
          WindowGroup { Home() }
          WindowGroup(id: "profile") { Profile() }
      }
  }
  ```

- **Its own root:** its `@State`, navigation, scroll positions and fields are
  its own, apart from the default scene's and every other scene's. Models
  the app shares (an `@Observable` held by the app, a store) are shared, as
  across an iPad app's windows.
- **How long it lives:** until `IsomerScenes.forget(key)`. It is kept while
  the view showing it comes and goes and across activity recreations, as the
  default scene is, and isn't forgotten when an activity finishes: forget a
  scene when the place that showed it is gone for good, and shown again it
  starts anew. More than eight alive at once is logged, once each.
- **Its phase:** `.active` while shown in a resumed activity, `.inactive`
  while that activity is paused, `.background` while not shown or the
  activity is stopped. Its tasks keep running in the background.
- **Back** goes to its navigation first; what it doesn't take goes on to
  the host's own back handling.
- **App host views** are made and kept as under `Isomer()`; their events
  reach the scene's root by their ids.
- **Its size** is the composable's own, not the window's.

The default `Isomer()` is unchanged, and may be shown beside scenes by key.
`//examples/android/scene_keep_probe_android_application`'s tabs A and B
show two.

### On Android: tabs or pages with Fragments, the recommended pattern

An app whose own navigation (a bottom bar, tabs, a pager) shows SwiftUI on
one of its pages, as `//isomer/android/scene_keep_probe_android_application`
does:

```kotlin
class MainActivity : FragmentActivity() {       // or AppCompatActivity
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Once, before the first Isomer(): the runtime's hosts. Register app
        // host views (AppHostViews.factories) and install services here too.
        IsomerRuntime.prepare(this)
        AppHostViews.factories["map"] = { node, modifier, edit ->
            // A host view with state of its own: kept across the page's
            // view being made again (AppHostViews.KeptAndroidView).
            AppHostViews.KeptAndroidView(edit, modifier, factory = { context -> MyMapView(context) })
        }
        setContentView(R.layout.main)            // a container with a fixed id
        if (savedInstanceState == null) show(SwiftUITab())
    }

    fun show(page: Fragment) {
        supportFragmentManager.beginTransaction().replace(R.id.content, page).commit()
    }
}

// The SwiftUI page: a ComposeView with Isomer() in it, nothing else.
class SwiftUITab : Fragment() {
    override fun onCreateView(inflater: LayoutInflater, container: ViewGroup?, savedInstanceState: Bundle?): View =
        ComposeView(requireContext()).apply { setContent { Isomer() } }
}
```

The SwiftUI the page shows is the app's scene: its `@main App`'s
`WindowGroup` content. It is made once per process and kept while the page
comes and goes.

**Back and the background.** A system back goes to SwiftUI first: it pops the
navigation stack or dismisses a sheet. A back SwiftUI doesn't take goes on to
the host's own back handling, its `OnBackPressedDispatcher`'s other callbacks
(a fragment's pop, a pushed screen's), and with none the activity's own. An
app that wants something else passes `Isomer(onBackUnhandled = { … })`, which
runs in its place. `Isomer()` draws the theme's background behind the tree;
`Isomer(background = Color.Transparent)` shows what the host draws behind its
screens instead (a colour or image its pages share). `Isomer(scene, …)` takes
both too.

**The host's fonts.** `Font.custom` finds the faces in the APK's
`assets/fonts/` (`isomer_android_app(fonts = …)`) and, by resource name, in
`res/font/` (`Font.custom("Karla-Regular", size: 17)` as `R.font.karla_regular`,
API 26 and later). A host with its own naming sets
`HostServices.fontResolver = { name -> /* a Typeface, or null */ }` before the
first `Isomer()`; it is asked first, by the name the Swift gives (a PostScript
name, as on Apple's platforms).

Don't:
- **Make a root per page.** Don't install a new root view in the page's
  `onCreateView` or `onResume` (a hosting controller made per Fragment, or a
  root installed again). Each one starts the scene over: every `@State`, the
  navigation stack and the scroll positions. Choose the root once, in Swift,
  as the app starts.
- **Use `IsomerView` (or `IsomerFragment`) for a page that comes and goes.**
  It draws through a GL surface of its own, which the table above wasn't
  measured with, and its scheme doesn't follow the system by itself (an
  activity handling `uiMode` calls `IsomerRuntime.setColorScheme`). Use a
  `ComposeView` with `Isomer()`. (Surface host views under it, N22, show
  as under `Isomer()` since 0.68, #461.)
- **Give the container a new id each time the activity is made**
  (`View.generateViewId()` in `onCreate`). After a rotation Android restores
  the Fragment into the container it had, and finds nothing.
- **Show two `Isomer()`s at once.** There is one scene, shown in one place at a
  time.
- **Start or stop the runtime yourself.** `Isomer()` starts it the first time,
  and `IsomerRuntime.prepare` is safe to call again.

## Level 4 — Isomer app: your whole app is SwiftUI

Port of the SwiftUI `App` protocol: write `@main struct MyApp: App` once and
the platform entry points are *generated* —
`isomer_android_app` emits the `MainActivity` + `AndroidManifest`,
`isomer_web_app` wraps a one-page `index.html`. Platform APIs map to
their SwiftUI analogs:

| Platform event | SwiftUI surface |
| --- | --- |
| Activity onResume/onPause/onStop, page visibility | `@Environment(\.scenePhase)` + `.onChange` |
| `VIEW` intent data (`url_scheme = "iso"`), launch URL, `iso:openurl` event | `.onOpenURL { url in }` |
| Window/document/task title | `WindowGroup("Title") { … }` |
| System back (Android) | navigation pop / sheet dismissal |

With `prerender = True` the page also has the app's first screen in it as
HTML, for the DOM renderer: written while the site is built, by running the
app itself (tools/wasm/prerender), light and dark, at every width of the
window: a length the app worked out from a `GeometryReader` follows the window
in the page as it does in the app, so nothing moves as the app takes over. It
is what a visitor sees and what a search engine reads until the app has drawn
its own, having been told the page's address (`.onOpenURL`). The app is
started for it with no network and nothing stored, so a first screen that
waits for either is written as it looks while waiting; a `MetalView` is a
blank canvas, until its first frame (put a picture of that frame behind it, as
Isomer's own home page does). It runs by the building machine's clock: a first
screen that shows a date or "5 minutes ago" keeps the build's until the app
has drawn its own, and is built differently each time. Its links work, and its
buttons don't until the app has taken over: what a visitor needs at once, a menu
say, is better a `Link` to a page of its own. It has the bundle's
name and version that `boot()` is given, where the page writes them as plain
strings. An address with a fragment opens the app without it.
A page whose `<base>` is another folder starts the app by an `import` at the
top of its script (`import { boot } from "./runtime/boot.js";`): Safari looks
for a relative `import("./runtime/boot.js")` beside the page instead (WebKit
bug 201692), the app never starts there, and the build refuses the page. Where
the import has to wait, give it the whole address:
`import(new URL("./runtime/boot.js", document.baseURI).href)`.

Platform-specific behaviors keep a SwiftUI shape — modifiers that no-op
everywhere else, riding a generic `platformCommand(key, value)` host
channel:

```swift
content
    .androidStatusBarStyle(dark: true)
    .androidKeepScreenOn()
    .webDocumentTitle("Dashboard — Acme")
    .platformCommand("myCustomKey", "value", on: .android)  // escape hatch
```

The full example (`example_full_*_application` per platform: compose/opengl
on Android, dom/webgpu on web and Electron, native on Apple) is a Level 4 app; both renderers of each platform (Material 3
Compose / DOM component systems, MetalRenderer-drawn OpenGL / WebGPU,
docs/renderer_layers.md) run the same `@main App`.
