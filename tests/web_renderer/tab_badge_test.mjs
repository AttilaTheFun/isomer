// A tab's `.badge` in each of the web's tab bars: the bottom bar, the pill
// at the top (`.tabBarOnly`), and the sidebar. In the bottom bar it is
// drawn beside the tab's picture, not faded with it.

import { FakeNode, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");
const words = (node) => node.nodeValue ?? node.childNodes.map(words).join("");
const found = (node, name) => [...(node.localName === name ? [node] : []), ...node.childNodes.flatMap((child) => found(child, name))];

/** Each tab's button in a `TabView` of this style. */
async function tabs(style) {
  const sent = [];
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent: (_, value) => sent.push(value) });
  renderer.render({ k: "box", ch: [{
    k: "hostView", view: "tabs", edit: "tabs", ch: [],
    params: { style, count: "3", selected: "0", dark: "0", label0: "Home", label1: "Inbox", label2: "News", badge1: "3", badge2: "New" },
  }] });
  await new Promise((resolve) => setTimeout(resolve, 20));
  return found(container, "button").filter((button) => /Home|Inbox|News/.test(words(button)));
}

for (const style of ["", "tabBarOnly", "sidebarAdaptable"]) {
  check(`a badge beside its tab's name, style "${style}"`, (await tabs(style)).map(words), ["Home", "Inbox3", "NewsNew"]);
}
const inbox = (await tabs(""))[1];
check("the bottom bar fades the tab not shown", Number(inbox.childNodes[0].style.opacity), 0.45);
check("and not its badge", [words(inbox.childNodes[1]), inbox.childNodes[1].style.opacity ?? 1, inbox.style.opacity ?? 1], ["3", 1, 1]);

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
