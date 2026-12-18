// wasi_run_browser's WASI calls that the web's files (runtime/file_system.js)
// don't answer: the arguments, the standard streams, clocks, randomness,
// sleeps and the exit. worker.js runs a single-threaded command with them in
// its worker; index.html answers a threaded command's calls with them on the
// page (its threads, the command's `_start` among them, are workers of
// swift_ffi_runtime.js's `wasiThreads`, which answer the clocks, randomness,
// sleeps and exit themselves).

const encoder = new TextEncoder();
const decoder = new TextDecoder();
export const SUCCESS = 0;
const EBADF = 8;
const EINVAL = 28;
export const ENOTSUP = 58;

/** proc_exit's, thrown to end `_start`. */
export class Exit {
  constructor(code) { this.code = code; }
}

/** The calls, over the memory `getMemory()` gives, for run.json's `run`;
 * `send(fd, text)` takes what the guest writes to stdout and stderr. */
export function commandBuiltins(run, getMemory, send) {
  const view = () => new DataView(getMemory().buffer);
  const heap = () => new Uint8Array(getMemory().buffer);
  const argv = [run.module, ...run.args].map((argument) => encoder.encode(argument + "\0"));
  const now = (id) => id === 0
    ? BigInt(Math.round((performance.timeOrigin + performance.now()) * 1e6))
    : BigInt(Math.round(performance.now() * 1e6));
  return {
    args_sizes_get(count, size) {
      view().setUint32(count, argv.length, true);
      view().setUint32(size, argv.reduce((total, argument) => total + argument.length, 0), true);
      return SUCCESS;
    },
    args_get(pointers, buffer) {
      for (const [i, argument] of argv.entries()) {
        view().setUint32(pointers + i * 4, buffer, true);
        heap().set(argument, buffer);
        buffer += argument.length;
      }
      return SUCCESS;
    },
    fd_write(fd, iovs, count, written) {
      if (fd !== 1 && fd !== 2) return EBADF;
      let total = 0;
      let text = "";
      for (let i = 0; i < count; i++) {
        const pointer = view().getUint32(iovs + i * 8, true);
        const length = view().getUint32(iovs + i * 8 + 4, true);
        // A copy: a shared memory's bytes can't be decoded in place.
        text += decoder.decode(heap().slice(pointer, pointer + length), { stream: true });
        total += length;
      }
      if (text) send(fd, text);
      view().setUint32(written, total, true);
      return SUCCESS;
    },
    // No standard input: at its end at once.
    fd_read(fd, _iovs, _count, read) {
      if (fd !== 0) return EBADF;
      view().setUint32(read, 0, true);
      return SUCCESS;
    },
    fd_fdstat_get(fd, stat) {
      if (fd > 2) return EBADF;
      heap().fill(0, stat, stat + 24);
      view().setUint8(stat, 2); // a character device
      view().setBigUint64(stat + 8, 0xffffffffn, true);
      view().setBigUint64(stat + 16, 0xffffffffn, true);
      return SUCCESS;
    },
    fd_close: (fd) => (fd <= 2 ? SUCCESS : EBADF),
    fd_prestat_get: () => EBADF,
    clock_res_get(_id, resolution) {
      view().setBigUint64(resolution, 1000n, true);
      return SUCCESS;
    },
    clock_time_get(id, _precision, time) {
      if (id > 3) return EINVAL;
      view().setBigUint64(time, now(id), true);
      return SUCCESS;
    },
    random_get(pointer, length) {
      const random = new Uint8Array(Math.min(length, 65536));
      for (let offset = 0; offset < length; offset += 65536) {
        const chunk = random.subarray(0, Math.min(65536, length - offset));
        crypto.getRandomValues(chunk);
        heap().set(chunk, pointer + offset);
      }
      return SUCCESS;
    },
    // Clocks wait until the earliest of them is due; a stream is ready at
    // once (writes never block; standard input is at its end). By the
    // clock: Atomics.wait needs a page served cross-origin isolated.
    poll_oneoff(subscriptions, events, count, ready) {
      if (count === 0) return EINVAL;
      const v = view();
      let deadline = null;
      for (let i = 0; i < count; i++) {
        const at = subscriptions + i * 48;
        if (v.getUint8(at + 8) !== 0) { deadline = 0n; continue; }
        const id = v.getUint32(at + 16, true);
        const timeout = v.getBigUint64(at + 24, true);
        const absolute = (v.getUint16(at + 40, true) & 1) !== 0;
        const due = absolute ? timeout : now(id) + timeout;
        const wait = due - now(id);
        if (deadline === null || wait < deadline) deadline = wait;
      }
      const until = performance.now() + Math.max(0, Number(deadline)) / 1e6;
      while (performance.now() < until) { /* waiting */ }
      let written = 0;
      for (let i = 0; i < count; i++) {
        const at = subscriptions + i * 48;
        const type = view().getUint8(at + 8);
        if (type === 0) {
          const id = view().getUint32(at + 16, true);
          const timeout = view().getBigUint64(at + 24, true);
          const absolute = (view().getUint16(at + 40, true) & 1) !== 0;
          if (absolute && now(id) < timeout) continue;
        }
        const event = events + written * 32;
        heap().fill(0, event, event + 32);
        view().setBigUint64(event, view().getBigUint64(at, true), true);
        view().setUint8(event + 10, type);
        written++;
      }
      view().setUint32(ready, written, true);
      return SUCCESS;
    },
    sched_yield: () => SUCCESS,
    proc_exit(code) {
      throw new Exit(code);
    },
    proc_raise: () => ENOTSUP,
  };
}

/** The module's WASI imports: the files' calls, then the built-ins, any
 * other not supported (rather than a link error). Fails on an import from
 * a module a WASI command runner doesn't give. */
export function commandImports(module, wasi, builtins, allowed = []) {
  const imports = { wasi_snapshot_preview1: {} };
  for (const { module: from, name, kind } of WebAssembly.Module.imports(module)) {
    if (kind !== "function" || allowed.includes(from)) continue;
    if (from !== "wasi_snapshot_preview1") {
      throw new Error(`the module imports ${from}.${name}, which a WASI command runner doesn't give`);
    }
    imports[from][name] = wasi[name] || builtins[name] || (() => ENOTSUP);
  }
  return imports;
}
