// What a wasm guest (a bundle a page runs through hot_host.js) has on the
// page: secure items and callbacks of its own, and links that open apart.
// The guest is this test's, calling the host's imports itself.

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

// The page: a document with nothing in it, and its storage.
class FakeNode {
  constructor(name) {
    Object.assign(this, { localName: name, childNodes: [], parentNode: null, dataset: {} });
    this.style = { setProperty(key, value) { this[key] = value; } };
  }
  insertBefore(node, before) {
    const at = before ? this.childNodes.indexOf(before) : this.childNodes.length;
    this.childNodes.splice(at, 0, node);
    node.parentNode = this;
    return node;
  }
  appendChild(node) { return this.insertBefore(node, null); }
  setAttribute() {}
  removeAttribute() {}
  addEventListener() {}
  removeEventListener() {}
}
const items = new Map();
let reduced = false;
const opened = [];
globalThis.localStorage = {
  getItem: (key) => items.get(key) ?? null, setItem: (key, value) => { items.set(key, String(value)); },
  removeItem: (key) => { items.delete(key); }, key: (at) => [...items.keys()][at] ?? null, get length() { return items.size; },
};
globalThis.location = { href: "https://page.example/", pathname: "/", search: "" };
globalThis.document = {
  body: new FakeNode("body"), head: new FakeNode("head"), documentElement: new FakeNode("html"),
  createElement: (name) => new FakeNode(name), createElementNS: (_, name) => new FakeNode(name),
  getElementById: () => null, addEventListener() {}, removeEventListener() {},
};
globalThis.requestAnimationFrame = () => 0;
globalThis.ResizeObserver = class { observe() {} unobserve() {} disconnect() {} };
globalThis.window = Object.assign(globalThis, {
  innerWidth: 400, innerHeight: 800, addEventListener() {}, removeEventListener() {},
  matchMedia: (query) => ({ get matches() { return query.includes("reduced-motion") && reduced; }, addEventListener() {}, removeEventListener() {} }),
  open: (...address) => { opened.push(address); },
});

/** Runs a guest under `bundleIdentifier`: the imports the host gave it, as a
 *  guest calls them. */
const encoder = new TextEncoder(), decoder = new TextDecoder();
const instantiate = WebAssembly.instantiate;
async function guest(bundleIdentifier) {
  const memory = { buffer: new ArrayBuffer(1 << 20) };
  let top = 8;
  const put = (bytes) => { const at = top; top += bytes.length; new Uint8Array(memory.buffer, at, bytes.length).set(bytes); return at; };
  let imports;
  const alloc = (length) => put(new Uint8Array(length));
  const nothing = () => {};
  WebAssembly.compile = async () => ({});
  WebAssembly.Module.imports = () => [];
  WebAssembly.instantiate = async (_, given) => {
    imports = given;
    return { exports: {
      memory, swift_ffi_alloc: alloc, iso_hot_alloc: alloc, iso_hot_free: nothing, iso_hot_event: nothing, _initialize: nothing,
      iso_hot_start: nothing, iso_hot_render: nothing, iso_hot_resize: nothing, iso_hot_set_color_scheme: nothing,
    } };
  };
  const handle = await runHotBundle({ wasm: new Uint8Array(0), container: new FakeNode("div"), bundleIdentifier });
  WebAssembly.instantiate = instantiate;
  const taken = (packed) => new Uint8Array(memory.buffer, Number(packed & 0xffffffffn), Number(packed >> 32n)).slice();
  const invoke = (id, bytes) => { const at = put(bytes); return taken(imports.swift_ffi.closure_invoke(id, at, bytes.length)); };
  /** The callback of the dependency at `key`, its answer's last number. */
  const dependency = (key) => {
    const name = encoder.encode(key);
    const answer = taken(imports.swift_ffi.dependency_get(put(name), name.length));
    return Number(new DataView(answer.buffer).getBigInt64(answer.length - 8, true));
  };
  const store = dependency("isomerSecureStore");
  return {
    imports, invoke, store, stop: () => handle.stop(),
    command(key, value) {
      const k = encoder.encode(key), v = encoder.encode(value);
      imports.iso_hot.platform_command(put(k), k.length, put(v), v.length);
    },
    value(key) {
      const k = encoder.encode(key), out = put(new Uint8Array(8));
      const length = imports.iso_hot.host_value(put(k), k.length, out, 8);
      return length < 0 ? null : decoder.decode(new Uint8Array(memory.buffer, out, length));
    },
    ask: (...call) => JSON.parse(decoder.decode(invoke(store, encoder.encode(JSON.stringify(call))))),
  };
}

const { runHotBundle } = await import("./hot/hot_host.js");
const { createSecureStoreHost } = await import("./hot/runtime/network.js");
const { Runtime, errorMessageOf, foreignObjects, pendingCalls, registerForeign } = await import("./hot/swift_ffi_runtime.js");

// The page's own app has an item, and calls of its own.
const page = createSecureStoreHost();
page.write("com.example.app", "account", encoder.encode("the page's"));
const pageRuntime = new Runtime({ memory: null });
let called = 0;
const pageCallback = registerForeign(() => { called += 1; return encoder.encode("the page's"); }, pageRuntime);
const unowned = registerForeign(() => { called += 1; return new Uint8Array(0); });
let resolved = 0;
pendingCalls.set(77, { runtime: pageRuntime, resolve: () => { resolved += 1; }, decode: () => null });

const one = await guest("example.one");
const two = await guest("example.two");
check("a guest starts with a store of its own", one.ask("read", "com.example.app", "account"), { found: false, value: "" });
one.ask("write", "com.example.app", "account", "one's");
check("it keeps its own by that name", one.ask("read", "com.example.app", "account"), { found: true, value: "one's" });
check("the page's is as it was", decoder.decode(page.read("com.example.app", "account").value), "the page's");
check("another guest finds neither", two.ask("read", "com.example.app", "account"), { found: false, value: "" });
const again = await guest("example.one");
check("the same guest finds its own again", again.ask("read", "com.example.app", "account").value, "one's");

const refused = (guest, id) => errorMessageOf(guest.invoke(id, new Uint8Array(0)));
check("a guest doesn't call the page's callback", [refused(one, pageCallback), called], [`no foreign object ${pageCallback}`, 0]);
check("nor one nobody owns", [refused(one, unowned), called], [`no foreign object ${unowned}`, 0]);
check("nor another guest's", refused(one, two.store), `no foreign object ${two.store}`);
one.imports.swift_ffi.foreign_release(pageCallback);
one.imports.swift_ffi.foreign_release(two.store);
check("nor frees them", [foreignObjects.has(pageCallback), foreignObjects.has(two.store)], [true, true]);
one.imports.swift_ffi.foreign_release(one.store);
check("it frees its own", foreignObjects.has(one.store), false);
one.imports.swift_ffi.async_complete(77, 0, 0);
check("nor answers the page's calls", [resolved, pendingCalls.has(77)], [0, true]);

two.command("openURL", "javascript:alert(1)");
two.command("openURL", "https://example.com/");
check("it opens links alone, with no way back to the page", opened, [["https://example.com/", "_blank", "noopener"]]);

check("it reads the system's Reduce Motion", [one.value("reduceMotion"), (reduced = true, one.value("reduceMotion"))], ["0", "1"]);
check("and no other value", one.value("pasteboard"), null);

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
