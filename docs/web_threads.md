# Threads in the browser

Swift built for `wasm32-unknown-wasip1-threads` (Isomer's threads SDK:
docs/hermetic_toolchains.md, "WebAssembly with threads") runs its threads in
the browser from 0.72: a reactor loaded through swift_ffi's bindings
(`load()`, which an `isomer_web_app`'s boot.js calls) and a WASI command run
by `//tools/wasm/wasi_run_browser`. POSIX threads, Foundation's `Thread`,
Swift's tasks on a task executor over threads, atomics, `Mutex` and C++
`std::thread` all work as they do under WasmKit.

Swift's default executor doesn't spread tasks over threads there: in a
reactor, tasks off the main actor run on the page's thread with the main
actor's (swift_ffi's executor, 0.68), and in a command the threads
runtime's default executor runs them all on the program's thread. Work
meant for other threads goes to threads you start (pthreads, `Thread`) or to
tasks that prefer a `TaskExecutor` over them
(`Task(executorPreference: pool)`, `withTaskExecutorPreference`). Two
caveats there, the threads SDK's runtime's and not the browser's (WasmKit
does the same): a command whose async `main` awaits work on such a pool
ends as soon as it awaits (its default executor's queue is empty, so the
program exits), and a program's thread blocked waiting for a task group on
such a pool (a condition signalled from the last task) hung in a quarter to
a half of runs in a container (2026-12-18). The tests here run threads they
start themselves. And Synchronization's `Mutex` on wasm (the 6.4.2 runtime's
WasmImpl.swift) can lose a wakeup when two threads or more wait for it, one
of them then waiting for ever; a POSIX mutex (or `NSLock`) doesn't. The
threads SDK's next release patches it.

## How it runs

The host is `swift_ffi_runtime.js`'s `wasiThreads`, beside the bindings
(`js_swift_wasm_library` stages it with `swift_ffi_thread.js`, the workers'
script):

- **One memory, an instance a thread.** A threaded module imports a shared
  memory (`env.memory`) and `wasi.thread-spawn`. The host makes the memory
  to the import's limits (read from the module's bytes, or the start of its
  URL), and each guest thread is a Web Worker with an instance of its own
  over that memory: the instances share the module's code and data, and
  each has its own globals, which is where a thread's stack pointer and TLS
  base live.
- **Spawning.** wasi-libc's `pthread_create` allocates the new thread's
  stack and TLS block and calls `thread-spawn(start_arg)`. The host answers
  a thread id at once and queues the start in a SharedArrayBuffer; a worker
  waiting on that queue takes it and calls its instance's
  `wasi_thread_start(tid, start_arg)` (wasi-libc's, which installs the stack
  and TLS from `start_arg`, then runs the thread's function). Spawning never
  waits for an event loop, so a worker spawns threads as the page does;
  when no worker is waiting, the page starts one more (a worker asks it with
  a message). A worker whose thread has returned waits for the next one, so
  a program that starts threads again and again reuses its workers.
  `threads.poolSize` starts workers at load, before any thread asks.
- **Where imports run.** A worker answers the clocks, randomness, sleeps
  (`poll_oneoff` on a clock: an `Atomics.wait` in the worker), `sched_yield`,
  `thread-spawn` and `proc_exit` itself. Every other import (the rest of
  WASI, the file system, swift_ffi's, a page's own dependencies) runs on the
  page, in the import object the page's instance has, as a native host runs
  a guest thread's host calls on its main thread: the memory is shared, so
  the pointers mean the same there. An import that returns nothing is posted
  and the worker goes on (calls keep their order); one that returns a value
  is waited for, the worker blocked until the page has answered. So the page
  must be free to answer: it is, unless it is itself in a long call.
- **The page's thread never blocks.** A browser refuses `Atomics.wait` (and
  WebAssembly's `memory.atomic.wait32`) on a page's thread: it throws, as a
  trap. Nothing in the host waits there: spawning, the queue's lock (held
  for a few instructions) and the answers to workers are all non-blocking,
  and the reactor's entry points (`_initialize`, the exports the page calls,
  main-actor jobs) run on the page's thread as before. Guest code there must
  not wait for another thread either: a `pthread_join`, a semaphore or a
  condition variable on the page's thread throws. Start work on threads and
  hear back asynchronously (an `async` export, which resolves on the page; or
  poll), as `examples/isomer/tests/web_threads` does. See "Waits on the
  page's thread" below for the locks wasi-libc and Swift's runtime take.
- **A command** (`_start`) runs in a worker of its own, so it may block:
  `pthread_join`, `Thread.sleep`, a `DispatchSemaphore` all wait there.
  wasi_run_browser runs threaded commands so, its WASI on the page.
- **Endings.** A trap or `proc_exit` on any thread ends them all, as WASI
  Threads says: every worker is terminated and `onError(message)` (a trap) or
  `onExit(code)` called (by default the console is told). The page's own
  instance is left as it was; a reactor whose threads ended should be loaded
  again.

## Serving: cross-origin isolated

A shared memory needs `SharedArrayBuffer`, which a browser gives only to a
cross-origin isolated page, one served with both:

```
Cross-Origin-Opener-Policy: same-origin
Cross-Origin-Embedder-Policy: require-corp      (or credentialless)
```

on the page itself (its workers inherit it). `require-corp` works in every
browser with `SharedArrayBuffer`, and has every subresource from another
origin opt in (a `Cross-Origin-Resource-Policy` header, or CORS);
`credentialless` (Chrome and Edge 96+, Firefox 119+; not Safari) loads them
without cookies instead, so other sites' images and map tiles still load.
On an isolated page a `WebView` of another origin is a `credentialless`
iframe, which Chrome and Edge load.

Without isolation `load()` of a threaded reactor fails at once, before
anything runs, with an error that names the headers; nothing hangs. A page
that has a single-threaded build of the same app too picks by
`canRunThreads()`:

```js
import { canRunThreads } from "./swift_ffi_runtime.js";
await boot({ canvas, wasmURL: canRunThreads() ? "./app_threads.wasm" : "./app.wasm", rendererName: "dom" });
```

Isomer's own servers:

- `bazel run` of an `isomer_web_app` (tools/wasm/serve) serves cross-origin
  isolated, COEP `credentialless`; `--embedder-policy=require-corp` or
  `--no-isolation` after `--` change that.
- `//tools/wasm/wasi_run_browser` serves its page isolated
  (`credentialless`); `--no-isolation` serves it without, where a threaded
  command fails, saying why.
- `//tools/testing/browser_check --cross-origin-isolated[=require-corp]`.

Common hosts:

| Host | How |
| --- | --- |
| nginx | `add_header Cross-Origin-Opener-Policy same-origin always;` and `add_header Cross-Origin-Embedder-Policy require-corp always;` |
| Caddy | `header { Cross-Origin-Opener-Policy same-origin; Cross-Origin-Embedder-Policy require-corp }` |
| Apache | `Header always set Cross-Origin-Opener-Policy "same-origin"` and the same for COEP (mod_headers) |
| Netlify, Cloudflare Pages | a `_headers` file: `/*` then the two headers, indented |
| Firebase Hosting | `"headers"` in firebase.json for `"source": "**"` |
| Vercel | `"headers"` in vercel.json |
| S3 + CloudFront | a response headers policy with the two as custom headers |
| GitHub Pages | can't set headers: see below |

**GitHub Pages** (and any host that can't set headers): a service worker can
add them. The page registers a worker that answers every fetch of the
site's with the response it got plus COOP and COEP, then reloads once so
the page itself comes through it (the `coi-serviceworker` approach,
github.com/gzuidhof/coi-serviceworker, MIT). That works in Chrome, Edge and
Firefox, from the second load of a visit; it needs the page served over
HTTPS (Pages is) and fails where service workers are off (some private
windows), where the page should fall back to a single-threaded build by
`canRunThreads()`. Isomer doesn't ship one: a site that needs threads on
Pages adds its own beside its index.html, or is served by a host that sets
the headers.

## Waits on the page's thread

Isomer's host never waits on the page's thread, but guest code running
there (an export the page calls, a main-actor job) takes the locks wasi-libc
and Swift's runtime take: malloc's, the runtime's metadata caches', a
mutex of the app's. Uncontended, a lock takes no wait. Contended, musl's
lock spins a little, then waits with `memory.atomic.wait32` (every futex
wait goes through wasi-libc's `__wasilibc_futex_wait`), which on a page's
thread throws (Chrome: "RuntimeError: Atomics.wait cannot be called in this
context"), ending that call as a trap would. The test page met it in
`pthread_detach` of a thread that had already ended (which joins it): its
threads are started detached instead.

So, for now, on the page's thread:

- start threads detached (`pthread_attr_setdetachstate`), never join one;
- don't wait for another thread (a semaphore, a condition, `Thread.sleep`);
- keep locks shared with threads short.

What removes the rest is the threads SDK's: wasi-libc's futex wait
returning at once (a spurious wake, which its callers retry, so they spin)
on a thread marked unable to block, as Emscripten's libc spins on a page's
thread. The host is ready for it: when a module exports
`__wasilibc_thread_cannot_block`, swift_ffi's `load()` calls it on the
page's thread before `_initialize`. Until a threads SDK has it, the module
has no such export and nothing changes.

## Testing

- examples' `//isomer/tests/web_threads:threads_command_test`: a threaded
  WASI command in headless Chrome (wasi_run_browser): POSIX threads joined, an
  atomic and a mutex contended, a sleep on a thread, twice (the second
  round on the first round's workers).
- `:threads_page_isolated_test`: a threaded reactor through swift_ffi's
  `load()` on a cross-origin isolated page: threads started from the page's
  thread (which polls), an `async` export, a second round of threads on the
  workers left waiting, and the page's thread allocating beside four
  allocating threads (noted, not failed: see "Waits on the page's thread").
- `:threads_page_not_isolated_test`: the same page served without the
  headers: `load()` refuses the reactor, saying why, and `canRunThreads()` is
  false.
- `//isomer/tests/sqlite_wasi:sqlite_file_threads_test`: SQLite built for
  threads, in headless Chrome.
