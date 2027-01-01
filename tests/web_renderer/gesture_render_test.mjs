// A reader's tap renders before its event returns; the sizes of the thirty
// geometry readers that render mounts are rendered together, not one by one.
import assert from "node:assert/strict";
import { FakeNode, openPage } from "./fake_page.mjs";

const body = openPage();
globalThis.location = window.location = new URL("https://example.invalid/");
Object.assign(FakeNode.prototype, { clientWidth: 100, clientHeight: 40 });
const listen = FakeNode.prototype.addEventListener;
FakeNode.prototype.addEventListener = function (type, callback) { listen.call(this, type, callback); };
globalThis.OffscreenCanvas = class { getContext() { return {}; } };

let frameID = 0;
const frames = new Map();
globalThis.requestAnimationFrame = (callback) => { frames.set(++frameID, callback); return frameID; };
globalThis.cancelAnimationFrame = (id) => frames.delete(id);
function frame() {
  const batch = [...frames.values()];
  frames.clear();
  for (const callback of batch) callback(12);
}

const { mountIsomer } = await import("./mount/runtime/boot.js");
const { flushSync } = await import("./mount/runtime/dom_core.js");
const bundle = Uint8Array.of(0, 97, 115, 109, 1, 0, 0, 0); // empty module for the stand-in bridge

// tree.proto's Patch: a box to tap, and what it opened beside it.
const varint = (n) => (n < 128 ? [n] : [(n & 127) | 128, ...varint(n >>> 7)]);
const bytes = (field, value) => [...varint(field * 8 + 2), ...varint(value.length), ...value];
const string = (field, value) => bytes(field, new TextEncoder().encode(value));
const param = (key, value) => bytes(24, [...string(1, key), ...string(2, value)]);
const patch = (...children) =>
  Uint8Array.from(bytes(1, [...string(1, "n"), ...bytes(2, children.flatMap((child) => bytes(45, child)))]));
const button = [...string(39, "open"), ...string(50, "open")];
const reader = (at) => [...param("geo", `reader-${at}.geo`), ...string(50, `reader-${at}`)];

/** The app: a tap shows the readers, and each size reported asks for a render. */
async function opened() {
  const app = await mountIsomer(body.appendChild(new FakeNode("div")), { renderer: "dom", bundle });
  const { bridge } = app;
  const seen = { renders: 0, sizes: [], open: false, again: 0 };
  bridge.isoHostEvent = (id) => {
    if (id === "open") seen.open = true;
    else seen.sizes.push(id);
    bridge.host.scheduleRender();
  };
  bridge.isoRender = () => {
    seen.renders += 1;
    // The second round shows readers of its own, whose sizes come later still.
    const count = !seen.open ? 0 : seen.sizes.length ? 30 + seen.again : 30;
    bridge.host.renderTree(patch(button, ...Array.from({ length: count }, (_, at) => reader(at))));
  };
  flushSync(() => bridge.isoRender());
  seen.renders = 0;
  frames.clear();
  const tap = () => {
    const target = app.canvas.ownerDocument.body.all().findLast((element) => element.listeners.click?.size);
    const event = { type: "click", isTrusted: seen.trusted ?? true, target, currentTarget: target, detail: 1, preventDefault() {}, stopPropagation() {} };
    window.event = event;
    try { target.dispatchEvent(event); } finally { window.event = undefined; }
  };
  return { app, seen, tap };
}

{
  const { app, seen, tap } = await opened();
  tap();
  assert.equal(seen.sizes.length, 30, "the tap's own render is on the page before its event returns");
  assert.equal(seen.renders, 2, "one render for the tap, and one for all the sizes");
  assert.equal(frames.size, 0, "and nothing is left for a frame");
  app.unmount();
}

{
  const { app, seen, tap } = await opened();
  seen.again = 5;
  tap();
  assert.equal(seen.sizes.length, 35);
  assert.equal(seen.renders, 2, "what the second render reports waits");
  frame();
  assert.equal(seen.renders, 3, "for the next frame");
  app.unmount();
}

{
  const { app, seen, tap } = await opened();
  seen.trusted = false;
  tap();
  assert.equal(seen.renders, 0, "a script's own click renders with the next frame");
  frame();
  assert.equal(seen.renders, 1);
  app.unmount();
}

process.exit(0);
