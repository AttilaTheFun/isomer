#!/bin/bash
# CI's build of every platform, on GitHub's own runners, each platform where
# its tools run (ISOMER_PLATFORMS):
# - web, linux and android: together, in one job and one Bazel output base,
#   on GitHub's x86_64 Ubuntu runner, in Swift's own image with the Linux
#   apps' libraries added (tools/ci/job_tools.sh): Google's Android SDK and
#   NDK tools, and the hermetic JDK for Linux, are x86_64 programs, which
#   GitHub's arm64 runners have nothing to run (no Rosetta), and the
#   project's own image (ghcr.io/attilathefun/visor-agent, which an agent's
#   arm64 container runs this in) is built for arm64 alone;
# - apple: on Nimbus' self-hosted Linux runners (the owner, 2026-11-27: no
#   paid GitHub runners), with rules_applecross (.bazelrc's apple_on_linux)
#   and Xcode 27.2's SDK served by Nimbus (ISOMER_APPLE_ON_LINUX=1, which
#   .github/actions/nimbus_bazel sets): Apple's SDKs may not be
#   redistributed, so no GitHub runner takes the archive; or on a Mac, with
#   its own Xcode;
# - windows: on Linux, with Microsoft's sysroot and the Windows Swift SDK,
#   which may not be redistributed either (tools/windows/README.md): named by
#   ISOMER_WINDOWS_SDKS, or served by Nimbus' downloader on its runners
#   (ISOMER_WINDOWS_ON_LINUX=1, which .github/actions/nimbus_bazel sets),
#   where the plain Windows Storybook then runs under Wine (a launch smoke).
# Bazel's settings (its caches in GitHub's cache, the downloads, the SDKs)
# are tools/ci/ci_bazel.sh's, written before this runs.
#
#   tools/ci/container_build.sh [<bazel build args>…]   # default: the platforms' Storybooks and checks
#   tools/ci/container_build.sh all   # everything the checks build, built,
#                                     # nothing run or copied: to fill a cache
#                                     # by hand (no CI job runs it)
#   tools/ci/container_build.sh pr    # the same build, then every test that
#                                     # runs without a GUI: the core's, the
#                                     # web's in headless Chrome, the headless
#                                     # UI tests (examples' //headless and
#                                     # //remote): a pull request's checks
#                                     # (the owner, 2026-11-08: headless tests
#                                     # before a merge, builds after one)
#   tools/ci/container_build.sh headful  # the tests that draw (web, linux)
#   tools/ci/container_build.sh apps  # only the apps tested elsewhere (apple,
#                                     # android), into .ci/platforms: what
#                                     # the release's other lanes wait for
#   tools/ci/container_build.sh tests # the default without those apps: with
#                                     # apps, in either order, the whole of it
#   tools/ci/container_build.sh mac   # on a Mac: the tests that need macOS,
#                                     # isomer's own and the examples'
#   tools/ci/container_build.sh package <dir> <bazel build args>…
#                                     # the build, then the targets' packages
#                                     # (.ipa, a Mac app's .zip, the .apk, the
#                                     # site's .tar.gz) copied to <dir>, in
#                                     # this checkout, for CI to sign and publish
#
#   ISOMER_PLATFORMS  which of apple, android, web, linux and windows (default:
#                    a Mac's apple; a Linux machine's web, linux and android,
#                    with windows when ISOMER_WINDOWS_SDKS names its SDKs or
#                    ISOMER_WINDOWS_ON_LINUX=1 says the builder's downloader
#                    serves them: a Nimbus runner)
#   ISOMER_EXECUTION_LOGS  a folder for Bazel's execution logs (compact),
#                    to compare two runs' action keys when the cache misses
#   ISOMER_EXAMPLE_TESTS  web, linux or android: a folder for what was run of
#                    the examples' tests, in a file of the platform's name: the
#                    check that none is forgotten takes all three (tools/ci/lanes)
#   ISOMER_ANDROID_X86_64  pr and all: the Android test APK for x86_64 too
#   ISOMER_ANDROID_TEST_ABI  verify: the ABI of the Android apps put in
#                    .ci/platforms for the phone that tests them (x86_64,
#                    the default: the GitHub Ubuntu runner; arm64-v8a: Waydroid
#                    on a Nimbus Android runner)
#
# With no arguments (verify's run) the tests run after the build, as in pr:
# isomer's own, the examples' headless ones, Linux's Storybook under Xvfb and
# the GL backend's checks on Mesa's EGL, their output in the log (the web's
# Storybook in Chrome is headful's). The apps tested on GitHub's other machines
# are put in .ci/platforms: the iPhone's and the Mac's (apple, for the
# `xcode-27` Macs), Android's for x86_64 (android, for the Ubuntu runner's
# emulator) and Windows' (windows). Any build or test failing fails the run.
#
# package (the publishing jobs'): the targets' files, found by cquery with
# the build's own flags, copied out of the execution root into the checkout.
# Flags as --name=value (--compilation_mode=opt, not -c opt): every argument
# that doesn't start with "-" is taken for a target. An Android app's files
# are its .apk (signed by its build with a debug key, which
# build_tools' `sign android` replaces with the release key), its unsigned one
# and its deploy jar; only the first is copied. An Android app (an
# android_binary among the targets) is built to ship, with
# --config=android_release added, in a build of its own. A .tar.gz (the web
# site) is copied as is.
set -euo pipefail
# Bash 3.2 too: GitHub's Macs have no other (no mapfile, no ${!name}).
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

if [ "$(uname -s)" = Darwin ]; then
    default=apple
else
    default="web linux android"
    if [ -n "${ISOMER_WINDOWS_SDKS:-}" ] || [ "${ISOMER_WINDOWS_ON_LINUX:-}" = 1 ]; then default="$default windows"; fi
fi
platforms=" ${ISOMER_PLATFORMS:-$default} "
for platform in $platforms; do
    case "$platform" in
        apple | android | web | linux | windows) ;;
        *) echo "container_build.sh: no platform $platform (ISOMER_PLATFORMS: apple, android, web, linux, windows)" >&2; exit 2 ;;
    esac
    if [ "$(uname -s)" = Darwin ] && [ "$platform" != apple ]; then
        echo "container_build.sh: a Mac builds the Apple platforms alone here; $platform is built on Linux" >&2; exit 2
    fi
    if [ "$(uname -s)" != Darwin ] && [ "$platform" = apple ] && [ "${ISOMER_APPLE_ON_LINUX:-}" != 1 ]; then
        echo "container_build.sh: the Apple platforms are built on a Mac, or on Linux with Xcode's SDK served (ISOMER_APPLE_ON_LINUX=1: a Nimbus runner)" >&2; exit 2
    fi
done
if [ "$(uname -s)" != Darwin ]; then
    [[ $platforms != *" windows "* ]] || [ -n "${ISOMER_WINDOWS_SDKS:-}" ] || [ "${ISOMER_WINDOWS_ON_LINUX:-}" = 1 ] ||
        { echo "container_build.sh: Windows on Linux takes Microsoft's sysroot: name it in ISOMER_WINDOWS_SDKS (tools/ci/ci_bazel.sh), or ISOMER_WINDOWS_ON_LINUX=1 where the builder's downloader serves it (a Nimbus runner)" >&2; exit 2; }
fi
has() { [[ $platforms == *" $1 "* ]]; }

# The tests that need macOS, which the container leaves out: isomer's own by
# what they say they run on (target_compatible_with), the examples' as listed.
if [ "$*" = mac ]; then
    [ "$(uname -s)" = Darwin ] || { echo "container_build.sh: mac runs on a Mac" >&2; exit 2; }
    status=0
    # No convenience links, nor any left here: the examples take the checkout
    # as a Swift package, and can't read one with bazel-* links in it.
    rm -f "$ROOT"/bazel-* "$ROOT"/examples/bazel-*
    links=--experimental_convenience_symlinks=ignore
    cd "$ROOT"
    tests="$(bazel query 'attr(target_compatible_with, "os:macos", tests(//...))')" || exit
    [ -n "$tests" ] || { echo "container_build.sh: no Mac tests found in isomer's module" >&2; exit 1; }
    bazel test $links --test_output=errors $tests || status=1
    tests="$(swift "$ROOT/tools/ci/check_example_tests.swift" --at mac)" || exit
    cd "$ROOT/examples"
    bazel test $links --test_output=errors $tests || status=1
    exit $status
fi
echo "container_build.sh: the platforms here:$platforms"

# An app in each of its modes (docs/modes.md), each by its own name in this
# build: isomer_application's example, the selection probe, on the iPhone,
# the Mac, Android and the web, compiled, in a web view and remote.
probe=//isomer/shared/selection_probe_application
apps=()
add_probes() { local app; for app in "$@"; do apps+=("$probe:selection_probe_$app"); done; }

mode=build
out=""
collect=1
if [ "${1:-}" = package ]; then
    [ $# -ge 3 ] || { echo "usage: tools/ci/container_build.sh package <dir> <bazel build args…>" >&2; exit 1; }
    mkdir -p "$2"
    out="$(cd "$2" && pwd)"
    case "$out/" in
        "$ROOT"/*) ;;
        *) echo "container_build.sh: package's folder must be in this checkout ($ROOT)" >&2; exit 1 ;;
    esac
    rm -f "$out"/*
    chmod 775 "$out"
    mode=package
    shift 2
elif [ "$*" = apps ]; then
    mode=apps
    if ! has apple && ! has android; then
        echo "container_build.sh: apps are the iPhone's, the Mac's and Android's: ISOMER_PLATFORMS names none of them" >&2; exit 2
    fi
    set --
    # Android's are built one by one as they are copied, below.
    ! has apple || set -- --ios_multi_cpus=sim_arm64 //isomer/apple/storybook_ios_application:storybook_ios_sim_application \
        //isomer/apple/webview_ios_application //isomer/apple/storybook_macos_application
elif [ $# -eq 0 ] || [ "$*" = all ] || [ "$*" = pr ] || [ "$*" = headful ] || [ "$*" = tests ]; then
    mode=checks
    case "$*" in "") ;; tests) collect=0 ;; *) mode="$*" ;; esac
    if [ "$mode" = headful ] && ! has web && ! has linux; then
        echo "container_build.sh: headful runs the web and Linux tests: ISOMER_PLATFORMS names neither" >&2; exit 2
    fi
    # Each platform's Storybook, and its apps in their modes. The iPhone
    # Storybook on Isomer's frameworks too: the proof's parity app, the one
    # build of Apple's tree renderer (apple/libraries/swift_ui_tree), which
    # nothing else here compiles.
    if has apple; then
        apps+=(//isomer/apple/driver_probe_macos_application
               //isomer/apple/storybook_ios_application:storybook_ios_sim_application
               //isomer/apple/storybook_isomer_ios_application
               //isomer/apple/storybook_macos_application:storybook_macos_application
               //isomer/headless/storybook_headless_application:storybook_headful_apple_runner
               //isomer/apple/remote_ios_application
               //isomer/apple/webview_ios_application)
        add_probes ios_compiled ios_webview ios_remote macos_compiled macos_webview macos_remote
    fi
    if has web; then
        apps+=(//isomer/web/storybook_web_application:storybook_web_application)
        # Screens written by someone else, compiled as they came: a change of
        # Isomer that no longer compiles them fails here.
        apps+=(//isomer/conformance_screens)
        add_probes web
    fi
    if has android; then
        apps+=(//isomer/android/storybook_android_application:storybook_android_application
               //isomer/android/storybook_android_application:storybook_android_application_apk
               //isomer/android/webview_android_application:webview_android_application_apk
               //isomer/android/wasm_page_android_application:wasm_page_android_application_apk)
        add_probes android_compiled_apk android_webview_apk android_remote_apk
        # The release jobs' tools (build_tools' sign and proof-diff, and
        # what they run), built where the release jobs build them: a pull
        # request that breaks them fails here, not at a release.
        apps+=(//tools/ci_tools:all)
    fi
    has linux && apps+=(//isomer/linux/storybook_linux_application:storybook_linux_application)
    set -- --ios_multi_cpus=sim_arm64 ${apps[@]+"${apps[@]}"}
    # Keep these paths in sync with the apps table in apple_modules/CheckAppleApp.swift.
    # apple_modules reads the unstripped ObjcLink binaries with nm. A remote
    # cache hit on the packaged apps can otherwise leave those inputs remote.
    if has apple && [[ $mode == pr || $mode == checks ]]; then
        for link in driver_probe_macos_application/driver_probe_macos_application \
                    storybook_macos_application/storybook_macos_application \
                    storybook_ios_application/storybook_ios_sim_application \
                    storybook_isomer_ios_application/storybook_isomer_ios_application; do
            set -- "--remote_download_regex=.*/bin/isomer/apple/${link}_bin$" "$@"
        done
    fi
fi

# The build in the examples' module, then (the checks) the tests in
# isomer's and the examples', or (package) the packages copied out.
steps='
root=$1 mode=$2 out=$3 platforms=$4 collect=$5; shift 5
has() { [[ $platforms == *" $1 "* ]]; }
cd "$root/examples"
# An execution log an invocation, named for what it builds (ISOMER_EXECUTION_LOGS).
logs="${ISOMER_EXECUTION_LOGS:-}"
[ -z "$logs" ] || mkdir -p "$logs"
log_of() { [ -z "$logs" ] || printf -- "--execution_log_compact_file=%s/%s.zst" "$logs" "$1"; }
# The first part that fails ends the run: what comes after it would cost
# minutes and change nothing.
ran() { [ "$1" -eq 0 ] || { echo "container_build.sh: ended at the first part that failed" >&2; exit "$1"; }; }
# And a test that fails, the tests beside it.
bazel() { if [ "$1" = test ]; then shift; command bazel test --notest_keep_going "$@"; else command bazel "$@"; fi; }
targets=0
for argument in "$@"; do case "$argument" in -*) ;; *) targets=1 ;; esac; done
# package: what ships. Its Android apps (the android_binary targets among
# the arguments) are linked to ship, with --config=android_release
# (examples/.bazelrc: -Osize, each JNI library exporting its entry points
# alone and stripped, the dex shrunk by R8), in a build of their own: the
# rest (the site, the Apple apps) are built as they were, since -Osize
# would change how they are optimized. Each group is a list of targets,
# and cquery takes one expression: the targets as a union of them.
options=()
query=""
for argument in "$@"; do
    case "$argument" in -*) options+=("$argument") ;; *) query="${query:+$query + }$argument" ;; esac
done
release=(--config=android_release)
apks=""
others="$query"
if [ "$mode" = package ]; then
    apks="$(bazel query "kind(android_binary, $query)" 2> /dev/null)" ||
        { echo "container_build.sh: no query of the targets ($query)" >&2; exit 1; }
    if [ -n "$apks" ]; then
        others="$(bazel query "($query) except kind(android_binary, $query)" 2> /dev/null)" ||
            { echo "container_build.sh: no query of the targets ($query)" >&2; exit 1; }
        apks="$(echo $apks)" others="$(echo $others)"
        echo "container_build.sh: the Android apps, built to ship (--config=android_release): $apks"
    fi
fi
union() { echo "$*" | sed "s/ / + /g"; }
if [ $targets -eq 1 ] && [ -n "$apks" ]; then
    if [ -n "$others" ]; then
        bazel build $(log_of build) "${options[@]}" $others
        ran $?
    fi
    bazel build $(log_of build-android-release) "${options[@]}" "${release[@]}" $apks || ran 1
elif [ $targets -eq 1 ]; then
    bazel build $(log_of build) "$@"
    ran $?
fi
if [ $targets -eq 1 ] && [ "$mode" != apps ]; then
    # The in-app SwiftProtobuf flag records the configuration it was reached
    # in (foundation/defs.bzl, _json_value; Bazel 8 hands a transition some
    # native options as objects of their own): the Mac Storybook, and an app
    # with Apple SwiftUI beside Isomer tree views (WasmView, through
    # beside_own_swift_ui and one_configuration), analysed with the flag on.
    # Without convenience symlinks, and those the builds before it left
    # removed: swiftpkg_isomer is a local repository at the checkout root,
    # so Bazel digests that tree, examples/bazel-* among it, which point back
    # into the execroot (a cycle, on a Mac, in the first release run of it).
    if has apple; then
        rm -f bazel-*
        if [[ $mode == pr || $mode == checks ]]; then
            # The tests of the examples that open the built Apple apps.
            apple_tests="$(swift "$root/tools/ci/check_example_tests.swift" --at apple)" && [ -n "$apple_tests" ] &&
                bazel test --experimental_convenience_symlinks=ignore --test_output=errors "${options[@]}" $apple_tests || ran 1
            bazel test "${options[@]}" @isomer//tools/ci/apple_modules:tests &&
                bazel run "${options[@]}" @isomer//tools/ci/apple_modules:check -- --examples \
                    --experimental_convenience_symlinks=ignore "${options[@]}" || ran 1
            # The driver adds a second path to SwiftProtobuf. Check the same
            # iOS binary in its headful configuration, with the same download regex.
            driver_options=("${options[@]}" --@isomer//drive:headful --experimental_convenience_symlinks=ignore)
            bazel build "${driver_options[@]}" //isomer/apple/storybook_ios_application:storybook_ios_sim_application || ran 1
            bazel run "${options[@]}" @isomer//tools/ci/apple_modules:check -- --examples "${driver_options[@]}" || ran 1
            # This standalone Swift library has no app transition. On Linux
            # the default target platform would exclude the Apple SDK.
            bazel build --experimental_convenience_symlinks=ignore \
                --platforms=@apple_support//platforms:macos_arm64 \
                //isomer/apple/storybook_host:host_import_check || ran 1
        fi
        bazel build --nobuild --experimental_convenience_symlinks=ignore --features=swift.emit_symbol_graph \
            --@isomer//:swift_protobuf_in_app_configuration \
            //isomer/apple/storybook_macos_application:storybook_macos_application \
            //isomer/apple/example_full_wasm_macos_application || ran 1
        # Optimized, as an app ships: the compiler reads the bodies of the
        # modules beneath only then, and can crash there. The Storybooks and
        # the app of IsomerView cover the modules an app links.
        if [[ $mode == pr || $mode == checks || $mode == all ]]; then
            bazel build -c opt --ios_multi_cpus=sim_arm64 --experimental_convenience_symlinks=ignore \
                //isomer/apple/storybook_ios_application:storybook_ios_sim_application \
                //isomer/apple/storybook_isomer_ios_application \
                //isomer/apple/storybook_macos_application:storybook_macos_application \
                //isomer/apple/example_partial_compiled_ios_application || ran 1
        fi
    fi
fi
if [ "$mode" = package ]; then
    exec_root="$(bazel info "${options[@]}" execution_root)" || exit
    files=""
    if [ -n "$apks" ]; then
        [ -z "$others" ] || files="$(bazel cquery "${options[@]}" "$(union $others)" --output=files 2> /dev/null)" || exit
        files="$files $(bazel cquery "${options[@]}" "${release[@]}" "$(union $apks)" --output=files 2> /dev/null)" || exit
    else
        files="$(bazel cquery "${options[@]}" "$query" --output=files 2> /dev/null)" || exit
    fi
    for file in $files; do
        case "$file" in
            *_unsigned.apk) ;;
            *.ipa | *.zip | *.apk | *.tar.gz) cp "$exec_root/$file" "$out/" || exit ;;
        esac
    done
    ls -l "$out"
    exit 0
fi
[ "$mode" = checks ] || [ "$mode" = all ] || [ "$mode" = pr ] || [ "$mode" = headful ] || [ "$mode" = apps ] || exit 0
start=$SECONDS
# apps: straight to the apps tested elsewhere, at the end.
if [ "$mode" != apps ]; then
# The committed version, the same in every place it is written, and the next
# release one (AGENTS.md, Versions).
swift "$root/tools/ci/bump_version.swift" --check
ran $?
# The benchmarks runner (//tools/bench in benchmarks/, a module of its own),
# built so a change to it is compiled before it merges: no job
# runs it. Its Bazel server is shut down after,
# so it holds no memory beside the examples server for the rest of the job.
# Without convenience symlinks, and any an earlier build left removed:
# swiftpkg_isomer is a local repository at the checkout root, so a later
# fetch copies benchmarks/bazel-* too, links into an execroot it cannot copy.
# With the Linux platforms, or on a Mac: once in a job whose lanes each have
# a platform.
bench_tools=()
if has linux || [ "$(uname -s)" = Darwin ]; then bench_tools=(//tools/bench); fi
if [ "$mode" != headful ] && { [ ${#bench_tools[@]} -gt 0 ] || has apple; }; then
    rm -f "$root"/benchmarks/bazel-*
    # And, where the Apple platforms are built, its iPhone apps of Isomer, for
    # a device and unsigned. The settings of the builder that name Xcode are
    # in the examples; this module reads the same.
    bench_apps=()
    if has apple; then
        [ -e "$root/benchmarks/.bazelrc.user" ] || [ ! -e "$root/examples/.bazelrc.user" ] ||
            cp "$root/examples/.bazelrc.user" "$root/benchmarks/.bazelrc.user"
        bench_apps=(//tap_counter/isomer:tap_counter_ios //tap_counter/isomer:tap_counter_direct_metal_ios
                    //tap_counter/isomer:tap_counter_metal_renderer_ios //contacts/isomer:contacts_ios)
    fi
    (cd "$root/benchmarks" || exit; status=0
     [ ${#bench_tools[@]} -eq 0 ] || bazel build --experimental_convenience_symlinks=ignore "${bench_tools[@]}" || status=1
     [ ${#bench_apps[@]} -eq 0 ] || [ $status -ne 0 ] || bazel build -c opt --config=ci_device \
         --experimental_convenience_symlinks=ignore "${bench_apps[@]}" || status=1
     bazel shutdown; exit $status)
    ran $?
fi
# The mode setting (--@isomer//:mode, docs/modes.md) picks each platform
# app of an isomer_application: each mode built above by its own name, the
# setting checked here by analysis alone (a flag on the command line puts
# every output in a folder of its own, which the cache has not seen), the
# platform names resolving to that mode.
picked=0
if [ "$mode" != headful ]; then
    mode_platforms=()
    has apple && mode_platforms+=(ios macos)
    has android && mode_platforms+=(android_apk)
    for app_mode in webview remote; do
        for platform in ${mode_platforms[@]+"${mode_platforms[@]}"}; do
            target=//isomer/shared/selection_probe_application:selection_probe_$platform
            want="${target%_apk}_${app_mode}"
            [ "$platform" = android_apk ] && want="${want}_apk"
            deps="$(bazel cquery --@isomer//:mode=$app_mode --ios_multi_cpus=sim_arm64 \
                "deps($target, 1)" --output=label 2> /dev/null)" || { picked=1; continue; }
            if ! grep -q "^$want " <<< "$deps"; then
                echo "container_build.sh: --@isomer//:mode=$app_mode builds $target as something other than $want:" >&2
                echo "$deps" >&2
                picked=1
            fi
        done
    done
fi
ran "$picked"
# all: the tests built, not run.
# What the examples run is kept, for the check that no test is forgotten.
example_tests=()
run_tests() {
    [ "$PWD" != "$root/examples" ] || example_tests+=("$@")
    if [ "$mode" = all ]; then bazel build "$@"; else bazel test "$@"; fi
}
# What the tests on Linux need beyond the image: Xvfb, the Mesa drivers,
# and the libraries Chrome for Testing loads.
root_do() { if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi; }
need=0
if has web || has linux; then
    { [ "$mode" != all ] && ! command -v Xvfb >/dev/null; } && need=1
    [ -e /usr/lib/aarch64-linux-gnu/libnss3.so ] || [ -e /usr/lib/x86_64-linux-gnu/libnss3.so ] || need=1
fi
if [ $need -eq 1 ]; then
    packages=(xvfb libnss3 libgl1-mesa-dri libegl-mesa0 libasound2t64 libxkbcommon0 libxcomposite1 libxdamage1
              libxrandr2 libpango-1.0-0 libcairo2 libcups2t64 libdrm2 fonts-dejavu-core)
    root_do env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends "${packages[@]}" >/dev/null ||
        { root_do apt-get update -qq >/dev/null &&
          root_do env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends "${packages[@]}" >/dev/null; }
fi
# headful (container-verify, at verify only): the tests that draw. The web
# Storybook in headless Chrome, its test stories pictured; and the apps
# with their drivers built in, driven as the iPhone and the Mac are: the web
# Storybook in Chrome, dialling out to the isomer CLI hub and to the hub of
# the Storybook tests run headful (the same tests as //isomer/headless), and the
# Linux Storybook under Xvfb, the same tests again.
if [ "$mode" = headful ]; then
    bazel test --test_output=errors //isomer/tests/platforms:storybook_web_test
    ran $?
    bazel test --@isomer//drive:headful $(log_of headful) --test_output=errors //isomer/remote:headful_web_test \
        //isomer/headless/storybook_headless_application:storybook_headful_web_test \
        //isomer/headless/storybook_headless_application:storybook_headful_linux_test
    ran $?
    echo "container_build.sh: the tests took $((SECONDS - start)) s"
    exit 0
fi
# Windows on Arm, built on Linux (only with the Microsoft sysroot).
windows=(--config=windows_tests_on_linux --platforms=@isomer//tools/platforms:windows_arm64)
if has windows; then
    bazel build "${windows[@]}" //isomer/windows/storybook_windows_application
    ran $?
    # The plain app, kept now: the headful build below writes the same
    # path (a flag given on the command line leaves Bazel output folders as
    # they are), and the platform tests want the app with no driver in it.
    windows_plain="$root/.ci/windows-plain"
    rm -rf "$windows_plain" && mkdir -p "$windows_plain"
    # The query names the app (its default output); the runfiles manifest,
    # which is not one, is written beside it by the build.
    exec_root="$(bazel info execution_root)"
    for f in $(bazel cquery "${windows[@]}" //isomer/windows/storybook_windows_application --output=files 2> /dev/null); do
        case "$f" in
            *.exe)
                cp "$exec_root/$f" "$windows_plain/"
                [ ! -e "$exec_root/$f.runfiles_manifest" ] || cp "$exec_root/$f.runfiles_manifest" "$windows_plain/"
                ;;
        esac
    done
    # Both files, or the smoke and the platform tests below would have no app.
    windows_staged=0
    for f in storybook_windows_application.exe storybook_windows_application.exe.runfiles_manifest; do
        [ -e "$windows_plain/$f" ] || { echo "container_build.sh: no $f staged from the plain Windows build" >&2; windows_staged=1; }
    done
    ran "$windows_staged"
    # The third-party notices are among the files that go with the app.
    if ! grep -q "/shared/notices/IsomerThirdPartyNotices.txt" "$windows_plain/storybook_windows_application.exe.runfiles_manifest"; then
        echo "container_build.sh: the Windows app has no IsomerThirdPartyNotices.txt among its files (docs/third_party_notices.md)" >&2
        ran 1
    fi
    # And the Windows Storybook with its driver built in (its headful
    # build), with the Storybook tests built for Windows to drive it there.
    bazel build "${windows[@]}" --@isomer//drive:headful //isomer/windows/storybook_windows_application \
        //isomer/headless/storybook_headless_application:storybook_headful_windows_test
    ran $?
    # The WasmKit host runtime for Windows: an app may host reactors there;
    # mixed mode over it, and the wasm cell (the Windows wasm example links
    # it; nothing built here does).
    bazel build "${windows[@]}" @isomer//shared/wasm_host:wasmkit_runtime @isomer//shared/wasm_host:mixed_runtime \
        @isomer//windows/libraries/swift_ui_wasm:host //swift_map/example_directx_windows_application
    ran $?
    # The plain Windows Storybook run under Wine, where the builder has it
    # (CI image: Wine Staging, Xvfb, Mesa): it starts, opens stories and
    # draws them. Wine draws with its own DirectWrite and fonts, so this
    # checks that the app runs, never what Windows draws.
    # A Nimbus runner (ISOMER_WINDOWS_ON_LINUX=1) has Wine, so there a missing
    # Wine or app fails the build; elsewhere the smoke is optional.
    wine_bin="$(command -v wine || { [ -x /opt/wine/bin/wine ] && echo /opt/wine/bin/wine; })"
    if [ -n "$wine_bin" ] && [ "$windows_staged" = 0 ]; then
        windows_runtime="$(bazel info output_base)/external/+swift_windows_sdk_repository+swift_windows_sdk/swift-windows-sdk/runtime/aarch64"
        PATH="$(dirname "$wine_bin"):$PATH" bazel run @isomer//tools/windows/wine_smoke -- \
            --exe "$windows_plain/storybook_windows_application.exe" --runtime "$windows_runtime" \
            --out "$root/.ci/windows-wine" text.styles buttons.labels controls.toggle images.symbols
        ran $?
    elif [ "${ISOMER_WINDOWS_ON_LINUX:-}" = 1 ]; then
        echo "container_build.sh: the Wine smoke needs Wine and the staged app on this runner (wine: ${wine_bin:-none})" >&2
        ran 1
    else
        echo "container_build.sh: no Wine here, so the Windows Storybook is built but not run"
    fi
    # The Direct3D 11 pixel checks (Windows runs them on WARP with fxc, as
    # genrules), here under Wine on Mesa (tools/windows/wine_pixels): the
    # six renderer shaders compiled by the d3dcompiler of Wine, then drawn and
    # read back through the native executor and the Swift Metal backend.
    # Without Wine, as for the smoke: a failure on a Nimbus runner, skipped
    # elsewhere.
    if [ -n "$wine_bin" ]; then
        pixel_checks=(@isomer//tools/windows/hlsl_compile @isomer//metal/isomer_metal/tests:renderer_pixels
            @isomer//metal/d3d11:renderer_check)
        if bazel build "${windows[@]}" "${pixel_checks[@]}" && bazel build @isomer//metal/isomer_metal/tests:translator_check; then
            # Each one program: the .exe (or the Linux translator) a query names.
            program() {
                for f in $(bazel cquery "$@" --output=files 2> /dev/null); do
                    case "$f" in *.exe | */translator_check) echo "$f"; return ;; esac
                done
            }
            hlsl_compile="$(program "${windows[@]}" @isomer//tools/windows/hlsl_compile)"
            renderer_pixels="$(program "${windows[@]}" @isomer//metal/isomer_metal/tests:renderer_pixels)"
            renderer_check="$(program "${windows[@]}" @isomer//metal/d3d11:renderer_check)"
            translator="$(program @isomer//metal/isomer_metal/tests:translator_check)"
            if [ -n "$hlsl_compile" ] && [ -n "$renderer_pixels" ] && [ -n "$renderer_check" ] && [ -n "$translator" ]; then
                windows_runtime="$(bazel info output_base)/external/+swift_windows_sdk_repository+swift_windows_sdk/swift-windows-sdk/runtime/aarch64"
                PATH="$(dirname "$wine_bin"):$PATH" bazel run @isomer//tools/windows/wine_pixels -- \
                    --translator "$exec_root/$translator" --hlsl-compile "$exec_root/$hlsl_compile" \
                    --renderer-pixels "$exec_root/$renderer_pixels" --renderer-check "$exec_root/$renderer_check" \
                    --runtime "$windows_runtime" --out "$root/.ci/windows-pixels"
                ran $?
            else
                echo "container_build.sh: the pixel checks built, but a query named no program for them" >&2
                ran 1
            fi
        else
            ran 1
        fi
    elif [ "${ISOMER_WINDOWS_ON_LINUX:-}" = 1 ]; then
        echo "container_build.sh: the pixel checks need Wine on this runner" >&2
        ran 1
    fi
fi
if has android; then
    # The WasmKit host runtime for Android too: an app may host reactors
    # there (Shaker does), though no app here does; and mixed mode
    # over it (its thread on the Foundation of the Swift SDK there).
    # CoreLocation and its provider for Android, which no app here takes yet.
    bazel build --platforms=@isomer//tools/platforms:android_arm64 @isomer//shared/wasm_host:wasmkit_runtime \
        @isomer//shared/wasm_host:mixed_runtime @isomer//frameworks/core_location
    ran $?
    # The checks that build for Android (some for wasm beside it; a
    # third-party library importing SwiftUI and Foundation with no
    # dependency named, through the implicit frameworks of the toolchain; the
    # library evolution test builds resilient libraries, one for a wasm page
    # and one over SwiftMap among them, and the Android wasm runtime, with
    # library evolution on for the whole build and --@isomer//:library_evolution,
    # for Android and the web).
    # Beside them, as bazel test builds what is no test too: the Windows
    # Electron package, zipped by the jar of the hermetic JDK (x86_64 on Linux,
    # so built beside Android).
    run_tests --test_output=errors //isomer/electron/example_full_react_electron_application:example_windows_package \
        //isomer/tests/foundation_networking:networking_test //isomer/tests/cxx_interop:cxx_interop_test \
        //isomer/tests/android_app_attributes:android_app_attributes_test //isomer/tests/android_aar:android_aar_test \
        //isomer/tests/notices:android_notices_test \
        //isomer/tests/android_app_attributes:android_app_permissions_test \
        //isomer/tests/android_permissions:library_permissions_stay_out_test \
        //isomer/tests/android_permissions:declared_permissions_test \
        //isomer/tests/swift6_app:swift6_app_test //isomer/tests/android_libcxx_shared:android_libcxx_shared_test \
        //isomer/tests/prebuilt_swift_library:prebuilt_swift_library_test \
        //isomer/tests/own_swift_protobuf:own_swift_protobuf_test \
        //isomer/tests/library_evolution:library_evolution_test \
        //isomer/tests/frameworks_module:frameworks_module_test \
        //isomer/tests/implicit_frameworks:implicit_frameworks_test \
        //isomer/tests/implicit_frameworks:undeclared_frameworks_test \
        //isomer/tests/implicit_frameworks:undeclared_microphone_test \
        //isomer/tests/implicit_frameworks:frameworks_unused_test \
        //isomer/tests/implicit_frameworks:coordinates_need_no_permission_test \
        //isomer/tests/implicit_frameworks:places_permissions_test \
        //swift_ffi/kotlin:app_build_test //swift_ffi/shared:long_name_analysis_test
    ran $?
    # Views keep their state when the system bars or the keyboard come and
    # go (tools/android/apksim_insets), where the image has apksim: the
    # project CI does, a fork running on a runner of GitHub does not.
    if [ -x /opt/apksim/apksim ]; then
        bazel run @isomer//tools/android/apksim_insets -- --out "$root/.ci/apksim-insets" \
            --apk-target //isomer/android/insets_probe_android_application:insets_probe_android_application_apk
        ran $?
        # A drag lasts until its finger lifts, whatever the app moves under it.
        bazel run @isomer//tools/android/apksim_gestures -- --out "$root/.ci/apksim-gestures" \
            --apk-target //isomer/tests/android_gestures:gestures_apk
        ran $?
    else
        echo "container_build.sh: no apksim here, so the insets and gestures checks were not run"
    fi
    # An Android app whose libraries use CLLocationManager without declaring
    # location: the build must stop before linking, naming the attribute.
    location_log="$(bazel build //isomer/tests/implicit_frameworks:location_undeclared_android_application_apk 2>&1)"
    if printf "%s" "$location_log" | grep -q "uses CoreLocation.CLLocationManager, which needs a permission it doesn.t declare. Set .location = "; then
        :
    else
        echo "container_build.sh: an app using CLLocationManager without location did not stop naming the attribute:" >&2
        printf "%s\n" "$location_log" | tail -20 >&2
        ran 1
    fi
    # A library naming SwiftUI through @isomer_frameworks, analysed with the
    # module flag unset: the build must stop, naming the bazelrc line to add.
    unset_log="$(bazel build --nobuild --@isomer_frameworks//:isomer=@isomer_frameworks//:unset \
        //isomer/tests/frameworks_module:shared_view_android 2>&1)"
    if printf "%s" "$unset_log" | grep -q "build --@isomer_frameworks//:isomer=@isomer//:swift_ui"; then
        :
    else
        echo "container_build.sh: an unset @isomer_frameworks flag did not stop the build naming its line:" >&2
        printf "%s\n" "$unset_log" | tail -20 >&2
        ran 1
    fi
fi
if has web; then
    # The tests that draw nothing run here; those that do (the web Storybook
    # in Chrome, the headful apps) in headful mode, container-verify, at
    # verify. The web-view session test drives a page in Chrome that draws
    # nothing. Beside them the builds of the threads SDK (wasm32-wasip1-threads):
    # the SQLite check in headless Chrome on Web Worker threads, and under the
    # WASI Threads of WasmKit the threaded tap counter frame for frame with the
    # single-threaded one. And a
    # text field key reaching a wasm page under WasmKit (iso_hot_key_event),
    # what a guest may ask of its host (GuestAccess),
    # the parsed modules WasmKit keeps, dropped with the last view, and the
    # network probe through an injected HTTP host, single-threaded and
    # threaded (its tasks off the main actor run too). And threads in the
    # browser: a threaded WASI command and a threaded reactor in headless
    # Chrome, their threads Web Workers, the page served cross-origin isolated
    # (and a page served without, which refuses the reactor), docs/web_threads.md.
    # And C++ calling Swift through its generated header, built with the plain
    # and the threads SDK and run in headless Chrome, docs/cxx_interop.md.
    # And every page of the web site of a release, in a wide window and a
    # phone (its files, links and width, its errors, Metal drawn).
    # CoreLocation and its provider for the web, which no app here takes yet.
    bazel build --platforms=@isomer//tools/platforms:wasm32 @isomer//frameworks/core_location
    ran $?
    # And, by their name, the check every web site has of its own imports.
    site_tests="$(bazel query --noshow_progress "filter(_site_imports_test\$, tests(//...))")" && [ -n "$site_tests" ]
    ran $?
    run_tests --test_output=errors //isomer/tests/sqlite_wasi:sqlite_file_test //isomer/tests/webview_session:session_test \
        //isomer/tests/sqlite_wasi:sqlite_file_threads_test //isomer/tests/wasm_engines:wasmkit_threads_test \
        //isomer/tests/wasm_key_event:wasm_key_event_test //isomer/tests/wasm_guest_access:wasm_guest_access_test \
        //isomer/tests/wasm_engines:wasmkit_modules_test //isomer/tests/wasm_engines:wasmkit_guest_temp_dir_test \
        //isomer/tests/side_modules:side_module_render_test //isomer/tests/side_modules:side_module_render_node_test \
        $site_tests //swift_ffi/typescript:all //swift_ffi/typescript:ts_transitive_typecheck_test \
        //isomer/tests/wasm_engines:wasmkit_networking_test //isomer/tests/web_threads:all \
        //isomer/tests/wasm_reverse_cxx:all //isomer/tests/notices:web_notices_test //isomer/tests/site:all
    ran $?
    cd "$root"
    # A one_configuration (the slim reactor SwiftUI) analysed with the in-app
    # SwiftProtobuf flag on, which records the configuration it came from as
    # JSON: on every pull request, not only where Apple apps build. With a
    # feature set, as builds have: --features is a list, which an empty one
    # never walks.
    bazel build --nobuild --features=swift.emit_symbol_graph \
        --@isomer//:swift_protobuf_in_app_configuration //wasm/libraries/hot_swift_ui
    ran $?
    # And every test of the isomer module, by pattern, so that a new one runs
    # with nothing to add here. With the web, as many of them are wasm, and a
    # job whose lanes each have a platform runs them once. Bazel leaves out the
    # manual ones and those of another system (target_compatible_with; the Mac
    # runs its own: mode mac). Those built for wasm are WASI commands run in
    # headless Chrome (//tools/wasm/wasi_run_browser).
    run_tests --test_output=errors --build_tests_only //...
    ran $?
    cd "$root/examples"
fi
if has linux; then
    # The tests of the Storybooks as apps: the web one is built here and run
    # in headful mode; the Linux one runs here, under Xvfb.
    bazel build //isomer/tests/platforms:all
    ran $?
    run_tests --test_output=errors //isomer/tests/platforms:storybook_linux_test //isomer/tests/notices:linux_notices_test \
        //isomer/tests/linux_main_queue:linux_main_queue_test
    ran $?
    # The headless tests: the Storybook built for the headless host and
    # driven through its runtime (//isomer/headless in the examples), nothing
    # drawn, and served over every transport (//isomer/remote: gRPC, WebSockets,
    # Unix sockets, the CLI, the web thin client in headless Chrome). With
    # them the selection probe served headless, what its apps draw in
    # remote mode. The Apple targets among them (the hosted iPhone tests,
    # the Mac runner of the headful tests) belong to the Apple build.
    apple_headless=()
    has apple || apple_headless=(-//isomer/headless/storybook_headless_application:storybook_hosted_ios_test
                                 -//isomer/headless/storybook_headless_application:storybook_headful_apple_runner)
    run_tests --@isomer//headless $(log_of headless) --test_output=errors -- //isomer/headless/... //isomer/remote/... \
        //isomer/shared/selection_probe_application:selection_probe_server ${apple_headless[@]+"${apple_headless[@]}"}
    ran $?
    # The headful apps and their tests built (run in headful mode).
    bazel build --@isomer//drive:headful $(log_of headful) //isomer/remote:headful_web_test \
        //isomer/headless/storybook_headless_application:storybook_headful_web_test \
        //isomer/headless/storybook_headless_application:storybook_headful_linux_test
    ran $?
    cd "$root"
    # The Linux wasm cell too (Shaker on Linux links it; nothing
    # here does), mixed mode on Linux (its thread on corelibs Foundation),
    # and the metal-cpp check (its C ABI, headers and C++, built here and
    # run by hand, as the Metal checks on OpenGL ES are).
    bazel build //metal/gles2/tests:pixels //metal/gles/tests/renderer:pixels //linux/libraries/swift_ui_wasm //shared/wasm_host:mixed_runtime \
        //metal/cpp/tests:gles_metal_cpp_check
    ran $?
    # Exercise the private fallback and all six production shader entries
    # on Mesa without a display. Cache population remains build-only.
    if [ "$mode" != all ]; then
        EGL_PLATFORM=surfaceless bazel run //metal/gles/tests/renderer:pixels
        ran $?
        EGL_PLATFORM=surfaceless MESA_GLES_VERSION_OVERRIDE=2.0 bazel run //metal/gles2/tests:pixels
        ran $?
    fi
    cd "$root/examples"
fi
# The examples have no such pattern, as each platform takes flags of its own:
# a test that neither ran above nor is listed as run elsewhere fails here.
if [ -n "${ISOMER_EXAMPLE_TESTS:-}" ]; then
    mkdir -p "$ISOMER_EXAMPLE_TESTS" || ran 1
    for platform in web linux android; do
        ! has $platform || printf "%s\n" ${example_tests[@]+"${example_tests[@]}"} > "$ISOMER_EXAMPLE_TESTS/$platform" || ran 1
    done
elif has web && has linux && has android; then
    swift "$root/tools/ci/check_example_tests.swift" "${example_tests[@]}"
    ran $?
    swift "$root/tools/ci/check_package_lists.swift"
    ran $?
fi
echo "container_build.sh: the tests took $((SECONDS - start)) s"

# all and pr: the x86_64 APK and the AndroidX override built too, and done.
if [ "$mode" = all ] || [ "$mode" = pr ]; then
    if has android; then
        if [ -n "${ISOMER_ANDROID_X86_64:-}" ]; then
            bazel build --android_platforms=@rules_android//:x86_64 \
                //isomer/android/storybook_android_application:storybook_android_application_apk
            ran $?
        fi
        # An app with AndroidX of its own points Isomer at its set
        # (docs/android_maven.md): the Android Storybook built through one.
        bazel build --@isomer//android/maven:androidx=//isomer/tests/android_maven:androidx_for_isomer \
            //isomer/android/storybook_android_application:storybook_android_application_apk
        ran $?
        # SwiftMap on Android as an app of its own (its MapSurfaceView and
        # bridge, which the Storybook, linking only the map engine, never
        # builds), in the examples module.
        bazel build //swift_map/example_opengl_android_application:example_opengl_android_application_apk
        ran $?
    fi
    df -h / /mnt 2> /dev/null || df -h /
    "$root/tools/ci/ci_bazel.sh" repository-report "${ISOMER_BAZEL_CACHE:-$HOME/.cache/isomer-bazel}" || true
    exit 0
fi
fi
# tests: nothing more, those apps being another run of this script (apps).
if [ "$collect" = 0 ]; then
    exit 0
fi
# The apps tested elsewhere, on the other GitHub machines: the workflow
# uploads each folder as an artifact. A run clears only the platforms it
# builds: the release job builds the Apple apps, then the Windows ones, and
# its juicebox step tests the Apple apps after both runs.
platforms_out="$root/.ci/platforms"
mkdir -p "$platforms_out/headful"
if has apple; then
    rm -rf "$platforms_out"/*.ipa "$platforms_out"/*.zip "$platforms_out"/headful/*.ipa "$platforms_out"/headful/*.zip \
        "$platforms_out/headful/storybook_headful_apple_runner" "$platforms_out/headful/probe" "$platforms_out/headful/hosted"
fi
if has android; then rm -rf "$platforms_out"/android-* "$platforms_out"/headful/storybook-*.apk; fi
if has windows; then rm -rf "$platforms_out/windows" "$platforms_out/windows-headful"; fi
chmod -R 777 "$platforms_out"
exec_root="$(bazel info execution_root)"
files() { bazel cquery "$@" --output=files 2> /dev/null; }
if has apple; then
    # The iPhone and Mac Storybooks, and the web-view iPhone app (the
    # Storybook as wasm in a web view, drawn by the tree renderer), for
    # tools/ci/hosted_apple_test.sh.
    for f in $(files --ios_multi_cpus=sim_arm64 //isomer/apple/storybook_ios_application:storybook_ios_sim_application) \
             $(files --ios_multi_cpus=sim_arm64 //isomer/apple/webview_ios_application) \
             $(files //isomer/apple/storybook_macos_application); do
        case "$f" in *.ipa | *.zip) cp "$exec_root/$f" "$platforms_out/" ;; esac
    done
    # The Isomer module in apps at its declared minimum (iOS 16 and macOS 13
    # in Package.swift): API newer than that, used without an availability,
    # fails here, not in an app below the minimum of the Storybook.
    bazel build --ios_multi_cpus=sim_arm64 //isomer/apple/minimum_os_application:minimum_os_ios_application \
        //isomer/apple/minimum_os_application:minimum_os_macos_application
    ran $?
    # The same apps with their drivers built in (--@isomer//drive:headful),
    # for the Storybook tests run headful (tools/ci/hosted_headful_test.sh).
    headful=(--@isomer//drive:headful)
    bazel build "${headful[@]}" --ios_multi_cpus=sim_arm64 \
        //isomer/apple/storybook_ios_application:storybook_ios_sim_application //isomer/apple/storybook_macos_application
    ran $?
    for f in $(files "${headful[@]}" --ios_multi_cpus=sim_arm64 //isomer/apple/storybook_ios_application:storybook_ios_sim_application) \
             $(files "${headful[@]}" //isomer/apple/storybook_macos_application); do
        case "$f" in *.ipa | *.zip) cp "$exec_root/$f" "$platforms_out/headful/" ;; esac
    done
    # And the tests that drive them, a Mac command, run on the Mac as they are.
    runner=//isomer/headless/storybook_headless_application:storybook_headful_apple_runner
    if bazel build "$runner"; then
        for f in $(files "$runner"); do cp "$exec_root/$f" "$platforms_out/headful/storybook_headful_apple_runner"; done
    else
        ran 1
    fi
    # The driver probe on the SwiftUI of Apple (views shaped as those of an
    # app), upright and turned to landscape by itself, and on the Mac, and
    # its tests, a Mac command as for the Storybook: the checks of the Apple
    # driver itself.
    probe_apps=(//isomer/apple/driver_probe_ios_application:driver_probe_ios_application
                //isomer/apple/driver_probe_ios_application:driver_probe_landscape_ios_application)
    probe_mac=//isomer/apple/driver_probe_macos_application
    probe_runner=//isomer/headless/driver_probe:driver_probe_headful_apple_runner
    if bazel build "${headful[@]}" --ios_multi_cpus=sim_arm64 "${probe_apps[@]}" && bazel build "${headful[@]}" "$probe_mac" &&
        bazel build "$probe_runner"; then
        mkdir -p "$platforms_out/headful/probe"
        for app in "${probe_apps[@]}"; do
            for f in $(files "${headful[@]}" --ios_multi_cpus=sim_arm64 "$app"); do
                case "$f" in *.ipa) cp "$exec_root/$f" "$platforms_out/headful/probe/" ;; esac
            done
        done
        for f in $(files "${headful[@]}" "$probe_mac"); do
            case "$f" in *.zip) cp "$exec_root/$f" "$platforms_out/headful/probe/" ;; esac
        done
        for f in $(files "$probe_runner"); do cp "$exec_root/$f" "$platforms_out/headful/probe/driver_probe_headful_apple_runner"; done
    else
        ran 1
    fi
    # And the tests hosted in the iPhone app: their XCTest bundle and the
    # app built to host them (headful, for the simulator), which the Mac
    # runs with an xctestrun of its own (tools/ci/hosted_headful_test.sh),
    # as rules_apple runs them.
    hosted=(--@isomer//drive:headful --ios_multi_cpus=sim_arm64)
    if bazel build "${hosted[@]}" //isomer/headless/storybook_headless_application:storybook_hosted_ios_test \
        //isomer/apple/storybook_ios_application:storybook_test_host; then
        mkdir -p "$platforms_out/headful/hosted"
        # One query a target (cquery takes one expression); the bundle is
        # the test target internal bundle target archive.
        for f in $(files "${hosted[@]}" //isomer/headless/storybook_headless_application:storybook_hosted_ios_test.__internal__.__test_bundle) \
                 $(files "${hosted[@]}" //isomer/apple/storybook_ios_application:storybook_test_host); do
            case "$f" in *.zip | *.ipa) cp "$exec_root/$f" "$platforms_out/headful/hosted/" ;; esac
        done
        ls -l "$platforms_out/headful/hosted"
    else
        ran 1
    fi
fi
if has android; then
    # The Android Storybook for the phone that tests it
    # (ISOMER_ANDROID_TEST_ABI: x86_64 for the emulator or Waydroid on the
    # GitHub Ubuntu runner, arm64-v8a for Waydroid on a Nimbus Android
    # runner; tools/ci/hosted_android_test.sh), and with its driver built
    # in, for the Storybook tests run headful there.
    abi="${ISOMER_ANDROID_TEST_ABI:-x86_64}"
    case "$abi" in x86_64 | arm64-v8a) ;; *) echo "container_build.sh: ISOMER_ANDROID_TEST_ABI is x86_64 or arm64-v8a" >&2; exit 2 ;; esac
    x86=(--android_platforms=@rules_android//:$abi)
    android=//isomer/android/storybook_android_application:storybook_android_application_apk
    mkdir -p "$platforms_out/android-$abi"
    for flavour in plain headful; do
        extra=()
        [ "$flavour" = plain ] || extra=(--@isomer//drive:headful)
        if bazel build ${extra[@]+"${extra[@]}"} "${x86[@]}" "$android"; then
            for f in $(files ${extra[@]+"${extra[@]}"} "${x86[@]}" "$android"); do
                case "$f" in
                    *_unsigned.apk) ;;
                    *.apk) if [ "$flavour" = plain ]; then cp "$exec_root/$f" "$platforms_out/android-$abi/storybook.apk"
                           else cp "$exec_root/$f" "$platforms_out/headful/storybook-$abi.apk"; fi ;;
                esac
            done
        else
            ran 1
        fi
    done
    # The Storybook in web-view mode (its site in the APK, Kotlin only; for
    # the ABI of the phone too, as AndroidX brings a native library of its own),
    # for the web-view test after the stories there.
    webview=//isomer/android/webview_android_application:webview_android_application_apk
    if bazel build "${x86[@]}" "$webview"; then
        for f in $(files "${x86[@]}" "$webview"); do
            case "$f" in
                *_unsigned.apk) ;;
                *.apk) cp "$exec_root/$f" "$platforms_out/android-$abi/webview.apk" ;;
            esac
        done
    fi
    [ -f "$platforms_out/android-$abi/webview.apk" ] || { echo "no web-view APK"; ran 1; }
    # A compiled app with a wasm page in it (WasmView, its launch off the
    # main thread), for the launch check after the stories there: a page
    # that traps at launch fails it.
    wasm_page=//isomer/android/wasm_page_android_application:wasm_page_android_application_apk
    if bazel build "${x86[@]}" "$wasm_page"; then
        for f in $(files "${x86[@]}" "$wasm_page"); do
            case "$f" in
                *_unsigned.apk) ;;
                *.apk) cp "$exec_root/$f" "$platforms_out/android-$abi/wasm_page.apk" ;;
            esac
        done
    fi
    [ -f "$platforms_out/android-$abi/wasm_page.apk" ] || { echo "no wasm page APK"; ran 1; }
    # A split view whose first selection gives its detail a bar, for the check
    # on a wide screen after the wasm page there.
    split_pane=//isomer/android/split_pane_probe_android_application:split_pane_probe_android_application_apk
    if bazel build "${x86[@]}" "$split_pane"; then
        for f in $(files "${x86[@]}" "$split_pane"); do
            case "$f" in
                *_unsigned.apk) ;;
                *.apk) cp "$exec_root/$f" "$platforms_out/android-$abi/split_pane.apk" ;;
            esac
        done
    fi
    [ -f "$platforms_out/android-$abi/split_pane.apk" ] || { echo "no split pane APK"; ran 1; }
fi
if has windows; then
    # The plain app kept before its headful build (above), for
    # tools/ci/hosted_windows_test.ps1.
    mkdir -p "$platforms_out/windows"
    cp "$windows_plain"/*.exe "$platforms_out/windows/" 2> /dev/null || echo "no plain Windows app"
    sdk="$(bazel info output_base)/external/+swift_windows_sdk_repository+swift_windows_sdk/swift-windows-sdk"
    cp "$sdk"/runtime/aarch64/*.dll "$platforms_out/windows/" 2>/dev/null
    cp -R "$root/examples/isomer/storybook/assets" "$platforms_out/windows/assets"
    # The headful Windows Storybook and its tests, for the windows job on a
    # GitHub VM: both executables, the Swift runtime and XCTest DLLs, the
    # assets and the launcher.
    mkdir -p "$platforms_out/windows-headful"
    # The test where its build put it, and the headful app beside it in
    # that configuration (the headful flag names its output folder).
    test_exe="$(find -L "$exec_root/bazel-out" -path "*/bin/isomer/headless/storybook_headless_application/storybook_headful_windows_test.exe" 2>/dev/null | head -1)"
    if [ -n "$test_exe" ]; then
        cp "$test_exe" "$platforms_out/windows-headful/"
        cp "${test_exe%%/bin/*}/bin/isomer/windows/storybook_windows_application/storybook_windows_application.exe" "$platforms_out/windows-headful/" ||
            echo "no headful Windows app beside $test_exe"
    else
        echo "no storybook_headful_windows_test.exe under $exec_root/bazel-out"
    fi
    cp "$sdk"/runtime/aarch64/*.dll "$platforms_out/windows-headful/" 2>/dev/null
    # XCTest and Testing for arm64, with every DLL beside them
    # (_TestingInterop and the rest they load): bin64a in the SDK (bin64
    # is x64, bin32 x86).
    find -L "$sdk/Windows.platform" -path "*/bin64a/*" \( -iname "XCTest.dll" -o -iname "Testing.dll" \) 2>/dev/null |
        while read -r dll; do cp "$(dirname "$dll")"/*.dll "$platforms_out/windows-headful/"; done
    cp -R "$root/examples/isomer/storybook/assets" "$platforms_out/windows-headful/assets"
    cp "$root/drive/launchers/windows_launcher.sh" "$platforms_out/windows-headful/"
fi
chmod -R a+rwX "$platforms_out"
ls -lR "$platforms_out" | head -80
df -h / /mnt 2> /dev/null || df -h /
# What the repository cache holds, and what main saving it would trim
# (tools/ci/ci_bazel.sh trim): its size against the 10 GB GitHub keeps.
"$root/tools/ci/ci_bazel.sh" repository-report "${ISOMER_BAZEL_CACHE:-$HOME/.cache/isomer-bazel}" || true
exit 0
'

cd "$ROOT/examples"
exec bash -c "$steps" container_build "$ROOT" "$mode" "$out" "$platforms" "$collect" "$@"
