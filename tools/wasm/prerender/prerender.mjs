// Writes an app's first screen into its site's page as HTML, so a visitor
// reads it (and a search engine, which may run no wasm at all) before the app
// has loaded (static_site's `prerender`, tools/wasm/defs.bzl).
//
//   node prerender.mjs <site directory> <page>...
//   node prerender.mjs <site directory> --pages <site_pages' JSON>
//   node prerender.mjs --profile <module> <notes> <site directory> <page>...   (or --pages)
//
// A page is a path in the site, in a directory of its own or not
// (quick-start/index.html): the app is told that address (`.onOpenURL`), and
// is the one the page itself boots, by the addresses its script names
// (runtime/boot.js, the .wasm) from its <base>, if it has one. Links the app
// makes to the site are written relative to the page.
//
// The screen is the app's own: its wasm run here, drawn by the site's DOM
// renderer (first_screen.mjs), in light and in dark, at every width a window
// has: what the app measured (a GeometryReader) follows the window in the page
// too, and where the app's layout breaks the page has a tree for each side
// (widths.mjs). A colour that differs between light and dark is written once,
// as `light-dark(…)`. boot.js takes the prebuilt screens away as the app's own
// first frame is drawn over them. A MetalView is a blank canvas until then.
import { realpathSync } from "node:fs";
import { readFile, writeFile } from "node:fs/promises";
import { availableParallelism } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { Worker } from "node:worker_threads";
import { WINDOWS, screensByWidth } from "./widths.mjs";

const VOID = new Set(["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"]);
const COLOR = /rgba?\([^()]*\)|#[0-9a-fA-F]{3,8}\b|\b(?:transparent|white|black)\b/g;

// Where the site is while it is built: what the app makes of its address
// starts so, and is written relative to the page.
const SITE = "https://prerender.invalid/";

const escaped = (text) => String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

/** A declaration's value in both appearances: the same, or its colours each
 *  as light-dark(). Undefined when they differ by more than colours. */
export function bothValues(light, dark) {
  if (light === dark) return light;
  if (light === undefined) return dark.match(COLOR)?.[0] === dark ? `light-dark(transparent,${dark})` : undefined;
  if (dark === undefined) return light.match(COLOR)?.[0] === light ? `light-dark(${light},transparent)` : undefined;
  if (light.replace(COLOR, "?") !== dark.replace(COLOR, "?")) return undefined;
  const darks = dark.match(COLOR);
  let at = 0;
  return light.replace(COLOR, (color) => {
    const other = darks[at++];
    return color === other ? color : `light-dark(${color},${other})`;
  });
}

/** One element for both appearances, or null when they differ by more than
 *  colours: they are then written apart. */
export function both(light, dark) {
  if (typeof light === "string" || typeof dark === "string") return light === dark ? light : null;
  const [name, attributes, style, children] = light, [otherName, otherAttributes, otherStyle, otherChildren] = dark;
  if (name !== otherName || JSON.stringify(attributes) !== JSON.stringify(otherAttributes)) return null;
  const merged = {};
  for (const property of new Set([...Object.keys(style), ...Object.keys(otherStyle)])) {
    const value = bothValues(style[property], otherStyle[property]);
    if (value === undefined) return null;
    merged[property] = value;
  }
  if (typeof children === "string" || typeof otherChildren === "string") {
    return children === otherChildren ? [name, attributes, merged, children] : null;
  }
  const inside = bothLists(children, otherChildren);
  return inside && [name, attributes, merged, inside];
}

function bothLists(light, dark) {
  if (light.length !== dark.length) return null;
  const merged = light.map((node, at) => both(node, dark[at]));
  return merged.includes(null) ? null : merged;
}

/** An element as HTML. What would load or run apart from the app (a frame, a
 *  video) is left empty. */
export function markup(node) {
  if (typeof node === "string") return escaped(node);
  const [name, attributes, style, children] = node;
  const own = { ...attributes };
  if (["iframe", "video", "audio"].includes(name)) { delete own.src; delete own.srcdoc; delete own.autoplay; }
  const css = Object.entries(style).map(([property, value]) => `${property}:${value}`).join(";");
  if (css) own.style = css;
  const tag = name + Object.entries(own).map(([key, value]) => value === "" ? ` ${key}` : ` ${key}="${escaped(value)}"`).join("");
  if (VOID.has(name)) return `<${tag}>`;
  return `<${tag}>${typeof children === "string" ? children : children.map(markup).join("")}</${name}>`;
}

// The screens drawn at once, each in a worker of its own.
const WORKERS = Math.min(8, Math.max(2, availableParallelism()));
let working = 0;
const waiting = [];

async function firstScreen(options) {
  if (working === WORKERS) await new Promise((next) => waiting.push(next));
  else working += 1;
  try {
    return await drawn(options);
  } finally {
    if (waiting.length) waiting.shift()();
    else working -= 1;
  }
}

function drawn(options) {
  return new Promise((done, failed) => {
    const worker = new Worker(new URL("./first_screen.mjs", import.meta.url), { workerData: options });
    worker.on("message", (screen) => { done(screen); worker.terminate(); });
    worker.on("error", failed);
    worker.on("exit", (code) => failed(new Error(`the app ended (${code}) before its first frame`)));
  });
}

/** What boot() is given of the app's bundle, by the name the app reads it by
 *  (Bundle.main and the process environment), as boot.js passes them on. */
const BUNDLE = {
  bundleIdentifier: "ISOMER_BUNDLE_IDENTIFIER", bundleName: "ISOMER_BUNDLE_NAME",
  bundleVersion: "ISOMER_BUNDLE_SHORT_VERSION", bundleBuild: "ISOMER_BUNDLE_VERSION",
};

/** A page's address, and what the addresses in it are relative to. */
function pageBase(text, page) {
  const address = page.replace(/(^|\/)index\.html$/, "$1");
  const base = new URL(text.match(/<base\b[^>]*\shref="([^"]*)"/i)?.[1] ?? "", new URL(address, SITE));
  if (!base.href.startsWith(SITE)) throw new Error(`${page}'s <base> is another site's: ${base}`);
  return { address, base };
}

/** The page's own script that boots its app, as a module to run here: what it
 *  imports of the site by file, and in place of boot.js one that says what
 *  the page boots with (first_screen.mjs). */
export function bootScript(text, page, site) {
  const { base } = pageBase(text, page);
  const script = [...text.matchAll(/<script\b[^>]*\btype="module"[^>]*>([\s\S]*?)<\/script>/gi)]
    .map(([, source]) => source).find((source) => source.includes("runtime/boot.js"));
  return script?.replace(/((?:\bfrom|\bimport)\s*\(?\s*)(["'])(\.{0,2}\/[^"']+)\2/g, (_, before, quote, reference) => {
    const { pathname, search } = new URL(reference, base);
    const file = decodeURIComponent(pathname.slice(1));
    return before + JSON.stringify(file.endsWith("runtime/boot.js")
      ? "data:text/javascript,export const boot = globalThis.isoPageBoots, mountIsomer = (container, options) => boot(options);"
      : pathToFileURL(join(site, file)).href + search);
  });
}

/** Where a page's app is, by the page's own text: its address, its modules'
 *  directory and its wasm as paths in the site, the stamp its imports carry
 *  (defs.bzl), the bundle's name and version where the page writes them as
 *  plain strings, and the site's root as a link in the page says it. */
export function pageApp(text, page) {
  const { address, base } = pageBase(text, page);
  // Safari asks for the module beside the page itself, whatever its <base>
  // says (WebKit bug 201692), and the app never starts there.
  const inline = [...text.matchAll(/<script\b(?![^>]*\bsrc\s*=)[^>]*>(.*?)<\/script>/gis)].map(([, script]) => script).join("\n")
    .replace(/\/\*.*?\*\/|(?<![:'"\\])\/\/[^\n]*/gs, "");
  const loaded = inline.match(/\bimport\s*\(\s*["'`](\.{1,2}\/[^"'`]+)/)?.[1];
  if (loaded && new URL(loaded, base).href !== new URL(loaded, new URL(address, SITE)).href) {
    const problem = `${page}: Safari doesn't use the page's <base> for import("${loaded}"), and never loads it: ` +
      `import it at the top of the script (import { … } from "${loaded}")`;
    // Where a site is served from may be what a <base> with no "../" says.
    if (!/<base\b[^>]*\shref="\//i.test(text)) throw new Error(problem);
    console.error(`prerender: warning: ${problem}, unless the <base> is the page's own folder`);
  }
  const path = (reference) => decodeURIComponent(new URL(reference, base).pathname.slice(1));
  const [, modules, stamp = ""] = text.match(/["']([^"']*)runtime\/boot\.js(\?v=\d+)?["']/) ?? ["", "./"];
  const wasm = text.match(/["']([^"'?]+\.wasm)(\?v=\d+)?["']/)?.[1] ?? `${modules}app.wasm`;
  const environment = {};
  for (const [name, variable] of Object.entries(BUNDLE)) {
    const value = text.match(new RegExp(`\\b${name}\\s*:\\s*(["'])((?:(?!\\1)[^\\\\\\n])+)\\1`))?.[2];
    if (value) environment[variable] = value;
  }
  return { address, modules: path(modules), wasm: path(wasm), stamp, environment,
           root: "../".repeat(base.pathname.split("/").length - 2) || "./" };
}

// Compiled once, for every page that starts it.
const modules = new Map();
function compiled(path) {
  if (!modules.has(path)) modules.set(path, readFile(path).then((bytes) => WebAssembly.compile(bytes)));
  return modules.get(path);
}

/** Which of the screens a page shows at its width, and the lengths that follow
 *  it there. A screen's name in the page is its index, after `names`. */
export function widthRules(screens, names = "") {
  const rules = [];
  const add = (query, index, css) => {
    const rule = `[data-iso-prebuilt="${names}${index}"]{${css}}`;
    rules.push(query ? `@media ${query}{${rule}}` : rule);
  };
  screens.forEach(({ from, lengths }, index) => {
    for (const [width, values] of lengths) {
      add(width > from && `(min-width:${width}px)`, index, Object.entries(values).map(([name, value]) => `${name}:${value}`).join(";"));
    }
    if (from) add(`not (min-width:${from}px)`, index, "display:none");
    if (screens[index + 1]) add(`(min-width:${screens[index + 1].from}px)`, index, "display:none");
  });
  return rules.join("\n");
}

/** The screens' HTML and rules: a screen is one for both appearances where they
 *  differ by colours alone, otherwise one for each. */
export function bothScreens(light, dark, root = "./") {
  const html = (name, scheme, screen) =>
    `<div data-iso-prebuilt="${name}"${scheme && ` data-scheme="${scheme}"`}>${screen.map(markup).join("").replaceAll(SITE, root)}</div>`;
  const breaks = (screens) => JSON.stringify(screens.map(({ from, lengths }) => [from, lengths]));
  if (breaks(light) === breaks(dark)) {
    return {
      html: light.flatMap(({ screen }, index) => {
        const merged = bothLists(screen, dark[index].screen);
        return merged ? [html(index, "", merged)] : [html(index, "light", screen), html(index, "dark", dark[index].screen)];
      }).join("\n"),
      rules: widthRules(light),
    };
  }
  const each = [["light", light], ["dark", dark]];
  return {
    html: each.flatMap(([scheme, screens]) => screens.map(({ screen }, index) => html(`${scheme}-${index}`, scheme, screen))).join("\n"),
    rules: each.map(([scheme, screens]) => widthRules(screens, `${scheme}-`)).join("\n"),
  };
}

/** Has a page's first screens drawn by a module that notes what it runs
 *  (Binaryen's wasm-split --instrument), each screen's notes in files. */
async function profile(noting, notes, site, page) {
  const text = await readFile(join(site, page), "utf8");
  const { root, ...app } = pageApp(text, page);
  const module = await compiled(noting);
  const script = `${notes}.page.mjs`;
  await writeFile(script, bootScript(text, page, site) ?? "");
  await Promise.all(WINDOWS.flatMap((window) => [false, true].map((dark) =>
    firstScreen({ site, module, ...app, script, dark, ...window, profile: `${notes}.${window.name}.${dark ? "dark" : "light"}` }))));
}

async function prerender(site, page) {
  const path = join(site, page);
  const text = await readFile(path, "utf8");
  const { root, wasm, ...app } = pageApp(text, page);
  const module = await compiled(join(site, wasm));
  const opening = text.match(/<body\b[^>]*>/i);
  if (!opening || !/<\/head>/i.test(text)) throw new Error(`${page} has no <head> and <body> to write a first screen into`);
  const [light, dark] = await Promise.all([false, true].map((dark) =>
    Promise.all(WINDOWS.map((window) => firstScreen({ site, module, wasm, ...app, dark, ...window })))));
  const [lightScreens, darkScreens] = [light, dark].map((windows) => screensByWidth(windows.map(({ screens }) => screens)));
  const { html, rules } = bothScreens(lightScreens, darkScreens, root);
  // The renderer's own style sheet, by its id, so the app doesn't add it
  // again; and which screen shows. An address that opens the app elsewhere
  // than its first screen shows none.
  const style = `<style id="iso-react-style">${light[0].style}</style>
<style data-iso-prebuilt>
[data-iso-prebuilt]{position:absolute;inset:0;overflow:hidden;display:flex;flex-direction:column}
style[data-iso-prebuilt],[data-iso-live] [data-iso-prebuilt]{display:none}
${rules}
@media (prefers-color-scheme:dark){[data-iso-prebuilt][data-scheme="light"]{display:none}}
@media not (prefers-color-scheme:dark){[data-iso-prebuilt][data-scheme="dark"]{display:none}}
</style>
<script data-iso-prebuilt>if(location.hash.length>1||/[?&](renderer|ISO_\\w+)=/.test(location.search))document.documentElement.dataset.isoLive=""</script>
`;
  const written = text
    .replace(/<\/head>/i, (end) => style + end)
    .replace(opening[0], () => `${opening[0]}\n${html}`);
  await writeFile(path, written);
}

// By its real path: a build runs it through a link, and node names a module by
// the file itself.
if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const profiling = process.argv[2] === "--profile";
  const [noting, notes] = profiling ? process.argv.slice(3) : [];
  const [site, ...rest] = process.argv.slice(profiling ? 5 : 2);
  if (!site || !rest.length || (rest[0] === "--pages" && rest.length !== 2)) {
    console.error("usage: prerender.mjs [--profile <module> <notes>] <site directory> (<page>... | --pages <JSON>)");
    process.exit(2);
  }
  const main = async () => {
    const pages = rest[0] === "--pages"
      ? JSON.parse(await readFile(rest[1], "utf8")).map(({ path }) => `${path}index.html`) : rest;
    await Promise.all(pages.map((page, index) => (profiling ? profile(resolve(noting), `${resolve(notes)}.${index}`, resolve(site), page)
      : prerender(resolve(site), page)).catch((error) => {
      throw new Error(`${page}: ${error.stack ?? error}`);
    })));
  };
  main().then(() => process.exit(0), (error) => { console.error(`prerender: ${error.message}`); process.exit(1); });
}
