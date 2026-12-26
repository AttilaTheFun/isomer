// A "surface" host view is the page's to mount (window.isoSurfaceMount, e.g.
// the Playground's run cover). A guest project can declare one too (the type
// is public), but the page's hook must never be called for a guest — on
// mount or on removal — or a running project could reattach the page's runner
// to an element it controls. The page's own app still mounts normally.

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

// A document: what the DOM core asks of one.
class FakeNode {
  constructor(name, text = null) {
    Object.assign(this, { localName: name, nodeValue: text, childNodes: [], parentNode: null, dataset: {}, attributes: {} });
    this.style = { setProperty(key, value) { this[key] = value; } };
  }
  get nextSibling() {
    const around = this.parentNode ? this.parentNode.childNodes : [];
    return around[around.indexOf(this) + 1] || null;
  }
  insertBefore(node, before) {
    if (node.parentNode) node.parentNode.removeChild(node);
    const at = before ? this.childNodes.indexOf(before) : this.childNodes.length;
    this.childNodes.splice(at, 0, node);
    node.parentNode = this;
    return node;
  }
  appendChild(node) { return this.insertBefore(node, null); }
  removeChild(node) {
    this.childNodes.splice(this.childNodes.indexOf(node), 1);
    node.parentNode = null;
    return node;
  }
  setAttribute(name, value) { this.attributes[name] = value; }
  hasAttribute(name) { return name in this.attributes || this[name] !== undefined; }
  removeAttribute(name) { delete this.attributes[name]; delete this[name]; }
  addEventListener() {}
  removeEventListener() {}
  getBoundingClientRect() { return { left: 0, top: 0, width: 100, height: 40 }; }
}
globalThis.ResizeObserver = class { observe() {} unobserve() {} disconnect() {} };
const body = new FakeNode("body");
globalThis.document = {
  body, head: new FakeNode("head"), documentElement: new FakeNode("html"),
  createElement: (name) => new FakeNode(name),
  createElementNS: (_, name) => new FakeNode(name),
  createTextNode: (text) => new FakeNode("#text", text),
  getElementById: () => null, addEventListener() {}, removeEventListener() {},
};
globalThis.window = { innerWidth: 1000, innerHeight: 800, addEventListener() {}, removeEventListener() {} };

const { createDOMTreeRenderer } = await import("./dom_renderer.js");

const settle = () => new Promise((resolve) => setTimeout(resolve, 20));
const surface = { k: "hostView", view: "surface", v: "run", edit: "e" };
// The surface as a child, so removing it (an empty parent) unmounts it
// cleanly and its ref is detached (ref(null)).
const withSurface = { k: "box", ch: [surface] };
const withoutSurface = { k: "box", ch: [] };

/// The (name, element-or-null) each isoSurfaceMount call gets while a `guest`
/// (or the page) renders a "run" surface and then removes it.
async function mounts(guest) {
  const calls = [];
  globalThis.window.isoSurfaceMount = (name, el, _send) => calls.push([name, el ? "element" : null]);
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent: () => {}, guest });
  renderer.render(withSurface);
  await settle();
  const onMount = [...calls];
  renderer.render(withoutSurface);   // the surface goes away
  await settle();
  delete globalThis.window.isoSurfaceMount;
  return { onMount, onRemoval: calls.slice(onMount.length) };
}

const page = await mounts(false);
check("the page's own app mounts its run surface", page.onMount, [["run", "element"]]);
check("and its removal tears the surface down", page.onRemoval, [["run", null]]);

const guest = await mounts(true);
check("a guest's run surface never mounts", guest.onMount, []);
check("nor on removal", guest.onRemoval, []);

// A MetalView's canvas, and the most pixels a point it may have (boot.js
// sizes it by both; no attribute without a maximum).
async function metalCanvas(params) {
  const canvases = [];
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({
    container, sendEvent: () => {}, metalViews: { attach: (el, token) => { if (el) canvases.push([token, el]); } },
  });
  renderer.render({ k: "box", ch: [{ k: "hostView", view: "metal", v: "metal-1", edit: "e", params }] });
  await settle();
  const [token, el] = canvases[0];
  return [token, el.localName, el.attributes["data-maximum-scale"] ?? null];
}
check("a MetalView is a canvas at the display's scale", await metalCanvas(undefined), ["metal-1", "canvas", null]);
check("or up to its own maximum", await metalCanvas({ maximumDisplayScale: "2.0" }), ["metal-1", "canvas", "2.0"]);

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
