// `files.replace` (file_system.js): a file replaced only if what is stored is
<<<<<<< 11d3137843cb7de91b15662f23af4f9d5b0ffe62
// still what the caller began from, and `files.refresh`, which reads what is
=======
// still what the caller began from, `files.replaceAll`, several or none, and `files.refresh`, which reads what is
>>>>>>> 88e7c2c724c444a8db99e5dda8df0da08e33e551
// stored and writes nothing, with several tabs of one app open. Each
// tab is a fresh import of file_system.js; IndexedDB and localStorage are
// theirs together, as an origin's are. The IndexedDB here, in memory, runs
// its transactions one after another as the browser's readwrite ones do:
// each one's requests in order, on a copy that counts once it commits.

const typeRank = (k) => (typeof k === "number" ? 0 : typeof k === "string" ? 1 : 2);
function compare(a, b) {
  if (typeRank(a) !== typeRank(b)) return typeRank(a) - typeRank(b);
  if (!Array.isArray(a)) return a < b ? -1 : a > b ? 1 : 0;
  for (let i = 0; i < Math.min(a.length, b.length); i++) {
    const c = compare(a[i], b[i]);
    if (c) return c;
  }
  return a.length - b.length;
}
const fake = { records: new Map(), queue: Promise.resolve(), fail: 0 };
globalThis.IDBKeyRange = {
  bound: (lower, upper) => ({ includes: (k) => compare(lower, k) <= 0 && compare(k, upper) <= 0 }),
};
const turn = () => new Promise((resolve) => setTimeout(resolve));
function transaction(store, mode) {
  const requests = [];
  let working;
  let aborted = false;
  const tx = {
    error: null, commit() {}, abort() { aborted = true; },
    objectStore: () => ({ put, delete: remove, getAll: (range) => ask(() => within(range).map((r) => r.value)), getAllKeys: (range) => ask(() => within(range).map((r) => r.key)) }),
  };
  const ask = (run) => { const r = { run }; requests.push(r); return r; };
  const within = (range) => [...working.values()].filter(({ key }) => range.includes(key)).sort((a, b) => compare(a.key, b.key));
  const writes = () => { if (mode !== "readwrite") throw new Error("ReadOnlyError"); };
  const put = (value, key) => { writes(); const kept = structuredClone(value); ask(() => void working.set(JSON.stringify(key), { key, value: kept })); };
  const remove = (keyOrRange) => writes() ?? ask(() => {
    for (const [text, { key }] of working) {
      if (keyOrRange.includes(key) && !Array.isArray(keyOrRange) || Array.isArray(keyOrRange) && compare(key, keyOrRange) === 0) working.delete(text);
    }
  });
  fake.queue = fake.queue.then(async () => {
    await turn();
    working = new Map(fake.records);
    while (requests.length && !aborted) {
      const r = requests.shift();
      r.result = r.run();
      if (r.onsuccess) r.onsuccess();
      await turn();
    }
    if (fake.fail > 0) { fake.fail -= 1; aborted = true; tx.error = new Error("QuotaExceededError"); }
    if (aborted) return tx.onabort && tx.onabort();
    fake.records = working;
    if (tx.oncomplete) tx.oncomplete();
  });
  return tx;
}
globalThis.indexedDB = { open: () => { const r = { result: { transaction } }; setTimeout(() => r.onsuccess()); return r; } };
const storage = new Map();
globalThis.localStorage = {
  getItem: (k) => (storage.has(k) ? storage.get(k) : null),
  setItem: (k, v) => storage.set(k, String(v)),
  removeItem: (k) => storage.delete(k),
};
globalThis.window = { addEventListener() {} };
globalThis.document = { addEventListener() {}, visibilityState: "visible" };

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

// --- A tab: its files, as text, and a guest's ordinary writes.
const KEY = "example.files", PATH = "/home/app/Documents/Notes.swift", REL = "Documents/Notes.swift";
const encode = (text) => (text === null ? null : new TextEncoder().encode(text));
const decode = (data) => (data ? new TextDecoder().decode(data) : null);
let tabs = 0;
async function open() {
  const { openAppFiles } = await import(`./file_system.js?tab=${++tabs}`);
  const files = await openAppFiles(KEY);
  const memory = new WebAssembly.Memory({ initial: 8 });
  const wasi = files.wasi(() => memory);
  const bytes = new Uint8Array(memory.buffer);
  const view = new DataView(memory.buffer);
  const name = encode(PATH);
  const opened = (oflags) => {
    bytes.set(name, 64);
    const error = wasi.path_open(3, 0, 64, name.length, oflags, (1n << 1n) | (1n << 6n), 0n, 0, 0);
    if (error) throw new Error(`open: ${error}`);
    return view.getUint32(0, true);
  };
  const tab = {
    files,
    read: () => decode(files.read(PATH)),
    // Written as Foundation does: made or emptied, then written.
    write(text) {
      const fd = opened(1 | 8);
      const data = encode(text);
      bytes.set(data, 4096);
      view.setUint32(8, 4096, true);
      view.setUint32(12, data.length, true);
      if (wasi.fd_write(fd, 8, 1, 16)) throw new Error("write");
      wasi.fd_close(fd);
    },
    remove() { bytes.set(name, 64); if (wasi.path_unlink_file(3, 64, name.length)) throw new Error("unlink"); },
    openForReading: () => opened(0),
    readFrom(fd) {
      view.setUint32(8, 4096, true);
      view.setUint32(12, 1000, true);
      if (wasi.fd_pread(fd, 8, 1, 0n, 16)) throw new Error("pread");
      return decode(bytes.slice(4096, 4096 + view.getUint32(16, true)));
    },
    async replace(expected, data) {
      const { replaced, current } = await files.replace(PATH, { expected: encode(expected), data: encode(data) });
      return replaced ? "replaced" : { current: decode(current) };
    },
    refresh: async () => decode(await files.refresh(PATH)),
  };
  return tab;
}
const stored = async () => (await open()).read();

// Two tabs, one of them with an old copy.
const a = await open();
check("a new file, where there is none", await a.replace(null, "original"), "replaced");
check("is stored", await stored(), "original");
const b = await open();
const reader = b.openForReading();
check("tab A replaces it", await a.replace("original", "newer A"), "replaced");
check("tab B still has the old copy", b.read(), "original");
check("tab B's replacement of the old one is refused, with what is stored", await b.replace("original", "stale B"), { current: "newer A" });
check("nothing was written", await stored(), "newer A");
check("tab B's copy is the stored one now", [b.read(), b.readFrom(reader)], ["newer A", "newer A"]);
check("from which it can go on", await b.replace("newer A", "B after A"), "replaced");
check("stored", await stored(), "B after A");
check("a file already there isn't made anew", await a.replace(null, "again"), { current: "B after A" });

// At the same time: one of them, whichever, never both.
const results = await Promise.all([a.replace("B after A", "from A"), b.replace("B after A", "from B")]);
const won = results.indexOf("replaced");
check("of two at once one is refused", results.filter((r) => r === "replaced").length, 1);
check("and told the other's", results[1 - won], { current: ["from A", "from B"][won] });
check("whose bytes are stored", await stored(), ["from A", "from B"][won]);
const current = await stored();
check("two of one tab's go one after the other", await Promise.all([a.replace(current, "first"), a.replace("first", "second")]), ["replaced", "replaced"]);

// Deleted in another tab.
const c = await open();
a.remove();
await a.files.flush();
check("a file deleted elsewhere", await c.replace("second", "mine"), { current: null });
check("is gone here too", c.read(), null);
check("and can be made again", await c.replace(null, "mine"), "replaced");

// This tab's own ordinary writes, not stored yet, come first.
c.write("typed");
check("a tab's own writes are stored before it compares", await c.replace("typed", "saved"), "replaced");
check("saved", await stored(), "saved");
// One made while the replacement is on its way is a later one.
const going = c.replace("saved", "replaced text");
await turn();
c.write("typed meanwhile");
check("a write made meanwhile", [await going, c.read()], ["replaced", "typed meanwhile"]);
await c.files.flush();
check("is stored after it, whole", await stored(), "typed meanwhile");

// Shorter and longer than a block, and to nothing.
const long = "x".repeat(200000);
check("many blocks", [await c.replace("typed meanwhile", long), (await stored()) === long], ["replaced", true]);
check("fewer again", [await c.replace(long, "short"), await stored()], ["replaced", "short"]);
check("an empty file is a file", [await c.replace("short", ""), await stored(), await c.replace(null, "no")], ["replaced", "", { current: "" }]);
check("no blocks are left behind", [...fake.records.values()].filter(({ key }) => key[1] === REL).length, 1);

// A file kept whole, as before blocks.
fake.records.set(JSON.stringify([KEY, REL]), { key: [KEY, REL], value: { type: "file", mtime: 1, data: encode("kept whole") } });
check("a record from before blocks is compared", await c.replace("other", "no"), { current: "kept whole" });
check("and replaced", [await c.replace("kept whole", "in blocks"), await stored()], ["replaced", "in blocks"]);

// A page that left before its write was stored has it in its journal.
const journal = (entry) => localStorage.setItem(`isomer-files:${KEY}`, JSON.stringify({ [REL]: entry, "Documents/Other.txt": null }));
journal({ type: "file", size: 7, mtime: 2, blocks: { 0: btoa("left it") } });
check("a closed page's journal counts as stored", await c.replace("in blocks", "no"), { current: "left it" });
check("after a replacement", await c.replace("left it", "the last word"), "replaced");
check("the journal says nothing of the file any more", JSON.parse(localStorage.getItem(`isomer-files:${KEY}`)), { "Documents/Other.txt": null });
check("so the next page has the replacement", await stored(), "the last word");

// The tabs opened above write on the journal they found first.
const settled = async () => { for (let i = 0; i < 5; i++) { await turn(); await fake.queue; } };

// Read again, nothing written.
await settled();
const before = JSON.stringify([...fake.records]), kept = JSON.stringify([...storage]);
check("what another tab stored is read", [b.read() === "the last word", await b.refresh()], [false, "the last word"]);
check("and is this tab's copy, on an open descriptor too", [b.read(), b.readFrom(reader)], ["the last word", "the last word"]);
check("as is what is stored already", await b.refresh(), "the last word");
check("nothing was written", [JSON.stringify([...fake.records]) === before, JSON.stringify([...storage]) === kept], [true, true]);
await a.refresh();
a.remove();
await a.files.flush();
check("a file deleted elsewhere is null", [await b.refresh(), b.read()], [null, null]);
check("a file made elsewhere is found", [await a.replace(null, "made in A"), await b.refresh()], ["replaced", "made in A"]);
b.write("typed in B");
check("a tab's own writes are stored before it reads", [await b.refresh(), await stored()], ["typed in B", "typed in B"]);
const both = [b.replace("typed in B", "edited"), b.refresh()];
check("after a replacement asked for first", await Promise.all(both), ["replaced", "edited"]);
const reading = b.refresh();
await turn();
b.write("typed meanwhile");
await reading;
check("a write made meanwhile stays", b.read(), "typed meanwhile");
await b.files.flush();
journal({ type: "file", size: 7, mtime: 3, blocks: { 0: btoa("left it") } });
check("a closed page's journal counts", await b.refresh(), "left it");
localStorage.removeItem(`isomer-files:${KEY}`);
check("put as it was", await c.replace("typed meanwhile", "the last word"), "replaced");

// Deleted only if unchanged.
const large = "x".repeat(200_000);
check("grown over several blocks", await c.replace("the last word", large), "replaced");
await b.refresh();
check("an edit another tab stored isn't deleted", [await c.replace(large, large + "!"), await b.replace(large, null), await stored()], ["replaced", { current: large + "!" }, large + "!"]);
check("and is this tab's copy now", b.read(), large + "!");
check("deleted once it is what was read", [await b.replace(large + "!", null), b.read(), await stored()], ["replaced", null, null]);
check("with every block", [...fake.records.keys()].filter((text) => JSON.parse(text)[1] === REL), []);
check("the tab still showing it is told", [await c.replace(large + "!", "typed on"), c.read()], [{ current: null }, null]);
check("what isn't there is deleted already", await c.replace(null, null), "replaced");
check("nor is that taken for something else", await c.replace("something", null), { current: null });
await b.replace(null, "again");
await c.refresh();
check("a deletion and an edit at once: one of them", (await Promise.all([b.replace("again", null), c.replace("again", "edited")])).filter((x) => x === "replaced").length, 1);
await c.refresh();
await c.replace(c.read(), "left alone");
journal({ type: "file", size: 7, mtime: 3, blocks: { 0: btoa("left it") } });
check("a closed page's journal counts for a deletion", await c.replace("left alone", null), { current: "left it" });
check("and goes with the file", [await c.replace("left it", null), await stored(), localStorage.getItem(`isomer-files:${KEY}`)], ["replaced", null, '{"Documents/Other.txt":null}']);
await settled();
await c.replace(null, "the last word");
fake.fail = 1;
check("a deletion that fails is an error", await c.replace("the last word", null).catch((error) => error.message), "QuotaExceededError");
check("with the file as it was", [c.read(), await stored()], ["the last word", "the last word"]);
check("data left out is an error, not a deletion", await c.files.replace(PATH, { expected: encode("the last word") }).catch((error) => error.name), "TypeError");

<<<<<<< 11d3137843cb7de91b15662f23af4f9d5b0ffe62
=======
// Several files, all or none.
await settled();
const at = (name) => `/home/app/Documents/${name}`;
const all = async (tab, entries) => {
  const { replaced, current } = await tab.files.replaceAll(entries.map(([name, expected, data]) => ({ path: at(name), expected: encode(expected), data: encode(data) })));
  return replaced ? "replaced" : current.map(decode);
};
const names = ["projects.json", "App.swift", "chat.json"];
const show = (tab) => names.map((name) => decode(tab.files.read(at(name))));
const p = await open(), q = await open();
check("three at once, one of them not there and staying so", await all(p, [["projects.json", null, "list 1"], ["App.swift", null, "app 1"], ["chat.json", null, null]]), "replaced");
check("are stored", [show(p), show(await open())], [["list 1", "app 1", null], ["list 1", "app 1", null]]);
check("a tab with old copies is told all of them, in order", await all(q, [["App.swift", null, "no"], ["chat.json", null, "no"], ["projects.json", null, "no"]]), ["app 1", null, "list 1"]);
check("and has them", show(q), ["list 1", "app 1", null]);
check("one file changed elsewhere", [await p.files.replace(at("chat.json"), { expected: null, data: encode("chat 1") }), await all(q, [["projects.json", "list 1", "list 2"], ["App.swift", "app 1", null], ["chat.json", null, "chat 2"]])], [{ replaced: true }, ["list 1", "app 1", "chat 1"]]);
check("and none is written", show(await open()), ["list 1", "app 1", "chat 1"]);
check("replaced, deleted and left alone together", [await all(q, [["projects.json", "list 1", "list 2"], ["App.swift", "app 1", null], ["chat.json", "chat 1", "chat 1"]]), show(q), show(await open())], ["replaced", ["list 2", null, "chat 1"], ["list 2", null, "chat 1"]]);
await Promise.all(names.map((name) => p.files.refresh(at(name))));
const race = await Promise.all([p, q].map((tab, i) => all(tab, [["projects.json", "list 2", `list of ${i}`], ["App.swift", null, `app of ${i}`], ["chat.json", "chat 1", `chat of ${i}`]])));
const first = race.indexOf("replaced");
check("two at once: one has all, the other none", [race.filter((answer) => answer === "replaced").length, race[1 - first], show(await open())], [1, show(p), [`list of ${first}`, `app of ${first}`, `chat of ${first}`]]);
await settled();
const kept3 = show(p);
fake.fail = 1;
check("a failure is an error", await all(p, names.map((name, i) => [name, kept3[i], "lost"])).catch((error) => error.message), "QuotaExceededError");
check("with every file as it was", [show(p), show(await open())], [kept3, kept3]);
localStorage.setItem(`isomer-files:${KEY}`, JSON.stringify({ "Documents/App.swift": { type: "file", size: 7, mtime: 4, blocks: { 0: btoa("left it") } }, "Documents/chat.json": null, "Documents/Other.txt": null }));
check("closed pages' journals count", await all(p, names.map((name, i) => [name, kept3[i], "no"])), [kept3[0], "left it", null]);
check("and are done with", [await all(p, [["projects.json", kept3[0], "list"], ["App.swift", "left it", "app"], ["chat.json", null, "chat"]]), show(await open()), JSON.parse(localStorage.getItem(`isomer-files:${KEY}`))], ["replaced", ["list", "app", "chat"], { "Documents/Other.txt": null }]);
check("a path twice, no entries, or one without its data", await Promise.all([[["chat.json", "a", "b"], ["chat.json", "a", "b"]], []].map((entries) => all(p, entries).catch((error) => error.name))
  .concat([p.files.replaceAll([{ path: at("chat.json"), expected: null }]).catch((error) => error.name), p.files.replaceAll([null]).catch((error) => error.name)])), ["TypeError", "TypeError", "TypeError", "TypeError"]);
check("write nothing", show(await open()), ["list", "app", "chat"]);
localStorage.setItem(`isomer-files:${KEY}`, '{"Documents/Other.txt":null}');

>>>>>>> 88e7c2c724c444a8db99e5dda8df0da08e33e551
// What can't be stored.
await settled();
fake.fail = 1;
check("a write that fails is an error", await c.replace("the last word", "lost").catch((error) => error.message), "QuotaExceededError");
check("with both copies as they were", [c.read(), await stored()], ["the last word", "the last word"]);
check("and the next one works", await c.replace("the last word", "kept"), "replaced");
for (const path of ["/tmp/a", "/home/app/", "/home/app/../a", "Documents/a"]) {
  check(`nor to read: ${path}`, await c.files.refresh(path).catch((error) => error.name), "TypeError");
  check(`not a path of the app's: ${path}`, await c.files.replace(path, { expected: null, data: encode("") }).catch((error) => error.name), "TypeError");
}
check("a directory read is an error", await c.files.refresh("/home/app/Documents").catch((error) => error.message), "/home/app/Documents is a directory");
check("a directory is an error", await c.files.replace("/home/app/Documents", { expected: null, data: encode("") }).catch((error) => error.message), "/home/app/Documents is a directory");

process.exit(failures ? 1 : 0);
