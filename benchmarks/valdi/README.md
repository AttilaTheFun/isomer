# The benchmark's apps in Valdi

[Valdi](https://github.com/Snapchat/Valdi)'s tap counter and contacts app
(../README.md), in one Valdi workspace: a Bazel module of its own, made by
`valdi bootstrap` and kept close to what it writes (`MODULE.bazel`,
`.bazelrc`, the Maven lock files, `bzl/patches`).

| Path | What |
| --- | --- |
| `modules/tap_counter`, `modules/contacts` | the apps (TSX) |
| `modules/bench_native` | their native module (`src/BenchNative.d.ts`): the canned database's queries, in Kotlin on Android and Objective-C on iOS, and the bench host's calls |
| `apps/tap_counter`, `apps/contacts` | the two `valdi_application`s (one a package), with the ids the other frameworks' apps follow |

`//tools/bench` (in the benchmarks module) copies the bench host
(`../host/android/BenchHost.kt`, `../host/ios/BenchHost.swift`) into
`modules/bench_native` and the database into `data/` before it builds, then
builds `//apps/<app>:<app>_android` and `//apps/<app>:<app>_ios` with `-c opt`. Valdi builds on
macOS (its compiler's toolbox doesn't build for a Linux arm64 host).
