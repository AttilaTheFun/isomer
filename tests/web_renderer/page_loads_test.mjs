// How often a web page in an app is loaded while the inspector beside it and
// the sheets over it come and go, and as a split view's detail while the
// window gets narrow and wide: once. The frames are the ones the Swift side
// makes (tests/renderer's PageScreen, PageSplit), drawn by the component renderer,
// and a load is what one is in a browser: an <iframe> put into the page, or
// moved in it, itself or with what it is in, and its address set there.

import { execFileSync } from "node:child_process";
import path from "node:path";
import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

let loads = 0;
const { insertBefore, setAttribute } = FakeNode.prototype;
FakeNode.prototype.insertBefore = function (node, before) {
  const put = insertBefore.call(this, node, before);
  if (this.isConnected) loads += [node, ...node.all()].filter((each) => each.localName === "iframe" && each.getAttribute("src")).length;
  return put;
};
FakeNode.prototype.setAttribute = function (name, value) {
  setAttribute.call(this, name, value);
  if (this.localName === "iframe" && name === "src" && this.isConnected) loads += 1;
};

const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");
const { decodeTree } = await import("./flat_tree.js");

const tests = path.join(process.env.TEST_SRCDIR, process.env.TEST_WORKSPACE, "tests/renderer");
const lines = execFileSync("bash", [path.join(tests, "run_renderer_test.sh"), "--page-frames"], { encoding: "utf8", maxBuffer: 1 << 26 });
const frames = lines.trim().split("\n").map((line) => line.split(" "));
check("every frame came", frames.length, 19);

const words = { inspector: ["Details"], "inspector-as-sheet": ["Details"], "second-sheet": ["Details", "Sheet", "Second"], "sheet-narrow": ["Sheet"], "all-closed": [],
  split: ["Row"], "split-narrow": ["Back"], "split-wide-again": ["Row"], "split-detail-only": [], "split-phone": ["Back"], "split-back": ["Row"] };
let container, renderer;
for (const [name, width, bytes] of frames) {
  if (name === "closed" || name === "split") {   // another app
    loads = 0;
    container = body.appendChild(new FakeNode("div"));
    renderer = createDOMTreeRenderer({ container, sendEvent() {} });
  }
  window.innerWidth = Number(width);
  renderer.render(decodeTree(new Uint8Array(Buffer.from(bytes, "hex"))), true);
  await committed();
  const shown = container.all().filter((element) => element.localName === "iframe").map((frame) => frame.getAttribute("src"));
  check(`${name}: the page, loaded so far`, [shown, loads], [["https://example.org/"], 1]);
  if (words[name]) {
    const found = ["Details", "Sheet", "Second", "Row", "Back"].filter((word) => container.all().some((element) =>
      element.textContent === word || element.getAttribute("aria-label") === word || element.getAttribute("title") === word));
    check(`${name}: what is beside or over it`, found, words[name]);
  }
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
