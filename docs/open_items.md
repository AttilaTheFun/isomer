# Open items

What is left, to choose the next work from (kept with each release; this
reads as of 0.68). Where Isomer
is a subset of Apple's interfaces, declaration by declaration (with the
conformances, Sendable and overloads its types lack), is
[parity/missing/](parity/missing/) (SwiftUI's is
[parity/missing/SwiftUI.md](parity/missing/SwiftUI.md)); where it is a
superset (what `--check` keeps out, what it does not see, and what Isomer
adds in modules of its own) is [parity/superset.md](parity/superset.md).
This file is everything else. Check the code before relying on an item: it may be done
by the time you read it.

## Platform tiers

Linux and Windows are T3, wasm and Android T2, iOS and macOS T1 (2026-10-13).

| Tier | Platforms | Verified on a change |
|---|---|---|
| T1 | iOS, macOS | simulators, the Mac |
| T2 | wasm (web, Electron), Android | headless Chrome, the hermetic emulator |
| T3 | Linux, Windows | built and run on Shireworks' machines from the Mac: Linux in a container (`tools/linux/build.sh`) and run in a Linux VM, Windows on the Windows VM with the Swift build layer (`tools/proof/proof.py`) |

## Releases

- isomer 0.31 is a pre-release on `release-0.31` (isomer, visor_isomer,
  Shaker, the swift-foundation fork's `isomer` branch), not
  tagged; Visor's v0.31 is released. Tagging and merging to main wait for
  the maintainer's review.
- rules_swift is pinned with a `git_override` (MODULE.bazel and
  examples/MODULE.bazel): replace it with a plain `bazel_dep` at the next
  rules_swift release.
- **QuartzCore's RunLoop on wasm and Android moves into Foundation.** The
  wasm Swift SDK's Foundation, and the one Android's apps build against,
  have no RunLoop, which CAMetalDisplayLink's `add(to:forMode:)` names, so
  QuartzCore declares a minimal one there (`RunLoop.main`, `Mode.default`
  and `.common`; metal/quartz_core/RunLoopStandIn.swift). At the next SDK
  release, the same minimum goes into those Foundations and this file is
  deleted in the same change, so that no build sees a RunLoop in both (an
  ambiguous name).
- **Known issue in 0.63.1 to 0.67.1, fixed in 0.68: a threaded wasm reactor
  ran no task off the main actor.** In a reactor built for
  wasm32-unknown-wasip1-threads, a job not the main actor's (a nonisolated
  task, URLSession's requests among them) went to the threads runtime's
  default executor, a cooperative one that nothing drains in a reactor, and
  never ran. Single-threaded reactors (every plain and -i18n wasm build) were
  not affected. The test that checks it (wasm_engine_tests' threaded
  networking case, a Mac test) ran in no CI job, so the releases from 0.63.1
  (#347, which brought the threads SDK back) shipped with it failing. 0.68
  sends those jobs to the host's queue, as a single-threaded reactor's go
  (swift_ffi's executor factory); the test is now wasmkit_networking_test,
  run on every pull request, and wasm_engine_tests runs on the release job's
  Mac (tools/ci/container_build.sh mac; until 0.79 no job ran it). A
  pool of guest threads for Swift's tasks is a later step.
- **Known issue in Swift 6.4, fixed in Swift's main branch: "pattern that
  the region-based isolation checker does not understand how to check".**
  Swift 6.4.2's compiler rejects a `@MainActor` closure literal that awaits,
  passed as a `sending @escaping @isolated(any)` parameter (a `Task`-like
  API's operation, `TaskGroup.addTask`) from inside another main-actor
  closure (a `Button`'s action):

  ```swift
  func task<T>(_ body: sending @escaping @isolated(any) () async -> T) {}
  final class Service: Sendable { func value() async -> Int { 1 } }
  func button(_ action: @escaping @MainActor () -> Void) {}

  @MainActor func body(service: Service) {
      button {
          task { @MainActor in
              _ = await service.value()   // error: pattern that the region-based
          }                               // isolation checker does not understand
      }
  }
  ```

  It's the compiler's, on every platform, not the Android SDK's alone: Linux's
  stock 6.4.2 raises it, and a 6.5 development snapshot compiles the same
  source. swiftlang/swift#83642 has the same shape. Until a Swift release
  with the fix, leave the closure unmarked and call a `@MainActor` function
  from it, which compiles on 6.4.2:

  ```swift
  @MainActor func recenter(_ service: Service) async { _ = await service.value() }
  ...
  button { task { await recenter(service) } }
  ```

## Linux and Windows (T3)

- **Both are built and run on Shireworks' machines (0.38).** Linux builds in a
  Linux container leased from Shireworks (`tools/linux/build.sh`)
  and runs in a Shireworks Linux VM; Windows
  builds and runs on the Shireworks Windows VM with the Swift build layer
  (tools/ci/shireworks/windows-swift.ps1: Visual Studio's build tools, Swift,
  Python), in MSVC's environment with Git's bash and POSIX tools (the
  release proof, tools/proof/proof.py, says how): the Storybook drawn by
  each platform's renderer (Shaker's, AttilaTheFun/shaker's
  since 0.47, compiling projects there too). Visual Studio and an
  installed Swift are a stopgap until the hermetic toolchains replace them.
- **`AttributedString.runs` didn't link on Windows** (Swift 6.3.2's
  Foundation didn't export the descriptor of _FoundationCollections'
  `BigString.Index`, on ARM64 and x64 alike; not yet tried with 6.4.2), so
  there `Text(AttributedString)` shows its text unstyled
  (shared/swift_ui_core/AttributedText.swift).
- **Windows' hosts draw every frame** (the compiled app's loop and the
  wasm cell's, paced by Present; Linux's draw on demand), so an idle
  window costs about a core under a VM's software D3D (WARP).
  Work for the main queue has one turn a frame there, so each hop off the
  main actor and back takes a frame; Linux's loop wakes for it (0.89,
  linux/libraries/swift_ui/main_work.h).
- **WasmKit's WASI opens no directory on Windows**, so a guest there has
  no file system at all (no /tmp, no home); on Linux it has /tmp.
- **Linux and Windows still use the toolchain's Foundation**
  (swift-corelibs-foundation), not Isomer's: `URLSession` is in
  FoundationNetworking there (code imports it under `os(Linux) ||
  os(Windows)`), and Isomer's CoreGraphics is built over it as the part it
  lacks (`ISOMER_CORELIBS_FOUNDATION`: CGVector, CGAffineTransform, CGPath,
  CGColor; CGFloat, CGPoint, CGSize and CGRect are corelibs'). Moving them
  onto Isomer's Foundation would make every platform's Foundation one
  source.
- **The desktop wasm hosts give a guest no home** on Linux and Windows
  (their `WasmKitRuntime` gets no `homeDirectory` or `bundleIdentifier`): a
  guest's FileManager directories are not writable and `@AppStorage` does
  not persist. Their
  network transports are URLSession's (0.38, as Apple's WasmView's).

- **SF Symbols on the web's and Android's GPU renderer** are stand-in glyphs
  from the core's small table (`Image.glyph(forSystemName:)`), U+FFFD for a
  name it lacks, and a tab bar's are none: the React and Compose renderers
  draw the symbol table's paths (tools/symbols), and since 0.90 Linux and
  Windows do (`shared/symbol_outlines`, a `SymbolOutlining` host). A web page
  has the paths in its own script already, so its WebGPU host could answer
  from there instead of carrying the Swift table too.

## WasmView on Apple (T1)

- **`Map` in a reactor under WasmView is its placeholder with the GPU
  renderer** (`renderer: .gpu`): GPUTreeServicesHost would draw its tiles,
  as the Linux and Windows loaders do. The SwiftUI tree renderer shows
  SwiftMap's Apple view, in an app that links a map engine
  (`--@isomer//shared:map_engine_apple`). In a web page
  the DOM renderer's maps are the page's (map_surface.js, 0.76); a project
  drawn on WebGPU (project_renderer.js) still has the placeholder.
- **The SwiftUI tree view differs from Apple's SwiftUI** in the Storybook
  compiled against Isomer (0.38.15's proof, review-ios-storybook-isomer,
  each story beside Apple's shot of it):
  - a custom `Shape`'s path is drawn as its frame's rectangle;
  - `LazyVGrid`'s adaptive columns are too many and don't stretch to the
    width (5 fixed columns where Apple fits 4);
  - `Stepper`'s buttons are tinted, not Apple's grey ones;
  - `ProgressView` centres its label;
  - `ContentUnavailableView`'s description is smaller than Apple's.

## Android (T2)

- **WasmView on Android gives a guest no home** (it passes none), so a
  wasm feature's files and `@AppStorage` do not persist there; Apple's
  WasmView passes the app's container. The network transports are
  injected (WasmNetworkHosts.kt).
- MetalRenderer on Android works as a library but is not an endorsed app path;
  Compose is the renderer.
- **`Map` under Compose is its placeholder** (the Storybook's Map story
  shows it): only the GPU renderer draws SwiftMap's tiles on Android
  (AndroidBridge sets `Renderer.hostRendersMaps` there alone), where the web's
  React renderer composites them. Compose needs a map host view of its own.

## The web (T2)

- **A `.scaledToFill()` picture with no frame around it** takes its share of a
  stack here and on Android; SwiftUI counts all of what it covers, so what is
  beside it moves out. In Safari and Firefox what is beyond its share is cut
  (they take no `overflow: visible` on an image). And a `.scaledToFit()`
  picture above one that stretches takes the height it wants, not half.
- **A picture much larger than the screen, on Android,** is decoded at a half
  or a quarter of its pixels, to save memory. Without `.resizable()` it is then
  that much smaller than in SwiftUI.
- **A `VStack` taller than its frame for a picture of its own size,** on the web
  and Android, starts at the frame's top and runs over its bottom; SwiftUI
  centres it, over both. (For the frames in it, it is centred: their sizes are
  known before the page is laid out. A text's or a picture's is not.)
- **The web's fastbuild overflows the stack** (the Storybook's: "RangeError: Maximum call stack size exceeded", a
  WebAssembly native stack overflow, in FlatTreeEncoder's flatten); `-c
  opt` builds work and are what ships.
  The tree is shallow (the Storybook's is 14 levels); unoptimized,
  `flattenNode` (shared/renderers/TreeEncoder.swift, one ~900-line
  function) has so many wasm locals that each frame V8's baseline compiler
  gives it is large. Splitting it into smaller functions is the likely fix.
- **A `Circle()` in a frame that isn't square is drawn as an ellipse** by
  the DOM renderer (`borderRadius: 50%` on the frame); SwiftUI draws the
  largest circle that fits, centred. A circle *mask* is right
  (`maskClipPath`'s `circle()`).
- Threaded `isomer_web_app`s (a whole app built for wasm32-wasip1-threads,
  its page choosing by `canRunThreads()`), and a service worker that adds
  COOP and COEP on hosts that can't set headers (GitHub Pages).
- Browsers cannot speak gRPC: a web client goes through gRPC-Web and a
  proxy (Envoy).
- **`URLSession` on the web is the browser's `fetch`**
  (wasm/libraries/swift_ui/runtime/network.js), with fetch's limits:
  - the browser sets the headers the Fetch standard keeps for itself (`Host`,
    `Cookie`, `Origin`, `Referer`, `Content-Length` and the rest), and Chrome
    also ignores `User-Agent`, so a service that requires its own
    `User-Agent` must be reached through a server of the app's own (a page
    gives `boot()` its own `fetch`, or injects its own `isomerHTTP`);
  - a cross-origin request needs the server's CORS headers;
  - a request's body is sent in one piece, so an upload reports no
    progress (a response is read as it arrives: below);
  - no bidirectional streaming: WebSocket (`URLSessionWebSocketTask`) or
    gRPC-Web through a proxy instead.

  Responses are read as they arrive everywhere since 0.65 and 0.67
  (`bytes(for:)`, data delegates: fetch's `ReadableStream` on the web,
  URLSession in Apple's WasmView and the desktop wasm hosts, IsomerHTTP on
  Android), and downloads go to a file as they arrive on Android. Not planned: streamed
  request bodies, which fetch allows only half-duplex, in Chromium, over
  HTTP/2 or later.

## Apple's interfaces (all platforms but Apple's)

- The drawing renderer centers HStack children vertically for
  `firstTextBaseline` and `lastTextBaseline` until it has their text metrics.
  Grid rows, frames and custom alignment guides still use a centered fallback.

- **Most of each interface is not there yet**: SwiftUI 24% of Apple's
  counted declarations, Foundation 39%, CoreGraphics 31%, Metal 24%
  (docs/parity/README.md has the table; parity/missing/ the lists). The
  SwiftUI areas planned next are in parity/missing/SwiftUI.md's table.
- **Sendable is reported, not enforced.** `--check` fails on a conformance
  Apple's type lacks, but not on Sendable and the other marker protocols:
  some Isomer types are Sendable where Apple's are not (Apple marks its
  button and form styles `~Sendable`), and some of Apple's are where
  Isomer's are not (`Text`, `Image`, the shapes): parity/superset.md and
  each module's missing list name them.
- **A `CGImage` in a wasm guest drawn by Compose:** the guest's picture
  rides its tree (`imageData`), which the browser and Apple's hosts take;
  Android's component host doesn't yet. Apple's hosts don't take
  "releaseImage" (a cache of 200 pictures there).
- **Thumbnails on Windows and the web** (0.92): a picture made with
  `CGImageSourceCreateThumbnailAtIndex` is decoded whole, at its first draw,
  and drawn in the size asked for; one stored turned (EXIF) is squeezed into
  the turned size on Windows. Linux and Android decode it at its size,
  upright, on the thread that asks (`_ImageIOHost.decode`).
- **ImageIO is not a strict subset yet** (it came before the rule): it
  declares `CGImage` (CoreGraphics' on Apple), CF typealiases of Swift
  types where Apple's are classes, and public underscored host hooks.
  parity.py reports it as a known gap without failing `--check`
  (tools/parity/reasons/ImageIO.json says what the fix is).
- **Rounded clips on plain fills in MetalRenderer.** The rectangle pipeline
  cuts a child fill to a circular clip. For other ancestor clips, such as
  a wide capsule or a rounded rectangle, it observes the straight sides
  and can still paint into the corners. A fill that draws its own rounded
  outline and an image clipped by its parent use separate paths.
- **`.onAppear` and `.task` around an `if` that is a `TabView`'s own view.**
  `TabView { Group { if … } }`, with or without a `.tabItem`: in SwiftUI
  (iOS 27.2) they run with the first view and not again, and `.onDisappear`
  never does; in Isomer they go by the views, as in a `Tab { … }` in both.
- **`.keyboardType(_:)` on the drawn renderers**: Compose and the web's DOM
  renderer show the keyboard a field asks for; where Isomer draws the field
  itself (the GPU renderer, on Android and the web) its typing overlay still
  gets the default one: `beginTextInput` carries no keyboard type.
- **A compiled feature (an Apple app's Swift against Isomer's frameworks)
  is iOS 16** (AGENTS.md, "Apple apps compiled against Isomer"), by choice:
  15 would need Isomer's own `Duration`, `Clock` and `Regex` (the standard
  library's are iOS 16), and overriding the standard library is not wanted
  library. Isomer's Synchronization there is `Mutex` only, Observation lacks
  `Observations` (iOS 18 concurrency runtime), CoreTransferable is the
  built-in conformances only (no `transferRepresentation`), and Foundation
  is still Apple's.
- **A text field's `selection` where a host doesn't report it**
  (shared/swift_ui_core/TextSelection.swift): the web, Compose and the Apple
  tree view on iOS 18 and macOS 15 report the caret and show a selection the
  app sets (0.33, the examples' selection probe,
  shared/selection_probe_application); below iOS 18 (a compiled feature's
  iOS 16), and in the GPU renderer's, Linux's and Windows' fields, the
  binding still follows the end of the text.
- **QuickLook (`quickLookPreview`) is only in compiled Apple features**:
  the web and Android have no preview to present (an AgentUI attachment
  there opens its own viewer). A host-presented one on each would let the
  module join their SDKs.
- **Two of the Swift SDKs' modules aren't built with library evolution**
  (known, not asked for; docs/library_evolution.md, "The Swift SDKs'
  modules"): FoundationEssentials (Android and the web; FoundationInternationalization
  in the -i18n SDKs too) and, on Android, Dispatch (libdispatch's overlay as
  swift.org builds it). A library built resilient warns only where it
  imports one of them by name: `import Foundation` doesn't, Foundation
  being resilient. A rebuild of the SDKs with them resilient and every
  module's .swiftinterface beside it is drafted (isomer_hermetic_toolchains'
  `sdk-library-evolution` branch: `sdk-check build-dispatch` and
  `resilience`), for when a consumer needs it.
- **Attributed text on Apple platforms reads Apple's attribute scope**
  (AGENTS.md, "Apple apps compiled against Isomer"): only the system's
  named colours and text styles (at each weight, bold, italic) come
  through; another colour or a sized font is drawn as the text's own.
- **Link runs' own colours**: the Apple host draws a link run in its own
  colour when it has one (as SwiftUI does an attributed link with a
  foreground colour); whether the React and Compose hosts do is unchecked.
- **Dispatch:** on Android a library's `DispatchQueue.main.async` runs (the
  host drains libdispatch's main queue); on wasm, Isomer's Swift SDKs carry
  a Dispatch over the event loop since isomer-6.4.2.6 (0.65;
  docs/upgrading.md). docs/roadmap.md, "Dispatch, for apps as they are",
  has what's left: libdispatch on the threaded wasm target. (Combine's side of SwiftUI, `ObservableObject`,
  `@StateObject` and `onReceive`, is in since 0.42.)
- Later, not 0.31 (docs/isomer_031_plan.md): Metal backends for Android,
  Windows and Linux; wasm to native Metal on Apple platforms; SwiftUI's
  shader effects; Metal 4; a MapKit subset for `Map`; `URLSession` and
  `FileManager` over the web's own APIs; a separate `IsomerServer`; SwiftPM.

- **An iPad's inspector looks plainer than SwiftUI's.** On iPadOS 27.2 its
  column is 280 points wide and glass, tinted by what is behind it, and a
  `List` in it has translucent rows. Isomer's is 300 points of the bar's
  colour with an ordinary list (shared/swift_ui_core/Inspector.swift). Where
  it opens, closes and becomes a sheet is the same.

- **An inline `Picker` outside a `Form`.** In an iPhone's `List` it is a
  section of its own headed by its label, in a stack a wheel; Isomer shows
  its rows where it stands, without the label. A label's symbol isn't shown
  in the heading, which has it in iOS 27.2. On the web in a desktop's width
  it is as on the Mac, beside a column of radio buttons.

- **An app's own view that may be several, behind a modifier in a stack, is
  one view** (0.89; `_severalViews`, shared/swift_ui_core/AroundViews.swift).
  Where its body's type says it is several (`Text("A"); Text("B")`) each takes
  the modifier, as in SwiftUI. With a body of an `if` around several, or of
  several with a modifier of their own, it is one with them in it. In a `List`
  they are rows in every case.
- **A `ControlGroup` on a page does more than SwiftUI's** (0.89;
  shared/swift_ui_core/ControlGroup.swift). iOS 27.2 draws it as a segmented
  control of its buttons, and a toggle or a menu in it as a segment that is
  off; Isomer's turns the toggle and opens the menu (Apple's own host shows
  SwiftUI's when there is no menu in it). With `.fixedSize()` SwiftUI's
  segments are as wide as the widest, Isomer's each as wide as its content.

- **What a menu still lacks** (0.89; `Menu`, `.contextMenu`, a toolbar's):
  SwiftUI disables a toggle whose style is `.switch` in a menu; Isomer's stays
  on. On iOS 27.2 the rest is the same: a section's lines and heading (its
  footer is not shown), dividers, submenus, toggles and a picker's choices with
  a checkmark, `Text` alone dimmed, a second `Text` under the first, and a
  `ControlGroup`'s buttons side by side (shared/swift_ui_core/RowActions.swift,
  `MenuContents`). A palette of more than six goes on in a second line where
  SwiftUI's scrolls.
  A menu that is a whole window (no stack around it) is not drawn by the
  self-drawing renderers (Linux, Windows).
  A context menu's symbol with a `.tint(.green)` of its own is up to 8 of 255
  levels off SwiftUI's on iOS 27.2 (711 pixels; found by hand, no story of the
  proof's comparison shows a menu open).

## Applications

- **A WasmView guest's first requests wait for its first draw** (0.35
  candidate, 2026-10-17: acceptable for now, a possible improvement): at a cold start the blue Visor's
  iPhone app (removed 2026-11-04, visor#225; any WasmView host is the same)
  sent its sign-in about 0.4 s after the store asks for it on the simulator,
  because WasmKitRuntime holds the guest's main-actor jobs
  while a tree is undrawn (`treeUndrawn`, which keeps a chat's place while
  pages load in above it) and a guest thread's swift_ffi calls wait for the
  main thread (`onMain`), which is drawing the first screen. Options: start
  work enqueued before the first tree without waiting for its draw (but not
  later trees'), or a faster first commit.

- **Consumers on Foundation's services** (the plan's phase 12): Visor
  Isomer moved (visor_isomer db8894b). Other applications' file stores and
  host HTTP are their own to move; not checked here.
