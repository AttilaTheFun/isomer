// `.safeAreaInset(edge: .top)` in a navigation stack: its view is below the
// navigation bar, and the screen's scroll starts below both.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");
window.innerWidth = 390;

const inset = {
  k: "stack", axis: "v", params: { inset: "top" },
  ch: [{ k: "text", v: "Banner", params: { a11yId: "banner" } }, { k: "scroll", axis: "v", ch: [{ k: "text", v: "Row" }] }],
};
const screen = { k: "hostView", view: "navstack", params: { title: "Page", displayMode: "inline" }, ch: [inset] };
const outer = "var(--iso-inset-outer, 0px)";

async function draw(tree, options = {}) {
  const container = body.appendChild(new FakeNode("div"));
  createDOMTreeRenderer({ container, sendEvent: () => {}, ...options }).render(tree);
  await committed();
  const bar = container.all().find((element) => element.style.zIndex == 5 && element.textContent === "Banner");
  return { container, bar, stack: bar.parentNode, content: bar.parentNode.childNodes[0] };
}

for (const [name, tree] of Object.entries({ "in a navigation stack": screen, "alone": { k: "box", ch: [inset] } })) {
  const { bar, stack, content } = await draw(tree);
  check(`${name}: below what is above it`, [bar.style.position, bar.style.top, stack.style["--iso-inset-outer"]],
    ["absolute", outer, "var(--iso-inset-top, 0px)"]);
  check(`${name}: the content is below both`, [content.style["--iso-inset-top"], stack.style["--iso-inset-top"]],
    [`calc(${outer} + 40px)`, undefined]);
}
{
  const { bar } = await draw(screen, { documentScroll: true });
  check("on a page that scrolls: stuck below the bar", [bar.style.position, bar.style.top], ["sticky", "var(--iso-inset-top, 0px)"]);
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
