// A picture that fits its space is named to the browser in a `srcset`, where a
// space ends an address and so does a comma after it: what the browser reads
// there is the address the app gave.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");

/** The address of a srcset's one candidate, as the HTML standard reads it. */
function read(srcset) {
  const address = srcset.trim().split(/\s/)[0];
  return address.replace(/,+$/, "");
}

for (const [address, expected] of [
  ["https://example.com/a.png", "https://example.com/a.png"],
  ["https://example.com/a b.png?x=1 2", "https://example.com/a%20b.png?x=1%202"],
  ["https://example.com/a,b.png", "https://example.com/a,b.png"],
  ["https://example.com/a.png?size=1,", "https://example.com/a.png?size=1,"],
]) {
  const container = body.appendChild(new FakeNode("div"));
  const image = { k: "image", src: address, remote: true, resizable: true, fit: true };
  createDOMTreeRenderer({ container, sendEvent: () => {} }).render({ k: "stack", axis: "v", ch: [image] });
  await committed();
  const found = container.all().find((element) => element.localName === "img");
  const srcset = found && (found.attributes.srcset ?? found.attributes.srcSet);
  const asked = srcset && read(srcset).replace(/#$/, "");
  const ok = asked === expected && srcset.trim().split(/\s+/).length === 2;
  if (!ok) failures += 1;
  console.log(`${ok ? "ok" : "FAIL"} ${address}: ${srcset}`);
}
console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
