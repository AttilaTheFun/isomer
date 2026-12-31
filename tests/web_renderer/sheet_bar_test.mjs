// A sheet's navigation bar on a phone: taller than a screen's, its buttons
// 16pt from the sheet's top and sides, clear of the rounded corners, as iOS
// has them, and its title level with them. A full-screen cover's, and every
// bar on the desktop, is as any screen's.

import { FakeNode, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");

const screen = (title, row = "Row") => ({
  k: "hostView", view: "navstack", params: { title, displayMode: "inline", leading: "Cancel", leadingLabels: "Cancel" },
  ch: [{ k: "scroll", axis: "v", ch: [{ k: "text", v: row }] }],
});
const page = (presented) => ({ k: "box", ch: [screen("Page"), ...presented] });
const sheet = (params, row) => ({ k: "presentation", style: "sheet", dismiss: "dismiss", params, ch: [screen("Sheet", row)] });

/** The bar a title stands in: its height and padding, and its title's box. */
function bar(container, title) {
  for (let node = container.all().filter((element) => element.textContent === title).pop(); node; node = node.parentNode) {
    if (node.style.justifyContent === "space-between" && node.style.height) {
      const { height, paddingTop, paddingBottom, paddingLeft, paddingRight } = node.style;
      const { top, bottom } = node.childNodes[1].style;
      return [height, paddingTop, paddingBottom, paddingLeft, paddingRight, top, bottom].map((value) => parseFloat(value));
    }
  }
  return null;
}
const SCREEN = [52, 0, 0, 8, 8, 0, 0];
const SHEET = [70, 16, 10, 14, 14, 16, 10];

function draw(width) {
  window.innerWidth = width;
  const container = body.appendChild(new FakeNode("div"));
  return { container, renderer: createDOMTreeRenderer({ container, sendEvent() {} }) };
}

const phone = draw(390);
phone.renderer.render(page([sheet({})]), true);
check("a sheet's bar", bar(phone.container, "Sheet"), SHEET);
check("the page's under it", bar(phone.container, "Page"), SCREEN);
phone.renderer.render(page([sheet({}, "Another row")]), true);
check("a sheet's bar, its content changed", bar(phone.container, "Sheet"), SHEET);
check("the page's then", bar(phone.container, "Page"), SCREEN);
phone.renderer.render(page([sheet({ cover: "1" })]), true);
check("a full-screen cover's", bar(phone.container, "Sheet"), SCREEN);

const desktop = draw(1280);
desktop.renderer.render(page([]), true);
check("the desktop's", bar(desktop.container, "Page"), SCREEN);

// On the wire a page is in a stack with its sheets while it has any: a web
// page or a map in it must not be made anew when one opens or closes.
const over = (...presented) => ({ k: "stack", axis: "z", growW: true, growH: true, ch: [screen("Page"), ...presented] });
const title = (container) => container.all().filter((element) => element.textContent === "Page").pop();
for (const [name, width] of [["phone", 390], ["desktop", 1280]]) {
  const { container, renderer } = draw(width);
  renderer.render(screen("Page"), true);
  const first = title(container);
  renderer.render(over(sheet({})), true);
  check(`${name}: the page stays under a sheet`, [!!first, title(container) === first], [true, true]);
  const layers = container.all().filter((element) => element.style.position === "fixed" && element.style.zIndex).length;
  renderer.render(over(sheet({}), { ...sheet({ cover: "1" }), dismiss: "second" }), true);
  const heights = container.all().filter((element) => element.style.position === "fixed" && element.style.zIndex).map((element) => Number(element.style.zIndex));
  check(`${name}: a second is above it, both above any .zIndex of the page's`,
        [layers, heights.length, Math.max(...heights) > Math.min(...heights), Math.min(...heights) >= 1000000], [1, 2, true, true]);
  renderer.render(screen("Page"), true);
  check(`${name}: and when they close`, title(container) === first, true);
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
