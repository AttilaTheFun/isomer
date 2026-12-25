// Two renderers on one page, a guest's shown inside the page's own app: each
// finds only what it drew itself. A shortcut both have is the page's, unless
// the guest has the focus; and a lazy row keeps its own height, not that of a
// guest's row with the same key.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");

const pressed = [];
function renderer(name, container, guest) {
  return createDOMTreeRenderer({ container, guest, sendEvent: (id) => pressed.push(`${name}:${id}`) });
}
const pageContainer = body.appendChild(new FakeNode("div"));
const page = renderer("page", pageContainer, false);

/** A button with a shortcut. */
const button = (id, shortcut) => ({ k: "box", tap: id, params: { shortcut }, ch: [{ k: "text", v: id }] });
const column = (...ch) => ({ k: "stack", axis: "v", ch });

page.render(column(button("run", "cmd+r"), button("new", "cmd+n")));
await committed();
// The guests' containers come after the page's buttons, and one before them:
// neither place may matter.
const guestContainer = pageContainer.appendChild(new FakeNode("div"));
const guest = renderer("guest", guestContainer, true);
guest.render(column(button("same", "cmd+r"), button("own", "cmd+g")));
const otherContainer = pageContainer.insertBefore(new FakeNode("div"), pageContainer.childNodes[0]);
const other = renderer("other", otherContainer, true);
other.render(column(button("same", "cmd+r")));
await committed();

/** ⌘ (Ctrl here) and a key, pressed with the focus at `target`. */
function press(key, target) {
  pressed.length = 0;
  let handled = false;
  document.dispatchEvent({ type: "keydown", key, ctrlKey: true, target, preventDefault() { handled = true; } });
  return { pressed: [...pressed], handled };
}
// A button's click() is the browser's: here, its listener called.
FakeNode.prototype.click = function click() {
  this.dispatchEvent({ type: "click", target: this, currentTarget: this, stopPropagation() {}, preventDefault() {} });
};

const did = (name) => ({ pressed: [name], handled: true });
check("the page's shortcut, with nothing focused", press("r", body), did("page:run"));
check("the page's shortcut, with the page focused", press("r", pageContainer), did("page:run"));
check("a guest's shortcut of the same keys, with that guest focused", press("r", guestContainer), did("guest:same"));
check("each guest its own", press("r", otherContainer), did("other:same"));
check("a shortcut only the page has, from inside a guest", press("n", guestContainer), did("page:new"));
check("a shortcut only a guest has, with nothing focused", press("g", body), did("guest:own"));
check("a shortcut no one has", press("x", body), { pressed: [], handled: false });

// A row in the page's list and one of the same key in a guest's, which the
// document has first.
const row = (key, placeholder) => ({
  k: "box", key, params: { cell: "row", ...(placeholder ? { placeholder: "1" } : {}) },
  ch: placeholder ? [] : [{ k: "text", v: key }],
});
const list = (rowNode) => ({ k: "scroll", axis: "v", params: { list: "plain" }, ch: [rowNode] });
const heightOf = (container) => container.querySelectorAll('[data-iso-key="row"]')
  .filter((element) => container !== pageContainer || !otherContainer.contains(element))
  .map((element) => element.style.height)[0];
// What a row measures is asked for as it is put on the page.
const measure = FakeNode.prototype.getBoundingClientRect;
FakeNode.prototype.getBoundingClientRect = function rect() {
  return { ...measure.call(this), height: otherContainer.contains(this) ? 300 : 70 };
};
other.render(list(row("row")));
await committed();
page.render(list(row("row")));
await committed();
check("both rows are on the page", pageContainer.querySelectorAll('[data-iso-key="row"]').length, 2);
page.render(list(row("row", true)));
other.render(list(row("row", true)));
await committed();
check("the page's row keeps its own height", heightOf(pageContainer), "70px");
check("the guest's row keeps its own height", heightOf(otherContainer), "300px");

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
