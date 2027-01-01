// swift_ffi_runtime — the hand-written JavaScript half of the bridge
// runtime, shared by every generated module (an ES module; its types are in
// swift_ffi_runtime.d.ts beside it). `js_swift_wasm_library` stages this
// file next to the generated bindings, which import from
// "./swift_ffi_runtime.js"; multiple bridges in one directory share the one
// copy. The generated module keeps only the per-Swift-module pieces
// (wrapper classes, marshaling, the wasm import table, `load()`).
//
// Ownership follows the swift-java model: wrapper objects own a +1 handle
// to the Swift instance. Release deterministically with `close()` (or a
// `using` declaration); the FinalizationRegistry backstop releases leaked
// wrappers after they are garbage collected.
//
// It was TypeScript, compiled by tsc, until 0.54: this is what tsc made of
// it (ES2022, class fields defined), kept by hand, so a page runs the same
// code it ran then.

export class Runtime {
  memory;
  exports;

  constructor(exports) {
    this.exports = exports;
    this.memory = exports.memory;
  }

  call(name, ...args) {
    const fn = this.exports[name];
    return fn(...args);
  }

  /** True when the reactor exports `name` (e.g. an interface's register
   * entry point). */
  has(name) {
    return typeof this.exports[name] === "function";
  }
}

export const encoder = new TextEncoder();
export const decoder = new TextDecoder();

export function stageBytes(runtime, bytes) {
  if (bytes.length === 0) {
    return { ptr: 0, len: 0, drop() {} };
  }
  const ptr = runtime.call("swift_ffi_alloc", bytes.length);
  new Uint8Array(runtime.memory.buffer, ptr, bytes.length).set(bytes);
  return { ptr, len: bytes.length, drop: () => runtime.call("swift_ffi_dealloc", ptr) };
}

export function stageString(runtime, value) {
  return stageBytes(runtime, encoder.encode(value));
}

export function takeBytes(runtime, handle) {
  const len = runtime.call("swift_ffi_string_len", handle);
  let result = new Uint8Array(0);
  if (len > 0) {
    const ptr = runtime.call("swift_ffi_alloc", len);
    runtime.call("swift_ffi_string_copy", handle, ptr);
    result = new Uint8Array(runtime.memory.buffer, ptr, len).slice();
    runtime.call("swift_ffi_dealloc", ptr);
  }
  runtime.call("swift_ffi_string_release", handle);
  return result;
}

export function takeString(runtime, handle) {
  return decoder.decode(takeBytes(runtime, handle));
}

/** Releases leaked Swift-owned wrappers after garbage collection. */
export const registry = new FinalizationRegistry((release) => release());

/** A Swift error surfaced across the bridge (message only). */
export class SwiftError extends Error {
}

// In-flight async calls, keyed by call id, awaiting the fixed
// `swift_ffi.async_complete` import (the blob decodes per-call).
export const pendingCalls = new Map();
let callId = 0;

export function nextCallId() {
  callId += 1;
  return callId;
}

/** An ERROR blob carrying `message` (a dispatcher's failure answer). */
export function encodeError(message) {
  const w = new BlobWriter();
  w.header(Tags.error, 0);
  const bytes = encoder.encode(message);
  w.i64(BigInt(bytes.length)).bytes(bytes);
  return w.data();
}

/** Delivers a host implementation's answer to an in-flight async interface
 * call: stages `blob` and calls the guest's fixed `swift_ffi_async_resume`
 * export (the resumed Swift task runs on the next microtask pump). */
export function resumeAsync(runtime, callId, blob) {
  const staged = stageBytes(runtime, blob);
  runtime.call("swift_ffi_async_resume", callId, staged.ptr, staged.len);
  staged.drop();
}

// Consumer implementations passed into Swift are parked here as ordinal
// DISPATCHERS (closures, foreign interface objects, and injected
// dependencies all cross the one `swift_ffi.closure_invoke` channel);
// Swift's proxy releases its entry via `foreign_release` when ARC drops it.
// Every module a page loads shares the one registry, so an entry knows the
// runtime it was made for (`ownedBy`): a host that runs code it doesn't
// trust calls nothing else for it.
export const foreignObjects = new Map();
const foreignOwners = new WeakMap(); // dispatcher -> its Runtime
let foreignId = 0;

export function registerForeign(dispatcher, runtime) {
  foreignId += 1;
  foreignObjects.set(foreignId, dispatcher);
  if (runtime) foreignOwners.set(dispatcher, runtime);
  return foreignId;
}

/** Whether the registry's entry `id` was made for `runtime`. */
export function ownedBy(id, runtime) {
  const dispatcher = foreignObjects.get(id);
  return !!runtime && !!dispatcher && foreignOwners.get(dispatcher) === runtime;
}

const WASI_SUCCESS = 0;
const WASI_EAGAIN = 6;
const WASI_EBADF = 8;
const WASI_ENOSYS = 52;
const WASI_FILETYPE_CHARACTER_DEVICE = 2;

/** `len` random bytes at `ptr` in `memory`, from the platform's CSPRNG.
 * Through a copy: `getRandomValues` takes no view of a shared memory (a
 * threaded reactor's), and caps each call at 65536 bytes. */
export function fillRandom(memory, ptr, len) {
  const random = new Uint8Array(Math.min(len, 65536));
  for (let off = 0; off < len; off += 65536) {
    const chunk = random.subarray(0, Math.min(65536, len - off));
    crypto.getRandomValues(chunk);
    new Uint8Array(memory.buffer, ptr + off, chunk.length).set(chunk);
  }
}

/** The minimal WASI surface a swift_ffi reactor touches (it performs no
 * I/O of its own). Randomness is REAL (`crypto.getRandomValues` — guest
 * crypto bottoms out in `random_get`, so it must never be a toy PRNG),
 * clocks are real (Foundation's `__CFDateInitialize` traps on a failing
 * clock), and guest stdout/stderr reach the console. `overrides` merges over
 * the built-ins, so a host can extend or replace any call without forking;
 * given as a function, it gets the memory accessor (for calls that read or
 * write guest memory, possibly during `_initialize`) and the built-ins, so
 * an override can hand back what it doesn't own (a file system's `fd_write`
 * passes stdout and stderr on). */
export function wasiShim(getMemory, overridesOrFactory = {}) {
  const view = () => new DataView(getMemory().buffer);
  // Guest stdout/stderr, buffered to newlines per fd.
  const lineBuffers = new Map();
  const textDecoder = new TextDecoder();
  const emit = (fd, chunk) => {
    let buffered = (lineBuffers.get(fd) ?? "") + chunk;
    let newline = buffered.lastIndexOf("\n");
    if (newline >= 0) {
      const lines = buffered.slice(0, newline);
      (fd === 2 ? console.error : console.log)("[wasm] " + lines);
      buffered = buffered.slice(newline + 1);
    }
    lineBuffers.set(fd, buffered);
  };
  const builtins = {
    args_sizes_get: (argc, argvBufSize) => {
      view().setUint32(argc, 0, true);
      view().setUint32(argvBufSize, 0, true);
      return WASI_SUCCESS;
    },
    args_get: () => WASI_SUCCESS,
    environ_sizes_get: (count, bufSize) => {
      view().setUint32(count, 0, true);
      view().setUint32(bufSize, 0, true);
      return WASI_SUCCESS;
    },
    environ_get: () => WASI_SUCCESS,
    fd_fdstat_get: (fd, stat) => {
      for (let i = 0; i < 24; i++) view().setUint8(stat + i, 0);
      // stdin, stdout and stderr are character devices that can't seek: a
      // terminal, to the guest's stdio, which then line-buffers stdout. As
      // an unknown file it buffered whole blocks after its first line, so a
      // guest's prints after the first reached the console late or never.
      if (fd <= 2) view().setUint8(stat, WASI_FILETYPE_CHARACTER_DEVICE);
      return WASI_SUCCESS;
    },
    fd_prestat_get: () => WASI_EBADF,
    fd_prestat_dir_name: () => WASI_EBADF,
    fd_close: () => WASI_SUCCESS,
    fd_read: (_fd, _iovs, _n, nread) => {
      view().setUint32(nread, 0, true);
      return WASI_SUCCESS;
    },
    fd_seek: (_fd, _offset, _whence, newOffset) => {
      view().setUint32(newOffset, 0, true);
      return WASI_SUCCESS;
    },
    fd_write: (fd, iovs, n, nwritten) => {
      let written = 0;
      let text = "";
      for (let i = 0; i < n; i++) {
        const ptr = view().getUint32(iovs + i * 8, true);
        const len = view().getUint32(iovs + i * 8 + 4, true);
        written += len;
        if (fd === 1 || fd === 2) {
          // A copy: a shared memory's (a threaded reactor's) bytes can't
          // be decoded in place.
          text += textDecoder.decode(new Uint8Array(getMemory().buffer, ptr, len).slice());
        }
      }
      if (text) emit(fd, text);
      view().setUint32(nwritten, written, true);
      return WASI_SUCCESS;
    },
    // Foundation treats a failing clock as fatal (__CFDateInitialize traps
    // during _initialize), so wall/monotonic clocks are real. `performance`
    // keeps monotonic-ish semantics; clock ids can be told apart when
    // something needs them.
    clock_res_get: (_id, out) => {
      view().setBigUint64(out, 1000000n, true); // 1ms
      return WASI_SUCCESS;
    },
    // REALTIME (0) is the epoch's (Foundation's Date); the others
    // (MONOTONIC, 1, and the CPU-time clocks) are performance.now()'s,
    // from the page's start: the clock requestAnimationFrame's timestamps
    // are on, so ProcessInfo.systemUptime and CACurrentMediaTime agree with
    // a display link's targetTimestamp.
    clock_time_get: (id, _precision, out) => {
      const ms = id === 0 ? performance.timeOrigin + performance.now() : performance.now();
      view().setBigUint64(out, BigInt(Math.round(ms * 1e6)), true);
      return WASI_SUCCESS;
    },
    path_open: () => WASI_EBADF,
    proc_exit: (code) => {
      throw new Error(`proc_exit(${code})`);
    },
    random_get: (ptr, len) => {
      // The ONLY randomness a wasip1 guest gets: Swift's
      // SystemRandomNumberGenerator and swift-crypto key generation bottom
      // out here, so it must be the platform CSPRNG. No fallback — a missing
      // crypto object should fail loudly, never degrade to Math.random().
      fillRandom(getMemory(), ptr, len);
      return WASI_SUCCESS;
    },
  };
  const overrides = typeof overridesOrFactory === "function"
    ? overridesOrFactory(getMemory, builtins)
    : overridesOrFactory;
  const known = { ...builtins, ...overrides };
  return new Proxy(known, {
    get: (target, name) => target[name] ?? (() => WASI_ENOSYS),
  });
}

// --- The erased wire encoding ("blob", see bridge_ffi.h) --------------------

export const Tags = {
  void: 0,
  int: 1,
  int32: 2,
  double: 3,
  bool: 4,
  string: 5,
  bytes: 6,
  struct: 7,
  list: 8,
  handle: 9,
  error: 10,
  foreign: 11,
};

export class BlobWriter {
  /** What is written so far is the first `used` bytes; the rest is room. */
  room = new Uint8Array(64);
  view = new DataView(this.room.buffer);
  used = 0;

  i32(value) {
    const at = this.take(4);
    this.view.setInt32(at, value, true);
    return this;
  }

  i64(value) {
    const at = this.take(8);
    this.view.setBigInt64(at, value, true);
    return this;
  }

  f64(value) {
    const at = this.take(8);
    this.view.setFloat64(at, value, true);
    return this;
  }

  bytes(value) {
    this.push(value);
    return this;
  }

  header(tag, aux) {
    return this.i32(tag).i32(aux);
  }

  /** A STRUCT/HANDLE/FOREIGN header: types are identified on the wire by
   * NAME (aux is the name's byte length, the name follows). */
  typeHeader(tag, name) {
    const bytes = encoder.encode(name);
    return this.i32(tag).i32(bytes.length).bytes(bytes);
  }

  /** Copied at once, so what the caller does to them later changes nothing. */
  push(bytes) {
    const at = this.take(bytes.length);
    this.room.set(bytes, at);
  }

  /** The place of the next `count` bytes, with room for them: at least twice
   * as much as before when there is none, so that many small writes copy
   * what is there seldom. To be asked before `room` or `view` is named, which
   * it may replace. */
  take(count) {
    const at = this.used;
    this.used += count;
    if (this.used > this.room.length) {
      const before = this.room;
      this.room = new Uint8Array(Math.max(this.used, 2 * before.length));
      this.room.set(before.subarray(0, at));
      this.view = new DataView(this.room.buffer);
    }
    return at;
  }

  data() {
    return this.room.slice(0, this.used);
  }
}

export class BlobReader {
  view;
  raw;
  cursor = 0;

  constructor(bytes) {
    this.raw = bytes;
    this.view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  }

  i32() {
    const v = this.view.getInt32(this.cursor, true);
    this.cursor += 4;
    return v;
  }

  i64() {
    const v = this.view.getBigInt64(this.cursor, true);
    this.cursor += 8;
    return v;
  }

  f64() {
    const v = this.view.getFloat64(this.cursor, true);
    this.cursor += 8;
    return v;
  }

  bytes(count) {
    const v = this.raw.slice(this.cursor, this.cursor + count);
    this.cursor += count;
    return v;
  }

  /** True when every byte has been consumed. */
  get done() {
    return this.cursor >= this.raw.byteLength;
  }
}

/** Reads a (tag, aux) header where aux is a type-name byte length, returning
 * the tag and the name (STRUCT/HANDLE/FOREIGN carry names; other tags have
 * aux 0 and an empty name). */
export function readTypeHeader(r) {
  const tag = r.i32();
  const aux = r.i32();
  const name = aux > 0 ? decoder.decode(r.bytes(aux)) : "";
  return { tag, name };
}

/** Reads a HANDLE value (a +1 or borrowed Swift box, per direction),
 * returning its bits. */
export function readHandleBits(r, expected) {
  const { tag, name } = readTypeHeader(r);
  if (tag !== Tags.handle) throw new SwiftError(`expected ${expected} handle, got tag ${tag}`);
  if (name && name !== expected) throw new SwiftError(`expected ${expected}, got ${name}`);
  return Number(r.i64());
}

/** Writes a HANDLE value (an interface instance by Swift box handle). */
export function writeHandle(w, name, bits) {
  w.typeHeader(Tags.handle, name);
  w.i64(BigInt(bits));
}

/** Writes a FOREIGN value (a consumer implementation by foreign-registry id). */
export function writeForeign(w, name, id) {
  w.typeHeader(Tags.foreign, name);
  w.i64(BigInt(id));
}

// A runtime type token (BridgeType in the .d.ts): JavaScript has no
// generics to carry a type, so generic bridge calls take one of these per
// type parameter (e.g. `Types.int`, `Types.result(Types.string)`, or a
// generated `<Struct>Type`).
function scalar(tag, write, read, name) {
  return {
    encode(w, v) {
      w.header(tag, 0);
      write(w, v);
    },
    decode(r) {
      const t = r.i32();
      r.i32();
      if (t !== tag) throw new SwiftError(`expected ${name}, got tag ${t}`);
      return read(r);
    },
  };
}

export const Types = {
  /** Swift `Int` (a 64-bit value; safe up to 2^53). */
  int: scalar(Tags.int, (w, v) => w.i64(BigInt(v)), (r) => Number(r.i64()), "Int"),
  int32: scalar(Tags.int32, (w, v) => w.i64(BigInt(v)), (r) => Number(r.i64()), "Int32"),
  double: scalar(Tags.double, (w, v) => w.f64(v), (r) => r.f64(), "Double"),
  bool: scalar(Tags.bool, (w, v) => w.i64(v ? 1n : 0n), (r) => r.i64() !== 0n, "Bool"),
  string: scalar(
    Tags.string,
    (w, v) => {
      const bytes = encoder.encode(v);
      w.i64(BigInt(bytes.length)).bytes(bytes);
    },
    (r) => decoder.decode(r.bytes(Number(r.i64()))),
    "String",
  ),
  bytes: scalar(
    Tags.bytes,
    (w, v) => w.i64(BigInt(v.length)).bytes(v),
    (r) => r.bytes(Number(r.i64())),
    "[UInt8]",
  ),
  /** Swift `Result<T, Error>` as a value: a LIST of [isError, payload] (the
   * general container encoding — see array/dictionary below). */
  result(inner) {
    return {
      encode(w, v) {
        w.header(Tags.list, 0);
        w.i64(2n);
        Types.bool.encode(w, !v.ok);
        if (v.ok) inner.encode(w, v.value);
        else Types.string.encode(w, v.error.message);
      },
      decode(r) {
        const count = readListHeader(r, "Result");
        if (count !== 2) throw new SwiftError(`expected Result, got list of ${count}`);
        if (Types.bool.decode(r)) return { ok: false, error: new SwiftError(Types.string.decode(r)) };
        return { ok: true, value: inner.decode(r) };
      },
    };
  },
  /** Swift `Array<Element>` as a value: a LIST of the elements. */
  array(element) {
    return {
      encode(w, v) {
        w.header(Tags.list, 0);
        w.i64(BigInt(v.length));
        for (const item of v) element.encode(w, item);
      },
      decode(r) {
        const count = readListHeader(r, "Array");
        const items = [];
        for (let i = 0; i < count; i++) items.push(element.decode(r));
        return items;
      },
    };
  },
  /** Swift `Dictionary<Key, Value>` as a value: a LIST of alternating
   * key/value pairs (unordered). */
  dictionary(key, value) {
    return {
      encode(w, v) {
        w.header(Tags.list, 0);
        w.i64(BigInt(v.size * 2));
        for (const [k, item] of v) {
          key.encode(w, k);
          value.encode(w, item);
        }
      },
      decode(r) {
        const count = readListHeader(r, "Dictionary");
        if (count % 2 !== 0) throw new SwiftError(`expected Dictionary, got list of ${count}`);
        const map = new Map();
        for (let i = 0; i < count; i += 2) map.set(key.decode(r), value.decode(r));
        return map;
      },
    };
  },
};

/** Reads a LIST header, returning the element count. */
function readListHeader(r, expected) {
  const tag = r.i32();
  r.i32();
  if (tag !== Tags.list) throw new SwiftError(`expected ${expected}, got tag ${tag}`);
  return Number(r.i64());
}

export function encodeWith(type, value) {
  const writer = new BlobWriter();
  type.encode(writer, value);
  return writer.data();
}

export function decodeWith(type, bytes) {
  return type.decode(new BlobReader(bytes));
}

/** If the blob is an ERROR blob, its message (the invoke/closure failure
 * channel); null otherwise. */
export function errorMessageOf(bytes) {
  if (bytes.byteLength < 4) return null;
  const r = new BlobReader(bytes);
  const tag = r.i32();
  if (tag !== Tags.error) return null;
  r.i32();
  return decoder.decode(r.bytes(Number(r.i64())));
}

/** Encodes an error message as an ERROR blob (closure failure channel). */
export function encodeErrorBlob(message) {
  const bytes = encoder.encode(message);
  return new BlobWriter().header(Tags.error, 0).i64(BigInt(bytes.length)).bytes(bytes).data();
}

/** A Swift closure (a +1 closure handle) as a JavaScript function: each call
 * encodes the arguments by their type tokens, calls Swift through
 * `swift_ffi_closure_call`, and decodes the result (`result` null for void);
 * a Swift throw surfaces as SwiftError. The FinalizationRegistry releases the
 * handle once the function is collected. */
export function swiftFunction(runtime, handle, params, result) {
  const fn = (...args) => {
    const w = new BlobWriter();
    params.forEach((type, index) => type.encode(w, args[index]));
    const staged = stageBytes(runtime, w.data());
    const box = runtime.call("swift_ffi_closure_call", handle, staged.ptr, staged.len);
    staged.drop();
    const bytes = takeBytes(runtime, box);
    const failure = errorMessageOf(bytes);
    if (failure !== null) throw new SwiftError(failure);
    return result === null ? undefined : decodeWith(result, bytes);
  };
  registry.register(fn, () => runtime.call("swift_ffi_closure_release", handle));
  return fn;
}

// --- wasi-threads in the browser --------------------------------------------
//
// A module built for wasm32-unknown-wasip1-threads imports a shared memory
// (`env.memory`) and `wasi.thread-spawn`. Each guest thread here is a Web
// Worker (swift_ffi_thread.js) with an instance of its own over that one
// memory: wasi-libc's `pthread_create` asks the host for a thread with a
// start argument (the new thread's stack and TLS, which `wasi_thread_start`
// installs in the instance's globals), the host answers a thread id at once,
// and a worker runs `wasi_thread_start(tid, start_arg)`.
//
// - Spawning never waits for an event loop: the workers wait on a queue in a
//   SharedArrayBuffer (`control`, below), so any thread, the page's or a
//   worker's, spawns synchronously; a spawn that finds no worker waiting
//   asks the page for one more (made at once on the page, posted from a
//   worker). A worker whose thread has returned waits for the next.
// - The page's thread never blocks: nothing here calls Atomics.wait on it
//   (the browser refuses it there). Workers block freely: a sleep
//   (poll_oneoff on a clock) is an Atomics.wait in its worker.
// - A worker answers the clocks, randomness, sleeps, yields, thread-spawn
//   and proc_exit itself. Every other import (the rest of WASI, swift_ffi's,
//   a page's own) runs on the page, in the page's import object, as on a
//   native host: with the memory shared, its pointers are the page's too.
//   An import that returns nothing is posted (in order); one that returns a
//   value is waited for, the worker blocked on a channel of its own until
//   the page has answered, so the page must be free to answer (it is,
//   unless it runs something long itself).
// - A trap or proc_exit on any thread ends them all (WASI Threads'
//   semantics): every worker is terminated and `onExit` / `onError` told.
// - A shared memory needs a cross-origin isolated page (COOP same-origin
//   and COEP require-corp or credentialless); without one, the reactor
//   fails at load, saying so, rather than hanging. `canRunThreads()` lets a
//   page choose a single-threaded build instead.

/** Whether this page can run a threaded module: it is cross-origin isolated,
 * so it has SharedArrayBuffer and shared WebAssembly memories. */
export function canRunThreads() {
  return globalThis.crossOriginIsolated === true && typeof SharedArrayBuffer === "function";
}

/** What a module imports, read from its bytes (the type and import sections
 * at its start): `{ memory, functions }`, the memory's import (`module`,
 * `name`, `initial` and `maximum` pages, `shared`) or null, and each function
 * import's `{ module, name, results }` (its result types, null when its
 * signature couldn't be read). `null` when `bytes` end before the import
 * section does (a prefix of the module). */
export function wasmImportsOf(source) {
  const bytes = source instanceof Uint8Array ? source
    : ArrayBuffer.isView(source) ? new Uint8Array(source.buffer, source.byteOffset, source.byteLength)
    : new Uint8Array(source);
  const MORE = {};
  let at = 8;
  const byte = () => {
    if (at >= bytes.length) throw MORE;
    return bytes[at++];
  };
  const unsigned = () => {
    let value = 0;
    let scale = 1;
    for (;;) {
      const b = byte();
      value += (b & 0x7f) * scale;
      if ((b & 0x80) === 0) return value;
      scale *= 128;
    }
  };
  const skipName = () => {
    const length = unsigned();
    if (at + length > bytes.length) throw MORE;
    at += length;
  };
  const name = () => {
    const length = unsigned();
    if (at + length > bytes.length) throw MORE;
    const text = decoder.decode(bytes.slice(at, at + length));
    at += length;
    return text;
  };
  // A value type: one byte, or a reference type's two parts.
  const valueType = () => {
    const type = byte();
    if (type === 0x63 || type === 0x64) unsigned();
    return type;
  };
  const limits = () => {
    const flags = byte();
    const initial = unsigned();
    const maximum = flags & 1 ? unsigned() : undefined;
    return { initial, maximum, shared: (flags & 2) !== 0 };
  };
  try {
    if (bytes.length < 8) return null;
    let types = [];
    while (at < bytes.length) {
      const id = byte();
      const size = unsigned();
      const end = at + size;
      if (id === 0) {
        at = end;
        continue;
      }
      if (id === 1) {
        if (end > bytes.length) return null;
        const count = unsigned();
        for (let i = 0; i < count && types; i++) {
          // Plain function types only; anything else (GC's recursive
          // groups) leaves the signatures unread.
          if (byte() !== 0x60) {
            types = null;
            break;
          }
          for (let n = unsigned(); n > 0; n--) valueType();
          const results = [];
          for (let n = unsigned(); n > 0; n--) results.push(valueType());
          types.push(results);
        }
        at = end;
        continue;
      }
      if (id !== 2) return { memory: null, functions: [] };
      if (end > bytes.length) return null;
      const memory = [];
      const functions = [];
      for (let count = unsigned(); count > 0; count--) {
        const module = name();
        const field = name();
        const kind = byte();
        if (kind === 0) {
          const type = unsigned();
          functions.push({ module, name: field, results: types ? types[type] ?? null : null });
        } else if (kind === 1) {
          valueType();
          limits();
        } else if (kind === 2) {
          memory.push({ module, name: field, ...limits() });
        } else if (kind === 3) {
          valueType();
          byte();
        } else if (kind === 4) {
          byte();
          unsigned();
        } else {
          throw new Error(`an import of an unknown kind (${kind})`);
        }
      }
      return { memory: memory[0] ?? null, functions };
    }
    return null;
  } catch (error) {
    if (error === MORE) return null;
    throw error;
  }
}

/** `wasmImportsOf` for the module at `url`, from as much of it as that needs
 * (its start, streamed; the rest isn't read). */
export async function wasmImportsAt(url, fetchFunction = fetch) {
  const response = await fetchFunction(url);
  if (!response.ok) throw new Error(`${url}: ${response.status}`);
  const reader = response.body.getReader();
  let bytes = new Uint8Array(0);
  for (;;) {
    const { done, value } = await reader.read();
    if (value) {
      const joined = new Uint8Array(bytes.length + value.length);
      joined.set(bytes);
      joined.set(value, bytes.length);
      bytes = joined;
      const imports = wasmImportsOf(bytes);
      if (imports) {
        reader.cancel().catch(() => {});
        return imports;
      }
    }
    if (done) throw new Error(`${url}: its imports couldn't be read`);
  }
}

// The control block every thread of a module shares (Int32 slots).
const THREAD_LOCK = 0;
const THREAD_NEXT_ID = 1;
const THREAD_HEAD = 2; // starts taken
const THREAD_TAIL = 3; // starts queued
const THREAD_IDLE = 4; // workers waiting for a start
const THREAD_STARTING = 5; // workers asked for, not yet waiting
const THREAD_ENDED = 6; // the program ended: no thread starts again
const THREAD_QUEUE = 8;
const THREAD_QUEUE_CAPACITY = 1024;
// What a threads SDK's wasi-libc may export to mark the calling thread as
// one that can't block (a page's): its futex waits spin there instead of
// `memory.atomic.wait32`, which a page's thread refuses.
const PAGE_THREAD_EXPORT = "__wasilibc_thread_cannot_block";
// The highest thread id WASI Threads allows.
const THREAD_MAX_ID = 0x1fffffff;

// A spin lock: held for a few instructions, by the page's thread too, which
// may not wait.
function lockThreads(control) {
  while (Atomics.compareExchange(control, THREAD_LOCK, 0, 1) !== 0) { /* spin */ }
}
function unlockThreads(control) {
  Atomics.store(control, THREAD_LOCK, 0);
}

// `thread-spawn`: a thread id (or a negative errno) at once, the start
// queued for a waiting worker; `requestWorker` when none waits for it.
function spawnThread(control, startArg, requestWorker) {
  lockThreads(control);
  const queued = control[THREAD_TAIL] - control[THREAD_HEAD];
  const id = control[THREAD_NEXT_ID];
  if (control[THREAD_ENDED] || queued >= THREAD_QUEUE_CAPACITY || id > THREAD_MAX_ID) {
    unlockThreads(control);
    return -WASI_EAGAIN;
  }
  control[THREAD_NEXT_ID] = id + 1;
  const slot = THREAD_QUEUE + (control[THREAD_TAIL] % THREAD_QUEUE_CAPACITY) * 2;
  control[slot] = id;
  control[slot + 1] = startArg;
  const needed = control[THREAD_IDLE] + control[THREAD_STARTING] < queued + 1;
  if (needed) control[THREAD_STARTING] += 1;
  Atomics.add(control, THREAD_TAIL, 1);
  unlockThreads(control);
  Atomics.notify(control, THREAD_TAIL, 1);
  if (needed) requestWorker();
  return id;
}

// A call answered on the page for a blocked worker: the channel's Int32
// slots, then an f64, an i64 and an error's text.
const CHANNEL_STATE = 0; // 0 free, 1 asked, 2 answered
const CHANNEL_KIND = 1; // 0 nothing, 1 a number, 2 a BigInt, 3 an error
const CHANNEL_ERROR_LENGTH = 2;
const CHANNEL_NUMBER = 8; // byte offsets
const CHANNEL_BIGINT = 16;
const CHANNEL_TEXT = 24;
const CHANNEL_BYTES = 4096;

function answerChannel(channel, result, error) {
  const slots = new Int32Array(channel);
  if (error !== undefined) {
    const text = encoder.encode(String(error && error.stack ? error.stack : error)).slice(0, CHANNEL_BYTES - CHANNEL_TEXT);
    new Uint8Array(channel, CHANNEL_TEXT, text.length).set(text);
    slots[CHANNEL_ERROR_LENGTH] = text.length;
    slots[CHANNEL_KIND] = 3;
  } else if (typeof result === "bigint") {
    new BigInt64Array(channel, CHANNEL_BIGINT, 1)[0] = result;
    slots[CHANNEL_KIND] = 2;
  } else if (typeof result === "number" || typeof result === "boolean") {
    new Float64Array(channel, CHANNEL_NUMBER, 1)[0] = Number(result);
    slots[CHANNEL_KIND] = 1;
  } else {
    slots[CHANNEL_KIND] = 0;
  }
  Atomics.store(slots, CHANNEL_STATE, 2);
  Atomics.notify(slots, CHANNEL_STATE);
}

/** A module's guest threads, run on Web Workers (the section's header says
 * how). Made by `wasiThreads`. */
export class WasiThreads {
  /** The shared memory, the module's `env.memory`. */
  memory;
  /** What the module imports from the host for its threads (`env.memory`,
   * `wasi.thread-spawn`), to merge into its import object. */
  imports;
  /** Whether the program has ended (a trap or proc_exit on a thread). */
  ended = false;

  #module;
  #functions;
  #workerURL;
  #control = new Int32Array(new SharedArrayBuffer(4 * (THREAD_QUEUE + 2 * THREAD_QUEUE_CAPACITY)));
  #workers = new Set();
  #importObject = null;
  #poolSize;
  #onExit;
  #onError;

  constructor({ module, memory, memoryImport, functions, workerURL, poolSize, onExit, onError }) {
    this.#module = module;
    this.memory = memory;
    this.#functions = functions;
    this.#workerURL = workerURL;
    this.#poolSize = poolSize;
    this.#onExit = onExit;
    this.#onError = onError;
    this.#control[THREAD_NEXT_ID] = 1;
    this.imports = {
      [memoryImport.module]: { [memoryImport.name]: memory },
      wasi: {
        "thread-spawn": (startArg) => spawnThread(this.#control, startArg, () => this.#startWorker("thread")),
      },
    };
  }

  /** The module's whole import object, whose calls the workers' threads
   * make here, once it is instantiated on this thread (`instance`; or
   * before the program's `_start` runs in a worker); then `poolSize`
   * workers start waiting for threads. A page's thread can't block: an
   * SDK whose wasi-libc can spin rather than wait on a thread so marked
   * exports PAGE_THREAD_EXPORT, which marks `instance`'s thread here. */
  attach(importObject, instance = null) {
    this.#importObject = importObject;
    const markThread = instance?.exports?.[PAGE_THREAD_EXPORT];
    if (typeof markThread === "function") markThread();
    for (let i = 0; i < this.#poolSize; i++) {
      lockThreads(this.#control);
      this.#control[THREAD_STARTING] += 1;
      unlockThreads(this.#control);
      this.#startWorker("thread");
    }
  }

  /** A command's `_start` (or another export) run in a worker of its own,
   * where it may block: resolves with its exit code (0 when it returns,
   * proc_exit's, 1 when a thread traps). */
  runInWorker(entry = "_start") {
    return new Promise((resolve) => {
      const onExit = this.#onExit;
      const onError = this.#onError;
      this.#onExit = (code) => { onExit?.(code); resolve(code); };
      this.#onError = (message) => { onError?.(message); resolve(1); };
      this.#startWorker("main", entry);
    });
  }

  /** Every worker stopped; no thread starts again. */
  terminate() {
    this.ended = true;
    Atomics.store(this.#control, THREAD_ENDED, 1);
    for (const worker of this.#workers) worker.terminate();
    this.#workers.clear();
  }

  #end(report) {
    if (this.ended) return;
    this.terminate();
    report();
  }

  #startWorker(role, entry) {
    if (this.ended) return;
    const worker = new Worker(this.#workerURL, { type: "module", name: `wasi-thread ${role}` });
    const channel = new SharedArrayBuffer(CHANNEL_BYTES);
    this.#workers.add(worker);
    worker.onmessage = ({ data }) => this.#message(data, channel);
    worker.onerror = (event) => {
      event.preventDefault?.();
      this.#end(() => this.#onError(`a guest thread's worker failed: ${event.message || "(no message)"}`));
    };
    worker.postMessage({
      kind: "start", role, entry, module: this.#module, memory: this.memory, control: this.#control,
      channel, functions: this.#functions, timeOrigin: performance.timeOrigin,
    });
  }

  #message(data, channel) {
    switch (data.kind) {
      case "call": {
        let result;
        let failure;
        try {
          const from = this.#importObject && this.#importObject[data.module];
          const fn = from && from[data.name];
          if (typeof fn !== "function") throw new Error(`no import ${data.module}.${data.name} on the page`);
          result = fn(...data.args);
        } catch (error) {
          failure = error ?? "an error";
        }
        if (data.sync) answerChannel(channel, result, failure);
        else if (failure !== undefined) console.error(`[wasm] ${data.module}.${data.name}, called on a guest thread, threw:`, failure);
        break;
      }
      case "grow":
        this.#startWorker("thread");
        break;
      case "exit":
        this.#end(() => this.#onExit(data.code));
        break;
      case "trap":
        this.#end(() => this.#onError(data.message));
        break;
    }
  }
}

/** The threads of a module that imports a memory (a threaded one: shared,
 * with `wasi.thread-spawn`), or null for one that doesn't. `source` is the
 * module's bytes or URL, for its memory's limits and its imports'
 * signatures (or `options.memory`, a WebAssembly.Memory or its descriptor).
 * Throws, saying why, on a page that can't share memory. `options`:
 * `poolSize` (workers started at once, waiting for threads; more start as
 * threads need them), `workerURL` (swift_ffi_thread.js, beside this file,
 * by default), `onExit(code)` and `onError(message)` (proc_exit or a trap on
 * a thread; every worker has stopped by then). */
export async function wasiThreads(module, source, options = {}) {
  const imported = WebAssembly.Module.imports(module);
  const memoryImport = imported.find((entry) => entry.kind === "memory");
  const spawns = imported.some((entry) => entry.module === "wasi" && entry.name === "thread-spawn");
  if (!memoryImport && !spawns) return null;
  let description = null;
  if (typeof source === "string" || source instanceof URL) description = await wasmImportsAt(source);
  else if (source) description = wasmImportsOf(source);
  const limits = description?.memory;
  const shared = limits ? limits.shared : true;
  if (shared && !canRunThreads()) {
    throw new Error(
      "this module runs threads (wasm32-unknown-wasip1-threads: a shared memory), which a page can have only " +
      "when it is cross-origin isolated: serve it with `Cross-Origin-Opener-Policy: same-origin` and " +
      "`Cross-Origin-Embedder-Policy: require-corp` (or `credentialless`), or load a single-threaded build " +
      "where `canRunThreads()` is false (isomer's docs/web_threads.md)");
  }
  let memory = options.memory;
  if (!(memory instanceof WebAssembly.Memory)) {
    const descriptor = memory ?? (limits ? { initial: limits.initial, maximum: limits.maximum, shared } : null);
    if (!descriptor) {
      throw new Error("a threaded module's shared memory needs the module's bytes or URL, or `threads.memory`");
    }
    memory = new WebAssembly.Memory(descriptor);
  }
  if (!memoryImport) throw new Error("the module spawns threads but imports no memory");
  const workerURL = options.workerURL ??
    new URL(`./swift_ffi_thread.js${new URL(import.meta.url).search}`, import.meta.url);
  return new WasiThreads({
    module, memory, memoryImport, workerURL,
    functions: description?.functions ?? null,
    poolSize: options.poolSize ?? 0,
    onExit: options.onExit ?? ((code) => console.log(`[wasm] the program exited (${code}) on a guest thread; its threads are stopped`)),
    onError: options.onError ?? ((message) => console.error(`[wasm] a guest thread trapped; the program's threads are stopped: ${message}`)),
  });
}

// --- A guest thread's worker (swift_ffi_thread.js runs this) ----------------

class ThreadExit {
  constructor(code) { this.code = code; }
}

/** The worker side of `WasiThreads`: waits for its start message, makes its
 * instance over the shared memory, then runs threads as they are queued (or
 * a command's entry, for the `main` role) until the program ends. */
export function runWasiThreadWorker() {
  self.onmessage = async ({ data }) => {
    if (data.kind !== "start") return;
    self.onmessage = null;
    try {
      await runThreads(data);
    } catch (error) {
      if (error instanceof ThreadExit) return;
      postMessage({ kind: "trap", message: String(error && error.stack ? error.stack : error) });
    }
  };
}

async function runThreads({ role, entry, module, memory, control, channel, functions, timeOrigin }) {
  const slots = new Int32Array(channel);
  const sleeper = new Int32Array(new SharedArrayBuffer(4));
  const view = () => new DataView(memory.buffer);
  // The page's clocks: monotonic time from the page's origin, as its own
  // performance.now().
  const monotonic = () => performance.timeOrigin + performance.now() - timeOrigin;
  const now = (id) => BigInt(Math.round((id === 0 ? performance.timeOrigin + performance.now() : monotonic()) * 1e6));

  // A call made on the page: posted, or waited for when it answers.
  const onPage = (module, name, sync) => (...args) => {
    if (!sync) {
      postMessage({ kind: "call", module, name, args, sync: false });
      return undefined;
    }
    Atomics.store(slots, CHANNEL_STATE, 1);
    postMessage({ kind: "call", module, name, args, sync: true });
    while (Atomics.load(slots, CHANNEL_STATE) === 1) Atomics.wait(slots, CHANNEL_STATE, 1);
    Atomics.store(slots, CHANNEL_STATE, 0);
    switch (slots[CHANNEL_KIND]) {
      case 1: return new Float64Array(channel, CHANNEL_NUMBER, 1)[0];
      case 2: return new BigInt64Array(channel, CHANNEL_BIGINT, 1)[0];
      case 3: throw new Error(decoder.decode(new Uint8Array(channel, CHANNEL_TEXT, slots[CHANNEL_ERROR_LENGTH]).slice()));
      default: return undefined;
    }
  };

  // What a worker answers itself.
  const local = {
    wasi: {
      "thread-spawn": (startArg) => spawnThread(control, startArg, () => postMessage({ kind: "grow" })),
    },
    wasi_snapshot_preview1: {
      clock_res_get(_id, resolution) {
        view().setBigUint64(resolution, 1000n, true);
        return WASI_SUCCESS;
      },
      clock_time_get(id, _precision, time) {
        view().setBigUint64(time, now(id), true);
        return WASI_SUCCESS;
      },
      random_get(ptr, len) {
        fillRandom(memory, ptr, len);
        return WASI_SUCCESS;
      },
      sched_yield: () => WASI_SUCCESS,
      // Clocks wait (Atomics.wait: a worker may block) until the earliest is
      // due; a stream is ready at once.
      poll_oneoff(subscriptions, events, count, ready) {
        if (count === 0) return 28; // EINVAL
        const v = view();
        let wait = null;
        for (let i = 0; i < count; i++) {
          const at = subscriptions + i * 48;
          if (v.getUint8(at + 8) !== 0) { wait = 0n; continue; }
          const id = v.getUint32(at + 16, true);
          const timeout = v.getBigUint64(at + 24, true);
          const absolute = (v.getUint16(at + 40, true) & 1) !== 0;
          const left = (absolute ? timeout : now(id) + timeout) - now(id);
          if (wait === null || left < wait) wait = left;
        }
        if (wait > 0n) Atomics.wait(sleeper, 0, 0, Number(wait) / 1e6);
        let written = 0;
        for (let i = 0; i < count; i++) {
          const at = subscriptions + i * 48;
          const type = view().getUint8(at + 8);
          if (type === 0) {
            const id = view().getUint32(at + 16, true);
            const timeout = view().getBigUint64(at + 24, true);
            if ((view().getUint16(at + 40, true) & 1) !== 0 && now(id) < timeout) continue;
          }
          const event = events + written * 32;
          new Uint8Array(memory.buffer, event, 32).fill(0);
          view().setBigUint64(event, view().getBigUint64(at, true), true);
          view().setUint8(event + 10, type);
          written++;
        }
        view().setUint32(ready, written, true);
        return WASI_SUCCESS;
      },
      proc_exit(code) {
        postMessage({ kind: "exit", code });
        throw new ThreadExit(code);
      },
    },
  };
  const signatures = new Map((functions ?? []).map((f) => [`${f.module}\u0000${f.name}`, f.results]));
  const imports = {};
  for (const { module: from, name, kind } of WebAssembly.Module.imports(module)) {
    imports[from] ??= {};
    if (kind === "memory") {
      imports[from][name] = memory;
    } else if (kind === "function") {
      const results = signatures.get(`${from}\u0000${name}`);
      imports[from][name] = local[from]?.[name] ?? onPage(from, name, results == null || results.length > 0);
    } else {
      throw new Error(`a guest thread can't import ${from}.${name} (a ${kind})`);
    }
  }
  const instance = await WebAssembly.instantiate(module, imports);

  if (role === "main") {
    instance.exports[entry]();
    postMessage({ kind: "exit", code: 0 });
    return;
  }
  // Threads, one after another, as they are queued.
  lockThreads(control);
  control[THREAD_STARTING] -= 1;
  unlockThreads(control);
  for (;;) {
    lockThreads(control);
    if (control[THREAD_ENDED]) {
      unlockThreads(control);
      return;
    }
    if (control[THREAD_HEAD] < control[THREAD_TAIL]) {
      const slot = THREAD_QUEUE + (control[THREAD_HEAD] % THREAD_QUEUE_CAPACITY) * 2;
      const id = control[slot];
      const startArg = control[slot + 1];
      control[THREAD_HEAD] += 1;
      unlockThreads(control);
      instance.exports.wasi_thread_start(id, startArg);
      continue;
    }
    control[THREAD_IDLE] += 1;
    const tail = control[THREAD_TAIL];
    unlockThreads(control);
    Atomics.wait(control, THREAD_TAIL, tail);
    lockThreads(control);
    control[THREAD_IDLE] -= 1;
    unlockThreads(control);
  }
}
