#!/bin/bash
# What only a real Android runs, on GitHub's own Ubuntu runner (x86_64,
# with KVM) or on a Nimbus Android runner (arm64, Waydroid as the runner
# itself): the Storybook in web-view mode (webview.apk, a web view's page:
# tools/ci/android_webview_test.sh) and a compiled app with a wasm page in it
# (wasm_page.apk, its page drawn by work off the main thread) and a split
# view's first selection on a wide screen (split_pane.apk), all beside
# the Storybook's APK, the test APKs CI's Android build made for that phone
# (tools/ci/container_build.sh with ISOMER_PLATFORMS=android,
# ISOMER_ANDROID_TEST_ABI). The phone is tools/ci/hosted_android_emulator.sh's.
# The Storybook's own stories run on apksim (tools/android/apksim_storybook),
# and tools/ci/android_test.sh still runs them on any phone by hand.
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
# The SDK's adb on GitHub's runner; the image's own on a Nimbus Android
# runner (Waydroid as the runner itself), which has no SDK.
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -n "$sdk" ]; then adb="$sdk/platform-tools/adb"; else adb="$(command -v adb)" || { echo "hosted_android_test.sh: no adb" >&2; exit 1; }; fi
"$ROOT/tools/ci/hosted_android_emulator.sh" "$out/emulator.log" "$out/serial" < /dev/null > /dev/null
serial="$(cat "$out/serial")"
a() { "$adb" -s "$serial" "$@"; }
status=0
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
# A split view on a wide screen (split_pane.apk): the first row tapped must show
# its view in the detail, whose stack had a root without a bar until then
# (isomer#741; apksim drew it right, so only a real Android can tell).
split_pane="$(dirname "$apk")/split_pane.apk"
if [ -f "$split_pane" ]; then
    if ! a install -r "$split_pane" > "$out/split-pane-install.txt" 2>&1; then
        echo "hosted_android_test.sh: the split pane app did not install: $(tail -1 "$out/split-pane-install.txt")" >&2
        status=1
    fi
    # The size and density in use (an override's line is the last), put back below.
    size="$(a shell wm size | tr -d '\r' | sed -n 's/.*size: //p' | tail -1)"
    density="$(a shell wm density | tr -d '\r' | sed -n 's/.*density: //p' | tail -1)"
    a shell wm size 2400x1600 || true
    a shell wm density 320 || true
    sleep 3
    a shell am start -S -W -n dev.isomer.splitpaneprobe/.MainActivity > "$out/split-pane-start.txt" 2>&1 || true
    # Waits for a view with text $1 on the screen; the last dump in $out.
    split_pane_shows() {
        for _ in $(seq 1 15); do
            sleep 2
            a shell uiautomator dump /data/local/tmp/split-pane.xml > /dev/null 2>&1 || true
            a exec-out cat /data/local/tmp/split-pane.xml > "$out/split-pane.xml" 2> /dev/null || true
            if grep -q "text=\"$1\"" "$out/split-pane.xml"; then return 0; fi
        done
        return 1
    }
    shown=""
    if split_pane_shows "Nothing selected 0"; then
        read -r x1 y1 x2 y2 <<< "$(grep -o '<node [^>]*text="Row 1"[^>]*>' "$out/split-pane.xml" | head -1 |
            sed -E 's/.*bounds="\[([0-9]+),([0-9]+)\]\[([0-9]+),([0-9]+)\]".*/\1 \2 \3 \4/')" || true
        if [ -n "${y2:-}" ]; then
            a shell input tap $(((x1 + x2) / 2)) $(((y1 + y2) / 2)) || true
            if split_pane_shows "Chat 1" && ! grep -q 'text="Nothing selected' "$out/split-pane.xml"; then shown=1; fi
        fi
    fi
    a exec-out screencap -p > "$out/split-pane.png" 2> /dev/null || true
    if [ -n "$shown" ]; then
        echo "hosted_android_test.sh: the split view's first selection showed its detail"
    else
        echo "hosted_android_test.sh: the split view's first selection did not show its detail (split-pane.png, split-pane.xml)" >&2
        status=1
    fi
    if [ -n "$size" ]; then a shell wm size "$size" || true; fi
    if [ -n "$density" ]; then a shell wm density "$density" || true; fi
else
    echo "hosted_android_test.sh: no split pane app beside the Storybook ($split_pane)" >&2
    status=1
fi
exit $status
