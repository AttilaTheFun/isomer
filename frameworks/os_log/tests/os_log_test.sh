#!/bin/bash
# Runs OSLogCheck.swift (built for wasm) under WasmKit and compares what the
# Logger wrote with what Apple's formats give.
set -euo pipefail
output="$("$1" "$2" 2>&1)"
echo "$output"
expected='[dev.isomer.check:oslog] info: count 42 hex 0xff ratio 0.50
[dev.isomer.check:oslog] error: name   app flag YES type Int
[dev.isomer.check:oslog] error: plain missing("key") concrete missing("x") described described none (null)
[dev.isomer.check:os] notice: from import os
[dev.isomer.check:os] info: os_log 3 of 4
[dev.isomer.check:os] error: plain literal
[dev.isomer.check:os] debug: interpolated 5
[dev.isomer.check:os] notice: lock 7 enabled false
ok'
[ "$output" = "$expected" ] || { echo "FAIL: expected:"; echo "$expected"; exit 1; }
