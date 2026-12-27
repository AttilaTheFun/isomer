// An app's first screen as HTML (tools/wasm/prerender): the light and dark
// screens as one, what can't be one, and the markup.
import { both, bothValues, markup, pageApp, widthRules } from "./prerender/prerender.mjs";
import { PageNode } from "./prerender/document.mjs";
import { pageOptions } from "./prerender/page_options.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

check("a value the same in both", bothValues("16px", "16px"), "16px");
check("a colour", bothValues("rgba(0,0,0,0.85)", "rgba(255,255,255,0.92)"), "light-dark(rgba(0,0,0,0.85),rgba(255,255,255,0.92))");
check("a colour in a longer value, the rest once", bothValues("1px solid #eee", "1px solid #333"), "1px solid light-dark(#eee,#333)");
check("one colour of two", bothValues("linear-gradient(#fff,#000)", "linear-gradient(#111,#000)"), "linear-gradient(light-dark(#fff,#111),#000)");
check("a ground in dark alone", bothValues(undefined, "#232325"), "light-dark(transparent,#232325)");
check("lengths that differ are not one value", bothValues("16px", "18px"), undefined);
check("nor is a declaration in one alone", bothValues(undefined, "4px"), undefined);

const text = (color, content = "Hi") => ["span", {}, { color }, [content]];
check("an element for both", both(text("#000"), text("#fff")), text("light-dark(#000,#fff)"));
check("other words are not one element", both(text("#000"), text("#fff", "Ho")), null);
check("nor one inside another", both(["div", {}, {}, [text("#000")]], ["div", {}, {}, [text("#fff", "Ho")]]), null);

const page = new PageNode("div");
const link = page.appendChild(new PageNode("a"));
link.setAttribute("href", "/docs?a=1&b=2");
link.dataset.isoKey = "k";
link.className = "iso-link";
link.style.backgroundColor = "red";
link.style.WebkitLineClamp = "2";
link.style.setProperty("--iso-tint", "#0a84ff");
link.appendChild(new PageNode("#text", "a < b"));
page.appendChild(new PageNode("br"));
const field = page.appendChild(new PageNode("input"));
field.checked = true;
const video = page.appendChild(new PageNode("video"));
video.setAttribute("src", "clip.mp4");
video.setAttribute("autoplay", "");
check("what the renderer wrote, as HTML", markup(page.plain()),
  '<div><a href="/docs?a=1&amp;b=2" data-iso-key="k" class="iso-link" style="background-color:red;-webkit-line-clamp:2;--iso-tint:#0a84ff">a &lt; b</a><br><input checked><video></video></div>');

const boot = (path) => `<script type="module">import { boot } from "${path}runtime/boot.js?v=12"; boot({ wasmURL: "${path}app.wasm?v=12" });</script>`;
// What a page as wide shows, by the rules' own order: which screen, how large.
function shownAt(width) {
  const screens = { phone: {}, tablet: {}, desktop: {} };
  for (const [, not, from, name, property, value] of widthRules().matchAll(
    /^@media (not )?\(min-width:(\d+)px\)\{\[data-iso-prebuilt="(\w+)"\]\{(\w+):([^}]*)\}\}$/gm)) {
    if ((width >= Number(from)) !== Boolean(not)) screens[name][property] = value;
  }
  return Object.entries(screens).filter(([, style]) => style.display !== "none").map(([name, { zoom = "1" }]) => [name, Number(zoom)]);
}
const DRAWN = { phone: 390, tablet: 820, desktop: 1280 };
check("one screen at any width, no wider than the page",
      Array.from({ length: 1700 }, (_, at) => at + 280).filter((width) => {
        const shown = shownAt(width);
        return shown.length !== 1 || DRAWN[shown[0][0]] * shown[0][1] > width + 0.5;
      }), []);
check("as drawn where there is room", [390, 699, 820, 1099, 1280, 1920].map(shownAt),
      ["phone", "phone", "tablet", "tablet", "desktop", "desktop"].map((name) => [[name, 1]]));
check("a small phone's fills it", shownAt(320), [["phone", 0.8205]]);

check("the app of a site's own page", pageApp(boot("./"), "index.html"),
  { address: "", modules: "", wasm: "app.wasm", stamp: "?v=12", environment: {}, root: "./" });
check("one directory down, the app in another", pageApp(boot("../app/"), "quick-start/index.html"),
  { address: "quick-start/", modules: "app/", wasm: "app/app.wasm", stamp: "?v=12", environment: {}, root: "../" });
check("two down, by the page's <base>", pageApp(`<base href="../../">${boot("./app/")}`, "documentation/SwiftUI/index.html"),
  { address: "documentation/SwiftUI/", modules: "app/", wasm: "app/app.wasm", stamp: "?v=12", environment: {}, root: "./" });
check("its bundle, where the page names it", pageApp(
  `<script>const a = "x"; boot({ bundleIdentifier: "dev.isomer.Site", bundleName: 'It "is"', bundleVersion: "1.2.3", bundleBuild: build });</script>`, "index.html").environment,
  { ISOMER_BUNDLE_IDENTIFIER: "dev.isomer.Site", ISOMER_BUNDLE_NAME: 'It "is"', ISOMER_BUNDLE_SHORT_VERSION: "1.2.3" });
let refused = false;
try { pageApp('<base href="https://example.com/">', "index.html"); } catch { refused = true; }
check("a <base> on another site is refused", refused, true);

// The run that notes what an app runs (tools/wasm/split) boots it as its page does.
const script = (text) => "data:text/javascript," + encodeURIComponent(text);
const needsGPU = await pageOptions(script(`
  if (!await navigator.gpu?.requestAdapter()) document.getElementById("failure").textContent = "This page needs a GPU";
  localStorage.setItem("opened", "yes");
  globalThis.isoPageBoots({ dependencies: { opened: localStorage.getItem("opened") }, rendererPreferenceKey: "renderer" });`));
check("a page that needs a GPU gives its app its services", needsGPU.dependencies, { opened: "yes" });
check("and one that keeps a choice of renderer, that", needsGPU.environment?.ISOMER_COMPONENT_RENDERER, "DOM");
const said = [], error = console.error;
console.error = (text) => said.push(text);
const failed = await pageOptions(script('throw new Error("no such page")'));
console.error = error;
check("a script that fails is said to", [failed.dependencies ?? null, said], [null, ["prerender: the page's script: no such page"]]);

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
