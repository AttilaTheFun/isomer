#!/bin/bash
# The keyboard's focus in headless Chrome (keyboard_focus.html). Anything
# wrong is an error on the console, which fails.
#   keyboard_focus_test.sh <browser_check> <chrome or ""> <file>...
set -euo pipefail
check="$1" chrome="${2:-${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}}"
shift 2
site="$(mktemp -d)"
trap 'rm -rf "$site"' EXIT
cp -L "$@" "$site/"
"$check" --site "$site" --chrome "$chrome" --width 800 --height 600 --until "window.checked" --timeout 60 --settle 0 --input \
    --page "keyboard_focus.html=${TEST_UNDECLARED_OUTPUTS_DIR:-$site}/focus.png"
