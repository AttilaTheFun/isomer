#!/bin/bash
# threads_page.html in headless Chrome, its site served cross-origin
# isolated (a threaded reactor runs) or not (load() refuses it, saying why).
#   threads_page_test.sh <browser_check> <site> <chrome or ""> isolated|not-isolated
set -euo pipefail
check="$1" site="$2"
chrome="${3:-${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}}"
isolation=()
[ "$4" = isolated ] && isolation=(--cross-origin-isolated)
"$check" --site "$site" --chrome "$chrome" ${isolation[@]+"${isolation[@]}"} \
    --until "window.__threadsTest !== undefined" --settle 0 --timeout 90 --page "threads_page.html="
