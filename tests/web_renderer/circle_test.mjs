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

// `.clipShape(Circle())`: the param beside the radius cuts a circle where the
// radius alone would leave a capsule, and a view that had one loses it.
const clip = (shape, more = {}) => ({ k: "box", radius: 9999, params: { a11yId: "circle", ...(shape ? { clipShape: shape } : {}) },
  ch: [{ k: "box", bg: red, growW: true, growH: true }], ...more });
const cut = (box) => [box.style.borderRadius, box.style.clipPath, box.style.overflow];
const capsule = [9999, undefined, "hidden"], round = [undefined, "circle(closest-side)", "hidden"];
for (const [name, tree, expected] of [
  ["a square's", clip("circle", { width: 88, height: 88 }), capsule],
  ["a wide one's", clip("circle", { width: 100, height: 64 }), round],
  ["one's of no known size", clip("circle"), round],
  ["a capsule's", clip(null, { width: 100, height: 64 }), capsule],
  ["an unknown shape's", clip("star", { width: 100, height: 64 }), capsule],
]) check(`${name} clip`, cut((await drawn(tree)).box).map((v) => (v === "9999px" ? 9999 : v)), expected);
{
  const shadow = { color: [0, 0, 0, 0.3], radius: 4, x: 0, y: 2 };
  const shaded = (shape) => ({ k: "box", shadow, params: { a11yId: "circle" }, ch: [{ ...clip(shape, { bg: red, width: 100, height: 64 }), params: shape ? { clipShape: shape } : {} }] });
  const casts = ({ style }) => [!!style.boxShadow, !!style.filter];
  check("a circle's shadow is of what is drawn, a capsule's of its box",
    [casts((await drawn(shaded("circle"))).box), casts((await drawn(shaded(null))).box)], [[false, true], [true, false]]);
}
{
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent: () => {} });
  const seen = [];
  for (const shape of ["circle", null, "circle"]) {
    renderer.render({ k: "stack", axis: "v", ch: [clip(shape, { width: 100, height: 64 })] });
    await committed();
    const box = container.all().find((element) => element.attributes["data-testid"] === "circle");
    seen.push([box, box.style.clipPath || "", !!box.style.borderRadius]);
  }
  check("circle, capsule, circle on one element", [seen.map(([, ...rest]) => rest), seen.every(([box]) => box === seen[0][0])],
    [[["circle(closest-side)", false], ["", true], ["circle(closest-side)", false]], true]);
}

{
  // What lies in a clipped circle has the radius too, for hosts that know no
  // circle ("radiusOf" "outer"): here it keeps its own corners and its bounds.
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent: () => {} });
  const seen = [];
  const inner = (params) => ({ k: "box", radius: 9999, bg: red, width: 40, height: 24, params: { a11yId: "inner", ...params }, ch: [] });
  for (const params of [{ radiusOf: "outer" }, {}, { radiusOf: "outer", clip: "1" }, { radiusOf: "other" }, { radiusOf: "shadow" }]) {
    renderer.render({ k: "stack", axis: "v", ch: [{ ...clip("circle", { width: 100, height: 64 }), ch: [inner(params)] }] });
    await committed();
    const { style } = container.all().find((element) => element.attributes["data-testid"] === "inner");
    seen.push([!!style.borderRadius, style.overflow || "", style.width, !!style.background]);
  }
  check("in a clipped circle, then not, then in one and cut to its bounds, then something unknown, then a shadow's", seen,
    [[false, "", seen[0][2], true], [true, "hidden", seen[0][2], true], [false, "hidden", seen[0][2], true], [true, "hidden", seen[0][2], true],
      [true, "", seen[0][2], true]]);
}

{
  // A tap's box around a rounded clip: the press shows in the clip alone.
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent: () => {} });
  const seen = [];
  const cut = (params) => ({ k: "box", radius: 9999, params, ch: [] });
  for (const child of [cut({ clip: "1" }), cut({ clip: "1", clipShape: "circle" }), cut({}), { k: "box", params: { clip: "1" }, ch: [] }]) {
    renderer.render({ k: "stack", axis: "v", ch: [{ k: "box", tap: "tap", params: { a11yId: "tap" }, ch: [child] }] });
    await committed();
    const { className, attributes } = container.all().find((element) => element.attributes["data-testid"] === "tap");
    const names = (className ?? attributes.class).split(" ");
    seen.push([names.includes("iso-tap"), names.includes("iso-holds-clip")]);
  }
  check("a tap around a capsule, a circle, a fill with corners and a plain clip", seen, [[true, true], [true, true], [true, false], [true, false]]);
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
