# Windows built on Linux

Swift and C/C++ for Windows on Arm (and x64), built on Linux, by a builder
that has Microsoft's half of the toolchain (below). No Windows machine is
needed to build; one is needed once, to make that half. Microsoft's half may
not be redistributed, so nothing public serves it. CI builds Windows here, on
Linux, on Nimbus' runners, whose downloader serves both archives by their
SHA-256 (.github/actions/nimbus_bazel sets ISOMER_WINDOWS_ON_LINUX=1), and
runs the Windows Storybook under Wine (below). A fork's pull request, on
GitHub's runners, builds no Windows. Windows is tier 2.

`--config=windows_on_linux --platforms=@isomer//tools/platforms:windows_arm64`
(the examples' .bazelrc) turns the toolchains on. They come from
`swift_windows_sdk_repository` (defs.bzl), which pairs the host's Swift (the
same release) with two archives, named in MODULE.bazel by SHA-256 behind a
placeholder URL (`https://windows-sdks.invalid/sha256/<hex>`) that each
builder resolves: tools/ci/ci_bazel.sh's ISOMER_WINDOWS_SDKS (a folder of
them, or a server of its own by SHA-256).

## The Windows Swift SDK

`make_swift_sdk.sh <swift.org's Windows installer> <out.tar.gz>`, on Linux
with 7-Zip and msitools (`apt install 7zip msitools`): the installer's
Windows.platform (the SDK, XCTest and Testing) and the Swift runtime's DLLs
(arm64 and x64 from 6.3's single runtime MSI; arm64 alone from 6.4's arm64
installer, whose runtime is an MSI per architecture), which an app ships
beside its .exe. Apache-licensed, as Swift is. Its release must be the host
toolchain's (swift-6.4.2-RELEASE's `windows10-arm64.exe` for 6.4.2; its
installer's payloads span several attached cabinets, all read).

## Microsoft's half

The Windows SDK's and MSVC's headers and import libraries. Microsoft's
license lets them be used, not redistributed: the archive is made by its
builder and kept on their own server, never published.

1. On a Windows machine with the Visual Studio Build Tools (Shireworks'
   `windows --config=swift-6.3.2` lease has them):
   `powershell -File make_msvc_sysroot.ps1` writes `C:\winsysroot.tar.gz`
   (clang's /winsysroot layout).
2. On Linux, with Swift: `make_msvc_sysroot.sh <winsysroot.tar.gz>
   <the Swift SDK archive> <out.tar.gz>` adds the links a case-sensitive file
   system needs (case_links.swift: Windows' headers include each other, and
   Swift's module maps name them, in casings other than the files'), and a
   VERSIONS file naming MSVC's and the SDK's versions.
3. Kept on the builder's own server or disk (never published), and its
   SHA-256 into MODULE.bazel.

(xwin, which downloads Microsoft's packages directly, gave a Universal CRT
without the headers Swift's module maps need, `corecrt_math.h` among them.)

## How it builds

- Swift: the host's `swiftc`, `-target <cpu>-unknown-windows-msvc`, `-sdk`
  the Windows SDK, `-resource-dir` the SDK's Windows modules beside the
  host's clang headers and shims (the host's own resource directory holds
  Linux's modules, which clash), and `-visualc-tools-root`,
  `-windows-sdk-root` and `-windows-sdk-version` naming Microsoft's half.
- C and C++: the host's `clang-cl`, linked by its `lld-link`, archived by its
  `llvm-ar` as `llvm-lib`, through rules_cc's Windows toolchain
  configuration (as for MSVC), INCLUDE and LIB naming Microsoft's half.
- An app's DLLs: `@swift_windows_sdk//:runtime_aarch64` (and `_x86_64`).

## Running it on Linux

arm64 Wine 10 or later runs the arm64 build: Wine 9 can't unwind arm64
Linux libraries built with pointer authentication and hangs at its first
start. A headful app (`--@isomer//drive:headful`) needs Wine Staging 11.16
or later: its driver's SwiftNIO wakes its event loop through AF_UNIX
sockets, which Wine 10 lacks (WSAEAFNOSUPPORT; examples'
//isomer/tests/wine_nio:nio_probe checks a Wine). CI's image has Wine Staging
11.23, Xvfb and Mesa: tools/ci/container_build.sh runs the plain Windows
Storybook there through tools/windows/wine_smoke, a launch smoke: it opens
a few stories and checks that the app keeps running and its window draws
something, comparing no pixels. Direct3D 11 goes through Wine onto Mesa's
software renderers under Xvfb. Wine's DirectWrite and fonts are its own, so
what it draws checks that an app runs, not exactly what Windows draws.

### The Direct3D 11 pixel checks under Wine

On Windows, `//metal/isomer_metal/tests:renderer_sm5_pixels` and
`//metal/d3d11:renderer_pixels` are genrules that run on Windows' WARP
device, with shaders compiled by the Windows SDK's `fxc`. On Linux, CI
builds the same two programs for Windows and runs them under Wine with
tools/windows/wine_pixels:

1. the translator (`//metal/isomer_metal/tests:translator_check`, a Linux
   build) writes the renderer's six shaders as HLSL;
2. tools/windows/hlsl_compile, a Windows build run under Wine, compiles each
   one to Shader Model 5 bytecode with `D3DCompile`, as `fxc` does;
3. `renderer_pixels` draws with that bytecode, then with the HLSL compiled
   at run time, then through the native executor's swapchain;
4. `renderer_check` draws through the Swift Metal API and its Direct3D 11
   backend.

Each program checks its own expected pixels; no reference image is kept.
The same expectations serve WARP and Wine.

Where the pixels come from: Wine's Direct3D 11 (wined3d) on its Vulkan
renderer (`WINE_D3D_CONFIG=renderer=vulkan`), on Mesa's lavapipe in CI's image, under
Xvfb. Wine's d3dcompiler (vkd3d-shader) compiles the HLSL. No Microsoft
binary runs: the Windows SDK's headers and import libraries only link the
programs. Wine's OpenGL renderer draws nothing into a device with no
window, so the checks don't use it.

Compared once against WARP (Windows 11 on Arm, December 2026): the same
programs, with the same bytecode, ran on WARP and under Wine, and every
pixel they read back was compared, not only the checked ones. Geometry,
coverage, scissoring, alpha and the clear colour were identical. Colours
that come from interpolation, linear filtering or blending were at most
one UNORM step apart (WARP truncates where Mesa rounds: 255 × 7/16 is 111
on WARP and 112 under Wine). That one step is the tolerance the checks
already allow, so both pass the same expectations.
