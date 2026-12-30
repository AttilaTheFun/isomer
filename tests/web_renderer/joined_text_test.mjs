// A joined text's parts (`Text + Text`): each has its own size, and a part
// with a text style has the style's: the Mac's on a wide page, the iPhone's
// on a narrow one. A part with no font of its own is the body's.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");

/** The text's own size and its parts' in pixels, on a page that wide. */
async function sizes(width, node) {
  window.innerWidth = width;
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent: () => {} });
  renderer.render({ k: "stack", axis: "v", ch: [{ k: "text", ...node }] });
  await committed();
  const [text, ...parts] = container.all().filter((element) => element.localName === "span");
  const pixels = (size) => Math.round(parseFloat(size) * 100) / 100;
  const own = pixels(text.style.fontSize);
  return [own, ...parts.map((part) => (part.style.fontSize ? pixels(parseFloat(part.style.fontSize) * own) : own))];
}

// As the encoder sends Text("72").font(.system(size: 36, weight: .light))
// + Text(" km/h").font(.system(size: 17, weight: .bold)) + Text(" on average").
const speed = { v: "72 km/h on average", size: 36, weight: 300, params: { runs: "2:;5:bw700z17;11:w400z17", runStyles: ";;body" } };
check("wide: the body is 13", await sizes(1000, speed), [36, 36, 17, 13]);
check("narrow: the body is 17", await sizes(390, speed), [36, 36, 17, 17]);

// The text itself in a style, a part in a size of its own and one in another style.
const title = { v: "Title 40 note", size: 28, weight: 400, params: { textStyle: "title", runs: "5:;3:w400z40;5:w400z13", runStyles: ";;footnote" } };
check("wide: a title's parts", await sizes(1000, title), [22, 22, 40, 10]);
check("narrow: a title's parts", await sizes(390, title), [28, 28, 40, 13]);

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
