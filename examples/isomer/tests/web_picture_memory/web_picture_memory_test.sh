#!/bin/bash
# What a page keeps of an app's pictures, in headless Chrome (index.html), by
# each of the web's renderers. Anything wrong is an error on the console,
# which fails.
#   web_picture_memory_test.sh <browser_check> <site> <chrome or "">
set -euo pipefail
chrome="${3:-${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}}"
out="${TEST_UNDECLARED_OUTPUTS_DIR:-$(mktemp -d)}"
# (WebGPU on Chrome's own software adapter.)
"$1" --site "$2" --chrome "$chrome" --width 400 --height 300 --until "window.checked" --timeout 60 --settle 0 \
    --flag=--enable-unsafe-webgpu --flag=--use-webgpu-adapter=swiftshader \
    --flag=--enable-features=Vulkan --flag=--use-angle=swiftshader --flag=--use-vulkan=swiftshader \
    --page "index.html?renderer=dom=$out/dom.png" --page "index.html?renderer=webGPU=$out/webgpu.png"
