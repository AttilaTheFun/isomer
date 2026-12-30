# What Isomer asks of a consumer's module graph

Every Bazel module isomer and its platform modules ask for, at what version,
and why. Bazel's Minimal Version Selection gives the whole build the highest
version any module asks for, so a consumer that pins an older version of one
of these (with a `single_version_override`) holds isomer below what it was
built and tested with. The versions here are the ones isomer is tested at;
lower ones aren't. A consumer that must stay lower on one of them can say
which and why: where a floor can come down, it will.

isomer is the core every app takes; isomer_android, isomer_android_maven and
isomer_apple are taken only by the apps that build those platforms
(docs/platform_modules.md). The tables are the 0.59 releases'.

## isomer

| Module | Version | Why | Lower? |
| --- | --- | --- | --- |
| rules_swift | 4.4.0.isomer.6 | Swift everywhere: upstream 4.4.0 and the pull requests isomer needs until a release has them, from the project's registry (MODULE.bazel lists them) | no: the patches are the reason |
| rules_swift_package_manager | 1.26.0 | Isomer's Swift package in the app's SwiftPM graph: 1.26.0 is the first release with #2639 (no Apple minimum OS versions off Apple), #2640 (cSettings' defines reach the Clang importer) and #2621 (Windows hosts) | no |
| apple_support | 2.13.0 | rules_swift's own floor; declared before rules_cc so its C toolchain ranks above rules_cc's on a Mac | rules_swift's |
| rules_cc | 0.2.18 | C in swift_ffi and the hosts' libraries | untested |
| protobuf | 27.0 | the wire protos (shared/wire); rules_swift asks for 33.4, which MVS gives | rules_swift's |
| swift_argument_parser | 1.7.0 | swift_ffi's bridge generator and analyzer | untested |
| wabt | 1.0.37 | mixed mode's wasm2c and wat2wasm, built from source | untested |
| rules_shell | 0.8.0 | the web's server and checks | untested |
| bazel_skylib, platforms | 1.9.0, 1.1.0 | every rule file | untested |

What these bring with them:

- **rules_cc 0.2.29 asks for bazel_features 1.55.0** (apple_support 2.13.0
  brings that rules_cc; rules_swift 4.4.0 asks for 1.54.0). A root's
  override below it fails as rules_cc's `cc` package loads ("'struct' value
  has no field or method '_toolchain_type_in_rules_cc'"), or, below 1.54.0,
  as `@rules_swift//swift` loads ("… 'label_build_setting_has_scope'"):
  raise it, or drop it.
- **rules_swift_package_manager brings rules_go and gazelle**, and its
  `go_deps` use is not dev-only in 1.26.0: its go.mod joins the graph's
  `go_deps` resolution, which can ask a root that pins an older Go or gazelle
  for newer ones (Go 1.26 and `@rules_shell`). Its Go serves only its own
  index tool, so a root on an older Go can patch that one
  `use_extension(…, "go_deps")` in its MODULE.bazel to
  `dev_dependency = True` (a `single_version_override` with `patches`).
  (A fix is proposed upstream.)
- **Isomer's rules_swift (4.4.0.isomer.6)** is upstream's 4.4.0 with seven
  changes, each a patch in the registry entry until a release has it
  (MODULE.bazel lists them): #1860 (a wasm32-unknown-wasip1-threads SDK),
  #1990 (a single-threaded and a threads wasm SDK side by side) and #1995
  (Swift/C++ interop on Android), all three open upstream; a toolchain's
  `implicit_deps` off Apple (docs/hermetic_toolchains.md, "Isomer's
  frameworks without a dependency"), proposed upstream, cross-import
  overlays for Android and wasm, the SDK resource directory for symbol
  graph extraction, and the worker's
  spawn on PATH (what rules_applejuice's worker needs). A root that
  carries a rules_swift fork of its own merges those seven into it, or adds what its fork has to this one:
  Isomer moves to a plain rules_swift release once one has them all.
- **No web or Apple tooling for an app that builds neither.** An Android app's
  graph (isomer and isomer_android, its AndroidX its own) has no
  aspect_rules_js, aspect_rules_ts, rules_nodejs or rules_xcodeproj: isomer
  asks for them as dev dependencies only. rules_python is there at 1.8.0,
  asked for by protobuf 34, rules_android and rules_swift_package_manager,
  not by isomer; rules_jvm_external at 6.9 (protobuf's and rules_android's),
  and 7.1 only with isomer_android_maven (below). `bazel mod explain <module>`
  in the root says which module asks for one.

## isomer_android

| Module | Version | Why |
| --- | --- | --- |
| rules_android | 0.7.3 | `android_binary` and the rest of Isomer's Android macros, whose APKs are tested with it. 0.7 is the floor: a root holding an older one is not supported (CI's SDK smoke test holds 0.7.3 at the root) |
| rules_kotlin | 2.2.2 | the Kotlin runtime and the activities Isomer's macros make; Isomer's Compose compiler plugin (2.2.21) matches its kotlinc, so a root holding rules_kotlin lower fails at the plugin |
| rules_java | 9.3.0 | rules_android's Java actions, with its `toolchains` extension |
| hermetic_android_toolchains | 0.5.0.isomer.3 | the NDK's C toolchains the Android Swift toolchain links through; .isomer.2's runs on Linux hosts of any CPU (and carried its own copy of rules_android's helper, for roots on 0.6, which the next version drops: keith/hermetic_android_toolchains#116); .isomer.3's fetches the SDK (142 MB) only for an Android target |

- **rules_android's tools take the root's protobuf-java**
  (`@com_google_protobuf//:protobuf_java`). A root on an older protobuf (27.x)
  has one without `GeneratedMessageV3`, which the tools' prebuilt aapt2-proto
  classes need, and ResourceProcessorBusyBox fails. Until rules_android takes
  them from Maven, such a root patches the three dependencies in
  `src/tools/java/com/google/devtools/build/android/BUILD` to
  `@rules_android_maven//:com_google_protobuf_protobuf_java`, or moves its
  protobuf up.
- **rules_android's Go SDK isn't pinned.** rules_android 0.7.3's
  `go_sdk.download` names no `sdks`, so module resolution fetches the list of
  Go versions from go.dev. A build that can't reach go.dev patches in the
  SDKs' checksums (`sdks = {…}`) until rules_android pins them
  (hermetic_toolchains.md, "what to mirror").
- **Linux hosts on arm64** build Android through x86_64 binaries: NDK r30's
  LLVM (and Google's SDK tools) are published for x86_64 Linux alone, so an
  aarch64 Linux host runs them under Rosetta (a container on an Apple
  silicon Mac) or an x86_64 emulation layer of its own. CI builds Android on
  GitHub's x86_64 Ubuntu for that reason.
- **rules_android's dexing JVMs ask for 8 GB.** d8 and desugar run with
  `-Xms8g -Xmx8g`, which a host or container with 8 GB of memory can't
  commit. On such a machine, allow overcommit (`vm.overcommit_memory=1`),
  run fewer of them at once (`--jobs=4 --worker_max_instances=1`), and keep
  Bazel's own JVM small (`--host_jvm_args=-Xmx2g`), as a downstream app's
  8 GB build container does.

## isomer_android_maven

Only for an app that uses Isomer's AndroidX, not its own (docs/android_maven.md).

| Module | Version | Why |
| --- | --- | --- |
| rules_jvm_external | 7.1 | Isomer's AndroidX set, pinned by its lock file |
| rules_android | 0.7.3 | its `aar_import` |

## isomer_apple

Only for an app whose iPhone and Mac apps come from `isomer_application`.

| Module | Version | Why |
| --- | --- | --- |
| rules_apple | 5.3.1.applecross.7 | the iPhone's and the Mac's apps, built on a Mac or on Linux (rules_applecross's patches) |
| rules_applecross | 0.0.3.main.20261221.5417b68 | Apple's SDKs and tools on Linux |
| apple_support | 2.11.0 | rules_applecross's |

## Pinning: the registry and the release tags

**The registry by commit.** isomer and its platform modules come from the
project's registry (AttilaTheFun/bazel_registry), which a consumer lists
before the BCR. A version's entry doesn't change once added (a fork's
change is a new entry, `.isomer.N+1`), but a registry read at
`main` follows whatever is added next. A consumer that wants its build to
read the same registry each time pins it by commit:

```
common --registry=https://raw.githubusercontent.com/AttilaTheFun/bazel_registry/<commit>
common --registry=https://bcr.bazel.build
```

and moves the commit forward when it takes a new isomer.

**A release tag's own `MODULE.bazel` says the release's version** (from
0.65). A release tagged vX.Y.N is built from a commit whose `MODULE.bazel`
files (the root, `android/module`, `android/maven_module`, `apple/module`)
say X.Y.N (AGENTS.md, "Versions"), so a consumer that takes the tag through a
`git_override` (a fork of its own, say) gets X.Y.N, as one that takes isomer
from the registry does. (Tags up to v0.64.N say X.Y.0: an override of one
still patches each module's `version` to the tag's.)

## Swift packages

Swift dependencies are SwiftPM's, through rules_swift_package_manager, never
Bazel modules of their own. Isomer's package depends on swift-protobuf
(1.38.1 or later, for remote sessions and the driver) and swift-collections.
Isomer's SwiftUI itself doesn't link SwiftProtobuf, so an app that uses
neither has none, or its own alone. An app that uses SwiftProtobuf itself takes the same one,
`@swiftpkg_swift_protobuf//:SwiftProtobuf` from its graph, rather than a
module of its own: with a remote session or the driver, two would link two
SwiftProtobufs into one app. With
`--@isomer//:library_evolution` that SwiftProtobuf is built resilient too
(docs/library_evolution.md), for generated modules built with library
evolution. An app whose SwiftProtobuf is a module of its own that several of
its binaries share points `--@isomer//:swift_protobuf` at it instead, and
Isomer links that one (BUILD.bazel).

One SwiftProtobuf across several root modules (an app built from two
Bazel roots that share libraries) is the case the package route doesn't
cover: each root's rules_swift_package_manager graph is its own, so each
would build its own copy. There, give swift-protobuf one Bazel module that
both roots depend on (its archive with a `MODULE.bazel` and a
`BUILD.bazel` added, built with library evolution if the roots' modules
are), and point `--@isomer//:swift_protobuf` at its library in each root.
Keep it at 1.38.1 or later, Isomer's floor.

On Apple's platforms, an app that shows a remote head, or that links Isomer's
driver (`--@isomer//drive:headful`), and that links SwiftProtobuf itself also
sets
`--@isomer//:swift_protobuf_in_app_configuration`. Isomer's package's
modules are built there in a configuration of their own
(`@isomer//shared/wire/swift:beside_own_swift_ui`), and without the flag
their SwiftProtobuf is built in it too: a second archive beside the app's,
which a static app links both of (`-ObjC` loads every member with Swift
classes), so thousands of duplicate symbols. With it, Isomer's SwiftProtobuf
is built in the app's own configuration, the same build the app links,
whether that is the graph's or, with `--@isomer//:swift_protobuf`, a module
of the app's own:

```
build --@isomer//:swift_protobuf=//third_party:SwiftProtobuf
build --@isomer//:swift_protobuf_in_app_configuration
```

It applies where the package is taken by revision, as apps take it.

**Darwin-only C APIs in a package.** A Swift package that calls Darwin's
`OSAtomic…` functions (`OSAtomicAnd32Barrier`, `OSAtomicOr32Barrier`, long
deprecated) doesn't build off Apple: no other SDK has them, and Isomer's
won't (they'd bring a retired Darwin API into every one). Patch the package
to use `Synchronization`'s `Atomic` (or a lock) off Apple, and ask it to
move there.

## Patching Isomer

An app builds Isomer from two copies of the same commit: its Swift from the
`isomer` Swift package (listed in the app's Package.swift, as
`@swiftpkg_isomer`), and the rest (the Kotlin renderer, the rules) from the
`isomer` Bazel module. A `git_override(patches = …)` of the module reaches
only the second, and the app can't add a `swift_deps.configure_package` of
its own for `isomer`: rules_swift_package_manager keeps one tag a package,
and Isomer's (its SwiftProtobuf and wire messages) replaces the app's.

Isomer's tag also applies the patch in `@isomer_swift_package_patches`,
empty until the app replaces that repository with its own
(tools/patches/swift_package_patches.bzl). So one `isomer.patch` (several
diffs may follow one another in it, from the repository's root, `-p1`)
serves both copies:

```starlark
new_local_repository = use_repo_rule(
    "@bazel_tools//tools/build_defs/repo:local.bzl", "new_local_repository")
new_local_repository(
    name = "my_isomer_patches",
    path = "third_party/isomer",  # holds isomer.patch
    build_file_content = 'exports_files(["isomer.patch"])',
)
isomer_patches = use_extension(
    "@isomer//tools/patches:swift_package_patches.bzl", "isomer_swift_package_patches")
override_repo(isomer_patches, isomer_swift_package_patches = "my_isomer_patches")

git_override(
    module_name = "isomer",
    remote = "…",
    commit = "…",
    patches = ["//third_party/isomer:isomer.patch"],
    patch_strip = 1,
)
# Since 0.69 isomer depends on isomer_frameworks (its platform constraint):
# the same commit, from its directory (docs/upgrading.md, 0.68 to 0.69).
git_override(
    module_name = "isomer_frameworks",
    remote = "…",
    commit = "…",
    strip_prefix = "frameworks/module",
)
```

The package's patches apply before Isomer's own `patch_cmds` (which take its
manifest's SwiftProtobuf product out), and only to a package taken by
revision. The commit is still named twice, in `git_override` and in
Package.swift, and both move together on an update.
