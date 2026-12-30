#!/bin/bash
# Isomer's web site as a visitor meets it: every page of the archive a
# release carries, in headless Chrome, each waited for until its app has
# taken over from the prebuilt screen. A page fails on an error in its
# console, a file or a picture it doesn't get, a link to a page that isn't
# there, and on being wider than the window (browser_check's --strict).
#   site_test.sh <browser_check> <isomer-site.tar.gz> <chrome or ""> <width> <height>
set -euo pipefail
check="$1" archive="$2"
chrome="${3:-${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}}"
site="$(mktemp -d)"
trap 'rm -rf "$site"' EXIT
# In a folder named as on GitHub Pages: a link from the server's root is
# missing here as it is there.
mkdir "$site/isomer"
tar -xzf "$archive" -C "$site/isomer"
pages=()
while IFS= read -r page; do
    folder="$(dirname "$page")"
    # Pictures beside the test's log, to look at when it fails.
    pages+=(--page "isomer${folder#.}/=${TEST_UNDECLARED_OUTPUTS_DIR:-$site}/$(echo "home${folder#.}" | tr / -).png")
done < <(cd "$site/isomer" && find . -name index.html | sort)
[ "${#pages[@]}" -ge 10 ] || { echo "site_test: only $((${#pages[@]} / 2)) pages in $archive" >&2; exit 1; }
ready="document.readyState === 'complete' && document.body.innerText.trim() && !document.querySelector('[data-iso-prebuilt]')"
# An example that draws with Metal, without WebGPU: what shows behind it.
triangle="isomer/examples/triangle/"
"$check" --site "$site" --chrome "$chrome" --width "$4" --height "$5" --flag=--disable-features=WebGPU \
    --until "$ready" --timeout 90 --page "$triangle=$site/blank/home-examples-triangle.png"
# MetalViews draw with WebGPU, on Chrome's own software adapter.
"$check" --site "$site" --chrome "$chrome" --strict --width "$4" --height "$5" --reference "$site/blank" \
    --flag=--enable-unsafe-webgpu --flag=--use-webgpu-adapter=swiftshader \
    --flag=--enable-features=Vulkan --flag=--use-angle=swiftshader --flag=--use-vulkan=swiftshader \
    --until "$ready" --timeout 90 --settle 2 "${pages[@]}" | tee "$site/log"
drawn="$(sed -n 's/^browser_check: home-examples-triangle: \([0-9]*\) pixels differ$/\1/p' "$site/log")"
[ "${drawn:-0}" -gt 5000 ] || { echo "site_test: the triangle wasn't drawn (${drawn:-no} pixels of its own)" >&2; exit 1; }
