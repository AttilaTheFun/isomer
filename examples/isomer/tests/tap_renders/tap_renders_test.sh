#!/bin/bash
# What a real click renders, in headless Chrome (tap_renders.html). Anything
# wrong is an error on the console, which fails.
#   tap_renders_test.sh <browser_check> <chrome or ""> <page> <app> <module>...
set -euo pipefail
check="$1" chrome="${2:-${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}}"
site="$(mktemp -d)"
trap 'rm -rf "$site"' EXIT
mkdir "$site/runtime"
cp -L "$3" "$4" "$site/"
shift 4
cp -L "$@" "$site/runtime/"
"$check" --site "$site" --chrome "$chrome" --width 800 --height 800 --until "window.checked" --timeout 60 --settle 0 --input \
    --page "tap_renders.html=${TEST_UNDECLARED_OUTPUTS_DIR:-$site}/taps.png"
