// `.frame(maxHeight: .infinity)`: fills the height there is, and is as tall
// as its content where there is none to fill (in a scroll, in a `.fixedSize`).
// `maxWidth` the same.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");

const filled = { k: "box", expandH: true, growH: true, params: { a11yId: "filled" }, ch: [{ k: "text", v: "Words", size: 17 }] };
const column = (child, more = {}) => ({ k: "stack", axis: "v", ch: [child], ...more });
const box = (child, more = {}) => ({ k: "box", ch: [child], ...more });
const scroll = (child, axis = "v") => ({ k: "scroll", axis, ch: [child] });

const cases = {
  "in a column": [column(filled), "0"],
  "in a scroll": [scroll(column(filled)), "auto"],
  "in a background in a scroll": [scroll(column(box(filled))), "auto"],
  "in a fixed size": [box(column(filled), { params: { fixed: "v" } }), "auto"],
  "in a fixed width": [box(column(filled), { params: { fixed: "h" } }), "0"],
  "in a frame of a height, in a scroll": [scroll(column(box(column(filled), { height: 90 }))), "0"],
  "in a layer, in a scroll": [scroll(box(column(filled, { params: { layer: "background" } }))), "0"],
  "in a row's own scroll": [column(scroll(column(filled), "h")), "0"],
};
// The same across: beside others in a row, an equal share of its width.
const wide = { k: "box", expandW: true, growW: true, params: { a11yId: "filled" }, ch: [{ k: "text", v: "Words", size: 17 }] };
const card = { k: "box", growW: true, params: { a11yId: "filled" }, ch: [{ ...wide, params: {} }] };
const captioned = { k: "stack", axis: "v", growW: true, params: { a11yId: "filled" }, ch: [{ ...wide, params: {} }, { k: "text", v: "Caption", size: 12 }] };
const row = (child, more = {}) => ({ k: "stack", axis: "h", ch: [child], ...more });
Object.assign(cases, {
  "wide in a row": [row(wide), "0"],
  "wide in a background in a row": [row(card), "0"],
  "wide in a row in its scroll": [scroll(row(wide), "h"), "auto"],
  "wide in a background in a row in its scroll": [scroll(row(card), "h"), undefined],
  "wide in a row in a page's scroll": [scroll(row(card)), "0"],
  "a wide one over its caption in a row": [row(captioned), "0"],
  "the same in a row in its scroll": [scroll(row(captioned), "h"), undefined],
});
for (const [name, [tree, expected]] of Object.entries(cases)) {
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent: () => {} });
  renderer.render(column(tree));
  await committed();
  const found = container.all().find((element) => element.attributes["data-testid"] === "filled");
  check(name, found && [found.style.flexBasis, String(found.style.flexGrow)], [expected, "1"]);
}

// A minimum of its own stands on a node of any kind. (Isomer's guest sends it
// on a box around those that are sized by what is around them.)
const word = { k: "text", v: "Words", size: 17 };
for (const [name, node] of Object.entries({
  "a box": { k: "box", params: {}, ch: [word] },
  "a reader": { k: "box", params: { geo: "size" }, ch: [word] },
  "a positioned view": { k: "box", params: { posX: "10", posY: "10" }, ch: [word] },
  "a list's header": { k: "box", params: { cell: "header" }, ch: [word] },
  "one of several that fits": { k: "box", params: { fits: "h" }, ch: [word] },
  "a grid": { k: "stack", axis: "v", params: { grid: "1" }, ch: [word] },
  "a column": { k: "stack", axis: "v", params: {}, ch: [word] },
})) {
  const container = body.appendChild(new FakeNode("div"));
  const params = { ...node.params, minW: "400", minH: "200", a11yId: "least" };
  createDOMTreeRenderer({ container, sendEvent: () => {} }).render(column({ ...node, params }));
  await committed();
  const found = container.all().find((element) => element.attributes["data-testid"] === "least");
  check(`the least of ${name}`, found && [parseFloat(found.style.minWidth), parseFloat(found.style.minHeight)], [400, 200]);
}

// A vertical scroll goes only up and down.
{
  const container = body.appendChild(new FakeNode("div"));
  createDOMTreeRenderer({ container, sendEvent: () => {} }).render(column(scroll(column(filled))));
  await committed();
  const found = container.all().find((element) => element.attributes["data-iso-scroll"] === "1");
  check("a vertical scroll's overflow", [found.style.overflowX, found.style.overflowY], ["hidden", "auto"]);
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
