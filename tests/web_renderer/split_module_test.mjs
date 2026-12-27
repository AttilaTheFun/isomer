// An app's module in parts (split_module.js): a call to a function of a part
// goes there once the part is in place; before, it brings the part itself; a
// part of another build is refused. An app cut off for want of a part isn't
// asked again, and its page is loaded again, once.

import { OtherBuildError, joinParts, moduleParts, silence } from "./split_module.js";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

// Modules as wasm-split writes them, their sections by hand: a function type
// (i32) -> i32, and a table of one slot.
const text = (string) => [string.length, ...new TextEncoder().encode(string)];
const section = (id, ...body) => [id, body.flat().length, ...body.flat()];
const custom = (value) => {
  const body = [...text("isomer.parts"), ...new TextEncoder().encode(JSON.stringify(value))];
  return [0, (body.length & 127) | 128, body.length >> 7, ...body];
};
const wasm = (...sections) => new WebAssembly.Module(Uint8Array.from([0, 0x61, 0x73, 0x6d, 1, 0, 0, 0, ...sections.flat()]));
const TYPE = section(1, [1, 0x60, 1, 0x7f, 1, 0x7f]);
const TABLE = "__indirect_function_table";
// `call(x)` calls the table's first slot with x; the slot has the placeholder.
const inParts = (...files) => wasm(
  TYPE,
  section(2, [1], text("placeholder.1"), text("0"), [0, 0]),
  section(3, [1, 0]),
  section(4, [1, 0x70, 0, 1]),
  section(7, [2], text("call"), [0, 1], text(TABLE), [1, 0]),
  section(9, [1, 0, 0x41, 0, 0x0b, 1, 0]),
  section(10, [1, 9, 0, 0x20, 0, 0x41, 0, 0x11, 0, 0, 0x0b]),
  custom({ build: "b1", parts: files.map((file, index) => ({ name: String(index + 1), file })) }),
);
const first = inParts("app.1.wasm");
// The part: a function that doubles x, in the slot, unless it `fills` none.
const part = (build, fills = true) => wasm(
  TYPE,
  section(2, [1], text("primary"), text(TABLE), [1, 0x70, 0, 1]),
  section(3, [1, 0]),
  ...(fills ? [section(9, [1, 0, 0x41, 0, 0x0b, 1, 0])] : []),
  section(10, [1, 7, 0, 0x20, 0, 0x20, 0, 0x6a, 0x0b]),
  custom({ build }),
);
const start = (options, first = inParts("app.1.wasm")) => {
  const asked = [];
  const parts = moduleParts(first, "https://site.example/app/app.wasm?v=12", {
    compile: async (url, signal, cache) => { asked.push(`behind ${url}`); return options.compile(signal, cache); },
    now: (url) => { asked.push(`now ${url}`); return options.now(); },
  });
  const instance = new WebAssembly.Instance(first, parts.imports);
  parts.attach(instance);
  return { parts, asked, call: instance.exports.call };
};
const url = "https://site.example/app/app.1.wasm?v=12";
const RealModule = WebAssembly.Module;

check("a whole module has no parts", moduleParts(wasm(TYPE), "app.wasm"), null);
{
  let said = "";
  try { moduleParts(first, undefined); } catch (error) { said = error.message; }
  check("one in parts needs its address", said.includes("load it by its address"), true);
}

{
  const { parts, asked, call } = start({ compile: () => part("b1") });
  parts.begin();
  await new Promise((done) => setTimeout(done));
  check("downloaded, it waits to be put in place", parts.isWhole, false);
  let here = [];
  parts.next.then(() => here.push("next"));
  parts.all.then(() => here.push("all"));
  await new Promise((done) => setTimeout(done));
  check("what draws a MetalView waits", here, []);
  await parts.join();
  await new Promise((done) => setTimeout(done));
  check("no longer than for its part", here, ["next", "all"]);
  check("in place", [parts.isWhole, call(21), call(4)], [true, 42, 8]);
  check("asked for once, beside the first and with its stamp", asked, [`behind ${url}`]);
}
{
  // Called while it downloads: the page gets it itself. What the first
  // request brings later changes nothing.
  let arrive;
  const { parts, asked, call } = start({ compile: () => new Promise((done) => { arrive = () => done(part("b1")); }), now: () => "bytes" });
  WebAssembly.Module = function (bytes) { return bytes === "bytes" ? part("b1") : new RealModule(bytes); };
  WebAssembly.Module.customSections = RealModule.customSections;
  const joined = parts.join();
  const info = console.info;
  console.info = () => {};
  check("called before it is here", call(5), 10);
  console.info = info;
  WebAssembly.Module = RealModule;
  arrive();
  await joined;
  check("and after", [call(6), asked], [12, [`behind ${url}`, `now ${url}`]]);
}
{
  const { parts } = start({ compile: () => part("b2") });
  const error = await parts.join().catch((error) => error);
  check("another build's part is refused", [error instanceof OtherBuildError, parts.isWhole], [true, false]);
}
{
  let tries = 0;
  const { parts, call } = start({ compile: () => { if (tries++ === 0) throw new Error("offline"); return part("b1"); } });
  check("a failed download says so", (await parts.join().catch((error) => error)).message, "offline");
  await parts.join();
  check("and is tried again", call(3), 6);
}
{
  // The page's own way: again after a second; and loaded anew, once, where
  // the site has another build by now.
  let tries = 0, reloads = 0;
  const warn = console.warn;
  console.warn = () => {};
  const { parts, call } = start({ compile: () => { if (tries++ === 0) throw new Error("offline"); return part("b1"); } });
  await joinParts(parts);
  console.warn = warn;
  check("the page tries again by itself", [tries, call(3)], [2, 6]);
  const kept = new Map();
  globalThis.sessionStorage = { getItem: (key) => kept.get(key) ?? null, setItem: (key, value) => { kept.set(key, value); }, removeItem: (key) => { kept.delete(key); } };
  globalThis.location = { href: "https://site.example/app/", reload: () => { reloads += 1; } };
  // (A page being loaded again does nothing more.)
  const gone = (parts) => Promise.race([joinParts(parts), new Promise((done) => setTimeout(done, 20, "gone"))]);
  check("nothing starts on a page of another build", await gone(start({ compile: () => part("b2") }).parts), "gone");
  const second = await joinParts(start({ compile: () => part("b2") }).parts).catch((error) => error);
  check("a page of another build is loaded anew, once", [reloads, second instanceof OtherBuildError], [1, true]);
  await joinParts(start({ compile: () => part("b1") }).parts);
  await gone(start({ compile: () => part("b2") }).parts);
  check("and again after one that fitted", reloads, 2);
}

// Calls that need a part which can't be had there and then. The page's
// storage and its reloads, and what the console is told, are the test's.
const said = [];
for (const level of ["info", "warn", "error"]) console[level] = (message) => { said.push(`${level}: ${message}`); };
const page = () => {
  const kept = new Map(), listeners = [];
  const it = { reloads: 0, online: () => listeners.splice(0).forEach((listener) => listener()) };
  globalThis.sessionStorage = { getItem: (key) => kept.get(key) ?? null, setItem: (key, value) => { kept.set(key, value); }, removeItem: (key) => { kept.delete(key); } };
  globalThis.location = { href: "https://site.example/app/", reload: () => { it.reloads += 1; } };
  globalThis.addEventListener = (_, listener) => { listeners.push(listener); };
  said.length = 0;
  return it;
};
const thrown = (call) => { try { return `gave ${call(5)}`; } catch (error) { return error; } };
const turns = () => new Promise((done) => setTimeout(done, 5));
/** The page's compile(bytes), for what `now` gives. */
const compiling = (modules, body) => {
  WebAssembly.Module = function (bytes) { return modules[bytes] ?? new RealModule(bytes); };
  WebAssembly.Module.customSections = RealModule.customSections;
  try { return body(); } finally { WebAssembly.Module = RealModule; }
};
{
  // Offline, while the part downloads; then online again.
  const it = page();
  let isOnline = false;
  const signals = [];
  const { parts, call } = start({
    compile: (signal) => {
      signals.push(signal);
      if (signals.length === 1) return new Promise((_, fail) => signal.addEventListener("abort", () => fail(signal.reason)));
      signal.throwIfAborted();
      if (!isOnline) throw new Error("offline");
      return part("b1");
    },
    now: () => { throw new Error("offline, now"); },
  });
  check("a page not loaded again is not cautious", parts.isCautious, false);
  let cutOff = false;
  parts.broken.then(() => { cutOff = true; });
  const joined = joinParts(parts);
  await turns();
  check("a call that can't have its part throws", thrown(call).message, "offline, now");
  await turns();
  check("the app is cut off, and the page waits", [cutOff, parts.isBroken, it.reloads], [true, true, 0]);
  await joined;
  isOnline = true;
  it.online();
  await turns();
  check("online again, it has the part and is loaded again", [it.reloads, parts.isWhole], [1, false]);
  check("each try had a signal of its own", [new Set(signals).size === signals.length, signals.map((signal) => signal.aborted)],
    [true, signals.map((_, index) => index === 0)]);
  // The page as it is loaded again: every part before the app starts.
  let cached;
  const again = start({ compile: (_, cache) => { cached = cache; return part("b1"); } });
  check("then it is cautious", again.parts.isCautious, true);
  await joinParts(again.parts);
  check("and asks the site about what the browser kept", cached, "no-cache");
  check("and has them all", [again.parts.isWhole, again.call(4), it.reloads], [true, 8, 1]);
  check("until the next page", start({ compile: () => part("b1") }).parts.isCautious, false);
}
{
  // The site has another build by then.
  const it = page();
  const { parts, asked, call } = start({ compile: () => new Promise(() => {}), now: () => "other" });
  joinParts(parts);
  await turns();
  const error = compiling({ other: part("b2") }, () => thrown(call));
  await turns();
  check("a call that gets another build's part throws", [error instanceof OtherBuildError, parts.isBroken], [true, true]);
  check("and the page is loaded again, without more requests", [it.reloads, asked.length], [1, 2]);
  const again = start({ compile: () => part("b2"), now: () => "other" });
  compiling({ other: part("b2") }, () => thrown(again.call));
  await turns();
  check("once", [it.reloads, said.filter((line) => line.startsWith("error")).length], [1, 1]);
}
{
  // A part that says it is of this build, and isn't: its slot is as it was.
  const it = page();
  const { parts, call } = start({ compile: () => part("b1", false) });
  await parts.join();
  const error = thrown(call);
  check("a slot its part left alone says so", [error instanceof OtherBuildError, error.message], [true, `${url} lacks the function of slot 0`]);
  await turns();
  check("and the page is loaded again", it.reloads, 1);
}
{
  // What the app is downloading goes before the parts it isn't likely to want.
  const { parts, asked } = start({ compile: () => part("b1") }, inParts("app.1.wasm", "app.2.wasm", "app.3.wasm"));
  const files = () => asked.map((line) => line.match(/app\.\d/)[0]);
  let arrive;
  const joined = joinParts(parts, null, () => new Promise((done) => { arrive = done; }));
  await turns();
  check("the part wanted next doesn't wait for the app's downloads", [files(), parts.isWhole], [["app.1"], false]);
  arrive();
  await joined;
  check("the others do, then come together", [files(), parts.isWhole], [["app.1", "app.2", "app.3"], true]);
}
{
  class App { isoRender() { return "drawn"; } }
  const app = new App();
  silence(app);
  check("an app cut off isn't asked again", [app.isoRender(), new App().isoRender()], [null, "drawn"]);
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
