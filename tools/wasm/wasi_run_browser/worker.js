// wasi_run_browser's worker: a single-threaded WASI command module
// (wasm32-unknown-wasip1) run to its end, as //tools/wasm/wasi_run runs one
// under WasmKit, but by the browser's own engine. run.json, beside this file,
// says what to run: { "module": <its file, also argv[0]>, "args": [...],
// "env": {...} }. (A threaded one, wasm32-unknown-wasip1-threads, index.html
// runs on swift_ffi_runtime.js's Web Worker threads.)
//
// The files are the web's (runtime/file_system.js, apps' own): HOME laid out
// as an iOS container, /tmp in memory, the whole tree preopened as fd 3.
// stdout and stderr go to the page as they are written, and the exit code
// once `_start` returns (0), the guest calls proc_exit, or it traps (1, as
// wasi_run). A worker, so a long `_start` holds no page up; the rest of
// WASI is command.js's.

import { openAppFiles } from "./file_system.js";
import { Exit, commandBuiltins, commandImports } from "./command.js";

const send = (fd, text) => postMessage({ kind: "output", fd, text });

async function main() {
  const run = await (await fetch("./run.json")).json();
  const files = await openAppFiles(`wasi_run_browser:${run.module}`);
  const bytes = await (await fetch(`./${run.module}`)).arrayBuffer();
  const module = await WebAssembly.compile(bytes);

  let memory = null;
  const builtins = commandBuiltins(run, () => memory, send);
  const wasi = files.wasi(() => memory, builtins, { environment: run.env });
  const instance = await WebAssembly.instantiate(module, commandImports(module, wasi, builtins));
  memory = instance.exports.memory;
  try {
    instance.exports._start();
    return 0;
  } catch (error) {
    if (error instanceof Exit) return error.code;
    send(2, `wasi_run_browser: the module trapped: ${error && error.stack ? error.stack : error}\n`);
    return 1;
  }
}

main().then(
  (code) => postMessage({ kind: "exit", code }),
  (error) => {
    send(2, `wasi_run_browser: ${error && error.message ? error.message : error}\n`);
    postMessage({ kind: "exit", code: 1 });
  },
);
