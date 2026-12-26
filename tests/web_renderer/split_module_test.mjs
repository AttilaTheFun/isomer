// An app's module in parts (split_module.js): a call to a function of a part
// goes there once the part is in place; before, it brings the part itself; a
// part of another build is refused.

import { OtherBuildError, joinParts, moduleParts } from "./split_module.js";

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
const first = wasm(
  TYPE,
  section(2, [1], text("placeholder.1"), text("0"), [0, 0]),
  section(3, [1, 0]),
  section(4, [1, 0x70, 0, 1]),
  section(7, [2], text("call"), [0, 1], text(TABLE), [1, 0]),
  section(9, [1, 0, 0x41, 0, 0x0b, 1, 0]),
  section(10, [1, 9, 0, 0x20, 0, 0x41, 0, 0x11, 0, 0, 0x0b]),
  custom({ build: "b1", parts: [{ name: "1", file: "app.1.wasm" }] }),
);
// The part: a function that doubles x, in the slot.
const part = (build) => wasm(
  TYPE,
  section(2, [1], text("primary"), text(TABLE), [1, 0x70, 0, 1]),
  section(3, [1, 0]),
  section(9, [1, 0, 0x41, 0, 0x0b, 1, 0]),
  section(10, [1, 7, 0, 0x20, 0, 0x20, 0, 0x6a, 0x0b]),
  custom({ build }),
);
const start = (options) => {
  const asked = [];
  const parts = moduleParts(first, "https://site.example/app/app.wasm?v=12", {
    compile: async (url) => { asked.push(`behind ${url}`); return options.compile(); },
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
  await joinParts(start({ compile: () => part("b2") }).parts);
  const second = await joinParts(start({ compile: () => part("b2") }).parts).catch((error) => error);
  check("a page of another build is loaded anew, once", [reloads, second instanceof OtherBuildError], [1, true]);
  await joinParts(start({ compile: () => part("b1") }).parts);
  await joinParts(start({ compile: () => part("b2") }).parts);
  check("and again after one that fitted", reloads, 2);
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
