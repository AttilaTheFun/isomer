// A worker of prerender.mjs: an app's first screen in one window (at as many
// widths as widths.mjs asks for) and one appearance, as the page's own code draws
// it. The app is the site's wasm, its
// bindings and renderer the site's modules; the host below stands in for
// boot.js's. Nothing here reaches the network but the site's own files, read
// from its directory, and storage is empty, as it is for a visitor's first
// time.
import { readFile, writeFile } from "node:fs/promises";
import { join, resolve, sep } from "node:path";
import { pathToFileURL } from "node:url";
import { parentPort, workerData } from "node:worker_threads";
import { PageNode } from "./document.mjs";
import { asCanvas } from "./gpu.mjs";
import { standInLocation } from "./location.mjs";
import { pageOptions } from "./page_options.mjs";
import { drawings } from "./widths.mjs";

const { site, module, wasm, modules, stamp, environment, address, width, height, widths, dark, profile, script } = workerData;

const body = new PageNode("body"), head = new PageNode("head"), documentElement = new PageNode("html");
const withID = (node, id) => node.id === id ? node
  : node.childNodes.reduce((found, child) => found ?? withID(child, id), null);
const nothing = () => {};
const define = (name, value) => Object.defineProperty(globalThis, name, { value, configurable: true, writable: true });
define("document", {
  body, head, documentElement, readyState: "complete", visibilityState: "visible", activeElement: null, title: "",
  createElement: (name) => new PageNode(name),
  createElementNS: (space, name) => Object.assign(new PageNode(name), { namespaceURI: space }),
  createTextNode: (text) => new PageNode("#text", String(text)),
  getElementById: (id) => withID(head, id) ?? withID(body, id),
  querySelector: () => null, querySelectorAll: () => [], addEventListener: nothing, removeEventListener: nothing,
});
define("window", globalThis);
// The site's directory, which the page's text never depends on: notes are of
// a site with one and of a site without. (Swift makes strings of over 15 bytes
// in another way: so a path that long and a short one.)
const directory = profile && dark ? "/a/site/in-a-directory/" : "/";
define("location", new URL(address, "https://prerender.invalid" + directory));
define("navigator", { platform: "", userAgent: "", language: "en-US", languages: ["en-US"], maxTouchPoints: 0 });
Object.assign(globalThis, {
  innerWidth: width, innerHeight: height, devicePixelRatio: 2, addEventListener: nothing, removeEventListener: nothing,
  matchMedia: (query) => ({
    matches: query.includes("color-scheme: dark") ? dark : false, addEventListener: nothing, removeEventListener: nothing,
  }),
  requestAnimationFrame: (run) => setTimeout(() => run(performance.now()), 0), cancelAnimationFrame: clearTimeout,
  getComputedStyle: () => new PageNode("div").style, CSS: { escape: (text) => text, supports: () => true },
  ResizeObserver: class { observe() {} unobserve() {} disconnect() {} },
  MutationObserver: class { observe() {} disconnect() {} takeRecords() { return []; } },
  IntersectionObserver: class { observe() {} unobserve() {} disconnect() {} },
});

// The addresses the site's modules import each other by, so that each is
// loaded once.
const page = (path) => import(pathToFileURL(join(site, modules, path)).href + stamp);
const { load, Dependencies } = await page("app_bridge.js");
const { applyPatch } = await page("runtime/flat_tree.js");
const { createDOMTreeRenderer } = await page("runtime/dom_renderer.js");
const { browserNetworkHosts } = await page("runtime/network.js");
const { browserLocationHost } = await page("runtime/location.js");
const { openAppFiles } = await page("runtime/file_system.js");
const { moduleParts } = await page("runtime/split_module.js");

const warn = console.warn;
console.warn = nothing; // the files are in memory here, which file_system.js warns of
const files = await openAppFiles("prerender");
console.warn = warn;

if (profile) PageNode.size = { width, height: 60 };
const container = body.appendChild(new PageNode("div"));
// What the renderer reports back of itself (its layout) is only for the run
// that notes what the app runs: the page is written without a layout.
const metalViews = new Map(); // the screen's MetalViews, by token
const renderer = createDOMTreeRenderer({
  container, sendEvent: (id, value) => { if (profile) bridge.isoHostEvent(id, value); },
  metalViews: profile ? { attach: (element, token) => { if (element) metalViews.set(token, element); } } : null,
});
let tree = null, title = "", frameWanted = false;
const host = {
  caretPositions: () => [],
  measureText: (text, size) => ({ width: text.length * size * 0.6, height: size * 1.3 }),
  imageInfo: () => ({ state: 1, width: 0, height: 0 }),
  rasterize: () => new Uint8Array(0),
  syncHostViews: nothing, beginTextInput: nothing, setTextSelection: nothing, endTextInput: nothing,
  scheduleRender() { frameWanted = true; }, setColorScheme: nothing, openURL: nothing, registerImage: nothing,
  now: () => performance.now() / 1000,
  epochMillis: () => Date.now(),
  log: (message) => console.error("[app]", message),
  platformCommand(key, value) { if (key === "windowTitle") title = value; },
  renderTree(bytes) {
    tree = applyPatch(tree, bytes, renderer.layers);
    if (profile) renderer.render(tree, true);
  },
};
// The site's own files, as its server would give them; `asked` until the app
// has had the answer, which the screen waits for as boot.js's does.
let asked = 0;
const TYPES = {
  css: "text/css; charset=utf-8", gif: "image/gif", html: "text/html; charset=utf-8", jpeg: "image/jpeg", jpg: "image/jpeg",
  js: "application/javascript; charset=utf-8", json: "application/json; charset=utf-8", png: "image/png", svg: "image/svg+xml",
  txt: "text/plain; charset=utf-8", wasm: "application/wasm", webp: "image/webp", xml: "application/xml",
};
async function ownFile(address) {
  const url = new URL(address, location);
  if (url.origin !== location.origin) throw new TypeError("no network while the site is built");
  asked += 1;
  try {
    const own = url.pathname.startsWith(directory) ? url.pathname.slice(directory.length) : "..";
    const path = resolve(site, "./" + decodeURIComponent(own));
    if (path !== site && !path.startsWith(site + sep)) return new Response(null, { status: 404 });
    const bytes = await readFile(path).catch(() => null);
    return new Response(bytes, { status: bytes ? 200 : 404, headers: bytes ? {
      "content-type": TYPES[url.pathname.split(".").pop().toLowerCase()] ?? "application/octet-stream",
      "content-length": String(bytes.length), "cache-control": "max-age=600", etag: '"1"',
      "last-modified": "Thu, 01 Jan 2026 00:00:00 GMT", vary: "Accept-Encoding",
    } : {} });
  } finally {
    // The answer's bytes are read, and the app told, a few turns later.
    setTimeout(() => { asked -= 1; }, 20);
  }
}
class RefusedSocket { constructor() { throw new Error("no network while the site is built"); } }

// Its other parts, where the site has it in parts already (tools/wasm/split).
const inParts = moduleParts(module, pathToFileURL(resolve(site, wasm)).href, {
  compile: async (url) => WebAssembly.compile(await readFile(new URL(url))),
});
let instance = null;
const parts = {
  imports: inParts?.imports ?? {},
  attach(started) { instance = started; inParts?.attach(started); },
};
const place = standInLocation();
// For a module that notes what it runs: what the page boots its app with.
const booted = profile ? await pageOptions(pathToFileURL(script).href) : {};

const bridge = await load(module, {
  dependencies: {
    ...(Dependencies && browserNetworkHosts(Dependencies, { fetch: ownFile, WebSocket: RefusedSocket })),
    ...(Dependencies && browserLocationHost(Dependencies, () => bridge, place.options)),
    ...booted.dependencies,
  },
  wasi: (getMemory, builtins) => files.wasi(getMemory, builtins, { environment: { ...environment, ...booted.environment } }),
  parts,
});
await inParts?.join();
bridge.isoSetDisplayScale(devicePixelRatio);
bridge.isoSetColorScheme(dark);
bridge.isoSetReduceMotion(false);
bridge.isoStart(host, "dom", width, height);
// The page's address, as boot.js gives it, and the frames that follow from it
// (ten at most, for an app that never stops), then those that follow from the
// site's own files it asks for: the screen boot.js waits for.
function settle() {
  for (let frame = 0; frameWanted && frame < 10; frame += 1) {
    frameWanted = false;
    bridge.isoRender();
  }
}
bridge.isoOpenURL(location.href);
async function settled(pause) {
  const start = performance.now();
  let quiet = 0;
  while (quiet < 3 && performance.now() - start < 10000) {
    settle();
    await new Promise((turn) => setTimeout(turn, pause));
    quiet = asked || frameWanted ? 0 : quiet + 1;
  }
  settle();
}
await settled(5);
if (!tree) throw new Error("the app drew nothing");
renderer.render(tree, true);

if (profile) await noteWhatRuns();

/** A few frames of each MetalView, as boot.js draws them, on a GPU that draws
 *  nothing (page_options.mjs). */
async function drawMetalViews() {
  globalThis.ResizeObserver = class {
    constructor(changed) { this.changed = changed; }
    observe(target) {
      const size = { inlineSize: target.clientWidth, blockSize: target.clientHeight };
      setTimeout(() => this.changed([{ target, contentRect: target.getBoundingClientRect(), contentBoxSize: [size] }]), 0);
    }
    unobserve() {}
    disconnect() {}
  };
  const { createIsomerMetalHost } = await page("runtime/isomer_metal_webgpu.js");
  const executor = await createIsomerMetalHost(asCanvas(new PageNode("canvas")));
  executor.connect(bridge);
  bridge.isoSetDisplayScale(devicePixelRatio);
  const surfaces = [...metalViews].map(([token, element]) => [token, executor.addSurface(asCanvas(element))]);
  for (let frame = 0; frame < 10; frame += 1) {
    for (const [token, surface] of surfaces) bridge.isoMetalViewFrame(token, surface);
    await new Promise((done) => setTimeout(done, 5));
  }
}

/** What ran, for tools/wasm/split, written by the module into memory of its
 *  own: `<profile>.first` once the first screen has settled (the work it left
 *  for after its first frame, whose own frames follow), `<profile>.next` once
 *  everything on it has been used. */
async function noteWhatRuns() {
  const { memory, __write_profile: write } = instance.exports;
  const note = async (name) => {
    const at = memory.buffer.byteLength, size = write(at, 0);
    memory.grow(Math.ceil(size / 65536));
    write(at, size);
    await writeFile(`${profile}.${name}`, new Uint8Array(memory.buffer, at, size));
  };
  const turns = async (count) => {
    for (let turn = 0; turn < count; turn += 1) {
      await new Promise((done) => setTimeout(done, turn < 5 ? 0 : 10));
      if (frameWanted) { frameWanted = false; bridge.isoRender(); }
    }
  };
  try {
    await turns(30);
    // A browser that knows the visitor's answer about location says so as the
    // page starts, to every app: what hears it is in the first part, or the
    // page would wait for another. An app that uses location gets it at once.
    for (const state of ["granted", "denied", "prompt"]) {
      place.answer(state);
      await turns(15);
    }
    // What Swift's tasks do only at some timings (swift_ffi's
    // TaskRehearsal.swift): a page may need any of it as it starts.
    const rehearse = instance.exports.swift_ffi_task_rehearse;
    if (rehearse) {
      rehearse(1);
      for (let turn = 0; turn < 100 && !rehearse(0); turn += 1) await turns(6);
      if (!rehearse(0)) throw new Error("the app's tasks never ended their rehearsal");
    }
  } finally {
    await note("first");
  }
  const nodes = [];
  (function each(node) { nodes.push(node); for (const child of node.ch ?? []) each(child); })(tree);
  try {
    if (metalViews.size) await drawMetalViews();
    await turns(150); // a timer of the app's
    bridge.isoResize(width - 10, height);
    await turns(2);
    for (const phase of ["background", "active"]) bridge.isoSetScenePhase(phase);
    for (const { tap, edit, drag, k, view, params } of nodes) {
      if (tap) bridge.isoHostEvent(tap, "");
      if (drag) for (const step of ["changed:0,0", "changed:12,0", "ended:12,0"]) bridge.isoHostEvent(drag, step);
      if (edit && (k === "textField" || view === "search")) bridge.isoHostEvent(edit, "a");
      if (edit && view === "toggle") bridge.isoHostEvent(edit, "1");
      if (edit && ["tabs", "tabbar", "picker"].includes(view)) for (const at of ["1", "0"]) bridge.isoHostEvent(edit, at);
      if (edit && view === "navstack") bridge.isoHostEvent(edit, "back");
      if (params?.focusId) bridge.isoHostEvent(params.focusId, "1");
      if (tap || edit || drag) await turns(1);
    }
    await turns(10);
  } catch (error) {
    // An app that can't go on without its services has shown what it could.
    console.error(`prerender: using the first screen ended early: ${error.message}`);
  }
  await note("next");
}

/** The screen with the window made as wide. */
async function screenAt(width) {
  if (width !== innerWidth) {
    globalThis.innerWidth = width;
    bridge.isoResize(width, height);
    await settled(0);
    renderer.render(tree, true);
  }
  return container.childNodes.map((node) => node.plain());
}

parentPort.postMessage({
  title, screens: profile ? null : await drawings(screenAt, { width, widths }),
  style: head.childNodes.find((node) => node.id === "iso-react-style")?.textContent ?? "",
});
