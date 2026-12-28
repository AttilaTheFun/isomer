// An app's first screen as HTML (tools/wasm/prerender): the light and dark
// screens as one, what can't be one, and the markup.
import { both, bothScreens, bothValues, markup, pageApp } from "./prerender/prerender.mjs";
import { PageNode } from "./prerender/document.mjs";
import { WINDOWS, drawings, screensByWidth } from "./prerender/widths.mjs";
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
// A page whose app measures its window: a width of its own on phones, two
// columns with room for them, and as wide as it gets from 1200 / 0.88 on. It
// says how it draws at a width, and the page is to say the same at any other.
const layout = (width, dark = false, words = "Hi") => {
  const content = Math.min(1200, width * (width < 650 ? 0.91 : 0.88)), isWide = content >= 780;
  const side = isWide ? content * 0.575 : Math.min(content, 470);
  const column = (size) => ["div", {}, { width: `${size}px`, "margin-left": `${-size / 10}px`, height: "86px", flex: "1 1 0" }, [words]];
  return [["div", { class: "page" }, { width: `${content}px`, color: dark ? "#fff" : "#000" },
           isWide ? [["div", {}, { display: "flex" }, [column(content - side), column(side)]]] : [column(side)]]];
};
/** The screens a page as wide shows, by its rules in their order, each with its
 *  lengths worked out. */
function shownAt(width, { html, rules }) {
  const own = {};
  for (const [, , not, from, name, declarations] of rules.matchAll(
    /^(@media (not )?\(min-width:(\d+)px\)\{)?\[data-iso-prebuilt="([^"]+)"\]\{([^}]*)\}\}?$/gm)) {
    if (from && (width >= Number(from)) === Boolean(not)) continue;
    for (const declaration of declarations.split(";")) {
      const at = declaration.lastIndexOf(":");
      (own[name] ??= {})[declaration.slice(0, at)] = declaration.slice(at + 1);
    }
  }
  const length = (css) => [...css.matchAll(/(-?[\d.]+)(px|vw)/g)].reduce((sum, [, number, unit]) => sum + number * (unit === "vw" ? width / 100 : 1), 0);
  return html.split("\n").map((div) => [div.match(/data-iso-prebuilt="([^"]+)"/)[1], div])
    .filter(([name]) => own[name]?.display !== "none")
    .map(([name, div]) => div.replace(/var\((--iso-w\d+)\)/g, (_, variable) => `${length(own[name][variable])}px`));
}
const lengthsIn = (html) => [...html.matchAll(/(-?[\d.]+)px/g)].map(([, number]) => Number(number));
const wordsIn = (html) => html.replace(/-?[\d.]+px/g, "?px").replace(/ data-(iso-prebuilt|scheme)="[^"]*"/g, "");
// An app started in each window and made narrower and wider there.
let count = 0;
const drawnBy = async (start) => screensByWidth(await Promise.all(WINDOWS.map((window) => {
  const draw = start(window.width);
  return drawings((width) => { count += 1; return draw(width); }, window);
})));
const fluid = await drawnBy(() => layout), few = count < 120;
const written = bothScreens(fluid, await drawnBy(() => (width) => layout(width, true)));
const isAs = (found, screen, tolerance) => {
  const expected = `<div>${screen.map(markup).join("")}</div>`;
  const [lengths, others] = [lengthsIn(found), lengthsIn(expected)];
  return wordsIn(found) === wordsIn(expected) && lengths.every((length, index) => Math.abs(length - others[index]) <= tolerance);
};
const inBoth = (width) => [layout(width), layout(width, true)].reduce((light, dark) => light.map((node, index) => both(node, dark[index])));
check("the page as the app draws it, at any width", Array.from({ length: 3600 }, (_, at) => at + 200).filter((width) => {
  const shown = shownAt(width, written);
  return shown.length !== 1 || !isAs(shown[0], inBoth(width), 0.05);
}), []);
check("a tree on each side of a break, from few drawings", [fluid.length, written.html.split("\n").length, few], [2, 2, true]);
check("a length that is the same everywhere is written as it is", written.html.split("height:86px").length, 4);
const apart = bothScreens(fluid, await drawnBy(() => (width) => layout(width, true, "Ho")));
check("a screen that differs by more than colours, for each appearance", [320, 1500].map((width) =>
  shownAt(width, apart).map((html) => html.match(/data-scheme="\w+"/)[0])), Array(2).fill(['data-scheme="light"', 'data-scheme="dark"']));
const other = bothScreens(fluid, await drawnBy(() => (width) => layout(width - 50, true)));
check("and with breaks of its own", [880, 900, 940].map((width) => shownAt(width, other).map((html) => html.includes("display:flex"))),
  [[false, false], [true, false], [true, true]]);
count = 0;
const restless = await drawnBy(() => (width) => [["p", {}, {}, [`${width} wide`]]]);
check("an app that is another at every width ends all the same", [restless.length, restless[0].from, count < 470], [6, 0, true]);
// A wide window's app opens the first of its pages, and keeps it when the
// window is made narrow: a phone never opened it.
const opens = await drawnBy((started) => {
  let isOpen = started >= 1100;
  return (width) => { isOpen ||= width >= 1100; return [["p", {}, {}, [isOpen ? "page" : "list"]]]; };
});
check("a phone's screen is of an app started on a phone", opens.map(({ from, screen }) => [from, screen[0][3][0]]), [[0, "list"], [1100, "page"]]);
check("a handler's name makes no tree of its own", (await drawnBy((started) => () => [["a", { "data-tap": `n${started}.tap` }, {}, []]])).length, 1);
check("an SVG's numbers are one drawing's", (await drawnBy(() => (width) =>
  [["svg", { viewBox: `0 0 ${width} 10` }, { width: `${width}px` }, []]])).map(({ screen, lengths }) => [screen[0][2], lengths]),
  [[{ width: "var(--iso-w0)" }, [[0, { "--iso-w0": "100vw" }]]]]);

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
const starts = (base, script) => {
  try { return pageApp(`${base}<script type="module">${script}</script>`, "documentation/index.html").wasm; } catch (error) { return error.message.startsWith("documentation/index.html: Safari"); }
};
const loads = 'const { boot } = await import("./runtime/boot.js"); boot({ wasmURL: "./app.wasm" });';
check("an import() Safari takes from beside the page is refused, where there is a <base>",
  [starts('<base href="../">', loads), starts("", loads), starts('<base href="./">', loads), starts('<base href="../">', `// was import("./runtime/boot.js")\nimport { boot } from "./runtime/boot.js"; boot({ wasmURL: "./app.wasm" });`)],
  [true, "documentation/app.wasm", "documentation/app.wasm", "app.wasm"]);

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
