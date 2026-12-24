// A `.tabViewCustomization` sidebar keeps its arrangement so it survives a
// reload. The page's own app persists it in localStorage, under a fixed
// prefix so its key is its own. A guest keeps its arrangement in its own
// files (its @AppStorage), and the renderer never puts a guest's storage key
// to localStorage — so the key a guest sends can neither read nor change the
// page's own items.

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

// A localStorage that remembers every key touched, so a test can tell what
// the renderer read or wrote.
function makeStorage(seed = {}) {
  const map = new Map(Object.entries(seed));
  const reads = [];
  const writes = [];
  return {
    map, reads, writes,
    getItem(key) { reads.push(key); return map.has(key) ? map.get(key) : null; },
    setItem(key, value) { writes.push(key); map.set(key, String(value)); },
    removeItem(key) { writes.push(key); map.delete(key); },
  };
}

const { createDOMTreeRenderer } = await import("./dom_renderer.js");

const settle = () => new Promise((resolve) => setTimeout(resolve, 20));

// A `.tabViewCustomization` sidebar tab view whose @AppStorage names
// [storageKey]; [arrangement] is the binding's current value.
const sidebar = (storageKey, arrangement) => ({
  k: "box", ch: [{
    k: "hostView", view: "tabs", edit: "tabs",
    params: { style: "sidebarAdaptable", custom: "1", storageKey, arrangement, count: "0", dark: "0" },
    ch: [],
  }],
});

// Render one sidebar as a `guest` (or the page) over [storage], and report
// what it did to it.
async function run(guest, storage, storageKey, arrangement) {
  globalThis.localStorage = storage;
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent: () => {}, guest });
  renderer.render(sidebar(storageKey, arrangement));
  await settle();
  body.removeChild(container);
  delete globalThis.localStorage;
}

const VICTIM = "isomer-secure-store:dev.isomer.playground\u001fopenrouter-key";

// A guest naming one of the page's own items: it is neither read nor written.
{
  const storage = makeStorage({ [VICTIM]: "the-page-secret" });
  await run(true, storage, VICTIM, "");
  check("a guest never reads the key it names", storage.reads.includes(VICTIM), false);
  check("a guest never writes the key it names", storage.writes.includes(VICTIM), false);
  check("the page's item is unchanged", storage.map.get(VICTIM), "the-page-secret");
  check("a guest touches no localStorage at all", [...storage.reads, ...storage.writes], []);
}

// The page's own sidebar: it persists, but under the fixed prefix, never the
// bare key, and it moves a value saved before the prefix once.
{
  const storage = makeStorage({ "settings-tabs": "r:a,b" });
  await run(false, storage, "settings-tabs", "r:a,b");
  check("the page persists under the prefix", storage.map.get("iso-tab-arrangement:settings-tabs"), "r:a,b");
  check("the page's old bare value is moved away", storage.map.has("settings-tabs"), false);
  // The bare key is touched only to remove it during the one-time move, never
  // written as a store of its own.
  check("the bare key is only removed, once", storage.writes.filter((k) => k === "settings-tabs"), ["settings-tabs"]);
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
