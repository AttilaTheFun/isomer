// A guest thread's Web Worker: swift_ffi_runtime.js's `wasiThreads` starts
// one for each thread a threaded module (wasm32-unknown-wasip1-threads)
// needs, beside the runtime (`js_swift_wasm_library` stages both).
import { runWasiThreadWorker } from "./swift_ffi_runtime.js";

runWasiThreadWorker();
