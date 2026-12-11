// swift_ffi's WASI shim: stdio descriptors are terminals to the guest's
// stdio, and its writes reach the console a line at a time.

import { wasiShim } from "./swift_ffi_runtime.js";

let failures = 0;
function check(condition, what) {
  console.log(`${condition ? "ok" : "FAIL"} ${what}`);
  if (!condition) failures += 1;
}

const memory = new WebAssembly.Memory({ initial: 1 });
const view = () => new DataView(memory.buffer);
const shim = wasiShim(() => memory);

// fd_fdstat_get: filetype at 0, rights base at 8.
const stat = 64;
const CHARACTER_DEVICE = 2;
const SEEK_OR_TELL = (1n << 2n) | (1n << 5n); // __WASI_RIGHTS_FD_SEEK, __WASI_RIGHTS_FD_TELL
for (const fd of [0, 1, 2]) {
  check(shim.fd_fdstat_get(fd, stat) === 0, `fd ${fd}: fd_fdstat_get succeeds`);
  check(view().getUint8(stat) === CHARACTER_DEVICE, `fd ${fd} is a character device`);
  check((view().getBigUint64(stat + 8, true) & SEEK_OR_TELL) === 0n, `fd ${fd} can't seek or tell (a terminal)`);
}
shim.fd_fdstat_get(3, stat);
check(view().getUint8(stat) !== CHARACTER_DEVICE, "fd 3 isn't a character device");

// fd_write: each line to the console as it ends, a partial line held.
const logged = [];
const original = console.log;
console.log = (...args) => logged.push(args.join(" "));
function write(text) {
  const bytes = new TextEncoder().encode(text);
  new Uint8Array(memory.buffer).set(bytes, 1024);
  view().setUint32(256, 1024, true); // iovec: pointer
  view().setUint32(260, bytes.length, true); // length
  return shim.fd_write(1, 256, 1, 512);
}
write("first\n");
write("second, ");
write("third\n");
console.log = original;
check(logged.length === 2, `two lines logged (${JSON.stringify(logged)})`);
check(logged[0] === "[wasm] first", "the first line as it ended");
check(logged[1] === "[wasm] second, third", "the second once its line ended");

if (failures > 0) {
  console.log(`${failures} failed`);
  process.exit(1);
}
console.log("all passed");
