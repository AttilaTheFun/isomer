// A page below its site's root (documentation/SwiftUI/index.html, with a
// <base> naming the root) looks for the site's fonts, and keeps its app's
// files, where the root's own page does.
import { loadBundledFonts } from "./fonts.js";
import { appFilesKey } from "./file_system.js";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

globalThis.FontFace = class {};
let asked = [];
globalThis.fetch = async (url) => {
  asked.push(String(url));
  return { ok: false };
};

async function page(address, base) {
  globalThis.location = new URL(address);
  globalThis.document = { fonts: {}, baseURI: new URL(base, address).href };
  asked = [];
  await loadBundledFonts("./fonts/");
  return { asked, files: appFilesKey("", "./app.wasm") };
}

const root = { asked: ["https://a.example/site/fonts/fonts.json"], files: "/site/app.wasm" };
check("the root's page", await page("https://a.example/site/", ""), root);
check("a page two down, by its <base>", await page("https://a.example/site/documentation/SwiftUI/", "../../"), root);
check("an app that names itself", appFilesKey("dev.example.app", "./app.wasm"), "dev.example.app");

if (failures) process.exit(1);
