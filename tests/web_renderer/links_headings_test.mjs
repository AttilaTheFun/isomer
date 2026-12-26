// A `Link` is an <a href> and a heading an <h1>…<h6>: what a browser (its
// own ways to open a link), assistive tech and a search engine read. A press
// still asks the app, and an address that would run as this page is no link.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
globalThis.location = { href: "https://site.example/three/", origin: "https://site.example" };
const { createDOMTreeRenderer, onThisSite } = await import("./dom_renderer.js");

const text = (v, params) => ({ k: "text", v, params });
const link = (href, params) => ({ k: "box", tap: "press", params: { button: "automatic", href, ...params }, ch: [text("Go")] });
const read = (element, name) => element.attributes[name] ?? element[name];

async function draw(node, guest) {
  const container = body.appendChild(new FakeNode("div"));
  const events = [];
  const renderer = createDOMTreeRenderer({
    container, guest, sendEvent: (id) => events.push([id, renderer.following]),
  });
  renderer.render({ k: "stack", axis: "v", ch: [node] });
  await committed();
  return { container, events, renderer };
}
/** The element that takes the link's press. */
const pressed = (container) => container.all().find((element) => element.attributes["data-tap"] === "press");
function press(element, keys = {}) {
  const event = { type: "click", target: element, currentTarget: element, prevented: false, ...keys,
                  preventDefault() { this.prevented = true; }, stopPropagation() {} };
  element.dispatchEvent(event);
  return event;
}

{
  const { container, events, renderer } = await draw(link("docs/"));
  const anchor = pressed(container);
  check("a link is an <a>", [anchor.localName, read(anchor, "href")], ["a", "docs/"]);
  check("one of the site's opens here", read(anchor, "target"), undefined);
  check("its press is the app's to answer", [press(anchor).prevented, events], [true, [["press", "docs/"]]]);
  check("followed only while it is answered", renderer.following, null);
  check("one with a key held is the browser's", [press(anchor, { metaKey: true }).prevented, events.length], [false, 1]);
}
{
  const anchor = pressed((await draw(link("https://example.com/"))).container);
  check("another site's opens in a new tab", [read(anchor, "target"), read(anchor, "rel")], ["_blank", "noopener"]);
}
check("a disabled link is no <a>", pressed((await draw(link("docs/", { disabled: "1" }))).container).localName, "div");
for (const address of ["javascript:alert(1)", " javascript:alert(1)", "java\nscript:alert(1)", "data:text/html,a", ""]) {
  check(`${JSON.stringify(address)} is no link`, pressed((await draw(link(address))).container).localName, "div");
}
check("a guest's address on this page's site is no link", pressed((await draw(link("docs/"), true)).container).localName, "div");
check("a guest's web page is one", pressed((await draw(link("https://example.com/"), true)).container).localName, "a");
check("a button stays one", pressed((await draw(link(undefined))).container).localName, "div");

/** The element a text is in. */
const holding = (container, words) => container.all().filter((element) => element.textContent === words).pop();
for (const [level, name] of [["0", "h2"], ["1", "h1"], ["6", "h6"], [undefined, "span"]]) {
  const { container } = await draw(text("Title", level === undefined ? {} : { a11yHeading: level }));
  check(`a text of heading level ${level}`, holding(container, "Title").localName, name);
}
{
  const { container } = await draw({ k: "box", params: { a11yHeading: "3" }, ch: [text("Title")] });
  const heading = container.all().find((element) => read(element, "role") === "heading");
  check("a view that is a heading", [heading?.localName, String(heading && read(heading, "aria-level"))], ["div", "3"]);
}

check("addresses on this site",
  ["docs/", "/isomer/", "#start", "https://site.example/a", "https://other.example/", "http://site.example/", "mailto:a@b.c"].map(onThisSite),
  [true, true, true, true, false, false, false]);

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
