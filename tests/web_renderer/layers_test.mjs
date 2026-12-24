// The component renderer's layer writes (docs/host_updates.md, "Web now")
// among the changes that render: patches in the wire's own bytes, through
// flat_tree's applyPatch, as boot.js applies them.
// And an app's own shapes, asked for in the size they are laid out at.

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
  get children() { return this.childNodes.filter((child) => child.localName !== "#text"); }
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
  getBoundingClientRect() { return { left: 0, top: 0, ...laidOut }; }
}
// What every element measures, and those watching for it to change.
let laidOut = { width: 100, height: 40 };
const observers = new Set();
globalThis.ResizeObserver = class {
  constructor(callback) { this.callback = callback; }
  observe() { observers.add(this); }
  unobserve() {}
  disconnect() { observers.delete(this); }
};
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
const { pageDark, setPageScheme } = await import("./render_style.js");

// tree.proto's bytes, the fields these trees use.
const varint = (n) => (n < 128 ? [n] : [(n & 127) | 128, ...varint(n >>> 7)]);
const bytes = (field, value) => [...varint(field * 8 + 2), ...varint(value.length), ...value];
const string = (field, value) => bytes(field, [...new TextEncoder().encode(value)]);
const number = (field, value) => [...varint(field * 8), ...varint(value)];
const double = (field, value) => [...varint(field * 8 + 1), ...new Uint8Array(new Float64Array([value]).buffer)];
const BOX = 0, TEXT = 1, SHAPE = 2, STACK = 3, Z = 2;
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

{
  // A control in an upper ZStack layer, whose empty parts let the pointer
  // through to the layers below: what the page's own style sheet and the
  // elements' styles make of it.
  const HOST = 11, FIELD = 8, SLIDER = 9;
  const param = (key, value) => bytes(24, [...string(1, key), ...string(2, value)]);
  const host = (view, ...fields) => [...number(1, HOST), ...string(22, view), ...string(21, "e"), ...fields.flat()];
  const rules = [...document.head.childNodes.map((node) => node.textContent).join("").matchAll(/([^{}]+)\{pointer-events:([^}]+)\}/g)]
    .map(([, selectors, value]) => ({ selectors: selectors.split(/,(?![^(]*\))/), value }));
  const matches = (node, part) => {
    if (part === "*") return true;
    if (part.startsWith(":is(")) return part.slice(4, -1).split(",").some((each) => matches(node, each));
    if (part.startsWith(".")) return `${node.className || node.attributes.class || ""}`.split(" ").includes(part.slice(1));
    if (part.startsWith("[")) return part.slice(1, -1) in node.attributes;
    return node.localName === part;
  };
  const matchesAll = (node, parts) => {
    if (!node || !node.attributes || !matches(node, parts.at(-1))) return false;
    if (parts.length === 1) return true;
    for (let above = node.parentNode; above; above = above.parentNode) if (matchesAll(above, parts.slice(0, -1))) return true;
    return false;
  };
  const hits = (node) => (!node || !node.style ? "auto" : node.style["--iso-hits"] || hits(node.parentNode));
  const pointerEvents = (node) => {
    const own = pointerEventsAsWritten(node);
    return own === "var(--iso-hits,auto)" ? hits(node) : own;
  };
  const pointerEventsAsWritten = (node) => {
    if (!node || !node.style) return "auto";
    const rule = rules.findLast(({ selectors }) => selectors.some((each) => matchesAll(node, each.trim().split(/\s+(?![^(]*\))/))));
    return node.style.pointerEvents || (rule && rule.value) || pointerEvents(node.parentNode);
  };
  const isControl = (node) => ["button", "input", "textarea"].includes(node.localName);
  const plain = (tree) => tree;
  /** Whether each native control (or what `wanted` picks) of `view`, over
   *  another view, can be hit; the tree around them as `around` has it. */
  const over = async (view, { wanted = isControl, around = plain, below = line({ x: 0, text: "below" }) } = {}) => {
    const container = body.appendChild(new FakeNode("div"));
    const renderer = createDOMTreeRenderer({ container, sendEvent() {} });
    renderer.render(applyPatch(null, Uint8Array.from(whole("n", around([
      ...number(1, STACK), ...number(13, Z), ...bytes(45, below),
      ...bytes(45, [...number(1, STACK), ...bytes(45, view)]),
    ]))), renderer.layers));
    await committed();
    const found = [];
    (function walk(node) {
      if (wanted(node)) found.push(pointerEvents(node));
      node.childNodes.forEach(walk);
    })(container);
    return found;
  };
  const off = param("nohit", "1");
  const offStack = { around: (tree) => [...tree, ...off] };
  const offBox = { around: (tree) => [...number(1, BOX), ...off, ...bytes(45, tree)] };
  const field = (...fields) => [...number(1, FIELD), ...string(2, "words"), ...string(21, "e"), ...fields.flat()];
  const segments = [param("style", "segmented"), string(23, "One"), string(23, "Two")];
  const controls = {
    "a code editor": [host("codeeditor", string(2, "let x = 1")), 1],
    "a text field": [field(), 1],
    "a TextEditor": [field(param("editor", "1")), 1],
    "a search field": [host("search"), 1],
    "a switch": [host("toggle", string(2, "1")), 1],
    "a segmented control": [host("picker", ...segments), 2],
    "a menu": [host("menu", string(23, "Menu"), string(23, "Copy")), 1],
    "a slider": [[...number(1, SLIDER), ...double(3, 0.5), ...string(21, "e")], 1],
    "a navigation bar": [host("navbar", param("back", "1"), param("trailingItems", "Save")), 2],
    "a tab bar": [host("tabbar", param("count", "2"), param("label0", "One"), param("label1", "Two")), 2],
  };
  for (const [name, [view, count]] of Object.entries(controls)) {
    check(`${name} over another view takes a tap`, await over(view), Array(count).fill("auto"));
    check(`${name} with allowsHitTesting(false) takes none`, await over([...view, ...off]), Array(count).fill("none"));
    check(`${name} in a stack with it takes none`, await over(view, offStack), Array(count).fill("none"));
    check(`${name} in a box with it takes none`, await over(view, offBox), Array(count).fill("none"));
  }
  const button = [...number(1, TEXT), ...string(2, "Button"), ...string(39, "t")];
  const isButton = (node) => "data-hit" in node.attributes && node.textContent === "Button";
  check("a button over another view takes a tap", await over(button, { wanted: isButton }), ["auto"]);
  check("and none in a stack with allowsHitTesting(false)", await over(button, { wanted: isButton, ...offStack }), ["none"]);
  check("nor does one in its bottom layer", await over(line({ x: 0, text: "above" }), { wanted: isButton, below: button, ...offStack }), ["none"]);
  // What is presented over it, on a phone's width: all of it takes taps.
  window.innerWidth = 375;
  globalThis.requestAnimationFrame = (run) => setTimeout(run, 0);
  globalThis.cancelAnimationFrame = clearTimeout;
  const presented = (style, ...fields) => [
    ...number(1, 13), ...number(41, style), ...string(44, "d"), ...fields.flat(), ...bytes(45, [...number(1, TEXT), ...string(2, "words")]),
  ];
  const isLayer = (node) => node.style && node.style.position === "fixed";
  check("a sheet's empty parts take a tap", await over(presented(0), { wanted: isLayer }), ["auto"]);
  check("a full-screen cover's do", await over(presented(0, param("cover", "1")), { wanted: isLayer }), ["auto"]);
  check("an alert's do", await over(presented(2, string(42, "Title")), { wanted: isLayer }), ["auto"]);
  check("a field in a sheet takes a tap, presented under a view that takes none",
    await over([...number(1, 13), ...number(41, 0), ...string(44, "d"), ...bytes(45, field())], offBox), ["auto"]);
  window.innerWidth = 1000;
  // Not zoomed to as it is edited by touch; its two copies in step.
  const editorSizes = async () => {
    const sizes = [];
    await over(controls["a code editor"][0], { wanted: (node) => {
      if (["pre", "textarea"].includes(node.localName)) sizes.push([node.style.fontSize, node.style.lineHeight]);
      return false;
    } });
    return sizes;
  };
  check("a code editor's type with a mouse", await editorSizes(), Array(2).fill(["13px", "19px"]));
  window.matchMedia = (query) => ({ matches: query === "(pointer: coarse)" });
  check("and by touch", await editorSizes(), Array(2).fill(["16px", "22px"]));
  delete window.matchMedia;
}
{
  // An app's own shape whose path depends on its size: asked for in the size
  // its box is laid out at, drawn once it comes, and kept while the box is
  // resized until the path in the new size comes.
  const container = body.appendChild(new FakeNode("div"));
  const sent = [];
  const renderer = createDOMTreeRenderer({ container, sendEvent: (id, value) => sent.push([id, value]) });
  const param = (key, value) => bytes(24, [...string(1, key), ...string(2, value)]);
  let tree = null;
  const show = async (pathFor, right) => {
    tree = applyPatch(tree, Uint8Array.from(whole("n", [
      ...number(1, SHAPE), ...param("pathSize", "s"), ...param("pathFor", pathFor), ...param("path", `M 0 0 L ${right} 1 Z`),
    ])), renderer.layers);
    renderer.render(tree);
    await committed();
  };
  const resize = async (width) => {
    laidOut = { width, height: 40 };
    for (const observer of observers) observer.callback([]);
    await committed();
  };
  const paths = () => {
    const found = [];
    (function walk(node) {
      if (node.localName === "path") found.push(node.attributes.d);
      node.childNodes.forEach(walk);
    })(container);
    return found;
  };
  await show("", 0);
  check("a shape with no path in its size yet is not drawn", paths(), []);
  check("and its size is asked for", sent, [["s", "100.0x40.0"]]);
  await show("100.0x40.0", 0.5);
  check("the path in its size is drawn", paths(), ["M 0 0 L 0.5 1 Z"]);
  await resize(160);
  check("resized, it stays", paths(), ["M 0 0 L 0.5 1 Z"]);
  check("and the new size is asked for once", sent, [["s", "100.0x40.0"], ["s", "160.0x40.0"]]);
  await show("160.0x40.0", 0.8);
  check("until the path in the new size comes", paths(), ["M 0 0 L 0.8 1 Z"]);
  check("which asks for nothing more", sent.length, 2);
}

{
  // An app's own scheme over the system's, on the page and what it draws.
  const page = () => [pageDark(), document.documentElement.style.colorScheme, body.style.background];
  let systemDark = true;
  window.matchMedia = () => ({ matches: systemDark });
  setPageScheme("");
  check("a page as dark as the system", page(), [true, "dark", "rgb(18, 18, 20)"]);
  setPageScheme("light");
  check("a light app on a dark system", page(), [false, "light", "#ffffff"]);
  setPageScheme("");
  check("and the system's again", page(), [true, "dark", "rgb(18, 18, 20)"]);
  systemDark = false;
  setPageScheme("dark");
  check("a dark app on a light system", page(), [true, "dark", "rgb(18, 18, 20)"]);
  setPageScheme("");
  delete window.matchMedia;
}

{
  // A card's shadow is its box's, not a filter over all that is in it (which
  // the iPhone's Safari drew a stray rectangle for); words' is their shape's.
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent() {} });
  const float = (field, value) => [...varint(field * 8 + 5), ...new Uint8Array(new Float32Array([value]).buffer)];
  const rgba = (...parts) => parts.flatMap((part, i) => float(i + 1, part));
  const SHADOW = 29, RADIUS = 35, FILL = 37, words = [...number(1, TEXT), ...string(2, "words")];
  const card = (alpha, ...more) => [...number(1, BOX), ...bytes(FILL, rgba(1, 1, 1, alpha)), ...more.flat(), ...bytes(45, words)];
  const shaded = (view) => [
    ...number(1, BOX), ...bytes(SHADOW, [...bytes(1, rgba(0, 0, 0, 0.25)), ...float(2, 24), ...float(3, 0), ...float(4, 12)]), ...bytes(45, view),
  ];
  let tree = null;
  const shadows = async (...ops) => {
    tree = applyPatch(tree, Uint8Array.from(ops.flat()), renderer.layers);
    renderer.render(tree);
    await committed();
    const found = [];
    (function walk(node) {
      if (node.style && (node.style.boxShadow || node.style.filter)) found.push([node.style.boxShadow || "", node.style.filter || "", node.style.borderRadius || ""]);
      node.childNodes.forEach(walk);
    })(container);
    return found;
  };
  const box = "0px 12px 48px rgba(0,0,0,0.25)", shape = "drop-shadow(0px 12px 24px rgba(0,0,0,0.25))";
  check("a filled card's shadow", await shadows(whole("n", shaded(card(1, double(RADIUS, 28))))), [[box, "", "28px"]]);
  check("the card made see-through", await shadows(whole("n.0", card(0.5))), [["", shape, ""]]);
  check("and filled again", await shadows(whole("n.0", card(1))), [[box, "", ""]]);
  check("a moved card's", await shadows(whole("n.0", card(1, double(46, 5)))), [["", shape, ""]]);
  check("words'", await shadows(whole("n.0", words)), [["", shape, ""]]);

  // Clipped to a rounded shape with no fill: a filter, on a layer of its own,
  // which moving the card adds to and leaves as it was.
  const layered = () => {
    const found = [];
    (function walk(node) {
      if (node.style && node.style.willChange) found.push(node.style.willChange);
      node.childNodes.forEach(walk);
    })(container);
    return found;
  };
  check("words' has no layer", layered(), []);
  const clipped = (inside, ...more) => [
    ...number(1, BOX), ...bytes(SHADOW, [...bytes(1, rgba(0, 0, 0, 0.25)), ...float(2, 24), ...float(3, 0), ...float(4, 12)]),
    ...double(RADIUS, 28), ...double(46, 0), ...double(47, 0), ...inside, ...more.flat(),
  ];
  check("a clipped card's shadow", await shadows(whole("n", clipped(bytes(45, words)))), [["", shape, "28px"]]);
  check("on a layer of its own", layered(), ["filter"]);
  tree = applyPatch(tree, Uint8Array.from(attributes("n", clipped([], double(46, 5)))), renderer.layers);
  renderer.render(tree);
  check("a clipped card moved", layered(), ["transform, opacity, filter"]);
  await new Promise((resolve) => setTimeout(resolve, 450));
  check("and still again", layered(), ["filter"]);
  // Its border, an overlay, is round the clip: the shadow's box has no corners.
  const param = (key, value) => bytes(24, [...string(1, key), ...string(2, value)]);
  const bordered = [
    ...number(1, BOX), ...bytes(45, [...number(1, BOX), ...double(RADIUS, 28), ...bytes(45, words)]),
    ...bytes(45, [...number(1, SHAPE), ...double(12, 1), ...bytes(11, rgba(0, 0, 0, 1)), ...param("layer", "overlay")]),
  ];
  await shadows(whole("n", shaded(bordered)));
  check("a clipped card with a border has one", layered(), ["filter"]);
}

console.log(failures ? `${failures} failed` : "all passed");
// The DOM core's message ports would keep Node running.
process.exit(failures ? 1 : 0);
