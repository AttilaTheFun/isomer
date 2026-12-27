// `Circle()` is the largest circle its frame holds, in the middle of it: in a
// frame that is or may be wider than it is tall, a square of its own draws it.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");

const red = [1, 0, 0, 1];
const circle = (more = {}, params = {}) => ({ k: "shape", shape: "circle", params: { a11yId: "circle", ...params }, ...more });
const frame = (child, more) => ({ k: "box", ch: [child], ...more });
const side = "min(100cqw, 100cqh)";

/** The circle's own element, and the square drawn in it, if there is one. */
async function drawn(tree) {
  const container = body.appendChild(new FakeNode("div"));
  createDOMTreeRenderer({ container, sendEvent: () => {} }).render({ k: "stack", axis: "v", ch: [tree] });
  await committed();
  const box = container.all().find((element) => element.attributes["data-testid"] === "circle");
  const square = box.all().find((element) => element.style.width === side && element.style.height === side) || null;
  return { box, square };
}

for (const [name, tree] of Object.entries({
  "of its own size": circle({ width: 40, height: 40, fill: red }),
  "in a frame": frame(circle({ fill: red }), { width: 40, height: 40 }),
})) {
  const { box, square } = await drawn(tree);
  check(`a square ${name}: the box is the circle`, [box.style.borderRadius, !!box.style.background, square], ["50%", true, null]);
}

for (const [name, tree] of Object.entries({
  "wider than tall": circle({ width: 140, height: 100, fill: red }),
  "in a frame wider than tall": frame(circle({ fill: red }), { width: 140, height: 100 }),
  "in a frame with padding": frame(circle({ fill: red }), { width: 40, height: 40, padding: [0, 8, 0, 8] }),
  "behind words": { k: "box", ch: [circle({ fill: red }, { layer: "background" }), { k: "text", v: "Words", size: 17 }] },
})) {
  const { box, square } = await drawn(tree);
  check(`${name}: the square in it is the circle`,
    [box.style.background, box.style.borderRadius, square && square.style.borderRadius, !!(square && square.style.background)],
    [undefined, undefined, "50%", true]);
}

{
  const { box, square } = await drawn(circle({ width: 140, height: 100, stroke: red, strokeWidth: 3 }));
  check("an outline", [box.style.border, square.style.border.startsWith("3px solid")], [undefined, true]);
}
{
  const { square } = await drawn(circle({ width: 140, height: 100, stroke: red, strokeWidth: 3 }, { strokeStyle: "round,round,10,0,4,6" }));
  check("a dashed outline", square.all().map((element) => element.localName), ["svg", "ellipse"]);
}
{
  const { box, square } = await drawn(circle({ width: 140, height: 100, stroke: red, strokeWidth: 3 }, { trim: "0,0.25" }));
  check("a ring's arc", [box.localName, square.all().map((element) => element.localName)], ["div", ["svg", "circle"]]);
}
{
  const { box, square } = await drawn(circle({ width: 40, height: 40, stroke: red, strokeWidth: 3 }, { trim: "0,0.25" }));
  check("a square ring's arc", [box.localName, square], ["svg", null]);
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
