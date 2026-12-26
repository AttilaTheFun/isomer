// `.lineSpacing`: more room between a text's lines, whether or not it has a
// line limit, and none above its first line or below its last.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");

const spaced = ["calc(1.2em + 6px)", "-3px"], plain = [null, null];
const cases = {
  "no limit": [{ params: { lineSpacing: "6" } }, spaced],
  "three lines": [{ lines: 3, params: { lineSpacing: "6" } }, spaced],
  "one line": [{ lines: 1, params: { lineSpacing: "6" } }, plain],
  "no spacing": [{}, plain],
};
for (const [name, [more, expected]] of Object.entries(cases)) {
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent: () => {} });
  renderer.render({ k: "stack", axis: "v", ch: [{ k: "text", v: "Two words", size: 17, ...more }] });
  await committed();
  const text = container.all().find((element) => element.localName === "span");
  check(name, [text.style.lineHeight ?? null, text.style.marginBlock ?? null], expected);
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
