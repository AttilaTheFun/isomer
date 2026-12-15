#!/bin/bash
# The Android Storybook's stories on GitHub's own Ubuntu runner (x86_64, with
# KVM: free for a public repository), or on a Nimbus Android runner (arm64,
# Waydroid as the runner itself). The phone is
# tools/ci/hosted_android_emulator.sh's; the app is the test APK CI's
# Android build made for that phone (tools/ci/container_build.sh with
# ISOMER_PLATFORMS=android, ISOMER_ANDROID_TEST_ABI). Then tools/ci/android_test.sh, and, with
# the Storybook in web-view mode beside it (webview.apk), on the same phone
# tools/ci/android_webview_test.sh.
#
#   tools/ci/hosted_android_test.sh <storybook .apk> <out>
set -euo pipefail
# Nothing here reads standard input, and adb mustn't either: on a device
# without adb's shell protocol (Android 6.0, API 23) `adb shell` copies
# stdin to the device until it closes, so one left open hangs the call.
exec < /dev/null
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
apk="${1:?usage: hosted_android_test.sh <storybook .apk> <out>}"
mkdir -p "${2:?<out>}"
out="$(cd "$2" && pwd)"
stories=($(sed -n 's/^ *"\([a-z]*\.[a-z]*\)",$/\1/p' "$ROOT/examples/isomer/tests/platforms/stories.bzl"))
[ ${#stories[@]} -gt 0 ] || { echo "hosted_android_test.sh: no stories" >&2; exit 1; }
# The SDK's adb on GitHub's runner; the image's own on a Nimbus Android
# runner (Waydroid as the runner itself), which has no SDK.
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -n "$sdk" ]; then adb="$sdk/platform-tools/adb"; else adb="$(command -v adb)" || { echo "hosted_android_test.sh: no adb" >&2; exit 1; }; fi
"$ROOT/tools/ci/hosted_android_emulator.sh" "$out/emulator.log" "$out/serial" < /dev/null > /dev/null
serial="$(cat "$out/serial")"
status=0
"$ROOT/tools/ci/android_test.sh" "$adb" "$serial" "$apk" "$out" "${stories[@]}" || status=1
webview="$(dirname "$apk")/webview.apk"
if [ -f "$webview" ]; then
    "$ROOT/tools/ci/android_webview_test.sh" "$adb" "$serial" "$webview" "$out/webview" || status=1
else
    echo "hosted_android_test.sh: no web-view app beside the Storybook ($webview)" >&2
    status=1
fi
# A compiled app with a wasm page in it (wasm_page.apk): the page must draw
# its first frame (the tap counter's "Tapped 0 times") with the app alive.
wasm_page="$(dirname "$apk")/wasm_page.apk"
if [ -f "$wasm_page" ]; then
    a() { "$adb" -s "$serial" "$@"; }
    # Installed and launched as the Storybook is (android_test.sh): each
    # failure said, never set -e ending the script without a word (monkey,
    # here until 0.67.1's release run, aborted there with -5, exit 251).
    if ! a install -r "$wasm_page" > "$out/wasm-page-install.txt" 2>&1; then
        echo "hosted_android_test.sh: the wasm page app did not install: $(tail -1 "$out/wasm-page-install.txt")" >&2
        status=1
    fi
    a logcat -c || true
    a shell am start -W -n dev.isomer.wasmpage/.MainActivity > "$out/wasm-page-start.txt" 2>&1 || true
    drawn=""
    for _ in $(seq 1 30); do
        sleep 2
        # In /data/local/tmp, the shell's own (android_webview_test.sh's screen).
        a shell uiautomator dump /data/local/tmp/wasm-page.xml > /dev/null 2>&1 || true
        if a exec-out cat /data/local/tmp/wasm-page.xml 2> /dev/null | grep -q "Tapped 0 times"; then drawn=1; break; fi
    done
    if [ -n "$drawn" ] && [ -n "$(a shell pidof dev.isomer.wasmpage)" ]; then
        echo "hosted_android_test.sh: the wasm page drew its first frame"
    else
        echo "hosted_android_test.sh: the wasm page drew no first frame, or its app died" >&2
        a logcat -d -b crash > "$out/wasm-page-crash.txt" 2>&1 || true
        a logcat -d -s "Isomer:*" "AndroidRuntime:E" > "$out/wasm-page-log.txt" 2>&1 || true
        status=1
    fi
else
    echo "hosted_android_test.sh: no wasm page app beside the Storybook ($wasm_page)" >&2
    status=1
fi
exit $status
