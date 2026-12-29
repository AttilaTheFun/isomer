# The iPhone simulator of a job on GitHub's own `xcode-27` Mac runner,
# sourced by tools/ci/hosted_apple_test.sh and hosted_headful_test.sh.
#
# GitHub's xcode-27-arm64 image 20261112.0361.1 (actions/runner-images#15334,
# #14946) has simdiskimaged mount an iOS runtime twice and then unmount it
# while a simulator runs from it: SimLaunchHost crashes, every booted
# simulator goes down, and CoreSimulatorService answers every later simctl
# with "Connection interrupted" for the rest of the job. 20261104.0337.1 did
# not. So a job here waits for the runtimes to be mounted before it makes
# its simulator, and, when the simulator goes down under it, starts
# CoreSimulator again and boots it again (a new one if its runtime is gone),
# prepared as before, so the caller can try again what failed.
#
#   hosted_sim_start <name> <prepare function>   sets udid: made, booted, prepared
#   hosted_sim_healthy                           the simulator answers
#   hosted_sim_recover [<out>]                   back up (udid may change); the
#                                                crash reports kept in <out>
#   hosted_sim_end                               done with it: shut down and deleted
#
# HOSTED_SIM_KEPT=<file>: one simulator for all of a job's steps, its udid in
# <file>. The first step that starts one makes it, and hosted_sim_end leaves it
# booted for the next. Nothing of a step's reaches the next one: the apps come
# off with their data and settings, and the keychain, status bar, appearance,
# text size, contrast and clipboard go back (hosted_sim_clean), both when a
# step ends and when the next takes over (a step killed for its time never gets
# to its end). A simulator that can't be cleaned isn't used again. What stays
# is a picture added to its photo library (simctl can't take one out), and
# iOS's own caches and logs: a step that adds pictures needs a simulator of its
# own. Kept, because a new one's first minutes are its slowest (iOS sets up its
# wallpapers, widgets and databases, and answers launches late), and slow
# whatever runs beside it; erasing it takes as long as a new one.
#
# <prepare function> is called with the simulator booted, its udid in $udid
# (its appearance, status bar, apps installed); it returns non-zero if it
# could not.

hosted_sim_name=""
hosted_sim_prepare=""
hosted_sim_recoveries=0

# Every runtime simdiskimaged is mounting, mounted (at most two minutes):
# `simctl runtime list` also starts CoreSimulator.
hosted_sim_settle() {
    local waited=0 pending
    command -v jq > /dev/null || { xcrun simctl runtime list > /dev/null 2>&1; return 0; }
    while :; do
        pending="$(xcrun simctl runtime list -j 2> /dev/null | jq -r '
            [.[] | select((.state // "Ready") != "Ready" and ((.state // "") | test("^Unusable") | not))] | length' 2> /dev/null)"
        [ "$pending" = 0 ] && return 0
        [ "$waited" -lt 120 ] || { echo "hosted_simulator: runtimes still not ready after 120 s" >&2; return 0; }
        sleep 2
        waited=$((waited + 2))
    done
}

# The newest iOS runtime simctl has.
hosted_sim_runtime() {
    xcrun simctl list runtimes iOS available |
        sed -n 's/^iOS .* - \(com\.apple\.CoreSimulator\.SimRuntime\.iOS-[0-9-]*\)$/\1/p' | tail -1
}

hosted_sim_boot() {
    xcrun simctl boot "$udid" > /dev/null 2>&1
    xcrun simctl bootstatus "$udid" -b > /dev/null 2>&1 && hosted_sim_healthy
}

# The apps put on the simulator, by bundle id.
hosted_sim_apps() {
    xcrun simctl listapps "$udid" 2> /dev/null | awk '
        /^ *ApplicationType = / { user = /User/ }
        /^ *CFBundleIdentifier = / && user { gsub(/.*= "?|"?;.*/, ""); print; user = 0 }'
}

# As a new one: none of our apps or their data, nothing in the keychain or on
# the clipboard, the status bar, appearance, text size and contrast its own.
# Non-zero if an app wouldn't come off.
hosted_sim_clean() {
    local app
    for app in $(hosted_sim_apps); do
        xcrun simctl terminate "$udid" "$app" > /dev/null 2>&1
        xcrun simctl uninstall "$udid" "$app" > /dev/null 2>&1
        # Its settings written from outside it (simctl spawn … defaults write)
        # are the simulator's, and stay when the app goes.
        xcrun simctl spawn "$udid" defaults delete "$app" > /dev/null 2>&1
    done
    xcrun simctl keychain "$udid" reset > /dev/null 2>&1
    xcrun simctl pbcopy "$udid" < /dev/null > /dev/null 2>&1
    xcrun simctl status_bar "$udid" clear > /dev/null 2>&1
    xcrun simctl ui "$udid" appearance light > /dev/null 2>&1
    xcrun simctl ui "$udid" content_size large > /dev/null 2>&1   # an iPhone's own
    xcrun simctl ui "$udid" increase_contrast disabled > /dev/null 2>&1
    [ -z "$(hosted_sim_apps)" ]
}

hosted_sim_create() {
    local runtime
    if [ -n "${HOSTED_SIM_KEPT:-}" ] && [ -s "$HOSTED_SIM_KEPT" ]; then
        udid="$(cat "$HOSTED_SIM_KEPT")"
        rm -f "$HOSTED_SIM_KEPT"   # not again, should it not do
        if hosted_sim_healthy && hosted_sim_clean && "$hosted_sim_prepare"; then
            echo "hosted_simulator: the job's simulator, $udid" >&2
            printf '%s\n' "$udid" > "$HOSTED_SIM_KEPT"
            return 0
        fi
        echo "hosted_simulator: the job's simulator, $udid, is down or can't be cleaned; a new one" >&2
        xcrun simctl shutdown "$udid" > /dev/null 2>&1
        xcrun simctl delete "$udid" > /dev/null 2>&1
        udid=""
    fi
    runtime="$(hosted_sim_runtime)"
    [ -n "$runtime" ] || { echo "hosted_simulator: no iOS runtime on this Mac" >&2; return 1; }
    udid="$(xcrun simctl create "$hosted_sim_name" "${HOSTED_IOS_DEVICE:-iPhone 17}" "$runtime")" || return 1
    hosted_sim_boot && "$hosted_sim_prepare" || return 1
    [ -z "${HOSTED_SIM_KEPT:-}" ] || printf '%s\n' "$udid" > "$HOSTED_SIM_KEPT"
}

# Kept for the job's next step if it is the job's, up and clean.
hosted_sim_end() {
    [ -n "$udid" ] || return 0
    if ! { [ -n "${HOSTED_SIM_KEPT:-}" ] && [ "$(cat "$HOSTED_SIM_KEPT" 2> /dev/null)" = "$udid" ] &&
           hosted_sim_healthy && hosted_sim_clean; }; then
        xcrun simctl shutdown "$udid" > /dev/null 2>&1
        xcrun simctl delete "$udid" > /dev/null 2>&1
    fi
    udid=""
}

hosted_sim_start() {
    hosted_sim_name="$1"
    hosted_sim_prepare="$2"
    hosted_sim_settle
    hosted_sim_create && return 0
    # Said, and tried once more on a new simulator: a boot that failed in a
    # fresh macOS VM left the caller's tests to end without a word.
    echo "hosted_simulator: $hosted_sim_name didn't boot (${udid:-not made}); trying a new one" >&2
    if [ -n "$udid" ]; then
        xcrun simctl shutdown "$udid" > /dev/null 2>&1
        xcrun simctl delete "$udid" > /dev/null 2>&1
        udid=""
    fi
    hosted_sim_settle
    hosted_sim_create && return 0
    echo "hosted_simulator: $hosted_sim_name didn't boot again; simctl says:" >&2
    xcrun simctl list devices 2>&1 | grep -F "$hosted_sim_name" >&2
    return 1
}

# CoreSimulator answering, and the simulator booted.
hosted_sim_healthy() {
    [ -n "$udid" ] && xcrun simctl list devices 2> /dev/null | grep -qF "($udid) (Booted)"
}

hosted_sim_recover() {
    local out="${1:-}"
    hosted_sim_recoveries=$((hosted_sim_recoveries + 1))
    [ "$hosted_sim_recoveries" -le 3 ] || { echo "hosted_simulator: down a fourth time, not recovered" >&2; return 1; }
    echo "hosted_simulator: the simulator went down (actions/runner-images#15334): CoreSimulator started again" >&2
    if [ -n "$out" ]; then
        mkdir -p "$out/simulator-crashes"
        cp ~/Library/Logs/DiagnosticReports/*CoreSimulator* ~/Library/Logs/DiagnosticReports/*SimLaunchHost* \
            ~/Library/Logs/DiagnosticReports/*simdiskimage* "$out/simulator-crashes/" 2> /dev/null
        xcrun simctl runtime list > "$out/simulator-crashes/runtimes-$hosted_sim_recoveries.txt" 2>&1
    fi
    # CoreSimulatorService is this job's (the first simctl started it); launchd
    # starts it again at the next simctl.
    killall -9 com.apple.CoreSimulator.CoreSimulatorService 2> /dev/null
    sleep 2
    hosted_sim_settle
    if [ -n "$udid" ] && xcrun simctl list devices | grep -q "($udid)"; then
        xcrun simctl shutdown "$udid" > /dev/null 2>&1
        if hosted_sim_boot; then
            "$hosted_sim_prepare" && return 0
        fi
        xcrun simctl delete "$udid" > /dev/null 2>&1
    fi
    hosted_sim_create
}
