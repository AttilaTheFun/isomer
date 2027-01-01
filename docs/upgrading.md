# Upgrading

What a consumer may need to change from one release to the next: renamed or
re-ordered parameters, new enum cases, and changed behaviour. Additions that
need nothing from you are in each release's notes, not here.

## From 0.61 to 0.62 and 0.63

- **Kotlin's `WasmView` takes `treeState` third:** `WasmView(provider, modifier,
  treeState, ffiPrefix, dependencies, …)`. A call that passed `ffiPrefix`
  positionally now passes it as `treeState` and doesn't compile: name it
  (`ffiPrefix = …`).
- **`WasmServiceBundle`'s primary constructor is `(label, module, assets,
  sideModuleOf)`**, `module` a `WasmModuleSource` (`Bytes`, `File`, or `Asset`,
  read in place by the engine). Its `wasm` getter gives a `Bytes` or `File`
  source's bytes and throws for an `Asset`, which has none on the JVM side.
- **`MixedRuntimeError` has two new cases:** `released` (the runtime was
  released while a call waited) and `handOverTimedOut` (the next runtime
  waited too long for the native part). A `switch` over it needs them, or a
  `default`.
- **`isomer_android_app` and `isomer_android_aar` package Swift libraries'
  resources themselves** (each library's `data`, `.lproj` folders included),
  and always declare `<name>_assets` and `<name>_swift_resources`. Remove any
  rule of your own that did this, or the files are packaged twice, and don't
  declare targets with those names beside the app.
- **The hot-reload server listens on `127.0.0.1` by default.** A phone or an
  emulator that isn't on the same host reaches it only with `--host=` (or
  `ISO_HOT_RELOAD_HOST`), for example `--host=0.0.0.0` on a trusted network.
- **Building Apple targets on Linux** takes Xcode 27.2's SDK archive and
  Swift 6.4.2 (0.63).
- **The wasm threads bundle is registered again** (isomer-6.4.2.4): a threads
  SDK you pinned yourself in 0.62 can go.

## From 0.63 to 0.64

- **The wasm threads bundle is isomer-6.4.2.5's:** move a threads
  `swift.wasm_sdk` you pinned to its URL and sha256 (README, "Isomer's Swift
  SDKs"). It adds `import CxxStdlib` and emulated signals; nothing that
  built with isomer-6.4.2.4's needs changing.
- **An Apple app that links SwiftProtobuf statically beside Isomer's tree
  views** (`WasmView`, a remote head): add
  `build --@isomer//:swift_protobuf_in_app_configuration` to its `.bazelrc`
  (and, if its SwiftProtobuf is a module of its own,
  `build --@isomer//:swift_protobuf=<that target>`), so the two are one build
  (docs/compatibility.md, "Swift packages").
- **Wasm pages launch off the main thread** (d3e9304). On Android,
  `WasmView`'s `offMainInit` is on by default: the whole launch runs on a
  background thread (`Dispatchers.Default`), so host imports and
  `engineFactory` are called there during it. A host import that touches
  the UI must hop to the main thread itself, or pass `offMainInit = false`
  for the old behaviour. On Apple, an initial bundle of 2 MB or more is
  parsed off the main thread first (`WasmViewModel.parsesAhead`), so the
  view shows its loading state until the parse is done instead of drawing
  on its first frame; its instantiate and first render still run on the
  main thread.
- **The render log's line** (`ISO_RENDER_LOG`) now ends
  `… ms (build N µs, render N µs)`: a script that parsed it up to `ms` should
  allow for the addition.

From 0.64 on, each release's notes end with an "Upgrading" section for its
own changes, and this page gathers them.

## From 0.64 to 0.65

- **Every Swift SDK bundle is isomer-6.4.2.7's:** move `swift.android_sdk`
  and each `swift.wasm_sdk` you pinned to its URL and sha256 (README,
  "Isomer's Swift SDKs").
- **On WebAssembly, `import Foundation` brings `Dispatch`**, as it does on
  Apple's platforms and Android. Code that declared its own `DispatchQueue`
  (or other Dispatch names) for wasm now clashes with it: remove the shim.
  Code behind `#if canImport(Dispatch)` now takes that path on wasm too.
  Waits never block the one thread there: a `DispatchSemaphore` or
  `DispatchGroup` wait without a timeout that would block stops the program,
  saying so (wait with a timeout, or use `notify`).
- **C++ exceptions on wasm32-unknown-wasip1 are their own SDKs:** code that
  throws and catches C++ exceptions there registers `…_wasm-exceptions` (or
  `…_wasm-exceptions-i18n`) in place of the plain (or -i18n) wasm SDK. Every
  module built with them has WebAssembly's exceptions, so a web app needs
  Chrome or Edge 137+, Firefox 131+ or Safari 18.4+; the plain and -i18n SDKs
  keep running in every browser.

## From 0.65 to 0.66

- **Apple's WasmView launches a large page off the main thread** (#414): a
  bundle of 2 MB or more is parsed, instantiated, initialized and built
  (its first `iso_hot_start`) on a thread of its own, and its first frame
  comes back to the main thread; a smaller one still loads at once. Until
  that frame, the page isn't the running one: events and frames go to
  nothing, and a newer load or the view going away makes the launch give
  up. The guest's host calls are still answered on the main thread. A
  `WasmRuntime` of your own gains `launchOffMain` and `callOffMain`, whose
  defaults run on the caller's thread, so it needs no change.
- **Mixed mode routes a page's every call into the runtime natively** (#416):
  `MixedNativePart.routesAll` is on by default, so a call goes native
  wherever the native part has the function. The build still decides what
  it has: a native part built with a `routed` list routes that list, as
  before, and `wasm_mixed_native(route_exports = True)` (new) makes every
  runtime export an entry point. `routesAll: false` narrows it to `routed`.
- **Linux draws through Metal over OpenGL ES 3.1** (#409, #411): a Linux
  build host needs `libgles-dev` (the apps link `-lGLESv2`), and
  `//swift_gpu/linux` is gone: depend on `//swift_gpu/gles`.
- **Android's GPU renderer draws through Metal over OpenGL ES 3.1** (#412),
  falling back to OpenGL ES 2 where a device has no 3.1; Isomer's Android
  library links `-lEGL` for it. Compose stays the default renderer.
- **A `SwiftGPURendererSurface` of your own** gains `finishDrawing()`,
  called before the host draws over a frame; its default does nothing.
- **swift_ffi on Android decodes an async host answer where it arrives**
  (#407), off the main thread, before the caller resumes; the caller's
  executor is unchanged.

## From 0.66 to 0.67

- **OSLog and `os` are the Swift SDK's on Android and the web.** Isomer's
  Swift SDKs carry them from isomer-6.4.2.7, so Isomer builds its own only
  on Linux and Windows now: `@isomer//:os_log` (and
  `//frameworks/os_log`, `//frameworks/os_log/os`) links nothing on
  Android and the web, and a target that names it there can drop it.
  Building Isomer's beside the SDK's linked two OSLogs (duplicate
  `$s5OSLog…` symbols) for any target compiled against the SDK's.
- **`Runtime.shared` is the current root** (#427), for several features in
  one runtime. It is the root of the task the code runs in, else the root
  the running call named (`Runtime.run(in:)`), else root 0
  (`Runtime.primary`), the one `shared` always was. With one root nothing
  changes. With several, code that kept `Runtime.shared` in a variable
  keeps the root current then, not the one current where it's used: read
  it where it's needed. A model changed from outside every root's calls
  rebuilds the views of each root that observes it.
- **Android's wasm pages launch off the main thread** (#424): parsed,
  instantiated and first built on a thread of their own, then adopted on
  the main thread, which is free meanwhile. A page's engine is made and
  called on the main thread only. Calls that arrive during the launch (an
  async dependency's answer to a request the page made as it started) wait
  and run in order once it has launched. 0.64.1 to 0.66.1 trapped at launch
  with `WasmView`'s default, `offMainInit`; nothing changes for an app that
  set it off.

## From 0.67 to 0.68

- **`--@isomer//:library_evolution` reaches a wasm page's SwiftUI and
  SwiftMap.** With the flag on, the SwiftUI, Isomer and HotBridge a wasm page
  is built with (wasm/libraries/hot_swift_ui) and SwiftMap (Android, the web)
  are built resilient too: a page's own library built with library evolution
  no longer warns at `import SwiftUI`. With the flag on, an exhaustive
  `switch` over one of their enums wants `@unknown default`, as one over
  Apple's SwiftUI does. Off (the default), nothing changes.
- **Library evolution for the whole build:**
  `--features=swift.enable_library_evolution` beside
  `--@isomer//:library_evolution` builds an Android app with wasm pages
  (docs/library_evolution.md, "The whole build resilient"). WasmKit now
  ignores a consumer's library evolution, treat-warnings-as-errors and
  interface features, as Isomer's own packages do: a REPO.bazel patched into
  WasmKit's repository for them can go.
- **rules_swift is 4.4.0.isomer.1** (upstream 4.4.0 with #1860, #1990 and
  #1995 still patched in), in place of 4.3.0.isomer.2. A root that mirrors
  Isomer's patched modules mirrors the new one; a root that patched
  rules_swift 4.3.0 itself rebases its patches on 4.4.0.
- **bazel_features 1.55.0 at least.** apple_support 2.13.0 brings rules_cc
  0.2.29, which asks for it: a root that holds bazel_features lower (a
  `single_version_override`) raises it to 1.55.0 (docs/compatibility.md).
- **rules_android 0.7 is isomer_android's floor** (0.7.3 its default). An
  app on rules_android 0.6 moves to 0.7 with it.
- **A `.plain` button on Android takes no ripple** (#448): its label dims
  while pressed, as Apple's plain button highlights. An app that drew its
  own pressed state on a plain button keeps it; one that counted on the
  ripple gives the button a style of its own.
- **SwiftUI's `colorScheme` follows the system under the `Isomer()`
  composable with no host code** (#447), an activity that handles `uiMode`
  itself included: an app that called `IsomerRuntime.setColorScheme` from
  such an activity's `onConfigurationChanged` for `Isomer()` can stop.
  `IsomerFragment` and `IsomerView` don't follow it themselves yet: under
  them, an activity that handles `uiMode` still calls
  `IsomerRuntime.setColorScheme(newConfig)` from `onConfigurationChanged`.
- **An app's own representable fills the height it's proposed** (#462), as a
  `UIViewRepresentable` does: a host view of a kind Isomer doesn't know (an
  app's `PlatformViewRepresentable`, a bridged view) took a 34 pt height
  whatever its frame said. A representable that relied on that height gives
  itself a `.frame(height:)`; in a stack that proposes no height it still
  takes its intrinsic one.
- **Android keeps a navigation level's saved state by the path to it, not
  its depth** (#471): a screen that replaces another at the same depth (a
  path set anew, a pop and a push in one update) starts at its own top, not
  the last one's scroll position and fields.
- **`toolbarVisibility(_:for:)` and `toolbar(_:for:)` with a `Visibility`
  do what they say for every placement** (#453, #473): `.navigationBar`
  hidden takes the bar and its title away; `.bottomBar` hidden leaves the
  screen's bottom-bar items out, a search field placed there included;
  `.tabBar` hidden takes the enclosing `TabView`'s bar away while that tab
  is shown. They were no-ops before, so a screen that said `.hidden` and
  showed its bar anyway now hides it.

## From 0.68 to 0.69

- **isomer depends on isomer_frameworks** (0.69): Isomer's platform
  constraint (`@isomer//platforms:isomer`, `:is_isomer`, `:not_isomer`,
  `:runtime`) is now defined in isomer_frameworks
  (`@isomer_frameworks//platforms:…`), which depends on nothing of
  isomer's, so a module that doesn't depend on isomer can select on it.
  `@isomer//platforms`' labels are aliases of those and keep working.
  - Taking isomer from the registry by version: nothing to change, isomer
    brings isomer_frameworks at its own version.
  - **Overriding isomer** (`local_path_override`, `git_override`, an
    `archive_override` of a commit): override isomer_frameworks the same
    way, from the same checkout or commit (its `frameworks/module`), as
    for isomer_android:

    ```starlark
    git_override(module_name = "isomer", remote = "…", commit = "…")
    git_override(module_name = "isomer_frameworks", remote = "…", commit = "…", strip_prefix = "frameworks/module")
    ```

    Without it, a commit between releases (whose MODULE.bazel names the
    next release's version) fails as the module graph is resolved:

    ```
    ERROR: Error computing the main repository mapping: in module dependency chain <root> -> isomer@_ -> isomer_frameworks@<version>: module not found in registries: isomer_frameworks@<version>
    ```

    and one that resolves to an older isomer_frameworks (a
    `single_version_override` of it) fails at the first platform:

    ```
    ERROR: no such package '@@isomer_frameworks+//platforms': BUILD file not found in directory 'platforms' of external repository @@isomer_frameworks+
    ```
- **`WebPage` is the Isomer module's too** (0.69; docs/web_view.md): an
  app that imports WebKit beside Isomer on Apple's platforms, and uses
  WebKit's `WebPage`, names it `WebKit.WebPage` (as it names `WebView`
  already). On Android `WebView(url:)` now loads a new URL when it changes,
  where the Compose renderer kept the first one; and neither Android host
  loads the URL again after a redirect took the view elsewhere.
- **`rs_swift_library` takes the caller's `rust_library`** (the rule from
  your own rules_rust): `rs_swift_library(name = …, swift = …,
  rust_library = rust_library)` after `load("@rules_rust//rust:defs.bzl",
  "rust_library")`. It used to load rules_rust itself, which isomer has only
  as a dev dependency, so it couldn't be loaded from another module at all.
- **`Map` and its types moved to `IsomerMapKit`:** `Map`, `MapCamera`,
  `MapAnnotation`, `MapPolygon`, `MapPolyline` and `MapColor` are no longer
  in the Isomer module, and `import Isomer` no longer brings them, so an
  app's own types of those names no longer clash with Isomer's. An app that
  shows Isomer's map adds the dependency, `@isomer//:isomer_map_kit` in
  Bazel (the `IsomerMapKit` product of Isomer's Swift package on Apple
  platforms), and writes `import IsomerMapKit` beside `import Isomer`. The
  API is unchanged. (It isn't MapKit's; Isomer's own `MapKit`, a strict
  subset of Apple's, is to come, and this map is to become it.)
- **swift_ffi's `Lazy` is removed; closures cross instead** (0.69). `Lazy<T>`
  (exported at the top level of `Isomer`, where it shadowed an app's own
  `Lazy`) is gone, with no replacement type: keep your own lazy types and
  capture them in closures.
  - **An exported function returns a closure** where it returned a `Lazy`:
    `func expensive() -> Lazy<String> { Lazy { compute() } }` becomes
    `func expensive() -> () -> String { { compute() } }`. Closures over
    bridgeable value types cross both ways, throwing or not, with any
    arguments (docs/swift_ffi/types.md). The consumer gets a native function
    that keeps the Swift closure alive: Kotlin a function type (was
    `swiftffi.SwiftLazy<T>` and `.value`; for the old caching, wrap the
    function in Kotlin's own `val value by lazy { expensive() }`), C++ a
    `std::function` (was `swiftffi::Lazy<T>` and `.value()`), JavaScript a
    function (was the runtime's `Lazy` and `.value()`), C a handle with
    `swift_ffi_closure_call` / `swift_ffi_closure_release` (were
    `swift_ffi_lazy_get` / `swift_ffi_lazy_release`). Each call runs the
    closure again; a Swift computation that must run once caches in Swift.
    A production reactor's curated export list gets the two new fixed
    entries from `swift_wasm_reactor` itself; a hand-written list exports
    `swift_ffi_closure_call` and `swift_ffi_closure_release` in place of the
    lazy ones.
  - **`@ExportedInterface` methods take closures**, `@escaping` ones, both
    ways (a consumer's closure into a Swift-owned instance, Swift's into a
    consumer's implementation). Closure returns from interface methods are
    refused.
  - **Dependency injection takes an instance or a factory closure**:
    `installDependencies([Key.counter: Lazy<any Counter> { counter }])`
    becomes `installDependencies([Key.counter: { counter } as () -> any Counter])`
    (or the instance, `counter`; the dictionary is `[Key: Any]` and
    `AnyExportable` is gone). A lookup reads both shapes:
    `(dependencies[key] as? Lazy<any Counter>)?.value ?? dependencies[key] as? any Counter`
    becomes `(dependencies[key] as? () -> any Counter)?() ?? dependencies[key] as? any Counter`.
    A factory runs on every lookup: keep what it gave you where you need
    one instance. The closure's type must be exactly `() -> any Counter`
    (spell it with `as` or a typed `let`: `{ CounterImpl() }` alone is a
    `() -> CounterImpl`, which the cast doesn't match).
  - **The wasm hosts' `lazy` flag is `factory`**: the generated
    `Dependencies.<interface>(lazy:_:)` builders (Swift host, JavaScript)
    take `factory:` (default `true`: the guest sees a factory closure; host
    construction is deferred to the first call either way), the C host's
    `<module>_dependency` and `SwiftFFIHostDependency` have `int factory`,
    the Swift host's `SwiftFFIDependency(key:registerSymbol:factory:…)`,
    and Android's `WasmDependency(…, factory = …, …)`.
- **swift_ffi bridges Foundation's `Data`** (0.69) wherever it bridges
  `[UInt8]` (parameters and returns, interface methods, struct fields,
  `Result` and async payloads, closures), in the same wire form and as the
  same consumer types: Kotlin `ByteArray`, TypeScript `Uint8Array`, C++
  `std::vector<uint8_t>`, C `(const uint8_t *, len)`, Rust `Vec<u8>`.
  Nothing to change; `[UInt8]` keeps working.
- **Android: a back SwiftUI doesn't take goes on to the host's own back
  handling** under `Isomer()` and the generated activity's Compose path,
  as it already did under `Isomer(scene)`. It used to finish the activity.
  An app that shows Isomer in one of its own screens now has that screen
  popped (a fragment's back stack), and a whole-app activity gets Android's
  own back: from Android 12 the task's root activity goes to the background
  rather than finishing. `Isomer(onBackUnhandled = …)` runs instead, for an
  app that wants something else (docs/adoption_levels.md).
- **Every Swift SDK bundle is isomer-6.4.2.8's:** move `swift.android_sdk`
  and each `swift.wasm_sdk` you pinned to its URL and sha256 (README,
  "Isomer's Swift SDKs"). Foundation gains `DateFormatter`,
  `NumberFormatter` and a `Formatter` base class on Android and the web
  (README, "Isomer's Swift SDKs isomer-6.4.2.8"); code that formats with
  them builds unchanged there.

## From 0.69 to 0.70

- **The Isomer module builds for Apple apps below iOS 17 again.** 0.69's
  `WebPage` is Observable, which needs iOS 17 and macOS 14, and it said so
  nowhere, so the module failed to build at its declared minimum (iOS 16,
  macOS 13). `WebPage` and `WebView(_ page:)` are now marked iOS 17 and
  macOS 14; `WebView(url:)` keeps the module's minimum. CI builds an app at
  that minimum (`//isomer/apple/minimum_os_application`).
- **Apple's tree head needs iOS 17 and macOS 14** (from 0.69): its nodes are
  Observable, so the views that draw Isomer's tree on Apple's platforms (wasm
  views and pages, the remote head) do too. The Isomer module doesn't depend
  on them.

## From 0.70 to 0.71

- **rules_swift is 4.4.0.isomer.2** (4.4.0.isomer.1 and a fourth patch: a
  toolchain's `implicit_deps` off Apple). A root that mirrors Isomer's
  patched modules mirrors the new one.
- **Isomer's frameworks without a dependency, on Android** (opt in): add
  `implicit_deps = ["@isomer//:implicit_frameworks"]` to your
  `swift.android_sdk`, and a library that imports SwiftUI (or PhotosUI,
  CoreTransferable, UniformTypeIdentifiers, ImageIO) builds for Android with
  no dependency on Isomer named, as against Apple's SDK
  (docs/hermetic_toolchains.md, "Isomer's frameworks without a
  dependency"). A third-party library's patch that adds `@isomer//:swift_ui`
  (or a label flag set to it) on Isomer's platforms, and a wrapper of
  rules_swift's rules that adds Isomer's frameworks to every target, can go
  for Android; they are still needed for the web until 0.72. Your own
  targets that name `@isomer//:swift_ui` are unchanged. Before deleting one,
  look at its sources: on Android `@isomer//:swift_ui` brings the Isomer
  module too, which the toolchain doesn't supply. Code that imports Isomer
  needs `@isomer//:isomer` named, and code that checks
  `#if canImport(Isomer)` does too, or it quietly takes its other branch
  with no build error.
- **Isomer's Swift SDKs isomer-6.4.2.9:** move `swift.android_sdk` and every
  `swift.wasm_sdk` to their new URLs and sha256 (README, "Isomer's Swift
  SDKs").
- **`Locale.current` on Android and the web follows the device.** It was
  always `en_001` (day first), whatever the device's setting. It now comes
  from the device's languages (Android) or the browser's
  (`navigator.languages`), which the hosts pass as POSIX's `LANG` and GNU's
  `LANGUAGE`. A date or number formatted for the current locale changes
  accordingly: an en-US device shows `12/31/1969` where it showed
  `31/12/1969`. Code or tests that relied on en_001 there should pass a
  `Locale` explicitly. On Linux, a program run with `LANG` set now gets that
  locale.

## From 0.71 to 0.72

- **The WebAssembly threads SDK is isomer-6.4.2.10's:** move a
  `swift.wasm_sdk(threads = True)` to its URL and sha256 (README). It fixes
  a lost wakeup in Swift's `Mutex` on wasm threads (a thread could sleep on a
  free mutex), and lets the page's own thread wait in a browser
  (docs/web_threads.md). A threaded reactor that formats dates or numbers can
  take the new -i18n threads bundle instead (`…_wasm-threads-i18n`). The
  other bundles stay isomer-6.4.2.9's.
- **`--config=android_release` shrinks the dex with R8.** An
  `isomer_android_app` without `minify` now follows
  `--@isomer//tools/android:minify`, which `android_release` turns on: the
  app's own Kotlin package, Isomer's runtime (`dev.isomer.**`) and
  `swiftffi.**` are kept whole and nothing is renamed, the rest of Compose
  and AndroidX only as far as it is reached. Kotlin of the app's in another
  package that is reached by name (from Swift through JNI, by reflection)
  needs keep rules of its own (README, "Android release size");
  `minify = False` keeps the old build.
- **rules_swift is 4.4.0.isomer.4** (4.4.0.isomer.2, its `implicit_deps`
  extended to `swift.wasm_sdk`, and 4.4.0.isomer.3's worker spawn on PATH).
  A root that mirrors Isomer's patched modules, or takes rules_swift by
  `archive_override`, moves to the new archive
  (docs/hermetic_toolchains.md, "Building where the internet can't be
  reached").
- **Isomer's frameworks without a dependency, on the web too** (opt in): add
  `implicit_deps = ["@isomer//:implicit_frameworks"]` to each
  `swift.wasm_sdk` you register (the threads SDK's too), as to
  `swift.android_sdk` from 0.71, and a library that imports SwiftUI (or
  PhotosUI, CoreTransferable, UniformTypeIdentifiers, ImageIO) builds for the
  web with no dependency on Isomer named (docs/hermetic_toolchains.md,
  "Isomer's frameworks without a dependency"). A target built against a
  SwiftUI of its own on the web (hot reloading's slim
  `@isomer//wasm/libraries/hot_swift_ui`, say) opts out with
  `features = ["swift.no_toolchain_implicit_deps"]`, or it sees two modules
  named SwiftUI.
- **QuickLook, CoreLocation and AVFoundation without a dependency** too, on
  Android and the web, where the toolchains register `implicit_deps`
  (docs/hermetic_toolchains.md, "CoreLocation and AVFoundation: declared
  by permission"). `@isomer//:core_location` and `@isomer//:av_foundation` can
  go from a library's `deps`; an Android app declares the permissions as
  before (`location = "fine"` or `"coarse"`, `microphone = True`), and that
  is now what links Isomer's CoreLocation and AVFoundation into it. An app
  whose libraries use either without declaring it no longer builds: it
  stops before linking, naming the attribute (it used to build, and the
  location or the microphone was refused on the device). An
  `isomer_android_library` whose embedding app declares them says so with
  `location = True` and `microphone = True`. A web app links both through
  `@isomer//:swift_ui`, with nothing to declare. QuickLook's
  `quickLookPreview` builds on Android and the web (its preview isn't shown
  there yet).
- **`canImport(QuickLook)`, `canImport(CoreLocation)` and
  `canImport(AVFoundation)` no longer mean Apple's platforms.** With
  `implicit_deps` registered, they're true on Android and the web too, as
  `canImport(SwiftUI)` has been. So a library's code behind one of them now
  compiles there. If that code needs something only Apple has, it fails to
  build. That includes UIKit or AppKit, or a file of the library's own that
  is guarded by `canImport(UIKit) || canImport(AppKit)`. For example, a
  `.quickLookPreview` block calling a helper that's compiled only for
  UIKit or AppKit fails with `cannot find '…' in scope`. Guard such code
  by what it needs, `#if canImport(QuickLook) && canImport(UIKit)`, or
  give the helper the same guard as its caller. Grep a package's sources
  for these three before moving it to 0.72.
- **Who can drop which dependency:**
  - A target built **only for Android** could drop `@isomer//:swift_ui`
    from 0.71, and one built **only for the web** can from 0.72, once
    its `swift.wasm_sdk` registers `implicit_deps`.
  - A target built **for Android and the web** (a SwiftPM package's
    `swift_deps.configure_package(target_deps = {...: ["@isomer//:swift_ui"]})`,
    a library both apps share) can drop `@isomer//:swift_ui` once both
    your `swift.android_sdk` and every `swift.wasm_sdk` register
    `implicit_deps`. A third-party library's
    patch that adds them, and a wrapper of rules_swift's rules that adds
    Isomer's frameworks to every target, can go then.
  - **Look at the sources first**, as in 0.71: on Android and the web
    `@isomer//:swift_ui` brings the Isomer module too, which the
    toolchain doesn't supply (docs/hermetic_toolchains.md, "The Isomer
    module isn't implicit"). Code that imports Isomer, or checks
    `#if canImport(Isomer)`, names `@isomer//:isomer` in its place;
    without it the check is false with no build error.
  - The app's own dependency on Isomer stays: it links the frameworks
    (`isomer_android_library`'s host, `isomer_web_app`'s), and a binary
    that imports SwiftUI without being an Isomer app names
    `@isomer//:swift_ui` itself.
  - On Apple's platforms nothing changes: `@isomer//:swift_ui` resolves
    to nothing there, and Apple's SDK supplies Apple's frameworks. Linux
    and Windows have no implicit frameworks yet.
- **Threads in the browser** (docs/web_threads.md). A reactor built for
  `wasm32-wasip1-threads` now loads on the web: `load()` (and so boot.js)
  runs its threads on Web Workers. Its page must be served cross-origin
  isolated (`Cross-Origin-Opener-Policy: same-origin`,
  `Cross-Origin-Embedder-Policy: require-corp` or `credentialless`); on any
  other, `load()` throws, saying so, where before it failed with "the
  reactor imports env, wasi". `js_swift_wasm_library` stages
  `swift_ffi_thread.js` beside `swift_ffi_runtime.js`: a site that copies
  the bridge's files by name copies it too (the `:<name>` filegroup has it).
- **`bazel run` of a web app serves it cross-origin isolated** (COEP
  `credentialless`). A page that frames another origin's page, or loads
  another origin's scripts or fonts with credentials, may be refused there:
  `bazel run //your:app -- --no-isolation` serves it as before, or
  `--embedder-policy=require-corp`. On such a page a `WebView` of another
  origin is a `credentialless` iframe.
- **`wasi_run_browser` serves its page cross-origin isolated** and runs a
  threaded WASI command (a shared memory) on Web Workers; a test that ran
  one under `//tools/wasm/wasi_run` (WasmKit) can move to it.

## From 0.72 to 0.73

- Isomer's Swift SDKs are isomer-6.4.2.11's. Move the Android and wasm
  bundles you register to it (README, "Isomer's Swift SDKs", has each URL and
  checksum). Its wasm bundles carry Swift's swiftToCxx headers, so C++ that
  includes a Swift module's generated header no longer needs
  `@isomer//swift_ffi/rules:swift_to_cxx`; it stays harmless if you keep it.

- Isomer's own SwiftUI and the frameworks beside it now build under their
  own module names: `IsomerSwiftUICore`, `IsomerPhotosUI`, `IsomerQuickLook`,
  `IsomerCoreTransferable`, and `IsomerPortable` and `IsomerPortableMapKit`
  for the portable `Isomer` and `IsomerMapKit`. On the web, Android, Linux
  and Windows, `SwiftUI`, `PhotosUI`, `QuickLook`, `CoreTransferable`,
  `Isomer` and `IsomerMapKit` are now small modules that re-export them, so
  app source, `SwiftUI.Text`-style qualification and Bazel labels are
  unchanged. SwiftPM also offers the new names as products.
- On Linux, Windows and headless, a library that imports CoreTransferable
  and depends only on `@isomer//:swift_ui` fails in 0.73 to 0.78 with
  "no such module 'CoreTransferable'". Add
  `@isomer//frameworks/core_transferable` to its `deps` on those platforms.
  Later releases supply it with `@isomer//:swift_ui` again, and naming it
  stays harmless.
- `String(reflecting:)` of an Isomer type now begins with the real module
  name, for example `IsomerSwiftUICore.Text` instead of `SwiftUI.Text`.
  Update code that compares those strings.

- Apple compiled features now require iOS 17 or macOS 14. They use
  Apple's Observation. The `compiled_observation` and
  `compiled_synchronization` backports have been removed. When importing
  Apple's Synchronization, check the availability of each API you use.
  The portable WebPage load and reload methods require iOS 18 or macOS 15.
- Declare each compiled feature library with `isomer_feature_library` and
  set `entry_point = True` on the one containing `@main`. Pass those
  libraries in `deps` to `isomer_compiled_feature`. Only feature targets
  receive the framework aliases. The `//apple/compiled:feature_on` setting
  is removed, and root aliases no longer switch with it. Remove it from
  your own `select()`s, which otherwise fail before anything is built. See
  [Build modes](modes.md).
- If you load the SwiftUI macro plugin manually, change the module suffix
  of `-load-plugin-executable` from `#SwiftUIMacros` to
  `#IsomerSwiftUIMacros`. Use a matching SDK and plugin. The Bazel plugin
  label is unchanged.

- For an unannotated map, replace `import IsomerMapKit` with `import MapKit`
  alongside `import SwiftUI`. Change the binding to `MapCameraPosition` and
  use `Map(position: $position)`. Frame a region or specify camera distance
  in meters. See [MapKit](mapkit.md) for Linux and SwiftPM imports.

- Android’s SwiftMap engine now provides geometry and frame data only.
  The Android modules no longer export `MapSceneRenderer`. Use the map
  host or SwiftUI `Map` for drawing. The `openGL` launch override still
  selects MetalRenderer on both GLES 3.1 and GLES 2.

- Windows apps keep the same host entry points and `DirectX` driver label.
  MetalRenderer now uses Isomer Metal on Direct3D 11 with a WARP fallback.
  The Windows SwiftMap module supplies the geometry engine only. It no
  longer exports `MapSceneRenderer`. Use SwiftUI's hosted map or see the
  [Win32 example](../examples/swift_map/example_directx_windows_application/ExampleApp.swift)
  for drawing the engine's frames with the shared Metal sources.

- For MapKit camera types on Android and the web, use rules_swift
  `4.4.0.isomer.5`. Add
  `cross_import_overlays = ["@isomer//frameworks/map_kit:cross_import_overlays"],`
  beside `implicit_deps` in `swift.android_sdk` and every `swift.wasm_sdk`
  registration, including the threads SDK. Files that import both MapKit
  and SwiftUI then see [MapCamera and MapCameraPosition](mapkit.md).

- **Android has wasm pages over one shared runtime**, as Apple's
  `WasmPageView` has: the Kotlin `WasmPageHost` and the `WasmPage`
  composable (docs/side_modules.md, "Pages over one runtime"). A compiled
  app whose `"wasm:page"` representables used `WasmPages.register()` (a
  runtime per page) can move to `WasmPages.registerShared(host = …)`. Its
  pages then share one runtime module, launched once, and the module
  bundles become side modules over it instead of reactors.
  `WasmPages.register()` is unchanged.

- In custom hosts, rename `SwiftGPURenderer` to `MetalRenderer` and
  `SwiftGPURendererSurface` to `MetalRenderSurface`. Both are package-scoped.
  Renderer selection flags and host entry points are unchanged.

- The remaining `//swift_gpu/...` targets and the `SwiftGPU` module are
  removed. Replace `GPUDevice` and `GPURenderPass` with Metal devices and
  render command encoders. Android retains its renderer-only GLES 2
  fallback. Windows uses Direct3D 11 with WARP as a fallback. Android
  and Windows map clients should use the built-in map hosts or draw
  engine frames themselves. Neither exports `MapSceneRenderer`.

  When building from a local Isomer checkout, Bazel may report
  `Inconsistent filesystem operations` for the deleted `swift_gpu`
  directory. From the checkout root, run the line for each affected
  workspace to refresh the local Swift package, then retry the build.
  ```sh
  bazel fetch --force --repo=@@rules_swift_package_manager++swift_deps+swiftpkg_isomer
  (cd examples && bazel fetch --force --repo=@@rules_swift_package_manager++swift_deps+swiftpkg_isomer)
  (cd benchmarks && bazel fetch --force --repo=@@rules_swift_package_manager++swift_deps+swiftpkg_isomer)
  ```

- The web target `//swift_gpu/wasm:swift_gpu` is removed. Use Metal on
  WebGPU. The wasm SwiftMap engine now provides geometry and frame data
  only. The built-in map host owns drawing. Custom hosts must draw the
  frame themselves because `MapSceneRenderer` is no longer exported.

- Linux SwiftMap also supplies the engine only. Use the map host for
  rendering, or draw its frames with Metal in your own SDL context.

- The Apple `//swift_gpu/apple:swift_gpu` and `:srcs` targets are removed.
  Replace `MetalGPUDevice`, `GPUSurfaceView` and `GPURenderPass` with
  Metal's device, a MetalKit view and a render command encoder.
- Apple SwiftMap no longer exports `MapSceneRenderer`. For hosted maps use
  `MapView` or the existing `IsomerMapKit.Map` SwiftUI view. The host owns
  drawing and texture storage. The internal Metal scene has no public
  replacement API for drawing frames into a custom surface.

- **An Apple app built with Isomer's driver** (`--@isomer//drive:headful`)
  that links SwiftProtobuf itself: add
  `build --@isomer//:swift_protobuf_in_app_configuration` to that build's
  configuration. Without it the app links two builds of SwiftProtobuf, and
  linking fails with thousands of duplicate symbols. The app's other builds
  don't need it for the driver.

## From 0.75 to 0.76

- **On the web, the page follows the app's `preferredColorScheme`.** Isomer
  sets `data-theme` on `<html>` while the app asks for a scheme. A page that
  sets `data-theme` itself now decides the scheme too: `data-theme="light"`
  stays light on a dark system. Remove the attribute if the page should
  follow the system. An app that asks for a scheme and then gives it up removes
  the attribute.
- **A web `Map` is drawn by the page where the map engine can't run,** in a
  browser without WebGPU and in a project run in the page. It loads
  OpenStreetMap's tiles as images, so a page with a content security policy
  needs to allow them. If you copy Isomer's runtime files by name, add
  `runtime/map_surface.js`: `boot.js` and `hot_host.js` import it.
- **On drawn hosts, an automatic `Menu` is its label alone,** with no border
  or arrow, as on the iPhone and iPad. This includes macOS, Windows and Linux.
  Use `.menuStyle(.button)` to keep the button.
- **On drawn hosts, a scroll view resists a drag past its edge and springs
  back.** On Apple's drawn host, multiline text no longer has extra line
  spacing in its height, so views below it move up a little. Expect both in
  snapshot tests.

## From 0.76 to 0.77

- **A wasm guest, or an app shown from another computer, reads less of the
  host's environment and opens fewer links** (`GuestAccess`,
  docs/remote_sessions.md). It can be code the app doesn't know, so:
  - it reads only the `ISO_` environment variables, and none with `TOKEN`,
    `KEY`, `SECRET` or `PASSWORD` in its name. Before, a guest in
    `WasmView` could read any variable of the app's, and `IsomerRemoteView`
    sent its app every one it was given;
  - it opens only `http`, `https`, `mailto` and `tel` links. On an iPhone or
    iPad it still opens other apps' schemes, but no longer a `file:` URL. On
    a Mac every other scheme is refused: open those from the app. Links in a
    text are held to the same;
  - on Apple's platforms its web views load no `file:` page, and it previews
    only files the person picked for it;
  - on the web, the HTML it shows (`WebPage.load(html:)`) runs in an origin of
    its own: no storage, no cookies, and nothing of the page around it. An
    embedded player that needs its own storage may not work there; show its
    address with `WebView(url:)`.
  An app's own compiled code is not limited, except in web-view mode, where
  it is drawn as a remote app is.
- **A bundle run with `runHotBundle` has a `SecureStore` of its own**, by its
  `bundleIdentifier` (the page's path without one). What a bundle had kept
  isn't found any more: its person signs in again. To give one bundle the
  page's store on purpose, pass it as `dependencies.isomerSecureStore`.
- **Build a page's bindings and its runtime with the same Isomer.** A bundle
  now calls only the JavaScript callbacks made for it, and the generated
  bindings say whose each one is (`registerForeign(dispatcher, runtime)`).
- **`Clipboard.string` reads on every drawn renderer now**, where it read as
  empty: MetalRenderer on every platform, and Isomer's Linux and Windows
  apps, whose Copy also works now. An app that took empty for "nothing
  copied" there gets the text.
- **On drawn hosts, lists, titles and text move a little closer to SwiftUI's.**
  An automatic `List` without sections is a grouped card on iPhone and iPad,
  with its insets. A large title beside a split view's sidebar sits lower. On
  Apple's drawn host text is as tall as its measured line, slightly less than
  before, and text snaps to whole device pixels. Expect all four in
  snapshot tests.
- **On the web, a filled card's `.shadow` is a `box-shadow`**, not a filter.
  Content that sticks out of such a card has no shadow of its own.

## From 0.78 to 0.79

- **An app with an AndroidX set of its own adds `androidx.webkit:webkit`**
  (1.12.1 or later) and exports it (`@maven//:androidx_webkit_webkit`,
  docs/android_maven.md): without it Isomer's Android runtime doesn't
  compile. An app on `isomer_android_maven` has it already.
- **`WebView(url:ephemeral: true)` keeps nothing on Android now**, as on
  Apple's platforms. Where the device's WebView is too old for profiles, the
  app's cookies and web storage are emptied before and after such a view,
  those of its other web views too.
- **A `WebView` takes the space it is offered** off Apple's platforms too. In
  a stack beside other views it was as tall as its page: give it a
  `.frame(height:)` where that is what you want.
- **`Isomer.WebView` is a plain `View` on Apple's platforms**, no longer a
  `UIViewRepresentable` or `NSViewRepresentable`. Its `makeUIView`,
  `updateUIView`, `makeNSView` and `updateNSView` are gone: code that called
  them, or passed it where a representable is asked for, uses it as a view.
- **Apps carry `IsomerThirdPartyNotices.txt`**, the notices of the other
  people's work in them. Isomer's rules put it in. An app assembled another
  way copies it itself: docs/third_party_notices.md says when.
- **`RoundedRectangle`, `Capsule` and `Path(roundedRect:)` give Apple's
  outline**, whose continuous corners differ by a few pixels from the
  circular ones they gave before. A snapshot test of a shape drawn from its
  path, such as a turned one, may need a new picture. A filled
  `RoundedRectangle` and `.cornerRadius` look as they did.
- **A toolbar `Menu` whose label is a symbol shows the symbol**, off Apple's
  platforms, where it said "Menu". It is read by its label's title: a UI test
  that looked for a button called Menu looks for that title.

## From 0.79 to 0.80

- **Isomer can be required by version** in a `Package.swift`
  (`.package(url: "https://github.com/AttilaTheFun/isomer.git", exact: "0.80.1")`),
  so a package that uses it can be required by version too. A pin by
  revision goes on working.
- **A package of yours that wants a swift-syntax older than 604** no longer
  resolves beside Isomer: "'isomer' depends on 'swift-syntax'
  604.0.0..<605.0.0". Isomer took swift-syntax by branch before, which
  overruled the other package's range. Update that package, or overrule its
  range in your application's own `Package.swift`, as before:
  `.package(url: "https://github.com/swiftlang/swift-syntax", branch: "release/6.4.x")`.
  Only an application can do this: a package required by version may not take
  a branch. An application that also takes swift-foundation by branch resolves
  as it did.
- **On Android, a `Grid`'s cells that take what they are offered** (a colour,
  a text field, a navigation stack, an `.infinity` frame) share the width and
  height the others leave, as in SwiftUI, so such a grid is as wide as its
  space. Give the cell a `.frame` to keep a size.
- **On Android, a view with `.fixedSize()`** no longer takes a share of the
  space left in a stack.

## From 0.80 to 0.81

- **A web app built with `-c opt` is optimized by Binaryen's `wasm-opt`**, which
  takes a third off its `app.wasm` (README, "Web release size"). The build
  downloads Binaryen for its machine once (111 MB).
- **On the web, a `Link` is an `<a href>`** and a text with
  `.accessibilityAddTraits(.isHeader)` a heading element, so a browser test
  that found a `Link` as a button finds a link. A `Link` asks the
  environment's `openURL` first, as in SwiftUI.
- **`Text("a").foregroundColor(.red) + Text("b")` colours only the first
  text**, as in SwiftUI, where both were red.
- **Controls drawn by `MetalRenderer` can change size and spacing.** Check
  fixed frames around switches, checkboxes, segmented pickers and bordered
  buttons. The default style follows Jetpack Compose on Android and SwiftUI
  on other platforms.

## From 0.81 to 0.82

- **A WebGPU validation failure now finishes the Metal command buffer with
  status `.error`.** Previously the console warned and the buffer reported
  `.completed`. Completion handlers still run. Check `status` before using
  the results and inspect `error` for the failure. The web backend can
  submit resource writes before a command buffer commits. Such a batch
  belongs to the device and has no command buffer identifier. A validation
  failure there produces a console warning. A later command buffer can
  still report success, even if it uses that resource.

- **Metal vertex layouts now reject unsupported step rates.** Use `stepRate`
  1 for `.perVertex` and, on WebGPU, for `.perInstance`. A different rate
  used to draw as if it were 1. Pipeline creation now throws or passes the
  error to the completion handler. For a larger instance divisor on the
  web, repeat each record for the instances that share it.

- **A `ShareLink` with the system's label is a
  `ShareLink<DefaultShareLinkLabel>`**, as in SwiftUI, for code that spells the
  type out.
- **A wasm feature exports what its host calls because it links
  `hot_bridge`**, so its build needs no `--export=iso_hot_…` options. One that
  has some keeps working, and now hears of its app's scene phase and size
  classes too, if its list lacked them.
- **A `DragGesture`'s `startLocation` and `location` are real positions**, in
  the view, or in the window with `coordinateSpace: .global`. `startLocation`
  was zero off Apple's platforms, and `location` the same as `translation`: an
  app that read `location` as the distance moved reads `translation`.
- **A `DragGesture(minimumDistance: 0)` begins with the press** and ends with
  it, though nothing moved. It said nothing until the finger moved.
- **A web app with `prerender = True`, built with `-c opt`, has its wasm in
  parts:** `app.1.wasm`, `app.2.wasm` and so on beside `app.wasm` (README, "Web
  release size"). Copying or publishing the whole site directory needs no
  change. Something that takes `app.wasm` alone out of the site, or gives
  `boot()` a `bundle` of its bytes, needs the others too: load it by its
  address, or give the bundle its `url`.
- **On the web every `Button` and `NavigationLink` has the role `button`**,
  whatever its style, and Tab reaches it. A browser test that finds buttons by
  role finds more of them. The rows of a picker's menu are `menuitemradio`,
  where they were `menuitem`.

## From 0.82 to 0.83

- **The system colours are iOS 26's.** `Color.red`, `.orange`, `.mint`,
  `.teal`, `.cyan`, `.blue`, `.indigo`, `.purple`, `.brown` and the accent
  colour have new values wherever Isomer draws them. A snapshot test that
  shows one needs a new picture. Where Apple's SwiftUI draws, nothing changes.
- **`Circle` is the largest circle its frame holds** on the web and in
  Compose, where it filled a frame that isn't square with an ellipse or a
  capsule. A view that meant the ellipse uses `Ellipse()`.
- **Compose draws `.shadow`** in its colour and at its offset. It seldom drew
  one, so an app on Android can show shadows it didn't have.
- **A prebuilt page's screens are numbered** (`data-iso-prebuilt="0"`), from
  the narrowest, where they were `phone`, `tablet` and `desktop`: a script
  that looks for those names finds none. A page has as many as the app has
  layouts, six at most.
- **A guide and a module's reference must not have addresses that differ only
  in capitals** (`site_docs`): packaging the site fails, where one of the two
  was lost on a Mac's disk.

## From 0.83 to 0.84

- **A control's literal title is a `LocalizedStringKey`**, as `Text`'s is and
  as Apple's are: `Toggle("**Wi-Fi**", isOn: $on)` has a bold title, where it
  showed the asterisks. That goes for buttons, labels, sections, links,
  pickers, fields, tabs, navigation titles and the rest. A title in a
  `String` is shown as it is. A literal that means its `*`, `_`, `` ` `` or
  `[…](…)` goes in through a `String`, or `Text(verbatim:)` as the label.
- **The page's `--iso-…` CSS variables are the renderer's own**, not for apps:
  a `:root` rule that sets one no longer wins in dark mode. Color an app with
  `.tint(_:)` and its other modifiers.
- **On Android a `GeometryReader` reports fractions of a point**, where it cut
  its size to whole points. One that is resized or animated can report more
  often, and a test that expects a whole number needs the exact size.

## From 0.85 to 0.86

- **Isomer's Swift SDKs are isomer-6.4.2.12's.** Move the Android and wasm
  bundles you register to it (README, "Isomer's Swift SDKs", has each URL and
  checksum). With the ones before, a search or comparison that ignores case,
  accents or width ends the app at the first letter beyond ASCII:
  `"Pokédex".localizedCaseInsensitiveContains("Pl")` is enough.

## From 0.86 to 0.87

- **Isomer's SwiftUI no longer links SwiftProtobuf.** An app that uses it
  names it in its own `deps` (`@swiftpkg_swift_protobuf//:SwiftProtobuf`);
  one that reached it only through Isomer stops compiling. On Android and the
  web an app that links its own no longer gets "duplicate symbol" errors, and
  needs no flag for it. On Apple's platforms
  `--@isomer//:swift_protobuf_in_app_configuration` is only for an app with a
  remote head or the driver now, no longer for `WasmView` alone.
- **The render tree's generated messages are IsomerWire's.** `Wire_Node`,
  `Wire_Patch` and the rest of tree.proto's came with `import IsomerSwiftUI`;
  they need `import IsomerWire` (`@isomer//shared/wire/swift`). The `IsoFlat_…`
  types stay where they were, without their conversions to and from the
  generated ones (`.wire`, `IsoFlat_Node(_ wire:)`).

## From 0.87 to 0.88

- **`.preferredColorScheme` is the whole window's**, as in SwiftUI. A view
  outside the modifier reads the app's choice from
  `@Environment(\.colorScheme)` too; it read the system's before, on every
  platform. An app that asks for no scheme is unchanged.
- **A Linux app follows the desktop's light or dark setting**, where it always
  started light. An app with colours for light alone asks for
  `.preferredColorScheme(.light)`. `ISO_DARK=0` or `ISO_DARK=1` decides
  instead of the desktop, for tests and pictures.
- **A wrapped text on Linux is as wide as its widest line**, not as wide as it
  was offered, as elsewhere: texts of several lines move a little.
- **A page that names the web runtime's files itself** serves
  `runtime/field_text.js` too: `dom_renderer.js` and `boot.js` import it, and
  without it the page stays blank. `isomer_web_app`'s sites have it.

## From 0.88 to 0.89

- **A row that is selected when the app opens shows its detail at once on a
  phone**, as in SwiftUI's `NavigationSplitView`. An app that restores a
  selection and should still open on its list starts with the selection `nil`
  on a phone.
- **`preferredCompactColumn` counts only while no row is selected**, as in
  SwiftUI: choosing a row no longer writes it, and writing `.sidebar` while a
  row is selected does nothing. Setting the selection to `nil` goes back to the
  list.
- **What is in a `DisclosureGroup` or an `OutlineGroup` in a `List` is rows of
  the list**, as in SwiftUI, each with its own height, line and insets; it was
  one tall row. A `Form`'s section shows them the same way. In a
  `List(selection:)` a tap on a group with a tag chooses it, and its chevron
  opens it.
- **A row in a `ForEach` is chosen by its element's id**, as in SwiftUI, in a
  `List(selection:)` or a `Picker` whose selection is of the id's type; it
  needed a `.tag`. A row that is a `NavigationLink(value:)` is chosen by its
  value where the selection is of that type, and isn't opened then: the detail
  follows the selection. A tag of another type chooses nothing.
- **A modifier around several views acts as SwiftUI's does.** `.onAppear`,
  `.onDisappear` and `.task` on a `Group` or a `ForEach` in a stack or a list
  run once for all its views, as the first appears and the last goes; in a
  stack the first two ran once a view. With no view in the group they don't
  run: put one on the stack or list itself if it is to load what the group
  shows.

## From 0.89 to 0.90

- A `Toggle` with `.toggleStyle(.button)` now uses the app's `ButtonStyle`
  when one surrounds it. Previously it kept its default border.
- **Several views directly in a `ScrollView`, a window, a sheet, a cover, a
  popover or a `NavigationStack` stand one below the other**, as SwiftUI has
  them; they were on top of each other. If you relied on that, for a
  background behind the content for example, put them in a `ZStack` or use
  `.background` or `.overlay`. Views in a `GeometryReader` or an `overlay`
  still overlap, as in SwiftUI.
- **`.onAppear` and `.task` around an `if` wait for a view** directly in a
  window or a `NavigationStack`, as they do in a stack and as in SwiftUI: with
  `Group { if let page { … } }.task { page = await load() }` nothing ever
  loads. Show something meanwhile (an `else` with a `ProgressView`), or put it
  in a `ZStack` and the `.task` around that. Around all a `ScrollView`, a
  sheet, a cover or a popover shows they run at once, as before, and
  `.onOpenURL` and `.onReceive` always listen.
- **A tap beside an alert no longer closes it.** One of its buttons does, or
  Back on Android.

## From 0.90 to 0.91

- **A picture takes SwiftUI's size everywhere.** `.resizable()` alone stretches
  it over what it is offered; it kept its proportions. Add `.scaledToFit()` or
  `.scaledToFill()` where it should. One that isn't `.resizable()` is its own
  size, also in a smaller frame, which it spills over; some platforms shrank
  it. `.scaledToFit()` grows a small picture to the room there is, and
  `.scaledToFill()` shows beyond its frame: `.clipped()` or a rounded clip cuts
  it.
- **The `scale:` of `Image(_:scale:label:)`, `Image(decorative:scale:)` and
  `AsyncImage(url:scale:)` counts:** it was ignored. A picture with three
  pixels to a point is a third as large.
- **What is wider than a vertical scroll view lies over both its edges alike,**
  as in SwiftUI, and what is higher than a horizontal one the same. It began at
  the leading edge (or the top). Give it a `.frame(maxWidth: .infinity)` of its
  own, or scroll both ways, if all of it is to be seen.
- **`.clipShape(Circle())` cuts a circle in any frame,** the largest it holds, in
  the middle, as in SwiftUI. In a frame that isn't square it cut a capsule: use
  `Capsule()` for that. What lies in the circle keeps its own corners.
- **A rounded clip doesn't take taps away from a view that had the gesture
  first.** With `.onTapGesture { }.clipShape(Circle())` (or `.cornerRadius`, or
  `Capsule()`) a tap in the corners the clip cuts was lost on the web and
  Android; it counts now, as in SwiftUI and as it did with the gesture after
  the clip.
- **Frames that need more room than there is lie where SwiftUI has them,** on
  the web and Android. A `.frame(width:height:)` keeps its size (Android's
  shrank to the room), and a stack, a padding or a background round some is at
  least as large as they are. What is too much goes over the edges of the first
  frame of a size around it, as that frame is aligned: over the far edge for
  `.leading`, over both alike for the usual `.center`. It was the far one
  whatever the alignment. So a page with a row of frames a little too wide for
  a phone moves out by half of that on each side, as it does on the iPhone.
- **A view with an `.aspectRatio` no longer asks for the height that is left,**
  on the web and Android: its width decides it. And `.fixedSize()` no longer
  grows on its axis. A background behind one may be lower than it was.
- **`.fixedSize()` counts on Linux and Windows,** where it was ignored in an
  app drawn by its host: text that was wrapped there can be one line.
- **`.onAppear` and `.task` around an `if` in a `Tab` wait for a view**, as in
  a window and as in SwiftUI; they ran at once. A tab that loads what it shows
  with the `.task` around an empty `if` stays empty for good: show something
  meanwhile, or put it in a `ZStack` and the `.task` around that. Several
  views in a `Tab` stand one below the other, where they overlapped.
- **Around all an `.overlay`, a `.background` or a `.mask` shows they run at
  once**, without a view too, and not again as views come and go, as in
  SwiftUI.
- **Several views in an `.overlay` or a `.background` are centred on each
  other, and placed by its alignment as one**, as in SwiftUI; each was placed
  by itself. For views that share the corner, put them in a
  `ZStack(alignment:)`. In a `.mask` they stand one below the other.
- **`HStack(alignment: .firstTextBaseline)` puts its views' first lines of
  text on one line**, as in SwiftUI, and `.lastTextBaseline`, which is new,
  their last; the first was the middle. A view without text stands on the line,
  and a symbol as a capital of its size does. On Linux, on Windows and with
  the GPU renderers both are still the middle.
- **`.onKeyPress` asks the outermost handler first**, as SwiftUI does, where it
  asked the innermost. With handlers in one another, one that relied on the
  inner taking a key has to leave it: have the outer return `.ignored` for what
  the inner wants (while its state says the inner view has the focus, say), or
  put the one that should win on the outside. docs/keyboard.md has the order.
- **A plain key's `.keyboardShortcut` doesn't fire from a text field** on the
  web: Space or a letter is typed, as in SwiftUI. It was the shortcut's.
