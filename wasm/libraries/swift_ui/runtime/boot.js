// Boots a Isomer wasm application through the swift_ffi bindings:
// `load()` instantiates the reactor (WASI shim included), a plain object
// implements the Swift `WebHost` protocol, and the exported functions drive
// the runtime. Strings and structs copy at the boundary, so there is no
// pointer/length or staging-buffer plumbing here.

import { playHaptic } from "./haptics.js";
import { createShakeListener } from "./shake.js";
import { appFilesKey, openAppFiles } from "./file_system.js";
import { Dependencies, load } from "../app_bridge.js";
import { browserNetworkHosts } from "./network.js";
import { browserLocationHost } from "./location.js";
import { createRasterHost, registerImageBytes } from "./raster.js";
import { createDOMTreeRenderer, guestLink, onThisSite } from "./dom_renderer.js";
import { createMapSurface } from "./map_surface.js";
import { editedText, lineBreak, shownOffset, shownText, textOffset } from "./field_text.js";
import { applyPatch, patchStats } from "./flat_tree.js";
import { loadBundledFonts } from "./fonts.js";
import { joinParts, moduleParts, silence } from "./split_module.js";
import { pageDark, setPageScheme, watchDisplayScale } from "./render_style.js";

// `rendererName` picks the renderer (docs/renderer_layers.md): "webGPU"
// (default) binds the self-drawing MetalRenderer; "dom" ("react", its
// name until 0.51, still works) binds the DOMRenderer, which mounts the
// serialized view tree as DOM components and owns layout itself.
// The DOM renderer by its name or its name until 0.51 ("react").
export function isDOMRenderer(name) {
  return name === "dom" || name === "react";
}

// The page's clipboard, written during the tap that asked for it.
function copyText(text) {
  const fallback = () => {
    const area = document.createElement("textarea");
    area.value = text;
    area.setAttribute("readonly", "");
    area.style.cssText = "position:fixed;top:0;left:0;opacity:0;pointer-events:none;font-size:16px";
    document.body.appendChild(area);
    area.select();
    try { document.execCommand("copy"); } catch (err) { console.warn("[clipboard] copy failed", err); }
    area.remove();
  };
  if (navigator.clipboard && navigator.clipboard.writeText) navigator.clipboard.writeText(text).catch(fallback);
  else fallback();
}

export async function boot({
  canvas, wasmURL, bundle, rendererName, rendererPreferenceKey, embedded = false, project,
  // Host-side swift_ffi dependency injection (docs/wasm_di.md): entries built
  // with the generated `Dependencies` builders, keyed by dictionary key. The
  // page owns every app-specific service; boot() passes the table to load()
  // beside Foundation's networking (network.js, under `isomerHTTP` and
  // `isomerWebSocket`, which a page's own entries replace). Async
  // completions call back through the app's own exports on the returned
  // bridge.
  dependencies = {},
  // What Foundation's networking sends through: the browser's `fetch` and
  // `WebSocket` unless the page gives its own (the same signatures), as a
  // page does that routes requests through its server. (Renamed here: a
  // parameter named `fetch` would hide the global the reactor loads with.)
  fetch: pageFetch = undefined,
  WebSocket: PageWebSocket = undefined,
  // WASI shim overrides, merged over the built-ins and the app's file
  // system (extend or replace individual calls — clocks, fds, … — without
  // forking the runtime); a function gets the memory accessor and the
  // built-ins.
  wasi = undefined,
  // The app's identity on this origin, as an Apple app's bundle identifier:
  // its files (file_system.js) are kept under it, and the guest's
  // `Bundle.main.bundleIdentifier` is it. Without one, the files are kept
  // under the reactor's URL.
  bundleIdentifier = undefined,
  // The app's name, version and build, as an Apple app's Info.plist has
  // them (Bundle.main's CFBundleName, CFBundleShortVersionString,
  // CFBundleVersion): what an About row shows.
  bundleName = undefined,
  bundleVersion = undefined,
  bundleBuild = undefined,
  // Document scrolling on a phone-width page (react only): the screen's
  // scroll is the page's own, its bars fixed over it (dom_renderer.js).
  // Also `?scroll=document` in the page's URL.
  documentScroll = new URLSearchParams(location.search).get("scroll") === "document",
  // Where the app's own fonts are (`isomer_web_app(fonts = ...)`: a
  // directory with fonts.json, fonts.js); null for none. An embedded app's
  // page brings its own.
  fonts = embedded ? null : "./fonts/",
  // A threaded reactor's (wasm32-unknown-wasip1-threads) Web Worker threads:
  // swift_ffi_runtime.js's `wasiThreads` options (`poolSize`, `onError`, …).
  // Such a reactor needs the page cross-origin isolated (docs/web_threads.md);
  // a page with a single-threaded build too picks by `canRunThreads()`.
  threads = {},
} = {}) {
  // Only full apps opting into Settings consult storage. An explicit launch
  // override selects this run without changing the saved choice.
  const explicitRenderer = rendererPreferenceKey && !embedded
    ? new URLSearchParams(location.search).get("renderer") || undefined : rendererName;
  let preference = null;
  if (rendererPreferenceKey && !embedded) {
    try {
      const storage = window.localStorage;
      const saved = storage.getItem(rendererPreferenceKey);
      if (await navigator.gpu?.requestAdapter()) {
        preference = { storage, next: saved === "metal" ? "MetalRenderer" : "DOM" };
      }
    } catch (error) {
      console.warn("Renderer settings unavailable", error);
    }
    rendererName = explicitRenderer ?? (preference?.next === "MetalRenderer" ? "webGPU" : "dom");
  }
  rendererName ??= "webGPU";
  let dom = isDOMRenderer(rendererName);
  // `Font.custom`'s fonts, loaded while the rest starts and before the
  // first frame: text is measured and drawn with them from the start.
  const fontsLoading = fonts ? loadBundledFonts(fonts) : null;
  // The app's files, read from IndexedDB while the rest starts: the reactor
  // finds them from its first instruction.
  const filesOpening = project ? null : openAppFiles(appFilesKey(bundleIdentifier, bundle ? undefined : wasmURL));
  let appFiles = null;
  // MetalRenderer: Swift draws through Isomer's Metal, whose executor
  // runs it on WebGPU; this page supplies measurement + rasterization.
  let gpuHost = null;
  let raster = null;
  if (!dom) {
    // Imported lazily: DOM rendering does not need the executor, and a
    // static import would put the Metal executor on EVERY page's critical
    // module graph (an unresolved ES module import evaluates NOTHING —
    // rendering as a silent blank page when the file isn't served).
    try {
      if (project) {
        gpuHost = project.executor;
      } else {
        const { createIsomerMetalHost } = await import("./isomer_metal_webgpu.js");
        gpuHost = await createIsomerMetalHost(canvas);
      }
    } catch (error) {
      if (!preference || explicitRenderer != null) throw error;
      console.warn("Saved WebGPU renderer unavailable, using DOM", error);
      dom = true;
      rendererName = "dom";
      preference = null;
    }
    if (!dom) raster = createRasterHost({
      scale: window.devicePixelRatio || 1,
      invalidate: () => scheduleRender(),
    });
  }

  let bridge = null;
  // `.onShake`: the accelerometer, while a view has one.
  const shakes = createShakeListener(() => bridge && bridge.isoShake());
  let reactTree = null;
  // The app's first screen, written into the page when the site was built
  // (`isomer_web_app(prerender = True)`): shown, its links working, until the
  // app's own is drawn. The app's frames are transparent until then: its first
  // is drawn before it is told the page's address (`.onOpenURL`), so an app
  // that shows a page by its address has nothing in it yet.
  let prebuilt = embedded || project ? [] : [...document.querySelectorAll("[data-iso-prebuilt]")];
  function dropPrebuilt() {
    for (const element of prebuilt) element.remove();
    prebuilt = [];
    if (treeContainer) treeContainer.style.opacity = treeContainer.style.pointerEvents = "";
  }
  // What the app asks of its own site as it starts, which the prebuilt screen
  // shows already: uncovered before the answers, the page would go from full to
  // loading and back. `ownRequests` have no answer yet. A model, a sound or a
  // film isn't among them: the prebuilt screen has none. `ownLoads` are all of
  // them, which the later parts of the app's wasm let through first.
  let ownRequests = 0, ownLoads = 0;
  let sendRequest = pageFetch;
  if (prebuilt.length) {
    const send = pageFetch ?? ((url, init) => globalThis.fetch(url, init));
    sendRequest = async (url, init) => {
      const isStarting = prebuilt.length > 0 || !(parts?.isWhole ?? true);
      if (!isStarting || new URL(url, location.href).origin !== location.origin) return send(url, init);
      ownRequests += 1;
      ownLoads += 1;
      let isWaitedFor = true;
      const answered = () => { if (isWaitedFor) ownRequests -= 1; isWaitedFor = false; };
      const loaded = () => { answered(); ownLoads -= 1; };
      try {
        const response = await send(url, init);
        if (/^(audio|model|video)\//.test(response.headers.get("content-type") ?? "")) answered();
        // Its body too: a second reading of it, beside the app's own.
        (response.clone().body?.pipeTo(new WritableStream()) ?? Promise.resolve()).then(loaded, loaded);
        return response;
      } catch (error) {
        loaded();
        throw error;
      }
    };
  }
  /** The prebuilt screen goes once the app has no frame left to draw, or after
   *  ten, for one that never stops; and has its own site's answers, or after
   *  three seconds. Two frames in a row: a view's `.task` asks after the frame
   *  that shows it, and an answer is drawn by the frame after it. */
  let prebuiltUntil = 0;
  function settlePrebuilt(frames = 10, still = 0) {
    prebuiltUntil ||= performance.now() + 3000;
    const asking = ownRequests > 0 && performance.now() < prebuiltUntil;
    if (!asking && (still >= 2 || !frames)) dropPrebuilt();
    else {
      requestAnimationFrame(() => settlePrebuilt(asking ? 10 : frames - 1, asking || renderFrame ? 0 : still + 1));
    }
  }
  // The retained render tree; each renderTree() buffer is a Patch against it.
  let retainedTree = null;
  // The retained tree as JSON for headless smoke tests (`window.__isoLastTree`),
  // made when read: stringifying the whole tree after every patch made a
  // one-node frame walk the whole tree. Undefined until the first frame.
  if (!project) Object.defineProperty(window, "__isoLastTree", {
    configurable: true,
    get: () => (retainedTree === null ? undefined : JSON.stringify(retainedTree)),
  });
  // How the patches so far were applied and how many nodes the DOM
  // renderer rendered for them (docs/host_updates.md): a benchmark's or a
  // test's reading.
  if (!project) Object.defineProperty(window, "__isoPatchStats", {
    configurable: true,
    get: () => ({ ...patchStats, nodes: reactTree ? reactTree.stats.nodes : 0, frameMs, hostMs }),
  });
  // Milliseconds in the runtime's frames (the Swift render, its patch and
  // the host's applying of it) and in the host's part alone (the patch
  // applied and the tree rendered; a commit the DOM core makes later
  // isn't counted).
  let frameMs = 0;
  let hostMs = 0;
  let treeContainer = null;
  let mapSurface = null;
  let metalViews = null;
  // The page's one Metal executor (surface 1 is the page canvas, which the
  // GPU renderer or a DOM-path map draws into), made on first use and
  // connected to the app.
  let metalHostStarting = null;
  let unobserveMetal = null;
  let parts = null; // the app's module's, when it comes in parts
  function useMetalHost(executor) {
    gpuHost = executor;
    // Even a device lost before startup completed reports its stop here,
    // synchronously. Never put that host back in the cache.
    const unsubscribe = executor.onStop(({ lost, reason, message }) => {
      if (gpuHost !== executor) return;
      gpuHost = null;
      metalHostStarting = null;
      unobserveMetal = null;
      metalViews?.stop();
      if (mapSurface?.el && !mapSurface.stopped) {
        mapSurface.stopped = true;
        // A deliberate disconnect or replacement only retires the old surface.
        if (lost && mapSurface.node) mapSurface.useImages();
      }
      if (!dom) {
        if (lost) console.error("[metal] WebGPU device lost. Drawing stopped.", reason, message);
        disposeOverlays();
      }
    });
    if (gpuHost !== executor) throw new Error("Metal device stopped before startup");
    unobserveMetal = unsubscribe;
    // A project borrows the shell's already connected device.
    if (!project) executor.connect(bridge);
    if (executor.stopped) throw new Error("Metal device stopped during startup");
  }
  async function ensureMetalHost() {
    // A completion called by Swift while the device is closing can ask
    // for a host before onStop has cleared the cached one.
    if (gpuHost?.stopped) await Promise.resolve();
    if (disposed) throw new Error("App unmounted");
    if (gpuHost) return gpuHost;
    if (metalHostStarting) return metalHostStarting;
    const starting = metalHostStarting = (async () => {
      const { createIsomerMetalHost } = await import("./isomer_metal_webgpu.js");
      if (disposed) throw new Error("App unmounted");
      const executor = await createIsomerMetalHost(canvas);
      try {
        await parts?.next; // what draws with it (split_module.js)
        if (disposed) throw new Error("App unmounted");
        useMetalHost(executor);
        bridge.isoSetDisplayScale(window.devicePixelRatio || 1);
        return executor;
      } catch (error) {
        executor.disconnect();
        throw error;
      }
    })();
    try {
      return await starting;
    } finally {
      if (metalHostStarting === starting) metalHostStarting = null;
    }
  }
  if (dom) {
    // React owns the surface: mount a root container where the canvas was.
    treeContainer = document.createElement("div");
    treeContainer.style.cssText =
      "position:absolute;inset:0;overflow:hidden;display:flex;flex-direction:column";
    canvas.style.display = "none";
    if (prebuilt.length) {
      treeContainer.style.opacity = "0";
      treeContainer.style.pointerEvents = "none";
    }
    (canvas.parentElement || document.body).appendChild(treeContainer);
    // A phone's soft keyboard shrinks the visual viewport, and Safari then
    // scrolls the page to show the focused field, carrying the pinned bars
    // off the top. Size the surface to the visual viewport instead, so the
    // bars stay and only the content between them shrinks (the iOS shape).
    if (window.visualViewport && canvas.parentElement === document.body) {
      const viewport = window.visualViewport;
      // The surface follows the keyboard both ways with the same easing
      // (Safari animates the viewport in, not out), and the home-indicator
      // inset is dropped while the keyboard covers it — nothing but the
      // page's background sits between the composer and the keys.
      const EASED = "height 0.25s ease-out, top 0.25s ease-out";
      treeContainer.style.transition = EASED;
      // The surface keeps running on under the keyboard: its content lays
      // out above the keys (the keyboard's height is bottom padding), and a
      // bottom `.safeAreaInset` reaches down into that padding, so what
      // scrolls under the composer carries on behind the keyboard, as on
      // an iPhone, instead of the page's plain ground.
      treeContainer.style.boxSizing = "border-box";
      // A Home Screen web app that draws under the status bar is told a
      // viewport short by the status bar's height (iOS 26: innerHeight 812
      // on an 874pt screen, leaving a blank strip at the bottom); the large
      // viewport unit still measures the whole screen.
      const screenProbe = document.createElement("div");
      screenProbe.style.cssText = "position:absolute;top:0;left:0;width:0;height:100lvh;visibility:hidden;pointer-events:none";
      document.body.appendChild(screenProbe);
      const pageHeight = () => navigator.standalone === true
        ? Math.max(window.innerHeight, Math.round(screenProbe.getBoundingClientRect().height))
        : window.innerHeight;
      // The page's height with no keyboard: the keyboard is measured
      // against it, not against innerHeight, which on an iPhone shrinks
      // with the visual viewport when the keyboard comes up (the simulator's
      // doesn't) — measured that way the keyboard came out as nothing, and
      // the composer stayed behind it.
      const editing = () => {
        const active = document.activeElement;
        return !!active && (active.tagName === "INPUT" || active.tagName === "TEXTAREA" || active.isContentEditable);
      };
      let restHeight = pageHeight();
      // Document scrolling (documentScroll) holds only while the page is
      // phone-width, as the renderer's own test (isDesktop) has it: a wide
      // page keeps the fixed, clipped surface its desktop layout needs.
      // The mode follows the window across that line.
      let inDocument = null;
      const surface = treeContainer.style.cssText;
      const applyMode = () => {
        const next = documentScroll && window.innerWidth < 700;
        if (next === inDocument) return;
        inDocument = next;
        document.documentElement.classList.toggle("iso-document", next);
        if (next) {
          // The surface runs on as tall as its content (the page scrolls,
          // not the surface); its chrome is fixed or sticky, so the browser
          // itself keeps a focused field above the keyboard.
          treeContainer.style.cssText = "position:absolute;left:0;right:0;top:0;overflow:visible;display:flex;flex-direction:column;min-height:100%";
          treeContainer.dataset.isoDocument = "1";
        } else {
          treeContainer.style.cssText = surface;
          treeContainer.style.transition = EASED;
          treeContainer.style.boxSizing = "border-box";
          delete treeContainer.dataset.isoDocument;
        }
        fit();
      };
      // The easing is the keyboard's and the browser's bars': a page of another
      // width (a phone turned, a window resized) has its new height at once.
      let width = window.innerWidth, turned = -Infinity;
      const fit = () => {
        if (window.innerWidth !== width) { width = window.innerWidth; turned = performance.now(); }
        if (inDocument) {
          // Only the home indicator's inset, dropped while a field is focused.
          treeContainer.style.setProperty("--iso-safe-bottom", editing() ? "0px" : "env(safe-area-inset-bottom, 0px)");
          return;
        }
        if (!editing()) restHeight = pageHeight();
        const keyboard = Math.max(0, Math.round(restHeight - viewport.height - viewport.offsetTop));
        const keyboardUp = editing() && keyboard > 120;
        const lift = keyboardUp ? keyboard : 0;
        treeContainer.style.transition = performance.now() - turned < 500 ? "none" : EASED;
        const full = keyboardUp ? Math.round(viewport.height) : Math.max(Math.round(viewport.height), pageHeight());
        treeContainer.style.top = `${Math.max(0, viewport.offsetTop)}px`;
        treeContainer.style.height = `${full + lift}px`;
        treeContainer.style.bottom = "auto";
        treeContainer.style.paddingBottom = `${lift}px`;
        treeContainer.style.setProperty("--iso-keyboard", `${lift}px`);
        treeContainer.style.setProperty("--iso-safe-bottom", keyboardUp ? "0px" : "env(safe-area-inset-bottom, 0px)");
        if (window.scrollY) window.scrollTo(0, 0);
      };
      viewport.addEventListener("resize", fit);
      viewport.addEventListener("scroll", fit);
      // A field gaining or losing focus changes what the viewport means.
      document.addEventListener("focusin", () => setTimeout(fit, 0));
      document.addEventListener("focusout", () => setTimeout(fit, 0));
      window.addEventListener("resize", applyMode);
      applyMode();
      // The page runs the whole screen too, so nothing clips the surface
      // at the short viewport's edge.
      if (navigator.standalone === true) {
        document.documentElement.style.height = "100lvh";
        document.body.style.height = "100lvh";
      }
      fit();
    }
    // DOM-path `Map` host views: the wasm module draws real SwiftMap tiles
    // (when swift_map is linked, `--config=map`) into the page canvas through
    // Isomer Metal's WebGPU executor; the canvas is parked INSIDE the map
    // element so later ZStack layers (the map's DOM controls) stack above
    // it. One live map surface at a time — matching the one page canvas.
    mapSurface = {
      el: null,
      node: null,
      starting: false,
      stopped: false,
      detachTimer: 0,
      // Once WebGPU is unavailable or lost, draw maps as images on this page.
      images: null,
      attach(el, node) {
        if (this.images) {
          this.images.attach(el, node);
          return;
        }
        if (el) {
          clearTimeout(this.detachTimer);
          this.node = node;
          if (el !== this.el) {
            this.el = el;
            this.stopped = false;
            canvas.style.cssText =
              "position:absolute;inset:0;width:100%;height:100%;display:block";
            el.appendChild(canvas);
          }
          this.draw();
        } else {
          // React re-runs ref callbacks (null, then the element) on every
          // render; only a real unmount — no synchronous re-attach — should
          // reclaim the canvas.
          // Loss before that timer fires must not start tiles for a removed map.
          this.node = null;
          this.detachTimer = setTimeout(() => {
            this.el = null;
            canvas.remove();
            canvas.style.display = "none";
          }, 0);
        }
      },
      async ensure() {
        if (gpuHost || this.starting) return;
        this.starting = true;
        try {
          // Tiles ride the image machinery (imageInfo/rasterize), which the
          // DOM path otherwise never needs — create it with the surface.
          if (!raster) {
            raster = createRasterHost({
              scale: window.devicePixelRatio || 1,
              invalidate: () => scheduleRender(),
            });
          }
          await parts?.all; // a map's own code
          if (disposed || !this.el || this.stopped) return;
          await ensureMetalHost();
          this.draw();
        } catch (err) {
          if (disposed || this.stopped) return;
          // No WebGPU (an iPhone before iOS 26): the page draws the maps as
          // images instead, for as long as it is open.
          console.warn("[map] WebGPU unavailable, drawing the tiles as images:", err);
          this.useImages();
        } finally {
          this.starting = false;
        }
      },
      useImages() {
        const { el, node } = this;
        clearTimeout(this.detachTimer);
        this.el = this.node = null;
        canvas.remove();
        canvas.style.display = "none";
        this.images = createMapSurface({ tiles: new URLSearchParams(location.search).get("ISO_MAP_TILES") || undefined });
        if (el && node) this.images.attach(el, node);
      },
      draw() {
        if (disposed || this.stopped || gpuHost?.stopped || this.images || !this.el || !this.node || !bridge) return;
        if (!gpuHost) {
          this.ensure();
          return;
        }
        const rect = this.el.getBoundingClientRect();
        if (rect.width < 2 || rect.height < 2) return;
        const scale = window.devicePixelRatio || 1;
        const w = Math.max(1, Math.round(rect.width * scale));
        const h = Math.max(1, Math.round(rect.height * scale));
        if (canvas.width !== w) canvas.width = w;
        if (canvas.height !== h) canvas.height = h;
        const p = this.node.params || {};
        bridge.isoMapSurfaceRender(
          this.node.edit || "map", this.node.v || "",
          p.annotations || "", p.polygons || "", p.polylines || "",
          rect.width, rect.height);
      },
    };
    // DOM-path `MetalView`s: each a canvas of its own, a surface of the
    // page's Metal executor, asked for a frame every animation frame while
    // mounted (`isoMetalViewFrame`), as an MTKView draws by default.
    metalViews = {
      views: new Map(),
      release(view) {
        if (view.frame != null) cancelAnimationFrame(view.frame);
        view.frame = null;
        // Surface numbers are local to the host that issued them.
        if (view.surface && !view.owner.stopped) view.owner.removeSurface(view.surface);
        view.surface = 0;
        view.owner = null;
      },
      stop() {
        // Keep mounted entries until the DOM detaches them. Updating the
        // same canvas must not silently start it on a replacement host.
        for (const view of this.views.values()) this.release(view);
      },
      detach(view) {
        if (this.views.get(view.token) !== view) return;
        clearTimeout(view.detachTimer);
        this.views.delete(view.token);
        this.release(view);
        // The new tree's handlers are installed before its DOM commits.
        // An old edit ID can now belong to a different view.
        if (bridge.isoMetalViewUnmount) bridge.isoMetalViewUnmount(view.token);
        else view.send("gone"); // older bridges
      },
      attach(el, token, send) {
        if (disposed) return;
        const existing = this.views.get(token);
        if (el) {
          if (existing) {
            clearTimeout(existing.detachTimer);
            if (existing.el === el) {
              existing.send = send;
              return;
            }
            // A new canvas for the same token still needs its Swift entry.
            this.release(existing);
          }
          const view = { el, token, send, owner: null, surface: 0, frame: null, detachTimer: 0 };
          this.views.set(token, view);
          this.start(view);
        } else if (existing) {
          // React re-runs ref callbacks (null, then the element) on every
          // render: only a real unmount lets the view go.
          existing.detachTimer = setTimeout(() => this.detach(existing), 0);
        }
      },
      async start(view) {
        let owner;
        try {
          owner = await ensureMetalHost();
        } catch (err) {
          if (!disposed) console.warn("[metal] WebGPU unavailable — MetalView not drawn:", err);
          return;
        }
        const live = () => !disposed && !owner.stopped && gpuHost === owner && this.views.get(view.token) === view;
        if (!live()) return;
        view.owner = owner;
        const tick = () => {
          if (!live()) return;
          // MetalView's maximumDisplayScale, when it has one.
          const maximum = Number(view.el.dataset.maximumScale) || 0;
          const scale = Math.min(window.devicePixelRatio || 1, maximum || Infinity);
          const rect = view.el.getBoundingClientRect();
          const w = Math.max(1, Math.round(rect.width * scale));
          const h = Math.max(1, Math.round(rect.height * scale));
          if (view.el.width !== w) view.el.width = w;
          if (view.el.height !== h) view.el.height = h;
          if (!view.surface) view.surface = owner.addSurface(view.el, maximum);
          else owner.setMaximumScale(view.surface, maximum);
          if (!view.surface || !live()) return;
          bridge.isoMetalViewFrame(view.token, view.surface);
          if (live()) view.frame = requestAnimationFrame(tick);
        };
        view.frame = requestAnimationFrame(tick);
      },
    };
    reactTree = createDOMTreeRenderer({
      container: treeContainer,
      sendEvent: hostEvent,
      sendKey: (id, value) => bridge.isoKeyEvent(id, value),
      mapSurface,
      metalViews,
      documentScroll,
      // The guest's files, for what the page shows of them (a video of a
      // file URL); open by the time a frame names one.
      readFile: (path) => appFiles?.read(path) ?? null,
    });
    // Event injection for headless smoke tests (cf. __isoHostViews).
    window.__isoSendEvent = (id, value) => bridge.isoHostEvent(id, value);
  }

  let renderFrame = 0;
  function scheduleRender() {
    if (disposed || renderFrame) return;
    renderFrame = requestAnimationFrame(() => {
      renderFrame = 0;
      if (disposed) return;
      const start = performance.now();
      bridge.isoRender();
      frameMs += performance.now() - start;
    });
  }

  // A reader's tap renders what it changed before its event returns, not a
  // frame later: what that frame presents may be something only the
  // reader's gesture can open (a file picker: Safari opens one from
  // `input.click()` only while the click is being dispatched). What the
  // page reports of that frame as it mounts (the sizes of its geometry
  // readers: a list can have dozens) is rendered together in one more, and
  // what that one reports by the next frame: a render for each report would
  // hold the page up for as many.
  let renderingInGesture = false;
  const GESTURES = new Set(["click", "pointerup", "touchend", "keydown", "keyup"]);
  function hostEvent(id, value) {
    bridge.isoHostEvent(id, value);
    const event = window.event;
    if (renderingInGesture || !event || !event.isTrusted || !GESTURES.has(event.type)) return;
    renderingInGesture = true;
    try {
      for (let pass = 0; renderFrame && pass < 2; pass += 1) {
        cancelAnimationFrame(renderFrame);
        renderFrame = 0;
        bridge.isoRender();
      }
    } finally { renderingInGesture = false; }
  }


  // A fresh control per focus prevents a delayed blur or focus from
  // affecting the next field. Set password mode before assigning its value.
  let disposed = false;
  const lifetime = new AbortController();
  function listen(target, type, listener, options) {
    target.addEventListener(type, listener, { ...options, signal: lifetime.signal });
  }
  let textOverlay = null;
  function hideTextOverlay() {
    const input = textOverlay;
    if (!input) return;
    textOverlay = null;
    if (window.__isoTextOverlay === input) window.__isoTextOverlay = null;
    input.value = "";
    input.remove();
  }
  function colorTextOverlay() {
    if (!textOverlay) return;
    textOverlay.style.background = darkMode ? "#1c1c1e" : "#fff";
    textOverlay.style.color = darkMode ? "rgba(255,255,255,0.92)" : "rgba(0,0,0,0.85)";
  }
  function showTextOverlay(text, x, y, w, h, fontSize, secure, multiline, mono, drawn) {
    if (disposed) return;
    hideTextOverlay();
    const editor = multiline && !secure;
    const input = document.createElement(editor ? "textarea" : "input");
    if (!editor) input.type = secure ? "password" : "text";
    if (secure || mono) {
      input.spellcheck = false;
      input.autocapitalize = "off";
      input.autocomplete = "off";
      input.setAttribute("autocorrect", "off");
    }
    // A project can move between the shell and a full-screen cover. Its
    // editor must follow its canvas, including the cover's stacking context.
    const bounds = project ? { left: canvas.offsetLeft, top: canvas.offsetTop } : canvas.getBoundingClientRect();
    Object.assign(input.style, {
      position: project ? "absolute" : "fixed", boxSizing: "border-box", resize: "none", zIndex: "10",
      border: "2px solid #0088ff", borderRadius: "6px", outline: "none",
      padding: editor ? "6px 7px" : "0 7px",
      fontFamily: mono ? "ui-monospace, monospace" : "system-ui, sans-serif",
      fontSize: `${fontSize}px`, width: `${w}px`, height: `${h}px`,
      left: `${bounds.left + x}px`, top: `${bounds.top + y}px`,
    });
    if (drawn) {
      input.style.opacity = "0";
      input.style.pointerEvents = "none";
    }
    input.addEventListener("compositionstart", () => { input.isComposing = true; });
    input.addEventListener("compositionend", () => { input.isComposing = false; });
    textOverlay = window.__isoTextOverlay = input;
    colorTextOverlay();
    input.value = shownText(text, editor);
    // The text itself, which the control may not hold (field_text.js).
    input.fieldText = text;
    let newline = "";
    function reportSelection() {
      if (input !== textOverlay) return;
      const start = input.selectionStart, end = input.selectionEnd;
      if (start == null || (start === input.reportedStart && end === input.reportedEnd)) return;
      input.reportedStart = start;
      input.reportedEnd = end;
      bridge.isoTextSelectionChanged(textOffset(input.fieldText, editor, start), textOffset(input.fieldText, editor, end));
    }
    // Some engines only send selectionchange to the document. Read
    // keyboard and pointer results after the control has handled them.
    for (const name of ["selectionchange", "select", "keyup", "pointerup"]) {
      input.addEventListener(name, reportSelection);
    }
    input.addEventListener("input", () => {
      if (input !== textOverlay) return;
      newline = lineBreak(input.fieldText) || newline;
      input.fieldText = editedText(input.fieldText, editor, input.value, newline);
      bridge.isoTextChanged(input.fieldText);
      input.reportedStart = input.reportedEnd = undefined;
      reportSelection();
    });
    input.addEventListener("keydown", (event) => {
      if (input === textOverlay && !editor && event.key === "Enter" && !event.isComposing) {
        bridge.isoTextSubmitted();
      }
    });
    input.addEventListener("blur", () => {
      if (input !== textOverlay) return;
      hideTextOverlay();
      bridge.isoTextEnded();
    });
    (project ? canvas.parentElement : document.body).appendChild(input);
    // A programmatic focus can also start outside a pointer handler.
    requestAnimationFrame(() => {
      if (input === textOverlay && document.activeElement !== input) input.focus();
    });
  }

  // Native host views: app-authored representables (`html:<type>`, the
  // UIViewRepresentable analogue) positioned over the canvas, reconciled each
  // frame by id. Framework chrome (navbar/tabbar/search/picker/menu/date/
  // media) is drawn at the GPU layer under the MetalRenderer and built
  // from React components under the DOMRenderer — no DOM widgets here.
  const hostViews = new Map(); // id -> { el, kind }
  let darkMode = false;
  function sendHostEvent(id, value) {
    bridge.isoHostEvent(id, value);
  }
  function makeHostView(spec) {
    let el;
    if (spec.kind.startsWith("html:")) {
      el = document.createElement("input");
      el.type = spec.kind.slice(5); // e.g. "html:color" -> <input type=color>
      el.addEventListener("input", () => sendHostEvent(spec.id, el.value));
    } else {
      el = document.createElement("div");
    }
    el.style.cssText = [
      "position:fixed", "box-sizing:border-box", "z-index:9",
      "font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif",
      "font-size:15px",
    ].join(";");
    document.body.appendChild(el);
    return el;
  }
  function updateHostView(entry, spec, bounds) {
    const el = entry.el;
    el.style.left = `${bounds.left + spec.x}px`;
    el.style.top = `${bounds.top + spec.y}px`;
    el.style.width = `${spec.w}px`;
    el.style.height = `${spec.h}px`;
    if (spec.kind.startsWith("html:")) {
      if (document.activeElement !== el && el.value !== spec.value) el.value = spec.value;
    }
  }
  function removeHostView(id, entry) {
    hostViews.delete(id);
    entry.detach?.();
    entry.el.remove();
  }
  function syncHostViews(json) {
    if (disposed) return;
    if (json === "[]" && !hostViews.size) return;
    const specs = JSON.parse(json);
    // Unmount first. A replacement with a new id may reuse the same
    // named surface, and its old owner must not detach it afterwards.
    const next = new Map(specs.map(spec => [spec.id, spec]));
    for (const [id, entry] of hostViews) {
      const spec = next.get(id);
      if (!spec || spec.kind !== entry.kind || (entry.kind === "surface" && spec.value !== entry.name)) {
        removeHostView(id, entry);
      }
    }
    const bounds = canvas.getBoundingClientRect();
    for (const spec of specs) {
      let entry = hostViews.get(spec.id);
      if (!entry) {
        entry = { el: makeHostView(spec), kind: spec.kind };
        if (spec.kind === "surface") entry.name = spec.value;
        hostViews.set(spec.id, entry);
      }
      updateHostView(entry, spec, bounds);
      // Match the DOM renderer's page-owned surface contract. Mount only
      // after layout, so the guest can measure the container immediately.
      // Only the page's own app (no `project`) mounts a surface: a guest
      // project could declare a `surface` host view too (the type is public),
      // but the page's hook is the page's to call, never a guest's.
      if (spec.kind === "surface" && !entry.detach && window.isoSurfaceMount && !project) {
        const mount = window.isoSurfaceMount;
        Object.assign(entry.el.style, { display: "flex", flexDirection: "column", overflow: "hidden" });
        const send = value => {
          if (hostViews.get(spec.id) === entry) sendHostEvent(spec.id, value);
        };
        entry.detach = () => mount(entry.name, null, send);
        mount(entry.name, entry.el, send);
      }
    }
  }
  function disposeOverlays() {
    if (disposed) return;
    disposed = true;
    lifetime.abort();
    cancelAnimationFrame(renderFrame);
    renderFrame = 0;
    shakes.listen(false);
    unobserveMetal?.();
    unobserveMetal = null;
    metalHostStarting = null;
    if (metalViews) {
      for (const view of metalViews.views.values()) metalViews.detach(view);
    }
    reactTree?.unmount();
    if (mapSurface) {
      clearTimeout(mapSurface.detachTimer);
      mapSurface.images?.close();
    }
    if (!project) gpuHost?.disconnect();
    gpuHost = null;
    hideTextOverlay();
    for (const [id, entry] of hostViews) removeHostView(id, entry);
  }
  if (!project) window.__isoHostViews = hostViews; // for headless smoke tests

  // The Swift `WebHost` protocol, implemented as a plain object. Strings and
  // structs are real values; Swift retains this object through its foreign
  // proxy for the life of the app.
  const host = {
    caretPositions(text, fontSize, weight, family, design, offsets) {
      return raster?.caretPositions(text, fontSize, weight, family, design, offsets) ?? [];
    },
    measureText(text, fontSize, weight, wrapWidth, family, design) {
      if (!raster) {
        // DOMRenderer: the component system owns layout; a rough
        // estimate satisfies any stray build-time queries.
        return { width: text.length * fontSize * 0.6, height: fontSize * 1.3 };
      }
      return raster.measureText(text, fontSize, weight, wrapWidth < 0 ? null : wrapWidth, family, design);
    },
    imageInfo(source, isRemote) {
      if (!raster) return { state: 1, width: 0, height: 0 };
      // Image pixels are treated as logical points at 1x.
      return raster.imageInfo(source, isRemote);
    },
    // Drawing happens in Swift (MetalRenderer through Isomer Metal's WebGPU
    // backend); the host only supplies the services below.
    syncHostViews(viewsJSON) { syncHostViews(viewsJSON); },
    rasterize(spec) {
      return raster ? raster.rasterize(spec) : new Uint8Array(0);
    },
    beginTextInput: showTextOverlay,
    setTextSelection(text, start, end) {
      if (!textOverlay || textOverlay.isComposing) return;
      const editor = textOverlay.localName === "textarea";
      const shown = shownText(text, editor);
      if (textOverlay.value !== shown) textOverlay.value = shown;
      textOverlay.fieldText = text;
      textOverlay.setSelectionRange(shownOffset(text, editor, start), shownOffset(text, editor, end));
      // If the next key returns to the last reported range, it is still
      // a change from this programmatic move. Some browsers only give us keyup.
      textOverlay.reportedStart = textOverlay.selectionStart;
      textOverlay.reportedEnd = textOverlay.selectionEnd;
    },
    endTextInput() { hideTextOverlay(); },
    scheduleRender() { scheduleRender(); },
    setColorScheme(dark) {
      darkMode = dark;
      if (project) { colorTextOverlay(); return; }
      // Makes native form controls (<select>/<input>) and scrollbars adapt.
      document.documentElement.style.colorScheme = darkMode ? "dark" : "light";
      // The window background behind the tree: the self-drawing renderers
      // paint Color.windowBackground themselves; under a component-system
      // renderer the PAGE is that surface, so mirror the same values
      // (light #ffffff / dark 0.07,0.07,0.08). Driven from here — not a CSS
      // media query — so an in-app .preferredColorScheme override matches too.
      document.body.style.background = darkMode ? "rgb(18, 18, 20)" : "#ffffff";
      colorTextOverlay();
    },
    now() { return performance.now() / 1000; },
    log(message) { console.log("[swiftui]", message); },
    openURL(url) {
      // A `Link` pressed to an address on the page's own site is followed as
      // the page's links are, in this tab; an app that is a part of someone
      // else's page doesn't take the page away.
      if (!project && !embedded && reactTree?.following === url && onThisSite(url)) window.location.assign(url);
      // A project's own (project_renderer.js) is a guest's.
      else if (!project) window.open(url, "_blank");
      else if (guestLink(url)) window.open(url, "_blank", "noopener");
    },
    // Generic platform-configuration channel (window title, platform
    // modifiers). Unknown keys are ignored by design.
    platformCommand(key, value) {
      // `UIPasteboard.general.string = …`: the page's clipboard. Called from
      // the tap's own event dispatch, so the browser counts it as the
      // reader's gesture; the textarea route is for browsers without the
      // async API (or refusing it outside a secure context).
      if (key === "copy") { copyText(value); return; }
      // `.sensoryFeedback`: a vibration, where the browser has one.
      if (key === "haptic") { playHaptic(value); return; }
      // `.onShake`: the accelerometer on while a view has one.
      if (key === "shake") { shakes.listen(value === "1"); return; }
      // `ShareLink`: the system's share sheet where the browser has one
      // (a phone's), else the text to the clipboard.
      if (key === "share") {
        if (navigator.share) navigator.share({ text: value }).catch(() => {});
        else copyText(value);
        return;
      }
      // An embedded surface must not reconfigure the host page.
      if (embedded) return;
      if (key === "nextRenderer" && preference && (value === "component" || value === "metal")) {
        try { preference.storage.setItem(rendererPreferenceKey, value); }
        catch (error) { console.warn("Could not save renderer choice", error); }
        return;
      }
      if (key === "windowTitle") document.title = value;
      // `.preferredColorScheme`: the page is the app's window, so it takes
      // the app's scheme over the system's, and gives it back for "".
      if (key === "preferredColorScheme") {
        setPageScheme(value);
        darkMode = pageDark();
        colorTextOverlay();
      }
      // A page hook for app-specific commands (`platformCommand("splash",
      // "demo:2048", on: .wasm)` → the page runs the demo).
      if (typeof window.isoPlatformCommand === "function") window.isoPlatformCommand(key, value);
    },
    epochMillis() { return Date.now(); },
    registerImage(source, bytes) {
      registerImageBytes(source, bytes);
      // Nodes drawn by this source render again with its new bytes (none: the
      // app let go of it, and no node shows it).
      if (bytes?.length && reactTree) reactTree.invalidate();
    },
    renderTree(tree) {
      if (disposed) return;
      // Each buffer is a tree.proto `Patch` — the only wire format — applied in
      // arrival order to the retained plain-object tree the React interpreter
      // walks (the first patch after start is a full-tree op at "n").
      // An op that only moves or fades a node is written to its element
      // here (the renderer's layers), and an unchanged tree renders nothing.
      const start = performance.now();
      retainedTree = applyPatch(retainedTree, tree, reactTree ? reactTree.layers : null);
      // At once under a prebuilt screen, so what it uncovers is drawn.
      reactTree.render(retainedTree, renderingInGesture || prebuilt.length > 0);
      hostMs += performance.now() - start;
      // A mounted map redraws with every tree frame (camera moves arrive as
      // new frames; tile completions schedule one through the image drain).
      if (mapSurface && mapSurface.el) mapSurface.draw();
    },
  };

  // The optional project module supplies a bridge on the existing device.
  // It owns the surface and the resize observer, including teardown.
  if (project) {
    try {
      useMetalHost(project.executor);
      bridge = project.create(host);
      connectInput();
      // The shell's own watch comes first: a project reads the scale it set.
      watchDisplayScale(() => bridge.isoResize(canvas.clientWidth, canvas.clientHeight), lifetime.signal);
      return { bridge, disposeOverlays };
    } catch (error) {
      disposeOverlays();
      throw error;
    }
  }

  // A `bundle` (bytes from a BundleProvider) takes precedence over `wasmURL`
  // (a plain packaged URL) — the two entry points into the same reactor.
  const module = bundle
    ? await WebAssembly.compile(bundle.wasm ?? bundle)
    : await WebAssembly.compileStreaming(fetch(wasmURL));
  // The guest's Foundation reads and writes the app's files through WASI
  // (file_system.js); a page's own overrides go on top.
  const files = await filesOpening;
  appFiles = files;
  await fontsLoading;
  // The page's ISO_ query parameters are the guest's ISO_ environment, as a
  // native host's process environment is: the launch hooks
  // (`?ISO_OPEN_APP=todo`).
  const launchEnvironment = Object.fromEntries(
    [...new URLSearchParams(location.search)].filter(([key]) => key.startsWith("ISO_")));
  const bundleInfo = { ISOMER_BUNDLE_IDENTIFIER: bundleIdentifier, ISOMER_BUNDLE_NAME: bundleName,
                       ISOMER_BUNDLE_SHORT_VERSION: bundleVersion, ISOMER_BUNDLE_VERSION: bundleBuild };
  const environment = { ...launchEnvironment, ...Object.fromEntries(Object.entries(bundleInfo).filter(([, value]) => value)) };
  if (preference) {
    environment.ISOMER_COMPONENT_RENDERER = "DOM";
    environment.ISOMER_RENDERER_ACTIVE = dom ? "DOM" : "MetalRenderer";
    environment.ISOMER_RENDERER_NEXT = preference.next;
  }
  const wasiWithFiles = (getMemory, builtins) => ({
    ...files.wasi(getMemory, builtins, { environment }),
    ...(typeof wasi === "function" ? wasi(getMemory, builtins) : (wasi || {})),
  });
  // A module in parts (split_module.js): what its first screen runs is here.
  // The rest comes behind it, unless this isn't that screen (another
  // renderer, an address that opens the app elsewhere) or the page was loaded
  // again for want of a part.
  parts = moduleParts(module, bundle ? bundle.url : wasmURL);
  parts?.begin();
  // `URLSession` over the page's fetch and WebSocket (network.js), and
  // CoreLocation over its Geolocation (location.js): isoStart installs them
  // before the app's @main runs.
  bridge = await load(module, {
    dependencies: {
      ...browserNetworkHosts(Dependencies, { fetch: sendRequest, WebSocket: PageWebSocket }),
      ...browserLocationHost(Dependencies, () => bridge),
      ...dependencies,
    },
    wasi: wasiWithFiles,
    // The reactor's bytes or URL: a threaded one's shared memory is made to
    // its import's limits.
    threads: { source: bundle ? (bundle.wasm ?? bundle) : wasmURL, ...threads },
    parts,
  });
  parts?.broken.then(() => silence(bridge));
  if (parts && !(!parts.isCautious && dom && prebuilt.length && document.documentElement.dataset.isoLive === undefined)) await joinParts(parts);
  if (gpuHost) {
    useMetalHost(gpuHost);
  }
  // Device pixels per point: the GPU renderer's clips, and `\.displayScale`.
  bridge.isoSetDisplayScale(window.devicePixelRatio || 1);

  function resizeBacking() {
    if (!gpuHost) return;
    const scale = window.devicePixelRatio || 1;
    canvas.width = Math.max(1, Math.round(canvas.clientWidth * scale));
    canvas.height = Math.max(1, Math.round(canvas.clientHeight * scale));
  }

  resizeBacking();
  watchDisplayScale((scale) => {
    raster?.setScale(scale); // text, symbols and pictures
    bridge.isoSetDisplayScale(scale);
    if (dom) return;
    resizeBacking();
    bridge.isoResize(canvas.clientWidth, canvas.clientHeight);
  }, lifetime.signal);
  // System appearance: report `prefers-color-scheme` BEFORE the first frame,
  // so a dark-mode user never sees a light flash.
  const darkQuery = window.matchMedia("(prefers-color-scheme: dark)");
  bridge.isoSetColorScheme(darkQuery.matches);
  // And the system's Reduce Motion, for `accessibilityReduceMotion`.
  const motionQuery = window.matchMedia("(prefers-reduced-motion: reduce)");
  bridge.isoSetReduceMotion(motionQuery.matches);
  // Runs the app's @main (installing the App) and starts the runtime with
  // this host object under the chosen renderer binding.
  // Size from the mount surface (an embedded container or the full page).
  bridge.isoStart(
    host, rendererName,
    canvas.clientWidth || window.innerWidth, canvas.clientHeight || window.innerHeight);
  // The GPU renderer draws on the canvas: its frames don't wait.
  if (!dom) dropPrebuilt();

  // Scene lifecycle: page visibility maps to `@Environment(\.scenePhase)`.
  listen(document, "visibilitychange", () => {
    bridge.isoSetScenePhase(document.hidden ? "background" : "active");
  });
  // System appearance changes: live on every OS/browser toggle (the initial
  // value was reported before isoStart above).
  listen(darkQuery, "change", (event) => {
    bridge.isoSetColorScheme(event.matches);
  });
  listen(motionQuery, "change", (event) => {
    bridge.isoSetReduceMotion(event.matches);
  });
  // `.onOpenURL`: the launch URL, plus any the host page dispatches later via
  // `window.dispatchEvent(new CustomEvent("iso:openurl", { detail: url }))`.
  bridge.isoOpenURL(window.location.href);
  if (prebuilt.length) settlePrebuilt();
  // Once the browser has painted that screen; the parts nothing has asked for
  // after what the app loads as it starts, or after eight seconds.
  if (parts && !parts.isWhole) {
    const until = performance.now() + 8000;
    const loaded = async () => {
      while (ownLoads > 0 && performance.now() < until) await new Promise((done) => setTimeout(done, 50));
    };
    joinParts(parts, new Promise((shown) => requestAnimationFrame(() => setTimeout(shown, 0))), loaded);
  }
  listen(window, "iso:openurl", (event) => {
    if (event.detail) bridge.isoOpenURL(String(event.detail));
  });

  if (dom) {
    listen(window, "resize", () => {
      bridge.isoResize(window.innerWidth, window.innerHeight);
    });
    return { bridge, container: treeContainer, ensureMetalHost, disposeOverlays };
  }

  function connectInput() {
    const localPoint = (event) => {
      const rect = canvas.getBoundingClientRect();
      return [event.clientX - rect.left, event.clientY - rect.top];
    };
    listen(canvas, "pointerdown", (event) => {
      // Dragging an exclusion changes the layout, not the DOM focus. Let
      // Runtime decide on pointer-up whether the editor should resign.
      if (textOverlay?.style.pointerEvents === "none" && event.cancelable) event.preventDefault();
      // Synthetic events (tests) carry pointer ids the browser doesn't own.
      try { canvas.setPointerCapture(event.pointerId); } catch (_) {}
      bridge.isoPointerEvent(event.pointerType === "mouse" ? 4 : 0, ...localPoint(event));
    });
    listen(canvas, "pointermove", (event) => {
      bridge.isoPointerEvent(2, ...localPoint(event));
    });
    listen(canvas, "pointerup", (event) => {
      const previous = textOverlay;
      bridge.isoPointerEvent(1, ...localPoint(event));
      // Focus after the Swift call returns so blur handlers can reenter the
      // bridge, but still inside the tap that authorizes a software keyboard.
      if (textOverlay && textOverlay !== previous) textOverlay.focus();
    });
    listen(canvas, "pointercancel", (event) => {
      bridge.isoPointerEvent(3, ...localPoint(event));
    });
    listen(canvas, "wheel", (event) => {
      event.preventDefault();
      bridge.isoWheelEvent(...localPoint(event), event.deltaX, event.deltaY);
    }, { passive: false });
  }
  connectInput();
  listen(window, "resize", () => {
    resizeBacking();
    bridge.isoResize(canvas.clientWidth, canvas.clientHeight);
  });

  return { bridge, disposeOverlays, ensureMetalHost, signal: lifetime.signal };
}

// Incremental adoption (Level 3): mount a Isomer surface inside an
// existing web page — the web analogue of dropping a `UIHostingController`'s
// view into a UIKit hierarchy. Boots the runtime into the host-provided
// `container` (the Swift side decides the root via its `@main` App or a
// `IsomerHostingController`) under the chosen renderer: "dom" builds
// DOM components inside the container; "webGPU" draws into a
// canvas that fills it. Container resizes re-lay-out the embedded view
// independently of the window. Returns { bridge, unmount }.
export async function mountIsomer(container, { wasmURL, bundle, renderer = "webGPU", dependencies = {}, wasi = undefined, bundleIdentifier = undefined, fetch = undefined, WebSocket = undefined } = {}) {
  // The react tree / host-view overlays anchor to the container.
  if (getComputedStyle(container).position === "static") {
    container.style.position = "relative";
  }
  const canvas = document.createElement("canvas");
  canvas.style.cssText = "width:100%;height:100%;display:block;touch-action:none";
  container.appendChild(canvas);

  const { disposeOverlays, signal, ...result } = await boot({
    canvas, wasmURL: bundle ? undefined : (wasmURL || "./app.wasm"),
    bundle, rendererName: renderer, embedded: true, dependencies, wasi, bundleIdentifier, fetch, WebSocket,
  }).catch(error => {
    canvas.remove();
    throw error;
  });

  if (!isDOMRenderer(renderer) && !signal.aborted && typeof ResizeObserver !== "undefined") {
    const observer = new ResizeObserver(() => {
      if (signal.aborted) return;
      const scale = window.devicePixelRatio || 1;
      canvas.width = Math.max(1, Math.round(canvas.clientWidth * scale));
      canvas.height = Math.max(1, Math.round(canvas.clientHeight * scale));
      result.bridge.isoResize(canvas.clientWidth, canvas.clientHeight);
    });
    observer.observe(container);
    signal.addEventListener("abort", () => observer.disconnect(), { once: true });
    result.disconnect = () => observer.disconnect();
  }

  result.unmount = () => {
    // Native controls and guest surfaces live outside the canvas container.
    disposeOverlays?.();
    if (result.disconnect) result.disconnect();
    if (result.container) result.container.remove();
    canvas.remove();
  };
  return { ...result, canvas };
}
