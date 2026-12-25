// A guest's tree is anyone's, and the page's storage is the page's: no
// component a guest can ask for touches it, drawn or pressed. The kinds are
// read from the renderer itself, so that a new one is covered as it is added.

import { readFileSync } from "node:fs";
import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
// Storage that isn't to be had at all, as a browser that blocks it has it:
// reaching for it throws, and is written down.
const touched = [];
for (const name of ["localStorage", "sessionStorage", "indexedDB", "caches"]) {
  const get = () => { touched.push(name); throw new Error(`${name} is not the guest's`); };
  Object.defineProperty(globalThis, name, { configurable: true, get });
  Object.defineProperty(window, name, { configurable: true, get });
}
const { createDOMTreeRenderer } = await import("./dom_renderer.js");

// Every kind the renderer draws: `n.k`'s, and a hostView's `n.view`'s.
const source = readFileSync(new URL("./dom_renderer.js", import.meta.url), "utf8");
const casesAfter = (start, end) => {
  const from = source.indexOf(start);
  const to = source.indexOf(end, from);
  if (from < 0 || to < 0) throw new Error(`the renderer has no "${start}" … "${end}": point this test at where it picks a component`);
  return [...source.slice(from, to).matchAll(/case "(\w+)"/g)].map((match) => match[1]);
};
const kinds = new Set(["box", ...casesAfter("switch (n.k) {", "let lastTree")]);
const views = new Set([
  ...casesAfter("switch (n.view) {", "// --- Pop-up menus"),
  ...[...source.matchAll(/\bn(?:ode)?\.view === "(\w+)"/g)].map((match) => match[1]),
  "html:text", "unknown",
]);
kinds.delete("hostView");
// Every parameter the renderer reads by name, set.
const names = new Set([...source.matchAll(/\b(?:p|params|\(n\.params \|\| \{\}\))\.(\w+)/g)].map((match) => match[1]));
const styles = new Set([...source.matchAll(/\.style === "(\w+)"/g)].map((match) => match[1]));

// Trees of each kind: bare, in each style, and with each of the parameters
// set (one at a time: some draw something else instead), which the kinds that
// are drawn by their style have in each style.
const BY_STYLE = ["hostView tabs", "hostView picker"];
const text = (v) => ({ k: "text", v });
const trees = [];
for (const base of [...[...kinds].map((k) => ({ k, src: "one" })), ...[...views].map((view) => ({ k: "hostView", view }))]) {
  const name = base.view ? `hostView ${base.view}` : base.k;
  const whole = { ...base, v: "1", edit: "edit", tap: "tap", axis: "v", options: ["One", "Two"], ch: [text("one"), text("two")] };
  const always = { count: "2", storageKey: "a-page-item" };
  trees.push([name, { ...base, v: "", params: {}, ch: [] }]);
  for (const style of ["", ...styles]) {
    trees.push([name, { ...whole, params: { ...always, style } }]);
    for (const parameter of !style || BY_STYLE.includes(name) ? names : []) {
      if (!(parameter in always) && parameter !== "style") {
        trees.push([name, { ...whole, params: { ...always, style, [parameter]: "1" } }]);
      }
    }
  }
}

FakeNode.prototype.click = function click() { press(this, "click"); };
function press(element, type) {
  element.dispatchEvent({
    type, target: element, currentTarget: element, key: "Enter", button: 0, buttons: 1, pointerId: 1, pointerType: "mouse",
    clientX: 1, clientY: 1, deltaX: 0, deltaY: 1, touches: [{ clientX: 1, clientY: 1 }], changedTouches: [],
    dataTransfer: { setData() {}, getData: () => "", items: [], types: [] },
    stopPropagation() {}, preventDefault() {},
  });
}

/** Draws each tree and presses everything in it: which touched storage, and
 *  which couldn't be drawn. */
async function draw(guest, trees) {
  const found = { storage: new Set(), broken: new Set(), pressed: 0 };
  let current;
  const broke = (error) => { found.broken.add(`${current}: ${error?.message ?? error}`); };
  process.on("uncaughtException", broke);
  process.on("unhandledRejection", broke);
  for (const [name, node] of trees) {
    current = `${name} ${JSON.stringify(node.params)}`;
    touched.length = 0;
    const container = body.appendChild(new FakeNode("div"));
    const renderer = createDOMTreeRenderer({ container, guest, sendEvent() {} });
    try {
      renderer.render({ k: "box", ch: [node] }, true);
      if (!container.childNodes.length) throw new Error("nothing was drawn");
      for (const element of container.all()) {
        for (const type of Object.keys(element.listeners)) { found.pressed += 1; press(element, type); }
      }
      renderer.render({ k: "box", ch: [] }, true);
    } catch (error) { broke(error); }
    if (touched.length) found.storage.add(name);
    container.remove();
  }
  await committed();
  if (touched.length) found.storage.add("afterwards");
  process.off("uncaughtException", broke);
  process.off("unhandledRejection", broke);
  return found;
}

const asGuest = await draw(true, trees);
check("no component of a guest's touches the page's storage", [...asGuest.storage], []);
check("every one of them was drawn", [...asGuest.broken], []);
// The same trees as the page's own do: the test sees it when one does.
const asPage = await draw(false, trees.filter(([name]) => name === "hostView tabs"));
check("the page's own sidebar does", [...asPage.storage].includes("hostView tabs"), true);
console.log(`${kinds.size} kinds, ${views.size} host views, ${names.size} parameters, ${trees.length} trees, ${asGuest.pressed} presses`);

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
