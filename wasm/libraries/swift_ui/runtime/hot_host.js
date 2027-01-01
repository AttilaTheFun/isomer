// A generic browser host for `iso_hot` feature bundles — the web peer of the
// native WasmView. Where boot.js drives an app reactor through its GENERATED
// swift_ffi bindings (app_bridge.js), this host speaks the fixed `iso_hot`
// render ABI directly, so it can run ANY feature bundle — including one
// compiled outside bazel (Shaker's on-the-fly user builds) —
// with no generated code. The reactor pushes tree.proto patches. By default
// these mount as DOM. A page can offer its Metal renderer to draw them.
//
// ABI (mirrors HotBridge.swift):
//   imports (this host provides, module "iso_hot"):
//     render_tree(ptr, len)  log(ptr, len)  epoch_millis()  schedule_render()
//     platform_command(key, value)  host_value(key, out, capacity) -> length
//   exports (this host calls):
//     _initialize, iso_hot_start(w, h), iso_hot_render(), iso_hot_resize(w, h),
//     iso_hot_set_color_scheme(dark), iso_hot_alloc/free, iso_hot_event(...)
//
// The six fixed `swift_ffi` transport imports are bound as inert stubs
// (dependency lookups answer "absent"); a v3 reactor that never touches
// `dependencies[...]` runs exactly as it does under a host without DI.

import { BlobWriter, Runtime, Tags, Types, decoder as ffiDecoder, encodeErrorBlob, foreignObjects, ownedBy, pendingCalls, registerForeign, wasiShim } from "./swift_ffi_runtime.js";
import { createDOMTreeRenderer, guestLink } from "./runtime/dom_renderer.js";
import { applyPatch } from "./runtime/flat_tree.js";
import { appFilesKey, openAppFiles } from "./runtime/file_system.js";
import { playHaptic } from "./runtime/haptics.js";
import { createMapSurface } from "./runtime/map_surface.js";
import { browserNetworkHosts } from "./runtime/network.js";
import { decodeImage, releaseImage } from "./runtime/raster.js";
import { pageGround, setPageScheme } from "./runtime/render_style.js";

const decoder = new TextDecoder();
const encoder = new TextEncoder();
const bytesOfBase64 = (text) =>
  Uint8Array.fromBase64 ? Uint8Array.fromBase64(text) : Uint8Array.from(atob(text), (c) => c.charCodeAt(0));

/** Foundation's networking (runtime/network.js) for a bundle on the full
 *  SwiftUI, whose HotBridge installs what is injected under `isomerHTTP` and
 *  `isomerWebSocket` (a bundle on the slim one never asks). The hosts are
 *  wrapped with the generated builders of the bindings beside this file
 *  (app_bridge.js, where isomer_web_app and Shaker's sites put
 *  them): IsomerNetworkHost's are the same in every reactor's bindings.
 *  None without them. */
async function pageNetworkHosts(options) {
  try {
    const { Dependencies } = await import("./app_bridge.js");
    return browserNetworkHosts(Dependencies, options);
  } catch (_) {
    return {};
  }
}

/** Instantiates `wasm` (bytes or a compiled Module) and mounts the feature
 *  into `container`. Returns { resize(w, h), setColorScheme(dark), stop() }.
 *  The feature's files (file_system.js) are kept under `bundleIdentifier`,
 *  else under the page's path; a bundle run again on the page finds them as
 *  the last one left them. `environment` adds variables to the guest's
 *  (ISO_OPEN_APP and the other launch hooks; ISO_MAP_TILES, the maps' tiles,
 *  is the page's too). Pass a webGPUHost(container, sendEvent)
 *  factory to opt in (see project_renderer.js). If unavailable, the same
 *  guest starts with the DOM renderer and onStatus reports the fallback. */
export async function runHotBundle({ wasm, container, webGPUHost = null, dependencies = {}, bundleIdentifier = undefined, environment = {}, fetch = undefined, WebSocket = undefined, onLog = null, onStatus = null }) {
  const home = appFilesKey(bundleIdentifier);
  const files = await openAppFiles(home);
  // The page's own entries replace the network hosts, as under boot.js.
  dependencies = { ...(await pageNetworkHosts({ fetch, WebSocket, guest: home })), ...dependencies };
  let memory = null;
  let exports = null;
  let retainedTree = null;
  const guestString = (ptr, len) =>
    len <= 0 ? "" : decoder.decode(new Uint8Array(memory.buffer, ptr, len));

  function sendEvent(id, value) {
    if (!exports) return;
    sendPair(exports.iso_hot_event, id, value);
    scheduleRender();
  }

  function sendPair(call, id, value) {
    const idBytes = encoder.encode(id);
    const valueBytes = encoder.encode(value);
    const idPtr = exports.iso_hot_alloc(idBytes.length);
    new Uint8Array(memory.buffer, idPtr, idBytes.length).set(idBytes);
    const valuePtr = exports.iso_hot_alloc(valueBytes.length);
    new Uint8Array(memory.buffer, valuePtr, valueBytes.length).set(valueBytes);
    call(idPtr, idBytes.length, valuePtr, valueBytes.length);
    exports.iso_hot_free(idPtr);
    exports.iso_hot_free(valuePtr);
  }

  // Dispatch-channel helpers: argument buffers arrive borrowed as (ptr, len);
  // results go back packed as (len << 32) | ptr in swift_ffi_alloc memory
  // (ownership transfers to the guest).
  let ffiRuntime = null;
  const foreignBytes = (ptr, len) =>
    len === 0 ? new Uint8Array(0) : new Uint8Array(memory.buffer, ptr, len).slice();
  const foreignString = (ptr, len) =>
    len === 0 ? "" : ffiDecoder.decode(new Uint8Array(memory.buffer, ptr, len));
  const packForeignBytes = (bytes) => {
    if (bytes.length === 0) return 0n;
    const ptr = exports.swift_ffi_alloc(bytes.length);
    new Uint8Array(memory.buffer, ptr, bytes.length).set(bytes);
    return (BigInt(bytes.length) << 32n) | BigInt(ptr >>> 0);
  };

  let surface;
  // The feature's `.preferredColorScheme`: "light", "dark", or "" for none.
  let appScheme = "";
  const mapSurface = createMapSurface({ tiles: environment.ISO_MAP_TILES });
  const makeDOM = () => createDOMTreeRenderer({ container, sendEvent, guest: true, mapSurface, readFile: (path) => files.read(path) });
  let renderer = webGPUHost ? null : makeDOM();

  let renderQueued = false;
  function scheduleRender() {
    if (renderQueued) return;
    renderQueued = true;
    requestAnimationFrame(() => {
      renderQueued = false;
      if (exports) exports.iso_hot_render();
    });
  }

  // A frame that shows a picture for the first time is drawn once that is
  // decoded, as Apple's SwiftUI draws a `CGImage` in the frame that has it:
  // no frame is without it, nor without the one it replaces. The frames after
  // it wait behind it, for a second at most: then it is drawn as it is, and
  // the picture when it is there. Every other frame is drawn as it comes.
  const frames = [];
  let framesReceived = 0;
  const pictures = new Set(); // this guest's, for as long as it holds them
  const released = []; // { source, frame }: forgotten once that frame is drawn
  function receiveFrame(bytes) {
    const added = [];
    // Keep the driver tree on both paths. Shaker reads tree()
    // for ui_tree, tap, type_text and swipe, including GPU projects.
    retainedTree = applyPatch(retainedTree, bytes, frames.length ? null : renderer?.layers, added);
    framesReceived += 1;
    const frame = { bytes, tree: retainedTree, number: framesReceived, decoding: added.length > 0 };
    if (!frame.decoding && !frames.length) return drawFrame(frame);
    frames.push(frame);
    if (!frame.decoding) return;
    const ready = () => {
      if (!frame.decoding) return;
      clearTimeout(limit);
      frame.decoding = false;
      while (exports && frames.length && !frames[0].decoding) {
        // What a frame drawn as it comes throws goes to the page's errors
        // (out of its animation frame); so does this, and the rest is drawn.
        try {
          drawFrame(frames.shift());
        } catch (error) {
          (globalThis.reportError ?? console.error)(error);
        }
      }
    };
    const limit = setTimeout(ready, 1000);
    Promise.all(added.map(([source, data]) => {
      let bytes;
      try { bytes = bytesOfBase64(data); } catch { return null; }
      const decoding = decodeImage(source, bytes, !!surface, pictures);
      if (decoding) pictures.add(source);
      return decoding;
    })).then(ready);
  }
  function drawFrame(frame) {
    try {
      if (surface) surface.bridge.applyPatch(frame.bytes);
      else renderer.render(frame.tree);
    } finally {
      while (released.length && released[0].frame <= frame.number) forget(released.shift().source);
    }
  }
  function forget(source) {
    if (pictures.delete(source)) releaseImage(source, pictures);
  }

  const motionQuery = window.matchMedia("(prefers-reduced-motion: reduce)");
  const imports = {
    iso_hot: {
      render_tree(ptr, len) {
        receiveFrame(new Uint8Array(memory.buffer, ptr, len).slice());
      },
      log(ptr, len) {
        const line = guestString(ptr, len);
        console.log("[iso-hot]", line);
        if (onLog) onLog(line);
      },
      epoch_millis() {
        return Date.now();
      },
      schedule_render() {
        scheduleRender();
      },
      // The platform channel: "copy" to the clipboard, "openURL" in a new
      // tab, "share" through navigator.share. A page reads no clipboard
      // synchronously, so host_value has no pasteboard.
      platform_command(kp, kl, vp, vl) {
        const key = guestString(kp, kl), value = guestString(vp, vl);
        if (key === "copy") navigator.clipboard?.writeText(value).catch(() => {});
        else if (key === "openURL") { if (guestLink(value)) window.open(value, "_blank", "noopener"); }
        else if (key === "share" && navigator.share) navigator.share({ text: value }).catch(() => {});
        else if (key === "haptic") playHaptic(value);
        // Nothing in the guest holds the picture: the frame it is gone from
        // comes next (or has just come, and one more is waited for).
        else if (key === "releaseImage") released.push({ source: value, frame: framesReceived + 1 });
        else if (key === "preferredColorScheme") {
          appScheme = value;
          showScheme();
        }
      },
      host_value(kp, kl, out, capacity) {
        if (guestString(kp, kl) !== "reduceMotion") return -1;
        if (capacity > 0) new Uint8Array(memory.buffer)[out] = motionQuery.matches ? 0x31 : 0x30;
        return 1;
      },
      // A root per feature (iso_hot_feature_start): a runtime module
      // exports them and so imports these; this host starts no feature
      // yet, so no frame or render request comes under a handle.
      render_tree_for() {},
      schedule_render_for() {},
    },
    // The fixed v3 swift_ffi transport (the same bindings the generated
    // app_bridge `load` installs): `dependencies` is a {key: dependency}
    // table built with a module's generated `Dependencies.*` builders —
    // the guest's `dependencies[...]` lookups resolve to them, and their
    // async answers come back through resumeAsync/async_complete. With no
    // table, lookups return "absent" and the guest runs without DI.
    swift_ffi: {
      // The page's own app and every guest share one table of callbacks:
      // this one calls, frees and answers only those made for it.
      closure_invoke(id, argsPtr, argsLen) {
        const dispatcher = ownedBy(id, ffiRuntime) ? foreignObjects.get(id) : null;
        let result;
        try {
          if (!dispatcher) throw new Error(`no foreign object ${id}`);
          result = dispatcher(foreignBytes(argsPtr, argsLen));
        } catch (error) {
          result = encodeErrorBlob(error instanceof Error ? error.message : String(error));
        }
        return packForeignBytes(result);
      },
      foreign_release(id) { if (ownedBy(id, ffiRuntime)) foreignObjects.delete(id); },
      dependency_get(keyPtr, keyLen) {
        const dep = dependencies[foreignString(keyPtr, keyLen)];
        if (!dep) return 0n;
        const w = new BlobWriter();
        w.header(Tags.list, 0);
        w.i64(3n);
        Types.bool.encode(w, dep.factory);
        Types.string.encode(w, dep.key);
        Types.int32.encode(w, registerForeign((args) => dep.dispatcher(args, () => ffiRuntime), ffiRuntime));
        return packForeignBytes(w.data());
      },
      task_enqueue(job) {
        queueMicrotask(() => {
          if (exports && exports.swift_ffi_task_run) exports.swift_ffi_task_run(job);
        });
      },
      // A timed job (Task.sleep): run it once the delay is up.
      task_enqueue_after(job, delayMs) {
        setTimeout(() => {
          if (exports && exports.swift_ffi_task_run) exports.swift_ffi_task_run(job);
        }, Math.max(0, delayMs));
      },
      async_complete(callId, blobPtr, blobLen) {
        const pending = pendingCalls.get(callId);
        if (!pending || pending.runtime !== ffiRuntime) return;
        pendingCalls.delete(callId);
        pending.resolve(pending.decode(foreignBytes(blobPtr, blobLen)));
      },
    },
    wasi_snapshot_preview1: wasiShim(() => {
      if (!memory) throw new Error("wasm memory accessed before instantiation");
      return memory;
    }, (getMemory, builtins) => files.wasi(getMemory, builtins, {
      environment: { ...environment, ...(bundleIdentifier ? { ISOMER_BUNDLE_IDENTIFIER: bundleIdentifier } : {}) },
    })),
  };

  const module =
    wasm instanceof WebAssembly.Module ? wasm : await WebAssembly.compile(wasm);
  // An import module nobody supplies (a package's own `@_extern(wasm,
  // module: …)`) fails here by name, not as a bare LinkError.
  const missing = [...new Set(WebAssembly.Module.imports(module).map((entry) => entry.module))]
    .filter((name) => !(name in imports));
  if (missing.length > 0) {
    throw new Error(`the bundle imports ${missing.join(", ")}, which this host doesn't supply`);
  }
  const instance = await WebAssembly.instantiate(module, imports);
  memory = instance.exports.memory;
  instance.exports._initialize();
  exports = instance.exports;
  ffiRuntime = new Runtime(instance.exports);
  // Register every interface's dependency-proxy factory the reactor
  // exports (docs/wasm_di.md) — generic, so any module's interfaces work.
  for (const name of Object.keys(instance.exports)) {
    if (/^swift_ffi_.*_register_/.test(name)) instance.exports[name]();
  }

  if (webGPUHost && navigator.gpu) {
    try {
      surface = await webGPUHost(container, sendEvent);
    } catch (error) {
      console.warn("Project WebGPU unavailable, using DOM", error);
    }
  }
  if (surface) {
    onStatus?.("Project renderer: WebGPU");
  } else if (webGPUHost) {
    onStatus?.("WebGPU unavailable, using DOM");
    renderer = makeDOM();
  }

  // System appearance BEFORE the first frame (no light flash for dark users),
  // live on later toggles. The page is in the feature's own scheme while it
  // has one, and in the one it had before once the feature stops.
  const darkQuery = window.matchMedia("(prefers-color-scheme: dark)");
  const pageScheme = document.documentElement.dataset.theme || "";
  let systemDark = darkQuery.matches;
  function showScheme() {
    setPageScheme(appScheme || (systemDark === darkQuery.matches ? "" : systemDark ? "dark" : "light"));
    container.style.background = pageGround();
  }
  function applyColorScheme(dark) {
    systemDark = dark;
    showScheme();
    surface?.bridge.isoSetColorScheme(dark);
    exports.iso_hot_set_color_scheme(dark ? 1 : 0);
  }
  const onAppearance = (event) => {
    applyColorScheme(event.matches);
    scheduleRender();
  };
  // `accessibilityReduceMotion`: a guest asks for it (host_value) when its
  // scene becomes active, so a change here is told as that.
  const onMotion = () => {
    surface?.bridge.isoSetReduceMotion(motionQuery.matches);
    exports.iso_hot_set_scene_phase?.(0);
    scheduleRender();
  };
  const onResize = () => {
    exports.iso_hot_resize(
      container.clientWidth || window.innerWidth,
      container.clientHeight || window.innerHeight);
    scheduleRender();
  };
  // Install the headless hooks only for a running guest. A stale getter
  // would retain its Wasm memory and hide the shell's own tree after Stop.
  const previousTree = Object.getOwnPropertyDescriptor(window, "__isoLastTree");
  const previousEvent = Object.getOwnPropertyDescriptor(window, "__isoSendEvent");
  const readTree = () => retainedTree === null ? undefined : JSON.stringify(retainedTree);
  function stop() {
    if (!exports) return;
    setPageScheme(pageScheme);
    container.style.background = "";
    window.removeEventListener("resize", onResize);
    darkQuery.removeEventListener("change", onAppearance);
    motionQuery.removeEventListener("change", onMotion);
    if (Object.getOwnPropertyDescriptor(window, "__isoLastTree")?.get === readTree) {
      if (previousTree) Object.defineProperty(window, "__isoLastTree", previousTree);
      else delete window.__isoLastTree;
    }
    if (window.__isoSendEvent === sendEvent) {
      if (previousEvent) Object.defineProperty(window, "__isoSendEvent", previousEvent);
      else delete window.__isoSendEvent;
    }
    exports = null;
    surface?.unmount();
    surface = null;
    frames.length = released.length = 0;
    for (const source of [...pictures]) forget(source);
    mapSurface.close();
    files.flush();
  }

  try {
    // The DOM renderer has the page draw the maps (map_surface.js).
    if (exports.iso_hot_configure) sendPair(exports.iso_hot_configure, surface ? "navigation" : "maps", "drawn");
    applyColorScheme(darkQuery.matches);
    exports.iso_hot_start(
      container.clientWidth || window.innerWidth,
      container.clientHeight || window.innerHeight);
    exports.iso_hot_render();
  } catch (error) {
    stop();
    throw error;
  }
  Object.defineProperty(window, "__isoLastTree", { configurable: true, get: readTree });
  window.__isoSendEvent = sendEvent;
  darkQuery.addEventListener("change", onAppearance);
  motionQuery.addEventListener("change", onMotion);
  window.addEventListener("resize", onResize);

  return {
    resize: (w, h) => exports.iso_hot_resize(w, h),
    /** The retained plain-object tree (kinds, text, params, tap/edit/drag
     *  ids) — what a driver reads; `send` fires an event on a node id the
     *  way the renderer does (tap: "", edit: text, drag: "changed:x,y"). */
    tree: () => retainedTree,
    send: (id, value) => sendEvent(id, value),
    setColorScheme: (dark) => {
      applyColorScheme(!!dark);
      scheduleRender();
    },
    stop,
  };
}
