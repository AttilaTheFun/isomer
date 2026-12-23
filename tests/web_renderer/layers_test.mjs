// The component renderer's layer writes (docs/host_updates.md, "Web now")
// among the changes that render: patches in the wire's own bytes, through
// flat_tree's applyPatch, as boot.js applies them.

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}
// Past the DOM core's own scheduling (a message to itself).
const committed = () => new Promise((resolve) => setTimeout(resolve, 20));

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
  get isConnected() { return this === body || !!(this.parentNode && this.parentNode.isConnected); }
  get textContent() { return this.nodeValue ?? this.childNodes.map((child) => child.textContent).join(""); }
  set textContent(text) { this.childNodes = text ? [new FakeNode("#text", text)] : []; }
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
  removeAttribute(name) { delete this.attributes[name]; }
  addEventListener() {}
  removeEventListener() {}
}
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
const { applyPatch } = await import("./flat_tree.js");

// tree.proto's bytes, the fields these trees use.
const varint = (n) => (n < 128 ? [n] : [(n & 127) | 128, ...varint(n >>> 7)]);
const bytes = (field, value) => [...varint(field * 8 + 2), ...varint(value.length), ...value];
const string = (field, value) => bytes(field, [...new TextEncoder().encode(value)]);
const number = (field, value) => [...varint(field * 8), ...varint(value)];
const double = (field, value) => [...varint(field * 8 + 1), ...new Uint8Array(new Float64Array([value]).buffer)];
const BOX = 0, TEXT = 1, STACK = 3, Z = 2;
/** One line of an article: text in a frame, moved to its place. */
function line({ x, width = 100, opacity, text }) {
  return [
    ...number(1, BOX), ...double(31, width), ...double(46, x), ...double(47, 0),
    ...(opacity === undefined ? [] : double(36, opacity)),
    ...(text === undefined ? [] : bytes(45, [...number(1, TEXT), ...string(2, text)])),
  ];
}
const whole = (path, node) => bytes(1, [...string(1, path), ...bytes(2, node)]);
const attributes = (path, node) => bytes(1, [...string(1, path), ...bytes(2, node), ...number(3, 1)]);

/** A page of its own showing two lines, "one" at 0 and "two" at 0. */
async function page() {
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent() {} });
  let tree = null;
  const patch = (...ops) => {
    tree = applyPatch(tree, Uint8Array.from(ops.flat()), renderer.layers);
    renderer.render(tree);
  };
  patch(whole("n", [
    ...number(1, STACK), ...number(13, Z),
    ...bytes(45, line({ x: 0, text: "one" })), ...bytes(45, line({ x: 0, text: "two" })),
  ]));
  await committed();
  /** Each line as the page has it: where, how wide, how faded, saying what. */
  const lines = () => {
    const found = [];
    (function walk(node) {
      if (node.style.transform) {
        found.push([node.style.transform, node.style.width, node.style.opacity || "", node.textContent]);
      } else node.childNodes.forEach(walk);
    })(container);
    return found;
  };
  return { patch, lines };
}
const at = (x, text, width = 100, opacity = "") => [`translate(${x}px, 0px)`, `${width}px`, opacity, text];

{
  const { patch, lines } = await page();
  check("the first render", lines(), [at(0, "one"), at(0, "two")]);
  patch(attributes("n.0", line({ x: 300 })));
  check("a move is on the page as its patch is rendered", lines(), [at(300, "one"), at(0, "two")]);
  patch(attributes("n.0", line({ x: 0, width: 200 })));
  await committed();
  check("moved, then rendered back where it was last rendered", lines(), [at(0, "one", 200), at(0, "two")]);
}
{
  const { patch, lines } = await page();
  patch(attributes("n.0", line({ x: 0, opacity: 0.5 })));
  check("a fade is on the page as its patch is rendered", lines(), [at(0, "one", 100, "0.5"), at(0, "two")]);
  patch(attributes("n.0", line({ x: 0, width: 200 })));
  await committed();
  check("faded, then rendered as opaque as it was", lines(), [at(0, "one", 200), at(0, "two")]);
}
{
  const { patch, lines } = await page();
  patch(attributes("n.0", line({ x: 300 })), whole("n.1", line({ x: 50, text: "changed" })));
  check("a move waits for the text its patch changes", lines(), [at(0, "one"), at(0, "two")]);
  await committed();
  check("and lands with it", lines(), [at(300, "one"), at(50, "changed")]);
  patch(attributes("n.0", line({ x: 310 })));
  check("the next move is at once again", lines(), [at(310, "one"), at(50, "changed")]);
}
{
  const { patch, lines } = await page();
  patch(attributes("n.0", line({ x: 300 })), whole("n.0", line({ x: 20, text: "replaced" })));
  await committed();
  check("moved and replaced in one patch", lines(), [at(20, "replaced"), at(0, "two")]);
  patch(whole("n.1", line({ x: 0, text: "slow" })));
  patch(attributes("n.0", line({ x: 40 })));
  await committed();
  check("moved while a render is pending", lines(), [at(40, "replaced"), at(0, "slow")]);
}

console.log(failures ? `${failures} failed` : "all passed");
// The DOM core's message ports would keep Node running.
process.exit(failures ? 1 : 0);
