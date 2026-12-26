// A worker of prerender.mjs: an app's first screen in one window size and one
// appearance, as the page's own code draws it. The app is the site's wasm, its
// bindings and renderer the site's modules; the host below stands in for
// boot.js's. Nothing here reaches the network, and storage is empty, as it is
// for a visitor's first time.
import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { parentPort, workerData } from "node:worker_threads";
import { PageNode } from "./document.mjs";

const { site, modules, wasm, stamp, environment, address, width, height, dark } = workerData;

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
define("location", new URL(address, "https://prerender.invalid/"));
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
const { openAppFiles } = await page("runtime/file_system.js");

const warn = console.warn;
console.warn = nothing; // the files are in memory here, which file_system.js warns of
const files = await openAppFiles("prerender");
console.warn = warn;

const container = body.appendChild(new PageNode("div"));
const renderer = createDOMTreeRenderer({ container, sendEvent: nothing });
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
  renderTree(bytes) { tree = applyPatch(tree, bytes, renderer.layers); },
};
const refused = () => Promise.reject(new TypeError("no network while the site is built"));
class RefusedSocket { constructor() { throw new Error("no network while the site is built"); } }

const module = await WebAssembly.compile(await readFile(join(site, wasm)));
const bridge = await load(module, {
  dependencies: Dependencies ? browserNetworkHosts(Dependencies, { fetch: refused, WebSocket: RefusedSocket }) : {},
  wasi: (getMemory, builtins) => files.wasi(getMemory, builtins, { environment }),
});
bridge.isoSetDisplayScale(devicePixelRatio);
bridge.isoSetColorScheme(dark);
bridge.isoStart(host, "dom", width, height);
// The page's address, as boot.js gives it, and the frames that follow from it
// (ten at most, for an app that never stops): the screen boot.js waits for.
bridge.isoOpenURL(location.href);
for (let frame = 0; frameWanted && frame < 10; frame += 1) {
  frameWanted = false;
  bridge.isoRender();
}
if (!tree) throw new Error("the app drew nothing");
renderer.render(tree, true);

parentPort.postMessage({
  title, screen: container.childNodes.map((node) => node.plain()),
  style: head.childNodes.find((node) => node.id === "iso-react-style")?.textContent ?? "",
});
