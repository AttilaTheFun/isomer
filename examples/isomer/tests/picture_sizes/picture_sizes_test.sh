#!/bin/bash
# The web's pictures in headless Chrome, as large as SwiftUI's are
# (picture_sizes.html). A wrong one is an error on the console, which fails.
#   picture_sizes_test.sh <browser_check> <chrome or ""> <file>...
set -euo pipefail
check="$1" chrome="${2:-${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}}"
shift 2
site="$(mktemp -d)"
trap 'rm -rf "$site"' EXIT
cp -L "$@" "$site/"
# Half red and half blue, 40 by 20 and 400 by 200.
mkdir "$site/assets"
echo "iVBORw0KGgoAAAANSUhEUgAAACgAAAAUCAIAAABwJOjsAAAAKElEQVR4nGP4z8BANqJA639KtI5aPGrxqMWjFo9aPGrxqMWjFg8xiwFg7R0O36r+MwAAAABJRU5ErkJggg==" | base64 -d > "$site/assets/small.png"
cp "$site/assets/small.png" "$site/assets/other.png"
echo "iVBORw0KGgoAAAANSUhEUgAAAZAAAADICAIAAABJdyC1AAAEmUlEQVR4nO3NwQkAMBDDsOy/dLvEgcEY9Nfelpyj/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif4jRf9xov9I0X+c6D9S9B8n+o8U/ceJ/iNF/3Gi/0jRf5zoP1L0Hyf6jxT9x4n+I0X/caL/SNF/nOg/UvQfJ/qPFP3Hif7j9AHYY1m6rv41fQAAAABJRU5ErkJggg==" | base64 -d > "$site/assets/big.png"
"$check" --site "$site" --chrome "$chrome" --width 1400 --height 900 --until "window.checked" --timeout 60 --settle 0 \
    --page "baselines.html=${TEST_UNDECLARED_OUTPUTS_DIR:-$site}/baselines.png" \
    --page "picture_sizes.html=${TEST_UNDECLARED_OUTPUTS_DIR:-$site}/pictures.png"
