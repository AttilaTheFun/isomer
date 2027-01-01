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
async function guest(bundleIdentifier, options = {}) {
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
  const handle = await runHotBundle({ wasm: new Uint8Array(0), container: new FakeNode("div"), bundleIdentifier, ...options });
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
    imports, invoke, store, stop: () => handle.stop(), tree: () => handle.tree(),
    render: (bytes) => imports.iso_hot.render_tree(put(bytes), bytes.length),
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

// Pictures a guest's ImageIO decoded (a `CGImage`): their bytes come with the
// frame that first shows them, which is drawn once they are decoded, whole
// and in order, and each is let go when the guest lets go of it.
const { createRasterHost } = await import("./hot/runtime/raster.js");
const bytesOf = (...parts) => parts.flat();
const field = (number, bytes) => bytesOf((number << 3 | 2) < 128 ? [number << 3 | 2] : [(number << 3 | 2) & 127 | 128, number >> 4], [bytes.length], bytes);
const words = (text) => [...encoder.encode(text)];
// tree.proto: Patch.ops = 1 { path = 1, node = 2 }, Node { kind = 1, src = 16, params = 24 { key = 1, value = 2 } }.
const frameOf = (source, data) => bytesOf(field(1, bytesOf(field(1, words("n")), field(2, bytesOf([1 << 3, 7], field(16, words(source)),
  data ? field(24, bytesOf(field(1, words("imageData")), field(2, words(data)))) : [])))));
const decodes = [];
let closed = 0;
globalThis.createImageBitmap = () => new Promise((resolve, reject) => decodes.push({ resolve: () => resolve({ width: 4, height: 2, close() { closed += 1; } }), reject }));
Object.defineProperty(globalThis, "navigator", { configurable: true, value: { gpu: {} } });
globalThis.OffscreenCanvas = class { getContext() { return {}; } };
globalThis.getComputedStyle ??= () => ({});
const settle = async () => { for (let i = 0; i < 20; i++) await Promise.resolve(); };
async function picturesGuest() {
  const drawn = [];
  const bridge = new Proxy({ applyPatch: (bytes) => drawn.push(bytes) }, { get: (own, key) => own[key] ?? (() => {}) });
  const made = await guest("example.pictures", { webGPUHost: async () => ({ bridge, unmount() {} }) });
  return { ...made, drawn, frame: (source, data) => made.render(frameOf(source, data)) };
}
const artist = await picturesGuest();
const raster = createRasterHost();
const [blue, orange] = ["isomer-image://cg-a-1", "isomer-image://cg-a-2"];
artist.frame(blue, "AAEC");
check("a frame waits for its picture", [artist.drawn.length, decodes.length], [0, 1]);
artist.frame("star");
artist.frame(orange, "AwQ=");
check("those after it wait too", artist.drawn.length, 0);
decodes[1].resolve();
await settle();
check("one decoded first overtakes none", artist.drawn.length, 0);
decodes[0].resolve();
await settle();
check("they are drawn in order", artist.drawn.map((bytes) => decoder.decode(bytes).match(/cg-a-\d|star/)[0]), ["cg-a-1", "star", "cg-a-2"]);
check("with the picture there at once", raster.imageInfo(orange, true), { state: 1, width: 4, height: 2 });
check("the tree keeps none of its bytes", artist.tree(), { k: "image", src: orange });
artist.command("releaseImage", orange);
check("a picture let go of stays for the frame that shows it", closed, 0);
artist.frame("star");
check("and goes with the next", [artist.drawn.length, closed], [4, 1]);
artist.command("releaseImage", "isomer-image://another's");
artist.frame(orange, "AwQ=");
decodes[2].reject(new Error("no picture"));
await settle();
check("one that can't be decoded holds no frame up", artist.drawn.length, 5);
artist.frame(blue, "AAEC");
artist.stop();
decodes[3].resolve();
await settle();
check("a stopped guest draws no more and keeps no picture", [artist.drawn.length, closed], [5, 3]);

// A guest may be anybody's: one that names the page's picture, or another
// guest's, leaves it as it is, and so does its end.
const { registerImageBytes, resolveImageSource } = await import("./hot/runtime/raster.js");
const [owner, thief] = [await picturesGuest(), await picturesGuest()];
const theirs = "isomer-image://cg-b-1", pages = "isomer-image://logo";
registerImageBytes(pages, new Uint8Array([1]));
owner.frame(theirs, "AAEC");
decodes.at(-1).resolve();
await settle();
const before = [resolveImageSource(theirs), resolveImageSource(pages), decodes.length, closed];
const after = () => [resolveImageSource(theirs), resolveImageSource(pages), decodes.length, closed];
thief.frame(theirs, "AwQ=");
thief.frame(pages, "AwQ=");
thief.frame("https://example.com/logo.png", "AwQ=");
thief.command("releaseImage", theirs);
thief.frame("star", "not base64!");
await settle();
check("a guest's picture takes nobody else's place", [after(), resolveImageSource("https://example.com/logo.png")], [before, "https://example.com/logo.png"]);
check("nor holds up its frames", thief.drawn.length, 4);
thief.stop();
check("nor does its end", after(), before);

// The page's own picture, let go of: no address, and no canvas keeps it.
globalThis.fetch = async () => ({ ok: true, blob: async () => null });
const pagesOwn = createRasterHost();
pagesOwn.imageInfo(pages, true);
await settle();
decodes.at(-1).resolve();
await settle();
const loaded = pagesOwn.imageInfo(pages, true).state;
registerImageBytes(pages, new Uint8Array());
check("the page's picture goes", [loaded, resolveImageSource(pages), pagesOwn.imageInfo(pages, true).state], [1, pages, 0]);
check("the owner's is drawn still", createRasterHost().imageInfo(theirs, true).state, 1);
owner.frame(pages + "2", "AAEC");
registerImageBytes(pages + "2", new Uint8Array([2]));
const own = resolveImageSource(pages + "2");
decodes.at(-1).resolve();
await settle();
owner.stop();
check("the page's takes a guest's", [resolveImageSource(pages + "2") === own, own.startsWith("blob:"), resolveImageSource(theirs)], [true, true, theirs]);

// A picture whose decoding never ends holds its frame, and those after it,
// for a second; an error in one of them stops none of the others.
const slow = await picturesGuest();
const draw = slow.drawn.push;
slow.drawn.push = function (bytes) {
  draw.call(this, bytes);
  if (decoder.decode(bytes).includes("torn")) throw new Error("torn");
};
const reported = [];
globalThis.reportError = (error) => reported.push(error.message);
slow.frame("isomer-image://cg-c-1", "AAEC");
slow.frame("torn");
slow.frame("star");
await new Promise((resolve) => setTimeout(resolve, 500));
check("a frame waits half a second", slow.drawn.length, 0);
await new Promise((resolve) => setTimeout(resolve, 700));
check("and no longer than one, with those after it", [slow.drawn.length, reported], [3, ["torn"]]);
slow.frame("star");
check("the next is drawn as it comes", slow.drawn.length, 4);
decodes.at(-1).resolve();
await settle();
check("the picture is there when it is", createRasterHost().imageInfo("isomer-image://cg-c-1", true).state, 1);
slow.stop();

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
