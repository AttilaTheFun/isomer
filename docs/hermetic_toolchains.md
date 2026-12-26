# Isomer's Swift SDKs (0.56)

Isomer's Foundation built into the Swift SDKs themselves, so that every
`import Foundation` on Android and the web is Isomer's: an app's own Swift,
a Swift package's, a Bazel module's, with no `@isomer//:foundation` edge
anywhere and no corelibs Foundation beside it. A consumer registers them
with one line a platform, in the `swift` block it already has (README,
"Isomer's Swift SDKs").

## Why

Until 0.56 every library that imported Foundation on Android or the web had
to depend on `@isomer//:foundation` (a Swift package through
`configure_package(target_deps = …)`), or it found the Swift SDK's corelibs
Foundation, which linked beside Isomer's: duplicate symbols, or (on Android)
OpenSSL's symbols undefined, since corelibs' FoundationNetworking needs
them. Every package an app took needed that edge declared, and a package
nobody declared failed late. With the SDK's Foundation being Isomer's,
nothing needs declaring.

## The spike (2026-11-15)

Android arm64, swift.org's 6.4.2 SDK, in a leased container: corelibs
Foundation, CoreFoundation, curl, libxml2 and OpenSSL taken out, Isomer's
Foundation family put in, the SDK registered with rules_swift as any other.
A plain library that only imports Foundation, a SwiftProtobuf user with its
Foundation edge removed, and the Android Storybook each linked exactly one
Foundation, Isomer's. The SDK's static libraries went from 208 MB to 144 MB.
What it taught:

- **Autolink entries are fixed when the importing module compiles.** A
  module's object records the libraries its imports name, by their link
  names at that moment; a link directive added afterwards changes nothing.
  So the family is compiled with `-module-link-name` for every module, and
  the helpers no client imports are folded into the archives clients do
  autolink: swift-collections and the C shims into FoundationEssentials',
  IsomerFoundation, IsomerDispatchTime and (on wasm) CWasiThreadIdentity
  into Foundation's. swift.org's SDK does the same with swift-collections
  (`_FoundationCollections`).
- **A module imported internally autolinks nothing for its clients.**
  FoundationInternationalization imports ICU (`_FoundationICU`) internally,
  so it asks its clients for it by `-public-autolink-library`, as
  swift-foundation's CMake build does.
- **One object a module.** A static archive's member is linked only when a
  symbol in it is wanted, and a file of conformances alone defines nothing a
  client names: Foundation's NSNumberBridging.swift (Swift's numbers
  bridging to NSNumber, which `json["n"] as? Int` needs) was dropped, and
  the cast failed. So each Swift module is compiled whole into one object
  (`-num-threads 0`): a module linked at all is linked whole, as Bazel links
  a library built from source, and `--gc-sections` still drops what
  nothing reaches. (Not objects merged by `ld -r` afterwards: wasm-ld's
  loses the retain flag on Swift's metadata, which the final link then
  collects.)
- **rules_swift took an Android SDK by checksum only**, its URL
  download.swift.org's. rules_swift#2012 adds `url` (below).

## The repository

[AttilaTheFun/isomer_hermetic_toolchains](https://github.com/AttilaTheFun/isomer_hermetic_toolchains),
a fork of swiftlang/swift-foundation, public. A branch per Swift release,
`isomer-<version>` (`isomer-6.4.2` first): swift-foundation's release tag,
then Isomer's patches as commits (those isomer applied to swift-foundation
until 0.56: #2409's createDirectory at the root, the SDK's ICU linked by name
and Android's fts_open, `package` on the Essentials helpers Isomer's
Foundation searches strings with, Apple's signatures where swift-foundation's
differ), then Isomer's additions, rebased onto each new release.

On that branch, beside swift-foundation's sources:

- `Isomer/Sources`: what Isomer adds to Foundation (isomer's `foundation/`
  until 0.56: the classic-Foundation layer, URLSession over the host's
  transports, Bundle's strings, UserDefaults, …), and the modules an SDK
  carries with it: FoundationNetworking, IsomerFoundation, CoreGraphics,
  Combine, IsomerDispatchTime, IsomerFoundationInternationalization. Their
  targets follow swift-foundation's in its Package.swift, so a release's
  manifest rebases under them.
- `sdk/build.sh <sdk>`: swift.org's SDK for the target, corelibs Foundation
  out, the family in, built `-c release` by SwiftPM in a Linux container;
  then a client package built against the result and checked: what `import
  Foundation` autolinks, that the program has Isomer's Foundation and
  nothing of corelibs', that a resilient library at `-library-level api`
  can publicly import Foundation, CoreGraphics and Combine, and on wasm the
  program and two swift-testing tests run under the toolchain's WasmKit;
  then sdk/check's `sdk-check` on the bundle ("The SDKs' checks", below).
  Reproducible: the same bundle from any checkout, its file times those of
  the last commit to what goes into it.
- `.github/workflows/isomer_sdk.yml`: the four SDKs built and checked on
  each push to an `isomer-*` branch, and a release run by hand (`run:
  release`) that also builds a consumer against them and drafts the release
  ("The SDKs' checks").

## The SDKs

Each a swift.org 6.4.2 SDK with the family switched in, in two variants:

| | plain | -i18n |
| --- | --- | --- |
| Android (aarch64, x86_64, armv7) | `swift-6.4.2-RELEASE_android.artifactbundle.tar.gz` | `swift-6.4.2-RELEASE_android-i18n.artifactbundle.tar.gz` |
| WebAssembly (wasm32-unknown-wasip1) | `swift-6.4.2-RELEASE_wasm.artifactbundle.tar.gz` | `swift-6.4.2-RELEASE_wasm-i18n.artifactbundle.tar.gz` |

released as `isomer-6.4.2.N` (from .1), at
`https://github.com/AttilaTheFun/isomer_hermetic_toolchains/releases/download/isomer-6.4.2.N/<name>`.
isomer registered isomer-6.4.2.1 in 0.56 and 0.57, isomer-6.4.2.2
(its Android SDKs at API 23, "The SDKs' checks") from 0.58, and
isomer-6.4.2.3, then isomer-6.4.2.4, in 0.63, isomer-6.4.2.5's threads
bundle from 0.64 (emulated signals and the CxxStdlib overlay in the threads
SDK; the other bundles stay at .4), and every bundle of isomer-6.4.2.7 from
0.65 (emulated signals on every wasm target, `Dispatch` on wasm,
`URLSession`'s bodies as they arrive and its delegates, `os` and `OSLog`; and
the wasm-exceptions bundles, wasm32-unknown-wasip1's runtime built with C++
exceptions and the CxxStdlib overlay, for code that needs them), and every
bundle of isomer-6.4.2.8 from 0.69 (`DateFormatter`, `NumberFormatter` and a
`Formatter` base class in Foundation), and every bundle of isomer-6.4.2.9 from
0.71 (`Locale.current` and the preferred languages from `LANG`, `LC_ALL` and
`LANGUAGE`). .3: Swift's C++ interop on
wasm (the wasi-libc module map's cycle with libc++'s broken, libswiftCxx.a
beside the static stdlib) and `NSLog` on Android (logcat) and wasm (standard
error). .4: a third wasm bundle,
`swift-6.4.2-RELEASE_wasm-threads.artifactbundle.tar.gz`
(wasm32-unknown-wasip1-threads: Swift 6.4.2 with swiftlang/swift#92018's
multi-threaded Concurrency, libc++ with threads and WebAssembly exceptions;
plain, no ICU; isomer registers it beside the wasm SDK, `threads = True`,
and builds and tests its threaded reactors with it), and `URLSession`'s downloads written to a file as they
arrive (IsomerFoundation's `HTTPTransport.download(_:to:)`).

- **Minimum**: the Android SDKs' is API 23, swift.org's: every library in
  them is compiled for `<arch>-unknown-linux-android23` (from
  isomer-6.4.2.2; isomer-6.4.2.1's for 28), and their swift-sdk.json's
  lowest triple says so, which rules_swift#2000 reads to fail a target
  below it. The SDK's build fails if the two differ.
- **Plain**: Foundation without FoundationInternationalization, and no ICU
  linked: `Calendar`'s symbols English, formatting and parsing absent, as
  isomer's Foundation was without `--@isomer//foundation:internationalization`.
- **-i18n**: Foundation re-exports FoundationInternationalization, which
  links the SDK's own ICU (`lib_FoundationICU.a`, swift.org's): dates,
  numbers, lists and measurements formatted as on Apple's platforms. ICU's
  data is tens of megabytes of an app; on the web `isomer_web_app(icu_locales
  = [...])` keeps only the languages named (tools/wasm/icu_data, as before:
  it trims the data the link reads from the SDK's ICU), and ICU_DROP leaves
  out the legacy converters and the CJK word dictionaries.
- **Resilient**: Isomer's own modules in the SDKs (Foundation,
  FoundationNetworking, IsomerFoundation, CoreGraphics, Combine) are built
  with library evolution, as an Apple SDK's Foundation is, so an app's
  library built for distribution can import them publicly
  (docs/library_evolution.md measured no frame time and about 3% of the
  library for all of Isomer's modules). swift-foundation's own modules stay
  as upstream builds them.
- **Not in them**: XCTest on wasm (corelibs XCTest is built on corelibs
  Foundation; swift-testing stays, over this Foundation), corelibs'
  FoundationXML, and, on Android, curl, libxml2 and OpenSSL, which only
  corelibs' FoundationNetworking used. The Android SDKs' dynamic resources
  stay swift.org's: rules_swift links Swift statically.
- **What `import Foundation` links**: a library that imports nothing of
  Isomer's but Foundation still links some of Isomer's modules, because the
  SDK's Foundation is built on them, as Apple's is on its neighbours:
  - CoreGraphics, which Foundation re-exports (`CGFloat`, `CGPoint`…);
  - Combine, whose `ObservableObject` and `Published` Foundation names;
  - IsomerFoundation (the host's network transports and UserDefaults' store)
    and IsomerDispatchTime (Dispatch's time types), folded into Foundation's
    own archive;
  - in the -i18n SDKs, IsomerFoundationInternationalization (and through it
    swift-foundation's FoundationInternationalization and the SDK's ICU).

  That is the SDK's Foundation itself, not an app's Isomer: a library on
  these SDKs links them whether or not the app uses Isomer's SwiftUI, and
  `--config=android_release`'s linker drops what of them nothing reaches. A
  library that must link only the toolchain's runtime imports neither
  Foundation nor anything that imports it (FoundationEssentials stays
  swift-foundation's own, with no Isomer modules beneath it).

## The SDKs' checks (0.58)

isomer-6.4.2.1, the first release, failed an app at minSdk 23: its Android
SDKs' libraries were compiled for API 28 (sdk/build.sh's `API`), while
their swift-sdk.json, swift.org's, named 23 as the lowest, which is what
rules_swift#2000 reads as the SDK's minimum. FoundationEssentials then took
Bionic's `getgrgid_r` and `getgrnam_r` (API 24), where swift.org's build at
23 compiles swift-foundation's fallback, and the link failed with both
undefined, on every architecture, plain and -i18n. isomer-6.4.2.2 builds
everything at 23, and these guard the SDKs from then on:

- **In the SDK's build** (isomer_hermetic_toolchains' sdk/build.sh, every
  CI build): `sdk-check` (its sdk/check, a Swift program built by the
  build's toolchain), for each architecture and each module the build made,
  on the packed bundle:
  - `autolink`: `import M` autolinks `-lM`, and every library an import
    names is in the SDK or the platform's sysroot (Bazel lists no SDK
    archive: an import that names nothing links nothing);
  - `pairing`: a client referencing every public global, static and
    conformance of the module needs nothing its archives don't define, so
    the binary module and its archive come from one build (a module from a
    build without library evolution, beside an archive from one with it,
    leaves the stored properties' addressors undefined);
  - `undefined`: every archive's undefined symbols resolve against the
    SDK's archives and the platform's libraries at its minimum (the NDK's
    API-23 libc, libm, libdl and liblog stubs, its static C++ runtime,
    compiler-rt and the unwinder; on wasm WASI's libc).
  And the build fails if the swift-sdk.json's lowest triple isn't the API
  the libraries are compiled for (isomer_hermetic_toolchains' sdk/README.md).
- **A consumer's build** (tests/sdk_consumer, driven by
  `bazel run --symlink_prefix=/ //tools/ci/sdk_smoke`: no convenience
  symlinks at isomer's root, where Package.swift's Isomer target, whose
  path is ".", would take what is under them for resources): a module
  shaped as an app outside this repository: isomer by version from the registry (or this checkout for a
  candidate), Bazel 8, Android at minSdk 23 on the -i18n SDK, a
  kt_swift_library's JNI library (swift_binary(linkshared)), a dependency
  module whose swift_deps usage is `isolate = True`, bazel_features held at
  the root to the oldest rules_swift asks for, and rules_android at 0.7.3
  (isomer_android's floor is 0.7), its tools' Maven pinned by isomer's lock
  file. Its library touches every
  module the SDKs carry: Foundation's globals and statics, FileManager's
  attributes (the owner and group lookups), NotificationCenter's Combine
  publisher, Combine, CoreGraphics, FoundationNetworking, numbers bridged to
  NSNumber, Isomer's `Bridge` (on Android: Isomer's modules want a host's
  functions a bare WASI runtime hasn't), a package of the isolated graph,
  and with the -i18n SDK dates and numbers formatted. `sdk_smoke cell`
  writes what a consumer's upgrade changes (cell.MODULE.bazel and cell.bzl:
  isomer, the SDKs' URLs and checksums from their .sha256 files, the NDK's
  API level, rules_android); `sdk_smoke build` links the JNI library for
  aarch64 and x86_64 (armv7 once rules_swift builds it: TODO.md; the SDK's
  own checks cover it),
  builds the APKs, and runs the same checks as a WASI command under WasmKit;
  `sdk_smoke run-android` runs an APK on an emulator and reads the checks
  from its log; `sdk_smoke run-old-android` runs the arm64 APK's checks by
  Android 6's or 9's own runtime, C library and loader, with no emulator:
  Google's arm64 emulator image for that API, unpacked into a directory and
  entered with chroot, in any arm64 Linux container (as root; it wants curl,
  unzip and e2fsprogs' debugfs). It catches what an old Android refuses in a
  library (relocations its loader doesn't know, functions its C library
  hasn't) and runs the bridge's own Kotlin and JNI, from a `main`
  (SmokeMain.kt); it doesn't install the APK or launch its activity.
  Each run also loads three libraries that Android has to refuse, or load
  (relocations and a C function from Android 9, a library cut short), so
  the check can't quietly stop failing.
  isomer's CI (`run: sdk-smoke` and `run: release`,
  build.yml) builds each cell, plain and -i18n at API 23 and 28, first at
  the previous release and then upgraded in the same output base to the
  commit, with the SDKs isomer registers, and runs the x86_64 APK on
  GitHub's KVM emulator at the cell's API. The build's job (in a
  container) hands the emulator's job (on the runner itself, for its KVM)
  the APK and its cell.bzl as one artifact, the workspace's `.ci/sdk-smoke/`
  named relative to the workspace: in a container job `${{ runner.temp }}`
  is the runner's directory, not the container's, and of two files named
  under it only one was found. The emulator's job builds sdk_smoke there,
  whose FoundationNetworking links libcurl, so it installs libcurl's
  development package first (the runner's image hasn't it).
- **A release of the SDKs** goes as isomer's do (AttilaTheFun/reviews'
  docs/RELEASE_PROCESS.md): isomer_hermetic_toolchains' isomer_sdk.yml,
  dispatched by hand with `run: release` on the release branch
  (isomer-6.4.2), builds and checks the four SDKs, then runs this consumer
  against them before any release exists, as an app fetches them, by URL
  and sha256: isomer main's tests/sdk_consumer, the SDKs served from the job
  (a draft's assets need a token), each cell upgraded from the SDKs isomer
  registers now, its x86_64 APK on the emulator. Then `sdk-check draft`
  (its sdk/check) drafts the release, `isomer-6.4.2.N` (N from the
  repository's releases and tags, as isomer's version_from_tags.sh finds
  its own), with the SDKs, their `.sha256` files, and notes listing the
  checks passed, the checksums and the consumer's lines; never over a
  published release. The owner publishes it in Reviews, which makes the
  tag; isomer's pins then move to its URLs.

What looked like two more faults of isomer-6.4.2.1's -i18n SDK was an
output base kept from isomer 0.55 or earlier: Foundation.swiftmodule (and
FoundationNetworking's and IsomerFoundation's), built by
rules_swift_package_manager from isomer's package then, stay in the
package's output directory after 0.56 took them out of the package, and
Swift compiles run unsandboxed (`--strategy=SwiftCompile=local`) with that
directory on their search path, so every module beside Isomer's found the
old Foundation before the SDK's: built without library evolution or link
names, it made its importers call stored properties' addressors
(`FileHandle.standardError`, `NSLocalizedDescriptionKey`) and
`NotificationCenter.Publisher`'s witness table directly, which the SDK's
resilient archive doesn't export, and autolink no -lFoundation, -lIsomerFoundation
or -lCombine. Reproduced by building the consumer at 0.55.1 and then at
0.57.1 without `bazel clean`; a clean build, and sdk-check on the bundle,
show neither. `bazel clean` once after upgrading from 0.55 or earlier
(README, "Upgrading isomer"); the consumer's upgrade build is what catches
the next one of the kind.

## What a consumer writes

One snippet a platform, each standing alone, in place of
`swift.android_sdk()` and `swift.wasm_sdk()` (README, "Isomer's Swift SDKs",
has them with their checksums):

```starlark
# If you build for Android:
swift.android_sdk(
    url = "https://github.com/AttilaTheFun/isomer_hermetic_toolchains/releases/download/isomer-6.4.2.11/swift-6.4.2-RELEASE_android.artifactbundle.tar.gz",
    sha256 = "…",
    # Isomer's SwiftUI and the frameworks beside it, supplied by the
    # toolchain (below, "Isomer's frameworks without a dependency").
    implicit_deps = ["@isomer//:implicit_frameworks"],
    cross_import_overlays = ["@isomer//frameworks/map_kit:cross_import_overlays"],
)
# If you build for the web:
swift.wasm_sdk(
    url = "https://github.com/AttilaTheFun/isomer_hermetic_toolchains/releases/download/isomer-6.4.2.11/swift-6.4.2-RELEASE_wasm.artifactbundle.tar.gz",
    sha256 = "…",
    implicit_deps = ["@isomer//:implicit_frameworks"],
    cross_import_overlays = ["@isomer//frameworks/map_kit:cross_import_overlays"],
)
```

and the `-i18n` URL (with its own sha256) if the app formats dates or
numbers. An app that builds for Android alone registers no wasm SDK.

### WebAssembly with threads

A reactor whose code needs threads (C++ with `std::thread`, Swift's
Concurrency on guest threads) builds for wasm32-unknown-wasip1-threads with
the threads SDK. A root registers it beside the plain one, `threads = True`,
and registers its host's two threads toolchains, as isomer's own
MODULE.bazel does:

```starlark
swift = use_extension("@rules_swift//swift:extensions.bzl", "swift")
swift.wasm_sdk(
    url = "https://github.com/AttilaTheFun/isomer_hermetic_toolchains/releases/download/isomer-6.4.2.11/swift-6.4.2-RELEASE_wasm.artifactbundle.tar.gz",
    sha256 = "…",
    implicit_deps = ["@isomer//:implicit_frameworks"],
    cross_import_overlays = ["@isomer//frameworks/map_kit:cross_import_overlays"],
)
swift.wasm_sdk(
    threads = True,
    url = "https://github.com/AttilaTheFun/isomer_hermetic_toolchains/releases/download/isomer-6.4.2.11/swift-6.4.2-RELEASE_wasm-threads.artifactbundle.tar.gz",
    sha256 = "…",
    implicit_deps = ["@isomer//:implicit_frameworks"],
    cross_import_overlays = ["@isomer//frameworks/map_kit:cross_import_overlays"],
)
use_repo(swift, "swift_toolchain")

register_toolchains(
    # A Mac host (`_xcode`); on Linux, `_ubuntu24.04` or `_ubuntu24.04-aarch64`.
    "@swift_toolchain//:cc_toolchain_wasm32_threads_xcode",
    "@swift_toolchain//:swift_toolchain_wasm32_threads_xcode",
)
```

A reactor is a `swift_binary` built for isomer's threads platform:

```starlark
load("@rules_swift//swift:swift.bzl", "swift_binary")
load("@isomer//swift_ffi/rules:swift_wasm_reactor.bzl", "transition_binary")

swift_binary(
    name = "feature_threads_reactor",
    linkshared = True,
    linkopts = [
        # Wasi-threads' memory: shared, imported and exported, with a
        # maximum. Then the reactor's exports (the single-threaded
        # reactor's: examples/isomer/wasm/tap_counter_feature/BUILD.bazel lists
        # them all) and a stack for each thread.
        "-Xlinker", "--import-memory", "-Xlinker", "--export-memory",
        "-Xlinker", "--shared-memory", "-Xlinker", "--max-memory=268435456",
        "-Xlinker", "--export=_initialize",
        "-Xlinker", "-z", "-Xlinker", "stack-size=16777216",
    ],
    deps = [":feature_lib"],
    tags = ["manual"],
)

transition_binary(
    name = "feature_threads.wasm",
    binary = ":feature_threads_reactor",
    platform = "@isomer//swift_ffi/rules:wasm32-wasip1-threads",
)
```

What the SDK's toolset gives every compile there, so a target asks for none
of it: atomics, bulk memory, POSIX threads and local-exec TLS; C++ exceptions
(WebAssembly's, the standard proposal); libunwind at the link; and, from
isomer-6.4.2.5, emulated signals
(`_WASI_EMULATED_SIGNAL`, `-lwasi-emulated-signal`) and the C++ standard
library's Swift overlay (`import CxxStdlib`: `String` to `std.string` and
back). It runs on an engine with WASI Threads and exception handling
(WasmKit's, `WasmKitRuntime` with threads, or a browser's Web Workers,
docs/web_threads.md). The threads SDK is plain (no ICU); a reactor that
formats dates or numbers takes the -i18n threads SDK instead, from
isomer-6.4.2.10,
`swift-6.4.2-RELEASE_wasm-threads-i18n.artifactbundle.tar.gz`: the same
bundle with FoundationInternationalization in both targets' Foundation, and
for the threads target an ICU built for it with threads (std::mutex in ICU's
locks; swift.org's `lib_FoundationICU.a` is built without threads, its
locks empty, and has no build for that triple). Register it in place of the
plain threads SDK (`threads = True` takes one):

```starlark
swift.wasm_sdk(
    threads = True,
    url = "https://github.com/AttilaTheFun/isomer_hermetic_toolchains/releases/download/isomer-6.4.2.11/swift-6.4.2-RELEASE_wasm-threads-i18n.artifactbundle.tar.gz",
    sha256 = "43b1e6cbad1acde25bd9431207cc0085c29073786ab4d163aca4843c437f9519",
)
```

`isomer_web_app(icu_locales = [...])` trims its ICU data as the -i18n wasm
SDK's.

After changing an SDK's URL (or upgrading Isomer or rules_swift), a build
that kept its output base may report a module "defined in both" (`module
'_Builtin_stddef' is defined in both '…/_swift_module_cache/…' and '…'`):
`bazel clean` once. Android and wasm compiles build their Clang modules
implicitly, into a module cache Bazel keeps across builds a configuration
each, and the modules cached before the change still name the old build of
one the new SDK builds again. A clean build, as CI's are, never sees it.
rules_swift#2016 is where a cache keyed by the SDK is being discussed.

`swift.wasm_sdk` takes `url` through rules_swift#1860 (a patch of the
registry's rules_swift 4.4.0.isomer.5) and `swift.android_sdk` through
rules_swift#2012 (in rules_swift 4.3.0; generic: any Swift SDK artifact bundle
at any URL), and `implicit_deps` through the registry's patch below; isomer
asks for 4.4.0.isomer.5, and MVS gives it every consumer.

## Isomer's frameworks without a dependency (0.71, the web 0.72)

A library written for Apple's platforms imports SwiftUI and names no
dependency for it: Apple's SDK supplies it. On Android (from 0.71) and the
web (from 0.72), the Swift toolchain an app registers supplies Isomer's the
same way. The app names them once, as the toolchains' implicit dependencies:

```starlark
swift.android_sdk(
    url = "…",
    sha256 = "…",
    implicit_deps = ["@isomer//:implicit_frameworks"],
    cross_import_overlays = ["@isomer//frameworks/map_kit:cross_import_overlays"],
)
swift.wasm_sdk(
    url = "…",
    sha256 = "…",
    implicit_deps = ["@isomer//:implicit_frameworks"],
    cross_import_overlays = ["@isomer//frameworks/map_kit:cross_import_overlays"],
)
```

(each `swift.wasm_sdk` the app registers, the threads SDK's included), and
every Swift library built for Android or the web (the app's own, a SwiftPM
package's, another Bazel module's) imports SwiftUI as it imports Foundation,
with no `@isomer//:swift_ui` in its `deps` and no patch to add one. What the
toolchain supplies on Android and the web:

| Module | From |
| --- | --- |
| SwiftUI, PhotosUI, QuickLook, CoreTransferable, UniformTypeIdentifiers, ImageIO | `@isomer//:implicit_frameworks` (Isomer's: `//frameworks/implicit:android`, `:wasm`) |
| MapKit, _MapKit_SwiftUI | `cross_import_overlays` loads the [camera types](mapkit.md) when a file imports MapKit and SwiftUI. Camera and region values need no location permission. |
| CoreLocation, AVFoundation | `@isomer//:implicit_frameworks` too, linked by permission (below) |
| Foundation, FoundationNetworking, FoundationEssentials, CoreGraphics, Combine, OSLog, `os` | the Swift SDK (Isomer's, since 0.56) |
| Observation, Synchronization | Swift's standard library |

Not supplied yet: Metal and QuartzCore (TODO.md), named as before
(`@isomer//metal/metal`, `@isomer//metal/quartz_core`). Not supplied, by design: the
Isomer module, Isomer's own additions (`@isomer//:isomer`, below): a library
that uses Isomer's API names Isomer, and only Apple's frameworks come with
no dependency. An app still names Isomer's SwiftUI for its own code
(`@isomer//:swift_ui`, `isomer_android_library`'s host, `isomer_web_app`'s):
that is the same build of SwiftUI as the toolchain's, linked once. QuickLook's
`quickLookPreview` builds everywhere; Android's and the web's hosts don't
present the preview yet.

**CoreLocation and AVFoundation: declared by permission.** On iOS an app
that uses the location or the microphone declares it in its Info.plist; on
Android it declares it on its app, as before:

```starlark
isomer_android_app(
    name = "app",
    location = "fine",   # or "coarse": the location permissions, for CLLocationManager
    microphone = True,   # RECORD_AUDIO, and AVFoundation linked
    …
)
```

(`isomer_android_aar` takes the same; `isomer_android_library(location =
True, microphone = True)` says the embedding app's own manifest declares
them.) Any library of the app's imports CoreLocation or AVFoundation with no
dependency named.

- **CoreLocation** links into every app. Only `CLLocationManager` (and its
  delegate) needs the permission. Its values, `CLLocationCoordinate2D` and
  `CLLocation`, need none: a map shows coordinates without the app
  declaring a location, as on iOS, where only the manager needs the
  Info.plist key. Without the permission the manager reports location
  services as restricted. Linking it costs about 40 KB of an optimized
  arm64 app (CoreLocation's code and data; its provider, IsomerCoreLocation,
  was linked already).
- **AVFoundation** links only where the app declares the microphone.

An app whose libraries use the manager or AVFoundation without declaring
the permission stops before linking, at a check of its libraries' objects
(`tools/framework_use_check`), not at run time or at the framework's
undefined symbols:

```
error: //app:app uses CoreLocation.CLLocationManager, which needs a permission it doesn't declare. Set `location = "fine" (or "coarse")` on the app's isomer_android_app: it declares the permission (docs/hermetic_toolchains.md). Used by:
  //third_party/tracker:tracker
```

A library *uses* a framework when its objects refer to the framework's
symbols (for CoreLocation, to the manager's, which the check demangles);
one that imports it and uses nothing of it (code behind `#if os(iOS)`,
say) doesn't stop the build. On the web there is nothing to
declare: a browser asks the user when a page first asks for the location or
the microphone, so `@isomer//:swift_ui` links both into every web app
(CoreLocation over the browser's Geolocation; AVFoundation with no
microphone yet, as on Linux and Windows): about 90 KB of an optimized app's
wasm, 0.4% of the Storybook's. `isomer_android_framework_use_test`
checks what an app with given attributes would stop on
(`examples/isomer/tests/implicit_frameworks`).

**The Isomer module isn't implicit.** On Android and the web,
`@isomer//:swift_ui` brings the Isomer module (`import Isomer`) as well as
SwiftUI; the toolchain's set doesn't. So a target whose `@isomer//:swift_ui`
you delete because the toolchain now supplies SwiftUI names `@isomer//:isomer`
instead if its code imports Isomer, or checks `#if canImport(Isomer)`. The
second fails silently: without the dependency the check is false, and the
code takes its other branch with no build error.

Why it isn't: the frameworks in the set are Isomer's Swift package's
modules, which every reference reaches in their own configuration (below,
"How"), so the implicit and the explicit are one build. The Isomer module
depends on what an app also names directly, in its own configuration (the
host, swift_ffi, Metal). Supplied by the toolchain, all of that would be
built a second time, and a target that names `@isomer//:swift_ui` as well
would see both builds and stop on their C modules (`redefinition of module
'SwiftABI'`). Supplying it would mean building every library of Isomer's that an
app can name in that one configuration; it won't be (TODO.md): naming
`@isomer//:isomer` for Isomer's own API is the rule, and the toolchain
supplies Apple's frameworks.

The toolchain supplies what compiling against them needs, not their linking:
Swift libraries link whole, so linking them into every binary would put
SwiftUI (and its need for an app host) into binaries that never import it.
The app links them through its own dependency on Isomer, as an Apple app
links the SDK frameworks it uses; a binary that imports SwiftUI without
being an Isomer app names `@isomer//:swift_ui` itself.

**How.** rules_swift's `swift_toolchain` takes `implicit_deps`, as its Xcode
toolchain does, and `swift.android_sdk` and `swift.wasm_sdk` pass them to
the toolchains they define: a patch of the registry's rules_swift
4.4.0.isomer.4 (`swift.wasm_sdk` from it; 4.4.0.isomer.2 had Android's),
proposed upstream. A library can't depend on the toolchain that depends on
it, so Isomer's frameworks are built, on Android and the web, in a
configuration of their own (`one_configuration`, which every reference to
them goes through, turns on `swift.no_toolchain_implicit_deps` for its whole
configuration), where `@isomer//:implicit_frameworks` is empty.

**Opting out.** A target with rules_swift's `swift.no_toolchain_implicit_deps`
feature doesn't receive them; so does every target of a package or a
repository that turns it on (`package(features = [...])`, REPO.bazel's
`repo(features = [...])`). Isomer's own repository does: its modules name
what they depend on. So does a target built against a SwiftUI of its own
(the examples' hot-reload reactors, on the slim SwiftUI of
`@isomer//wasm/libraries/hot_swift_ui`): with the toolchain's beside it, it
would see two modules named SwiftUI.

**What it costs.** Every Swift library built for Android or the web now
compiles after SwiftUI's module is built and reads it, whether or not it
imports it, and carries its archives in its link inputs; a binary links only
the archive members something in it references, so a library that never
imports SwiftUI adds nothing to the app. Isomer's apps link SwiftUI already,
so their builds barely change (the measurements are in the change that
added it).

**Elsewhere.** On Apple's platforms nothing changes: Apple's SDK supplies
Apple's frameworks, and no Apple toolchain names Isomer's. Linux and Windows
wait for a target toolchain of their own: there the host's Swift toolchain
builds both the app and the build's own tools, which must not take Isomer's
SwiftUI.

## Building where the internet can't be reached: what to mirror

A build that may only fetch from hosts of its own (a mirror, an artifact
proxy) has to provide each of these. The simplest way to find every URL a
build of yours fetches is a build on a connected machine with
`--repository_cache=<folder>`: its contents, keyed by checksum, are what the
mirror needs. Then point `--experimental_downloader_config` at a file that
rewrites each host to the mirror's.

- **Isomer's registry** (https://raw.githubusercontent.com/AttilaTheFun/bazel_registry/main,
  a git repository). Mirror it whole and list the copy in `--registry`, or
  take each module below by `archive_override`: the two patched modules
  from their archives (below), the others from their release tags. It
  holds isomer, isomer_android,
  isomer_android_maven, isomer_apple and isomer_frameworks at each release
  (isomer depends on isomer_frameworks from 0.69, so a mirror needs it too),
  and two patched modules:
  - **rules_swift 4.4.0.isomer.5:** rules_swift 4.4.0 and six patches,
    tracked upstream:
    - bazelbuild/rules_swift#1860, a wasm32-unknown-wasip1-threads SDK, and
      #1990, beside a single-threaded one. Both open, awaiting review.
    - #1995, Swift/C++ interop on Android. Open, awaiting review.
    - `implicit_deps` on `swift_toolchain`, `swift.android_sdk` and (from
      0.72) `swift.wasm_sdk`, and the `swift.no_toolchain_implicit_deps`
      feature (Isomer's frameworks without a dependency, above), 0.71.
      Proposed upstream (#2081).
    - Cross-import overlays for Android and wasm (0.73).
    - The worker's spawn on PATH, which rules_applejuice's worker needs
      (0.72).

    (#2000, Android below API 28, and #2032, empty generated proto
    sources, were patched in until 4.4.0 released them.) Once all six are
    in a rules_swift release, Isomer moves to it and this module goes.
  - **hermetic_android_toolchains 0.5.0.isomer.3:** 0.5.0 and three patches,
    tracked upstream:
    - keith/hermetic_android_toolchains#110, Linux hosts of any CPU, open;
    - #116, the SDK's toolchain repository, with #115's SDK helper (closed
      into it), merged after 0.6.0 and in no release yet. Isomer takes this module as a dev dependency only: an
    Android root registers its own (README, "Android").

  Each patched version is also released in the registry's repository as
  one archive, the patches applied (bazel_registry's README, "Patched
  versions as archives"): a build that doesn't list the registry takes
  them from there, by URL and integrity, and the rest from the BCR. In the
  root module's MODULE.bazel:

  ```starlark
  bazel_dep(name = "rules_swift", version = "4.4.0.isomer.5")
  archive_override(
      module_name = "rules_swift",
      urls = ["https://github.com/AttilaTheFun/bazel_registry/releases/download/rules_swift-4.4.0.isomer.5/rules_swift-4.4.0.isomer.5.tar.gz"],
      integrity = "sha256-FsDAvTsn3AT0//Ns9yF/1z1/9nOm+Ok91t7l/IyBIjI=",
      strip_prefix = "rules_swift-4.4.0.isomer.5",
  )

  bazel_dep(name = "hermetic_android_toolchains", version = "0.5.0.isomer.3")
  archive_override(
      module_name = "hermetic_android_toolchains",
      urls = ["https://github.com/AttilaTheFun/bazel_registry/releases/download/hermetic_android_toolchains-0.5.0.isomer.3/hermetic_android_toolchains-0.5.0.isomer.3.tar.gz"],
      integrity = "sha256-pzaKntNz7k7mSXNBk2yD03whfB4u9pheEepgIolwODU=",
      strip_prefix = "hermetic_android_toolchains-0.5.0.isomer.3",
  )
  ```

  - Each archive's tree is the one Bazel makes from the registry's entry.
    Its bytes are the same wherever it is made, so its integrity can be
    checked independently of the release: in a checkout of the registry,
    `swift run --package-path tools/patched_archives patched-archives
    build rules_swift@4.4.0.isomer.5` prints it.
  - A build that keeps its own fork of each module can unpack an archive
    onto upstream's tag as one commit and take it by `git_override`. That
    commit's diff is the entry's patches.
  - An override applies in the root module only, and it wins over the
    version any module asks for. When an Isomer release moves to another
    patched version (MODULE.bazel and docs/upgrading.md name it), move the
    override to that version's archive. The registry releases the patched
    versions Isomer pins (its `tools/patched_archives/released.txt`), each
    as soon as it is listed.
  - A mirror needs the release assets' host, github.com, which redirects
    to objects.githubusercontent.com.
- **The Swift SDKs:** their URLs are the root's own (`swift.wasm_sdk(url =
  …)`, `swift.android_sdk(url = …)`, above), so a mirror's URL goes there with
  the same sha256.
- **The Swift toolchain:** rules_swift's `swift.toolchain` downloads
  swift.org's for the host (download.swift.org).
- **Android's SDK and NDK:** hermetic_android_toolchains downloads Google's
  (dl.google.com). AndroidX and Kotlin come from Maven (maven.google.com,
  Maven Central), pinned by isomer_android_maven's lock file.
- **rules_android's Go SDK:** rules_android 0.7.3's `go_sdk.download` pins no
  `sdks`, so module resolution asks go.dev for the list of Go versions.
  Behind a firewall that fails. Pin the SDKs in a patch of your own until
  rules_android does (docs/compatibility.md).

## isomer after the move

- **Package.swift**: no Foundation, FoundationNetworking or IsomerFoundation
  target, and no swift-foundation dependency: no target depends on a
  Foundation, and `import Foundation` is the SDK's. CoreGraphics and Combine
  stay, for Linux and Windows only, whose Foundation is still the
  toolchain's corelibs.
- **`@isomer//:foundation` and `@isomer//:isomer_foundation`** stay as empty
  dependencies, so BUILD files and `target_deps` that name them keep
  working; isomer's own `configure_package(target_deps = …)` for Foundation
  (SwiftProtobuf's, swift-foundation's patches, FoundationInternationalization's)
  are gone, as are the examples'. `//core_graphics` and `//frameworks/combine`
  are nothing on Android and the web (the SDK's) and the package's elsewhere.
- **`foundation/`'s sources moved** to isomer_hermetic_toolchains'
  `Isomer/Sources`, the one copy Android and the web build from.
  `core_graphics/` and `frameworks/combine/` stay here for Linux and Windows
  (the SDK has a copy of each: a change goes to both until those platforms'
  SDKs carry them), and so does FileWrapper.swift
  (`shared/swift_ui_corelibs`), compiled into Linux's and Windows' SwiftUI.
- **`--@isomer//foundation:internationalization`** stays: on Android and the
  web it checks that the SDK registered is the -i18n one (a module that
  compiles only against it, foundation/internationalization), so a build
  that asks for internationalization can't quietly get the plain SDK.
  Nothing else follows it any more: the SDK chosen decides.
- **Foundation's tests** (`foundation/tests`, `frameworks/combine/tests`,
  `core_graphics/tests`) build against the SDK's modules: isomer's own
  module registers the -i18n SDKs (so the internationalization checks and
  ICU's trimming run), the examples the plain ones (as the Storybook and
  most apps use).
- **tools/parity** reads Foundation, CoreGraphics and Combine on the web from
  the SDK (swift-symbolgraph-extract, as Observation's), and classes a
  declaration of swift-foundation's by its module where the SDK's modules
  carry no source locations.
- **`wasm_sdk_bundle`** (tools/wasm/defs.bzl, the SDK the Playground's
  compilers build a project against) carries the registered wasm SDK's
  Foundation family itself (0.57): its deps bring no Foundation any more, so
  the rule takes Foundation, FoundationEssentials, FoundationNetworking,
  CoreGraphics, Combine and their helper modules (and, from the -i18n SDK,
  FoundationInternationalization and ICU's C module) from the Swift
  toolchain's files, with only the archives that carry them
  (libFoundation, libFoundationEssentials, libFoundationNetworking,
  libCoreGraphics, libCombine; with -i18n libFoundationInternationalization,
  libIsomerFoundationInternationalization and lib_FoundationICU): the SDK's
  archives of the helpers alone repeat what those hold. 0.56 bundled none,
  and the Playground carried a rule of its own for them until then.
  `//tools/wasm/sdk_bundle_test` builds a program against a bundle out of
  band, as the Playground does, and runs it.

## Later

- **Linux and Windows SDKs**, which use corelibs Foundation today: their
  hosts and their Foundation tests move to Isomer's, and isomer's
  `core_graphics/`, `frameworks/combine/` and FileWrapper.swift go with them.
- **A Bazel module with one line**, `isomer_hermetic_toolchains`, once the
  SDKs are more than two: its SDKs by URL and checksum and their
  registration, and Apple's platforms through rules_applecross's toolchains
  (Xcode's SDKs from an archive, its actool, ibtool and codesign), so that
  swapping that line for apple_support's local Xcode toolchain builds the
  same apps with no other change. rules_swift's `swift` extension takes its
  tags from the root module only, so until then the consumer's own block
  registers the SDKs.
- **The threads SDK** is isomer-6.4.2.4's third wasm bundle (Swift 6.4.2
  with swiftlang/swift#92018 patched in), registered beside the wasm SDK
  (`swift.wasm_sdk(threads = True, …)`) since 0.63; it builds over
  swift.org's own once 6.5 has one (TODO.md, "wasi-threads").
- **swift-collections inside the SDK under its own module names**: an app
  that builds swift-collections itself would see two. Private names in the
  SDK (as swift.org's `_FoundationCollections`) are the likely answer.
