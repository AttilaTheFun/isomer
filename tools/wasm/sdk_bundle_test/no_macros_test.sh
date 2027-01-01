#!/bin/bash
# The bundle's SwiftUI names no macro plugin: a compiler that can't run one
# would fail on the first @State.
set -euo pipefail
core=$(find -L "$1" -path '*IsomerSwiftUICore.swiftmodule*' -type f | head -1)
[ -n "$core" ] || { echo "no IsomerSwiftUICore in the bundle"; exit 1; }
if grep -aq IsomerSwiftUIMacros "$core"; then echo "SwiftUI declares its macros"; exit 1; fi
