#!/bin/bash
# The iPhone and Mac Storybooks' test stories, where CI runs them: the
# iPhone's on a simulator made for the run (an iPhone 17 of the newest iOS
# simctl has, its status bar held at 9:41), on a Nimbus runner with
# agent-sim's phones (its `xcrun simctl`) or on a Mac; the Mac's on a Mac's
# own screen (a Nimbus macOS VM). The apps are the ones CI's Apple build
# made (tools/ci/container_build.sh with ISOMER_PLATFORMS=apple). Each story
# opened at launch (ISO_STORYBOOK_STORY), pictured once two pictures in a
# row agree (the Mac's by its window alone), and checked for having drawn
# something; the pictures kept in <out>.
#
#   tools/ci/hosted_apple_test.sh <storybook_ios_sim_application .ipa> <storybook_macos_application .zip> <out> [<webview_ios_application .ipa>]
#
#   HOSTED_APPLE_PLATFORMS  ios, macos or both (the default): the half or
#                           halves run here (the other's file may be "").
#                           Both: the Mac's stories beside the iPhone's, once
#                           the simulator answers launches
#   HOSTED_APPLE_APPS       the iPhone's: storybook, webview or both (the
#                           default). webview alone: a proof of the same
#                           Storybook pictures its stories, these among them
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
absolute() { printf '%s/%s' "$(cd "$(dirname "$1")" && pwd)" "$(basename "$1")"; }
platforms=" ${HOSTED_APPLE_PLATFORMS:-ios macos} "
has() { [[ $platforms == *" $1 "* ]]; }
phone_apps=" ${HOSTED_APPLE_APPS:-storybook,webview} "
phone_apps="${phone_apps//,/ }"
ipa="" macos_zip=""
has ios && ipa="$(absolute "${1:?usage: hosted_apple_test.sh <.ipa> <.zip> <out>}")"
has macos && macos_zip="$(absolute "${2:?<.zip>}")"
mkdir -p "${3:?<out>}"
out="$(cd "$3" && pwd)"
webview_ipa=""
[[ $phone_apps != *" webview "* ]] || [ -z "${4:-}" ] || webview_ipa="$(absolute "$4")"
if has ios && [[ $phone_apps != *" storybook "* ]] && [ -z "$webview_ipa" ]; then
    echo "hosted_apple_test: no web-view app, and the Storybook's stories weren't asked for" >&2; exit 2
fi
stories=($(sed -n 's/^ *"\([a-z]*\.[a-z]*\)",$/\1/p' "$ROOT/examples/isomer/tests/platforms/stories.bzl"))
[ ${#stories[@]} -gt 0 ] || { echo "hosted_apple_test: no stories" >&2; exit 1; }
BUNDLE=com.LoganShire.Storybook
work="$(mktemp -d)"
udid="" pid="" mac_side=""
cleanup() {
    [ -n "$pid" ] && kill "$pid" 2>/dev/null
    [ -n "$mac_side" ] && kill "$mac_side" 2>/dev/null
    [ -z "$udid" ] || hosted_sim_end
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 143' TERM INT
# A picture of almost nothing (one colour compresses to a few KB): nothing drawn.
drawn() {
    [ -s "$1" ] && [ "$(wc -c <"$1")" -gt 20000 ]
}
# Two pictures in a row alike, at most a few more tries.
steady() {
    local shoot="$1" path="$2" tries=0
    until $shoot "$path"; do
        tries=$((tries + 1)); [ $tries -lt 5 ] || return 1; sleep 2
    done
    for _ in 1 2 3 4 5; do
        sleep 2
        $shoot "$path.again.png" || continue
        if cmp -s "$path" "$path.again.png"; then rm -f "$path.again.png"; return 0; fi
        mv "$path.again.png" "$path"
    done
}
failures=0

if has ios; then
    # The iPhone: a simulator of the run's own (tools/ci/hosted_simulator.sh,
    # which starts it again should GitHub's image take it down).
    . "$ROOT/tools/ci/hosted_simulator.sh"
    mkdir -p "$work/ios" && unzip -q "$ipa" -d "$work/ios" || exit 1
    prepare_ios() {
        xcrun simctl status_bar "$udid" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
            --cellularMode active --cellularBars 4 --operatorName "" --batteryState charged --batteryLevel 100
        xcrun simctl ui "$udid" appearance light
        xcrun simctl install "$udid" "$work/ios/Payload/"*.app || return 1
        [ ! -d "$work/webview/Payload" ] || xcrun simctl install "$udid" "$work/webview/Payload/"*.app
    }
    hosted_sim_start "isomer-test-$$" prepare_ios || exit 1
    # Booted isn't ready for launches: an agent-sim phone's SpringBoard
    # can still be starting (the first four stories once got no reply in
    # 30 s each). The app launched until a launch is answered, at most
    # about five minutes, before the first story.
    ios_ready() {
        local try
        for try in 1 2 3 4 5 6 7 8; do
            if xcrun simctl launch "$udid" "$BUNDLE" > /dev/null 2>&1; then
                xcrun simctl terminate "$udid" "$BUNDLE" > /dev/null 2>&1
                [ "$try" -eq 1 ] || echo "hosted_apple_test: launches answered after $try tries" >&2
                return 0
            fi
            sleep 10
        done
        echo "hosted_apple_test: launches still unanswered after $try tries; going on" >&2
    }
    ios_ready
    # The Mac's half beside this one, a run of this script: its window is on
    # the Mac's own screen, the simulator has none there.
    if has macos; then
        HOSTED_APPLE_PLATFORMS=macos "$0" "" "$macos_zip" "$out" > "$work/macos.log" 2>&1 &
        mac_side=$!
    fi
    ios_shot() { xcrun simctl io "$udid" screenshot --mask=black "$1" >/dev/null 2>&1; }
    # A story opened and pictured; once more if the simulator went down under it.
    ios_story() {
        local bundle="$1" story="$2" picture="$3" wait="$4"
        xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1
        # Its standard error kept beside the picture (the web-view app's page
        # logs its start there: session_host.js through the head).
        SIMCTL_CHILD_ISO_MAP_TILES=none SIMCTL_CHILD_ISO_STORYBOOK_STORY="$story" xcrun simctl launch --stderr="${picture%.png}.log" \
            "$udid" "$bundle" >/dev/null || return 2
        sleep 4
        # The web-view app's reactor compiled by WebKit first: a picture every
        # 2 s until its page says the app drew (session_host.js; an error page
        # is a picture too) and one shows it, for at most <wait> seconds.
        local waited=0 log="${picture%.png}.log" frame="the app's first frame"
        until [ "$wait" -eq 0 ] || { grep -q "$frame" "$log" && ios_shot "$picture" && drawn "$picture"; }; do
            [ "$waited" -lt "$wait" ] || break
            sleep 2
            waited=$((waited + 2))
        done
        steady ios_shot "$picture" && drawn "$picture" || return 1
        [ "$wait" -eq 0 ] || grep -q "$frame" "$log" || return 3
    }
    ios_stories() {
        local kind="$1" bundle="$2" wait="$3" story status
        for story in "${stories[@]}"; do
            ios_story "$bundle" "$story" "$out/$kind-$story.png" "$wait"
            status=$?
            if [ $status -ne 0 ] && ! hosted_sim_healthy && hosted_sim_recover "$out"; then
                ios_story "$bundle" "$story" "$out/$kind-$story.png" "$wait"
                status=$?
            fi
            case $status in
            0) echo "hosted_apple_test: $kind $story" ;;
            2) echo "hosted_apple_test: $kind $story: didn't launch" >&2; failures=$((failures + 1)) ;;
            3) echo "hosted_apple_test: $kind $story: its page never drew the app (an error page?)" >&2; failures=$((failures + 1)) ;;
            *) echo "hosted_apple_test: $kind $story: nothing drawn" >&2; failures=$((failures + 1)) ;;
            esac
        done
    }
    phone_count=0
    if [[ $phone_apps == *" storybook "* ]]; then
        ios_stories ios "$BUNDLE" 0
        phone_count=${#stories[@]}
    fi
    # The web-view app (examples/isomer/apple/webview_ios_application, docs/modes.md),
    # when given: the Storybook as wasm in a web view out of sight, drawn by the
    # tree renderer over the session; each story opened as the Storybook's are,
    # its picture checked for having drawn (not the spinner of a session that
    # never began), and its page's log for the app's first frame (not the
    # error page of one that failed).
    webview_count=0
    if [ -n "$webview_ipa" ]; then
        WEBVIEW_BUNDLE=com.LoganShire.IsomerExamples.WebView
        xcrun simctl terminate "$udid" "$BUNDLE" >/dev/null 2>&1
        mkdir -p "$work/webview" && unzip -q "$webview_ipa" -d "$work/webview" &&
            { xcrun simctl install "$udid" "$work/webview/Payload/"*.app ||
              { ! hosted_sim_healthy && hosted_sim_recover "$out"; }; } ||
            { echo "hosted_apple_test: the web-view app didn't install" >&2; failures=$((failures + 1)); webview_ipa=""; }
    fi
    if [ -n "$webview_ipa" ]; then
        webview_count=${#stories[@]}
        ios_stories ios-webview "$WEBVIEW_BUNDLE" "${HOSTED_WEBVIEW_WAIT:-60}"
        # How long each launch's page took to its first frame, in launch order:
        # the first with the page's caches empty, the rest after it (the
        # reactor from Cache Storage where WebKit has it, session_host.js).
        for story in "${stories[@]}"; do
            grep -h "the app's first frame" "$out/ios-webview-$story.log" 2>/dev/null | sed "s/^/$story: /"
        done | tee "$out/ios-webview-starts.txt"
    fi
    hosted_sim_end
fi

if [ -n "$mac_side" ]; then
    wait "$mac_side" || failures=$((failures + 1))
    mac_side=""
    echo "== the Mac's stories"
    cat "$work/macos.log"
elif has macos; then
    # The Mac: this Mac's own screen, the app's window pictured alone.
    ditto -x -k "$macos_zip" "$work/mac" || exit 1
    app="$(ls -d "$work/mac/"*.app | head -1)"
    binary="$app/Contents/MacOS/$(defaults read "$app/Contents/Info" CFBundleExecutable)"
    mkdir -p "$work/home"
    cat > "$work/window.js" <<'EOF'
    ObjC.import('CoreGraphics');
    function run(argv) {
      const pid = Number(argv[0]);
      const list = ObjC.castRefToObject($.CGWindowListCopyWindowInfo(
        $.kCGWindowListOptionOnScreenOnly | $.kCGWindowListExcludeDesktopElements, 0));
      let number = '', area = 0;
      for (let i = 0; i < list.count; i++) {
        const w = list.objectAtIndex(i);
        if (ObjC.unwrap(w.objectForKey('kCGWindowOwnerPID')) !== pid) continue;
        if (ObjC.unwrap(w.objectForKey('kCGWindowLayer')) !== 0) continue;
        const b = w.objectForKey('kCGWindowBounds');
        const a = ObjC.unwrap(b.objectForKey('Width')) * ObjC.unwrap(b.objectForKey('Height'));
        if (a > area) { area = a; number = String(ObjC.unwrap(w.objectForKey('kCGWindowNumber'))); }
      }
      return number;
    }
EOF
    # No "quit unexpectedly" dialog over the next story after a crash.
    defaults write com.apple.CrashReporter DialogType -string none
    mac_shot() {
        local number
        number="$(osascript -l JavaScript "$work/window.js" "$pid" 2>/dev/null)"
        [ -n "$number" ] && screencapture -x -o -l "$number" "$1"
    }
    for story in "${stories[@]}"; do
        ISO_MAP_TILES=none ISO_STORYBOOK_STORY="$story" CFFIXED_USER_HOME="$work/home" "$binary" -AppleInterfaceStyle Light \
            -NSRequiresAquaSystemAppearance YES -AppleShowScrollBars WhenScrolling -ApplePersistenceIgnoreState YES \
            >"$work/mac-$story.log" 2>&1 &
        pid=$!
        sleep 2
        # Frontmost, as the Dock opens an app.
        open "$app"
        for _ in $(seq 1 30); do
            [ -n "$(osascript -l JavaScript "$work/window.js" "$pid" 2>/dev/null)" ] && break
            sleep 1
        done
        sleep 3
        if steady mac_shot "$out/macos-$story.png" && drawn "$out/macos-$story.png"; then
            echo "hosted_apple_test: macos $story"
        else
            echo "hosted_apple_test: macos $story: nothing drawn" >&2
            tail -5 "$work/mac-$story.log" >&2
            failures=$((failures + 1))
        fi
        kill "$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
        pid=""
    done
fi
count=${webview_count:-0}
has ios && count=$((count + phone_count))
has macos && count=$((count + ${#stories[@]}))
echo "hosted_apple_test: $count pictures, $failures failed"
[ $failures -eq 0 ]
