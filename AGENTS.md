# AGENTS.md — isomer

Context for AI agents (and new humans) working in this repo. Last updated
2026-10-24. If something here contradicts the code, trust the code and
update this file.

## The name

The repository's icon is the Storybook's (the owner, 2026-11-18): `.github/Storybook.icon`, a copy of
examples/isomer/storybook/artwork/storybook_icon/Storybook.icon (Icon Composer), rendered to
`.github/icon.png`, which Reviews shows beside each release (`ictool .github/Storybook.icon --export-image --output-file
.github/icon.png --platform iOS --rendition Default --width 512 --height 512
--scale 1`; `ictool` is in Xcode's Icon Composer.app): repositories' icons
live in `.github/`, apps' in their application's folder.

This repo was `universal_ui` until 2026-09-29. It is now **Isomer** ("Isomer
Swift" where the longer name reads better): the repo and the Bazel module are
`isomer`, public types are `Isomer…` (`IsomerView`, `IsomerBridge`,
`IsomerCore`), the Android runtime package is `dev.isomer.runtime`, and the
macros are `isomer_android_app` / `isomer_web_app`. GitHub redirects the old
URL. The internal prefix is `iso` since 0.31 (C symbols `iso_*`, CSS
variables `--iso-*`, `data-iso-*` attributes, `ISO_*` environment variables,
`__iso*` JS hooks, the render tree's reading types `IsoFlat_*`); it was `uui` (for
"universal UI") before, and docs written then (benchmarks, plans) still say
"UUI". Bundles built before 0.31 (the Playground's hot-reload demo feed, a
Playground toolchain staged before it) export the old `uui_hot_*` names
and need rebuilding.

## The Isomer stack (2026-09-29)

Isomer is Swift across platforms: SwiftUI → SQLite → gRPC Swift 2 → a Swift
server, the client on iOS, macOS, web (wasm), Android, Linux and Windows.
Each piece is usable alone.

**One module since 2026-10-02.** swift_ffi, swift_gpu and swift_map were
repositories of their own; they were folded in to simplify version
management. The repo is ONE Bazel module, `isomer`, plus the examples:

| Directory | Module | What |
| --- | --- | --- |
| `.` | `isomer` | everything below |
| `swift_ffi/` | (isomer) | the Swift <-> Kotlin/JavaScript/C bridge generator: macros, analyzer, generator, rules, runtimes. Labels `//swift_ffi/...` (`@isomer//swift_ffi/...` from outside). Its examples are the examples module's `//swift_ffi/...` (examples/swift_ffi, by host language); docs in `docs/swift_ffi/`. Every BUILD file under it carries `package(features = [swift.enable_v6, treat_warnings_as_errors, ...])` — what its REPO.bazel said when it was a repo; keep that on new packages there |
| `core_graphics/`, `foundation/` | (isomer) | Isomer's `CoreGraphics` for Linux and Windows, and Foundation's build settings and tests: Isomer's `Foundation`, and Android's and the web's CoreGraphics and Combine, are in Isomer's Swift SDKs since 0.56 (AttilaTheFun/isomer_hermetic_toolchains; see "Apple's frameworks off Apple") |
| `frameworks/` | (isomer) | the other Apple frameworks SwiftUI's interface names, off Apple: `CoreTransferable`, `UniformTypeIdentifiers`, `PhotosUI`, `OSLog` (`Logger`: logcat on Android, standard error elsewhere; `@isomer//:os_log`, and in each platform's SDK group), `Combine` (since 0.42: Isomer's own, beneath Foundation). Not UIKit or Dispatch (see "Apple's frameworks off Apple") |
| `metal/` | (isomer) | Isomer's `Metal` (`//metal/metal`), IsomerMetal (`//metal/isomer_metal`: the MSL→WGSL translator, the backend interface), the web backend (`//metal/web`, `//metal/runtime`) |
| `swift_gpu/` | (isomer) | the GPU abstraction (`//swift_gpu/{core,metal,apple,android,wasm,linux,windows}`) |
| `swift_map/` | (isomer) | the OpenStreetMap renderer (`//swift_map/swift_map/{core,renderer}`, platform libraries under `//swift_map/<platform>/libraries/...` and their small tools; its example apps are the examples module's `//swift_map/...`) |
| `apple/module/` | `isomer_apple` | the iPhone's and the Mac's apps, a module of its own since 0.58 (docs/platform_modules.md): rules_apple 5.3.1.applecross.7, rules_applecross, apple_support 2.11.0, and isomer_application's `IOS` and `MACOS` (`@isomer_apple//:defs.bzl`; isomer_application is isomer's `@isomer//tools/application:defs.bzl`, taking platforms as values since 0.59). Released with isomer at its version, as isomer_android_maven is; the examples take it by `local_path_override` |
| `android/module/` | `isomer_android` | Android's macros and rules, a module of its own since 0.59 (docs/platform_modules.md): rules_android, rules_kotlin, rules_java, hermetic_android_toolchains; `@isomer_android//:defs.bzl` (`isomer_android_app` and its family, `apk_install_run`, isomer_application's `ANDROID`), `//swift_ffi:kt_swift_library.bzl` and swift_ffi's Kotlin runtime, and the Kotlin targets of android/libraries (`//swift_ui:compose_compiler_plugin`, `:isomer_platform`, `//wasm_view:wasm_engine_bindings`, `:engine_native`). Android's Swift libraries stay isomer's. Released with isomer at its version; isomer's own builds and the examples take it by `local_path_override` |
| `examples/` | `examples` | Every example, as `@examples//<library>/…`: Isomer's (`//isomer/<platform>/…`: the Storybook, `examples/isomer/storybook`, its apps `//isomer/<platform>/storybook_<platform>_application`, and the example apps and probes), swift_ffi's (`//swift_ffi/{shared,kotlin,swift,c,typescript,rust}`) and swift_map's (`//swift_map/…`). A module of its own: it consumes isomer the way an outside application does (`local_path_override` on the root). |

Layering still points one way: CoreGraphics < Foundation < swift_ffi <
Metal < swift_gpu < swift_map < the SwiftUI libraries < the Isomer module;
nothing under `swift_ffi/` may depend on anything outside it but Foundation,
and so on up. A consumer pins ONE version of isomer (by version from the
project's registry, AttilaTheFun/bazel_registry, from 0.36.0; a commit
between releases) and lists that registry before the BCR in its .bazelrc:
no override of isomer's dependencies since 0.40 (rules_swift 4.4.0.isomer.4
sorts above the 4.2.2 rules_applecross asks for).

**Versions (from 0.38; the committed version is the release's from 0.65).** A
version is MAJOR.MINOR.BUILD; there are no point releases. The repository
commits the next release's exact version, MAJOR.MINOR.N with N from 1, in
MODULE.bazel's `module(version = …)`, the platform modules' (android/module,
android/maven_module, apple/module) and their `bazel_dep`s on each other,
the examples', and the Storybook's apps (the iPhone's build number is always
1, Android's versionCode MAJOR×1,000,000 + MINOR×1,000 + BUILD):
`swift tools/ci/bump_version.swift <version>` moves every place, and CI's
container job runs `--check`, which fails a tree whose places differ. A
release's run builds the committed version (tools/ci/version_from_tags.sh,
through stamp_apps.sh), and its tag, v0.65.1, is cut at the commit the run
built, so the tag's MODULE.bazel says the release's own version (Logan,
2026-12-06). So:
- a new line's commit (a minor bumped) sets MAJOR.MINOR.1, the line's first
  release;
- each later release on the line moves the version on (MAJOR.MINOR.2, …) in
  a small commit of its own, merged before its release run: a proposal whose
  version is already tagged, or published (pre-releases too), at another
  commit fails before anything is built. A proposal run again on the same
  commit keeps its version and replaces its draft.

The registry's entry needs no patch for the version any more (its
tools/add_version.py `--stamped` sets what the tag already says). The
examples' other apps are tests and stay at 1.0.

**Which number a release bumps (2026-11-04).** Semantic versioning, by the
public interface (the Isomer module, the Apple-named modules, the Bazel
macros and rules a consumer loads):
- before 1.0: a breaking change bumps the minor (0.39.N → 0.40.0, whose
  builds then count from 0), anything else stays in the minor, its third
  number the build's;
- from 1.0: major for a breaking change, minor for an addition, patch for
  a fix that leaves the public interface as it was.

Before proposing a release, check what changed since the last one against
that interface; a break means MODULE.bazel and the apps move to the next
minor (MAJOR.MINOR.1, with bump_version.swift) before the release's commit.

**Pins by version (2026-10-20).** Pins between the project's repos are
by version at a release (a commit is fine on a branch, or on main between
releases). Bazel modules come from bazel_registry, before the BCR: isomer's
releases, visor's, and the forks isomer carries until upstream takes their
changes, as patched versions (rules_swift 4.4.0.isomer.4: upstream 4.4.0
with rules_swift#1860, #1990 and #1995, each a patch taken from the PR's
head, the toolchain's `implicit_deps` off Apple, proposed upstream, and the
worker's spawn on PATH). A
change to a fork or to those patches is a new entry (.isomer.5), made with the registry's
tools/add_version.py --fork and approved there like any version. Swift
packages are SwiftPM's, through rules_swift_package_manager, never Bazel
modules. tools/released_pins.sh says whether every pin is a released
version (the examples' Package.swift by version, no
git/archive override, a local_path_override only inside this repository);
CI's `pins` job runs it on main's commits, and Reviews holds a release until
its commit's `pins` passes. A release is added to the registry once
tagged.

Things the fold taught:

- **The root module must not use rules_js's `npm` extension.** flatbuffers
  (a dependency until 0.45) handed it a tag rules_js 3 rejects
  (`root_package`), harmless only while nobody evaluated the extension. swift_ffi's web example therefore
  declares the two Node APIs it uses by hand (`node.d.ts`) instead of pulling
  `@types/node`, and tsc's version is written in MODULE.bazel.
- **SQLite (0.34).** SQLite is swift_sql's (AttilaTheFun/swift_sql,
  public: the C API as `CSwiftSQL`, the Swift layer `SwiftSQL`; swift_sqlite
  with `CSQLite`/`SwiftSQLite` until 0.35, renamed because Apple's systems
  carry a private `SwiftSQLite` framework whose class names clashed), a Swift
  package only: Bazel takes it through rules_swift_package_manager as
  `@swiftpkg_swift_sql//:SwiftSQL`. Isomer's root has no SQLite
  dependency; the examples list swift_sql in their Package.swift and
  check SQLite's WASI builds under WasmKit (examples' //isomer/tests/sqlite_wasi);
  `@isomer//:sqlite` is gone.
- swift_ffi's gazelle setup (`//:update_build_files`) was dropped in the fold.
- **isomer's `swift` extension use is dev-only.** rules_swift takes that
  extension's tags from the last module that uses it, so a non-dev use in
  isomer overrode every consumer's SDK choice. Consumers declare
  `swift.toolchain`/`wasm_sdk`/`android_sdk` and register the Swift
  toolchains themselves (examples/MODULE.bazel is the block to copy).
- **The Playground is AttilaTheFun/playground's** (since 0.47: public, a
  Bazel module of its own that depends on isomer by version, with CI and
  releases of its own; agent_ui is its dependency, not isomer's). It was
  `examples/*/playground_*` until 0.15, a repository of its own until 0.35,
  a module of its own in `playground/` until 0.39, and
  `examples/playground/` until 0.47. What is framework stays in isomer: `wasm_sdk_bundle`,
  `site_imports_test`, `assemble_directory` (tools/wasm/defs.bzl), WasmView,
  `AppHostViews`, hot_host.js. The headless Chrome drivers
  `cdp_shot.js`/`cdp_eval.js` are in `tools/testing` beside cdp.py.
- **isomer has no agent_ui dependency** since 0.16: the transcript stress
  apps (the only users) moved to the Playground. The examples' SwiftPM
  graph is SwiftProtobuf, gRPC and swift_sql.
- **wasi-threads**: the Swift change it was for merged upstream on
  2026-10-09 (swiftlang/swift#92018, multi-threaded Concurrency for
  `wasm32-unknown-wasip1-threads`; swift-platform-executors#33 before it),
  so its test cell (`wasm_threads/` here until 2026-10-02, then a
  repository of its own) is gone; the main snapshots after that date carry
  the change. Threaded modules run under WasmKit's WASI Threads (below).

What building a whole application on the stack taught (a todos app, with a
gRPC server over PostgreSQL, was the reference until 0.35, when it moved to
a repository of its own):

- **Foundation on wasm/Android** is Isomer's, and the Swift SDK's (since
  0.56): Isomer's Swift SDKs (AttilaTheFun/isomer_hermetic_toolchains,
  docs/hermetic_toolchains.md) are swift.org's with corelibs Foundation out
  and Isomer's family in, so every `import Foundation` there, a package's
  included, is Isomer's with no dependency declared. A consumer registers
  them by URL (`swift.android_sdk(url = …, sha256 = …)`,
  `swift.wasm_sdk(…)`; README, "Isomer's Swift SDKs"): plain, or -i18n for
  an app that formats (FoundationInternationalization and ICU). isomer's own
  module registers the -i18n SDKs, the examples the plain ones.
- **Isomer's Swift is a Swift package (0.43; SwiftUI since 0.44)**: the
  root Package.swift beside the Bazel module: CoreGraphics and Combine (0.43;
  Linux's and Windows' alone since 0.56, when Foundation, FoundationNetworking
  and IsomerFoundation went to the SDKs), and SwiftUI with what it
  stands on (IsomerSwiftUI, CoreTransferable, UniformTypeIdentifiers, ImageIO,
  PhotosUI, the SwiftUIMacros macro target; 0.44). rules_swift_package_manager
  builds it as `@swiftpkg_isomer` in the root's one graph, under its own
  `swift_deps` extension (not a re-export: isomer's configure_package tags
  apply to the root's graph): an application lists isomer in its
  Package.swift by revision (the release's tag) and adds
  `inject_repo(swift_deps, "isomer")`. isomer's own graph
  (third_party/swift_packages, dev-only) and the examples' take the package by
  path (cgrindel/rules_swift_package_manager#2638, a patch where isomer is the
  root; 1.26.0 has the rest). Isomer's labels (`//core_graphics`,
  `//shared/isomer_swift_ui`, each platform's
  `libraries/swift_ui:core`, ...) are `one_configuration` wrappers over the
  package's products. SwiftUI is one target, the same on every platform off
  Apple: what differs is plugged in, each platform's host (IsomerWebHost,
  IsomerAndroidHost, IsomerLinuxHost, IsomerWindowsHost, IsomerHeadlessHost,
  IsomerTerminalHost: `App.main` hands the process to `iso_process_host_run`,
  which the host defines) and the GPU renderer (IsomerGPURenderer), Bazel
  modules over it; `:swift_ui` is the group of SwiftUI and the host. What the
  package can't express comes from the Bazel module through configure_package
  `target_deps`: the wire protos' Swift (shared/wire): the package generates it as it
  builds with swift-protobuf's build plugin (each target's
  swift-protobuf-config.json), a plugin rules_swift_package_manager doesn't
  run, so under Bazel swift_proto_library generates it as modules of their
  own (IsomerTreeMessages, IsomerWireMessages), which configure_package's
  target_deps hand IsomerSwiftUI and IsomerWire and they re-export. No
  generated protobuf code is checked in; IsomerGRPCTransport registers and
  calls session_service.proto's methods by name, its messages as bytes.
  Other generated sources the package compiles are checked in, with
  diff_tests (shared/swift_ui_core/JSONInternal.swift).
- **The render tree's wire format is protobuf (0.45)**: shared/wire/tree.proto
  (FlatBuffers' tree.fbs before, field for field: a field's number is its old
  slot + 1). FlatTreeEncoder writes `Wire_Node`/`Wire_Patch`
  (SwiftProtobuf, IsomerSwiftUI's dependency in the package); readers in Swift
  use IsomerSwiftUI's TreeReader.swift (`IsoFlat_Node`, `IsoFlat_Patch`: the
  names from the FlatBuffers days, an optional where a field may be absent);
  the web's (runtime/flat_tree.js) and Android's (FlatTree.kt) readers are
  hand-written against protobuf's wire format (npm- and Maven-free). A stream
  or a file of them is length-delimited messages. The package's minimums are
  Isomer's own (iOS 16, macOS 13; #2639 applies none off Apple).
  - **The package's modules share one output directory**, and SwiftCompile
    runs unsandboxed: a build whose SwiftUI isn't the package's (Apple's beside
    the tree views, a core compiled in place: IsomerCore, the Playground's slim
    reactor SwiftUI, the core's tests) takes the package's modules through a
    configuration of its own (`one_configuration(configuration =
    "own_swift_ui")`, e.g. `//shared/isomer_swift_ui:beside_own_swift_ui`), or
    the package's SwiftUI, built there for another target, shadows its own.
    Stale outputs do the same: `bazel clean` once after a module moves into
    the package.
  - Editing the root Package.swift needs `bazel shutdown`: the extension
    doesn't watch a local package's manifest.
- **A server built in a Linux container from a consumer's module** means
  that module has to resolve on Linux.
- **C for wasm**: rules_swift's wasm cc toolchain gave compiles no clang
  resource directory, so clang found `<stdarg.h>`/`<stddef.h>` in the host
  toolchain by an absolute path that Bazel's inclusion check rejects; C
  compiled for wasm had to avoid them (-nobuiltininc and shims, a
  hand-declared pthread_self). rules_swift#1989 (a patch of isomer's from
  0.34, in upstream's 4.3.0) gives
  compiles the Swift SDK's clang resource directory, as links already had:
  the headers come from the SDK, among the action's inputs. A package's C
  (swift_sql's amalgamation, through rules_swift_package_manager) then
  builds for wasm as is.
- **No Dispatch on wasm**: guard with `#if canImport(Dispatch)`.
- **Browsers cannot speak gRPC**: a web client uses gRPC-Web (a
  `ClientTransport` over an HTTP closure) to a proxy such as Envoy. Envoy's
  image entrypoint fails under rootless Podman (chown of stdout): run
  `/usr/local/bin/envoy` directly.
- **Views and `@MainActor`**: Isomer's `View`, `App`, `Scene` and
  `ViewModifier` are `@MainActor @preconcurrency`, as SwiftUI's are (since
  2026-10-01): a view an app declares is main-actor isolated, `body` and
  helpers alike, and `.task`/`.refreshable` closures run as the actor they
  are written in. Nothing has to be marked. Isomer's own views take the
  conformance in an extension and their modifiers are `nonisolated`, so —
  like Apple's `nonisolated` initializers — they can be made anywhere
  (a free `@ViewBuilder` function, a default argument). A host's entry
  points (C exports, JNI, a native loop) call the runtime inside
  `MainActor.assumeIsolated`.

- **Frames build only what changed** (shared/swift_ui_core/InPlace.swift,
  since 2026-10-10). A frame whose changes are all keyed (a `@State` write,
  an `@Observable`'s change, a list's window)
  rebuilds just the views owning them, where they stand in last frame's
  tree, unless one registers for a container above it (a title, a toolbar
  item) or the tree holds a volatile build; then the whole tree is built,
  as before. The public `Runtime.setNeedsRender()` asks for a whole build
  (for an app's own value changed outside any state); the core's own paths
  use `requestFrame()`. Composite-node changes made by modifiers in place
  are recorded and replayed; a container that changes a child's node any
  other way must call `pinRebuildSite()` on it first. `ISO_VERIFY_PARTIAL=1`
  in the host's environment (the mock tests set `verifyPartialFrames`)
  compares each partial frame with a whole build and logs differences
  (`[partial] differs`); a value the app deliberately leaves untracked
  (Visor's `SessionTranscript` batching) can show up there legitimately.
  `ISO_PARTIAL=0` turns partial frames off for comparison. A registration
  made the same way each time (a navigation title: `registerFrameEffect(same:)`)
  doesn't keep its view from being built alone when it registers what it
  did last time. `ISO_RENDER_LOG=1` logs each frame's kind (partial, whole
  and why, relayout), the state written, views built, nodes diffed and the
  host's events (README, "Frames"); the env switches work in every host
  (HostBridge's default `hostValue` reads the process's environment; on
  Android the launch intent's ISO_ extras). An encoder keeps the flattened
  form of every node a composite's build ended with while it is in the tree
  (`RenderNode.keepsItsBuild`), so a partial frame's patch is diffed along
  the changed path only.

- **A view's state lasts as long as the view** (State.swift's section of
  that name). State is kept by the view's path, and goes when a build no
  longer reaches the path: each build records the views whose state it
  connects, a reused subtree hands over those its cache entry recorded
  (`_BuildCacheEntry.owners`), and a container that keeps views it doesn't
  build registers their places each frame (`keepState(under:)`: a TabView's
  other tabs, a stack's lower levels, a geometry reader's content;
  `keepStateOfRows(of:)`: a List's rows off screen). A whole build drops
  every other owner's state; a view built alone drops what was inside it
  and isn't now, found through the owners' tree (`StateStorage.parents`,
  `children`). Its animations go too. `.id(_:)` is part of the path, so a
  new id is a new view. A container that builds only some of what it holds
  must register the rest, or their state goes when they are hidden.

## What this repo is

A cross-platform **SwiftUI subset**: one Bazel module builds the same SwiftUI
application code for every platform. The application code lives in `shared/`;
each platform directory wraps it with a native renderer/host:

| Directory  | Platform            | How it renders                                    |
| ---------- | ------------------- | ------------------------------------------------- |
| `apple/`   | iOS / macOS         | the real SwiftUI via rules_apple (local Xcode)    |
| `android/` | Android             | Swift cross-compiled; Jetpack Compose (component system) or SwiftGPU/OpenGL ES (self-drawing), Kotlin host via JNI |
| `wasm/`    | shared wasm build   | Swift → wasm32-unknown-wasip1 libraries; apps live in `web/` + `electron/` |
| `web/` + `electron/` | Web / Electron | the DOM renderer (component system) or SwiftGPU/WebGPU (self-drawing) over the wasm libraries |
| `linux/`   | Linux (SteamOS etc.)| native swift_binary, SwiftGPU/OpenGL over SDL2 (self-drawing) |
| `windows/` | Windows             | native swift_binary, SwiftGPU/D3D11 (self-drawing) |

**At most two renderers a platform** (2026-10-15): SwiftUI and
Metal on iOS and macOS, Compose and OpenGL on Android, DOM and WebGPU on
the web, DirectX on Windows, OpenGL on Linux. The UIKit and Android Views
renderers (and their baseline benchmark cells) and the WinUI stub are gone.

**The web's DOM renderer (0.51; the React renderer until then, with no
React since 0.49).** Its components (wasm/libraries/swift_ui/runtime/
dom_renderer.js) are React's kind, elements and hooks, run by Isomer's DOM
core (runtime/dom_core.js: the part of React DOM 18 they use, making the DOM
React DOM made). It replaced React once every Storybook page was the same
with it, picture and DOM, at desktop and phone widths
(tools/testing/renderer_compare.sh, which with BASELINE holds a change to
the renderer to its pictures before; it asks for `react`, which builds from
before 0.51 know too). Pages load no React and ask for `?renderer=dom`
(the guest's `DOMRenderer`, `Bridge.rendererName` "DOM"); `react`, its name
before 0.51, still binds it (boot.js's `isDOMRenderer`, WebBridge.swift).
Only a page that is a React app of its own (the `<Isomer/>` component,
runtime/react_embed.js; examples' example_partial_react) brings React, as
its own asset.

**Design goal** (see docs/renderer_layers.md + docs/renderer_parity_plan.md):
- **Component-system renderers** (the DOM renderer, Jetpack Compose) build the UI from the
  platform's *native components* and should feel native to that platform —
  Material on Android, web-idiomatic on the web — even where that differs
  from iOS.
- **The self-drawing `SwiftGPURenderer`** draws *everything* — chrome
  included — at the GPU layer (WebGPU, OpenGL ES, Metal backends via
  swift_gpu), so every GPU backend looks and feels the same. The only native bridges there are
  app-authored representables and the invisible IME-capture text input.

**The Storybook** (examples/isomer/storybook/, the examples' `//storybook`, since
0.38; in isomer's root until 0.39): every
SwiftUI API Isomer implements, a story each (stories/<Area>.swift), its
page the story's code, what the API does and the code running. A story's
view sits between `// story: <id>` and `// end story` lines; :snippets
(snippets.awk) copies that source into the page's table, so the code shown
is the code run. It is the primary integration test: the Storybook apps
(examples/<platform>/storybook_<platform>_application,
com.LoganShire.Storybook, "Storybook"), one a platform with that
platform's renderer, are released with Isomer, and their proof is a
screenshot of every story's page (`ISO_STORYBOOK_STORY=<id>` opens one; the
web page's `?ISO_STORYBOOK_STORY=`). A story uses only what both Apple's
SwiftUI (iOS 17, macOS 14) and Isomer's have: the web build is the check.
**The release proof** (tools/proof/proof.py, since 0.38): the Storybook
(alone since 0.47, when the Playground moved to AttilaTheFun/playground,
which proves its own) on Isomer's tier-1 platforms, one renderer each (SwiftUI on iOS and the Mac,
Compose on Android, the DOM renderer on the web; since 2026-11-05 CI pictures only
these, to save its time, and builds Linux and Windows without running them;
proof.py still pictures Linux with OpenGL and Windows with DirectX when
tools/ci/proof.sh's PROOF_PLATFORMS names them): every story. On the iPhone the
Storybook is also compiled against Isomer's frameworks
(examples/isomer/apple/storybook_isomer_ios_application: a test, not released)
and every story is held to Apple's SwiftUI's same screen
(review-ios-storybook-isomer: a reference, a diff and changed pixels each,
and Reviews' parity): they should match, and a difference is Isomer's (it
found radial and angular gradients drawn linear, Grid's columns unaligned
and text runs' `.primary` drawn at the Mac's 85% black in the tree view).
CI makes it, and only CI's counts, on GitHub's own runners
alone since 2026-11-15 (nothing of Shireworks at run time: no lease, no
cache, no signing service, so a contributor's fork runs it as it is), in
stages (proof.sh --stage build|shoot|compare, proof.py
--build-to/--from/--here): built where each platform builds (`proof`: the
web, and `proof-android`: Android for x86_64, in Swift's image on GitHub's
x86_64 Ubuntu; `proof-apple`: the iPhone and the Mac on an `xcode-27` Mac
with its own Xcode), then pictured: the iPhone (a
simulator made for the run) and the Mac on `xcode-27` runners, the Android
Storybook on Android 13 under Waydroid in a container on Ubuntu's own
kernel (tools/ci/hosted_waydroid.sh, by way of hosted_android_emulator.sh,
whose emulator under the runner's KVM is the other choice:
ISOMER_ANDROID_PHONE=emulator; both 1080×2400, 420 dpi, gesture
navigation) and the web in Ubuntu's Chrome (the `proof-shoot` jobs), then
written in the container (`proof-compare`). Where each platform builds
(tools/ci/container_build.sh's ISOMER_PLATFORMS): the web, Linux and
Android together, in one job and one Bazel output base, on GitHub's x86_64
Ubuntu, in Swift's image (swift:6.4.2-noble, by digest) with the Linux apps'
libraries added (tools/ci/job_tools.sh: SDL2, GTK 3, WebKitGTK, GL and EGL,
as the project's image, ghcr.io/attilathefun/visor-agent, has them; that
image is arm64 alone, and Google's SDK and NDK tools and the hermetic JDK
for Linux are x86_64, which GitHub's arm64 runners can't run); the Apple targets on `xcode-27` Macs with their own Xcode (the
owner, 2026-11-15: Apple's SDKs may not be redistributed, so CI never takes
the SDK archive rules_applecross builds them with on Linux); Windows on
GitHub's windows-11-arm, natively, with swift.org's Swift at the pinned
release and the runner image's own Visual Studio and Windows SDK, built
only (tier 2; tools/ci/windows_build.ps1, the recipe of tools/proof/proof.py:
vcvarsall arm64, BAZEL_SH Git's bash, `--output_user_root=C:/b`,
`--repo_env` for SDKROOT, PATH and MSVC's variables), as Microsoft's sysroot
may not be redistributed for a build on Linux. Bazel keeps its disk and
repository caches in GitHub's cache (actions/cache, by group, ubuntu,
apple or windows, and MODULE.bazel; tools/ci/ci_bazel.sh: written by
main's builds alone, trimmed to stay within GitHub's 10 GB a repository),
and, on this repository's own runs, in BuildBuddy's remote cache
(.bazelrc's `--config=buildbuddy`, its key the BUILDBUDDY_API_KEY secret,
which the workflow hands ci_bazel.sh's setup alone, in every job on
GitHub's runners, before a merge and after it: each reads and writes, a
pull request's and a branch's in an instance of their own (`-unreviewed`)
so nothing unreviewed reaches the signed builds' cache, and a fork's pull
request, which GitHub gives no secrets, builds on GitHub's cache alone; the owner, 2026-11-23: the public repositories' CI on
GitHub's runners with BuildBuddy, the private ones' on Nimbus' runners and
caches). CI follows the owner's policy for protected repositories
(AttilaTheFun/reviews' docs/CI_POLICY.md) and the shape the owner set on
2026-11-08 (build.yml's header): the tests without a GUI before a merge,
every build after one, the GUI tests by hand, and the screenshot proof
only ad hoc, ahead of a release (the owner, 2026-11-15). A pull request
gets `container` (the web, Linux and Android targets built, then the
tests that draw nothing: the core's, the WASI checks, the Android build
tests, and the Storybook's headless and remote-driving tests; the required
check) and `container-windows` (not required), and no macOS job: the
Apple targets build at release verification (`verify-apple`), or on a
branch by hand (`run: container-apple`, the same build a pull request had
until 2026-11-26), as the owner set on 2026-11-13 ("i don't want to run
apple runners on every pr just release verification as they will be the
bottleneck"). Each commit on main gets `populate` and `populate-windows`
(the same builds, then the published apps under --config=alpha; the
cache's only writers; never the proof's) and `bazel8`, and each night (and
by hand, `run: populate-apple`) `populate-apple` and `bazel8-apple`:
GitHub gives a public repository five macOS runners. A nightly Apple
build that fails opens an issue, "Nightly Apple build failed on main" (or
comments on the open one): it is where main breaking for Apple is seen
first.
The GUI tests run only by hand: `run: verify` (each
platform's build, `verify` (the web, Linux and Android), `verify-apple`,
`verify-windows`; the tests
that draw in a container, `container-verify`: the web Storybook in headless
Chrome, and the Storybook's tests run headful on the web and on Linux under
Xvfb; the Storybook's test stories, the iPhone's simulator and the Mac on
`xcode-27` (`apple`), Android on Ubuntu's KVM (`android`); no proof),
`run: proof` (the screenshot proof alone, by hand ahead of a release),
`run: prerelease` (Alphas and a draft marked pre-release), `run: release`
(verify's jobs and the proof, then the Alphas and the draft proposed for
release, tools/ci/draft_release.sh: the one run with both, which
tools/ci/verified.sh asks for before a release is signed), `run: experiment` (the Storybook Lab, drafted
unsigned: the signing keys are the `release` environment's, main's and v*
tags' alone), `run: waydroid-probe` (a probe, nothing depends on it:
whether Waydroid's Android boots on GitHub's hosted x86_64 Ubuntu, its
binder and all, tools/ci/waydroid_probe.sh, reported in the run's summary).
Drafts are CI's; an agent proposes by running the workflow on
main, never by making a draft or a tag. The proof is the full set by
default (every story; `quick` the core set: a story from each area). The
proof is in Reviews' format 2 (the private AttilaTheFun/reviews'
docs/PROOF_FORMAT.md, tools/ci/proof_write.swift, 0.48): proof.json and
every picture an item under an id stable from release to release
(ios/phone/<story>, ios/phone-isomer/<story>, macos/window/<story>,
android/phone/<story>, web/desktop/<story>; the parity of the iPhone
Storybook on Isomer's frameworks with Apple's a tests item,
tests/parity-ios), the run's `proof` artifact, and proof.zip on a release's
draft. CI compares nothing: Reviews compares a release's proof with the
release before it, item by id. To bisect a regression, prove earlier
commits after the fact: push a branch at the commit and run the workflow on
that branch with `run: proof`. What a platform draws differently from run to run is held
still at its source (proof.py: the iPhone's status bar, Android's cropped
off, light appearance, window crops, the Mac's caret), or, where it can't
be yet (a spinner, the map's live tiles, a remote video), painted grey as
it is taken (tools/proof/masks.txt). The proof's own leased modes
(proof.py on Shireworks' leases, PROOF_MAC, PROOF_IOS) are a builder's, by
hand, never CI's.

**Signing (2026-11-15; build_tools since 2026-11-19).** CI signs in the job
itself, with AttilaTheFun/build_tools' `sign` (`sign android`, `sign
apple`: rcodesign and Apple Cross's `dmg`, pinned by SHA-256 in
examples/MODULE.bazel), on Linux alone (the keys go to /dev/shm). build_tools
is the examples' SwiftPM graph's (examples/third_party/swift_packages,
pinned exact; CI's alone, never a dependency of isomer's module), and
`sign` and what it runs are examples/tools/ci_tools, built in a step of
their own before any key is in a step's environment, their paths handed to
the signing steps (BUILD_TOOLS_SIGN and the rest), which run `sign`
directly, never `bazel run` (build_tools' README: Bazel's server and build
events see its client's environment). The keys are the `release`
environment's secrets (main and v* tags), named only in
the alpha and release jobs' signing steps (the Apple apps' and Android's
apart, each with its own keys alone): ANDROID_SIGNING_KEYSTORE and
_PASSWORD (the Storybook's release key, its certificate pinned in
build.yml); APPLE_DEVELOPER_ID_P12 and _PASSWORD, APPLE_NOTARY_KEY, _KEY_ID
and _ISSUER (the Mac app, notarized and stapled); APPLE_DEVELOPMENT_P12 and
_PASSWORD (the iPhone app); APPLE_PROFILES (a base64 .tar or .tar.gz of
their profiles). `sign` writes each signed package as
<App>-<version>-<platform>.<ext> and its line of builds.json (`--builds`,
the Mac app's icon beside it); a platform whose keys aren't set is skipped
(`sign … --skip-missing-keys`), saying
so in the log and the job's summary, never failing the job. An experiment
saves its build as built (`sign apple --unsigned`: AdHoc, unsigned). The Apple
Alphas are built on a Mac (`alpha-apple`), unsigned, and signed in `alpha`
(Swift's image on x86_64, where Android's Alpha and the site are built).
A release is approved by publishing its draft in Reviews (which makes its
tag): the Build workflow's `release` job checks that its commit is main's
and was verified (tools/ci/verified.sh), takes the proposal's iPhone and
Mac Alphas of that commit (tools/ci/release_alphas.sh: nothing Apple
rebuilt, since 0.40) and signs them again as Production (`sign apple
--variant Production`, as the old signing service's promotion did; the
iPhone's with `--ipa-kind ad-hoc,development`, an ad hoc profile when a
distribution identity is set, else its development profile, as the old
service signed it; the Mac's with its disk image), builds
Android's for production and signs it, and attaches the release's assets:
the signed builds as Applications reads them (tools/ci/attach_release.sh,
from the private AttilaTheFun/applications' docs/RELEASE_ASSETS.md:
<App>-<version>-<platform>.<ext> and builds.json, replacing the proposal's
Alphas of the same names; the Mac's disk image too), then
(tools/ci/release_extras.sh) the iPhone app for the simulator (built on a
Mac, `release-apple`), beside the proposal's proof.zip and
isomer-site.tar.gz (the web Storybook,
//isomer/web/storybook_web_application:isomer_site), attached to the draft for
pages.yml. A proposal's draft carries its Alphas the same way (alpha's
attach_release.sh). The Mac icon's dark appearance is read on Linux
(tools/ci/check_mac_icons.sh), and pages.yml, pins.yml and the proof-diff
backfill run on GitHub's Ubuntu runner. The proof's comparison
(proof-diff.json) is build_tools' `proof-diff` (examples'
//tools/ci_tools:proof_diff), made in `proof-compare` and by the backfill.

**Adoption levels** (docs/adoption_levels.md): (1) rules_swift — raw Swift
on the platform; (2) swift_ffi — idiomatic bindings; (3) embedded Isomer
— `Isomer()` composable / `IsomerFragment` / `<Isomer/>`
React component / `mountIsomer` inside an existing app (see the
example_partial_* application targets); (4) whole-app SwiftUI — `@main App`
with generated platform entries via `isomer_android_app` /
`isomer_web_app` (tools/{android,wasm}/defs.bzl), lifecycle mapped to
scenePhase/.onOpenURL/window titles, platform modifiers over the
`platformCommand` channel.

## The layers (formerly three repos)

```
SwiftUI libraries  →  swift_map/  →  swift_gpu/  →  metal/  →  swift_ffi/  →  foundation/, core_graphics/  →  rules_swift
```

- **rules_swift**: this project's Swift-SDK cross-compilation work is merged
  upstream (PRs #1817 wasm, #1818 Android, #1819 Windows, #1820 linkshared,
  #1821 SDK frameworks, #1830 Android dispatch autolink). MODULE.bazel pins
  rules_swift via `git_override` (see the comment there for the current
  commit and why). **The one standing action: when the next rules_swift
  release is tagged, replace the git_override with a plain `bazel_dep`
  version** (here and in examples/MODULE.bazel).
- **`swift_ffi/`**: the FFI layer (macros → aspect → codegen → idiomatic
  Kotlin/TypeScript bindings). It has its own AGENTS.md; its paths there are
  relative to `swift_ffi/` as they were when it was a repo.
- **`swift_map/`**: the Swift OpenStreetMap renderer. It
  backs IsomerMapKit's `Map` view (Isomer's, not MapKit's: a module of its
  own, `import IsomerMapKit` on every platform, `@isomer//:isomer_map_kit`,
  which the Isomer umbrella doesn't re-export so an app's own `Map` doesn't
  clash; Isomer's own MapKit, a strict subset of Apple's, is to replace it,
  TODO.md): on Apple the real Metal-rendered map
  (apple/libraries/isomer_map_kit/Map.swift, with a two-way MapCamera binding
  incl. bearing/tilt); on every SwiftGPURenderer
  platform (web/Android/Windows/Linux) the renderer draws real SwiftMap
  tile scenes inline (a "map" hostView node claimed via
  `HostBridge.drawHostView`; the engine's tiles ride the existing
  imageInfo/rasterize services, drawn through a RegionRenderPass that
  remaps the frame's matrices into the node's rect — gated on
  `Renderer.hostRendersMaps`, set by the binding bridge). wasm/Android
  link `//swift_map/{wasm,android}/libraries/swift_map_engine:engine` (the
  bridge-less SwiftMap module), behind the `//shared:map_engine_*` label
  flags (`--config=map`; on by default in the examples). Component-system renderers show the
  placeholder (shared/isomer_map_kit/Map.swift). Host-drawn specs
  are excluded from the native host-view sync (RenderPass.hostDrawnViewIDs)
  or the host's fallback overlay swallows pointer events over the map; the
  Android remote-image loader sends an identifying User-Agent or
  tile.openstreetmap.org serves 403 "Access blocked" tiles. `Map(camera:annotations:
  polygons:polylines:onAnnotationTap:)` also renders overlays: MapAnnotation
  (billboarded dot markers with `title` callouts on tap), MapPolygon
  (map-plane fill + stroke), and MapPolyline (open paths, round joints),
  drawn inside the map's GPU pass; taps hit-test in the engine and the
  built-in callout is native text repositioned per frame. Example: the "Map Explorer" catalog screen (zoom slider top
  right, tilt/rotate pad bottom left, pan pad bottom right, SF landmark
  markers + the Golden Gate Park polygon).
- **`metal/`**: Isomer's Metal (0.31; see "Apple's frameworks off Apple").
  In a browser SwiftGPU runs on it: navigator.gpu is touched only by
  metal/runtime/isomer_metal_webgpu.js.
- **`swift_gpu/`**: the
  GPU abstraction. Its Metal backend (swift_gpu/metal/MetalGPUDevice.swift)
  is one source for Apple's Metal (swift_gpu/apple adds the MTKView
  surface) and Isomer's (swift_gpu/wasm adds MetalWebSurface over
  IsomerMetalLayer); GL and D3D calls stay in its android, linux and
  windows backends. isomer's single
  self-drawing renderer is `SwiftGPURenderer`
  (shared/swift_ui_core/SwiftGPURenderer.swift — one of only two
  `import SwiftGPU` sites outside swift_gpu and swift_map, canImport-guarded): shapes via
  the SDF rect pipeline, text/gradients/shadows/images host-rasterized
  through `HostBridge.rasterize(spec) -> [UInt8]` ([w u32][h u32]
  [premultiplied RGBA]), clips as scissors. Wired on web (runtime/raster.js
  rasterizes; boot.js's ensureMetalHost makes the page's one Metal executor,
  `createIsomerMetalHost(canvas)`, and `host.connect(bridge)` installs it,
  then isoSetDisplayScale) and Android
  (NativeBridge.rasterizeSpec, nativeSurfaceChanged px feed, nativeRender
  draws in Swift and returns an empty draw list; UIRenderer keeps the
  wantsRender continuation on that path or nav transitions freeze; its GL
  context is current on the main thread, MainThreadGLSurface, since 0.38:
  the runtime is main-actor isolated, and GLSurfaceView's render thread
  trapped in `MainActor.assumeIsolated`; that context is the process's one,
  IsomerEGL, which every view's window surface shares and which outlives
  activities, made again only when lost (a new generation, which Swift
  makes its devices again for); IsomerEGL is //android/libraries/egl's,
  and numbers the process's surfaces (each IsomerView's window, each
  IsomerMetalSurfaceView's); the one Metal backend on the context is
  GLESContextBackend's, which every view asks for; its surfaces are a
  registry, GLESSurfaceRegistry, by those numbers, and //metal/gles:egl
  presents to a view's window that isn't current and puts back what was;
  two IsomerViews each draw the one app into their own window;
  `adb shell am broadcast -a dev.isomer.LOSE_GL_CONTEXT` destroys the
  context in a debuggable app, to check the recovery; a display torn down
  in the background, which the same recovery handles, can't be forced on
  Waydroid and is untested on a device).
  Windows (DirectXGPUDevice over D3D11; the host rasterizes via
  DirectWrite / offscreen D2D / a CPU Gaussian shadow / WIC, and keeps its
  native widget layer — EDIT overlay, Win32 picker/webview children) and
  Linux (Metal's device over Isomer's Metal on the host's OpenGL ES 3.1
  SDL context, swift_gpu/gles; SDL2_ttf / CPU /
  stb rasters; the C renderer keeps its mini GL pipeline solely for the
  drawn control cards + popups) are migrated too — all five
  reimplementation platforms render through the one SwiftGPURenderer.
  Backend pixel checks: swift_gpu's directx_backend_check (Windows) /
  //swift_gpu/gles/tests:gles_swift_gpu_check (Linux, headless EGL with
  EGL_PLATFORM=surfaceless; Mesa's llvmpipe will do).

## Toolchain (MODULE.bazel is heavily commented; read it)

- **Bazel 9.1.1** (`.bazelversion`) builds isomer; a consumer may build with
  **8.5.0 or later** (MODULE.bazel's `bazel_compatibility`; since 0.53, the
  `include()` that held it to 9 gone with rules_swift's release). 8.5 is the
  floor because windows_support (the MSVC runtime, a dependency's) reads
  `module_ctx.facts`. CI's `bazel8` job builds the Storybooks with 8.5.0 on
  each commit on main (`bazel8-apple`, the Apple ones, nightly). What 8 needed: no generic `treat_warnings_as_errors`
  on packages that link a tool for the building Mac (Bazel 8's link repeats
  an `-rpath`, which ld64 warns about; Swift's own
  `swift.treat_warnings_as_errors` stays), and Bazel 9's test-toolchain flag
  only in `--config=windows_tests_on_linux`. A known apple_support issue a
  consumer on 8 met (README, "Bazel 8"): with apple_support's C toolchain
  registered through `--extra_toolchains`, the build-time Swift tools'
  CppArchive fails in the sandbox (no apple-support-ar-wrapper);
  `--strategy=CppArchive=local` works around it.
- **rules_swift 4.4.0.isomer.4** from the registry (after 4.3.0.isomer.1 from
  0.56, .2 from 0.59, 4.4.0.isomer.1 and, at 0.71, 4.4.0.isomer.2): upstream 4.4.0 and three pull
  requests, each a patch from its head: #1860 and #1990 (the wasip1-threads
  SDK beside the single-threaded one) and #1995 (Swift/C++ interop on
  Android); and, from 0.71, a fourth patch, proposed upstream: `implicit_deps`
  on `swift_toolchain` and `swift.android_sdk` (from 0.72 `swift.wasm_sdk`
  too), and the `swift.no_toolchain_implicit_deps` feature, through which
  the Android and web toolchains supply Isomer's frameworks
  (//frameworks/implicit; REPO.bazel turns the feature on for Isomer's own
  packages); and, from 0.72, the worker's spawn on PATH (rules_applejuice's). 4.4.0 has
  #2000 (Android below API 28) and #2032 (proto sources copied with `/.`),
  which 4.3.0.isomer.2 carried, and 4.3.0 the rest of what 4.2.2.isomer.3
  carried (#1989, #1985), #2012 (`swift.android_sdk(url = …)`, Isomer's Swift
  SDKs) and #1999 (explicit C modules declared unsupported for Android and
  wasm, which build their Clang modules implicitly, as before; after a
  change of SDK or rules_swift, an output base's module cache can hold a
  stale build of one, "defined in both": `bazel clean` once). It sorts
  above the 4.2.2 rules_applecross asks for, so MVS keeps it with no
  override in any root (until 0.40 the fork was 4.1.0.isomer.N, held by an
  override every consumer repeated).
- **The Apple targets build on Linux too** (rules_applecross, 2026-10-26;
  the project registry's 0.0.3.1f03f48, its main at 1f03f48, until it has a
  release in the BCR): Xcode 27.0's SDKs from an SDK archive, the Swift
  that built them (6.4.0) for the Apple targets alone (the rest is on
  swift.org's 6.4.2), its clean-room actool, ibtool and codesign, and its
  ported tools from its main (tools/applecross/ported_tools.sha256: their codesign signs
  a Mac app's nested code). rules_apple is the registry's preset 5.3.1.applecross.7
  (rules_apple 5.3.1 with rules_applecross's patches, asking for that
  rules_applecross, which asks for it back), apple_support the BCR's
  2.11.0: no override of either in any root, since 0.40. Since 0.58 they
  are isomer_apple's (apple/module) and isomer's development dependencies:
  isomer asks its consumers for no Apple rules (apple_support only at
  rules_swift's 2.9.1, for the ranking below), so an app on Android and the
  web alone resolves none of rules_applecross's graph
  (docs/platform_modules.md, which maps every non-dev dependency to its
  platform; keep it current when one is added). MODULE.bazel names the SDK archive and the
  tools by placeholders (`https://apple-sdks.invalid/…`,
  `https://ported-tools.invalid/sha256/{sha256}`): each builder's untracked
  .bazelrc.user resolves them, with `--distdir=<a folder with them>` or a
  `--downloader_config` rewriting them to where the builder keeps them
  (an agent's: a Shireworks server's `/files/sha256/<hex>`, its read token
  in ~/.netrc), and turns the toolchains on with `build:linux
  --config=apple_on_linux` (.bazelrc). Without that, Linux builds what runs
  on Linux, and nothing fetches the SDKs: CI never does (the owner,
  2026-11-15: Apple's SDKs may not be redistributed), and builds the Apple
  targets on GitHub's `xcode-27` Macs instead. A Mac builds with its own
  Xcode, as before. Several of the ported tools' pins (actool, ibtool,
  codesign, SwiftUIMacros) are rules_applecross main's, in none of its
  published ported-tools releases.
  Off a Mac a Mac app is arm64 and an iOS simulator app sim_arm64
  (rules_applecross's rules_apple_arm64_default.patch: rules_apple's
  default there was x86_64, which Apple silicon won't open without Rosetta
  nor its simulators install; the `--*_cpus` flags still win); a device
  build names `--ios_multi_cpus=arm64`, and the simulator wants a target
  with no profile (`storybook_ios_sim_application`).
- **`apple_support` must be declared BEFORE `rules_cc`** in MODULE.bazel, or
  rules_cc's local darwin toolchain (no `CC_TARGET_TRIPLE`) outranks it and
  Swift compiles fail with "Invalid target triple: local". So isomer keeps
  a non-dev apple_support (at rules_swift's version, raising nothing) ahead
  of its rules_cc: toolchains rank in the module graph's breadth-first
  order, where rules_swift's own would come a level below isomer's rules_cc.
- **Maven (0.54)**: isomer declares no Maven for its consumers (a module
  extension reads every module's tags, and an embedding app's older
  rules_jvm_external couldn't read isomer's). Isomer's AndroidX is the
  `isomer_android_maven` module (android/maven_module: the `isomer_maven`
  repository and its lock file), a dev dependency of isomer's from this
  checkout and an ordinary one of the examples'; the registry adds it from
  each release's tag, and its MODULE.bazel's version (and its dependency on
  isomer) moves with isomer's. `@isomer//android/maven:androidx` and
  `:compose_compiler` default to `@isomer_android_maven_set`, which the
  module's tag to android/maven/extensions.bzl points at its set; with no
  module there it fails, saying to add it or set the flags.
  rules_android_maven, rules_jvm_external and rules_xcodeproj are dev-only.
  docs/android_maven.md. isomer_apple (apple/module, 0.58) is released the
  same way; tools/released_pins.sh checks both modules' versions, and the
  registry's tools/add_releases.py follows each (`FOLLOWED`, `WITHIN`).
- **Android C/C++** comes from `hermetic_android_toolchains` (keith's):
  `@androidndk//:all` supplies the cc toolchains the Swift Android toolchain
  links through (NDK r30, API 28); `@androidsdk` (SDK 35 / build-tools
  35.0.0) feeds rules_android via `override_repo(rules_android_sdk, androidsdk)`.
  libc++ is linked **statically** by default (upstream's merged choice):
  no libc++_shared.so in the APK. An app sharing C++ objects with another
  library opts into the NDK's libc++_shared.so (`isomer_android_app(libcxx
  = "shared")`, or `--@isomer//swift_ffi/rules:libcxx=shared` for the
  whole build: the toolchain's `static_link_cpp_runtimes` feature off,
  libc++_shared.so picked from the cc toolchain's files and shipped;
  swift_ffi/rules/libcxx.bzl, README "One C++ runtime with other
  libraries").
- **Swift toolchain**: swift.org 6.4.2 host toolchain + matching wasm/Android
  Swift SDK bundles, via rules_swift's `swift` extension. Toolchain versions
  must match the SDK bundle versions exactly.
- The wasm/android targets are plain `swift_library`/`swift_binary`
  (`linkshared` for Android) built through platform transitions in
  `//tools/platforms`. The old `//tools/swift_cross` is deleted.

## Repo state

Everything lives on `main` — the android-rules-migration, renderer-parity,
swift-ffi-integration, and adoption-levels workstreams are all merged and
pushed (docs/*_plan.md files record how each landed). Android builds with
rules_android's `android_binary` + rules_kotlin's `kt_android_library`; the
old bespoke kotlinc/d8/aapt2 pipeline is gone from use, but `tools/android`
still hosts the emulator runner and the Level 4 codegen templates; the
macros (`apk_install_run` among them) are isomer_android's since 0.59
(android/module). iOS device builds need the team's Xcode-managed wildcard
profile ('iOS Team Provisioning Profile: *'); a machine without it fails
them — an environment issue, not code; exclude iOS from wildcard
verification builds. The Storybook is com.LoganShire.Storybook; the
examples' other apps share com.LoganShire.IsomerExamples.

## Build & run (macOS host)

```sh
# Apple
bazel build //isomer/apple/storybook_macos_application/...
bazel run //isomer/apple/storybook_ios_application:storybook_ios_application_project  # Xcode proj

# Android — builds APK, boots the hermetic emulator, installs, launches.
# Compose is the ONLY supported Android renderer. The Android axis is delivery,
# not renderer: [full|partial] x [compiled|wasm] (SwiftUI linked as native
# Swift, vs shipped as an in-process wasm bundle). SwiftGPU still works as a
# library (--es renderer openGL) but is not an endorsed Android app path.
bazel run //isomer/android/storybook_android_application

# Web (wasm) — serves via hermetic Python; DOMRenderer,
# …example_full_webgpu_web_application is the SwiftGPU-drawn twin.
bazel run //isomer/web/storybook_web_application
# Electron desktop wrapper (…webgpu_electron… = SwiftGPU-drawn twin)
bazel run //isomer/electron/example_full_react_electron_application

# Partial (Level 3 embed) variants exist for android/web/electron:
# android: example_partial_{compiled,wasm}_…; web/electron:
# example_partial_{react,webgpu}_… — see README's tables.

# Linux/Windows: Linux builds in a Shireworks container (tools/linux/build.sh) and
# runs on a Shireworks VM, Windows builds and runs on the Shireworks Windows VM (see
# "Platform tiers").
```

## Platform tiers (2026-11-05)

Tier 1 is iOS, macOS, Android and the web (wasm: the browser and Electron);
tier 2 is Linux and Windows. Building an iOS app for Android is Isomer's
headline, and the project's other apps (Visor, Reviews) ship iOS, the Mac
and Android, Android through Isomer. CI (GitHub's own runners alone, since
2026-11-15) builds tier 1 on every change, runs it by hand (verify) and
pictures it ahead of a release (the proof): the iPhone and the Mac on `xcode-27` Macs, Android on
GitHub's x86_64 Ubuntu with KVM, the web in headless Chrome. It builds
Linux on every change and runs it by hand (in the project's image under
Xvfb); it builds Windows on every change, on GitHub's windows-11-arm with
the image's own Visual Studio, and runs it nowhere for now. Never on this
Mac's own screen.
Tier 2's pictures may differ from real hardware (Wine's fonts), which is
acceptable.

- **Every platform's tests on GitHub's runners (2026-11-15).** Each
  platform is built where its tools run (tools/ci/container_build.sh with
  ISOMER_PLATFORMS) and its Storybook tested there or on a runner of its
  own, on its test stories (examples/isomer/tests/platforms/stories.bzl), each
  picture checked for having drawn and kept as the run's `platform-tests-*`
  artifacts:
  - the web and Linux, in the project's image (ghcr.io/attilathefun/visor-agent,
    by digest) on GitHub's arm64 Ubuntu: the web in headless Chrome (Chrome
    for Testing for linux-arm64, MODULE.bazel;
    //tools/testing/browser_check), Linux under Xvfb with Mesa's llvmpipe
    (the host's ISO_SHOT frame dumps; built, run by hand), the GL backend's
    checks on Mesa's EGL, and the core's tests (`//isomer/tests/platforms:all` in
    the examples);
  - Android, built in Swift's image on GitHub's x86_64 Ubuntu (Google's SDK
    and NDK tools and the hermetic JDK for Linux are x86_64, and GitHub's
    arm64 runners have no Rosetta), tested on that runner under Waydroid:
    Android 13 x86_64 in an LXC container on the runner's own kernel, its
    binder module loaded, ready in under three minutes from nothing
    (tools/ci/hosted_waydroid.sh; the workflow's `android` job,
    tools/ci/hosted_android_test.sh, tools/ci/android_test.sh;
    ISOMER_ANDROID_PHONE=emulator gives the x86_64 Android 15 emulator on
    the runner's KVM instead, which sdk_smoke's API 23 and 28 cells keep:
    Waydroid's images are API 30 and 33 alone). A Cuttlefish
    phone in a container with its own KVM (Shireworks' API 22;
    tools/ci/android_device.sh, in git's history) boots far on a Mac but
    doesn't finish: Virtualization's vCPU threads oversleep every timed
    wait (macOS's timer leeway), and WebView's zygote times out starting,
    restarting the system server. On a Linux host with KVM it would be the
    fast path (TODO.md). Waydroid's Android does boot in a container on a
    Mac (Shireworks' `android --config=waydroid`: Android 13, arm64, in
    under a minute), and the proof leases it (tools/proof/proof.py), never
    the Mac's emulator;
  - the iPhone and the Mac, built and tested on `xcode-27` Macs with their
    own Xcode (`verify-apple`, then `apple`: tools/ci/hosted_apple_test.sh
    and hosted_headful_test.sh);
  - Windows: built by CI on GitHub's windows-11-arm, natively
    (tools/ci/windows_build.ps1: swift.org's Swift 6.4.2 for Windows,
    pinned by SHA-256, and the image's Visual Studio and Windows SDK; the
    headful Windows tests take that Swift's own Swift Testing, where a
    build on Linux takes @swift_windows_sdk's, by
    @isomer//tools/windows:on_linux), not run. On Linux only a builder
    with Microsoft's sysroot builds it (`--config=windows_on_linux`,
    tools/windows, ISOMER_WINDOWS_SDKS). It ran under arm64 Wine Staging
    (tools/ci/windows_test.sh, in git's history) and on windows-11-arm
    (tools/ci/hosted_windows_test.ps1) until 2026-11-15.
- **Linux from a Mac**: `tools/linux/build.sh [targets]` builds in a
  container leased from Shireworks (`shireworks.sh lease container`, released
  however the script ends) of Visor's agent image, CI's
  (tools/ci/agent_image: Bazel and the libraries the Linux targets link,
  SDL2, SDL2_ttf, GL/EGL, GTK 3, WebKitGTK, and x86_64 glibc for Android's
  tools, run under Rosetta). The checkout goes in and `--out` comes back
  through Shireworks (put, run, get), nothing mounted, so it runs from any Shireworks
  client; Bazel's tree is the kept volume isomer-linux-build, warm between
  runs, one build at a time; `--stop` releases a lease left over and
  deletes the volume (`shireworks.sh volume-delete`, with a token or a key). It was a
  plain Apple `container` it made itself from 0.38 until 2026-10-31. With
  `--apple-sdks <dir>` (the SDK archive and the ported tools' archives) it
  builds every platform: `tools/linux/build.sh --module examples
  --apple-sdks ~/… <the Storybook's iOS (sim), macOS, web, Android and Linux
  targets>` (3,168 actions from cold).
- **Every platform in a session's container**: the same build runs in a
  Shireworks container lease of Visor's agent image (what a Visor session
  works in: Swift 6.4.0, clang, the Linux libraries, x86_64 glibc, Rosetta),
  the SDK and tools from Shireworks' files: 5 min 50 s from cold. That is
  an agent's; CI's (tools/ci/container_build.sh, .github/workflows/build.yml)
  runs on GitHub's runners alone. The container is arm64: MODULE.bazel
  registers swift.org's ubuntu24.04 toolchains for aarch64 as well as
  x86_64, wasm SDK included (the wasm cell's reactor). tools/proof/proof.py
  run by hand pictures what it builds in a Shireworks Linux VM.
- **Windows on the Shireworks Windows VM** (`shireworks.sh lease windows
  --config=swift-6.3.2`, the build layer tools/ci/shireworks/windows-swift.ps1
  makes): Bazel in MSVC's environment (vcvarsall arm64) with
  `BAZEL_SH` Git's bash, Git's usr\bin on PATH (rules_swift_package_manager
  runs find, cp and od), `--output_user_root=C:/b` (short paths) and
  `--repo_env` for SDKROOT, PATH and MSVC's variables (repository rules see
  nothing else). tools/proof/proof.py
  has the whole recipe. No Swift
  toolchain cross-compiles to Windows.
- docs/open_items.md lists what is open, by tier.

## WasmKit and wasi-threads (0.33; the only engine since 0.38)

Since 0.33 Visor Isomer's iPhone app runs on WasmKit with interpreted
wasi-threads Swift; since 0.38 WasmKit runs reactors on every native host
(WAMR, Isomer's engine before it, and WAMR's AOT tier were removed then:
no wamrc, no `.aot`, no `--define wamr_*`). The engine work Isomer did
(measured against WAMR on the same reactor) is upstream's since WasmKit
0.5.0; what is here is how Isomer runs it.

- **WasmKit** (MODULE.bazel's `wasmkit`: swiftwasm/WasmKit 0.5.0, by tag,
  with one patch until upstream takes it, tools/patches/
  wasmkit_host_linking.patch: the side-modules author's host-linking API
  and cheaper host calls, from AttilaTheFun/WasmKit's isomer/side-modules;
  built by tools/wasmkit/BUILD.wasmkit.bazel after its
  Package.swift, default traits, optimized in every build, for macOS, iOS,
  Android, Linux and Windows) is behind `WasmKitRuntime`
  (//shared/wasm_host:wasmkit_runtime). Apple's WasmView registers it as
  the default engine (`WasmRuntimeRegistry.registerDefault`; an app may
  register its own first); Android's WasmView runs it as a Swift library of
  its own (android/libraries/wasm_view: engine/WasmKitEngine.swift, reached
  from the Kotlin `WasmKitRuntime` through generated bindings), or bound in
  a compiled app's own library (`isomer_android_app(wasm_view = True)`:
  one Swift runtime, each page a tree of its own, `IsoTreeState` and
  `LocalIsoEvents`); the Linux and Windows hosts drive
  `WasmFeatureRuntime` over it. It lays out WASI as the hosts always have
  (/tmp, /home/app, HOME and XDG_*), binds the six iso_hot callbacks and
  swift_ffi through `SwiftFFIHostRuntime` (the dependencies' register
  exports called at launch), and drains jobs on the main queue, held while
  a tree is undrawn. Nothing of Isomer's goes into WasmKit. iOS 18 and
  macOS 15 (WasmKit's Synchronization): so, since WAMR went, WasmView and
  every app that hosts reactors (the examples' wasm cells raised with it). `ISO_WASMKIT_TRACE=1` prints each guest
  thread's instance and each swift_ffi import with the thread it came on.
  The engine tests (examples //isomer/tests/wasm_engines) run it beside JSC and
  WasmEdge.
- **WASI commands**: the checks built for wasm (//foundation/tests,
  //frameworks/*/tests, the Metal translator's, the examples'
  //isomer/tests/sqlite_wasi) run in headless Chrome (0.51):
  //tools/wasm/wasi_run_browser runs a command module in a page's worker,
  by the browser's own engine, over the web's own WASI files
  (runtime/file_system.js: /tmp in memory, so `--map-dir=/tmp::<dir>` is
  that /tmp and no other directory is mapped), the guest's stdout, stderr
  and exit code its own; Chrome for Testing on Linux (MODULE.bazel), the
  Mac's own Chrome there, CHROME or `--chrome=` otherwise. It shares
  browser_check's server and Chrome driver (//tools/testing/browser_driving).
  //tools/wasm/wasi_run runs one under WasmKit with `iwasm`'s options
  (`--dir=`, `--map-dir=<guest>::<host>`, `--env=`; also `--stack-size=`),
  and WASI Threads for a module that imports a shared memory. Since 0.72
  wasi_run_browser runs those too (the threaded SQLite check's): its page
  served cross-origin isolated, the threads Web Workers of
  swift_ffi_runtime.js's `wasiThreads`, which a page's threaded reactor
  runs on as well (docs/web_threads.md).
- **The threads SDK beside the stock one (Isomer's, from isomer-6.4.2.4).**
  rules_swift takes one `swift.wasm_sdk`; rules_swift#1990 (on #1860; in
  the registry's rules_swift) takes two, the threads one's toolchains
  (`@swift_toolchain//:{cc,swift}_toolchain_wasm32_threads_<host>`, registered
  beside the stock ones for the Mac and both Linuxes) requiring
  `@rules_swift//swift/toolchains/wasm:threaded`. A reactor transitioned to
  `@isomer//swift_ffi/rules:wasm32-wasip1-threads` builds with the third
  wasm bundle of Isomer's Swift SDKs,
  `swift-6.4.2-RELEASE_wasm-threads.artifactbundle.tar.gz`
  (AttilaTheFun/isomer_hermetic_toolchains, its sdk/README.md's "The threads
  SDK"): Swift 6.4.2 with swiftlang/swift#92018 patched in (a release has it
  from 6.5), Isomer's Foundation, and libc++, libc++abi and libunwind built
  with threads and WebAssembly exceptions (the standard exnref proposal:
  C++ `throw` and `catch` work in a threaded reactor; a C++ exception that
  escapes into Swift still ends the program). It was AttilaTheFun/swift's
  threads-sdk-6.3.2-1 until 0.41, then none until this one (0.63): the
  threaded reactors and their tests were set aside meanwhile. Its toolset
  adds, for every compile, `-matomics -mbulk-memory -pthread` and the rest;
  for C and C++ `-fwasm-exceptions -mllvm -wasm-use-legacy-eh=false`; for
  Swift `-Xllvm -wasm-enable-eh -Xllvm -wasm-use-legacy-eh=false`; and for
  the link `--import-memory --export-memory --shared-memory
  --max-memory=1073741824 -lunwind`. rules_swift#1860 hands the C options
  to clang's links as well as its compiles, so each threaded link warns
  "argument unused during compilation: '-mllvm -wasm-use-legacy-eh=false'":
  harmless (no warning is an error in a wasm link), and #1860's to fix (a
  compile-only `cc_args` for the toolset's C options), not the toolset's.
  A threaded reactor still names its
  memory flags itself; examples' tap_counter_threads_release.wasm,
  network_probe_threads.wasm and example_full_threads.wasm are the test
  cells, the examples' //isomer/tests/sqlite_wasi:sqlite_file_threads_test and
  //isomer/tests/wasm_engines:wasmkit_threads_test (the Mac and Linux, in CI's
  container) their tests, with wasm_engine_tests' threaded cases on the Mac.
- **The guest's threads.** In a threaded reactor swift_ffi's executor is
  the main actor's only: the platform's default executor, the SDK's pool of
  guest threads, runs everything else (`SwiftFFIExecutorFactory` under
  `_runtime(_multithreaded)`), and `SwiftFFILock` is a pthread mutex. A
  host import called on a guest thread runs on the host's main thread
  (posted when it answers nothing, waited for when it does). Foundation's
  `Thread.isMainThread` there is CWasiThreadIdentity's (the SDK's): the
  thread that ran the constructors. WasmKit's WASI Threads is
  process-scoped: a threaded instance is kept for the life of the process
  (no teardown, no hot reload), and a trap on a guest thread ends the app.
- **ICU in the threads SDK: the -i18n threads bundle** (from
  isomer-6.4.2.10). The plain threads bundle has no ICU:
  swift.org's lib_FoundationICU.a is built without threads (ICU's
  platform.h turns its atomics off on WASI without `_REENTRANT`, so its
  mutexes are empty functions) and none was built for the threads triple.
  `…_wasm-threads-i18n` builds ICU for wasm32-unknown-wasip1-threads with
  `-pthread` (std::mutex locks) and FoundationInternationalization over it.
  Visor's threaded build (`threads_wasm_resource`) still formats its dates
  and numbers itself; its screens match the ICU build's.
- **Shared memory needs WasmKit's guard pages**: a 4 GiB reservation per
  memory and signal-trapped bounds checks, on macOS, Linux, iOS and
  (WasmKit 0.5.0's #527) 64-bit Android, whose reactors run on guard pages
  by default; `canRunThreads` should pass there too (WasmKit makes shared
  memory on Android), unchecked there: no Android test runs a threaded
  reactor yet (wasmkit_threads_test runs on the Mac and Linux).
  Windows checks bounds in software and runs no threaded reactor. `WasmKitRuntime.canRunThreads` tries one; a host
  with both builds of its reactor picks the threaded one only then (an
  iPhone's address space may refuse it; nothing here has run on a device).

## Apple apps compiled against Isomer (0.32)

An Apple app's Swift can be compiled natively against Isomer's frameworks
instead of Apple's (2026-10-13: an A/B of the two on one source, and
Isomer's frameworks where Apple's are too new for an older iOS; the blue
Visor's iPhone app, com.LoganShire.VisorIsomer, was built this way, the red
one with Apple's, until visor#225 removed Visor Isomer's iPhone apps on
2026-11-04; Visor on Isomer is Android and the web now). `isomer_compiled_feature` (apple/compiled/defs.bzl) builds a
feature's libraries in a configuration of their own: //apple/compiled:feature
on (`@isomer//:swift_ui` is then //apple/libraries/compiled_swift_ui, the core
named `SwiftUI`), rules_swift's module mapping //apple/compiled:mapping (every
module that is Apple's name or that the host builds too is compiled under a
name of its own, IsomerCompiledSwiftUI and so on, so the two sides link into
one binary with nothing in common), and the app's `main` renamed
`iso_feature_main`. The feature links
//apple/libraries/compiled_swift_ui:hot_bridge, the reactor's HotBridge.swift
compiled natively (its imports are the host's callbacks,
apple/libraries/native_runtime/iso_hot_native.h); the host app registers
`NativeFeatureRuntime` (the wasm engine seam over the C exports) and shows
`WasmView(provider: CompiledFeatureProvider())`, so WasmView runs it as it
runs a reactor. examples/isomer/apple/tap_counter_compiled_isomer_ios_application is
the example (simulator: `--ios_multi_cpus=sim_arm64`); Visor's whole
client was built so until 2026-11-04 (visor_isomer_compiled_ios). The
features are iOS 16: SwiftUI, Observation and Synchronization are Isomer's
there, Foundation still Apple's. (An app that shows one through WasmView is
iOS 18 since 0.38, WasmView linking WasmKit: the example is.) What the feature's configuration has and what bit:

- **Observation and Synchronization are Isomer's** (since 2026-10-14),
  so a feature runs below Apple's iOS 17 and 18: //apple/libraries/
  compiled_observation is the toolchain's own open-source Observation
  (swift-6.4.2-RELEASE sources; its README says what differs: a pthread
  thread-local, no `Observations`), compiled_synchronization a `Mutex` of
  Isomer's (all the feature libraries use of it). The mapping renames both,
  so `import Observation` and Apple's Foundation's `@_exported import
  Observation` name Isomer's; the binary weak-links Apple's (the host's
  SwiftUI side reads it behind `#available`). `@isomer//:foundation` there
  is a group of the two, so every library that depends on Foundation finds
  them. `@Observable` expands with the toolchain's ObservationMacros plugin.
- **ISOMER_COMPILED_FEATURE** (the compiled SwiftUI's copt): the core
  calls its own Observation's tracking scope (as on wasm and Android), and
  what is Isomer's own carries no iOS 17 or 18 marks (`#if
  !ISOMER_COMPILED_FEATURE` around the `@available`). `TextSelection`'s
  ranges are //apple/libraries/compiled_backports' `RangeSet` there (the
  standard library's needs iOS 18).
- **CoreTransferable is Isomer's** there too (compiled_swift_ui:
  core_transferable, //frameworks/core_transferable's `Transferable` with
  Data, URL, String and Never; Apple's needs iOS 16): the mapping renames
  it, so SwiftUICore's import of it names Isomer's, and ShareLink,
  SharePreview, `dropDestination` and PhotosUI's `loadTransferable` stand on
  it.
- **iOS 16 is the floor** (2026-10-14: stay at 16 rather than
  override the standard library): below it a feature would need the
  standard library's iOS 16 types (`Duration`, `Clock`, `Regex`) of Isomer's
  own. The host side is iOS 18 / macOS 15 since 0.38: WasmView runs
  reactors on WasmKit, which stands on Swift's Synchronization (Mutex,
  Atomic), so the examples' wasm apps (example_full_wasm_ios_application,
  iOS 15 until then) were raised to 18. The tree renderer itself still keeps newer APIs behind availability
  checks from its iOS 15 days.
- RSPM refuses a package to an app below the package's own minimum: an
  app below it lowers the package's with a `patch_cmds` on its
  configure_package (as the compiled blue Visor lowered AgentUI's, iOS 18
  → 16).

- `@isomer//:swift_ui` there is a group (compiled_swift_ui:sdk): SwiftUI,
  PhotosUI, QuickLook (Isomer's `quickLookPreview`, frameworks/quick_look,
  which the host answers with the system's preview: a request layer, as the
  pickers are) and the Isomer module (`@isomer//:isomer` too). Apple's
  PhotosUI and QuickLook would bring Apple's SwiftUI with them, so the
  mapping renames those too. CoreTransferable and UniformTypeIdentifiers
  stay Apple's.
- `canImport(UIKit)` is true there, so a library's Apple branches compile
  against Isomer: that is the A/B. Isomer's SwiftUI imports UIKit on iOS, as
  Apple's does (`keyboardType(_:)` takes UIKit's type), and UIKit loads
  Apple's SwiftUICore, whose `AttributeScopes.SwiftUIAttributes` extends
  Foundation's type in every module that sees it. So in a compiled feature
  Isomer declares no scope of its own: `Text(AttributedString)` reads Apple's
  through `attributes.swiftUI` (SwiftUICore can't be imported by name) and
  matches its colours and fonts with the system's named ones
  (shared/swift_ui_core/AttributedText.swift; those symbols are
  SwiftUI.framework's, which the compiled SwiftUI links). Every other build
  declares Isomer's scope, named `AttributeScopes.SwiftUI::SwiftUIAttributes`
  (a module selector) inside the core, as the cores hosted beside Apple's
  SwiftUI see SwiftUICore's too. A module named SwiftUI on a Mac (the
  terminal host, the wasm libraries a `//...` build compiles for the host)
  must not load Apple's: it crashes the compiler.
- `Image(_ cgImage:…)` there takes Apple's CGImage (PNG-encoded once and
  handed to the host like a guest's picture).
- The A/B (while the blue Visor's iPhone app was built so): it launched
  with visor's fixture (`-visor.fixture snapshot -visor.fixture.screen
  <screen>`) on the harness's simulator, compared with
  tests/snapshots/ios/<screen>.png, which are red Visor's
  (tools/snapshots/pngdiff.py; the status bar overridden as the harness
  does). It found link colours, and `Image(systemName:)` drawn as text
  (a list row's separator started at the symbol); fixed, two screens are
  pixel-identical and the rest differ in an animation's phase.

## SwiftUI's macros (0.39)

`@State` and `@Entry` are macros in Apple's SwiftUI since the iOS 27 SDK,
and in Isomer's (shared/swift_ui_core/Macros.swift), expanded by
//swift_ui_macros:SwiftUIMacros as Apple's plugin expands them (learned
black-box from `-dump-macro-expansions`; compare_with_xcode.sh holds them to
Apple's). Every library compiling the core lists the plugin
(swift_ui_macros/defs.bzl); a core under another module name needs
`-module-alias SwiftUI=<name>` in the modules that use `@State` against it.
Declared only under Swift 6.4 (`#if compiler(>=6.4)`: Apple's expansion
makes a memberwise initializer private before 6.4): on every platform since
0.41's move to 6.4.2 (Apple's alone before); never in hot_swift_ui (the
Playground's compilers run no plugin). docs/swiftui_macros.md.

## Apple's frameworks off Apple (0.31)

An app that imports only Swift, SwiftUI, Metal, Foundation, Observation and
Synchronization builds for every platform: Apple's frameworks on Apple
platforms, Isomer's modules of the same names elsewhere
(docs/isomer_031_plan.md). docs/parity/<Module>.md says what of each
interface is there, what is not, why, and whether it is planned
(tools/parity/parity.py; reasons in tools/parity/reasons/; regenerate
when a public interface changes, and keep "not yet classified" at 0).
tools/parity/stubs.py then writes SwiftUI's planned gaps as unavailable
stubs (shared/swift_ui_core/NotYet.swift, generated: the compiler says "Not
yet in Isomer: <group>"); implementing one means running it again (or
deleting the stub); tools/parity/stubs_skip.txt keeps one out.

- **Foundation** (the Swift SDK's on Android and the web since 0.56; its
  sources are isomer_hermetic_toolchains' `Isomer/Sources`, which were
  //foundation's until then; docs/hermetic_toolchains.md): built over
  swift-foundation (swift-6.4.2-RELEASE, Isomer's patches as commits on
  that repository's `isomer-6.4.2` branch) into Isomer's Swift SDKs, plain
  and -i18n, by its `sdk/build.sh`. ICU is the Swift SDK's prebuilt one, linked
  by name, not swift-foundation-icu built from source.
  FoundationEssentials, plus what corelibs has that apps reach for, written
  in Swift: CharacterSet, NSString's string API (searching, replacing,
  trimming, comparing, percent encoding; built in swift-foundation's
  package, `package_name = "swift-foundation"`, to search with Essentials'
  own helpers), `String(format:)`, NSRange, NSRegularExpression
  (over Swift's Regex, UTF-16 ranges), NSLock/NSRecursiveLock/NSCondition,
  Thread (pthreads; one thread in wasm), FileHandle, NSNumber (Swift's
  numbers bridge to it as on Apple's platforms: `json["n"] as? Int` is an
  exact cast, through `_ObjectiveCBridgeable`, which Swift's runtime honours
  off Objective-C too), JSONSerialization, ISO8601DateFormatter,
  FileWrapper, Bundle (its strings tables, `<language>.lproj/<table>.strings`, read by
  `NSLocalizedString` and `localizedString(forKey:value:table:)` in the
  host's preferred language, ISOMER_PREFERRED_LANGUAGES; on Android
  isomer_android_app's `resources`, unpacked from the APK as Bundle.main), streams, NSObject and
  NSObjectProtocol (identity equality, no runtime), NotificationCenter's
  `post` and block observers (over swift-foundation's registrar, its
  corelibs SPI) with an OperationQueue of blocks (the main queue's on the
  main actor), a session's cookie and credential storage (kept, holding
  nothing), and Dispatch's NSEC_PER_SEC family on Android and wasm. UserDefaults has Apple's
  argument domain: `-key value` among the program's arguments, or, where a
  host starts no program with arguments (Android), in ISO_ARGUMENTS
  (`am start -e ISO_ARGUMENTS '-reviews.fixture YES'`: the generated
  activity sets each ISO_ extra in the environment). The -i18n SDKs' Foundation
  re-exports FoundationInternationalization over the Swift SDK's prebuilt ICU
  (lib_FoundationICU.a); `isomer_web_app(icu_locales = [...])` keeps only
  those languages' ICU data (34 MB → 6-7 MB).
  `--@isomer//foundation:internationalization` built that in when isomer
  built Foundation; since 0.56 it checks that the SDK registered is the
  -i18n one (foundation/internationalization). Isomer's modules in the SDKs
  are built resilient (library evolution), as an Apple SDK's are. Linux and
  Windows still use the toolchain's corelibs Foundation; servers too.
  - `@isomer//:foundation` and `@isomer//:isomer_foundation` are empty
    dependencies since 0.56 (a library needs neither: the SDK's modules are
    found and autolinked), kept for the BUILD files that name them.
  - **FoundationNetworking** (0.39.15): where Isomer's Foundation is the
    Foundation (Android, the web), the SDK has a module of that name too,
    which re-exports Isomer's
    Foundation, whose URLSession, URLRequest and URLResponse are those
    corelibs keeps there. Code written for Linux (`#if
    canImport(FoundationNetworking) import FoundationNetworking`) then sees
    one URLSession. Before, the Android Swift SDK's own FoundationNetworking
    (corelibs') was found, and once Isomer's Foundation had NSObject
    (0.39.3) its URLSession loaded beside Isomer's: ambiguous (the examples'
    //isomer/tests/foundation_networking checks it). The SDK's
    FoundationInternationalization is still importable on Android.
    rules_swift_package_manager keeps the LAST configure_package per
    package and visits the root module first: a dependency's tag beats the
    root's.
  - Isomer's package modules are reached through `one_configuration`
    wrappers (foundation/defs.bzl): RSPM's per-package minimum-OS
    transitions would otherwise build them twice (every Apple platform's
    option is cleared: a web site bundled into an iOS app builds under `ios`).
  - A module renamed away (SwiftUIExtensions before 0.31) can survive as a
    stale .swiftmodule in Bazel's output directory, beside the module that
    replaced it, and shadow it: import the new name and depend on its target.
  - **App files on the web** (wasm/libraries/swift_ui/runtime/file_system.js):
    the guest's WASI file system is one tree, "/" preopened as fd 3, laid
    out as an iOS container: HOME=/home/app, Documents, Library/Application
    Support (XDG_DATA_HOME), Library/Caches (XDG_CACHE_HOME), all told to
    the guest through environ_get (swift-foundation resolves them from
    HOME and XDG_* on WASI); /tmp in memory, /tmp/iso-import the picked
    files (read-only); nothing writable elsewhere (EACCES). Everything
    under HOME persists in the origin's IndexedDB (`isomer-files`, a record
    per file and directory keyed by [app key, path under HOME], a file's
    bytes in 64 KiB block records keyed [app key, path, number] beside it,
    so a write puts only the blocks it touched), read before the reactor
    starts, written within 300 ms of a change and when the page is hidden
    or left; a leaving page's IndexedDB write can be aborted with the page,
    so the blocks unwritten then also go to a localStorage journal
    (`isomer-files:<key>`, up to 1 MB) the next load lays over IndexedDB's
    (rewritten whenever a write completes, so it is never older than
    IndexedDB). Files kept whole before blocks still read, and move into
    blocks at their next write. tests/web_files:blocks_test checks it in
    Node with an IndexedDB of its own. The
    app key is `boot({ bundleIdentifier })` (also the guest's
    `Bundle.main.bundleIdentifier`), else the reactor URL's path: apps on
    one dev server's :8080 share a home unless their pages name
    themselves. No IndexedDB: memory, one warning. `URL.documentsDirectory`
    and its siblings are foundation/Paths.swift's (swift-foundation declares
    them for Apple's framework only).
  - **App files on Android** (android/libraries/swift_ui/kotlin/…/
    AppDirectories.kt, from `IsomerRuntime.prepare(context)`, which every
    surface and the generated MainActivity call before any Swift runs): HOME
    and CFFIXED_USER_HOME (swift-foundation reads it first there) are the
    app's filesDir, with Documents and Library/Application Support
    (XDG_DATA_HOME); Caches are Android's cacheDir/Caches (XDG_CACHE_HOME,
    linked from Library/Caches: not backed up, cleared by the system, as
    iOS's), TMPDIR the cacheDir, ISOMER_BUNDLE_IDENTIFIER the package.
  - **App files under WasmKit** (shared/wasm_host/WasmKitRuntime.swift's
    `makeWASI`): the guest's /tmp is the host's temporary directory's
    `isomer-guest`; a host that sets `WasmKitRuntime.homeDirectory` gives
    the guest that directory as /home/app, with Documents, Library/
    Application Support and Library/Caches made in it and
    HOME/XDG_DATA_HOME/XDG_CACHE_HOME naming them; `bundleIdentifier`
    becomes ISOMER_BUNDLE_IDENTIFIER. Apple's WasmView passes the app's own
    container (`homeDirectory = NSHomeDirectory()`), so a guest's files are
    the app's; Android's Kotlin `WasmKitRuntime` takes a `homeDirectory` and
    `bundleIdentifier` too. Hosts that pass none (the tests, the
    Linux/Windows hosts, Android's WasmView for now) give the guest no home:
    its directories are not writable, and swift-foundation (#2409,
    patched in until a release has it) answers `createDirectory(withIntermediateDirectories:)` there
    with an error rather than recursing past "/".
  - **SQLite** (swift_sql, a Swift package: `@swiftpkg_swift_sql//:SwiftSQL`
    over `//:CSwiftSQL` there): the system SQLite on Apple platforms, SQLite's
    amalgamation with FTS5 elsewhere (options in its Sources/CSwiftSQL/cswiftsql.c). On WASI it uses the "unix-none" VFS (no
    locks: SQLite's WASI default, "unix-dotfile", would leave a lock
    directory in the web's IndexedDB if a page closed mid-transaction) and
    no WAL or mmap, and is thread-safe in a threaded reactor. A database in
    Application Support persists on every host: the web's files above, the
    app container under WasmKit, the files directory on Android.
    The examples' //isomer/tests/sqlite_wasi:sqlite_file_test runs it in
    headless Chrome (//tools/wasm/wasi_run_browser), and
    :sqlite_file_threads_test under WasmKit (//tools/wasm/wasi_run) the
    threaded build with WASI Threads (it compiles SQLite with THREADSAFE=1,
    the single-threaded one with 0);
    examples/isomer/web/files_probe_web_application checks it in Chrome across
    reloads (tools/testing/run_files_check.js, whose window is tall enough
    for the probe's whole report: its list draws only the rows on screen).
  - **PlatformServices** (shared/platform_services) keeps the keychain,
    OAuth, timers, analytics, configuration, the image picker and device
    motion. Its network, file and preferences services are gone since
    0.31: apps use URLSession, FileManager and UserDefaults, and the hosts'
    storage plumbing (WebHost's storageGet/storageSet, AndroidHost's
    fileRead/fileWrite, Windows' iso_read_file) went with them.
  - **Networking** (phase 11): `URLRequest`, `URLResponse`,
    `HTTPURLResponse`, `URLError` (and `Error.localizedDescription`),
    `URLSession` with `URLSessionConfiguration`, data, upload, download and
    WebSocket tasks, completion-handler and async forms, as Apple's
    interface has them, without delegates (foundation/URLSession.swift says
    where each kind of URL goes). file: and data: URLs are read in Swift;
    http(s) and ws(s) go through transports a host installs in
    **IsomerFoundation** (a module of Isomer's Swift SDKs, the toolchains'
    `Isomer/Sources/IsomerFoundation`): `IsomerNetwork.http` (an
    `HTTPTransport`: one exchange, whole bodies, `NetworkTransportError`
    for no response) and `IsomerNetwork.webSocket` (a
    `WebSocketTransport` whose connections send text or data and receive
    messages or `.closed`). With none installed, tasks fail with
    `URLError.notConnectedToInternet`. IsomerFoundation also has
    `IsomerUserDefaults.store`, which the SwiftUI runtime fills from its
    host (Runtime.swift). Foundation reads it all through `internal import`:
    nothing of it reaches an app through `import Foundation`, by the
    rule that the Apple-named modules expose Apple's API only. A host
    implements the swift_ffi interfaces of IsomerNetworkHost
    (shared/isomer_network_host: `HTTPHost`, `WebSocketHost`; a failure
    throws a message led by a `NetworkTransportError.Reason`, "timedOut: …")
    and injects them under `isomerHTTP`/`isomerWebSocket`, which the
    runtime installs at start. The web's are runtime/network.js (fetch, an
    idle timeout restarted by each part of the body; WebSocket, no headers,
    close codes 1000 and 3000-4999 only), injected by boot.js and
    hot_host.js beneath a page's own entries; a page that must reach an
    API through its own server (no CORS headers: a third party's cloud API)
    gives boot()/mountIsomer()/`<Isomer>`/runHotBundle a `fetch` (and a
    `WebSocket` constructor) to use instead of the browser's, or injects
    its own `isomerHTTP`. Apple's WasmView and the Linux and Windows wasm
    hosts inject URLSession and URLSessionWebSocketTask
    (//shared/isomer_network_host/urlsession, over the generated
    //shared/isomer_network_host:wasm_host; FoundationNetworking on Linux
    and Windows) beneath their dependencies at each load; on Apple an
    http: server needs the host app's ATS to allow it. Android's runtime installs its own (`IsomerRuntime.
    prepare` → `installIsomerNetworkHosts`): HTTP over HttpURLConnection
    off the runtime's thread (IsomerHTTP.kt: redirects followed across
    http→https too, error bodies, gzip undone) and an RFC 6455 client of its
    own (IsomerWebSockets.kt: subprotocols, handshake fields, fragments,
    pings, closes); its WasmView injects the same into a reactor
    (WasmNetworkHosts.kt). isomer_android_app's manifest asks for INTERNET
    (`uses_cleartext_traffic` for plain http). The probes:
    `bazel run //isomer/android/network_probe_android_application:network_check
    -- --serial emulator-5554` (and `:network_check_wasm`) in the examples,
    two launches each (files and `@AppStorage` kept between them). //foundation/tests:
    foundation_test runs URLSession over fake transports under WasmKit;
    //tests/web_network:network_test the web's hosts in the hermetic Node.
- **CoreGraphics** (//core_graphics): geometry and CGFloat (a Double on
  every architecture), CGAffineTransform, CGColor/CGColorSpace, CGPath, line
  caps and joins, blend modes. Foundation re-exports it, as Apple's does.
  On Linux and Windows, whose Foundation is still the toolchain's
  (swift-corelibs-foundation, which declares CGFloat, CGPoint, CGSize and
  CGRect with their initializers and most members), it is built with
  `ISOMER_CORELIBS_FOUNDATION` as the rest over corelibs': a declaration
  added to one of those four types must go under `#if
  !ISOMER_CORELIBS_FOUNDATION` when corelibs has it, or `tools/linux/build.sh`
  fails on an ambiguous use.
- **Metal** (//metal/metal, module `Metal`, incompatible with Apple
  platforms): the classic API (no Metal 4, ray tracing, ML, IO, residency).
  `makeLibrary(source:)` parses the Metal Shading Language and translates
  each entry point to WGSL in Swift (metal/isomer_metal/translator: one WGSL
  module per entry point; group 0 a vertex or kernel function's resources,
  group 1 a fragment function's or a kernel's grid size; buffer(n) at
  binding n, texture(n) at 32+n, sampler(n) at 64+n, constexpr samplers at
  96+i). A device records what it is asked into one binary command stream
  per command buffer (metal/isomer_metal/backend/MetalCommands.swift, Metal's
  raw values) for a backend; IsomerMetalWeb's sends it over swift_ffi to the
  page's executor (metal/runtime/isomer_metal_webgpu.js, which makes
  pipeline variants for Metal's dynamic state, bind groups per draw, and
  reads back what the CPU must see).
  - `waitUntilCompleted()` can't block in a browser; completed handlers run
    after readback. A non-private buffer's bytes go to the GPU with every
    command buffer once `contents()` was asked for; GPU writes to it come
    back. Textures come back only after a blit's `synchronize(resource:)`.
    Shader buffer offsets must be multiples of 256 (WebGPU).
  - `MetalView` (Isomer module): an MTKView on Apple; on the web a "metal"
    host view, its own canvas under the DOM renderer (a surface of the
    page's one executor, a frame per animation frame through
    `isoMetalViewFrame`), composited into the frame under the GPU renderer
    (`SwiftGPURenderer.metalViewFrame`). examples/{shared,web,apple}/
    metal_triangle_* is the example.
  - Tests: `//metal/isomer_metal/tests:translator_test` (under WasmKit);
    `tools/metal/validate_wgsl.js` compiles the translator's output with
    Chrome's WebGPU; metal/tests/web + `tools/metal/run_metal_check.js` run
    13 end-to-end checks (compute readback, render readback, textures,
    SwiftGPU's shaders, a canvas frame) in headless Chrome, no server (an
    empty file:// page is a secure context). Chrome's test profile
    (/tmp/iso-cdp-profile) can keep a service worker from another site
    served on the same port: delete it when a page looks like the wrong app.
- **The Apple-named modules are strict subsets of Apple's** (2026-10-12:
  "the swift interface should be a strict subset of the real
  one, and internally the implementation can depend on any of the Isomer*
  libraries"; then "SwiftUI, CoreGraphics, Foundation and Metal should not
  have any public-facing Isomer-specific APIs but they can depend on
  IsomerCoreGraphics, IsomerFoundation, IsomerMetal, IsomerSwiftUI and
  IsomerFFI (all re-exported throught the Isomer umbrella module, though
  that's intended for external consumption)"). Every public declaration of
  SwiftUI, Foundation, CoreGraphics, Metal (and CoreTransferable,
  UniformTypeIdentifiers, PhotosUI) matches one of Apple's (iOS's or
  macOS's) by name, kind and instance-or-static: Apple's full signatures
  (their defaulted parameters too), style protocols with a type per style,
  protocols that require only what Apple's do (Isomer's built-ins adopt
  internal ones: `PaintStyle`, `PrimitiveShape`, `NamedStyle`,
  `PrimitiveGesture`, `_PrimitiveScene`), a primitive's `body` kept out of
  the interface. `@_spi` counts as public; so does a public underscored name
  Apple's interfaces lack; so does a conformance Apple's same type lacks
  (`Hashable` on Metal's C structs, `View` on toolbar items; the marker
  protocols such as Sendable aside, whose graphs differ by tool), and so
  do swift-foundation's own declarations (a patch makes them internal).
  `python3 tools/parity/parity.py --check` fails
  when an Apple-named module has anything of Isomer's own; `--check
  --strict` also when a declaration's types are not one of Apple's
  signatures (the subset is of the .swiftinterface: `init<S:
  StringProtocol>(_ title: S)`, not `init(_ title: String)`; generic
  parameters compared by their constraints, a `some P` parameter being
  one). Run it after any change to a public interface. Missing API is
  fine; extra or differently typed API is not.
  - Isomer's plumbing between its own modules is `package`: every isomer
    Swift target (and the two examples that compile the core) is built
    with `package_name = "isomer"`, which no application has. A new isomer
    target that uses the runtime's plumbing needs it; code an app compiles
    must not (HotBridge.swift is a library, `hot_bridge`, for that reason).
  - What a host or an app uses of Isomer's own is public in an Isomer*
    module beneath the Apple-named one, which reads it: IsomerSwiftUI
    (`HostBridge` with `HostColor` and `ImageStatus`; `RuntimeConnection`
    at `IsomerRuntime.connection`; the IsoFlat tree types), IsomerFoundation
    (the URL transports, UserDefaults' store), IsomerMetal. The Isomer
    umbrella re-exports them with IsomerFFI and IsomerNetworkHost.
  - The cores built on Apple platforms under other module names
    (IsomerCore, IsomerGPUTreeView, the Metal examples') alias `SwiftUI` to
    themselves (`-module-alias SwiftUI=<name>`): the shared source spells
    `SwiftUI.Label<Text, Image>` where a generic parameter shadows the type,
    as Apple's interface does.
  - What Apple's SwiftUI brings along from other frameworks comes from
    //frameworks: CoreTransferable (re-exported, as Apple's is);
    UniformTypeIdentifiers and PhotosUI are imported by name, as on Apple
    platforms. **No UIKit or Dispatch** (2026-10-12: "I really don't
    want any of the Combine or UIKit apis if we can avoid them for the
    same reason I don't want any Objective-C stuff: these exist primarily
    for backwards compatibility and the future is Swift, SwiftUI and
    SwiftConcurrency"). **Combine is in since 0.42** (2026-11-07: "before i
    was trying to avoid combine but i think that will be hard for us. we
    should just implement support for at least the parts swiftui relies
    upon on earlier versions, referring to open combine implementations but
    making our own not depending on them so it is source compatible"):
    `frameworks/combine` is Isomer's own `Combine` (an Apple-named strict
    subset, beneath Foundation, which names `ObservableObject` and
    `Published` from it as Apple's does), and SwiftUI has `@StateObject`,
    `@ObservedObject`, `@EnvironmentObject`, `environmentObject(_:)` and
    `onReceive` (shared/swift_ui_core/ObservableObject.swift). New code's
    models are still `@Observable` (Observation) held in `@State`, passed
    down with `.environment(_:)` and read with `@Environment(Model.self)` or
    `@Bindable`; Isomer's own code and examples use those. Delays and the main actor are Swift Concurrency (`Task`,
    `Task.sleep(for:)`, `@MainActor`), not `DispatchQueue.main`. The
    pasteboard is the Isomer module's `Clipboard.string` (UIPasteboard/
    NSPasteboard on Apple platforms, the host's elsewhere); `Color(uiColor:)`
    and `keyboardType(_:)` exist only where UIKit does (`#if
    canImport(UIKit)` in an app; off Apple nothing sets a field's keyboard
    type now, though the nodes and hosts still carry one). Dispatch
    itself: none on wasm; on
    Android the toolchain's libdispatch, whose main queue the host's
    Looper drains (`_dispatch_get_main_queue_handle_4CF`, an eventfd,
    NativeBridge.watchDispatchMainQueue), so a library's
    `DispatchQueue.main.async` still runs there.
  - `@isomer//:swift_ui` is, on wasm and Android, a group
    (`//<platform>/libraries/swift_ui:sdk`): SwiftUI, PhotosUI (built per
    platform over that SwiftUI), UniformTypeIdentifiers and the Isomer
    module, what an app may import there.
  - On a Mac (the core's host tests) Observation cannot set aside the
    tracking scope a view's body runs in, so an `@Observable`'s change
    marks the views above the reader too (coarser frames there, the mock
    tests say so); wasm and Android track per view.
- **The Isomer module** holds what Isomer adds (WebView, MetalView,
  PlatformViewRepresentable and its per-platform refinements, BridgedView,
  `Color.dynamic(light:dark:)`, `swipeGesture`, `onShake` (iOS's shake
  gesture, Android's accelerometer while a view has one),
  `IsomerScreenshot.capture()` (the window as a PNG: Apple's renderers,
  Android's PixelCopy; nil on the web and desktops), `AppPackages` (other apps:
  installed versions, opening, installing a package; Android's PackageManager
  and PackageInstaller, a Mac's NSWorkspace), `cameraCapture`,
  `VideoPlayer(url:)`, Platform, platform modifiers, JSON, the platform
  bridge) and is the umbrella over the Isomer* modules (shared/isomer/
  Exports.swift). Its names before 0.31, SwiftUIExtensions and
  IsomerBridge, were kept as re-exports until 0.40. On the reimplementation those are
  shared/swift_ui_extensions, over SwiftUI's `package` plumbing:
  `PlatformViewRepresentable` is the Isomer module's own protocol, whose
  body is SwiftUI's `HostViewPrimitive`. The runtime's plumbing (Runtime,
  the renderers, RenderNode, the web/Android host interfaces) is
  `package`; an `@ExportedInterface` protocol declared `package` (or
  `@_spi(X)`) gets its peers declared so too.
- **IsomerMapKit** (0.69) holds Isomer's map (`Map`, `MapCamera`,
  `MapAnnotation`, `MapPolygon`, `MapPolyline`, `MapColor`), apart from the
  Isomer module so `import Isomer` doesn't shadow an app's own types of
  those names: shared/isomer_map_kit off Apple (each platform's
  `libraries/swift_ui:isomer_map_kit`, over its SwiftUI and Isomer modules,
  a module of Isomer's package that reads `Renderer.hostRendersMaps`),
  apple/libraries/isomer_map_kit on Apple (and the SwiftPM product
  `IsomerMapKit`); `@isomer//:isomer_map_kit` picks one. Never add it to
  shared/isomer/Exports.swift or the SDK groups.

## Hard-won gotchas

- **wasm stack size**: the wasm app needs a 16 MiB stack linkopt or it goes
  out-of-bounds in Swift's generic-metadata code. The old `-c opt` crash is
  fixed upstream (rules_swift `--table-base=4096`).
- **JNI entry points in Swift**: `@_cdecl` JNI symbols compiled into a static
  archive get stripped by `--exclude-libs,ALL`. swift_ffi avoids this by
  compiling the generated JNI glue directly as the
  `swift_binary(linkshared)`'s own srcs (the old `jni_exports.lds` version
  script is gone).
- **Kotlin `internal` visibility mangles JVM names** (`fooRaw$module`), which
  silently breaks `Java_*` JNI symbol matching at runtime
  (UnsatisfiedLinkError). Externals bound to JNI must be effectively public.
- **Emulator cold boot**: `apk_install_run` waits for `sys.boot_completed`
  AND `cmd package path android`, but the very first install can still hit
  "Broken pipe" when the system server restarts mid-boot. Retrying the
  install (rerun the target) succeeds.
- **A C function from Swift on wasm: `@_extern(c, "name")`, not
  `@_silgen_name`.** The latter calls it with Swift's convention; wasm-ld
  turns the mismatched call into a stub that traps ("unreachable" at the
  guest's first call). `@_extern` needs the `Extern` feature
  (`#if hasFeature(Extern)`; the wasm and Android SwiftUI libraries have it).
- **Reactors ship dead-stripped** (since 2026-10-11). A swift_ffi reactor
  linked in its development shape (`--export-all --no-gc-sections`) keeps
  every function in the program: Visor's was 83 MB. `isomer_web_app` and
  visor_isomer link twice: once exporting everything, to read the entries
  hosts call (`swift_ffi_*`, `iso_hot_*`, `_initialize`, what the engines
  read: `wasm_export_list`, `swift_wasm_reactor(exports = "host")`), then the
  shipped module exporting just those, without function names in `-c opt`.
  An app with the full Foundation also gets ICU's data less `ICU_DROP`
  (legacy converters, CJK/Southeast Asian word dictionaries:
  `icu_data_library`). A host that looks up a new kind of export by name
  must add it to the entries, or the shipped module drops it.
- **Don't read outputs via `find -L bazel-bin`** — you'll hit stale
  other-config outputs. Use `bazel cquery --output=files <target>`.
- Android license acceptance + `--android_platforms=@rules_android//:arm64-v8a`
  + hermetic remotejdk_17 flags live in `.bazelrc`.

## Working conventions

- Hermeticity is the point: no ANDROID_HOME, no host JDK, no Gradle, no npm.
  Every tool comes from a pinned repository. Keep it that way.
- Apple builds on a Mac take its Xcode; on Linux they take the pinned SDK
  archive and rules_applecross's tools (see Toolchain).
- MODULE.bazel and the `.bzl` files carry deliberate explanatory comments —
  maintain that density when editing.

## swift_ffi integration (on main)

The wasm + Android host bridges ride swift_ffi's generated bindings:

- `wasm/libraries/swift_ui/WebBridge.swift` / `android/libraries/swift_ui/
  AndroidBridge.swift` declare the surfaces (`@ExportedInterface
  WebHost`/`AndroidHost` implemented by boot.js / NativeBridge.kt;
  `@ExportedFunction` exports; `@ExportedStruct` TextMetrics/ImageInfoValue
  replace packed-jlong returns and buffer plumbing).
  `jni_exports.lds` and `wasi_shim.js` are gone.
- The app `@main` runs via an `@_extern(c, ...)` trampoline: symbol `main` on
  Android, `__main_argc_argv` on wasm32; the app swift_library must be
  `alwayslink` (the only reference comes from an archive linked after it).
- `.bazelrc` carries `--strategy=SwiftCompile=local` (swift_ffi macro plugin
  sandbox issue).
- On web swift_ffi generates the bindings as JavaScript, with a `.d.ts`
  (`js_swift_wasm_library`, 0.54; TypeScript compiled by tsc before, which
  put rules_ts, rules_js and a pinned TypeScript in every app's build: they
  are dev dependencies now, and rules_python is gone, its tools Swift).
  The target must be named `app_bridge`; its .js outputs land at the site
  root next to `swift_ffi_runtime.js`, and boot.js and the rest of the
  runtime are served as raw ES modules, NOT bundled — aspect esbuild's
  sandbox plugin rejects cross-package staged entry points, don't try.
- On Android the Kotlin runtime (`dev.isomer.runtime`) compiles against
  the generated `SwiftUIBridge`, so `isomer_android_library` fixes the
  bindings' `java_package` to that package. Any kt library holding
  `setContent {}` composables MUST carry the `compose_compiler_plugin` or it
  throws NoSuchMethodError (Function0 vs Function2) at runtime.

## Each platform's look (2026-10-11)

The targets: the Mac and iOS apps are the reference. The web one column
wide is iOS (26), two columns wide (`isDesktop()`, ≥ 700px) the Mac;
Android leans into Material 3; the GPU renderer keeps one look everywhere.
What carries that, beyond the renderers' own chrome:

- **Hosts translate, the guest stays SwiftUI.** iOS 26 moves a split
  column's `.bottomBar` search field under the navigation bar at regular
  width (`_bottomBarAtTop`) and keeps its buttons at the bottom (an iPad's);
  the desktop web lifts those buttons into the column's top bar
  (`liftedBarButtons`), Android draws the field as a Material search bar
  under the title and the button as a floating action button
  (`MaterialBottomBar`). No idiom flag in the guest.
- **Named grounds.** `groupedBackground`, `secondaryBackground`, the
  elevated pair and `barBackground` travel by name (`fillName`/`bgName`):
  the desktop web paints the Mac's dark greys, Android Material 3 roles
  (`MaterialGrounds`), a floating iOS sheet its glass.
- **Android's scheme** is Material 3 tonal, seeded from SwiftUI's accent
  (the system blue), not dynamic colour: the app's own tinted views are that
  blue, and a wallpaper primary beside them would clash.
- **List rows' traits** (`listRowInsets`, `listRowBackground` with a view)
  are found from the row's content however deep they were applied, as
  SwiftUI's rise (`_ListRowTrait`); a row with its own background gets no
  selection or cell fill from the host (param `rowOwnBg`). A row's
  `.tag` is found through an app's `.modifier(_:)` too.
- **Size classes rebuild.** `Runtime.resize` across 700pt builds the tree
  again (`horizontalSizeClass` comes from the width); hosts that start the
  guest before they know their size depended on it.
- **Parity reports**: docs/parity/ says, per module (SwiftUI, Foundation,
  CoreGraphics, Metal, Observation, Synchronization), what of
  Apple's interface Isomer implements and why the rest is missing
  (tools/parity/parity.py, reasons in tools/parity/reasons/). Regenerate them
  when a module's public API changes. docs/parity/missing/<Module>.md lists
  every missing declaration with Apple's signature, by area and type, with
  the conformances, Sendable and overloads Isomer's types lack: what to pick
  the next work from. docs/parity/superset.md is the other direction: what
  `--check` keeps out (per module, all 0), Sendable where Apple's type is
  not, the Android and CLI builds compared too (parity.py builds their
  graphs), and what the Isomer* modules add. ImageIO (shared/image_io) is
  marked `known_gap` there: reported, not failed, until it is a subset.
- The SwiftUI API audit is `docs/swiftui_api_audit.md` (scripts in
  `tools/swiftui_audit/`); `tests/renderer/APITests.swift` checks what it
  led to.

## Headless verification

**Headless Isomer** (docs/headless.md; a prototype in 0.43): an app built
with `--@isomer//headless` runs on the building machine with nothing drawn,
its UI read and used over standard input and output
(headless/libraries/swift_ui; shared/wire/headless.proto, JSON lines by
default, length-delimited binary with ISO_HEADLESS_PROTOCOL=binary);
IsomerHeadless (headless/isomer_headless) drives it from tests. The
Storybook's headless tests (examples' //headless) run in every CI build, in
seconds. Since 0.49 an app built headless renders through the headless head
(HeadlessHead.swift): each frame laid out as the GPU renderer lays it out
(`Runtime.layoutTree`, which drawTree now calls), nothing drawn, and its
layout served for tests by its IsomerLayoutServer (shared/wire/layout.proto,
`HeadlessApp.layout()`); the driver and the CLI stay frameless. A renderer
of the other navigation kind bound after it (a remote head) makes the
runtime build afresh (`Renderer.bind`, `forgetTreeIfRendererChanged`).

**Driving apps** (docs/drive.md, 0.46; docs/drive_plan.md the design): one
driver protocol (headless.proto) and one session protocol (session.proto),
served by an `IsomerServer` apart from any transport (drive/serving), carried
by adapters: gRPC Swift 2 over HTTP/2 (drive/grpc, primary for remote
driving; macOS 15 and iOS 18, which gRPC Swift 2 marks its API with rather
than raising a package minimum), WebSockets (drive/websocket, SwiftNIO; and
drive/serving's URLSession client, iOS 16+, Android, the web) and standard
input and output or Unix sockets (drive/process). IsomerRemote picks one by
URL. An app built headless serves itself (ISO_DRIVE_LISTEN, tokens) to
drivers and to heads that draw it (docs/remote_sessions.md: the web's
web/remote_client, Android's `IsomerRemote(url)`); drive/driver reads the
screen through the runtime in any host. Headful apps dial out
(ISO_DRIVER) when built with --@isomer//drive:headful (off by default: never
in a release). The `iso` CLI (xplat/iso; `drive/cli`'s `isomer` until 0.49)
keeps apps by name with tokens, drives the selected one, and is the hub apps
dial out to. With none selected it drives the apps attached to the hub on its
machine (ws://127.0.0.1:7710, started in the background if none runs), which
an app built with `--config=cli` dials when launched without ISO_DRIVER (an
Android emulator's as 10.0.2.2), retrying until it's there, under its
platform's name: several at once with `--app ios,android,web` or `--all`
(drive/serving/IsomerDriving.swift). In the examples: `bazel run
//isomer/apple/storybook_ios_application --config=cli` (and the Android and web
Storybooks the same way), then `bazel run //xplat/iso -- tap Tap`. Isomer's
driver scrolls what it uses into sight first (Runtime.reveal), as the Apple
one does. The same SwiftUI
source still builds against Apple's SwiftUI with none of it. Tests: the
examples' //remote (with the headless flag) beside the headless ones, and
//remote:headful_web_test (with the headful flag) on its own.


**A person's own phone is not a test device.** Install a build there when
asked, read the version back, and stop: no launching, tapping or
screenshots unless they explicitly ask. Everything below is simulator,
emulator or desktop browser.

- **iOS simulator**: `example_full_native_ios_sim_application` (build with
  `--ios_multi_cpus=sim_arm64`) has no provisioning-profile requirement —
  the main iOS target needs the Xcode-managed profile this machine lacks.
  Launch hooks (read via `getenv`, NOT ProcessInfo):
  `SIMCTL_CHILD_ISO_OPEN_APP=map` opens a catalog screen directly;
  `SIMCTL_CHILD_ISO_MAP_CAMERA="lat,lon,zoom,bearing,tilt"` sets the Map
  Explorer camera.

- **Web**: two ways, both real browsers.
  - `tools/testing/cdp.py` — stdlib-only headless-Chrome CDP driver (navigate /
    trusted clicks / type / eval / screenshot). Use it instead of synthetic-event
    or `--virtual-time-budget` harnesses, which are unreliable against React 18.
    The DOM renderer exposes committed smoke hooks: `data-tap` ids on tappables,
    `window.__isoSendEvent`, `window.__isoLastTree`. Serve the site first
    (`bazel run //isomer/web/<app> -- --no-open`, defaults to :8080), then
    point cdp.py at `http://localhost:8080/`.
  - **App files** (FileManager on the web, kept in IndexedDB):
    `bazel test //tests/web_files:file_system_test` drives the WASI layer in
    the hermetic Node; `node tools/testing/run_files_check.js <site dir>`
    runs examples/isomer/web/files_probe_web_application across reloads in
    headless Chrome (its own server and profile, both stopped at the end;
    see the probe's BUILD.bazel).
  - **Networking** (URLSession over fetch and WebSocket):
    `bazel test //tests/web_network:network_test` drives runtime/network.js
    in the hermetic Node; `node tools/testing/run_network_check.js <site
    dir>` serves examples/isomer/web/network_probe_web_application from
    tools/testing/network_server.js (HTTP and WebSocket endpoints, Node's
    standard library only) and runs the probe's URLSession checks in
    headless Chrome, then one offline.
  - **Electron** — the same wasm build in Electron's Chromium, screenshotted
    headlessly via a `ISO_SCREENSHOT` hook in `examples/isomer/electron/main.js`:
    `ISO_SCREENSHOT=/abs/out.png [ISO_SCREENSHOT_DELAY=7000] [ISO_RENDERER=dom]
    bazel run //isomer/electron/<app>` loads the site in a hidden window,
    waits for the wasm to render, writes the PNG, and quits. Good for a true
    end-to-end visual check of the packaged site (main.js serves it from the
    `isomer://app/` scheme, a stable origin, so IndexedDB and localStorage
    last across launches, exactly like the shipped desktop app).
  - **iOS Safari** (safe areas, the soft keyboard, Home Screen web apps):
    `examples/isomer/tests/safari_probe` is an XCUITest that drives Safari in the
    booted simulator from a command file (open/tap/type/shot; see
    SafariDriver.swift). Serve the site with no-store caching — a Home
    Screen web app holds on to old modules otherwise. Stop it with `quit`:
    while it runs it holds the examples workspace's Bazel server.
- **Android**: on-device verification IS available in this environment —
  there is a **hermetic emulator** (MODULE.bazel's `rules_android_sdk`
  extension: `android_emulator` + `android_system_image`, AOSP
  `android-34/default`, arm64). Never claim Android is unverifiable. Boot it
  standalone with `bazel run //tools/android/emulator` (`-- -no-window`
  headless); or just `bazel run` an app target — `apk_install_run`
  auto-boots it when no device is connected. Any Swift-compiled-to-wasm
  feature (the Compose `WasmView`, //android/libraries/wasm_view) is
  runnable the same way once wrapped in an `android_binary` + `apk_install_run`.
  `bazel run` on an app target boots the hermetic emulator,
  installs, launches, then **tails logcat (it doesn't exit — that's by
  design)**. If you boot your own `-no-window` emulator for screenshots,
  kill it afterward: a headless instance holding emulator-5554 makes the
  user's windowed `bazel run` appear to "not open". ATD emulator screencap
  doesn't composite overlay Views (EditText/Spinner look empty) — verify
  those via state changes or on web. adb screencaps come back ~2x
  downscaled: compute `input tap` coords from device px (1080×1920).
