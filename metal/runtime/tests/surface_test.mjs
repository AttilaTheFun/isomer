// The executor's canvases, over a stand-in for the browser's: a context is given
// back when the last surface on its canvas goes, and only then.
import assert from "node:assert/strict";
import { createIsomerMetalHost } from "./isomer_metal_webgpu.js";

globalThis.GPUTextureUsage = { RENDER_ATTACHMENT: 1, COPY_SRC: 2, COPY_DST: 4 };
const later = () => new Promise((done) => setTimeout(done, 10));
const stream = (...words) => new Uint8Array(new Int32Array(words).buffer);
const BGRA = 80;
/** A render pass that clears `texture`, or a view of it. */
const pass = (texture) => [
  20, 1, texture, 0, 0, 0, 2, 1, 0, 0, 0, 0, -1, 0, 0, -1, 0, 0, 0, 0, 0, -1, 0, 0, 0, 0, 0, 1, 1, 21,
];

const texture = () => ({
  width: 1, height: 1, format: "bgra8unorm", destroy() {}, createView() { return { texture: this }; },
});
let connection = 0;
async function page(canvas = null) {
  const device = {
    limits: {}, lost: new Promise(() => {}), destroyed: 0, destroy() { this.destroyed += 1; },
    pushErrorScope() {}, popErrorScope: async () => null,
    queue: {
      submit([textures]) { for (const texture of textures) assert(!texture.expired, "a canvas's old texture was submitted"); },
      onSubmittedWorkDone: async () => {},
    },
    createCommandEncoder() {
      const used = [];
      return {
        beginRenderPass({ colorAttachments }) { used.push(...colorAttachments.map(({ view }) => view.texture)); return { end() {} }; },
        finish: () => used,
      };
    },
    createTexture: () => texture(),
  };
  Object.defineProperty(globalThis, "navigator", {
    configurable: true, value: { gpu: { requestAdapter: async () => ({ features: new Set(), requestDevice: async () => device }) } },
  });
  const host = await createIsomerMetalHost(canvas);
  const id = connection += 1;
  const finished = [];
  const app = { metalConnect() {}, metalConnectionID: () => id, metalConnectionClosed() {}, isomerSurfaceRemoved() {},
    metalFinished(_, token, bytes, failure) { finished.push([token, failure]); } };
  host.connect(app);
  let object = 100;
  /** A frame into `surface`, as MetalView draws one. */
  const draw = (surface) => {
    assert.equal(host.metalTakeDrawable(surface), true);
    host.metalPerform(stream(70, surface, object += 1, BGRA, ...pass(object), 71, surface, object), 1);
  };
  const drew = () => { for (const [, failure] of finished) assert.equal(failure, ""); return finished.length; };
  return { host, app, device, draw, drew };
}
/** A canvas, and what has been asked of its context. */
function canvas() {
  const asked = [];
  let isConfigured = false, current = null;
  const expire = () => { if (current) current.expired = true; current = null; };
  const context = {
    configure() { expire(); isConfigured = true; asked.push("configure"); },
    unconfigure() { expire(); isConfigured = false; asked.push("unconfigure"); },
    getCurrentTexture() { assert(isConfigured, "a frame needs a configured context"); return current = texture(); },
  };
  return { asked, style: {}, width: 1, height: 1, getContext: () => context, addEventListener() {}, removeEventListener() {} };
}

// A view that goes, and one that stays. One that never drew has nothing to give.
{
  const { host, draw, drew } = await page(), gone = canvas(), kept = canvas(), idle = canvas();
  const first = host.addSurface(gone), second = host.addSurface(kept), third = host.addSurface(idle);
  draw(first);
  draw(second);
  await later();
  assert.equal(drew(), 2);
  for (const id of [first, first, third]) host.removeSurface(id);
  await later();
  assert.deepEqual([gone.asked, kept.asked, idle.asked], [["configure", "unconfigure"], ["configure"], []]);
  host.removeSurface(host.addSurface({ ...canvas(), getContext: () => null }));
}

// Gone in the turn that drew it, and the GPU's host stopped in the same turn. A
// view still there then keeps its last picture.
{
  const { host, draw, device } = await page(), one = canvas(), other = canvas();
  const first = host.addSurface(one), second = host.addSurface(other);
  draw(first);
  draw(second);
  host.removeSurface(first);
  host.disconnect();
  await later();
  assert.deepEqual([one.asked, other.asked, device.destroyed], [["configure", "unconfigure"], ["configure"], 1]);
}

// Gone in the turn that drew it, and another view drawn on the same canvas.
{
  const { host, draw } = await page(), shared = canvas();
  const first = host.addSurface(shared);
  draw(first);
  host.removeSurface(first);
  const second = host.addSurface(shared);
  draw(second);
  await later();
  draw(second);
  assert.deepEqual(shared.asked, ["configure", "unconfigure", "configure"]);
}

// Two views there at once on one canvas share its context, even in one frame. It
// is given back with the last of them.
{
  const { host, draw, drew } = await page(), shared = canvas();
  const first = host.addSurface(shared), second = host.addSurface(shared);
  draw(first);
  draw(second);
  await later();
  for (const id of [second, first]) assert.equal(host.metalTakeDrawable(id), true);
  host.metalPerform(stream(70, second, 40, BGRA, 70, first, 41, BGRA, ...pass(40), ...pass(41)), 2);
  await later();
  host.removeSurface(first);
  draw(second);
  await later();
  assert.equal(drew(), 4);
  assert.deepEqual(shared.asked, ["configure"]);
  host.removeSurface(second);
  assert.deepEqual(shared.asked, ["configure", "unconfigure"]);
}

// One of them in another format: the canvas is configured anew, and what the
// other one still draws that frame is refused.
{
  const { host, drew } = await page(), shared = canvas();
  const first = host.addSurface(shared), second = host.addSurface(shared);
  for (const id of [first, second]) assert.equal(host.metalTakeDrawable(id), true);
  const warn = console.warn;
  console.warn = () => {};
  host.metalPerform(stream(70, first, 45, BGRA, 70, second, 46, 70, ...pass(45), ...pass(46)), 1);
  console.warn = warn;
  await later();
  assert.equal(drew(), 1);
  assert.deepEqual([shared.asked, host.staleDrawables], [["configure", "configure"], 1]);
}

// A drawable first used once its frame is over, when another view draws on the
// same canvas: it is refused, and takes nothing from that view.
{
  const { host, draw, drew } = await page(), shared = canvas();
  const first = host.addSurface(shared), second = host.addSurface(shared);
  assert.equal(host.metalTakeDrawable(first), true);
  await later();
  draw(second);
  const warn = console.warn, said = [];
  console.warn = (...words) => said.push(words.join(" "));
  host.metalPerform(stream(70, first, 50, BGRA, ...pass(50)), 2);
  console.warn = warn;
  host.removeSurface(first);
  await later();
  draw(second);
  await later();
  assert.equal(drew(), 3);
  assert.deepEqual([shared.asked, said.length], [["configure"], 1]);
}

// A drawable, a view of it and a view of that sent ahead of their commands: once
// the surface has gone, what still draws in them never reaches the old texture.
{
  const { host, drew } = await page(), gone = canvas(), id = host.addSurface(gone);
  assert.equal(host.metalTakeDrawable(id), true);
  const view = (made, of) => [10, made, of, BGRA, 2, 0, 1, 0, 1];
  host.metalPerform(stream(70, id, 60, BGRA, ...view(61, 60), ...view(62, 61)), 0);
  host.removeSurface(id);
  assert.deepEqual(gone.asked, ["configure", "unconfigure"]);
  const warn = console.warn;
  console.warn = () => {};
  for (const drawable of [60, 61, 62]) host.metalPerform(stream(...pass(drawable)), drawable);
  console.warn = warn;
  await later();
  assert.equal(drew(), 3);
  assert.equal(host.staleDrawables, 3);
}

// A new host for the same page and canvas, as after a lost GPU: the old one's
// stop doesn't take the canvas from it.
{
  const shared = canvas(), old = await page(shared);
  old.draw(1);
  const next = await page(shared);
  next.draw(1);
  old.host.disconnect();
  await later();
  next.draw(1);
  assert.deepEqual(shared.asked, ["configure", "configure"]);
}
console.log("all passed");
process.exit(0);
