// Mount through boot.js, actual tree refs, and the real WebGPU executor.
// Deliver device.lost by hand, even while a frame is queued.
import assert from "node:assert/strict";
import { FakeNode, openPage } from "./fake_page.mjs";

const body = openPage();
globalThis.location = window.location = new URL("https://example.invalid/");
Object.assign(FakeNode.prototype, { clientWidth: 100, clientHeight: 40 });
Object.defineProperty(FakeNode.prototype, "parentElement", { get() { return this.parentNode; } });
const listen = FakeNode.prototype.addEventListener;
FakeNode.prototype.addEventListener = function (type, callback, options) {
  listen.call(this, type, callback);
  options?.signal?.addEventListener("abort", () => this.removeEventListener(type, callback), { once: true });
};
globalThis.OffscreenCanvas = class { getContext() { return {}; } };
const observations = new Map();
globalThis.ResizeObserver = class {
  constructor(callback) { this.callback = callback; }
  observe(target) { observations.set(target, this); }
  disconnect() { this.disconnected = true; }
};

let frameID = 0;
const frames = new Map();
globalThis.requestAnimationFrame = callback => { frames.set(++frameID, callback); return frameID; };
globalThis.cancelAnimationFrame = id => frames.delete(id);
function frame() {
  const batch = [...frames.values()];
  frames.clear();
  for (const callback of batch) callback(12);
}
const turn = () => new Promise(resolve => setImmediate(resolve));
const detached = () => new Promise(resolve => setTimeout(resolve, 0));

const devices = [];
let onRequest;
const gpu = {
  async requestAdapter() {
    return {
      features: new Set(),
      async requestDevice() {
        const device = { queue: {}, destroyed: 0, destroy() { this.destroyed++; } };
        device.lost = new Promise(resolve => {
          device.lose = () => resolve({ reason: "unknown", message: "test device lost" });
        });
        devices.push(device);
        const pending = onRequest;
        onRequest = null;
        if (pending) await pending(device);
        return device;
      },
    };
  },
};
Object.defineProperty(globalThis, "navigator", { configurable: true, value: { gpu } });
const { mountIsomer } = await import("./mount/runtime/boot.js");
const { flushSync } = await import("./mount/runtime/dom_core.js");
const { createIsomerMetalHost } = await import("./mount/runtime/isomer_metal_webgpu.js");
const bundle = Uint8Array.of(0, 97, 115, 109, 1, 0, 0, 0); // empty module for the stand-in bridge
const container = () => body.appendChild(new FakeNode("div"));
const mount = (renderer = "dom", parent = container()) => mountIsomer(parent, { renderer, bundle });

// tree.proto Patch, a whole tree of keyed host views.
const varint = n => n < 128 ? [n] : [(n & 127) | 128, ...varint(n >>> 7)];
const bytes = (field, value) => [...varint(field * 8 + 2), ...varint(value.length), ...value];
const string = (field, value) => bytes(field, new TextEncoder().encode(value));
function render(app, ...tokens) {
  const slots = tokens.map((token, index) => [`edit-${index}`, token]);
  const children = slots.flatMap(([id, token]) => bytes(45, [
    8, 11, ...string(2, token), ...string(21, id), ...string(22, token === "map" ? "map" : "metal"),
    ...string(50, token),
  ]));
  const patch = Uint8Array.from(bytes(1, [...string(1, "n"), ...bytes(2, children)]));
  app.bridge.installTreeHandlers(slots);
  flushSync(() => app.bridge.host.renderTree(patch));
}
const tokensDrawn = bridge => bridge.frames.splice(0).sort();
const imageTile = element => element.all().find(child => child.localName === "img");

{
  const app = await mount();
  const { bridge } = app;
  render(app, "a", "b", "map");
  await turn();
  frame();
  assert.equal(devices.length, 1);
  assert.deepEqual(tokensDrawn(bridge), [["a", 2], ["b", 3]]);
  assert.ok(bridge.maps > 0);
  const maps = bridge.maps;
  const map = app.canvas.parentElement;
  assert.equal(imageTile(map), undefined);
  const stale = [...frames.values()];
  assert.equal(stale.length, 2);
  devices[0].lose();
  await turn();
  assert.ok(bridge.hosts[0].stopped);
  assert.equal(app.canvas.parentElement, null);
  const tile = imageTile(map);
  assert.ok(tile?.src, "the mounted map requests image tiles immediately on loss");
  tile.onload();
  assert.equal(tile.style.visibility, "visible");
  assert.equal(frames.size, 0, "cancel both MetalView animation frames");
  for (const tick of stale) tick(20);
  render(app, "a", "b", "map");
  await turn();
  frame();
  assert.equal(devices.length, 1, "a ref update must not start another device");
  assert.equal(imageTile(map), tile, "a ref update keeps the image map");
  assert.deepEqual(tokensDrawn(bridge), []);
  assert.deepEqual(bridge.gone, [], "the Swift entries still belong to mounted views");

  // The old two stay stopped, and the old map must not start drawing on
  // the new host's surface 1 either.
  render(app, "a", "b", "map", "c", "d");
  await turn();
  frame();
  assert.equal(devices.length, 2);
  assert.equal(bridge.maps, maps);
  assert.equal(imageTile(map), tile, "a new MetalView leaves the image map in place");
  assert.deepEqual(tokensDrawn(bridge), [["c", 2], ["d", 3]]);
  render(app, "map", "c", "d");
  await detached();
  frame();
  assert.deepEqual(bridge.gone.sort(), ["a", "b"]);
  assert.deepEqual(bridge.removed, []);
  assert.equal(bridge.hosts[1].metalSurfaceWidth(3), 100);
  assert.deepEqual(tokensDrawn(bridge), [["c", 2], ["d", 3]]);
  render(app);
  await detached();
  assert.deepEqual(bridge.removed.sort(), [[2, 2], [2, 3]]);
  assert.deepEqual(bridge.gone.sort(), ["a", "b", "c", "d"]);

  // Real detach after loss, then the same token on another device.
  render(app, "a");
  await turn();
  frame();
  assert.deepEqual(tokensDrawn(bridge), [["a", 4]]);
  devices[1].lose();
  await turn();
  render(app);
  await detached();
  render(app, "a");
  await turn();
  frame();
  assert.deepEqual(tokensDrawn(bridge), [["a", 2]]);
  assert.equal(devices.length, 3);
  app.unmount();
  app.unmount();
  await detached();
  frame();
  assert.deepEqual(tokensDrawn(bridge), []);
  assert.deepEqual(bridge.gone.sort(), ["a", "a", "a", "b", "c", "d"]);
  assert.deepEqual(bridge.removed, [[2, 2], [2, 3], [3, 2]]);
  assert.equal(devices[2].destroyed, 1);
}

{
  // A host replacement is intentional. Even a late loss on the retired
  // device must not replace the canvas with an image map.
  const app = await mount();
  render(app, "map");
  await turn();
  const map = app.canvas.parentElement;
  const device = devices.at(-1);
  const replacement = await createIsomerMetalHost(null);
  replacement.connect(app.bridge);
  assert.ok(app.bridge.hosts[0].stopped);
  device.lose();
  await turn();
  render(app, "map");
  await turn();
  assert.equal(app.canvas.parentElement, map);
  assert.equal(imageTile(map), undefined);
  assert.equal(app.bridge.hosts.length, 2);
  replacement.disconnect();
  app.unmount();
}

{
  // A ref can already be detached when loss arrives, with canvas cleanup
  // still scheduled for the next turn.
  const app = await mount();
  render(app, "map");
  await turn();
  const map = app.canvas.parentElement;
  render(app);
  devices.at(-1).lose();
  await detached();
  assert.equal(imageTile(map), undefined);
  app.unmount();
}

{
  // Loss can also arrive before the map's first device request returns.
  const app = await mount();
  onRequest = device => device.lose();
  render(app, "map");
  await turn();
  const tile = imageTile(app.container);
  assert.ok(tile?.src);
  assert.equal(app.bridge.hosts.length, 0);
  app.unmount();
  assert.equal(tile.onload, null, "unmount cancels the tile request");
}

{
  const app = await mount();
  const { bridge } = app;
  render(app, "first", "second");
  await turn();
  // By the time the old canvases detach, edit-0 belongs to a new view
  // and edit-1 no longer exists. Both old draw closures still need release.
  render(app, "replacement");
  assert.deepEqual([...bridge.entries], ["first", "second", "replacement"]);
  await detached();
  assert.deepEqual(bridge.gone.sort(), ["first", "second"]);
  assert.deepEqual([...bridge.entries], ["replacement"]);
  frame();
  assert.deepEqual(tokensDrawn(bridge).map(([token]) => token), ["replacement"]);
  // An older bridge can still handle whole-app teardown with its tree live.
  delete bridge.isoMetalViewUnmount;
  app.unmount();
  assert.equal(bridge.entries.size, 0);
}

{
  const app = await mount();
  onRequest = device => device.lose();
  await assert.rejects(app.ensureMetalHost(), /stopped/);
  assert.equal(app.bridge.hosts.length, 0);
  const first = await app.ensureMetalHost();
  assert.equal(first.stopped, false);
  // Swift is told first. Re-entering from its completion while the JS
  // cache is still being cleared must not return the dead executor.
  let next;
  app.bridge.metalConnectionClosed = () => { next = app.ensureMetalHost(); };
  devices.at(-1).lose();
  await turn();
  app.bridge.metalConnectionClosed = () => {};
  const second = await next;
  assert.notEqual(second, first);
  assert.equal(second.stopped, false);
  assert.equal(second, await app.ensureMetalHost());
  app.unmount();
}

{
  const app = await mount();
  let release;
  const requested = new Promise(resolve => {
    onRequest = () => new Promise(resume => { release = resume; resolve(); });
  });
  const starting = app.ensureMetalHost();
  await requested;
  app.unmount();
  release();
  await assert.rejects(starting, /unmounted/);
  assert.equal(app.bridge.hosts.length, 0);
  assert.equal(devices.at(-1).destroyed, 1);
}

async function pageLoss() {
  const errors = [];
  const original = console.error;
  console.error = (...args) => errors.push(args.join(" "));
  try {
    devices.at(-1).lose();
    await turn();
  } finally {
    console.error = original;
  }
  assert.equal(errors.length, 1);
  assert.match(errors[0], /WebGPU device lost.*test device lost/);
}

{
  const parent = container();
  const app = await mount("webGPU", parent);
  const { bridge, canvas } = app;
  const count = devices.length;
  const resize = observations.get(parent);
  canvas.dispatchEvent({ type: "pointerdown" });
  assert.equal(bridge.presses, 1);
  bridge.host.scheduleRender();
  frame();
  assert.equal(bridge.draws, 1);
  bridge.host.scheduleRender();
  const stale = [...frames.values()];
  await pageLoss();
  assert.equal(frames.size, 0, "cancel the page drawing callback");
  assert.ok(resize.disconnected);
  resize.callback();
  window.dispatchEvent({ type: "resize" });
  canvas.dispatchEvent({ type: "pointerdown" });
  for (const tick of stale) tick(30);
  bridge.host.scheduleRender();
  frame();
  assert.equal(bridge.draws, 1);
  assert.equal(bridge.resizes, 0);
  assert.equal(bridge.presses, 1);
  await assert.rejects(app.ensureMetalHost(), /unmounted/);
  assert.equal(devices.length, count);
  app.unmount();
  assert.equal(canvas.isConnected, false);
}

{
  // The screen's scale changes: with a resize (the page zoomed), and with
  // the media query alone (its window moved to another screen).
  const queries = [], original = window.matchMedia;
  window.matchMedia = (media) => {
    const query = { media, matches: false, listeners: new Set(),
      addEventListener(_, listener) { this.listeners.add(listener); }, removeEventListener(_, listener) { this.listeners.delete(listener); } };
    queries.push(query);
    return query;
  };
  const watched = () => queries.filter((query) => query.media.startsWith("(resolution") && query.listeners.size);
  // A drawing's pixels, as the page hands one to the app.
  const Offscreen = globalThis.OffscreenCanvas;
  globalThis.OffscreenCanvas = class {
    constructor(width, height) { Object.assign(this, { width, height }); }
    getContext() {
      const { width, height } = this;
      const pixels = () => ({ data: new Uint8Array(width * height * 4) });
      return new Proxy({}, { set: () => true, get: (_, name) => name === "getImageData" ? pixels : () => {} });
    }
  };
  const drawing = (bridge) => {
    const bytes = bridge.host.rasterize(JSON.stringify({ kind: "gradient", w: 20, h: 10, radius: 0, gradient: { kind: "solid", stops: [{ c: [1, 0, 0, 1], l: 0 }] } }));
    const view = new DataView(bytes.buffer, bytes.byteOffset);
    return [view.getUint32(0, true), view.getUint32(4, true)];
  };
  const scaled = (scale) => { globalThis.devicePixelRatio = window.devicePixelRatio = scale; };
  for (const renderer of ["dom", "webGPU"]) {
    scaled(1);
    queries.length = 0;
    const app = await mount(renderer);
    const { bridge, canvas } = app;
    assert.deepEqual([...new Set(bridge.scales.splice(0))], [1], renderer);
    assert.deepEqual(watched().map((query) => query.media), ["(resolution: 1dppx)"]);
    scaled(2);
    window.dispatchEvent({ type: "resize" });
    assert.deepEqual(bridge.scales.splice(0), [2], renderer);
    if (renderer === "webGPU") {
      assert.deepEqual([canvas.width, canvas.height], [200, 80]);
      assert.deepEqual(drawing(bridge), [40, 20], "text and pictures are drawn at the new scale too");
    }
    scaled(1.5);
    const [query, ...others] = watched();
    assert.equal(query.media, "(resolution: 2dppx)");
    assert.equal(others.length, 0, "the query for the scale before is let go");
    const resizes = bridge.resizes;
    for (const listener of [...query.listeners]) listener({ matches: false });
    assert.deepEqual(bridge.scales.splice(0), [1.5], renderer);
    if (renderer === "webGPU") {
      assert.deepEqual([canvas.width, canvas.height], [150, 60]);
      assert.deepEqual(drawing(bridge), [30, 15]);
      assert.equal(bridge.resizes, resizes + 1, "the app lays out and draws again");
    }
    window.dispatchEvent({ type: "resize" });
    assert.deepEqual(bridge.scales, [], "a resize at the same scale says nothing of it");
    app.unmount();
  }
  scaled(1);
  window.matchMedia = original;
  globalThis.OffscreenCanvas = Offscreen;
}

{
  const { mountProject } = await import("./mount/project_renderer.js");
  const shell = await mount();
  const parent = container();
  shell.bridge.isoCreateProject = (host, events, surface) => ({
    ok: true,
    value: {
      host, surface, resizes: 0, closes: 0, draws: 0,
      isoResize() { this.resizes++; },
      isoRender() { this.draws++; },
      close() { this.closes++; },
    },
  });
  const first = await mountProject(shell, parent, () => {});
  const oldCanvas = parent.children[0];
  const resize = observations.get(oldCanvas);
  const original = await shell.ensureMetalHost();
  first.bridge.host.scheduleRender();
  await pageLoss();
  resize.callback();
  frame();
  assert.equal(first.bridge.resizes, 0);
  assert.equal(first.bridge.draws, 0);
  assert.equal(original.stopped, true);
  await assert.rejects(mountProject({ ensureMetalHost: async () => original }, parent, () => {}), /stopped/);
  assert.equal(parent.children.length, 1);

  const second = await mountProject(shell, parent, () => {});
  const replacement = await shell.ensureMetalHost();
  assert.equal(second.bridge.surface, first.bridge.surface);
  first.unmount();
  first.unmount();
  assert.equal(oldCanvas.isConnected, false);
  assert.ok(resize.disconnected);
  assert.equal(first.bridge.closes, 1);
  assert.deepEqual(shell.bridge.removed, []);
  second.bridge.host.scheduleRender();
  frame();
  assert.equal(second.bridge.draws, 1);
  second.unmount();
  assert.deepEqual(shell.bridge.removed, [[2, 2]]);
  assert.equal(second.bridge.closes, 1);
  assert.equal(replacement.stopped, false, "only the shell owns the device");
  shell.unmount();
  assert.equal(replacement.stopped, true);
}

process.exit(0);
