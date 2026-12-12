#!/bin/bash
# An Android phone on GitHub's own Ubuntu runner (x86_64, with KVM: free for
# a public repository): Waydroid's by default (below), else this emulator;
# on a Nimbus Android runner, its own Waydroid (android-start). It serves
# for the Android Storybook's tests
# (tools/ci/hosted_android_test.sh) and pictures (tools/ci/proof.sh): the
# runner's Android SDK's emulator, an x86_64 Android 15 (the AOSP image)
# shaped as Shireworks' android leases are (1080×2400, 420 dpi), so its
# pictures and theirs compare, its status bar held still by SystemUI's demo mode. It boots, and stays running for the rest
# of the job; its serial is written to <serial file>. (Not printed: a
# caller's `$(…)` would wait for the emulator and adb's server, which keep
# the output open, to end.)
#
#   tools/ci/hosted_android_emulator.sh <emulator log> <serial file> [<system image>]
#
# <system image> is the sdkmanager package to boot (Android 15's AOSP x86_64
# image by default; tools/ci/sdk_smoke's cells boot API 23's and 28's).
set -euo pipefail
# Nothing here reads standard input, and adb mustn't either: on a device
# without adb's shell protocol (Android 6.0, API 23) `adb shell` copies
# stdin to the device until it closes, so one left open hangs the call.
exec < /dev/null
log="${1:?usage: hosted_android_emulator.sh <emulator log> <serial file>}"
serial_file="${2:?usage: hosted_android_emulator.sh <emulator log> <serial file>}"
mkdir -p "$(dirname "$log")"

# On a Nimbus Android runner (Waydroid as the machine itself): the phone
# its image's android-start boots, shaped as above, its output to the log
# (never a pipe: what it starts keeps running). No system image is booted
# there: Waydroid's Android 13 is the one it has.
if [ -z "${3:-}" ] && command -v android-start > /dev/null; then
    # Two fixes to the Android image before it boots, until Nimbus' images
    # carry them (its #436 and #437); each harmless once they do:
    # - Android's cgroups writable in Waydroid's container: mounted
    #   read-only, Android can make no process group, so an isolated process
    #   (WebView's sandboxed renderer) never runs;
    # - the vendor image's manifest without the media.omx HAL it declares
    #   but doesn't ship: mediaserver waits for it forever, so WebView's
    #   first codec query (as it starts) never returns, and a web view never
    #   loads its page's later requests.
    sed -i 's/^lxc.mount.auto = cgroup:ro /lxc.mount.auto = cgroup:rw /' \
        /usr/lib/waydroid/data/configs/config_base /var/lib/waydroid/lxc/waydroid/config 2> /dev/null || true
    overlay=/var/lib/waydroid/overlay/vendor/etc/vintf
    if [ ! -f "$overlay/manifest.xml" ] && command -v debugfs > /dev/null &&
        debugfs -R "cat /etc/vintf/manifest.xml" /usr/share/waydroid-extra/images/vendor.img > "$log.manifest.xml" 2> /dev/null &&
        grep -q '<name>android.hardware.media.omx</name>' "$log.manifest.xml"; then
        # Each <hal> block kept but the one that names media.omx; installed
        # only when that came out and the rest is there.
        awk '/<hal[ >]/ { block = $0; inside = 1; next }
             inside { block = block "\n" $0; if (/<\/hal>/) { inside = 0; if (block !~ /android\.hardware\.media\.omx/) print block }; next }
             { print }' "$log.manifest.xml" > "$log.manifest.fixed.xml"
        if [ -s "$log.manifest.fixed.xml" ] && grep -q '</manifest>' "$log.manifest.fixed.xml" &&
            ! grep -q 'android.hardware.media.omx' "$log.manifest.fixed.xml"; then
            mkdir -p "$overlay" && cp "$log.manifest.fixed.xml" "$overlay/manifest.xml"
        fi
    fi
    android-start 1080x2400 420 > "$log" 2>&1 || { tail -5 "$log" >&2; exit 1; }
    serial="$(adb devices | awk 'NR > 1 && $2 == "device" { print $1; exit }')"
    [ -n "$serial" ] || { echo "hosted_android_emulator.sh: adb sees no device after android-start" >&2; exit 1; }
    echo "$serial" > "$serial_file"
    exit 0
fi
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:?no Android SDK on this runner}}"

# The phone is Waydroid's (tools/ci/hosted_waydroid.sh: Android 13 in a
# container on the runner's kernel, no emulator) unless ISOMER_ANDROID_PHONE
# is `emulator` or a system image is named (sdk_smoke's API 23 and 28 cells:
# Waydroid's images are API 30 and 33 alone).
if [ -z "${3:-}" ] && [ "${ISOMER_ANDROID_PHONE:-waydroid}" = waydroid ]; then
    exec "$(dirname "$0")/hosted_waydroid.sh" "$log" "$serial_file"
fi

# KVM for the runner's user.
echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' |
    sudo tee /etc/udev/rules.d/99-kvm.rules > /dev/null
sudo udevadm control --reload-rules
sudo udevadm trigger --name-match=kvm

# `yes` ends by SIGPIPE when sdkmanager stops reading, which pipefail
# would take for a failure.
image="${3:-system-images;android-35;default;x86_64}"
{ yes || true; } | "$sdk/cmdline-tools/latest/bin/sdkmanager" --install emulator platform-tools "$image" > /dev/null
# The AVD where both avdmanager and the emulator look (the runner's own
# defaults differ).
export ANDROID_AVD_HOME="$HOME/.android/avd"
mkdir -p "$ANDROID_AVD_HOME"
echo no | "$sdk/cmdline-tools/latest/bin/avdmanager" create avd --force -n isomer -k "$image" > /dev/null
config="$ANDROID_AVD_HOME/isomer.avd/config.ini"
sed -i -E '/^(hw\.lcd\.(width|height|density)|hw\.keyboard|hw\.mainKeys) *=/d' "$config"
printf '%s\n' hw.lcd.width=1080 hw.lcd.height=2400 hw.lcd.density=420 hw.keyboard=yes hw.mainKeys=no >> "$config"

adb="$sdk/platform-tools/adb"
# Its own session, so it outlives this script (the job's end ends it).
setsid nohup "$sdk/emulator/emulator" -avd isomer -no-window -no-audio -no-snapshot -no-boot-anim -gpu swiftshader_indirect \
    > "$log" 2>&1 < /dev/null &
"$adb" wait-for-device
booted=""
for _ in $(seq 1 300); do
    [ "$("$adb" shell getprop sys.boot_completed 2> /dev/null | tr -d '\r')" = 1 ] && { booted=1; break; }
    sleep 2
done
[ -n "$booted" ] || { echo "hosted_android_emulator.sh: the emulator didn't boot (its log: $log)"; exit 1; }

# The status bar held still (~/Developer/AGENTS.md's sequence), once
# SystemUI runs and has settled (boot_completed comes well before it takes
# demo commands), three times a few seconds apart.
for _ in $(seq 1 60); do
    [ -n "$("$adb" shell pidof com.android.systemui 2> /dev/null | tr -d '\r')" ] && break
    sleep 2
done
sleep 20
# Gesture navigation, as Shireworks' phones have (the AOSP image comes up
# with the three-button bar).
"$adb" shell cmd overlay enable com.android.internal.systemui.navbar.gestural > /dev/null 2>&1 || true
"$adb" shell settings put global sysui_demo_allowed 1
demo() { "$adb" shell am broadcast -a com.android.systemui.demo -e command "$@" > /dev/null; }
for _ in 1 2 3; do
    demo exit
    demo enter
    demo clock -e hhmm 0941
    demo battery -e level 100 -e plugged false
    demo network -e wifi show -e level 4 -e fully true
    demo network -e mobile hide
    demo network -e nosim hide
    demo notifications -e visible false
    sleep 5
done

"$adb" devices | awk 'NR > 1 && $2 == "device" { print $1; exit }' > "$serial_file"
[ -s "$serial_file" ] || { echo "hosted_android_emulator.sh: no device" >&2; exit 1; }
