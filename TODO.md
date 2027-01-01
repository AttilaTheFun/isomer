# TODO

Open items that are not yet tracked in code or docs.

## What a downstream app asked for (2026-12-15, on 0.68.1): still open

Done in 0.69's PRs: the Android embedding (no activity kept, back to the
host, the background, the host's fonts), the bar (principal views, the
stack's params, `toolbarBackground`), the layout (`multilineTextAlignment`,
filling images, `ignoresSafeArea`, overflow, a GeometryReader's placement)
and the docs (a root's lines, the one patch, the graph). Open:

- **Names the `Isomer` module exports** (`Map`, swift_ffi's `Lazy`) shadow an
  app's own. Isomer's `Map` isn't MapKit's API, so it can't move under a
  `MapKit` module (the strict-subset rule); a module of its own the umbrella
  doesn't export, and swift_ffi's runtime types off its top level, both
  break apps that use them. To decide.
- **`Data` across swift_ffi**, a byte type in every generator (C, C++, JNI,
  Kotlin, TypeScript). A response body is no longer cast element by element
  since 0.65 (#387): a trace from 0.68.1 of where the main thread's time goes
  would show whether something else is.
- **A build-time check of an embedding app's manifest**: an app taking
  CoreLocation through `isomer_android_library` declares the location
  permissions itself (a library's don't reach the binary in Bazel's merge),
  and says so with `location = True` (0.72); nothing checks that its
  manifest does.
- **Isomer's SwiftUI for third-party libraries on Linux and Windows**, as on
  Android since 0.71 and the web since 0.72 (docs/hermetic_toolchains.md,
  "Isomer's frameworks without a dependency"): they need a target Swift
  toolchain apart from the host's (that one builds the build's own tools
  too).
- **Metal and QuartzCore among the implicit frameworks**, the Apple
  frameworks of Isomer's that a library still names (`@isomer//metal/metal`,
  `@isomer//metal/quartz_core`) on Android and the web: the rest are
  supplied since 0.72 (docs/hermetic_toolchains.md, "Isomer's frameworks
  without a dependency").
- **Won't do: the Isomer module among the implicit frameworks**
  (docs/hermetic_toolchains.md, "The Isomer module isn't implicit").
  Decided 2026-12-18: a library that uses Isomer's own API may name
  `@isomer//:isomer`; the goal is no dependencies for Apple's frameworks.
- **Upstream the toolchain's `implicit_deps`** (rules_swift, the registry's
  4.4.0.isomer.4 patch: `swift_toolchain`, `swift.android_sdk` and, from
  0.72, `swift.wasm_sdk`; bazelbuild/rules_swift#2081 has the first two and
  needs the third), and drop the patch once a release has it.

## Move isomer to the Isomer Swift organization (after the next release)

GitHub's hosted-runner limits are per account (20 jobs at once on the free
plan, 5 of them macOS): in an organization of its own, isomer's tests stop
sharing a pool with visor's and agent_ui's. Moved between releases:

- Transfer the repository to the organization (GitHub redirects the old
  URL, archives included, while nothing new takes `AttilaTheFun/isomer`).
- No self-hosted runners to register again: CI runs on GitHub's own
  runners alone since 2026-11-15. The `release` environment and its
  secrets (the signing keys) move with the repository; check them there.
- Install the agents' GitHub App on the organization; check that the code
  owner can still approve and that Container Helper's merges still work.
- Move what isn't the repository's own: account-level secrets and
  variables, if any are left.
- The new URL where the old one is written:
  - bazel_registry's isomer entries (new ones; old ones redirect);
  - README, AGENTS.md, docs, Shaker's links;
  - the Pages site's address (`attilathefun.github.io/isomer` → the
    organization's), and the links to it;
  - consumers' MODULE.bazel comments and docs (Visor, Reviews).
- Tell Visor, Reviews, Shireworks and Upstream.

## The CI proof: what's left

The Build workflow's proof jobs picture the Storybook on every tier-1
platform when run by hand (release, or proof alone), each picture compared with
the previous release's (AGENTS.md). Since 0.47 the Storybook alone:
Shaker's proof is AttilaTheFun/shaker's.

- **Reviews' Publish waits for the proof** of the release's commit (a
  change in Reviews).
- **The full set's live stories:** the spinners, the map's tiles and the
  video's frame and buffering bar are painted grey as they are taken
  (tools/proof/masks.txt, proof.py's `mask`, since 0.50: CI compared with
  proof_ignore.txt's regions until 0.48 moved the comparison to Reviews,
  which compares every pixel); `isomer.webview` shows its own page (#80).
  Still to hold still at the source, so that nothing is masked:
  `images.async` (a remote image). The map draws no tiles under the proof
  (ISO_MAP_TILES=none) and `isomer.video` plays the Storybook's own clip:
  their masks go once a proof shows them still from run to run. After each release, compare its proof
  with the release before AND a second run of the same commit: whatever
  moves without the app changing gets fixed before the next.
- **Actions write for the Claude app**, so agents can start a full proof or
  rerun a failed job.

## Slots and app distribution (2026-11-03, done but for these)

The proof's Mac part runs on a `mac` slot of Shireworks' primary macOS VM
(#64) and its iPhone part in a simulator inside that VM (#65); the
Storybook is in Applications, as an Alpha, when a release is proposed (#59, #60, #62).
Left:

- **Production promoted, not rebuilt**: done (2026-12-25): one build a
  platform, signed once, which publishing the draft makes Production.
- **Android on a slot**: done (2026-11-20): the proof's Android part leases
  Waydroid in a container (`android --config=waydroid`), not the Mac's
  emulator, and on GitHub's runner it runs under Waydroid too (below).

## The platforms' tests in containers (2026-11-04): what's left

Every platform's Storybook is now tested where it runs (AGENTS.md,
"Platform tiers"): the web, Linux and the GL checks in CI's build container,
Windows built on Linux and run under arm64 Wine, Android on Cuttlefish in a
container with its own KVM, the iPhone and the Mac on slots. Left:

- **The proof's Linux and Windows parts** still lease whole VMs. Linux's
  could move to the container's Xvfb (its pictures then lose GNOME's title
  bar, a one-time change); Windows' pixels stay Windows' (a Windows slot of
  a Windows primary, Shireworks' backlog for the Mac Studio). The proof's
  Android part, where it leases, is Waydroid in a container since
  2026-11-20 (below).
- **Android in a container: Waydroid's boots, Cuttlefish's didn't.**
  Shireworks' `android --config=waydroid` (Android 13, LineageOS 20, arm64,
  1080x2400 at 420 dpi, its status bar held still) is ready in under a
  minute, and tools/proof/proof.py leases it (2026-11-20: the Storybook's
  test stories and its whole proof on it, every picture within 1% of the
  x86_64 emulator's, the GPU renderer drawn on ANGLE over SwiftShader).
  An arm64 APK only; Waydroid's images are API 30 and 33, so sdk_smoke's API
  23 and 28 cells also run by those Androids' own runtimes, in a chroot
  (`sdk_smoke run-old-android`), which neither installs nor launches them.
  GitHub's runner runs it too since 2026-11-20 (tools/ci/hosted_waydroid.sh:
  binder from the runner's kernel, Android 13 x86_64; the `android` job and
  the proof's Android pictures). Before it, CI tested
  a private copy's Android on an emulator leased from Shireworks (the Mac's
  own hypervisor); since 2026-11-15 CI tests on GitHub's Ubuntu KVM alone.
  Cuttlefish in a container with its own KVM (tools/ci/android_device.sh, in git's history)
  boots far into the system server, which then restarts each time
  WebView's zygote times out starting. Not nesting: Virtualization's vCPU
  threads aren't real-time, and macOS's timer leeway makes every timed wait
  in a guest oversleep by about half (Shireworks' maintainers measured it;
  no Virtualization setting changes it; a report to Apple is filed).
  Android's timeouts scaled by 20 and the container's CPUs kept from idling
  got the system server from 75 to 18 minutes into a boot. On a Linux host
  with KVM the container is the fast path.
- **Waydroid's pins** (tools/ci/hosted_waydroid.sh's head): its repository's
  key by fingerprint, its packages by version (waydroid 1.6.3,
  python3-gbinder 1.3.1, libgbinder 1.1.45, libglibutil 1.0.80), and its
  images by file name and SHA-256 (LineageOS 20 x86_64: system VANILLA
  2026-09-27, vendor MAINLINE 2026-10-22). Moving the images changes every
  Android proof picture: move them in a change of their own, say so in the
  release's notes, and expect Reviews to show every Android item changed.
  The script's comment says where the newer entries are.
- **Remove proof.py's demo-mode sequence** (its android(), after the switch
  to gesture navigation) once Shireworks' android-start switches a Waydroid
  lease to gesture navigation and holds its status bar itself (promised
  with its image's rebuild). Until then the switch restarts SystemUI and
  proof.py sends the whole sequence again. Its screenshots stay Shireworks'
  own (`screenshot`): `adb exec-out` through Shireworks' API is text until
  it has a base64 output.
- **Swift ports of the hosted phones** (the owner's tooling rule of
  2026-11-18, the Isomer session's): tools/ci/hosted_waydroid.sh and
  tools/ci/hosted_android_emulator.sh as Swift executables in this
  repository's workspace, run through Bazel, with their callers
  (hosted_android_test.sh, hosted_headful_test.sh, proof.sh) after them.
- **The Windows cross toolchain upstream**: bazelbuild/rules_swift#1988
  (`swift.windows_sdk`, draft); tools/windows gives way to it once released.
- **The build image**: container_build.sh installs Xvfb, Mesa's drivers and
  Chrome's libraries into Visor's agent image at each run; Wine 10 needs
  Ubuntu 26.04, so Windows runs in a container of its own. An image of
  Isomer's (or these in Visor's) would save both.

## Driving and remote sessions: what's left

docs/drive.md and docs/remote_sessions.md say what there is,
docs/drive_plan.md the order. Open:

- **Headful iOS and the Mac** (the plan's step 3): apps on Apple's SwiftUI
  are driven by drive/apple's in-process accessibility driver (0.48, step
  5); the Isomer-compiled build dialling out and a hosted XCTest transport
  are still open.
- **Headful Windows' pictures**: windows_launcher.sh answers a test's
  pictures with none (Linux's renderer writes its frame since 0.48).
- **TLS on Windows**: swift-nio-ssl has no Windows yet (its #567), so
  IsomerRemote (gRPC) and `exec:`/`unix:` are left out there; a Windows app
  dials out and a Windows test drives over plain WebSockets.
- **`isomer_test`** (step 4): one test source against Isomer's frameworks on
  Linux and Apple's in an XCTest bundle.
- **The DOM renderer** (owner, 2026-11-08): React itself is gone since 0.49
  (runtime/dom_core.js runs the renderer's components, the DOM held to
  React's on every story), and it is named the DOM renderer since 0.51
  (`react` still binds it). Still to do:
  - apply the tree's patches to the DOM directly, not a virtual tree
    rebuilt and diffed each frame, held to the Storybook's pictures and DOM
    (renderer_compare.sh with BASELINE) and timed on a long list and on
    Visor's transcript.
- **Shaker over sessions** (owner, 2026-11-08): the hot reloader a
  head paired with a headless app, a rebuild swapping the app; Shakers
  peer to peer (headless wasm in a browser one Shaker proxies, drawn by
  another).
- **Android's thin client in CI.** It was checked by hand on an emulator
  (drawn, tapped, typed into). The `android` job could run it: the app built
  headless for the runner, the x86_64 APK, `adb reverse` to its port.
- **TLS for WebSockets.** gRPC serves TLS (`grpcs`, IsomerGRPCServer's
  `tls`); the WebSocket listener is plaintext, for a local network or behind
  a proxy that terminates TLS.
- **The client's measurements.** Text is measured on the server as the
  headless host measures it; a client could send its fonts' metrics in
  `start` (a table per size and weight) for what the app computes from them.
- **Reconnecting.** A dropped connection ends its session (the app's run);
  resuming one (the app kept for a while, the client given the whole tree
  again) is open, as are recording a session and replaying it.

## iPhone parity with Apple's SwiftUI (owner, 2026-11-13)

The same Storybook source, compiled against Isomer's SwiftUI and drawn by
Apple's tree renderer (apple/libraries/swift_ui_tree), should match the
build against Apple's SwiftUI pixel for pixel (the proof's
`tests/parity-ios`). 40 of 98 stories differed at 0.51.1, 9 at 0.52.1;
docs/parity/apple_tree.md has every cause and fix. Left:

- lists.empty: the system's ContentUnavailableView drawn right but 9 pt
  lower; likely the second one below it (with an action, off screen) is
  18 pt shorter than Apple's.
- lists.outline: DisclosureGroup and OutlineGroup in a List are rows of
  their own (separators, the trailing chevron) in Apple's; the core draws
  its composite in one row.
- controls.toggle: `.disabled` dims a subtree's colours in the core
  (`env.opacity *= 0.45`), where SwiftUI dims only its controls: a change
  of every platform's look.
- state.environment: a dark-scheme badge's border (`Color.secondary` under
  `.environment(\.colorScheme, .dark)`) drawn in the light scheme's
  secondary; the `scheme` hint doesn't reach it, cause not found.
- navigation.links: a NavigationLink outside a row should be drawn as a
  system button (glyph spacing).
- images.symbols, state.appstorage: 1 px offsets left after #189.
- shapes.arcs, shapes.rotation: antialiasing (a CGPath ellipse replayed as
  curves; a rotated rounded rect as a path).
- Regenerate docs/parity after 0.52's new API (tools/parity/parity.py, in a
  container).

## The `apple` CI job: its tests built in the container (owner, 2026-11-13)

The job's four parts run on GitHub's Macs at once since #185 (96 minutes on
one Mac to 71); most of what is left is Bazel building the headful tests
from cold on each Mac. CI's container should build them (rules_applecross)
and hand them on, as it does Windows' tests: about 15 minutes in all.
Apple Cross (2026-11-13): the SDK archive carries XCTest and Swift Testing,
XCTest bundles build there; Swift Testing is untried (the TestingMacros
plugin, lib_TestingInterop's weak link). First: one small Swift Testing
macOS target in a leased container, failures to Apple Cross; on the Mac
run with DYLD_FRAMEWORK_PATH and DYLD_LIBRARY_PATH at Xcode's platform
Developer folders.

## What the apps asked for (the owner's "as few platform conditionals as possible", 2026-11-13)

In 0.52: SecureStore, Commands, menuStyle, imageScale, presentationSizing,
windowResizability, the Mac's stand-ins. Owed:

- `PasteButton(payloadType:onPaste:)` (Monitor): a paste control per
  renderer (the web's clipboard read is asynchronous and asks permission);
  headless pastes a test's value.
- `Platform.idiom` and `@Environment(\.platformIdiom)` (phone, pad,
  desktop, web, tv; settable for previews and tests) (Visor).
- `.windowMinSize(width:height:)` in the Isomer module: a frame minimum on
  the Mac, the host window's on Linux and Windows, nothing elsewhere
  (Monitor).
- `HeadlessApp.setAppearance(_:)` and `setOrientation(_:)`, hosted and
  headless (Monitor).
- Foundation: `AttributedString(markdown:)` over Text's inline markdown;
  `URL.startAccessingSecurityScopedResource()`/`stop…` as no-ops (Visor).
- `ToolbarContent.hidden(_:)` (a "not yet" stub now) (Visor).
- `presentationDetents` sizing a sheet on desktop hosts (Visor).
- The Mac's stand-in for `horizontalSizeClass` (`.regular`) (Visor).
- The Isomer module re-exporting FoundationNetworking where it exists, so
  `import Isomer` gives URLSession everywhere (Applications).
- An "app became active" signal readable outside views (Applications).
- `imageScale` and `menuStyle` on the web's and Android's renderers (Apple's
  tree renderer has them).
- SecureStore: a real store on Linux (a file only the user reads) and
  Windows (DPAPI), and inside wasm features hosted by WasmView (memory
  today).
- Issues' gaps: a Menu in a ToolbarItem, and a NavigationSplitView detail
  column's toolbar items, drawn.

## WebAssembly on the platforms' own engines (owner, 2026-11-11)

Shaker's web-view engine ran 2048 on an iPhone at a mean of 3.5 ms
from event to frame against WasmKit's 11.7 (first frame 158 ms against
119): WebKit's JIT. So outside the web a reactor runs on each platform's own
JavaScript engine, and WasmKit goes:

- `WasmRuntime` is the engine, apart from any view; `WasmView` is a native
  view that embeds a wasm-drawn subtree and owns its own runtime. A whole
  wasm app (an `App` built for wasm) has one runtime, at its root.
- Engines:
  - Apple: WebKit, a web view in a ZStack behind the drawn content (on
    screen and in the app's window, so WebKit never throttles it);
  - Android: JavaScriptSandbox (androidx.javascriptengine, the system
    WebView's V8, no view), falling back to a covered WebView where the
    system WebView has no wasm in the sandbox;
  - Linux: JavaScriptCore's GLib API (WebKitGTK), in process, no view;
  - Windows: WebView2 (V8), a covered child window; JavaScriptCore bundled
    only if WebView2 benchmarks badly.
- Compiled builds keep the same two shapes (an app embedding compiled
  Isomer, or written in it), with no runtime.
- The web: a whole app drives the page (`boot`); an embedded one is a
  custom element, `<isomer-view src=… dependencies=…>`, over `mountIsomer`,
  the dependencies module building the table from the generated bindings.
- The headless side is identical on every engine: the same build and the
  same inputs give byte-identical patches. examples' //isomer/tests/wasm_engines
  compares every engine's patches; Shaker's e2e runs one script
  under both iPhone engines and compares their trees.
- Benchmarks: first frame and event to frame on each engine. On Apple also
  where the web view lives: the 1x1 view in the key window, a transparent
  click-through window above or behind the app's, a never-shown window,
  each with and without `WKPreferences.inactiveSchedulingPolicy = .none`.
  WebKit's own rule (its main, 2026-11-11): iOS counts a web view visible
  when it is in a window whose scene is in the foreground; the Mac also
  needs the window on screen and not occluded.
- The wasm unit tests run in headless Chrome in CI's container since 0.51
  (//tools/wasm/wasi_run_browser, over the web runtime's own WASI layer,
  file_system.js), the threaded SQLite check too since 0.72 (its page
  served cross-origin isolated, its threads Web Workers).
- An ad-hoc Visor built as a whole wasm app, compared with the native one
  (Applications' experiments: `adhoc-<slug>-<n>` drafts, ids under
  `com.LoganShire.Experiments.`).
- Then WasmKit leaves (its fork's Isomer-only pull requests closed by the
  Upstream session; general fixes still contributed upstream).
- **The seam** (owner, 2026-11-13): synchronous protobuf between the body
  (the app's runtime, an IsomerServer answering `handle(request) ->
  response`) and the head (what draws, its client), with no thread hop;
  the asynchronous adapters (gRPC, WebSockets: drive/) compiled in only when
  wanted, for the CLI, tests and remote headless apps. In process (compiled
  Swift, WasmKit, JavaScriptCore on Linux) a call is a function call on the
  same thread (IsomerLocalServer is that path today).
  - A web view is another process (iOS gives JIT to WebKit's WebContent
    process alone): the app can reach the page only asynchronously
    (`evaluateJavaScript`, `postMessage`), but the page can call the app
    synchronously (a synchronous XHR to a `WKURLSchemeHandler`, or
    `prompt()`). So the body drives: once a frame the guest calls
    `exchange(patches) -> events`, one round trip between the processes, no
    hop within either; the app's main thread never waits on the page (or
    they deadlock). Android's WebView (`addJavascriptInterface`) is
    synchronous from the page but answers on a binder thread (a hop to the
    UI thread); JavaScriptSandbox is asynchronous only; WebView2's
    synchronous host objects are cross-process COM onto the UI thread.
  - Inside the web view the guest has the web's own host (boot.js: text
    measured and rasterized by the page, synchronously), so layout and
    drawing never wait on the app. Images: a bundled asset by name (the head
    loads it), a remote one by URL (the head fetches it), pixels the guest
    made (`Image(data:)`, ImageIO, a CGImage) sent once as a blob keyed by its
    source, which the tree then names; the GPU renderer's rasters stay in
    the page. Platform services the page lacks (files, the keychain, the
    clipboard, networking without CORS) over the session.
  - The decider, the benchmark above, one reactor four ways on an iPhone:
    WasmKit in process; the web view with the body-driven synchronous
    exchange; the web view with asynchronous messages; `JSContext` in
    process (no JIT for an app's own JavaScriptCore on iOS; whether it runs
    wasm there without JIT, to check; the Mac's can JIT with the allow-JIT
    entitlement). First frame and event to frame.
- **Superseded (owner, 2026-11-14): WasmKit stays**, for embedded
  features (docs/modes.md). A whole app is compiled, a web view (wasm with
  the JIT behind the session protocol) or remote (compiled or wasm); an
  embedded feature is compiled or interpreted (isomer#188's side modules and
  mixed mode). The engines above remain the web-view mode's on each
  platform. The iPhone XS benchmark is in docs/modes.md. Order: side
  modules (#188's first half); Apple's head over a session; web-view mode;
  embedded interpreted mode (#188's second half); `--@isomer//:mode` and
  `isomer_application`. Web-view mode over WebKit is in (docs/modes.md,
  "Web-view mode on the iPhone and the Mac", which lists what is open:
  Android's WebView, WebView2, the platform services over the session, an
  iPhone test that taps). Asked of #188's author (its comment, 2026-11-14):
  split the PR, the crash of a second engine in a process, a native set per
  feature, his WasmKit commits rebased onto upstream main (to propose
  there), the LOCREL fix to LLVM. `--@isomer//:mode` and
  `isomer_application` are in (docs/modes.md, "The setting"); open with
  them: the remote Android shell's assets and fonts, Linux and Windows apps
  in the macro. Android's web-view mode is in (0.57: IsomerWebViewHost.kt,
  a WebView and a WebMessagePort, drawn by the Compose renderer; the
  reactor's compiled code kept through the page's Cache Storage).
- **Web-view heads next (owner, 2026-11-17: "web-view heads elsewhere")**:
  - Linux: the page in WebKitGTK (a `WebKitWebView` kept unmapped or in an
    offscreen window, its `isomer-app://` scheme served by
    `webkit_web_context_register_uri_scheme`, the session over a script
    message handler one way and `webkit_web_view_evaluate_javascript` the
    other, as WebKit's on Apple), drawn by Linux's head (the GPU renderer
    reading the session's tree, which it doesn't yet: the Linux host draws
    a guest in process today). JavaScriptCore's GLib API alone (no view)
    can't: the page measures text with a canvas and keeps its files in
    IndexedDB.
  - Windows: the page in WebView2 (a hidden child window, the site served
    by `SetVirtualHostNameToFolderMapping` at a stable https origin, the
    session over `PostWebMessageAsString` and `WebMessageReceived`), drawn
    by Windows' head (the same reading of the session's tree), and
    `isomer_application` declaring Linux and Windows apps.
  - Both: whether their engines keep the reactor's code beside a Cache
    Storage response (WebView2 is Chromium's V8, as Android's: likely);
    measured as docs/modes.md measures Android's.
- Android's web view, hardening (from #245's review): it refuses
  navigations off the site in `shouldOverrideUrlLoading`, which WebView
  doesn't call for every subframe load. Our bundled site frames nothing
  off-site, so it holds today; should a page ever iframe something
  off-site, `shouldInterceptRequest` should refuse frames' subresources that
  aren't the site's, the airtight version.
- Side modules and mixed mode (isomer#188 and #213, an outside
  contributor's; merged as #215 for 0.54, docs/side_modules.md): open, his
  WasmKit commits (AttilaTheFun/WasmKit's isomer/side-modules, a patch on
  WasmKit 0.5.0 here) proposed to swiftwasm/WasmKit; the wasm-ld LOCREL fix
  to LLVM; one mixed runtime and one feature per process until the runtime
  has a root per feature; the routed list is still the Storybook's; Android
  reactors on WasmKit's guard pages (upstream's #527) checked on an
  emulator.
- Shaker: an end-to-end test of the web-view engine; caching a
  feature's compiled module. ("BE…", 2048's BEST label truncated on the
  owner's iPhone, was the tree renderer's identity scale and offset on
  every view, gone since 0.52 (#189); the Storybook's layout.centred holds
  it.)

## wasi-threads

Back in 0.63: Isomer's Swift SDKs isomer-6.4.2.4 have a threads bundle
(`swift-6.4.2-RELEASE_wasm-threads`: Swift 6.4.2 with swiftlang/swift#92018
patched in, libc++ with threads and WebAssembly exceptions), registered
beside the wasm SDK; the threaded reactors build and their tests run again
(the examples' //isomer/tests/sqlite_wasi:sqlite_file_threads_test and
//isomer/tests/wasm_engines:wasmkit_threads_test in CI's container, the threaded
cases of wasm_engine_tests on the Mac). Left:

- ~~run a threaded reactor in a browser~~ (0.72: Web Workers over the
  shared memory, docs/web_threads.md); left there: the page's thread's
  waits (wasi-libc's futex wait spinning on a thread the host marks, an SDK
  change), threaded `isomer_web_app`s, a service worker for hosts that
  can't set COOP/COEP (GitHub Pages), and a native app's web view page
  served cross-origin isolated (its scheme handler's headers);
- a threaded reactor on Android's WasmView (`canRunThreads` unchecked there);
- swift.org's own threads SDK from Swift 6.5, the first release with #92018:
  then Isomer's bundle builds over it rather than patching 6.4.2.

## Linux and Windows on x86-64 and arm64 (owner, 2026-11-11)

Both architectures on both, as Android has both:

- Windows: x64 beside arm64. The Windows Swift SDK archive gets 6.4.2's x64
  runtime (swift.org's x64 installer); CI's container builds both; the
  tests run on GitHub's `windows-latest` (x64) and `windows-11-arm`; the
  Storybook ships both.
- Linux: x86_64 beside aarch64, cross-built in CI's arm64 container (the
  x86_64 toolchain under Rosetta, or Swift's static Linux SDK); tested on
  GitHub's `ubuntu-24.04` and `ubuntu-24.04-arm`; shipped both.

## An app's native code beside other libraries (2026-11-13)

From an app that links Isomer beside C++ and Swift libraries of its own.
Done (#196): `isomer_android_app`'s `debug_key`, `tags`, `testonly` and
compatibility attributes; Isomer's AndroidX label listed again taken once;
JNI libraries exporting only their entry points in every build (libc++
local); two Swift 6 errors (`StateObject`, `LazyState`); the Android
platforms documented. Done since: one C++ runtime, the NDK's
`libc++_shared.so` (`isomer_android_app(libcxx = "shared")`,
`--@isomer//swift_ffi/rules:libcxx=shared`; an AAR leaves it to its host
unless `--@isomer//tools/android:aar_libcxx_shared`), and
`isomer_android_aar(libcxx = ...)` in 0.54. Done in 0.56: a prebuilt
Swift library beside the app, both routes documented
(docs/prebuilt_swift_libraries.md: a shared library over the shared
platform, `isomer_android_shared_library` and `shared_platform = True`;
a static archive and `.swiftinterface` through `swift_import`), what pins
each to an Isomer version and a Swift toolchain, and the examples'
//isomer/tests/prebuilt_swift_library checking an app built each way. Open:

- **A prebuilt module's `.swiftinterface` through Bazel off Apple**:
  rules_swift 4.2.2's `swift_import(swiftinterface = ...)` compiles the
  interface (SwiftCompileModuleInterface) without the Swift SDK on its
  swift.org toolchains (no `-sdk`, none of the toolchain's copts, where the
  Android SDK's resource directory is): "no such module 'Swift'". An app on
  Android imports a prebuilt library's `.swiftmodule` until rules_swift
  gives that action the SDK (an upstream change; then a patched version in
  the registry's rules_swift), when //isomer/tests/prebuilt_swift_library's
  imports can take the interfaces.
- **Library evolution off Apple**: `--@isomer//:library_evolution` builds
  Isomer's modules resilient (docs/library_evolution.md, with the
  measurements that kept it off by default). Open: the Linux, Windows and
  headless hosts' own Bazel modules don't take it yet (the package's
  modules do, everywhere); and its frame cost was measured only on the
  Storybook on an emulator, where Swift spends about 2 ms a frame: an app
  heavier in Swift, on a phone, may show what the Storybook couldn't.
- **Foundation for every Swift target on Android without wrappers**: done
  in 0.56 by Isomer's Swift SDKs (docs/hermetic_toolchains.md): the SDK's
  Foundation is Isomer's, so a `swift_library` or a package that imports
  Foundation links Isomer's with no dependency. Open there:
  - Linux and Windows SDKs with Isomer's Foundation (their hosts and
    Foundation tests move off corelibs), then the one-line toolchains
    module (Apple's SDKs through rules_applecross beside them);
  - swift-collections' modules are in the SDK under their own names
    (DequeModule, OrderedCollections...): an app that builds
    swift-collections itself sees two (private names in the SDK, as
    swift.org's `_FoundationCollections`, are the likely answer);
  - `tools/parity` reads Foundation, CoreGraphics and Combine on wasm and
    Android from the SDK now (swift-symbolgraph-extract, as Observation's):
    a run is due to check its report against the last, generated from
    source;
  - XCTest is out of the wasm SDKs (corelibs XCTest is built on corelibs
    Foundation): SwiftPM's `--build-tests` there wants it back, built
    against Isomer's Foundation.

## Warnings as errors, Swift 6 mode, complete concurrency checking (owner, 2026-11-13)

The goal, over several releases: every Isomer target built with
`-strict-concurrency=complete`, then in Swift 6 language mode, then with
warnings as errors, as swift_ffi's packages already are. What blocks an
app first, first:

1. **What an app's own Swift 6 code meets** (0.53):
   - `Sendable` where Apple's types are and Isomer's aren't (25, docs/
     parity/missing/SwiftUI.md: `Text`, `Image`, the shapes, gradients,
     `AnyShapeStyle`, `EmptyView`, `Spacer`, `ModifiedContent`, the
     gestures' values): an app keeping one in a `Sendable` type, or
     sending one across actors, builds only with Apple's.
   - `Button`'s actions `@MainActor () -> Void`, as Apple's are (its 14
     initializers): an app handing a `@MainActor` closure to Isomer's
     nonisolated one is an error in Swift 6 mode.
   - The two errors an app met compiling Isomer's sources in Swift 6 mode
     (`StateObject`, `LazyState`; #196).
2. **A ratchet in CI**: each package target's count of diagnostics under
   complete checking (SwiftPM on Linux) can only go down.
3. **SwiftUI's 149** under complete checking (6.4, after #196), in 30
   files: non-Sendable values sent into main-actor code (Presentations 28,
   Modifiers, Focus, ForEach, TreeEncoder), the built-in styles'
   conformances to internal protocols crossing into main-actor code
   (Controls, Form, ToggleStyle, ProgressViewStyle, MenuStyle),
   non-Sendable static style options and environment defaults
   (`ButtonStyleOption.automatic`, `OpenURLAction`), main-actor
   initializers called from nonisolated ones (Label, Commands, ForEach).
   Foundation, CoreGraphics, Combine and the Isomer* targets counted too.
4. **Swift 6 mode** target by target (the smaller ones first), then the
   Bazel-only modules (the hosts, the renderers, drive/).
5. **Warnings as errors** once each is clean, as swift_ffi's packages are.

## Isomer's Swift SDKs: the checks' open items (0.58)

docs/hermetic_toolchains.md, "The SDKs' checks", has what is in place
(sdk-check in the SDKs' build, tests/sdk_consumer with tools/ci/sdk_smoke,
the candidate pre-release). Still open:

- **Every cell in CI**: plain and -i18n at API 23 and 28 build and run on
  GitHub's x86_64 KVM emulator; arm64 runs only on Apple silicon (the
  hermetic emulator with Google's API 23 image, README, "Android below API
  28", or a Shireworks `android` lease), so it isn't in CI.
- **armv7 through rules_swift**: the fixture's `//:smoke_android_armv7_so`
  fails to compile: rules_swift's Android toolchain gives Swift the NDK's
  triple, `arm-unknown-linux-android`, and the SDK's modules are
  `armv7-unknown-linux-android` ("could not find module 'Swift' for target
  'arm-unknown-linux-android'"). An upstream fix (the triple mapped to
  armv7 for Swift), for the Upstream session; isomer has never built
  armeabi-v7a ("Android below API 28": later, if an app needs it). The
  SDK's armv7 libraries are linked and checked by its own build.
- **The web in a browser**: the WASI command runs under WasmKit; running it
  in headless Chrome as well (//tools/wasm/wasi_run_browser) would cover
  the web's own WASI.
- **A stale Foundation found before the SDK's** (an output base kept from
  isomer 0.55 or earlier: README, "Upgrading isomer"). Documented, and the
  consumer's upgrade build catches the kind. A guard that names the cause
  at compile time: build the SDK's Isomer modules with
  `-user-module-version <the SDK's version>` and have IsomerSwiftUI (whose
  compiles have the package's output directory on their search path) fail
  with `#if !canImport(Foundation, _version: …) #error("…bazel clean…")`
  on Android and the web. Changes no public interface; needs an SDK
  release and isomer together.
- **rules_swift: the SDK's minimum stated, not inferred** (for the Upstream
  session to propose): rules_swift#2000 takes the lowest API among
  swift-sdk.json's target triples. A bundle could state it
  (swift-sdk.json's triples are swift.org's format; an extra
  `"minimumAndroidAPI"`-style key, or SwiftPM's own metadata if it grows
  one), and the check could also compare an android_binary's
  min_sdk_version where rules_android exposes it, failing at analysis with
  "this SDK requires Android API N; min_sdk_version is M". Today a bundle
  whose triples overstate it (isomer-6.4.2.1's) passes analysis and fails
  at link; the SDK's own build now refuses to make one.
- **Bazel 8.5.0, the floor**: the fixture runs on 8.8.1 (.bazelversion);
  the bazel8 job keeps building the Storybooks with 8.5.0.

## Android below API 28 (2026-11-06)

Done with Swift 6.4 (0.41): swift.org's 6.4 Android SDK is built at API 23
with NDK r30, so its own fallbacks are compiled in (the runtime's
`strtod_l`, swift-foundation's `getgrgid`/`getgrnam`, corelibs'
`posix_spawn`) and no shim of Isomer's is needed. An app sets
`android.ndk(api_level = 23)` and `isomer_android_app(min_sdk_version = 23)`
(README, "Android below API 28"); rules_swift#2000 (in the registry's
4.3.0.isomer.1) reads the SDK's minimum and leaves out RELR below 28.
Isomer's Kotlin calls above 23 are behind version checks (#96).
Isomer's own Swift SDKs (0.56) broke it in isomer-6.4.2.1, whose Android
libraries were compiled for 28 (`getgrgid_r`/`getgrnam_r` undefined at
minSdk 23); isomer-6.4.2.2, registered since 0.58, builds them at 23 as
swift.org's does, and its release run built and ran the consumer
(tests/sdk_consumer) at 23 on an emulator.

- Open: Shireworks' api23 emulator config doesn't boot yet (Shireworks),
  so CI tests at 28+; draft isomer#92 ran the Storybook on Android 6.0.
  The hermetic emulator boots Google's arm64 API 23 image on Apple silicon
  (`android_tools.system_image`, README, "Android below API 28"), a way to
  test there meanwhile.
- Later: 32-bit ARM (armeabi-v7a), if an app needs it.

## A MapKit module, a strict subset of Apple's

IsomerMapKit (0.69) holds Isomer's own map API (`Map(camera:annotations:
polygons:polylines:onAnnotationTap:)`, `MapCamera` as latitude, longitude,
zoom, bearing and tilt, `MapAnnotation`, `MapPolygon`, `MapPolyline` and
`MapColor`), apart from the Isomer module so it no longer shadows an app's
own types. It isn't MapKit's. The direction: a `MapKit` module of Isomer's
that is a strict subset of Apple's MapKit Swift API, as the other
Apple-named modules are, which IsomerMapKit's map becomes (drawn by SwiftMap
as now):

- `Map(position:)` (a `Binding<MapCameraPosition>`) with its `MapContent`
  builder: `Marker`, `Annotation`, `MapPolygon`, `MapPolyline`;
- `MapCameraPosition` (`.camera(_:)`, `.region(_:)`, `.automatic`) and
  `MapCamera(centerCoordinate:distance:heading:pitch:)`, over CoreLocation's
  types (`CLLocationCoordinate2D`, `CLLocationDistance`,
  `CLLocationDirection`; frameworks/core_location off Apple);
- on Apple platforms an app's `import MapKit` is Apple's; IsomerMapKit then
  stays only for what Apple's lacks, or goes.

## SwiftUI's next gaps (after 0.42's)

- `.datePickerStyle(.wheel)` has wheels on an iPhone's own SwiftUI alone;
  elsewhere it is the compact picker.
- `.datePickerStyle(.graphical)` offers a year's months as a grid off Apple's
  platforms, where iOS has wheels of months and years.
- `.datePickerStyle(.graphical)` has English names of months and days, and
  weeks from Sunday, off Apple's platforms: the web's Foundation has no
  locale data (shared/swift_ui_core/DatePickerStyle.swift).
- CGFloat and Double don't convert implicitly (SE-0307) on wasm and Android:
  //core_graphics/tests:conversion_check_wasm and _android fail with
  "standard library type 'Double' is missing or broken" under Swift 6.4.2,
  on main too, though CGFloat has `init(_: Double)` and Double
  `init(_: CGFloat)`. An app's `let width: Double = rect.width` fails
  there. CI's build doesn't include the check; it should once it passes.
- `AnyGradient.colorSpace(_:)` (needs `Gradient.ColorSpace` on gradients)
  and `GraphicsContext.Shading`'s gradients.
- The web's guest has no time zone (WebAssembly carries no tz database):
  a DatePicker there shows the user's instant in UTC. The page could pass
  its zone (`Intl.DateTimeFormat().resolvedOptions().timeZone`) and Isomer's
  Foundation resolve it, which needs FoundationInternationalization's data.
- Compose draws an elliptical gradient as its radial one (centred, to the
  far edge), as it draws every radial gradient: a brush sized to the node.

## Upstream releases, no forks

The goal: every dependency at an upstream tagged release (a BCR version, a
SwiftPM version, a swift.org toolchain), with no forks, no patches and no
git or archive overrides; the project's registry then holds only the
project's own modules. Every change we carry has an upstream PR now
(2026-11-04, drafts unless noted); each patch or fork goes when a release
has it.

- **rules_swift** (the registry's 4.4.0.isomer.4, after 4.4.0.isomer.2 and
  4.4.0.isomer.1: upstream 4.4.0,
  which has #1985, #1989, #1998, #1999, #2000, #2012 and #2032, and a patch
  per PR, from its head):
  - bazelbuild/rules_swift#1860 (open): the metadata-driven wasm SDK and its
    wasip1-threads variant;
  - #1990 (open, on #1860): a single-threaded and a threads wasm SDK side
    by side;
  - #1995 (open): Swift/C++ interop on Android;
  - #2081 (open): `implicit_deps` on `swift_toolchain` and
    `swift.android_sdk`, and the `swift.no_toolchain_implicit_deps` feature:
    Isomer's frameworks supplied by the Android toolchain; from 0.72 the
    patch has `swift.wasm_sdk` take them too, which #2081 is to gain;
  - the worker's spawn on PATH (rules_applejuice's worker needs it);
  - #2016 (open): the Android and wasm compiles' implicit Clang module
    cache goes stale when the SDK (or rules_swift) changes under an output
    base ("module '_Builtin_stddef' is defined in both"): a cache keyed by
    the SDK, or none; until then `bazel clean` once (README, "Upgrading
    isomer");
  - #1988 (draft): `swift.windows_sdk`, Windows built on Linux with the
    builder's own SDKs (Isomer's tools/windows, upstream's
    tools/windows_sdk), which tools/windows then gives way to.
  - explicit modules (`swift.emit_c_module` + `swift.use_c_modules`):
    bazelbuild/rules_swift#1909 (the non-Xcode toolchains; our Android and
    wasm findings added) and #1997 (C++ on Apple). On the non-Xcode
    toolchains (Linux, Android, wasm) no C module is precompiled and no
    system module (SwiftShims, the libc module) supplied, though implicit
    module maps are turned off ("no such module", "missing required module
    'SwiftShims'"); on Apple a C++ library's module is precompiled as C,
    and the system-module scan never reaches libc++'s `std` or CxxStdlib.
    Nothing in Isomer to change: an app that needs explicit modules waits
    for those.
- **swift-foundation** (built into Isomer's Swift SDKs since 0.56, from
  AttilaTheFun/isomer_hermetic_toolchains' `isomer-6.4.2` branch:
  swift-6.4.2-RELEASE with these patches as commits; a Swift package
  through rules_swift_package_manager from 0.40 to 0.55):
  - swiftlang/swift-foundation#2409 (merged): `createDirectory(withIntermediateDirectories:)`
    stops at "/" (WASI); patched in until a release has it;
  - CharacterSet, NSString's string API and `String(format:)` are in
    Isomer's Foundation; upstream's own CharacterSet (#2314) arrives with the
    next major release, and ours then gives way;
  - (the wasi-libc emulation defines its Swift targets' Clang importer
    needs: rules_swift_package_manager#2640 passes their cSettings, as SwiftPM
    does; no patch of swift-foundation since 0.44);
  - Isomer's own, with no upstream form: ICU linked from the Swift SDK
    (not swift-foundation-icu from source), Apple's signatures and
    swift-foundation's extra declarations made internal, `package` on the
    string helpers Isomer's Foundation uses (a copy would need its 2.8 MB Unicode
    tables and the standard library's SPI: until upstream's next major
    release brings CharacterSet, #2314, and its string API). Off Darwin its
    `.diacriticInsensitive` and `.widthInsensitive` comparison is
    `fatalError("not implemented yet")`: worth reporting upstream.
- **WasmKit**: 0.5.0, by tag, has the fork's engine work (#513, #516,
  #517, #518, #529, and #527 and #528 in place of #514 and #515). Left: the
  side-modules author's commits (AttilaTheFun/WasmKit's isomer/side-modules:
  the host-linking API and cheaper host calls), carried as
  tools/patches/wasmkit_host_linking.patch, to propose upstream; then the
  patch goes at the release that has them.
- **rules_swift_package_manager**: cgrindel/rules_swift_package_manager#2621
  (draft): Windows hosts.
- **hermetic_android_toolchains**: keith/hermetic_android_toolchains#110
  (draft): Linux hosts of any CPU. Carried as the registry's
  0.5.0.isomer.1 (bazel_registry#42) since 0.42, so consumers need no
  override; 0.5.0.isomer.2 adds the SDK repository's own helper.bzl
  (0.5.0 links rules_android's private one, which only rules_android 0.7.3
  has string_flag in, so a root on an older rules_android failed loading
  @androidsdk//:all), to propose upstream too; 0.5.0.isomer.3 (0.63) puts
  the SDK's files in @androidsdk_files, fetched only for an Android target;
  the entry goes when a release has all three.
- **rules_apple** (rules_applecross's patches): bazelbuild/rules_apple #3114
  to #3124 (drafts, tracked in apple-cross-toolchain/rules_applecross#273);
  three workarounds stay in rules_applecross until upstream fixes exist.
- **apple_support**: its patch is upstream in 2.11.0 (#669): move to 2.11.0
  and drop it.
- **The threads Swift SDK** for wasm: swiftlang/swift#92018 is merged;
  Isomer's Swift SDKs patch it into 6.4.2 (isomer-6.4.2.4's threads bundle)
  until swift.org publishes a wasip1-threads SDK (6.5).

## Swift, not Python

The tools should be Swift wherever Swift can do the job, with no Python in
the repository: executable targets (`swift_binary`, or a package's `swift
run`), CoreGraphics and ImageIO for images.

- **Run by Bazel:** done in 0.54. swift_ffi's `export_list`, tools/wasm's
  `icu_data`, `sdk_exports`, `serve` (the web apps' `bazel run`, swift_map's
  too) and `site_imports_check` (`site_imports_test`) are Swift, writing
  byte for byte what the Python wrote, and rules_python left MODULE.bazel.
  Left: the network probe's `network_check.py` (the examples' own
  rules_python).
- **Run by CI:** the proof (`tools/proof/proof.py`, which CI's
  `tools/ci/proof.sh` runs on every platform: its builds, its leases, the
  apps' launches, story switching, the hold-still status bars and the
  window crops with Pillow). Its comparing and its `proof.json` are
  Swift already (`tools/ci/proof_compare.swift`).
- **Run by hand or by agents:**
  - the headless Chrome driver (`tools/testing/cdp.py`, and swift_map's
    copy);
  - the parity reports (`tools/parity`);
  - the SwiftUI audit (`tools/swiftui_audit`, nine scripts);
  - `tools/symbols/generate.py`;
  - the version stamp (`examples/tools/stamp_storybook.py`);
  - the pixel benchmark.

## No Node

Node never runs in an Isomer app, nor (since 0.54) in its build. It is in
isomer's own tests and examples (rules_nodejs 6.7.5's hermetic Node, a dev
dependency; never npm), and it can go from there too:

- **TypeScript.** Done in 0.54: swift_ffi generates JavaScript itself, with a
  `.d.ts` for typed callers (`js_swift_wasm_library`), and no app's build
  runs `tsc`. aspect_rules_ts, aspect_rules_js, rules_nodejs and
  aspect_rules_esbuild are dev dependencies, for what follows; `tsc`
  5.8.3 still checks swift_ffi's web example, whose own sources are
  TypeScript (they check the generated declarations).
- **esbuild** bundles the Metal web tests and swift_ffi's web example, run
  through aspect_rules_esbuild's Node launcher. Serving those as plain ES
  modules, as the web runtime already is, removes it.
- **Tests run in Node:** tests/web_files (`file_system_test`, `blocks_test`),
  tests/web_network (`network_test`) and swift_ffi's web example. They could
  run in headless Chrome, the browser the code is for.
- **Dev tools in Node:** tools/testing's `cdp_shot.js`, `cdp_eval.js`,
  `run_files_check.js`, `run_network_check.js` and `network_server.js`, and
  tools/metal's `run_metal_check.js` and `validate_wgsl.js`. They would be
  Swift, with the Chrome driver (`cdp.py`, above).

With all of them gone, rules_nodejs, aspect_rules_js, aspect_rules_ts and
aspect_rules_esbuild leave MODULE.bazel. Electron's `main.js` runs in
Electron's own Node, part of the Electron app rather than the build.

## Hermetic builds (tabled)

- **Swift 6.4 everywhere (done in 0.41).** The host, wasm, Android and
  Windows toolchains moved from 6.3.2 to swift.org's 6.4.2: rules_swift
  4.2.2.isomer.3, NDK r30, swift-foundation at swift-6.4.2-RELEASE's
  commit (no fork since 0.40), compiled features' Observation from 6.4.2's
  sources, SwiftUI's macros on every platform, and Shaker's
  on-device compilers' build scripts at swift-6.4.2-RELEASE. rules_apple
  and apple_support had moved in 0.40. rules_applecross still brings
  swift.org's 6.4.0 (the Swift that built Xcode 27.0's SDKs) for the Apple
  targets alone. Left from it:
  - the wasi-threads SDK: none from 0.41 until Isomer's Swift SDKs
    isomer-6.4.2.4 (0.63), whose threads bundle patches
    swiftlang/swift#92018 into 6.4.2; the threaded reactors and their tests
    are back;
  - swift-syntax is still 603.0.2 (BCR) for swift_ffi's plugin and
    analyzer.
- **Building on a Mac without Xcode.**
  - rules_applecross stages the SDKs from the SDK archive on a Mac with no
    Xcode (its #213).
  - Bazel's XcodeLocalEnvProvider still looks up an installed Xcode
    (xcode-locator, then `xcrun --sdk … --show-sdk-path`) for every action
    that names XCODE_VERSION_OVERRIDE or APPLE_SDK_PLATFORM. Linux hosts
    skip it.
  - Bundling on a Mac runs Xcode's own tools, while the clean-room
    actool, ibtool and codesign exist only as Linux builds.
  - The exec configuration's host tools (swift-syntax and the macros,
    swift_ffi's generator, flatc, protoc) need a C/C++ toolchain and a
    macOS SDK: perhaps the staged MacOSX.sdk with the hermetic `llvm`
    clang.
  - The Linux-native targets, built from a Mac, need a Linux sysroot.
  - To check first: nested virtualization, so that a macOS VM runs the
    Linux-container build itself.

## Consuming the SwiftUI module from packages

- **Apple framework for the `SwiftUI` module.** A SwiftPM package whose
  sources `import SwiftUI` (e.g. MessagesUI) currently reaches our module
  on wasm/Android/Linux/Windows only through rules_swift_package_manager's
  `target_deps` hook, which rewrites the generated package target's
  dependencies to add `@isomer//:swift_ui`. That requires the
  ability to rewrite a package's dependency graph; a prebuilt framework
  (static or dynamic, an xcframework per platform slice) is just a linker
  flag, so any build system could link it. Decide static vs dynamic, how
  the per-platform host modules (IsomerBridge, SwiftUIExtensions, the
  skim Foundation) ship alongside, and whether the module name `SwiftUI`
  can coexist with the system framework on Apple targets (it should never
  be linked there — the system SwiftUI is the drop-in).

- **Pure SwiftPM (and other build systems) for swift_ffi.** On the Swift
  side all the C-ABI codegen is done by the `@ExportedInterface` /
  `@ExportedFunction` macros, so a package only needs the macro plugin and
  the runtime library. The analyzer + generator (TypeScript, Kotlin, C++,
  Rust, C hosts) are a separate CLI today, driven by the Bazel aspect;
  expose them as a SwiftPM build-tool plugin (and a plain CLI invocation)
  so a package can produce its bindings without Bazel, then add
  integrations for other build systems — a Gradle plugin for the Kotlin
  facade + JNI adapter, an npm/tsc step for the web bridge.

Decided since (the proof's shape, 2026-11-01): pull requests and main's
commits get the build and the checks alone; the proof runs by hand, the
full set (605 pictures) to propose a release, compared with the previous
release's, and after the fact on earlier commits to bisect a regression.
A release is promoted only from a main commit whose proof is in: Reviews'
Publish waits for it. Still to do: Reviews' release page holds Publish
until the commit's proof is there.

