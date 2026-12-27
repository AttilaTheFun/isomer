// An app's `.preferredColorScheme` against the system's: the style sheet's
// colours (the accent, a grouped list's cells and lines, the Mac's selection
// and push buttons) are the app's scheme's, as what the renderer draws is.

import { FakeNode, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");
createDOMTreeRenderer({ container: body.appendChild(new FakeNode("div")), sendEvent: () => {} });
const sheet = document.head.childNodes.find((node) => node.id === "iso-react-style").textContent;

/** The style sheet's rules, each with the media query it is in. */
function rules(text, media = "") {
  const found = [];
  for (let at = 0; at < text.length;) {
    const open = text.indexOf("{", at);
    if (open < 0) break;
    let end = open + 1;
    for (let depth = 1; depth > 0; end += 1) depth += text[end] === "{" ? 1 : text[end] === "}" ? -1 : 0;
    const head = text.slice(at, open).trim(), inside = text.slice(open + 1, end - 1);
    if (head.startsWith("@media")) found.push(...rules(inside, head.slice(6).trim()));
    else if (!head.startsWith("@")) for (const selector of head.split(",")) found.push({ media, selector: selector.trim(), inside });
    at = end;
  }
  return found;
}
const all = rules(sheet);

const applies = (media, { dark, width }) => !media || media.split(" and ").every((part) => {
  const [, name, value] = part.match(/^\(([a-z-]+): (\w+)\)$/);
  if (name === "prefers-color-scheme") return (value === "dark") === dark;
  return name === "min-width" ? width >= parseInt(value) : width <= parseInt(value);
});
// The page's own selectors, by how much each counts.
const PAGES = {
  ":root": [1, () => true],
  "html:not([data-theme=light])": [2, (theme) => theme !== "light"],
  "html[data-theme=dark]": [2, (theme) => theme === "dark"],
};
/** What the page has for `property`, on itself or, by `below`, on what is in it. */
function value(property, page, below = "") {
  let best = [0, null];
  for (const { media, selector, inside } of all) {
    const own = below ? (selector === below ? ":root" : selector.endsWith(` ${below}`) ? selector.slice(0, -below.length - 1) : null) : selector;
    const [weight, matches] = PAGES[own] ?? [];
    const declared = weight && inside.split(";").find((line) => line.startsWith(`${property}:`));
    if (declared && matches(page.theme) && applies(media, page) && weight >= best[0]) best = [weight, declared.slice(property.length + 1)];
  }
  return best[1];
}

const light = { tint: "#0088ff", cell: "#fff", separator: "rgba(60,60,67,0.29)", selection: "#0064e1", push: "rgba(0,0,0,0.06)" };
const dark = { tint: "#0091ff", separator: "rgba(84,84,88,0.65)", selection: "#0058d0", push: "rgba(255,255,255,0.13)" };
for (const width of [390, 1280]) {
  const wide = width >= 700;
  const expected = {
    light: { ...light, lines: wide ? "rgba(60,60,67,0.18)" : "rgba(60,60,67,0.12)" },
    dark: { ...dark, cell: wide ? "#2e2e30" : "#1c1c1e", lines: wide ? "rgba(255,255,255,0.1)" : "rgba(84,84,88,0.6)" },
  };
  for (const system of ["light", "dark"]) {
    for (const theme of ["", "light", "dark"]) {
      const page = { dark: system === "dark", theme, width };
      const found = {
        tint: value("--iso-tint", page), cell: value("--iso-cell-bg", page), separator: value("--iso-separator", page),
        selection: value("--iso-mac-selection", page), push: value("background", page, ".iso-mac-push"), lines: value("--iso-ig-sep", page),
      };
      const wanted = expected[theme || system];
      check(`${width} wide, the system ${system}, the app ${theme || "as the system"}`, found,
        Object.fromEntries(Object.keys(found).map((name) => [name, wanted[name]])));
    }
  }
}

process.exit(failures ? 1 : 0);
