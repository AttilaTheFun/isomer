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

## From 0.66 to 0.67

- **OSLog and `os` are the Swift SDK's on Android and the web.** Isomer's
  Swift SDKs carry them from isomer-6.4.2.7, so Isomer builds its own only
  on Linux and Windows now: `@isomer//:os_log` (and
  `//frameworks/os_log`, `//frameworks/os_log/os`) links nothing on
  Android and the web, and a target that names it there can drop it.
  Building Isomer's beside the SDK's linked two OSLogs (duplicate
  `$s5OSLog…` symbols) for any target compiled against the SDK's.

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
