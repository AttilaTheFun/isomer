// The web half of the DOMRenderer (the component-system renderer
// bound by isoStart when the page asks for "dom", or "react", its name until 0.51).
//
// Interprets the runtime's serialized view tree (docs/renderer_layers.md) as
// React elements built from web-native components: flex layout, real inputs
// (<input type=search|date|checkbox>, <select>), a header nav bar, a bottom
// tab bar, and modal presentations. Interactive nodes report back through
// `sendEvent(id, value)` (which feeds Runtime.hostViewEvent). React owns
// layout and reconciliation — the runtime never computes frames or emits
// draw commands under this binding.
//
// Its components are React's kind (elements, hooks, a root), run by
// Isomer's DOM core (dom_core.js), which makes the DOM React DOM 18 made for
// them before 0.49, when React itself was removed from the web.

import { React as R, ReactDOM as RD } from "./dom_core.js";
import { resolveImageSource } from "./raster.js";
import { SYMBOLS } from "./symbols.js";
import { storeFiles } from "./imported_files.js";
import { editedText, lineBreak, shownOffset, shownText, textOffset } from "./field_text.js";
import {
  BAR_BACKGROUND,
  CELL_BACKGROUND,
  FROST_MASK,
  GROUPED_BACKGROUND,
  MAC_DARK_FILLS,
  MAC_DARK_PAGE,
  MAC_DARK_SIDEBAR,
  MAC_TEXT_SIZES,
  MATERIAL_BLUR,
  MONO_FONT,
  SEPARATOR,
  SYSTEM_FONT,
  alignCSS,
  baselineCSS,
  familyWeights,
  fitText,
  fontFamilyCSS,
  gradientCSS,
  heaviestFace,
  inDark,
  isDesktop,
  pageDark,
  rgba,
  rowInsetValues,
  rowPadding,
  synthesizeBold,
  textSize,
  textWeight,
  baseStyle as styleBase,
  layerTransform,
  fillCSS as styleFill,
  namedFillCSS as styleNamedFill,
} from "./render_style.js";

// A StrokeStyle other than the default, as the core sends it
// ("cap,join,miter,phase,dash…", lengths in points), as SVG's stroke
// attributes. SVG repeats an odd number of dash lengths once, as Core
// Graphics does.
function svgStrokeStyle(style) {
  const parts = (style || "").split(",");
  if (parts.length < 4) return {};
  const attributes = { strokeLinecap: parts[0], strokeLinejoin: parts[1], strokeMiterlimit: Number(parts[2]) || 10 };
  const dashes = parts.slice(4).map(Number).filter((length) => !Number.isNaN(length));
  if (dashes.some((length) => length > 0)) {
    attributes.strokeDasharray = dashes.join(" ");
    attributes.strokeDashoffset = Number(parts[3]) || 0;
  }
  return attributes;
}

/// An SF Symbol drawn from the portable table as an inline SVG sized to
/// the text it stands in (an `Image(systemName:)` is a text node carrying
/// `params.symbol`); unknown names keep the guest's fallback glyph.
/** A shape node's `path` param (Shapes.swift: `M x y`, `L x y`, `Z`,
 *  `R x y w h`, `Q x y w h r`, `E x y w h`, in the unit square) as SVG
 *  path data. A rounded rect's corners and an ellipse are arcs. */
function svgPathData(text) {
  const t = text.split(" ");
  const out = [];
  for (let i = 0; i < t.length;) {
    const op = t[i++];
    const n = () => Number(t[i++]);
    if (op === "M") out.push(`M ${n()} ${n()}`);
    else if (op === "L") out.push(`L ${n()} ${n()}`);
    else if (op === "Z") out.push("Z");
    else if (op === "R") { const x = n(), y = n(), w = n(), h = n(); out.push(`M ${x} ${y} h ${w} v ${h} h ${-w} Z`); }
    else if (op === "Q") {
      const x = n(), y = n(), w = n(), h = n(), r = Math.min(n(), w / 2, h / 2);
      out.push(`M ${x + r} ${y} h ${w - 2 * r} a ${r} ${r} 0 0 1 ${r} ${r} v ${h - 2 * r} a ${r} ${r} 0 0 1 ${-r} ${r} h ${-(w - 2 * r)} a ${r} ${r} 0 0 1 ${-r} ${-r} v ${-(h - 2 * r)} a ${r} ${r} 0 0 1 ${r} ${-r} Z`);
    } else if (op === "E") {
      const x = n(), y = n(), w = n(), h = n(), rx = w / 2, ry = h / 2;
      out.push(`M ${x} ${y + ry} a ${rx} ${ry} 0 1 0 ${w} 0 a ${rx} ${ry} 0 1 0 ${-w} 0 Z`);
    } else break;
  }
  return out.join(" ");
}

// The symbol of that name; for a `.fill` the table lacks, its outline.
function symbolEntry(name) {
  return SYMBOLS[name] || SYMBOLS[String(name).replace(/\.fill$/, "")];
}

let symbolMasks = 0;
function symbolSVG(h, name, size, color, weight, extraStyle, secondary) {
  const entry = symbolEntry(name);
  if (!entry) return null;
  const px = Math.round((Number(size) || 17) * 1.15);
  const bold = Number(weight) >= 600;
  // A filled badge's glyph is cut out of it, what is behind showing through
  // (SF's `.fill`: a white play.circle.fill over a tile shows the tile in
  // its triangle); a closed glyph (the triangle) is cut out whole. Each
  // drawing's mask has an id of its own: a shared one would resolve to the
  // first in the page, which a hidden element's mask does not draw.
  const cut = entry.inner && !secondary ? `iso-cut-${++symbolMasks}` : null;
  const closedGlyph = !!entry.inner && /[zZ]\s*$/.test(entry.inner);
  return h("svg", {
    viewBox: "0 0 24 24", width: px, height: px, "aria-hidden": "true",
    // With a secondary style (`.foregroundStyle(_:_:)`) a filled badge takes
    // it, and its glyph the primary colour.
    fill: entry.fill ? (secondary && entry.inner ? secondary : "currentColor") : "none", stroke: secondary && entry.inner ? secondary : "currentColor",
    strokeWidth: entry.fill ? 1.5 : (bold ? 2.4 : 2), strokeLinecap: "round", strokeLinejoin: "round",
    style: { display: "inline-block", verticalAlign: "-0.2em", color, flexShrink: 0, ...extraStyle },
  }, cut ? h("defs", { key: "m" }, h("mask", { id: cut, maskUnits: "userSpaceOnUse", x: -2, y: -2, width: 28, height: 28 },
       h("rect", { x: -2, y: -2, width: 28, height: 28, fill: "#fff" }),
       h("path", { d: entry.inner, fill: closedGlyph ? "#000" : "none", stroke: "#000", strokeWidth: 2.2 }))) : null,
     h("path", { key: "d", d: entry.d, mask: cut ? `url(#${cut})` : undefined }),
     // With a secondary style, the glyph in the primary.
     entry.inner && !cut ? h("path", { key: "i", d: entry.inner, fill: closedGlyph ? "currentColor" : "none", stroke: "currentColor", strokeWidth: 2.2 }) : null);
}

// Whether what takes the pointer back takes it: the nearest view around it
// that says (`--iso-hits`), which is one with `.allowsHitTesting(false)`, or
// a presentation, whose content is not under the view it is presented from.
const HITS = "var(--iso-hits,auto)";
const NO_HITS = { "--iso-hits": "none", pointerEvents: "none" };
const PRESENTED_HITS = { "--iso-hits": "auto", pointerEvents: "auto" };
// The page's `.tabViewCustomization` @AppStorage arrangement is kept under
// this prefix, so its key is the renderer's own and never names another item.
const ARRANGEMENT_PREFIX = "iso-tab-arrangement:";

/** The address to open when code that isn't the page's own asks for it (a
 *  wasm guest, an app on a server): a web page, an email or a phone number;
 *  null for any other, `javascript:` above all, which would run in this page
 *  (GuestAccess.link's twin, shared/guest_access). */
export function guestLink(address) {
  const scheme = /^([a-z][a-z0-9+.-]*):/i.exec(address);
  return scheme && ["http", "https", "mailto", "tel"].includes(scheme[1].toLowerCase()) ? address : null;
}

/** A `Link`'s address for its `<a>`: what guestLink allows and, in the
 *  page's own app, an address relative to the page; null leaves the link a
 *  button. */
function linkAddress(address, guest) {
  if (!address) return null;
  return guestLink(address) ?? (guest || /^[^/?#]*:/.test(address) ? null : address);
}

/** Whether an address is on this page's own site. */
export function onThisSite(address) {
  try {
    const { protocol, origin } = new URL(address, globalThis.location.href);
    return (protocol === "http:" || protocol === "https:") && origin === globalThis.location.origin;
  } catch {
    return false;
  }
}

/** An address a guest's web view may show. */
function guestPage(address) {
  try {
    const { protocol } = new URL(address, globalThis.location?.href);
    return ["http:", "https:", "data:", "about:"].includes(protocol) ? address : "about:blank";
  } catch {
    return "about:blank";
  }
}

// Put before the HTML a guest shows: its origin is not this page's, so the
// frame says its title itself: as it changes, and when asked.
const TITLE_MESSAGE = "isomer:title";
const TITLE_SCRIPT = `<script>(() => {
  let told;
  const tell = () => { if (document.title !== told) parent.postMessage({ type: "${TITLE_MESSAGE}", title: told = document.title }, "*"); };
  new MutationObserver(tell).observe(document.head, { subtree: true, childList: true, characterData: true });
  addEventListener("load", tell);
  addEventListener("message", (event) => {
    if (event.source !== parent || event.data?.type !== "${TITLE_MESSAGE}") return;
    told = undefined;
    tell();
  });
})()</script>`;

// Renderers share a page, one inside another's view when the page's app shows
// a guest's. Each marks its container, so that what is looked up by an
// attribute is taken from the renderer that drew it.

/** Where a pointer event is: in the window, or in `element`'s own points
 *  (a scaled view's too). */
function placeIn(element, e, inWindow) {
  if (inWindow) return { x: e.clientX, y: e.clientY };
  const box = element.getBoundingClientRect();
  const scale = element.offsetWidth ? box.width / element.offsetWidth || 1 : 1;
  return { x: (e.clientX - box.left) / scale, y: (e.clientY - box.top) / scale };
}

/** What a tap sends: its place, "x,y", if the app asks ("tapAt") and it has
 *  one (a keyboard's press has none). */
function tapPlace(n, e) {
  const space = (n.params || {}).tapAt;
  if (!space || !e.detail) return "";
  const at = placeIn(e.currentTarget, e, space === "global");
  return `${at.x},${at.y}`;
}

/** The mark ({ guest }) of the renderer that drew `node`, or null. */
function rendererOf(node) {
  for (let at = node; at; at = at.parentNode) if (at.__isoRenderer) return at.__isoRenderer;
  return null;
}

/** The button a shortcut presses. In a guest that has the focus, its own
 *  first; then the page's; then any guest's. So a guest answers a shortcut of
 *  the page's only while someone is typing or tapping in it. The last one
 *  marked wins, as the one on top. */
export function shortcutButton(marked, target) {
  const found = [];
  for (const view of marked) {
    const renderer = rendererOf(view);
    const button = view.matches("[data-tap]") ? view
      : [...view.querySelectorAll("[data-tap]")].find((inner) => rendererOf(inner) === renderer);
    if (button) found.unshift({ button, renderer });
  }
  const focused = rendererOf(target);
  const best = (focused?.guest && found.find(({ renderer }) => renderer === focused))
    || found.find(({ renderer }) => !renderer?.guest) || found[0];
  return best ? best.button : null;
}

// What Enter presses when it has the focus.
const BUTTONS = '[role="button"][tabindex],[role^="menuitem"],button,a[href]';
// What a key types text into.
const TYPED_IN = 'textarea,[contenteditable],input:not([type="checkbox"]):not([type="radio"]):not([type="range"]):not([type="button"])';
// What takes a press of its own inside a button (a row's switch or field).
const CONTROLS = "input,textarea,select,button,a[href],iframe,[contenteditable],[tabindex]";

/** The sheet, alert or cover on top of what is presented. */
const topModal = () => [...document.querySelectorAll('[aria-modal="true"]')].at(-1);

/** Where Tab goes from `focused`, among what the topmost sheet, alert or cover
 *  holds: what is behind it can't be used. Undefined: where the browser takes
 *  it; null: nowhere. */
export function tabInModal(modal, focused, backward) {
  if (!modal) return undefined;
  const stops = [...modal.querySelectorAll(CONTROLS)].filter((element) =>
    element.tabIndex >= 0 && !element.disabled && element.type !== "hidden" && element.getClientRects().length > 0);
  const first = stops[0] ?? null, last = stops.at(-1) ?? null;
  if (!modal.contains(focused)) return backward ? last : first;
  if (backward ? focused === first || focused === modal : focused === last || !last) return backward ? last : first;
  return undefined;
}

/** How tall a sheet's panel has to be for its content to show whole, or null
 * when nothing in it scrolls. A split view's columns stand side by side, so
 * the tallest decides: each scroll's content, and a column that has none. */
export function sheetContentHeight(panel) {
  // The panel opens scaled down (its transform), and rects are measured so:
  // undone here, or it would open that much too short and scroll.
  const scale = panel.getBoundingClientRect().height / panel.offsetHeight || 1;
  // What a scroll holds, which its scrollHeight does not say when it is less
  // than the scroll's own height: the lowest of its children (through
  // `display: contents` wrappers), plus its bottom padding.
  const held = (scroller) => {
    const top = scroller.getBoundingClientRect().top - scroller.scrollTop * scale;
    let bottom = top;
    const lowest = (el) => {
      for (const c of el.children) {
        if (getComputedStyle(c).display === "contents") lowest(c);
        else bottom = Math.max(bottom, c.getBoundingClientRect().bottom);
      }
    };
    lowest(scroller);
    return (bottom - top) / scale + (parseFloat(getComputedStyle(scroller).paddingBottom) || 0)
      + scroller.offsetHeight - scroller.clientHeight;
  };
  // The panel around an element that wants this height: with what stands
  // above and below it (the bars), and no less than a frame's `minHeight`.
  const around = (element, height) => {
    let inner = element;
    for (let el = element; ; el = el.parentElement) {
      if (el !== element && getComputedStyle(el).display !== "contents") {
        height += Math.max(0, el.offsetHeight - inner.offsetHeight);
        inner = el;
      }
      height = Math.max(height, parseFloat(getComputedStyle(el).minHeight) || 0);
      if (el === panel) return height;
    }
  };
  const vertical = [...panel.querySelectorAll("[data-edge-scroll],[data-iso-scroll]")]
    .filter((el) => el.offsetHeight && /auto|scroll/.test(getComputedStyle(el).overflowY));
  if (!vertical.length) return null;
  let needed = 0;
  for (const scroller of vertical) {
    // One inside another is part of what that one holds.
    if (vertical.some((other) => other !== scroller && other.contains(scroller))) continue;
    needed = Math.max(needed, around(scroller, held(scroller)));
  }
  for (const column of panel.querySelectorAll("[data-iso-column]")) {
    if (vertical.some((el) => column.contains(el) || el.contains(column))) continue;
    const { height, alignSelf } = column.style;
    column.style.height = "max-content";
    column.style.alignSelf = "flex-start";
    const own = column.offsetHeight;
    column.style.height = height;
    column.style.alignSelf = alignSelf;
    needed = Math.max(needed, around(column, own));
  }
  return needed;
}

/** The widest frame a sheet's content asks for (`.frame(minWidth:)`,
 * `.frame(width:)`), 0 when it asks for none: one around all of it, or one
 * around what scrolls in it. */
export function sheetContentWidth(panel) {
  let widest = 0;
  const asks = (el) => { widest = Math.max(widest, parseFloat(el.style.minWidth) || 0, /px$/.test(el.style.width) ? parseFloat(el.style.width) : 0); };
  for (let el = panel; el.children.length === 1;) asks(el = el.children[0]);
  for (const scroller of panel.querySelectorAll("[data-edge-scroll],[data-iso-scroll]")) {
    for (let el = scroller; el && el !== panel; el = el.parentElement) asks(el);
  }
  return widest;
}

// `guest`: the tree is not the page's own app's but a wasm bundle's the page
// runs, or an app's on a server, which may be anyone's: the HTML it shows in
// a web view runs in an origin of its own, not this page's, whose storage and
// document it can't reach.
export function createDOMTreeRenderer({ container, sendEvent, sendKey = (id, value) => { sendEvent(id, value); return false; }, assetBase = "assets/", mapSurface = null, metalViews = null, documentScroll = false, readFile = null, guest = false }) {
  const h = R.createElement;
  const root = RD.createRoot(container);
  const self = container.__isoRenderer = { guest };
  // The first element this renderer drew that matches: not one of a guest's
  // shown inside it.
  const findOwn = (selector) => {
    const first = container.querySelector(selector);
    if (!first || rendererOf(first) === self) return first;
    return [...container.querySelectorAll(selector)].find((el) => rendererOf(el) === self) || null;
  };

  // `.keyboardShortcut`: a key press finds the view marked with it on the
  // page now and presses the button in it (⌘ is Ctrl off the Mac).
  if (!window.__isoShortcuts) {
    window.__isoShortcuts = true;
    const mac = /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent);
    // What has the focus hears a key without ⌘ or Ctrl first: a text field
    // types it, and a `.focusable()` view's `.onKeyPress` may take it. An
    // arrow is the shortcut's, as on the Mac.
    const plain = (e) => !(e.metaKey || e.ctrlKey) && !e.key?.startsWith("Arrow");
    const typed = (e) => plain(e) && [...(e.key || "")].length === 1 && !!e.target?.closest?.(TYPED_IN);
    const pressShortcut = (e) => {
      const names = { Enter: "enter", Escape: "escape", Tab: "tab", " ": "space", Backspace: "backspace",
        ArrowUp: "arrowup", ArrowDown: "arrowdown", ArrowLeft: "arrowleft", ArrowRight: "arrowright" };
      const parts = [];
      if (mac ? e.metaKey : e.ctrlKey) parts.push("cmd");
      if (mac && e.ctrlKey) parts.push("ctrl");
      if (e.altKey) parts.push("alt");
      if (e.shiftKey) parts.push("shift");
      parts.push(names[e.key] || (e.key || "").toLowerCase());
      const marked = document.querySelectorAll(`[data-shortcut="${CSS.escape(parts.join("+"))}"]`);
      const button = shortcutButton(marked, e.target);
      if (!button) return;
      // Enter and Space press what has the focus, where that is a button.
      if (/^(enter|space)$/.test(parts.join("+")) && e.target.closest?.(BUTTONS)) return;
      e.preventDefault();
      button.click();
    };
    const waits = (e) => plain(e) && !!e.target?.closest?.("[data-iso-stop]");
    document.addEventListener("keydown", (e) => { if (!typed(e) && !waits(e)) pressShortcut(e); }, true);
    document.addEventListener("keydown", (e) => { if (!e.defaultPrevented && !typed(e) && waits(e)) pressShortcut(e); });
    // A field shows that it has the focus when the keyboard moved it there
    // (Tab), as a browser's buttons do: a field that is pressed, or that the
    // app focuses, has its caret, and SwiftUI rings none then either.
    const byKeyboard = (on) => () => { document.documentElement?.toggleAttribute?.("data-iso-keys", on); };
    document.addEventListener("keydown", (e) => { if (e.key === "Tab") byKeyboard(true)(); }, true);
    // After what has the focus: an editor that takes Tab for itself, or a
    // search field that Escape clears, keeps it.
    document.addEventListener("keydown", (e) => {
      if (e.defaultPrevented || e.isComposing) return;
      if (e.key === "Escape") {
        if (e.target.type !== "search" || !e.target.value) topModal()?.isoEscape?.(e);
        return;
      }
      if (e.key !== "Tab") return;
      const next = tabInModal(topModal(), document.activeElement, e.shiftKey);
      if (next === undefined) return;
      e.preventDefault();
      next?.focus();
    });
    // Tab out of a web view in a sheet is the browser's: back into the sheet.
    document.addEventListener("focusin", (e) => {
      const modal = document.documentElement?.hasAttribute?.("data-iso-keys") && topModal();
      if (modal && !modal.contains(e.target) && !e.target.closest?.('[role="menu"]')) tabInModal(modal, null, false)?.focus();
    });
    document.addEventListener("pointerdown", byKeyboard(false), true);
  }

  if (!document.getElementById("iso-react-style")) {
    const style = document.createElement("style");
    style.id = "iso-react-style";
    style.textContent =
      // The accent where no `.tint` is set: Color.accentColor (Color.swift).
      ":root{--iso-tint:#0088ff}" + inDark((page) => `${page}{--iso-tint:#0091ff}`) +
      "@keyframes iso-spin{to{transform:rotate(1turn)}}" +
      ".iso-field,.iso-menu-row,[aria-modal]{outline:none}" +
      // Safari fades a disabled field; an iPhone's isn't dimmed.
      ".iso-field:disabled{opacity:1;-webkit-text-fill-color:currentcolor}" +
      ".iso-menu-row:is(:hover,:focus){background:rgba(120,120,128,0.18)}" +
      "[data-iso-keys] :is(.iso-field,.iso-switch,.iso-tap):focus{outline:2px solid var(--iso-tint);outline-offset:2px}" +
      // A row's inside it: its list clips what is outside.
      "[data-iso-keys] .iso-tap-row:focus{outline-offset:-2px}" +
      // `.progressViewStyle(.linear)` with no value: a third of the bar
      // sliding across its track.
      "@keyframes iso-slide{from{left:-34%}to{left:100%}}" +
      ".iso-indeterminate{position:absolute;top:0;bottom:0;width:34%;border-radius:2px;" +
      "background:var(--iso-tint);animation:iso-slide 1.2s ease-in-out infinite}" +
      // A slider as SwiftUI draws it, still the browser's own to use: the
      // track in the tint up to the thumb's middle, then a faint grey (left
      // to `accent-color`, Chrome makes the rest nearly black beside a
      // light tint). Its thumb runs between the track's ends.
      ".iso-range{-webkit-appearance:none;appearance:none;background:none;margin:0;padding:0;height:31px;" +
      "--thumb-w:37px;--thumb-h:24px;--thumb-shadow:0 1px 9px rgba(0,0,0,0.13);" +
      "--fill:calc(var(--thumb-w)/2 + (100% - var(--thumb-w))*var(--iso-at,0));" +
      "--track:linear-gradient(to right,var(--iso-tint) var(--fill),rgba(120,120,120,0.19) var(--fill))}" +
      ".iso-range-mac{height:16px;--thumb-w:20px;--thumb-h:16px;--thumb-shadow:0 0.5px 3px rgba(0,0,0,0.2)}" +
      ".iso-range:disabled{opacity:0.5}" +
      ".iso-range::-webkit-slider-runnable-track{height:6px;border-radius:3px;background:var(--track)}" +
      ".iso-range::-moz-range-track{height:6px;border-radius:3px;background:var(--track)}" +
      ".iso-range::-webkit-slider-thumb{-webkit-appearance:none;width:var(--thumb-w);height:var(--thumb-h);" +
      "margin-top:calc((6px - var(--thumb-h))/2);border:none;border-radius:99px;background:#fff;box-shadow:var(--thumb-shadow)}" +
      ".iso-range::-moz-range-thumb{width:var(--thumb-w);height:var(--thumb-h);" +
      "border:none;border-radius:99px;background:#fff;box-shadow:var(--thumb-shadow)}" +
      // The spinner in the text's own colour, as iOS draws it in the
      // secondary label's: a faint track and a stronger head, so it reads on
      // a dark page and turns white on a selected row (a fixed mid-grey was
      // all but invisible on both). The fixed grey stays for browsers without
      // color-mix.
      ".iso-spinner{width:22px;height:22px;border-radius:50%;flex:none;" +
      "border:2.5px solid rgba(120,120,128,0.3);border-top-color:rgba(120,120,128,0.9);" +
      "border-color:color-mix(in srgb,currentColor 22%,transparent);" +
      "border-top-color:color-mix(in srgb,currentColor 85%,transparent);" +
      "animation:iso-spin 0.8s linear infinite}" +
      // A chat's rows (a bottom-anchored list) are laid out for real, off
      // screen too: sized by the 44pt estimate, a thread opening at its end
      // pinned against the estimates, then its last rows took their real
      // heights and the text under the reader moved.
      ".iso-anchor-bottom [data-iso-cell]{content-visibility:visible !important}" +
      ".iso-tap{transition:background-color 0.12s}" +
      // An upper ZStack layer passes the pointer through its empty space
      // (stacks, spacers, frames), as SwiftUI hit-tests only content: what
      // can be hit inside it (data-hit, and the browser's own controls,
      // which a bar or a text editor makes for itself) takes it back, as
      // HITS says.
      ".iso-pass :is([data-hit],button,input,textarea,select,iframe){pointer-events:" + HITS + "}" +
      ".iso-bar-item:not(:disabled):hover{background:rgba(120,120,128,0.16) !important}" +
      ".iso-bar-item:not(:disabled):active{background:rgba(120,120,128,0.26) !important}" +
      ".iso-tap:not(.iso-own-press,.iso-holds-clip,[data-disabled]):active{background-color:rgba(120,120,128,0.18) !important}" +
      // (In the corners its rounded clip cuts a tap lands, and shows nothing.)
      ".iso-holds-clip:not(.iso-own-press,[data-disabled]):active>*{background-color:rgba(120,120,128,0.18) !important}" +
      ".iso-switch{appearance:none;-webkit-appearance:none;width:44px;height:26px;flex:none;" +
      "border-radius:13px;background:rgba(120,120,128,0.35);position:relative;outline:none;" +
      "cursor:pointer;transition:background 0.15s;border:none;margin:0}" +
      ".iso-switch:checked{background:#34c759}" +
      ".iso-switch::after{content:'';position:absolute;left:2px;top:2px;width:22px;height:22px;" +
      "border-radius:50%;background:#fff;box-shadow:0 1px 3px rgba(0,0,0,0.3);transition:left 0.15s}" +
      ".iso-switch:checked::after{left:20px}" +
      // iOS inset-grouped list: rows in rounded groups on the grouped
      // background, separators inset from the leading edge, the last row of
      // a group (before a header, or at the end) closing it. The groups are
      // rounded as iOS 26 rounds them: 26px, the circle that fits the
      // simulator's corner (10px was the radius before Liquid Glass); a
      // one-row group comes out a capsule, as there.
      ".iso-ig{padding:12px 16px 24px;box-sizing:border-box;display:flex;flex-direction:column;align-self:stretch;width:100%}" +
      ".iso-ig-row{background:var(--iso-cell-bg,#fff);position:relative}" +
      // iOS 26's separator: inset 16pt from both edges, lighter than the
      // older hairline.
      ".iso-ig-row::after{content:'';position:absolute;left:var(--iso-sep-l,16px);right:var(--iso-sep-r,16px);bottom:0;height:1px;background:var(--iso-ig-sep)}" +
      ".iso-ig-row:first-child,.iso-ig-header+.iso-ig-row,.iso-ig-footer+.iso-ig-row{border-top-left-radius:26px;border-top-right-radius:26px}" +
      ".iso-ig-row:last-child,.iso-ig-row:has(+ .iso-ig-header),.iso-ig-row:has(+ .iso-ig-footer){border-bottom-left-radius:26px;border-bottom-right-radius:26px}" +
      ".iso-ig-row:last-child::after,.iso-ig-row:has(+ .iso-ig-header)::after,.iso-ig-row:has(+ .iso-ig-footer)::after{display:none}" +
      ".iso-ig-selected,.iso-ig-selected *{color:#fff!important}" +
      ".iso-ig-selected::after,.iso-ig-row:has(+ .iso-ig-selected)::after{display:none}" +
      // Headers as iOS 26 draws them: sentence case, secondary, a step
      // smaller than the rows.
      ".iso-ig-header{padding:22px 16px 8px;font-size:15px;color:rgba(120,120,128,0.95)}" +
      // iOS 26: the first header close under the title, 36pt between
      // sections without one.
      ".iso-ig-header:first-child{padding-top:0!important}" +
      ".iso-ig-gap{padding:0!important;height:36px;min-height:36px}" +
      // A section's footer, under its group in line with its rows' text.
      ".iso-ig-footer{padding:7px 16px 0}" +
      // A footer's section followed by one without a header: the gap is
      // the footer's and the space after it.
      ".iso-ig-footer+.iso-ig-gap{height:28px;min-height:28px}" +
      ".iso-plain-gap{padding:0!important;height:0;min-height:0!important;overflow:hidden}" +
      // Sheet content spans the panel; its own stacks keep their alignment.
      ".iso-sheet-body>*{align-self:stretch}" +
      ".iso-principal button{color:inherit}" +
      // macOS sidebar rows and headers.
      // The page itself never scrolls or rubber-bands (a phone browser's
      // overscroll dragged the bars with the document); only our scroll
      // containers scroll, and they do not chain to the page at their ends.
      // A document-scrolled page is the exception: the page is what scrolls.
      // (boot.js puts `iso-document` on <html> while a phone-width page
      // scrolls as a document.)
      // The page scrolls down its length only: nothing pans it sideways,
      // not even to rubber-band (a phone browser pans a scrollable page on
      // both axes under a finger). Clipped rather than hidden, so the page
      // stays the scroll that sticky chrome sticks to; scrolls inside it
      // that run sideways are their own and keep their pan.
      "html.iso-document{height:100%;overflow-x:clip;overscroll-behavior-x:none;touch-action:pan-y pinch-zoom}" +
      "html.iso-document body{margin:0;min-height:100%;overflow-x:clip;overscroll-behavior-x:none;touch-action:pan-y pinch-zoom}" +
      // Everything around the document-scrolled screen's scroll takes its
      // content's height (at least the viewport's), so the page is as long
      // as the screen's content and sticky chrome in it travels the page.
      // (Stretched, too: a content-sized root is otherwise centered in the
      // page, and a short screen would sit in the middle of it.)
      "[data-iso-document] :has([data-document-scroll]){flex:1 0 auto!important;min-height:auto!important;height:auto!important;max-height:none!important;place-self:stretch!important}" +
      "html:not(.iso-document){overscroll-behavior:none;overflow:hidden;height:100%}" +
      "html:not(.iso-document) body{overscroll-behavior:none;overflow:hidden;position:fixed;inset:0;width:100%;height:100dvh;margin:0}" +
      "[data-edge-scroll],.iso-sheet-body,[data-iso-scroll]{overscroll-behavior:contain}" +
      ".iso-no-sep::after{display:none!important}" +
      ".iso-no-scrollbar::-webkit-scrollbar{display:none}" +
      // A symbol stands on a line of text as a capital of its size does: a
      // character without width, in its middle, gives it that line, before it
      // as its first and after it as its last.
      ".iso-symbol::before,.iso-symbol::after{content:\"\\200b\";width:0}" +
      // A horizontal scroll offers its content unlimited width, as
      // SwiftUI's does: its content keeps its own width (and starts at the
      // leading edge) instead of shrinking to the scroll's and centering
      // what overflows, half of it out of reach.
      "[data-iso-hscroll]>*{flex-shrink:0!important;min-width:max-content!important}" +
      // The Mac's push button (a Form's button at regular width): a
      // rounded fill, its label in the text colour.
      ".iso-mac-push{background:rgba(0,0,0,0.06);box-shadow:inset 0 0 0 0.5px rgba(0,0,0,0.18)}" +
      ".iso-mac-push,.iso-mac-push *{color:rgba(0,0,0,0.85)!important}" +
      inDark((page) => `${page} .iso-mac-push{background:rgba(255,255,255,0.13);box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.12)}` +
        `${page} .iso-mac-push,${page} .iso-mac-push *{color:rgba(255,255,255,0.88)!important}`) +
      // Disabled, its label dimmed as the Mac dims it.
      ".iso-mac-push[data-disabled],.iso-mac-push[data-disabled] *{color:rgba(0,0,0,0.25)!important}" +
      inDark((page) => `${page} .iso-mac-push[data-disabled],${page} .iso-mac-push[data-disabled] *{color:rgba(255,255,255,0.25)!important}`) +
      ".iso-mac-form-header,.iso-mac-form-header *{font-size:13px!important;line-height:16px!important;font-weight:600!important;color:inherit!important}" +
      ".iso-ios-form-header{padding-top:4px;padding-bottom:4px}" +
      ".iso-ios-form-header *{font-size:17px!important;line-height:22px!important;font-weight:600!important}" +
      ".iso-form-sep>*{background:var(--iso-ig-sep)!important}" +
      ".iso-ios-list-label{gap:17px!important}" +
      ".iso-ios-list-label>:first-child{width:24px;min-width:24px;justify-content:center;font-size:17px}" +
      ".iso-ios-list-label-tint>:first-child,.iso-ios-list-label-tint>:first-child *{color:var(--iso-tint)!important}" +
      ".iso-mac-form-footer *{font-size:12px!important;line-height:16px!important}" +
      // A grouped cell's fill, for a list outside a grouped container too
      // (the fallback used to be white, which flashed in dark mode).
      ":root{--iso-cell-bg:#fff;--iso-secondary:rgba(60,60,67,0.6);--iso-separator:rgba(60,60,67,0.29);--iso-ig-sep:rgba(60,60,67,0.12);--iso-mac-selection:#0064e1}" +
      "@media (min-width: 700px){:root{--iso-ig-sep:rgba(60,60,67,0.18)}}" +
      inDark((page) => `${page}{--iso-cell-bg:#1c1c1e;--iso-secondary:rgba(235,235,245,0.6);--iso-separator:rgba(84,84,88,0.65);--iso-ig-sep:rgba(84,84,88,0.6);--iso-mac-selection:#0058d0}`) +
      inDark((page) => `${page}{--iso-cell-bg:#2e2e30;--iso-ig-sep:rgba(255,255,255,0.1)}`, "(min-width: 700px)") +
      ".iso-plain-row{position:relative}" +
      ".iso-plain-row::after{content:'';position:absolute;left:calc(16px + var(--iso-indent,0px));right:0;bottom:0;height:1px;background:rgba(120,120,128,0.3)}" +
      ".iso-plain-row:last-child::after{display:none}" +
      // An iPhone's plain list stops its lines short of the trailing edge.
      "@media (max-width: 699px){.iso-plain-row::after{right:16px}}" +
      // The page is the app's ground: black or white, the safe areas too.
      "body{background:#fff;color-scheme:light dark}" +
      "@media (prefers-color-scheme: dark){body{background:#000}}" +
      // Two columns wide, the Mac's dark window grey rather than the
      // iPhone's black (MAC_DARK_PAGE).
      "@media (min-width: 700px) and (prefers-color-scheme: dark){body{background:#232325}}" +
      ".iso-sb-row{transition:background-color 0.1s}" +
      // A disclosure group's chevron: the Mac's stands before the row, in
      // its inset. Where a tap on the row chooses it, the chevron's own is
      // as tall as the row.
      ".iso-chevron{flex:none;position:relative}" +
      ".iso-chevron[data-tap]::before{content:'';position:absolute;inset:-13px -16px -13px -4px}" +
      ".iso-sb-row{position:relative}" +
      ".iso-sb-row .iso-chevron{position:absolute!important;left:calc(var(--iso-indent,0px) - 3px);top:0;bottom:0;padding:0!important;transform:scale(0.7)}" +
      ".iso-sb-row .iso-chevron[data-tap]::before{inset:0 -4px 0 -10px}" +
      ".iso-sb-row:hover:not(.iso-sb-selected){background:rgba(120,120,128,0.12)}" +
      ".iso-sb-selected,.iso-sb-selected *{color:#fff !important}" +
      ".iso-sb-selected svg{color:#fff !important}" +
      ".iso-sb-header{padding:14px 20px 4px;font-size:11px;font-weight:600;color:rgba(120,120,128,0.9)}" +
      // `.focusable()`: the Mac's ring around what is focused; with touch
      // alone, as on the iPhone, only once a keyboard moved the focus.
      "[data-iso-stop]{outline:none}[data-iso-stop=ring]{outline-offset:-1px}[data-iso-stop=ring]:focus-visible{outline:4px solid rgba(0,103,244,0.5)}" +
      "@media (hover:hover) and (pointer:fine){[data-iso-stop=ring]:focus{outline:4px solid rgba(0,103,244,0.5)}}" +
      // A heading and a link are drawn as their text is anywhere else.
      ".iso-heading{margin:0}.iso-link{display:block;color:inherit;text-decoration:none}" +
      // Thin, overlay-like scrollbars everywhere (the always-on dark
      // scrollbar looked like a control).
      "*{scrollbar-width:thin;scrollbar-color:rgba(120,120,128,0.45) transparent}";
    document.head.appendChild(style);
  }

  // `.accessibilityLabel/Hint/Value/Identifier/Hidden` → ARIA / test ids.
  function accessibility(n, props) {
    const p = n.params;
    if (!p) return props;
    if (p.a11yLabel !== undefined) props["aria-label"] = p.a11yLabel;
    if (p.a11yHint !== undefined) props["aria-description"] = p.a11yHint;
    if (p.a11yValue !== undefined) props["aria-valuetext"] = p.a11yValue;
    if (p.a11yId !== undefined) props["data-testid"] = p.a11yId;
    if (p.a11yHidden === "1") props["aria-hidden"] = "true";
    // `.isHeader`, `.accessibilityHeading`: a text is an <h1>…<h6> (textTag);
    // anything else says it is one. No level given is the second, a page's
    // title being its first.
    if (p.a11yHeading !== undefined && n.k !== "text") {
      props.role = "heading";
      props["aria-level"] = Number(p.a11yHeading) || 2;
    }
    // `.accessibilityElement(children:)`: one element read as a whole
    // (`.combine`: a group; `.ignore`: a leaf with its own label).
    if (p.a11yChildren === "combine" || p.a11yChildren === "contain") props.role = props.role || "group";
    if (p.a11yChildren === "ignore" && p.a11yLabel !== undefined) props.role = props.role || "img";
    // `.id(_:)`: what a ScrollViewProxy's scrollTo finds.
    if (p.vid !== undefined) props["data-vid"] = p.vid;
    // `.matchedGeometryEffect`: the element follows its key (see matchedRef).
    if (p.match !== undefined) {
      const key = p.match, props_ = p.matchProps;
      props.ref = (el) => matchedRef(key, el, props_);
    }
    return props;
  }

  /** The element of a text: a heading's, its size and weight its own style's. */
  function textTag(n, props) {
    const level = (n.params || {}).a11yHeading;
    if (level === undefined) return "span";
    props.className = ((props.className || "") + " iso-heading").trim();
    return `h${Number(level) || 2}`;
  }

  // `.focusable()`: an element the focus can be on, whose keys `.onKeyPress`
  // hears inside the browser's own key event, so that a press of a key may
  // start sound. What no handler takes is the browser's (Tab, scrolling).
  const focusWishes = new Map();  // where to report it -> whether the app wants it there
  function focusStop(p, props) {
    props["data-iso-stop"] = p.focusStop;
    props.tabIndex = 0;
    props.role = props.role || "group";
    // A press on it, not on a field, a button or another such view in it. A
    // tap's own press may keep the browser from moving the focus.
    const pressed = props.onMouseDown;
    props.onMouseDown = (e) => {
      if (pressed) pressed(e);
      if (e.button === 0 && e.target.closest(CONTROLS) === e.currentTarget) e.currentTarget.focus({ preventScroll: true });
    };
    if (p.keys) {
      const asked = (phase) => (e) => {
        if (e.target === e.currentTarget && !e.defaultPrevented && keyPress(p.keys, e, phase(e))) e.preventDefault();
      };
      props.onKeyDown = asked((e) => e.repeat ? "r" : "d");
      if (p.keyUp === "1") props.onKeyUp = asked(() => "u");
    }
    if (!p.focusId) return;
    focusWishes.set(p.focusId, p.focus === "1");
    props["data-iso-focus"] = p.focusId;
    props.onFocus = (e) => { if (e.target === e.currentTarget) sendEvent(p.focusId, "1"); };
    props.onBlur = (e) => {
      // (The window going away leaves the view focused in it.)
      if (e.target !== e.currentTarget || document.activeElement === e.currentTarget) return;
      const left = () => sendEvent(p.focusId, "0");
      // To another view: that one says so first, so that a state naming one
      // of several goes straight from the one to the other.
      if (e.relatedTarget) e.relatedTarget.addEventListener("focusin", left, { once: true });
      else left();
    };
  }
  /** After a commit: the focus where the app asked for it. */
  function moveFocus() {
    for (const [id, wanted] of focusWishes) {
      const element = findOwn(`[data-iso-focus="${CSS.escape(id)}"]`);
      if (!element) continue;
      // Only what the app now wants otherwise: a page drawn again before it
      // has heard of a press leaves the focus where the press put it.
      const before = element.__isoWanted || false;
      element.__isoWanted = wanted;
      if (before === wanted || (document.activeElement === element) === wanted) continue;
      if (wanted) element.focus(); else element.blur();
    }
    focusWishes.clear();
  }

  // The address of the `Link` whose press is being answered: what the app
  // asks to have opened then follows the link (boot.js's openURL).
  let following = null;

  // `.matchedGeometryEffect` by FLIP: each key's element and its last frame.
  // An element that mounts with a key another element had (the other gone,
  // or going, in the same change) starts at that element's frame and moves
  // to its own; "matchProps" 1 moves without resizing, 2 resizes in place.
  const matchedElements = new Map();
  const matchedFrames = new Map();
  function matchedRef(key, el, properties) {
    if (!el) {
      const current = matchedElements.get(key);
      if (current && current.isConnected) matchedFrames.set(key, current.getBoundingClientRect());
      return;
    }
    const previous = matchedElements.get(key);
    const from = previous && previous !== el
      ? (previous.isConnected ? previous.getBoundingClientRect() : matchedFrames.get(key))
      : null;
    matchedElements.set(key, el);
    if (from && !el.__isoMatched) {
      const to = el.getBoundingClientRect();
      const moves = properties !== "2", resizes = properties !== "1";
      const dx = moves ? from.left - to.left : 0, dy = moves ? from.top - to.top : 0;
      const sx = resizes && to.width ? from.width / to.width : 1, sy = resizes && to.height ? from.height / to.height : 1;
      if (dx || dy || sx !== 1 || sy !== 1) {
        el.style.transformOrigin = "top left";
        el.style.transition = "none";
        el.style.transform = `translate(${dx}px, ${dy}px) scale(${sx}, ${sy})`;
        el.getBoundingClientRect();
        requestAnimationFrame(() => {
          el.style.transition = "transform 0.35s ease-in-out";
          el.style.transform = "";
          el.addEventListener("transitionend", () => { el.style.transition = ""; el.style.transformOrigin = ""; }, { once: true });
        });
      }
    }
    el.__isoMatched = true;
    requestAnimationFrame(() => { if (el.isConnected) matchedFrames.set(key, el.getBoundingClientRect()); });
  }

  // Node kinds that take input on their own, without a tap/drag/edit field.
  const LAYER_INPUT_KINDS = new Set([
    "scroll", "webview", "video", "toggle", "textField", "slider", "search", "picker", "menu", "map", "metal",
    "datepicker", "codeeditor", "tabbar", "navbar", "presentation", "hostView", "surface",
  ]);

  // What SwiftUI hit-tests: content (text, images, shapes, controls, a
  // filled background) and anything with a gesture or an input of its own;
  // not a stack's, a spacer's or a frame's empty space. Upper ZStack layers
  // pass the pointer through the rest (`.iso-pass`).
  const HIT_KINDS = new Set(["text", "image", "shape", "gradient", "divider", "progress"]);
  function hittable(n) {
    if (n.tap || n.drag || n.edit || n.params?.focusStop) return true;
    if (HIT_KINDS.has(n.k) || LAYER_INPUT_KINDS.has(n.k)) return true;
    if (n.gradient) return true;
    if (n.bg) return !(Array.isArray(n.bg) && n.bg.length === 4 && n.bg[3] === 0);
    return false;
  }

  let keyPressed = null; // the button last pressed, where that was with a key
  function interactive(n, props) {
    accessibility(n, props);
    const params = n.params || {};
    if (params.tint) {
      // `.tint`: buttons/links in the subtree read the accent from this var.
      props.style = { ...(props.style || {}), "--iso-tint": params.tint, accentColor: params.tint };
    }
    if (params.clip === "1") props.style = { ...(props.style || {}), overflow: "hidden" };
    // `.zIndex`, `.allowsHitTesting(false)`, `.blur`, `.help`, `.onHover`,
    // `.keyboardShortcut` (found by the key handler below).
    if (params.z) props.style = { ...(props.style || {}), zIndex: Number(params.z), position: (props.style || {}).position || "relative" };
    if (params.nohit === "1") {
      props.style = { ...(props.style || {}), ...NO_HITS };
    } else if (hittable(n)) {
      props["data-hit"] = "";
    }
    if (params.blur) props.style = { ...(props.style || {}), filter: `blur(${Number(params.blur)}px) ${(props.style || {}).filter || ""}`.trim() };
    if (params.help) props.title = params.help;
    if (params.hover) {
      const id = params.hover;
      props.onMouseEnter = () => sendEvent(id, "1");
      props.onMouseLeave = () => sendEvent(id, "0");
    }
    if (params.shortcut) props["data-shortcut"] = params.shortcut;
    if (params.focusStop) focusStop(params, props);
    // A Form's parts in the platform's metrics. Two columns wide, the Mac's
    // grouped form: a 13pt semibold header in the label colour, a 12pt
    // footer. One column wide, iOS 26's: 52pt rows, 26pt corners, a 17pt
    // semibold header, separators inset from both edges.
    if (params.form) {
      const desk = isDesktop();
      const role = params.form;
      if (desk && (role === "header" || role === "footer")) {
        props.className = ((props.className || "") + " iso-mac-form-" + role).trim();
      } else if (!desk && role === "header") {
        props.className = ((props.className || "") + " iso-ios-form-header").trim();
      } else if (!desk && role === "row") {
        props.style = { ...(props.style || {}), minHeight: 52, paddingTop: 13, paddingBottom: 13 };
      } else if (!desk && role === "card") {
        props.style = { ...(props.style || {}), borderRadius: 26 };
      }
      if (role === "separator") props.className = ((props.className || "") + " iso-form-sep").trim();
    }
    // A Label in an iPhone's inset-grouped row: its icon in a column of its
    // own and the title on the row's text line, the icon in the accent
    // colour.
    if (params.label === "1" && inListCell && !isDesktop() && (currentListStyle === "insetGrouped" || currentListStyle === "plain")) {
      // (Only an icon whose colour is left to its container: a style set
      // around the label, a destructive button's red, keep theirs.)
      const icon = (n.ch || [])[0];
      const plain = !!icon && ((icon.params || {}).autoColor === "1");
      props.className = ((props.className || "") + " iso-ios-list-label" + (plain ? " iso-ios-list-label-tint" : "")).trim();
    }
    // `.textSelection`: said outright, so a container that turns selection
    // off (a context menu's long press) doesn't turn it off here, and an
    // inner one overrides an outer one. (Safari still wants the prefix.)
    if (params.select) {
      const value = params.select === "1" ? "text" : "none";
      props.style = { ...(props.style || {}), userSelect: value, WebkitUserSelect: value };
    }
    if (params.fixed) {
      // `.fixedSize`: the box takes its content's ideal size on the fixed
      // axes, whatever room the parent offers, and never shrinks.
      const fixed = { flexShrink: 0 };
      if (params.fixed.includes("h")) { fixed.width = "max-content"; fixed.maxWidth = "none"; }
      if (params.fixed.includes("v")) { fixed.height = "max-content"; fixed.maxHeight = "none"; }
      props.style = { ...(props.style || {}), ...fixed };
    }
    if (params.aspect) props.style = { ...(props.style || {}), aspectRatio: String(params.aspect) };
    if (params.interp === "none") props.style = { ...(props.style || {}), imageRendering: "pixelated" };
    if (params.posX !== undefined && params.posY !== undefined) {
      // `.position`: the child's center at (x, y) in the parent (the parent
      // is positioned; see the container rule in render()).
      props.style = {
        ...(props.style || {}), position: "absolute", left: Number(params.posX), top: Number(params.posY),
        transform: ((props.style || {}).transform ? (props.style || {}).transform + " " : "") + "translate(-50%, -50%)",
        width: "auto", height: "auto", flex: "none",
      };
    }
    const magnify = (n.params || {}).magnify;
    if (n.drag || magnify) {
      // A guest `.gesture`: pointer capture; the drag reports the pointers'
      // travel ("changed:x,y" / "ended:x,y") and a pinch the spread of two
      // fingers since it began ("changed:m" / "ended:m"). A trackpad pinch
      // arrives as ctrl+wheel, and ends once it pauses.
      if (magnify) props.style = { ...(props.style || {}), touchAction: "none" };
      // A mouse's drag moves the view, as SwiftUI's does: it doesn't select
      // the text under it (a selection, pressed again, was dragged away by
      // the browser instead: the next drag never reached the view). An inner
      // `.textSelection(.enabled)` still says otherwise.
      props.style = { ...(props.style || {}), WebkitUserSelect: "none", userSelect: "none" };
      const state = (el) => (el.__isoGesture ||= { points: new Map(), start: null, spread: null, zoom: 1, moved: { x: 0, y: 0 } });
      const centroid = (points) => {
        let x = 0, y = 0;
        for (const p of points.values()) { x += p.x; y += p.y; }
        return { x: x / points.size, y: y / points.size };
      };
      const spread = (points) => {
        const [a, b] = [...points.values()];
        return Math.hypot(a.x - b.x, a.y - b.y);
      };
      // A drag begins once the pointer has moved `minimumDistance` (SwiftUI's
      // rule, default 10): before that the press is still a tap for the views
      // inside, so the pointer is captured only when the drag (or a pinch)
      // begins — capturing at once would hand the click to this element and
      // the inner `.onTapGesture` would never see it.
      // With no distance to move first the press begins it, captured at once
      // unless it is on something inside that takes a press of its own.
      const dragMin = Number((n.params || {}).dragMin ?? 10);
      // Asked for ("dragAt"), where the drag began follows its travel: in
      // the view as it then stood, or in the window ("dragSpace").
      const from = (st) => (n.params || {}).dragAt ? `,${st.at.x},${st.at.y}` : "";
      const capture = (el, st) => {
        st.captured = true;
        for (const id of st.points.keys()) { try { el.setPointerCapture(id); } catch (_) {} }
      };
      props.onPointerDown = (e) => {
        const st = state(e.currentTarget);
        st.points.set(e.pointerId, { x: e.clientX, y: e.clientY });
        const first = !st.down;
        if (first) {
          st.down = { x: e.clientX, y: e.clientY };
          st.at = placeIn(e.currentTarget, e, (n.params || {}).dragSpace === "global");
        }
        const c = centroid(st.points);
        // A finger joining or leaving restarts the reference points, so the
        // translation carries on from where it was.
        st.start = { x: c.x - st.moved.x, y: c.y - st.moved.y };
        if (st.points.size === 2) st.spread = { base: spread(st.points), zoom: st.zoom };
        if (first && n.drag && dragMin <= 0 && (e.pointerType !== "mouse" || !e.button)) {
          st.engaged = true;
          const inner = e.target.closest?.("[data-tap],a,button,input,textarea,select");
          if (!inner || inner === e.currentTarget || !e.currentTarget.contains(inner)) capture(e.currentTarget, st);
          sendEvent(n.drag, `changed:0,0${from(st)}`);
        }
      };
      props.onPointerMove = (e) => {
        const st = e.currentTarget.__isoGesture;
        if (!st || !st.points.has(e.pointerId)) return;
        st.points.set(e.pointerId, { x: e.clientX, y: e.clientY });
        if (!st.engaged) {
          const far = st.down && Math.hypot(e.clientX - st.down.x, e.clientY - st.down.y) >= dragMin;
          if (!far && st.points.size < 2) return;
          st.engaged = true;
          capture(e.currentTarget, st);
        } else if (!st.captured && Math.hypot(e.clientX - st.down.x, e.clientY - st.down.y) >= 3) {
          capture(e.currentTarget, st);
        }
        const c = centroid(st.points);
        st.moved = { x: c.x - st.start.x, y: c.y - st.start.y };
        if (n.drag) sendEvent(n.drag, `changed:${st.moved.x},${st.moved.y}${from(st)}`);
        if (magnify && st.points.size === 2 && st.spread && st.spread.base > 0) {
          st.zoom = st.spread.zoom * spread(st.points) / st.spread.base;
          sendEvent(magnify, `changed:${st.zoom}`);
        }
      };
      const end = (e) => {
        const st = e.currentTarget.__isoGesture;
        if (!st || !st.points.has(e.pointerId)) return;
        st.points.delete(e.pointerId);
        if (st.points.size > 0) {
          const c = centroid(st.points);
          st.start = { x: c.x - st.moved.x, y: c.y - st.moved.y };
          st.spread = null;
          return;
        }
        // A press that never moved far enough was a tap, not a drag. One the
        // browser takes over (a finger that scrolls the page) didn't end:
        // `onEnded` isn't called for it, as in SwiftUI.
        if (st.engaged) {
          const cancelled = e.type === "pointercancel";
          if (n.drag) sendEvent(n.drag, cancelled ? "cancelled" : `ended:${st.moved.x},${st.moved.y}${from(st)}`);
          if (magnify) sendEvent(magnify, cancelled ? "cancelled" : `ended:${st.zoom}`);
        }
        e.currentTarget.__isoGesture = null;
      };
      props.onPointerUp = end;
      props.onPointerCancel = end;
      if (magnify) {
        props.onWheel = (e) => {
          if (!e.ctrlKey) return;
          e.preventDefault();
          const el = e.currentTarget;
          const st = state(el);
          st.zoom *= Math.exp(-e.deltaY / 100);
          sendEvent(magnify, `changed:${st.zoom}`);
          clearTimeout(st.wheelEnd);
          st.wheelEnd = setTimeout(() => { sendEvent(magnify, `ended:${st.zoom}`); el.__isoGesture = null; }, 150);
        };
      }
    }
    // A long press (`LongPressGesture`, `onLongPressGesture`): "press:1" as
    // the pointer goes down, "fire" once it has been held `lpMin` seconds
    // without moving `lpDist` away, "press:0" when it lifts or strays. The
    // view's other pointer handlers (a drag's) still run.
    const longPress = (n.params || {}).longPress;
    if (longPress) {
      const minMs = Number((n.params || {}).lpMin ?? 0.5) * 1000;
      const maxDistance = Number((n.params || {}).lpDist ?? 10);
      const chain = (name, handler) => {
        const before = props[name];
        props[name] = (e) => { handler(e); if (before) before(e); };
      };
      const finish = (el) => {
        const st = el.__isoLongPress;
        if (!st) return;
        clearTimeout(st.timer);
        el.__isoLongPress = null;
        sendEvent(longPress, "press:0");
      };
      chain("onPointerDown", (e) => {
        const el = e.currentTarget;
        if (el.__isoLongPress) return;
        sendEvent(longPress, "press:1");
        el.__isoLongPress = { x: e.clientX, y: e.clientY, timer: setTimeout(() => sendEvent(longPress, "fire"), minMs) };
      });
      chain("onPointerMove", (e) => {
        const st = e.currentTarget.__isoLongPress;
        if (st && Math.hypot(e.clientX - st.x, e.clientY - st.y) > maxDistance) finish(e.currentTarget);
      });
      chain("onPointerUp", (e) => finish(e.currentTarget));
      chain("onPointerCancel", (e) => finish(e.currentTarget));
      chain("onPointerLeave", (e) => finish(e.currentTarget));
      // The system's own long-press menu would take the press over.
      props.onContextMenu = (e) => e.preventDefault();
      props.style = { ...(props.style || {}), WebkitTouchCallout: "none", userSelect: "none" };
    }
    // `.dropDestination`: files dragged over and dropped on the view.
    const drop = (n.params || {}).drop;
    if (drop) {
      const carriesFiles = (e) => Array.from((e.dataTransfer && e.dataTransfer.types) || []).includes("Files");
      props.onDragOver = (e) => { if (carriesFiles(e)) { e.preventDefault(); e.dataTransfer.dropEffect = "copy"; } };
      props.onDragEnter = (e) => { if (carriesFiles(e)) sendEvent(drop, "over:1"); };
      props.onDragLeave = (e) => { if (!e.currentTarget.contains(e.relatedTarget)) sendEvent(drop, "over:0"); };
      props.onDrop = async (e) => {
        if (!carriesFiles(e)) return;
        e.preventDefault();
        sendEvent(drop, "over:0");
        const paths = await storeFiles(e.dataTransfer.files);
        if (paths.length) sendEvent(drop, paths.join("\n"));
      };
    }
    if (n.tap && (n.params || {}).tapCount === "2") {
      // `onTapGesture(count: 2)`: a double tap.
      props["data-tap"] = n.tap;
      props.onDoubleClick = (e) => sendEvent(n.tap, tapPlace(n, e));
    } else if (n.tap) {
      props["data-tap"] = n.tap; // exposed for headless smoke tests
      props.onClick = (e) => {
        if (n.params?.disabled === "1") return; // The tap belongs to an enabled ancestor.
        e.stopPropagation();
        keyPressed = e.detail ? null : n.tap;
        sendEvent(n.tap, tapPlace(n, e));
      };
      // A `Link` is an <a>: its press asks the app, as any button's does; a
      // press the browser has a meaning of its own for (a new tab, a
      // window, a download) is the browser's.
      const link = (n.params || {}).disabled === "1" ? null : linkAddress((n.params || {}).href, guest);
      if (link) {
        props.href = link;
        if (!onThisSite(link)) { props.target = "_blank"; props.rel = "noopener"; }
        props.className = ((props.className || "") + " iso-link").trim();
        props.onClick = (e) => {
          e.stopPropagation();
          if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
          e.preventDefault();
          following = n.params.href;
          try { sendEvent(n.tap, ""); } finally { following = null; }
        };
      }
      // A tap leaves a text field focused, as SwiftUI's buttons do on iOS
      // and the Mac (a composer's send button, a completion picked above
      // it, which then puts the caret after what it inserted): the press
      // doesn't move the browser's focus to the page.
      props.onMouseDown = (e) => {
        const focused = document.activeElement;
        if (focused && (focused.tagName === "TEXTAREA" || focused.tagName === "INPUT")) e.preventDefault();
      };
      // Web-idiomatic press feedback on tappable regions.
      props.className = ((props.className || "") + " iso-tap").trim();
      const held = n.ch && n.ch.length === 1 && !n.padding ? n.ch[0] : null;
      if (held && held.radius && held.params && held.params.clip === "1") props.className += " iso-holds-clip";
      // A button (one that shows its press, or whose style does), not a view
      // with a tap gesture: Tab reaches it, Enter and Space press it, and a
      // screen reader hears what it is. A pointer's press doesn't focus it, as
      // in SwiftUI; the keyboard's focus stays where it was.
      const press = n.params || {};
      if (!link && (n.feedback || press.button !== undefined || press.pressable === "1")) {
        props.role = props.role || "button";
        // A Toggle in the button style: a button that says whether it is in.
        if (press.buttonToggle !== undefined) props["aria-pressed"] = press.buttonToggle === "1" ? "true" : "false";
        if (press.role === "cancel") props["data-iso-cancel"] = "";
        if (press.press) props.className += " iso-own-press";
        if (press.disabled === "1") props["aria-disabled"] = "true";
        else {
          if (press.press) {
            const before = props.onPointerDown;
            props.onPointerDown = (e) => { holdPress(e, press.press); if (before) before(e); };
          }
          props.tabIndex = 0;
          props.onKeyDown = (e) => {
            if ((e.key !== "Enter" && e.key !== " ") || e.target !== e.currentTarget || e.defaultPrevented) return;
            if (e.metaKey || e.ctrlKey || e.altKey) return;
            e.preventDefault();
            if (e.repeat) return;
            if (press.press) holdKey(e, press.press);
            e.currentTarget.click();
          };
          props.onMouseDown = (e) => {
            const inner = e.target.closest?.(CONTROLS);
            if (!inner || inner === e.currentTarget || !e.currentTarget.contains(inner)) e.preventDefault();
          };
        }
      }
      // A row's button of the automatic style, two columns wide: the Mac's
      // push button (a Form's on the Mac), not the iPhone's tinted words.
      const pp = n.params || {};
      if (pp.disabled === "1") { props["data-disabled"] = "1"; props.style = { ...(props.style || {}), cursor: "default" }; }
      if (inListCell && pp.button === "automatic" && pp.role !== "destructive" && isDesktop()) {
        props.className += " iso-mac-push";
        Object.assign(props.style, {
          padding: "3px 12px", borderRadius: 6, alignSelf: n.expandW ? props.style.alignSelf : "flex-start",
          fontSize: 13, lineHeight: "18px",
        });
      }
      // List rows keep their list's corners (an inset group rounds only its
      // first and last row); other tappables get a soft press shape.
      if ((n.params || {}).cell != null) props.className += " iso-tap-row";
      else if (props.style.borderRadius == null) props.style.borderRadius = 8;
    }
    return props;
  }

  // A button whose style shows its press (param "press"): "1" while the
  // pointer that went down on it is on it, "0" off it, let go or taken by a
  // scroll. The release may be anywhere on the page.
  function holdPress(e, id) {
    if (e.button > 0 || e.isPrimary === false) return;
    const button = e.currentTarget, pointer = e.pointerId;
    let held = false;
    const hold = (now) => { if (now !== held) sendEvent(id, (held = now) ? "1" : "0"); };
    const move = (m) => {
      if (m.pointerId !== pointer) return;
      const r = button.getBoundingClientRect();
      hold(m.clientX >= r.left && m.clientX <= r.right && m.clientY >= r.top && m.clientY <= r.bottom);
    };
    const end = (m) => {
      if (m.pointerId !== pointer) return;
      window.removeEventListener("pointermove", move);
      for (const type of ["pointerup", "pointercancel"]) window.removeEventListener(type, end);
      hold(false);
    };
    window.addEventListener("pointermove", move);
    for (const type of ["pointerup", "pointercancel"]) window.addEventListener(type, end);
    hold(true);
  }

  // The same with a key: held until it comes up, wherever the focus is by
  // then, or the focus leaves the button.
  function holdKey(e, id) {
    const button = e.currentTarget, key = e.key;
    const end = (k) => {
      if (k.type === "keyup" && k.key !== key) return;
      window.removeEventListener("keyup", end);
      button.removeEventListener("blur", end);
      sendEvent(id, "0");
    };
    window.addEventListener("keyup", end);
    button.addEventListener("blur", end);
    sendEvent(id, "1");
  }

  // The browser's slider, saying when an edit of it begins and ends: a press
  // until its release, a run of keys until the key comes up, and any other
  // change (a screen reader's) on its own. Only a guest that asks is told
  // (param "editing"): another reads "begin" as a value.
  //
  // A finger's is read here, not by the browser, whose slider jumps to where
  // it lands even when it goes on to scroll the page (and does both when it
  // moves askew). As on the iPhone, one put down on the thumb or just beside
  // it moves the thumb from where it was, and never the page; anywhere else
  // on the track it is the page's.
  // How far beside it, in points (measured in iOS 27.2's simulator).
  const BESIDE_THUMB = 16;
  function SliderInput({ n, length, props }) {
    const node = R.useRef(n), edit = R.useRef(null), keyDown = R.useRef(false);
    const input = R.useRef(null), touch = R.useRef(null), steps = R.useRef(0);
    node.current = n;
    steps.current = Number((n.params || {}).steps) || 0;
    const send = (value) => { if (node.current.edit) sendEvent(node.current.edit, value); };
    const begin = (by) => {
      if (edit.current || (node.current.params || {}).editing !== "1") return;
      edit.current = { by };
      send("begin");
    };
    const end = (by) => {
      const { current } = edit;
      if (!current || (by && current.by !== by)) return;
      edit.current = null;
      if (current.stop) current.stop();
      send("end");
    };
    R.useEffect(() => {
      const el = input.current;
      const track = () => {
        const box = el.getBoundingClientRect();
        const thumb = parseFloat(getComputedStyle(el).getPropertyValue("--thumb-w")) || 0;
        return { box, thumb: thumb * (box.width / el.offsetWidth || 1) };
      };
      const start = (e) => {
        const at = Math.min(1, Math.max(0, Number(node.current.v) || 0));
        // A second finger leaves the first one's drag as it is.
        if (!node.current.edit || touch.current?.id != null) return;
        const { identifier: id, clientX: x } = e.changedTouches[0];
        const { box, thumb } = track();
        const grabbed = Math.abs(x - (box.left + thumb / 2 + (box.width - thumb) * at)) <= thumb / 2 + BESIDE_THUMB;
        touch.current = { id, x, at, sent: at, grabbed };
        end();
      };
      const move = (e) => {
        const { current } = touch, finger = current && [...e.changedTouches].find((t) => t.identifier === current.id);
        if (!finger || !current.grabbed) return;
        // The page's scroll, which hasn't begun, doesn't.
        if (e.cancelable) e.preventDefault();
        begin("press");
        const { box, thumb } = track();
        let to = Math.min(1, Math.max(0, current.at + (finger.clientX - current.x) / Math.max(1, box.width - thumb)));
        if (steps.current) to = Math.min(Math.round(to * steps.current), Math.floor(steps.current + 1e-6)) / steps.current;
        if (to === current.sent) return;
        current.sent = to;
        send(String(to));
      };
      const stop = (e) => {
        const { current } = touch;
        if (!current || ![...e.changedTouches].some((t) => t.identifier === current.id)) return;
        end("press");
        // The browser's own slider says it changed just after.
        current.id = null;
        setTimeout(() => { if (touch.current === current) touch.current = null; }, 0);
      };
      el.addEventListener("touchstart", start, { passive: true });
      el.addEventListener("touchmove", move, { passive: false });
      for (const type of ["touchend", "touchcancel"]) el.addEventListener(type, stop);
      return () => { if (edit.current && edit.current.stop) edit.current.stop(); };
    }, []);
    const also = (name, handler) => {
      const before = props[name];
      return (e) => { handler(e); if (before) before(e); };
    };
    return h("input", {
      ...props,
      ref: input,
      onPointerDown: also("onPointerDown", (e) => {
        if (!n.edit || e.button > 0 || e.pointerType === "touch") return;
        end();
        begin("press");
        if (!edit.current) return;
        // The release may be anywhere on the page.
        const ends = ["pointerup", "pointercancel"];
        const release = () => end("press");
        for (const type of ends) window.addEventListener(type, release);
        edit.current.stop = () => { for (const type of ends) window.removeEventListener(type, release); };
      }),
      onKeyDown: also("onKeyDown", () => { keyDown.current = true; }),
      onKeyUp: also("onKeyUp", () => { keyDown.current = false; end("key"); }),
      onBlur: also("onBlur", () => { keyDown.current = false; end(); }),
      onChange: (e) => {
        if (touch.current) return;
        const alone = !edit.current && !keyDown.current;
        begin(keyDown.current ? "key" : "change");
        send(String(Number(e.target.value) / length));
        if (alone) end("change");
      },
    });
  }

  // A browser's own date or time field. A date typed is half of one at first
  // ("0002" of "2027") or none, so it stays the field's while it is typed: sent
  // at once within the range, and past it only as the field is left, for the
  // core to bring back; a year left unfinished is dropped. (Written into it, the core's value would end the typing.)
  function DateField({ own, type, value, min, max, send }) {
    const [text, setText] = R.useState(value);
    const taken = R.useRef(value);
    const sent = R.useRef([]);
    R.useLayoutEffect(() => {
      if (value === taken.current) return;
      taken.current = value;
      const echo = sent.current.indexOf(value);
      sent.current.splice(0, echo < 0 ? sent.current.length : echo + 1);
      if (echo < 0) setText(value);
    }, [value]);
    const unfinished = (typed) => !typed || (type === "date" && typed < "1000");
    const outside = (typed) => (min && typed < min) || (max && typed > max);
    return h("input", {
      ...own, type, value: text, ...(min ? { min } : {}), ...(max ? { max } : {}),
      onChange: (e) => {
        const typed = e.target.value;
        setText(typed);
        if (unfinished(typed) || outside(typed)) return;
        sent.current.push(typed);
        send(typed);
      },
      onBlur: (e) => {
        const typed = e.target.value;
        // What it shows is the app's again, whatever became of what was sent.
        sent.current = [];
        setText(value);
        if (!unfinished(typed) && outside(typed)) send(typed);
      },
    });
  }

  // A text input holding local state between keystroke echoes so re-renders
  // from Swift don't reset the caret — but a PROGRAMMATIC guest change (a new
  // serialized value that is neither the current text nor an in-flight edit
  // echoing back, e.g. a chat composer clearing its draft on send) applies
  // immediately, focused or not. The vertical-axis form
  // (`TextField(_:text:axis: .vertical)`, params.axis "v") renders a textarea
  // that grows with its content between minLines and maxLines
  // (`.lineLimit(1...6)`), then scrolls internally.
  function TextInput({ n }) {
    const [value, setValue] = R.useState(n.v || "");
    const pending = R.useRef([]);
    const lastSerialized = R.useRef(n.v || "");
    const areaRef = R.useRef(null);
    // The text itself, which the control may not hold (field_text.js), as of
    // the last key: the state is a render behind.
    const held = R.useRef("");
    held.current = value;
    const newline = R.useRef("");
    // (With the frame that brings it: what is typed as the frame shows is an
    // edit of this text, not of the one before.)
    R.useLayoutEffect(() => {
      const v = n.v || "";
      if (v === lastSerialized.current) return;
      lastSerialized.current = v;
      setValue((current) => {
        if (v === current) {
          pending.current = [];
          return current;
        }
        const echo = pending.current.indexOf(v);
        if (echo >= 0) {
          // An older keystroke echoing back; the local text is newer.
          pending.current.splice(0, echo + 1);
          return current;
        }
        pending.current = [];
        return v;
      });
    }, [n.v]);
    const p = n.params || {};
    // `.accessibilityLabel` and the rest: its name is the label's, not the
    // placeholder's. (A matched field's ref stays the field's own.)
    const { ref: _, ...named } = accessibility(n, {});
    const multiline = p.axis === "v";
    // `TextEditor`: fills its container and scrolls inside — no line cap.
    const editor = p.editor === "1";
    const textarea = multiline || editor;
    const lineHeight = (textSize(n) || 15) * 1.35;
    const fit = () => {
      const el = areaRef.current;
      if (!el || editor) return;
      el.style.height = "auto";
      const max = Number(p.maxLines || 5) * lineHeight + (p.fieldStyle === "plain" ? 0 : 14);
      el.style.height = `${Math.min(el.scrollHeight, max)}px`;
      el.style.overflowY = el.scrollHeight > max ? "auto" : "hidden";
    };
    R.useLayoutEffect(() => { if (multiline) fit(); });
    // `.textFieldStyle(.plain)`: the text alone — no bezel, no background —
    // for a field that sits inside its own bubble.
    // The default (`.automatic`) draws no bezel, like SwiftUI's plain field on
    // iOS — apps compose their own bubble — so only `.roundedBorder` gets one.
    const plain = p.fieldStyle !== "roundedBorder";
    const style = {
      ...(n.baseStyle || {}),
      fontSize: textSize(n) || 15,
      padding: plain ? 0 : "7px 10px",
      border: plain ? "none" : "1px solid rgba(120,120,128,0.35)",
      borderRadius: plain ? 0 : 8,
      ...(p.tint ? { "--iso-tint": p.tint } : {}),
      background: plain ? "transparent" : "rgba(120,120,128,0.08)",
      color: "inherit",
      minWidth: 0,
      alignSelf: "stretch",
      // Form controls don't inherit the page font (Safari falls back to
      // the UA's serif); pin the system stack like every text node.
      fontFamily: p.mono === "1" ? MONO_FONT : SYSTEM_FONT,
    };
    // `.keyboardType` → inputmode (`.numbersAndPunctuation` none: iOS's types
    // letters too, which a numeric one can't); `.textInputAutocapitalization`
    // and `.autocorrectionDisabled` → their HTML attributes.
    const keyboardHints = {
      numberPad: { inputMode: "numeric" }, decimalPad: { inputMode: "decimal" },
      phonePad: { inputMode: "tel" }, emailAddress: { inputMode: "email" },
      URL: { inputMode: "url" }, webSearch: { inputMode: "search" },
      asciiCapableNumberPad: { inputMode: "numeric" },
    }[p.keyboard] || {};
    const autocap = p.autocap ? { autoCapitalize: p.autocap === "never" ? "off" : p.autocap } : {};
    const autocorrect = p.autocorrect === "0" ? { autoCorrect: "off", spellCheck: false } : {};
    // `.focused($state)`: the guest's wish drives focus; focus changes go back.
    const focusRef = R.useRef(null);
    R.useEffect(() => {
      const el = focusRef.current || areaRef.current;  // textarea keeps its own ref
      if (!el || !p.focusId) return;
      const want = p.focus === "1";
      if (want && document.activeElement !== el) el.focus();
      else if (!want && document.activeElement === el) el.blur();
    }, [p.focus, p.focusId]);
    const focusHandlers = p.focusId ? {
      onFocus: () => { if (p.focus !== "1") sendEvent(p.focusId, "1"); },
      onBlur: () => { if (p.focus === "1") sendEvent(p.focusId, "0"); },
    } : {};
    const keyUp = p.keys && p.keyUp === "1"
      ? { onKeyUp: (e) => { if (keyPress(p.keys, e, "u")) e.preventDefault(); } }
      : {};
    // `TextField(_:text:selection:)`: the field's selection goes to the
    // guest (params.selId, "start,end" in UTF-16 units, as the DOM counts
    // them), and one the app set (params.sel, "start,end,request") is shown
    // once per request, when the field holds the guest's text of the frame
    // that asked: React puts a new value in after layout effects (which
    // moves the caret to the end), so the request waits for it. Once the
    // guest's text has moved on (the person typed), the request is dropped.
    const reportedSelection = R.useRef("");
    const shownRequest = R.useRef(0);
    const waiting = R.useRef(null);
    const selectionIn = (el) => [el.selectionStart, el.selectionEnd]
      .map((offset) => textOffset(held.current, textarea, offset)).join(",");
    const reportSelection = (el) => {
      if (!p.selId || !el) return;
      const selection = selectionIn(el);
      if (selection === reportedSelection.current) return;
      reportedSelection.current = selection;
      sendEvent(p.selId, selection);
    };
    R.useLayoutEffect(() => {
      if (p.sel) {
        const [start, end, request] = p.sel.split(",").map(Number);
        if (request > shownRequest.current && (!waiting.current || waiting.current.request !== request)) {
          waiting.current = { start, end, request, text: n.v || "" };
        }
      }
      const wanted = waiting.current;
      const el = focusRef.current || areaRef.current;
      if (!wanted || !el) return;
      if ((n.v || "") !== wanted.text) {
        waiting.current = null;
        shownRequest.current = wanted.request;
        return;
      }
      if (held.current !== wanted.text || el.value !== shownText(wanted.text, textarea)) return;
      waiting.current = null;
      shownRequest.current = wanted.request;
      el.setSelectionRange(shownOffset(wanted.text, textarea, wanted.start), shownOffset(wanted.text, textarea, wanted.end));
      reportedSelection.current = selectionIn(el);
    });
    const selectionHandlers = p.selId ? { onSelect: (e) => reportSelection(e.target) } : {};
    const shared = {
      ...named, className: "iso-field", ...keyboardHints, ...autocap, ...autocorrect, ...focusHandlers, ...keyUp, ...selectionHandlers,
      ref: focusRef,
      value: shownText(value, textarea),
      placeholder: n.placeholder,
      disabled: p.disabled === "1",
      onChange: (e) => {
        newline.current = lineBreak(held.current) || newline.current;
        const next = editedText(held.current, textarea, e.target.value, newline.current);
        held.current = next;
        setValue(next);
        pending.current.push(next);
        if (n.edit) sendEvent(n.edit, next);
        // The caret typing moved, after the text it is in.
        reportSelection(e.target);
      },
      // `.onSubmit`: Enter submits (no newline); Shift/Alt+Enter inserts a
      // newline in a multi-line field (the Messages composer shape).
      onKeyDown: (e) => {
        // `.onKeyPress`: the app sees the key first; one it takes is not typed.
        if (p.keys && keyPress(p.keys, e, e.repeat ? "r" : "d")) {
          e.preventDefault();
          return;
        }
        if (e.key !== "Enter" || e.isComposing) return;
        if (multiline && (e.shiftKey || e.altKey)) return;
        if (p.submit) {
          e.preventDefault();
          sendEvent(p.submit, "");
        } else if (multiline && !e.shiftKey && !e.altKey) {
          // No submit handler: Enter keeps its newline.
        }
      },
    };
    if (editor) {
      return h("textarea", {
        ...shared,
        ref: areaRef,
        spellCheck: false,
        autoCapitalize: "off",
        autoCorrect: "off",
        style: {
          ...style,
          lineHeight: `${lineHeight}px`,
          resize: "none",
          flex: "1 1 0",
          minHeight: 0,
          height: "100%",
          boxSizing: "border-box",
          overflow: "auto",
          whiteSpace: "pre",
          tabSize: 4,
        },
      });
    }
    if (multiline) {
      return h("textarea", {
        ...shared,
        ref: areaRef,
        rows: Number(p.minLines || 1),
        style: {
          ...style,
          lineHeight: `${lineHeight}px`,
          resize: "none",
        },
      });
    }
    // A `SecureField`: the browser's password input (masked, offered to
  // its password manager).
  if (p.secure === "1") return h("input", { ...shared, type: "password", autoComplete: "current-password", style });
  return h("input", { ...shared, type: n.searchStyle ? "search" : "text", style });
  }

  // A DOM key event as `KeyPress` hears it (KeyPress(hostValue:)): phase and
  // modifier letters, the key's character (AppKit's private-use characters
  // for the keys that type nothing), the characters it types; true when
  // the app took it. Modifier keys alone and IME composition are not keys.
  const KEY_EQUIVALENTS = {
    Enter: "\r", Backspace: "\u007f", Delete: "\uf728", Escape: "\u001b", Tab: "\t",
    ArrowUp: "\uf700", ArrowDown: "\uf701", ArrowLeft: "\uf702", ArrowRight: "\uf703",
    Home: "\uf729", End: "\uf72b", PageUp: "\uf72c", PageDown: "\uf72d", Clear: "\uf739",
  };
  function keyPress(id, e, phase) {
    if (e.isComposing || e.keyCode === 229) return false;
    const named = KEY_EQUIVALENTS[e.key];
    if (!named && [...e.key].length !== 1) return false;
    const key = named || e.key;
    let mods = phase;
    if (e.shiftKey) mods += "s";
    if (e.ctrlKey) mods += "c";
    if (e.altKey) mods += "o";
    if (e.metaKey) mods += "m";
    if (e.getModifierState && e.getModifierState("CapsLock")) mods += "l";
    let chars = named || e.key;
    // Control letters type their control character, as AppKit reports them.
    if (e.ctrlKey && !named && /^[a-zA-Z@\[\\\]^_]$/.test(e.key)) {
      chars = String.fromCharCode(e.key.toUpperCase().charCodeAt(0) & 0x1f);
    }
    return !!sendKey(id, `${mods}\u001f${key}\u001f${chars}`);
  }

  // Syntax highlighting for the code editor: a small Swift tokenizer
  // (comments, strings with interpolation, keywords, attributes, numbers,
  // capitalized type names), emitted as spans over the textarea's text.
  const SWIFT_KEYWORDS = new Set(("associatedtype class deinit enum extension func import init inout internal let " +
    "operator private protocol public static struct subscript typealias var fileprivate open some any " +
    "break case continue default defer do else fallthrough for guard if in repeat return switch where while " +
    "as catch false is nil rethrows super self Self throw throws true try await async actor macro " +
    "convenience dynamic final indirect lazy mutating nonmutating optional override required weak unowned").split(" "));
  function highlightSwift(source, dark) {
    const c = dark
      ? { kw: "#fc5fa3", str: "#fc6a5d", com: "#6c7986", num: "#d0bf69", type: "#5dd8ff", attr: "#fd8f3f", txt: "rgba(255,255,255,0.92)" }
      : { kw: "#ad3da4", str: "#d12f1b", com: "#5d6c79", num: "#272ad8", type: "#3f6e75", attr: "#947100", txt: "rgba(0,0,0,0.9)" };
    const out = [];
    const re = /(\/\/[^\n]*|\/\*[\s\S]*?\*\/)|("(?:\\.|[^"\\\n])*")|(@[A-Za-z_]\w*)|(\b\d[\d_]*(?:\.\d+)?\b)|(\b[A-Za-z_]\w*\b)/g;
    let last = 0, m, key = 0;
    while ((m = re.exec(source))) {
      if (m.index > last) out.push(source.slice(last, m.index));
      let color = null;
      if (m[1]) color = c.com;
      else if (m[2]) color = c.str;
      else if (m[3]) color = c.attr;
      else if (m[4]) color = c.num;
      else if (m[5]) color = SWIFT_KEYWORDS.has(m[5]) ? c.kw : (/^[A-Z]/.test(m[5]) ? c.type : null);
      out.push(color ? h("span", { key: key++, style: { color } }, m[0]) : m[0]);
      last = re.lastIndex;
    }
    if (last < source.length) out.push(source.slice(last));
    out.push("\n");  // a trailing newline keeps the underlay as tall as the textarea's last line
    return out;
  }

  // A WebView's iframe. `WebView(url:)` sets its src. `WebView(_ page:)`
  // (params.page "1", the Isomer module's WebPage) numbers what it asks:
  // `load` (its URL the value; an HTML string's in params.html, the value
  // its base) and `command` ("<number>:<verb>": reload, reloadFromOrigin,
  // stop, go:<steps>); a number not seen before is done, except the command
  // found when the frame is made. What the frame lets the page see goes back
  // as the view's value, a JSON object (WebPage's `_hostReported`). An
  // iframe shows the app little of a page from another origin: its loads
  // (the `load` event), not its address once the person follows a link in
  // it, nor its title, nor its progress, nor a failure (a page that doesn't
  // load fires `load` too); so the history is the frame's own record of the
  // loads it saw, and going back or forward loads that entry's URL again
  // (docs/web_view.md).
  function webFrameController() {
    const c = {
      node: null, frame: null,
      load: null, command: null, requested: "", html: null, title: "", loading: false, items: [], index: -1, going: null,
    };
    const report = (message) => { if (c.node) sendEvent(c.node.edit, JSON.stringify(message)); };
    const history = () => ({ items: c.items.map(({ url, initialURL, title }) => ({ url, initialURL, title })), index: c.index });
    // The URL and title of the frame's page where its origin is the app's
    // (or it is an HTML string's); null where they are another origin's, as a
    // guest's HTML is: that one tells its title (`titled`).
    const seen = () => {
      try {
        const w = c.frame.contentWindow;
        const href = w.location.href;
        return { url: href === "about:srcdoc" ? c.requested : href, title: w.document.title || "" };
      } catch {
        return null;
      }
    };
    const navigate = (url, html) => {
      c.loading = true;
      c.requested = url;
      c.html = html;
      c.title = "";
      report({ event: "start", url });
      if (html != null) {
        const base = url && url !== "about:blank" ? `<base href="${url.replace(/"/g, "&quot;")}">` : "";
        if (guest) c.frame.setAttribute("sandbox", "allow-scripts allow-forms allow-popups");
        c.frame.srcdoc = base + (guest ? TITLE_SCRIPT : "") + html;
      } else {
        if (c.frame.hasAttribute("srcdoc")) c.frame.removeAttribute("srcdoc");
        if (guest) c.frame.removeAttribute("sandbox");
        c.frame.src = guest ? guestPage(url) : url;
      }
    };
    const perform = (verb) => {
      if (verb === "reload" || verb === "reloadFromOrigin") {
        const item = c.items[c.index];
        if (item) navigate(item.url, item.html);
      } else if (verb === "stop") {
        try { c.frame.contentWindow.stop(); } catch { /* another origin's page */ }
        if (c.loading) {
          c.loading = false;
          report({ event: "fail", error: "stopped" });
        }
      } else if (verb.startsWith("go:")) {
        const target = c.index + Number(verb.slice(3));
        const item = c.items[target];
        if (!item || target === c.index) return;
        c.going = target;
        navigate(item.url, item.html);
      }
    };
    const loaded = () => {
      // The frame's first about:blank, before anything was asked.
      if (!c.requested && c.html == null && c.index < 0) return;
      const known = seen();
      const url = known ? known.url : c.requested;
      // Likely another page than the one asked for (a link followed in the
      // frame): a guest's HTML answers with its title, another page doesn't.
      if (!c.loading) {
        c.title = "";
        if (guest && c.html != null) c.frame.contentWindow.postMessage({ type: TITLE_MESSAGE }, "*");
        report({ event: "start", url });
      }
      const title = known ? known.title : c.title;
      c.loading = false;
      if (c.going != null) {
        c.index = c.going;
        c.going = null;
        c.items[c.index] = { ...c.items[c.index], url, title };
      } else if (c.index >= 0 && c.items[c.index].url === url) {
        c.items[c.index] = { ...c.items[c.index], title, html: c.html };
      } else {
        c.items = c.items.slice(0, c.index + 1);
        c.items.push({ url, initialURL: c.requested || url, title, html: c.html });
        c.index = c.items.length - 1;
      }
      report({ event: "commit", url });
      report({ event: "finish", url, title, history: history() });
    };
    // The title of a guest's HTML, from its frame and no other: plain text,
    // whatever the page there sent. It may come before or after the load.
    const titled = (event) => {
      if (!c.frame || event.source !== c.frame.contentWindow || c.html == null) return;
      const { type, title } = event.data || {};
      if (type !== TITLE_MESSAGE || typeof title !== "string") return;
      c.title = title.slice(0, 1024);
      if (c.loading || !c.items[c.index]) return;
      c.items[c.index] = { ...c.items[c.index], title: c.title };
      report({ title: c.title, history: history() });
    };
    // What the node asks that hasn't been done, once the frame is there.
    c.sync = () => {
      const n = c.node;
      if (!c.frame || !n) return;
      const p = n.params || {};
      const load = String(p.load || "0");
      if (load !== c.load) {
        c.load = load;
        if (load !== "0" && (n.v || p.html != null)) navigate(n.v || "", p.html);
      }
      const command = p.command || "";
      if (command !== c.command) {
        const first = c.command === null;
        c.command = command;
        if (!first && command) perform(command.slice(command.indexOf(":") + 1));
      }
    };
    c.ref = (el) => {
      if (c.frame) {
        c.frame.removeEventListener("load", loaded);
        if (guest) window.removeEventListener("message", titled);
      }
      c.frame = el;
      if (el) {
        if (guest) window.addEventListener("message", titled);
        el.addEventListener("load", loaded);
        c.sync();
      }
    };
    return c;
  }

  function WebFrame({ n, frameProps }) {
    const controller = R.useRef(null);
    if (!controller.current) controller.current = webFrameController();
    const c = controller.current;
    const page = (n.params || {}).page === "1";
    c.node = page ? n : null;
    R.useLayoutEffect(() => { c.sync(); });
    const props = { ...frameProps };
    // On a cross-origin isolated page (a threaded app's, docs/web_threads.md)
    // a page of another origin loads only in a credentialless frame (Chrome
    // and Edge), unless it sends COEP and CORP itself. Set before its src.
    if (globalThis.crossOriginIsolated) props.credentialless = "";
    if (page) props.ref = c.ref;
    else props.src = guest ? guestPage(n.v) : n.v;
    props.style = { ...props.style, border: "none", width: "100%", height: "100%", flex: 1, alignSelf: "stretch" };
    return h("iframe", props);
  }

  // The code editor host view (`CodeEditor(text:fileName:)` on the web): a
  // transparent-text textarea for input and caret over a <pre> underlay
  // carrying the highlighted copy; both share font metrics and scroll.
  function CodeEditor({ n }) {
    const [value, setValue] = R.useState(n.v || "");
    const pending = R.useRef([]);
    const lastSerialized = R.useRef(n.v || "");
    const preRef = R.useRef(null);
    // The text itself beside the textarea's, as in TextInput.
    const held = R.useRef("");
    held.current = value;
    const newline = R.useRef("");
    const shown = shownText(value, true);
    R.useLayoutEffect(() => {
      const v = n.v || "";
      if (v === lastSerialized.current) return;
      lastSerialized.current = v;
      setValue((current) => {
        if (v === current) { pending.current = []; return current; }
        const echo = pending.current.indexOf(v);
        if (echo >= 0) { pending.current.splice(0, echo + 1); return current; }
        pending.current = [];
        return v;
      });
    }, [n.v]);
    const dark = pageDark();
    const lang = (n.params || {}).lang || "plain";
    // An iPhone's Safari zooms the page to a field of less than 16px as it
    // is edited, which puts the sheet's Save off the screen.
    const touch = !!(window.matchMedia && window.matchMedia("(pointer: coarse)").matches);
    const metrics = { fontFamily: MONO_FONT, fontSize: touch ? 16 : 13, lineHeight: touch ? "22px" : "19px", tabSize: 4, whiteSpace: "pre", padding: "12px 14px", margin: 0, boxSizing: "border-box" };
    const change = (control) => {
      newline.current = lineBreak(held.current) || newline.current;
      const next = editedText(held.current, true, control, newline.current);
      held.current = next;
      pending.current.push(next);
      setValue(next);
      sendEvent(n.edit, next);
    };
    const onChange = (e) => change(e.target.value);
    // Tab inserts spaces instead of leaving the field.
    const onKeyDown = (e) => {
      if (e.key !== "Tab") return;
      e.preventDefault();
      const el = e.target, start = el.selectionStart, end = el.selectionEnd;
      change(el.value.slice(0, start) + "    " + el.value.slice(end));
      requestAnimationFrame(() => { el.selectionStart = el.selectionEnd = start + 4; });
    };
    const onScroll = (e) => { if (preRef.current) { preRef.current.scrollTop = e.target.scrollTop; preRef.current.scrollLeft = e.target.scrollLeft; } };
    return h("div", { style: { position: "relative", flex: "1 1 0", minHeight: 0, alignSelf: "stretch", width: "100%", height: "100%", overflow: "hidden", background: dark ? "#1f1f22" : "#fbfbfc" } },
      h("pre", { ref: preRef, "aria-hidden": true, style: { ...metrics, position: "absolute", inset: 0, overflow: "hidden", color: dark ? "rgba(255,255,255,0.92)" : "rgba(0,0,0,0.9)", pointerEvents: "none" } },
        lang === "swift" ? highlightSwift(shown, dark) : shown + "\n"),
      h("textarea", {
        value: shown, onChange, onKeyDown, onScroll, spellCheck: false, autoCapitalize: "off", autoCorrect: "off", autoComplete: "off",
        className: "iso-field", "aria-label": (n.params || {}).a11yLabel || "Code",
        style: { ...metrics, position: "absolute", inset: 0, width: "100%", height: "100%", border: "none", resize: "none",
          background: "transparent", color: "transparent", caretColor: dark ? "#fff" : "#000", overflow: "auto" },
      }));
  }

  // A tab's `.badge`: its words on red.
  function tabBadge(words, style) {
    return words ? h("span", {
      key: "badge",
      style: {
        display: "inline-block", boxSizing: "border-box", minWidth: 16, height: 16, padding: "0 5px", borderRadius: 8,
        background: "#ff383c", color: "#fff", fontSize: 11, lineHeight: "16px", fontWeight: 400, textAlign: "center",
        whiteSpace: "nowrap", ...style,
      },
    }, words) : null;
  }

  // A segmented control (`.pickerStyle(.segmented)`, inline or in a bar).
  // In a Form's or a List's row it takes the row's width (`wide`), as iOS's.
  function Segmented({ options, badges, selected, dark, onSelect, compact, wide, disabled }) {
    return h("div", {
      role: "tablist",
      "aria-disabled": disabled ? "true" : undefined,
      style: {
        ...(disabled ? { opacity: 0.5 } : {}),
        display: wide ? "flex" : "inline-flex", padding: 2, borderRadius: wide ? 9 : 8, gap: 1,
        ...(wide ? { flex: "1 1 auto", alignSelf: "stretch", width: "100%", boxSizing: "border-box" } : {}),
        background: dark ? "rgba(255,255,255,0.1)" : "rgba(0,0,0,0.06)",
        fontFamily: "-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif",
      },
    }, options.map((label, i) => h("button", {
      key: i,
      role: "tab",
      "aria-selected": i === selected,
      disabled,
      onClick: () => onSelect(i),
      style: {
        border: "none", cursor: disabled ? "default" : "pointer", borderRadius: wide ? 7 : 6,
        padding: compact ? "3px 12px" : wide ? "6px 14px" : "4px 14px", fontSize: wide ? 15 : 13, fontWeight: 500,
        ...(wide ? { flex: "1 1 0" } : {}),
        background: i === selected ? (dark ? "rgba(120,120,128,0.8)" : "#fff") : "none",
        color: dark ? "rgba(255,255,255,0.92)" : "rgba(0,0,0,0.85)",
        boxShadow: i === selected ? "0 1px 3px rgba(0,0,0,0.15)" : "none",
      },
    }, label, tabBadge(badges && badges[i], { marginLeft: 5 }))));
  }

  // The centre slot for a `.principal` view of the app's own. Taller than
  // the bar, it is centred on the bar's row and may hang above it — into
  // the status-bar area on a phone. In a plain browser tab there is nothing
  // above the page, so an overhang past the top is pushed down to the edge
  // (the pill below keeps its overlap).
  function PrincipalSlot({ dark, children }) {
    const ref = R.useRef(null);
    const [shift, setShift] = R.useState(0);
    R.useLayoutEffect(() => {
      const el = ref.current;
      if (!el) return undefined;
      const measure = () => {
        const view = el.firstElementChild;
        if (!view) return;
        // The view's painted top: its own box or, when an `.offset` inside
        // moves the content, the highest of its descendants (the box's rect
        // does not include a child's translate).
        // Wrapper boxes paint nothing: only leaves and filled boxes count.
        let top = Infinity;
        const nodes = view.querySelectorAll("*");
        for (let i = 0; i < nodes.length && i < 400; i++) {
          const node = nodes[i];
          const r = node.getBoundingClientRect();
          if (r.height <= 0 || r.top >= top) continue;
          if (node.children.length === 0) { top = r.top; continue; }
          const cs = getComputedStyle(node);
          if ((cs.backgroundColor && cs.backgroundColor !== "rgba(0, 0, 0, 0)") || (cs.borderTopWidth && cs.borderTopWidth !== "0px") || cs.backgroundImage !== "none") top = r.top;
        }
        if (top === Infinity) top = view.getBoundingClientRect().top;
        setShift(Math.max(0, Math.round(-(top - shift))));
      };
      measure();
      const observer = typeof ResizeObserver === "undefined" ? null : new ResizeObserver(measure);
      if (observer) observer.observe(el);
      return () => { if (observer) observer.disconnect(); };
    });
    return h("div", {
      ref,
      className: "iso-principal",
      style: {
        display: "inline-flex", alignItems: "center", justifyContent: "center", maxWidth: "100%", overflow: "visible", fontWeight: 400,
        color: dark ? "rgba(255,255,255,0.92)" : "rgba(0,0,0,0.85)",
        transform: shift ? `translateY(${shift}px)` : undefined,
      },
    }, children);
  }

  // The bar row: the title sits centred on the whole bar (an absolute
  // box), inset by the wider of the two clusters so it never runs under a
  // Back pill or a trailing glyph — the way iOS centres a title and only
  // shortens it when the items press in. Measured after layout.
  function CenteredBar({ style, children }) {
    const ref = R.useRef(null);
    const titleRef = R.useRef(null);
    const [insets, setInsets] = R.useState({ left: 64, right: 64 });
    R.useLayoutEffect(() => {
      const el = ref.current;
      if (!el || el.children.length < 3) return undefined;
      const measure = () => {
        const bar = el.getBoundingClientRect().width;
        const leftW = Math.round(el.children[0].getBoundingClientRect().width) + 8;
        const rightW = Math.round(el.children[2].getBoundingClientRect().width) + 8;
        const title = titleRef.current ? titleRef.current.scrollWidth : 0;
        // Centred on the bar when the title fits between equal insets;
        // otherwise it moves over towards the narrower cluster (and then
        // shortens), the way UIKit places a title next to a Back button.
        const even = Math.max(leftW, rightW);
        const next = title + 2 * even <= bar ? { left: even, right: even } : { left: leftW, right: rightW };
        setInsets((current) => (current.left === next.left && current.right === next.right ? current : next));
      };
      measure();
      const observer = typeof ResizeObserver === "undefined" ? null : new ResizeObserver(measure);
      if (observer) { observer.observe(el); observer.observe(el.children[0]); observer.observe(el.children[2]); if (titleRef.current) observer.observe(titleRef.current); }
      return () => { if (observer) observer.disconnect(); };
    });
    const [leading, centre, trailing] = R.Children.toArray(children);
    return h("div", { ref, style }, leading,
      h("div", { style: { position: "absolute", left: insets.left, right: insets.right, top: style.paddingTop || 0, bottom: style.paddingBottom || 0, display: "flex", alignItems: "center", justifyContent: "center", minWidth: 0, pointerEvents: "none" } },
        h("div", { ref: titleRef, style: { pointerEvents: HITS, minWidth: 0, maxWidth: "100%", display: "flex", justifyContent: "center" } }, centre)),
      trailing);
  }

  function navBar(n, kids) {
    const p = n.params || {};
    const dark = p.dark === "1";
    const desktop = isDesktop();
    // Under a visible large title the bar is just its buttons over the
    // content (iOS); it takes its material once the title collapses.
    const largeShowing = p.large === "1" && Number(p.inlineAlpha || 1) < 0.5;
    const bar = {
      // Three columns with equal sides: the title is centred on the bar,
      // not between clusters of different width (a Back pill and a glyph).
      display: "flex", justifyContent: "space-between", alignItems: "center", position: "relative", width: "100%", height: barHeight(), flex: "none",
      // In a sheet, clear of its rounded corners: the buttons 16pt from its
      // top and its sides, as iOS has them.
      boxSizing: "border-box", paddingTop: inSheetBar() ? 16 : 0, paddingBottom: inSheetBar() ? 10 : 0, paddingLeft: inSheetBar() ? 14 : 8, paddingRight: inSheetBar() ? 14 : 8,
      // Transparent, no hairline: the bar is its buttons and title over the
      // content on every canvas (the web apps' choice); a principal
      // view may reach above or below the row.
      background: "transparent", overflow: "visible",
      color: dark ? "rgba(255,255,255,0.92)" : "rgba(0,0,0,0.85)",
      fontFamily: "-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif",
    };
    // Bar items read as tappable: a tinted pill (fill + radius), like a
    // bordered button, rather than a bare glyph.
    // Phone: tinted pills (a bordered button). Desktop: borderless
    // monochrome items that tint on hover/press, the macOS toolbar's.
    const button = desktop ? {
      border: "none", background: "none", color: dark ? "rgba(255,255,255,0.85)" : "rgba(0,0,0,0.75)", fontSize: 13,
      fontWeight: 500, cursor: "pointer", padding: "5px 9px", borderRadius: 6, flex: "0 0 auto",
      minWidth: 28, lineHeight: "18px", margin: "0 1px",
      fontFamily: "-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif",
    } : {
      // iOS 26's shape: 44pt capsules and circles, translucent with a
      // hairline, in the label colour (no liquid glass).
      border: `1px solid ${dark ? "rgba(255,255,255,0.14)" : "rgba(0,0,0,0.08)"}`,
      background: dark ? "rgba(60,60,67,0.55)" : "rgba(255,255,255,0.72)",
      backdropFilter: MATERIAL_BLUR, WebkitBackdropFilter: MATERIAL_BLUR,
      color: dark ? "rgba(255,255,255,0.95)" : "rgba(0,0,0,0.88)", fontSize: 17,
      fontWeight: 500, cursor: "pointer", padding: "0 17px", borderRadius: 22, flex: "0 0 auto",
      minWidth: 44, height: 44, lineHeight: "42px", margin: "0 2px", boxSizing: "border-box",
      boxShadow: dark ? "0 1px 6px rgba(0,0,0,0.25)" : "0 1px 6px rgba(0,0,0,0.08)",
      fontFamily: "-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif",
    };
    // Toolbar items (`ToolbarItem(placement:)`): newline-joined title lists.
    const split = (key) => (p[key] ? p[key].split("\n") : []);
    const leading = split("leading");
    const trailing = split("trailingItems");
    // `.principal`: the trailing item at this index renders centered in
    // place of the title (a tappable pill), the way a macOS/iOS bar does.
    const principal = p.principal === "" || p.principal == null ? -1 : Number(p.principal);
    // Segmented toolbar items: per trailing item, U+001F-joined labels.
    const segments = split("segments").map((s) => (s ? s.split("\u001f") : []));
    const segmentSelected = split("segmentSelected").map((s) => Number(s) || 0);
    const prominent = split("prominent");
    // A disabled item (`.disabled(true)` on its button): greyed as iOS
    // greys a bar button, and no press.
    const leadingDisabled = split("leadingDisabled");
    const trailingDisabled = split("trailingDisabled");
    const disabledItem = { color: dark ? "rgba(255,255,255,0.3)" : "rgba(0,0,0,0.3)", cursor: "default" };
    // `.accessibilityLabel` on a bar button → aria-label (glyph-only items
    // like ✎ / ▶︎ read as "Edit" / "Run" to assistive tech and the tap tool).
    const leadingLabels = split("leadingLabels");
    const trailingLabels = split("trailingLabels");
    const leadingSymbols = split("leadingSymbols");
    const trailingSymbols = split("trailingSymbols");
    // An item whose label is a symbol: a 36px circle with the icon.
    const circle = desktop
      ? { ...button, width: 30, height: 28, minWidth: 30, padding: 0, display: "inline-flex", alignItems: "center", justifyContent: "center" }
      : { ...button, width: 44, height: 44, minWidth: 44, padding: 0, borderRadius: 22, display: "inline-flex", alignItems: "center", justifyContent: "center" };
    const itemContent = (title, symbol) => (symbol && symbolEntry(symbol)) ? symbolSVG(h, symbol, desktop ? 17 : 21, "currentColor", 600, { verticalAlign: "0" }) : title;
    const itemStyle = (symbol) => (symbol && symbolEntry(symbol)) ? circle : button;
    // A `Menu` in the bar opens at its item (each item's rows, and their
    // layout after U+001D).
    const barPress = (side, i, event) => {
      const [rows, layout] = (split(`${side}MenuItems`)[i] || "").split("\u001d");
      if (!rows) return { onClick: () => sendEvent(n.edit, event) };
      const items = decodeRowActions(rows);
      return { "aria-haspopup": "menu", onClick: (e) => { e.stopPropagation(); showPopMenu(e.currentTarget, items, (at) => sendEvent(n.edit, `${side}Menu:${i}:${items[at].index}`), !e.detail, layout); } };
    };
    // Each item's place and colour (the stack's "leadingOffsets" "x,y",
    // "leadingPaddings" "top,leading,bottom,trailing", "leadingColors"
    // "r,g,b,a", and the trailing ones): its content's `.offset` moves it
    // without moving the others, its padding widens its side of the bar's
    // room, and its label's colour tints it.
    const numbers = (key) => split(key).map((line) => line ? line.split(",").map(Number) : null);
    const placeOf = (side) => {
      const offsets = numbers(`${side}Offsets`), paddings = numbers(`${side}Paddings`), colors = numbers(`${side}Colors`);
      const gap = desktop ? 1 : 2;
      return (i) => {
        const style = {};
        const o = offsets[i], pad = paddings[i], c = colors[i];
        if (o && o.length === 2) style.transform = `translate(${o[0]}px, ${o[1]}px)`;
        if (pad && pad.length === 4) style.margin = `${pad[0]}px ${gap + pad[3]}px ${pad[2]}px ${gap + pad[1]}px`;
        if (c && c.length === 4) style.color = `rgba(${Math.round(c[0] * 255)},${Math.round(c[1] * 255)},${Math.round(c[2] * 255)},${c[3]})`;
        return style;
      };
    };
    const leadingPlace = placeOf("leading"), trailingPlace = placeOf("trailing");
    const trailingItem = (i, extra) => segments[i] && segments[i].length
      ? h(Segmented, {
          key: `t${i}`, options: segments[i], selected: segmentSelected[i] || 0, dark, compact: true,
          onSelect: (j) => sendEvent(n.edit, `segment:${i}:${j}`),
        })
      : h("button", {
          key: `t${i}`, className: "iso-bar-item",
          "aria-label": trailingLabels[i] || undefined,
          disabled: trailingDisabled[i] === "1",
          style: { ...itemStyle(trailingSymbols[i]), ...trailingPlace(i), ...(prominent[i] === "1" ? { fontWeight: 600 } : {}), ...(trailingDisabled[i] === "1" ? disabledItem : {}), ...(extra || {}) },
          ...barPress("trailing", i, `trailingItem:${i}`),
        }, itemContent(trailing[i] || "", trailingSymbols[i]));
    // Symmetric side clusters keep the title centered.
    const side = { display: "flex", alignItems: "center", minWidth: 64 };
    // A split column's bar at regular width, the Mac's: the sidebar toggle
    // (at the end of the sidebar's bar, or the start of the detail's while
    // the sidebar is hidden) and the detail's title at its leading edge.
    const sidebarToggle = n.onToggleSidebar ? h("button", {
      key: "sidebar", className: "iso-bar-item", style: circle, onClick: n.onToggleSidebar,
      "aria-label": n.desktopColumn === "sidebar" ? "Hide Sidebar" : "Show Sidebar",
    }, symbolSVG(h, "sidebar.left", 17, "currentColor", 500, { verticalAlign: "0" }) || "◧") : null;
    const leadingTitle = desktop && !!n.desktopColumn && n.desktopColumn !== "sidebar" && principal < 0 && !n.pill && !!p.title;
    return h(CenteredBar, { style: bar },
      h("div", { style: side },
        n.desktopColumn !== "sidebar" ? sidebarToggle : null,
        n.pill && desktop && p.title
          ? h("span", { key: "lt", style: { fontWeight: 600, fontSize: 15, padding: "0 6px", whiteSpace: "nowrap" } }, p.title)
          : null,
        p.back === "1"
          // iOS 26's Back: the chevron alone in a round button (its title
          // is for assistive tech); the desktop keeps the word.
          ? h("button", { key: "back", className: "iso-bar-item", "aria-label": "Back",
              style: desktop ? { ...button, display: "inline-flex", alignItems: "center", gap: 2, paddingLeft: 6, paddingRight: 9 } : circle,
              onClick: () => (n.onBack ? n.onBack() : sendEvent(n.edit, "back")) },
              symbolSVG(h, "chevron.left", desktop ? 17 : 21, "currentColor", 600, { verticalAlign: "0" }), desktop ? "Back" : null)
          : null,
        leading.map((title, i) => n.hiddenLeading && n.hiddenLeading.has(i) ? null : h("button", {
          key: `l${i}`, className: "iso-bar-item", "aria-label": leadingLabels[i] || undefined,
          disabled: leadingDisabled[i] === "1",
          style: { ...itemStyle(leadingSymbols[i]), ...leadingPlace(i), ...(leadingDisabled[i] === "1" ? disabledItem : {}) },
          ...barPress("leading", i, `leading:${i}`),
        }, itemContent(title, leadingSymbols[i]))),
        leadingTitle
          ? h("div", {
              key: "title",
              style: { display: "flex", flexDirection: "column", minWidth: 0, padding: "0 8px", lineHeight: 1.2 },
            },
              h("span", { style: { fontWeight: 700, fontSize: 15, whiteSpace: "nowrap", overflow: "hidden", textOverflow: "ellipsis" } }, p.title),
              p.subtitle ? h("span", { style: { fontSize: 11, opacity: 0.55, whiteSpace: "nowrap", overflow: "hidden", textOverflow: "ellipsis" } }, p.subtitle) : null)
          : null),
      h("div", {
        style: {
          textAlign: "center", fontWeight: 600, fontSize: 16,
          // A principal view of the app's own may hang below the bar (a name
          // pill under an avatar): only words are clipped.
          overflow: p.principalContent === "1" ? "visible" : "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap",
          // Explicit shrinkability: overflow:hidden already zeroes the flex
          // minimum (the automatic min-size only applies to visible
          // overflow), but state it outright so a future overflow change
          // can't silently let a long nowrap title push the trailing
          // toolbar cluster off-viewport on narrow screens.
          minWidth: 0,
          opacity: p.large === "1" ? Number(p.inlineAlpha || 1) : 1,
        },
      }, n.pill
        ? h(Segmented, {
            options: n.pill.options, badges: n.pill.badges, selected: n.pill.selected, dark, compact: true,
            onSelect: n.pill.onSelect,
          })
        : !leadingTitle && principal < 0 && p.subtitle
        ? h("div", { style: { display: "flex", flexDirection: "column", lineHeight: 1.15 } },
            h("span", null, p.title || ""),
            h("span", { style: { fontSize: 12, fontWeight: 400, opacity: 0.6 } }, p.subtitle))
        : principal >= 0 && p.principalContent === "1" && (n.principalView || (kids && kids.length))
        // `.principal` with a view of its own: drawn as the app made it.
        ? h(PrincipalSlot, { key: "principal", dark }, n.principalView || kids[0])
        : principal >= 0
        // `.principal`: a title-styled button (the name, an avatar), no pill.
        ? trailingItem(principal, {
            fontWeight: 600, fontSize: 16, padding: "4px 8px", borderRadius: 8, background: "none",
            color: dark ? "rgba(255,255,255,0.92)" : "rgba(0,0,0,0.85)",
          })
        : leadingTitle ? "" : (p.title || "")),
      h("div", { style: { ...side, justifyContent: "flex-end" } },
        trailing.map((title, i) => i === principal || (n.hiddenTrailing && n.hiddenTrailing.has(i)) ? null : trailingItem(i)),
        // A bottom bar's buttons, in the Mac's toolbar.
        (n.liftedButtons || []).map((b, i) => h("button", {
          key: `lift${i}`, className: "iso-bar-item", style: itemStyle(b.symbol), "aria-label": b.label || undefined,
          onClick: () => sendEvent(b.tap, ""),
        }, itemContent(b.label || "•", b.symbol))),
        n.desktopColumn === "sidebar" ? sidebarToggle : null));
  }

  // A screen's `.bottomBar` that is only buttons (and the room between
  // them): what the desktop draws in the column's bar instead.
  function liftedBottomBar(n) {
    const p = n.params || {};
    if (n.k !== "stack" || p.inset !== "bottom" || !p.bottomBar) return false;
    const kinds = p.bottomBar.split("\n");
    return kinds.includes("button") && kinds.every((k) => k === "button" || k === "fixed" || k === "flex");
  }

  // The buttons of the bottom bar in a navigation stack's content (through
  // the wrappers and insets around the screen), as bar items: what to send,
  // the symbol, the name.
  function liftedBarButtons(start) {
    let found = null;
    const visit = (node, depth) => {
      if (!node || found || depth > 24) return;
      if (liftedBottomBar(node)) { found = node; return; }
      if (node.k === "scroll" || (node.k === "hostView" && node.view === "navstack")) return;
      for (const c of node.ch || []) visit(c, depth + 1);
    };
    visit(start, 0);
    if (!found) return [];
    const kinds = found.params.bottomBar.split("\n").filter((k) => k !== "fixed");
    const row = (((found.ch || [])[1] || {}).ch || [])[0] || {};
    const first = (node, test) => {
      if (!node) return null;
      if (test(node)) return node;
      for (const c of node.ch || []) { const hit = first(c, test); if (hit) return hit; }
      return null;
    };
    return kinds.map((kind, i) => kind === "button" ? (row.ch || [])[i] : null).filter(Boolean).map((button) => {
      const tap = first(button, (x) => !!x.tap);
      const symbol = first(button, (x) => !!(x.params && x.params.symbol));
      const named = first(button, (x) => !!(x.params && x.params.a11yLabel));
      return tap ? { tap: tap.tap, symbol: symbol ? symbol.params.symbol : "", label: named ? named.params.a11yLabel : "" } : null;
    }).filter(Boolean);
  }

  // A tab's SF Symbol drawn from the symbol table (null when it lacks it).
  function tabSymbol(name, size, style) {
    return name ? symbolSVG(h, name, size, undefined, 400, { verticalAlign: "0", ...style }) : null;
  }

  function tabBar(n) {
    const p = n.params || {};
    const badge = (i) => tabBadge(p["badge" + i], { position: "absolute", left: "50%", top: 3, marginLeft: 5 });
    const count = Number(p.count || 0);
    const selected = Number(p.selected || 0);
    const tabs = [];
    for (let i = 0; i < count; i++) {
      const active = i === selected;
      tabs.push(h("button", {
        key: i,
        onClick: () => sendEvent(n.edit, String(i)),
        style: {
          flex: 1, border: "none", background: "none", cursor: "pointer", position: "relative",
          padding: 0, fontSize: 11, color: active ? "var(--iso-tint)" : "rgba(0,0,0,0.55)",
        },
      }, h("span", {
        style: {
          display: "flex", flexDirection: "column", alignItems: "center", gap: 2,
          padding: "7px 0 5px", opacity: active ? 1 : 0.45,
        },
      },
        // The tab's symbol from the symbol table, as Android's bar draws
        // it; a stand-in glyph only for a symbol the table lacks.
        tabSymbol(p["symbol" + i], 20, { display: "block", height: 24, width: 24 })
          ? h("span", { style: { height: 24, display: "flex", alignItems: "center" } },
              tabSymbol(p["symbol" + i], 20, { display: "block", height: 24, width: 24 }))
          : p["glyph" + i]
          ? h("span", { style: { fontSize: 22, lineHeight: "24px" } }, p["glyph" + i])
          : p["icon" + i]
            ? h("img", { src: `${assetBase}${p["icon" + i]}.png`, style: { width: 24, height: 24, objectFit: "contain" } })
            : null,
        h("span", null, p["label" + i] || "")), badge(i)));
    }
    return h("div", {
      style: {
        display: "flex", width: "100%", flex: "none",
        background: "rgba(249,249,249,0.94)", borderTop: "1px solid rgba(0,0,0,0.12)",
      },
    }, tabs);
  }

  // Semantic navigation (`navstack`) → the web idiom: a compact header bar
  // (back, leading items, centered title, trailing items) shown when it has
  // content, a large-title heading + search row unless the title mode is
  // inline, then the content column. Events ride the node's host-event
  // channel: "back", "leading:<i>", "trailingItem:<i>", "search:<text>".
  // `.tabBarOnly`: the tabs pill is handed to the selected tab's own
  // navigation bar (one bar row: leading cluster, centered pill, trailing
  // cluster — the macOS window-toolbar shape) when that tab's root is a
  // NavigationStack; otherwise the TabView draws its own strip.
  let pendingTabPill = null;

  function navStack(n, key, kids, ownsEdgeScroll) {
    const p = n.params || {};
    let pill = null;
    // The tab root is wrapped in a content box: navstack sits 1–3 levels
    // below the tabs node.
    if (pendingTabPill && !pendingTabPill.consumed && renderDepth - pendingTabPill.depth <= 2) {
      pendingTabPill.consumed = true;
      pill = pendingTabPill;
    }
    const dark = p.dark === "1";
    const depth = Number(p.depth || 0);
    const inline = p.displayMode === "inline" || isDesktop();
    // The split column this stack is the root of (regular width).
    const deskColumn = !isDesktop() ? null
      : desktopColumnStacks.get(n) || (currentDesktopColumn && !currentDesktopColumn.taken && !columnRootStack(currentDesktopColumn.node) ? currentDesktopColumn : null);
    if (deskColumn) deskColumn.taken = true;
    // A sheet's stack on the desktop, the Mac's: its title at the top
    // leading edge, its cancellation, confirmation and destructive actions
    // as push buttons along the bottom at the trailing end (the
    // confirmation last, in the accent colour), not in the bar.
    const macSheet = isDesktop() && presentationDepth > 0 && depth === 0;
    const sheetActions = [];
    const movedLeading = new Set(), movedTrailing = new Set();
    if (macSheet) {
      const places = (key) => (p[key] ? p[key].split("\n") : []);
      const bottom = (place) => place === "cancellationAction" || place === "confirmationAction" || place === "destructiveAction";
      const leadingTitles = p.leading ? p.leading.split("\n") : [];
      const trailingTitles = p.trailingItems ? p.trailingItems.split("\n") : [];
      const leadingOff = places("leadingDisabled"), trailingOff = places("trailingDisabled");
      places("leadingPlacements").forEach((place, i) => {
        if (bottom(place)) {
          movedLeading.add(i);
          sheetActions.push({ title: leadingTitles[i] || "", place, event: `leading:${i}`, disabled: leadingOff[i] === "1" });
        }
      });
      places("trailingPlacements").forEach((place, i) => {
        if (bottom(place) && String(i) !== String(p.principal)) {
          movedTrailing.add(i);
          sheetActions.push({ title: trailingTitles[i] || "", place, event: `trailingItem:${i}`, disabled: trailingOff[i] === "1" });
        }
      });
      // Cancel, then whatever else, then the confirmation.
      const rank = (a) => a.place === "cancellationAction" ? 0 : a.place === "confirmationAction" ? 2 : 1;
      sheetActions.sort((a, b) => rank(a) - rank(b));
    }
    const leading = p.leading ? p.leading.split("\n") : [];
    const trailing = p.trailingItems ? p.trailingItems.split("\n") : [];
    // At its root inside a compact split view, this bar carries the split's
    // Back (to the previous column) — the phone shape of a split detail.
    const splitBack = depth === 0 && currentSplitBack ? currentSplitBack.back : null;
    // On the desktop a bottom bar's buttons join this bar (the Mac has its
    // toolbar where a phone has the bottom bar).
    const liftedButtons = isDesktop() ? liftedBarButtons((n.ch || [])[0]) : [];
    // `.toolbarVisibility(_:for: .navigationBar)`: hidden takes the bar and
    // the title away; visible shows the bar where it would have none.
    const barHidden = p.barVisibility === "hidden";
    const showBar = !barHidden && (p.barVisibility === "visible" || depth > 0 || leading.length > 0 || trailing.length > 0
      || inline || !!pill || !!splitBack || !!(deskColumn && deskColumn.toggle) || liftedButtons.length > 0);
    // Bar-only chrome pins over the content (the iOS shape): translucent,
    // stationary, extending into the top safe area, with its controls in
    // the 44pt row beneath it; the content flows under it with an inset.
    const pinned = showBar && navStackBarOnly(n);
    // A second child is the `.principal` item's own view (the bar draws it).
    const principalView = p.principalContent === "1" && kids && kids.length > 1 ? kids[kids.length - 1] : null;
    if (principalView) kids = kids.slice(0, -1);
    // `.scrollEdgeEffectStyle(.hard, for: .top)` on the screen's scroll:
    // the bar is an opaque band of the page's ground with a line where it
    // ends (iOS's hard edge), not the soft frost.
    const content = (n.ch || [])[0];
    const scrolled = pinned ? edgeScroll(content) : null;
    // The desktop's bar has the Mac's hard edge too (one column keeps the
    // soft one, as iOS does).
    const hardEdge = !!scrolled && ((scrolled.params || {}).edgeTop === "hard" || isDesktop());
    const rows = [];
    if (showBar) {
      rows.push(h(pinned ? "div" : R.Fragment, pinned ? {
        key: "bar",
        style: {
          // Fixed over a document-scrolled page, which scrolls under it.
          position: docScroll() ? "fixed" : "absolute", top: 0, left: 0, right: 0, zIndex: 5, overflow: "visible",
          ...(docScroll() ? { textShadow: `0 0 10px ${dark ? "#000" : "#fff"}, 0 0 4px ${dark ? "#000" : "#fff"}` } : {}),
          paddingTop: SAFE_TOP, boxSizing: "border-box",
        },
      } : { key: "bar" },
        // The scroll-edge effect: content passing under the bar is frosted
        // by a layer of its own that fades out at the bottom, so the bar
        // has no fill, no hairline and no hard edge over the first row.
        // (Not on a document-scrolled page: Safari paints its status bar
        // solid behind any fixed chrome with a fill or a backdrop blur at
        // the page's top edge, hiding the content that should run under it;
        // there the bar is its buttons and title alone, the title with a
        // halo, and Safari's own scroll edge frosts the top.)
        hardEdge ? h("div", {
          key: "band",
          style: {
            position: "absolute", inset: 0, pointerEvents: "none",
            background: backdropFill(content) || (dark ? (isDesktop() ? MAC_DARK_PAGE : "#000") : "#fff"),
            borderBottom: `0.5px solid ${dark ? "rgba(84,84,88,0.65)" : "rgba(60,60,67,0.29)"}`,
          },
        }) : pinned && docScroll() ? h("div", {
          key: "fade",
          // On a document-scrolled page (Safari): no backdrop filter (see
          // above), but the content still fades out under the bar, as iOS
          // 26's soft edge has it — the page's ground over it, easing to
          // nothing a little below the bar.
          style: {
            position: "absolute", left: 0, right: 0, top: 0, bottom: -14, pointerEvents: "none",
            background: `linear-gradient(to bottom, ${backdropFill(content) || (dark ? "#000" : "#fff")} 0%, ${backdropFill(content) || (dark ? "#000" : "#fff")} 62%, transparent 100%)`,
          },
        }) : pinned && !docScroll() ? h("div", {
          key: "frost",
          style: {
            position: "absolute", inset: 0, pointerEvents: "none",
            // From the top of the screen (the status bar's safe area) to
            // the bottom of the bar, easing out: soft enough that the
            // content still reads through it near the bar's lower edge.
            backdropFilter: "blur(6px)", WebkitBackdropFilter: "blur(6px)",
            maskImage: FROST_MASK, WebkitMaskImage: FROST_MASK,
          },
        }) : null,
        navBar({
        edit: n.edit,
        pill,
        onBack: splitBack,
        principalView,
        desktopColumn: deskColumn ? deskColumn.column : macSheet ? "sheet" : null,
        onToggleSidebar: deskColumn ? deskColumn.toggle : null,
        hiddenLeading: movedLeading, hiddenTrailing: movedTrailing,
        liftedButtons,
        params: {
          // No title over the Mac's sidebar: the window's is the detail's.
          title: deskColumn && deskColumn.column === "sidebar" ? "" : inline || !p.title ? (p.title || "") : "",
          subtitle: inline ? (p.subtitle || "") : "",
          // `.navigationBarBackButtonHidden` takes the Back away.
          back: p.backHidden !== "1" && (depth > 0 || splitBack) ? "1" : "0",
          dark: p.dark,
          leading: p.leading,
          trailingItems: p.trailingItems,
          leadingLabels: p.leadingLabels,
          trailingLabels: p.trailingLabels,
          leadingSymbols: p.leadingSymbols,
          trailingSymbols: p.trailingSymbols,
          principal: p.principal,
          principalContent: p.principalContent,
          segments: p.segments,
          segmentSelected: p.segmentSelected,
          prominent: p.prominent,
          leadingDisabled: p.leadingDisabled,
          trailingDisabled: p.trailingDisabled,
          leadingMenuItems: p.leadingMenuItems,
          trailingMenuItems: p.trailingMenuItems,
          leadingOffsets: p.leadingOffsets,
          trailingOffsets: p.trailingOffsets,
          leadingPaddings: p.leadingPaddings,
          trailingPaddings: p.trailingPaddings,
          leadingColors: p.leadingColors,
          trailingColors: p.trailingColors,
        },
      })));
    }
    if (isDesktop() && p.displayMode !== "inline" && p.title && showBar) {
      rows.push(h("div", { key: "topgap", style: { height: 12, flex: "none" } }));
    }
    // An iPhone's large title sits under its bar's row even when the row
    // holds nothing.
    if (!isDesktop() && !showBar && !barHidden && !inline && p.title) {
      rows.push(h("div", { key: "emptybar", style: { height: barHeight(), flex: "none" } }));
    }
    if (!inline && p.title && !barHidden) {
      rows.push(h("div", {
        key: "title",
        style: {
          fontSize: 34, fontWeight: 700, padding: p.subtitle ? "6px 16px 0" : "6px 16px 8px",
          color: dark ? "rgba(255,255,255,0.92)" : "rgba(0,0,0,0.85)",
          fontFamily: "-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif",
        },
      }, p.title));
      // `.navigationSubtitle`: small secondary line under the large title.
      if (p.subtitle) {
        rows.push(h("div", {
          key: "subtitle",
          style: {
            fontSize: 15, padding: "0 16px 8px",
            color: dark ? "rgba(255,255,255,0.55)" : "rgba(0,0,0,0.5)",
            fontFamily: "-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif",
          },
        }, p.subtitle));
      }
    }
    if (p.searchPrompt != null && p.searchPrompt !== "" && isDesktop()) {
      rows.push(h(MacSearchField, {
        key: "search", value: p.searchValue || "", prompt: p.searchPrompt, dark,
        onInput: (text) => sendEvent(n.edit, `search:${text}`),
      }));
    } else if (p.searchPrompt != null && p.searchPrompt !== "") {
      rows.push(h("input", {
        key: "search",
        type: "search",
        defaultValue: p.searchValue || "",
        placeholder: p.searchPrompt, className: "iso-field",
        onInput: (e) => sendEvent(n.edit, `search:${e.target.value}`),
        style: {
          margin: "0 16px 8px", padding: "7px 10px", fontSize: 15,
          border: "1px solid rgba(120,120,128,0.35)", borderRadius: 8,
          background: "rgba(120,120,128,0.08)",
          color: "inherit",
        },
      }));
    }
    if (pinned) {
      // remount per level: a push swaps the screen
      rows.push(insetContent(`content:${depth}`, kids, ownsEdgeScroll, true));
    } else {
      // The bar and title rows start below the status bar (a home-screen
      // web app draws under it); what they sit over is below it already.
      if (rows.length) rows.unshift(h("div", { key: "safe-top", style: { height: SAFE_TOP, flex: "none" } }));
      rows.push(h("div", {
        key: `content:${depth}`, // remount per level: a push swaps the screen
        style: {
          display: "flex", flexDirection: "column", flex: 1, minHeight: 0, alignSelf: "stretch",
          // Nothing pins over the content here: its edge scroll takes no
          // top inset (an enclosing bar's must not reach it).
          "--iso-inset-top": "0px",
          ...(rows.length > 1 ? { "--iso-safe-top": "0px" } : {}),
        },
      }, kids));
    }
    if (sheetActions.length) {
      rows.push(h("div", {
        key: "sheet-actions",
        // The Mac's sheet keeps its buttons below a hairline, 20pt in.
        style: {
          display: "flex", justifyContent: "flex-end", gap: 8, padding: 20, flex: "none",
          borderTop: `1px solid ${dark ? "rgba(255,255,255,0.1)" : "rgba(0,0,0,0.1)"}`,
        },
      }, sheetActions.map((action) => {
        const confirm = action.place === "confirmationAction";
        const destructive = action.place === "destructiveAction";
        // Disabled, the Mac's push button greys: the default one loses its
        // accent and both take the disabled label colour.
        const off = action.disabled;
        return h("button", {
          key: action.event, className: "iso-bar-item", disabled: off, onClick: () => sendEvent(n.edit, action.event),
          "data-iso-cancel": action.place === "cancellationAction" ? "" : undefined,
          style: {
            minWidth: 72, height: 24, padding: "0 12px", borderRadius: 6, fontSize: 13, fontWeight: confirm ? 600 : 400,
            fontFamily: SYSTEM_FONT, cursor: off ? "default" : "pointer",
            border: confirm && !off ? "none" : `1px solid ${dark ? "rgba(255,255,255,0.12)" : "rgba(0,0,0,0.12)"}`,
            background: confirm && !off ? "var(--iso-tint)" : dark ? "rgba(255,255,255,0.12)" : "#fff",
            color: off ? (dark ? "rgba(255,255,255,0.25)" : "rgba(0,0,0,0.25)") : confirm ? "#fff" : destructive ? (dark ? "#ff4245" : "#ff383c") : "inherit",
          },
        }, action.title);
      })));
    }
    return h("div", {
      key,
      "data-navstack": "1",
      style: {
        display: "flex", flexDirection: "column", flex: 1, position: "relative",
        minHeight: 0, minWidth: 0, alignSelf: "stretch", width: "100%",
        color: dark ? "rgba(255,255,255,0.92)" : "rgba(0,0,0,0.85)",
        ...(pinned ? { "--iso-inset-top": `calc(${barHeight()}px + ${SAFE_TOP})` } : {}),
      },
    }, rows);
  }

  // The Mac's search field (agent_ui's on the Mac): a capsule 36pt tall
  // inset 12pt from the column's sides, a magnifying glass, 13pt type and a
  // clear button once there is text.
  function MacSearchField({ value, prompt, dark, onInput }) {
    const [text, setText] = R.useState(value);
    const change = (next) => { setText(next); onInput(next); };
    const secondary = dark ? "rgba(235,235,245,0.6)" : "rgba(60,60,67,0.6)";
    return h("div", {
      style: {
        display: "flex", alignItems: "center", gap: 6, height: 36, boxSizing: "border-box",
        padding: "0 12px", margin: "0 12px 8px", borderRadius: 18, flex: "none",
        background: dark ? "rgba(235,235,245,0.11)" : "rgba(60,60,67,0.11)",
      },
    },
      symbolSVG(h, "magnifyingglass", 13, secondary, 500, { verticalAlign: "0", flex: "none" }),
      h("input", {
        type: "text", value: text, placeholder: prompt, "aria-label": prompt, className: "iso-field",
        onInput: (e) => change(e.target.value),
        style: {
          flex: 1, minWidth: 0, border: "none", background: "transparent", padding: 0,
          fontSize: 13, color: "inherit", fontFamily: SYSTEM_FONT,
        },
      }),
      text ? h("button", {
        "aria-label": "Clear the search", onClick: () => change(""),
        style: { border: "none", background: "none", padding: 0, cursor: "pointer", display: "inline-flex", flex: "none" },
      }, symbolSVG(h, "xmark.circle.fill", 13, secondary, 400, { verticalAlign: "0" })) : null);
  }

  // Semantic `navsplit` → three columns (240 | 340 | remainder) with
  // hairline dividers; the sidebar carries the bar tint, like a desktop
  // split view. On a COMPACT container it collapses to a single-pane drill
  // (like SwiftUI's own split view on an iPhone): a tap inside the visible
  // column advances to the next pane, the back row retreats.
  // `.tabViewStyle(.sidebarAdaptable)` (the modern Tab/TabSection form):
  // macOS semantics on the web — ALWAYS a sidebar (TabSections as groups,
  // like the navsplit sidebar column) regardless of width, with the
  // standard collapse/expand toggle at the top leading edge; collapsed,
  // the panes take the full width and the floating toggle brings it back.
  // The collapsed state persists per browser (localStorage). Labels carry
  // SF-symbol text glyphs (`glyph<i>`) mapped by the guest.
  function SidebarTabs({ n, kids }) {
    const p = n.params || {};
    const dark = p.dark === "1";
    const count = Number(p.count || 0);
    const selected = Number(p.selected || 0);
    // The page's own sidebar remembers whether it is collapsed; a guest's is
    // this renderer's alone, in memory, never the page's localStorage.
    const [collapsed, setCollapsed] = R.useState(() => {
      if (guest) return false;
      try { return localStorage.getItem("iso-sidebar-collapsed") === "1"; }
      catch (_) { return false; }
    });
    const toggle = () => setCollapsed((value) => {
      if (!guest) {
        try { localStorage.setItem("iso-sidebar-collapsed", value ? "0" : "1"); }
        catch (_) {}
      }
      return !value;
    });
    // The macOS sidebar.leading control, inline SVG (crisper than a glyph).
    const toggleButton = (extra) => h("button", {
      key: "toggle",
      title: collapsed ? "Show Sidebar" : "Hide Sidebar",
      onClick: toggle,
      style: {
        border: "none", background: "none", cursor: "pointer", padding: 6,
        borderRadius: 6, display: "flex", alignItems: "center",
        color: dark ? "rgba(255,255,255,0.55)" : "rgba(0,0,0,0.5)",
        ...extra,
      },
    }, h("svg", { width: 18, height: 16, viewBox: "0 0 18 16" },
      h("rect", { x: 0.75, y: 0.75, width: 16.5, height: 14.5, rx: 3, fill: "none", stroke: "currentColor", strokeWidth: 1.5 }),
      h("line", { x1: 6.5, y1: 1, x2: 6.5, y2: 15, stroke: "currentColor", strokeWidth: 1.5 }),
      h("rect", { x: 2, y: 3, width: 3, height: 1.6, rx: 0.8, fill: "currentColor" }),
      h("rect", { x: 2, y: 6, width: 3, height: 1.6, rx: 0.8, fill: "currentColor" })));
    const content = h("div", {
      key: "content",
      style: { display: "flex", flexDirection: "column", flex: 1, minHeight: 0, minWidth: 0, alignSelf: "stretch" },
    }, kids);
    if (collapsed) {
      return h("div", {
        style: { position: "relative", display: "flex", flexDirection: "row", flex: 1, width: "100%", minHeight: 0, alignSelf: "stretch" },
      },
        content,
        h("div", { key: "float", style: { position: "absolute", top: 8, left: 8, zIndex: 20 } },
          toggleButton({ background: dark ? "rgba(30,30,32,0.85)" : "rgba(247,247,247,0.9)", boxShadow: "0 1px 4px rgba(0,0,0,0.25)" })));
    }
    // `.tabViewCustomization`: root items (ungrouped tabs, sections) and
    // the tabs inside a section drag-reorder; the new arrangement goes to
    // the guest as "reorder:<raw>" (guest applies it and re-emits ordered
    // entries) and, when the binding is an @AppStorage, persists so it
    // survives reloads.
    //
    // Only the page's own app persists here, and under a fixed prefix so its
    // key is its own and can't name another localStorage item. A guest never
    // touches localStorage for this: its @AppStorage already keeps the
    // arrangement in the guest's own files, and the arrangement still reaches
    // it through the reorder event — so the key the guest sends can neither
    // read nor write the page's storage.
    const custom = p.custom === "1";
    const rawKey = custom ? (p.storageKey || "") : "";
    const storageKey = (!guest && rawKey) ? (ARRANGEMENT_PREFIX + rawKey) : "";
    const [dragging, setDragging] = R.useState(null);
    const [over, setOver] = R.useState(null);
    // Root items in the guest's (already arranged) order.
    const roots = [];
    for (let i = 0; i < count; i++) {
      const section = p["section" + i] || "";
      const sid = p["sid" + i] || "";
      const key = sid ? "s:" + sid : (section ? "t:" + section : "tab:" + i);
      const last = roots[roots.length - 1];
      if (last && last.key === key && (sid || section)) {
        last.tabs.push(i);
      } else {
        roots.push({
          key, section, id: (sid || section) ? sid : (p["cid" + i] || ""),
          isSection: !!(sid || section), tabs: [i],
          pinned: (sid || section) ? p["sfixed" + i] === "1" : p["fixed" + i] === "1",
        });
      }
    }
    const serialize = (rootIds, sectionOrders) => {
      const parts = [];
      if (rootIds.length) parts.push(":" + rootIds.join(","));
      for (const id of Object.keys(sectionOrders).sort()) {
        if (sectionOrders[id].length) parts.push(id + ":" + sectionOrders[id].join(","));
      }
      return parts.join(";");
    };
    const currentArrangement = () => {
      const sectionOrders = {};
      for (const r of roots) {
        if (r.isSection && r.id) sectionOrders[r.id] = r.tabs.map((i) => p["cid" + i] || "").filter(Boolean);
      }
      return { rootIds: roots.map((r) => r.id).filter(Boolean), sectionOrders };
    };
    const commit = (raw) => {
      if (storageKey) { try { localStorage.setItem(storageKey, raw); } catch (_) {} }
      sendEvent(n.edit, "reorder:" + raw);
    };
    R.useEffect(() => {
      if (!storageKey) return;
      // Move the page's own pre-prefix value to the prefixed key once, so an
      // arrangement saved before this change isn't lost (page only; a guest
      // has no storageKey here).
      try {
        if (rawKey && localStorage.getItem(storageKey) == null) {
          const old = localStorage.getItem(rawKey);
          if (old != null) { localStorage.setItem(storageKey, old); localStorage.removeItem(rawKey); }
        }
      } catch (_) {}
      let stored = null;
      try { stored = localStorage.getItem(storageKey); } catch (_) {}
      if (stored != null && stored !== (p.arrangement || "")) {
        // First mount: a persisted arrangement wins over the guest default.
        if (!SidebarTabs.synced.has(storageKey)) {
          SidebarTabs.synced.add(storageKey);
          sendEvent(n.edit, "reorder:" + stored);
          return;
        }
      }
      SidebarTabs.synced.add(storageKey);
      try { localStorage.setItem(storageKey, p.arrangement || ""); } catch (_) {}
    }, [storageKey, p.arrangement]);
    const moveWithin = (ids, fromId, toId) => {
      const list = ids.filter((id) => id !== fromId);
      const at = list.indexOf(toId);
      const before = ids.indexOf(fromId) > ids.indexOf(toId);
      list.splice(before ? at : at + 1, 0, fromId);
      return list;
    };
    const dropOn = (target) => {
      if (!dragging || dragging.kind !== target.kind || dragging.id === target.id) return;
      if (dragging.kind === "tab" && dragging.container !== target.container) return;
      const { rootIds, sectionOrders } = currentArrangement();
      if (dragging.kind === "root") {
        commit(serialize(moveWithin(rootIds, dragging.id, target.id), sectionOrders));
      } else {
        sectionOrders[dragging.container] = moveWithin(sectionOrders[dragging.container] || [], dragging.id, target.id);
        commit(serialize(rootIds, sectionOrders));
      }
    };
    const dragProps = (item) => {
      if (!custom || !item.id || item.pinned) return {};
      const token = item.kind + "/" + item.container + "/" + item.id;
      return {
        draggable: true,
        onDragStart: (e) => {
          try { e.dataTransfer.setData("text/plain", token); e.dataTransfer.effectAllowed = "move"; } catch (_) {}
          setDragging(item);
        },
        onDragEnd: () => { setDragging(null); setOver(null); },
        onDragOver: (e) => {
          if (!dragging || dragging.kind !== item.kind || (item.kind === "tab" && dragging.container !== item.container)) return;
          e.preventDefault();
          if (over !== token) setOver(token);
        },
        onDragLeave: () => { if (over === token) setOver(null); },
        onDrop: (e) => { e.preventDefault(); dropOn(item); setDragging(null); setOver(null); },
      };
    };
    const overStyle = (item) => {
      const token = item.kind + "/" + item.container + "/" + item.id;
      return over === token && dragging && dragging.id !== item.id
        ? { boxShadow: "inset 0 2px 0 var(--iso-tint)" } : {};
    };
    const rows = [];
    const tabRow = (i, item) => {
      const active = i === selected;
      const dp = dragProps(item);
      return h("button", {
        key: i,
        onClick: () => sendEvent(n.edit, String(i)),
        ...dp,
        "data-tab": p["label" + i] || "",
        style: {
          display: "flex", alignItems: "center", gap: 9, width: "calc(100% - 12px)",
          margin: "1px 6px", padding: "7px 9px", border: "none",
          cursor: dp.draggable ? "grab" : "pointer",
          borderRadius: 7, textAlign: "left", fontSize: 13.5,
          fontFamily: "-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif",
          background: active ? (dark ? "rgba(255,255,255,0.14)" : "rgba(0,0,0,0.08)") : "none",
          color: dark ? "rgba(255,255,255,0.92)" : "rgba(0,0,0,0.85)",
          opacity: dragging && dragging.kind === item.kind && dragging.id === item.id ? 0.4 : 1,
          ...overStyle(item),
        },
      },
        tabSymbol(p["symbol" + i], 15, { color: "var(--iso-tint)", width: 22, height: 17 })
          || (p["glyph" + i]
            ? h("span", { style: { fontSize: 15, width: 22, textAlign: "center", color: "var(--iso-tint)" } }, p["glyph" + i])
            : null),
        h("span", null, p["label" + i] || ""),
        // The sidebar's: a quiet number at the row's end, as the Mac's.
        p["badge" + i] ? h("span", { style: { marginLeft: "auto", opacity: 0.55 } }, p["badge" + i]) : null);
    };
    for (const root of roots) {
      if (!root.isSection) {
        rows.push(tabRow(root.tabs[0], { kind: "root", container: "", id: root.id, pinned: root.pinned }));
        continue;
      }
      const item = { kind: "root", container: "", id: root.id, pinned: root.pinned };
      const dp = dragProps(item);
      rows.push(h("div", {
        key: "s" + root.tabs[0],
        ...dp,
        "data-section": root.section,
        style: {
          padding: "14px 14px 4px", fontSize: 11, fontWeight: 600,
          textTransform: "uppercase", letterSpacing: "0.4px",
          cursor: dp.draggable ? "grab" : "default",
          color: dark ? "rgba(255,255,255,0.45)" : "rgba(0,0,0,0.45)",
          opacity: dragging && dragging.kind === "root" && dragging.id === root.id ? 0.4 : 1,
          ...overStyle(item),
        },
      }, root.section));
      for (const i of root.tabs) {
        rows.push(tabRow(i, {
          kind: "tab", container: root.id, id: p["cid" + i] || "",
          pinned: p["fixed" + i] === "1",
        }));
      }
    }
    const sidebarBg = dark ? "rgba(30,30,32,0.94)" : "rgba(247,247,247,0.94)";
    return h("div", {
      style: { display: "flex", flexDirection: "row", flex: 1, width: "100%", minHeight: 0, alignSelf: "stretch" },
    },
      h("div", {
        key: "sidebar",
        style: {
          width: 220, flex: "none", display: "flex", flexDirection: "column",
          minHeight: 0, alignSelf: "stretch", background: sidebarBg,
          overflowY: "auto",
        },
      },
        h("div", { key: "head", style: { display: "flex", padding: "6px 6px 2px" } }, toggleButton()),
        rows),
      h("div", {
        key: "d0",
        style: { width: 1, flex: "none", alignSelf: "stretch", background: dark ? "rgba(255,255,255,0.15)" : "rgba(0,0,0,0.12)" },
      }),
      content);
  }

  SidebarTabs.synced = new Set();

  // The compact split's "go back" for the visible pane's own navigation bar
  // (set while the pane renders; navStack shows it as the bar's Back when the
  // pane's stack is at its root).
  let currentSplitBack = null;
  // At regular width, the split column being drawn and its sidebar toggle,
  // for the navigation bar at the column's root: the Mac's window chrome
  // (the toggle at the top of the sidebar, or of the detail while the
  // sidebar is hidden; no title over the sidebar; the detail's title at its
  // leading edge). Taken by the outermost navigation stack in the column.
  let currentDesktopColumn = null;
  // The same, by the stack's node: a stack a component draws later (inside
  // an inspector's row, say) still finds its column.
  const desktopColumnStacks = new WeakMap();
  // A column's outermost navigation stack: the first, depth first.
  function columnRootStack(node, depth = 0) {
    if (!node || depth > 16) return null;
    if (node.k === "hostView" && node.view === "navstack") return node;
    for (const child of node.ch || []) {
      const found = columnRootStack(child, depth + 1);
      if (found) return found;
    }
    return null;
  }

  function NavSplit({ dark, kids, nodes, preferredPane, compactTick, edit, sidebarWidth, contentWidth, visibility }) {
    // `preferredCompactColumn`: the compact presentation starts on the
    // guest's preferred column and reports pane changes back so the app's
    // binding tracks ("compact:<column>" on the navsplit's event channel).
    // Two-column splits (sidebar + detail, no content child) have one fewer
    // pane; the preferred column clamps into range.
    const paneCount = kids.length;
    const paneNames = paneCount === 2 ? ["sidebar", "detail"] : ["sidebar", "content", "detail"];
    const lastPane = paneCount - 1;
    const [pane, setPaneState] = R.useState(Math.min(preferredPane ?? 0, lastPane));
    const setPane = (next) => {
      // ":back" when the pane went back: the guest clears the selections
      // past it, as SwiftUI's compact split does.
      if (edit) sendEvent(edit, "compact:" + paneNames[next] + (next < pane ? ":back" : ""));
      setPaneState(next);
    };
    // The guest asks to advance when a column's List selection changes (a
    // row tap or a programmatic selection) — SwiftUI's phone behavior.
    const lastTick = R.useRef(compactTick);
    R.useEffect(() => {
      if (compactTick !== lastTick.current) {
        lastTick.current = compactTick;
        if (preferredPane != null) setPaneState(Math.min(preferredPane, lastPane));
      }
    }, [compactTick]);
    const compact = window.innerWidth < 700;
    // The sidebar toggle (regular width): hidden is `.detailOnly`, and the
    // app's `columnVisibility` binding follows ("visibility:<name>").
    const [collapsed, setCollapsed] = R.useState(visibility === "detailOnly");
    R.useEffect(() => { setCollapsed(visibility === "detailOnly"); }, [visibility]);
    const toggleSidebar = () => {
      const next = !collapsed;
      setCollapsed(next);
      if (edit) sendEvent(edit, `visibility:${next ? "detailOnly" : "all"}`);
    };
    const desk = (name, index, toggle) => h(SplitColumn, { key: "column", node: nodes[index], column: name, toggle });
    const divider = (k) => h("div", {
      key: k,
      style: { width: 1, flex: "none", alignSelf: "stretch", background: dark ? "rgba(255,255,255,0.15)" : "rgba(0,0,0,0.12)" },
    });
    const column = (k, width, kid, background, extra) => h("div", {
      key: k,
      "data-iso-column": k,
      ...extra,
      style: {
        width, flex: width == null ? 1 : "none",
        minWidth: width == null ? 0 : undefined,
        display: "flex", flexDirection: "column", minHeight: 0,
        // A content-sized column root sits in the middle (SwiftUI centres a
        // detail view that is not greedy); greedy roots still stretch.
        alignItems: "center", justifyContent: "center",
        alignSelf: "stretch", background,
      },
    }, kid);
    const sidebarBg = dark ? "rgba(30,30,32,0.94)" : "rgba(247,247,247,0.94)";
    if (!compact) {
      // The Mac's sidebar: a panel floating 8pt inside the window, rounded,
      // a shade apart from the window it sits on, no divider beside it.
      const floating = (k, width, kid) => h("div", {
        key: k,
        "data-iso-column": k,
        style: {
          width, flex: "none", display: "flex", flexDirection: "column", minHeight: 0, alignSelf: "stretch",
          margin: "8px 0 8px 8px", borderRadius: 14, overflow: "hidden", boxSizing: "border-box",
          background: dark ? MAC_DARK_SIDEBAR : "rgba(246,246,246,0.96)",
          border: `1px solid ${dark ? "rgba(255,255,255,0.09)" : "rgba(0,0,0,0.08)"}`,
        },
      }, kid);
      const page = dark ? MAC_DARK_PAGE : undefined;
      // `columnVisibility` at regular width: `.detailOnly` shows the detail
      // alone, `.doubleColumn` drops a three-column split's sidebar; `.all`
      // / automatic show every column. The sidebar's toggle (the Mac's) sits
      // in the bar at the top of the sidebar, or of the detail while the
      // sidebar is hidden.
      const detailOnly = collapsed;
      const hideSidebar = detailOnly || (visibility === "doubleColumn" && paneCount === 3);
      const row = { display: "flex", flexDirection: "row", flex: 1, width: "100%", minHeight: 0, alignSelf: "stretch" };
      if (paneCount === 2) {
        return h("div", { style: { ...row, background: page } },
          hideSidebar ? null : floating("sidebar", sidebarWidth, desk("sidebar", 0, toggleSidebar)),
          column("detail", null, desk("detail", 1, hideSidebar ? toggleSidebar : null), page));
      }
      return h("div", { style: { ...row, background: page } },
        hideSidebar ? null : floating("sidebar", sidebarWidth, desk("sidebar", 0, toggleSidebar)),
        detailOnly ? null : column("content", contentWidth, desk("content", 1, hideSidebar ? toggleSidebar : null), page),
        detailOnly ? null : divider("d1"),
        column("detail", null, desk("detail", 2, detailOnly ? toggleSidebar : null), page));
    }
    // Compact: pane 0 = sidebar, 1 = content, 2 = detail. The guest advances
    // the pane on selection changes; Back retreats — drawn in the pane's
    // own navigation bar when it has one (a `SplitBackBar` row otherwise).
    // A compact pane sits on its content's ground, as iOS's do: an
    // inset-grouped list's or a Form's grouped grey, the page's white (or
    // black) behind anything else (a conversation).
    // The column has the place it has at regular width (this row, its own
    // box, its SplitColumn), so a window that gets narrow or wide keeps what
    // is on it: a web page or a map there would start again.
    const name = paneNames[pane];
    return h("div", {
      style: { display: "flex", flexDirection: "column", flex: 1, width: "100%", minHeight: 0, alignSelf: "stretch" },
    }, h("div", {
      key: name,
      style: {
        flex: 1, minWidth: 0, display: "flex", flexDirection: "column", minHeight: 0,
        alignSelf: "stretch", width: "100%", background: paneGround(nodes[pane], dark),
      },
    }, h(SplitColumn, { key: "column", node: nodes[pane], column: name, compact: true, onBack: pane > 0 ? () => setPane(pane - 1) : null })));
  }

  // A split's column, rendered here (not the eagerly rendered kid) so the
  // navigation stack at its root sees which column it is at regular width,
  // and the split's Back on a phone. Both have it as the same element.
  function SplitColumn({ node, column, toggle, compact, onBack }) {
    if (!node) return null;
    const kid = compact ? compactPane(node, column, onBack) : desktopColumn(node, column, toggle);
    // The rendered kid is an element whose own children may render later, so
    // whether a navigation stack took the Back is only known now; the row
    // above it shows when the pane has none at its root (see navStack).
    const back = compact && onBack && !paneHasNavStack(kid) ? h("button", {
      key: "back", type: "button", "aria-label": "Back",
      onClick: onBack,
      style: {
        border: "none", background: "none", textAlign: "left", padding: "10px 14px", color: "var(--iso-tint)", cursor: "pointer",
        fontSize: 16, flex: "none",
        fontFamily: "-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif",
      },
    }, "‹ Back") : null;
    return h(R.Fragment, null, back, kid);
  }

  function desktopColumn(node, column, toggle) {
    const previous = currentDesktopColumn;
    currentDesktopColumn = { column, toggle, taken: false, node };
    const stack = columnRootStack(node);
    if (stack) desktopColumnStacks.set(stack, currentDesktopColumn);
    // Found by its node, whenever it renders (renderChild).
    currentDesktopColumn.rooted = !!stack;
    // The sidebar's lists are the sidebar's (as the split's first child is
    // when rendered in place).
    if (column === "sidebar") inSidebar++;
    try {
      return render(node, `${column}:${node.k}${node.view || ""}`, "v");
    } finally {
      currentDesktopColumn = previous;
      if (column === "sidebar") inSidebar--;
    }
  }

  function compactPane(node, column, onBack) {
    const previous = currentSplitBack;
    currentSplitBack = onBack ? { back: onBack } : null;
    try {
      return render(node, `${column}:${node.k}${node.view || ""}`, "v");
    } finally {
      currentSplitBack = previous;
    }
  }

  // Whether a rendered pane's element tree starts (within a few wrapper
  // levels) with a navstack — its bar can host the split's Back.
  function paneHasNavStack(element) {
    let node = element;
    for (let depth = 0; node && depth < 6; depth++) {
      // A child behind its memo: what it renders to.
      if (node.type === NodeView) node = renderNodeView(node.props);
      if (!node) break;
      const props = node.props || {};
      if (props["data-navstack"]) return true;
      const children = props.children;
      if (Array.isArray(children)) node = children.find((c) => c && c.props);
      else node = children && children.props ? children : null;
    }
    return false;
  }

  function navSplit(n, key, kids) {
    const p = n.params || {};
    const preferred = p.columns === "2"
      ? { sidebar: 0, content: 0, detail: 1 }[p.compact]
      : { sidebar: 0, content: 1, detail: 2 }[p.compact];
    return h(NavSplit, {
      key, dark: p.dark === "1", kids, nodes: n.ch || [],
      preferredPane: preferred, compactTick: p.compactTick, edit: n.edit, visibility: p.visibility,
      // `.navigationSplitViewColumnWidth` hints (sidebarWidth/contentWidth).
      sidebarWidth: Number(p.sidebarWidth) || 240,
      contentWidth: Number(p.contentWidth) || 340,
    });
  }

  // Pointer-drag state for the `map` host view (one pointer pans at a time).
  const mapDrag = { active: false, x: 0, y: 0 };

  // A scroll pinned to its bottom edge (`.defaultScrollAnchor(.bottom)`):
  // GeometryReader measurement: observe the wrapper div's border-box and
  // send each size the host lays out to the guest (deduped per element; a
  // same-size re-report after a remount is harmless — the guest's rebuild is
  // identical, the patch is empty, and the observer quiesces). Sizes are CSS
  // pixels — the same logical points the guest's canvas size uses.
  // `ViewThatFits`: the box's children are the candidates; it shows the
  // first whose ideal (max-content) size fits along the axes given ("h",
  // "v", "hv"), else the last, and is that view's size, as SwiftUI's is.
  // What it is offered is read from its parent: the parent's content box
  // (a column, a frame's box), less its siblings and gaps along a row's
  // axis. Before each paint, and whenever the parent or the shown view
  // changes size, each candidate but the last is measured at its ideal
  // size; the chosen one's slot is `display: contents` (it lays out as the
  // box's own child), the others' `display: none`.
  function FitsBox({ divProps, axes, parentAxis, grows, children }) {
    const ref = R.useRef(null);
    const kids = R.Children.toArray(children);
    const [chosen, setChosen] = R.useState(kids.length - 1);
    const horizontal = axes.includes("h"), vertical = axes.includes("v");
    R.useLayoutEffect(() => {
      const box = ref.current;
      const parent = box && box.parentElement;
      if (!box || !parent) return undefined;
      const offered = () => {
        const cs = getComputedStyle(parent);
        let width = parent.clientWidth - parseFloat(cs.paddingLeft || 0) - parseFloat(cs.paddingRight || 0);
        let height = parent.clientHeight - parseFloat(cs.paddingTop || 0) - parseFloat(cs.paddingBottom || 0);
        const others = [...parent.children].filter((c) => c !== box && getComputedStyle(c).position !== "absolute");
        if (parentAxis === "h") {
          width -= others.reduce((sum, c) => sum + c.getBoundingClientRect().width, 0) + (parseFloat(cs.columnGap) || 0) * others.length;
        } else if (parentAxis === "v") {
          height -= others.reduce((sum, c) => sum + c.getBoundingClientRect().height, 0) + (parseFloat(cs.rowGap) || 0) * others.length;
        }
        return { width, height };
      };
      const choose = () => {
        const { width, height } = offered();
        const slots = box.children;
        let pick = slots.length - 1;
        for (let i = 0; i < slots.length - 1; i++) {
          const slot = slots[i];
          const saved = slot.style.cssText;
          slot.style.cssText = "display:flex;flex-direction:column;position:absolute;visibility:hidden;pointer-events:none;left:0;top:0;"
            + (horizontal ? "width:max-content;" : `width:${width}px;`) + (vertical ? "height:max-content;" : "");
          const r = slot.getBoundingClientRect();
          slot.style.cssText = saved;
          if ((!horizontal || r.width <= width + 0.5) && (!vertical || r.height <= height + 0.5)) { pick = i; break; }
        }
        setChosen((was) => (was === pick ? was : pick));
      };
      choose();
      const observer = typeof ResizeObserver === "undefined" ? null : new ResizeObserver(() => choose());
      if (observer) {
        observer.observe(parent);
        for (const slot of box.children) if (slot.firstElementChild) observer.observe(slot.firstElementChild);
      }
      return () => { if (observer) observer.disconnect(); };
    });
    const shown = Math.min(chosen, kids.length - 1);
    const style = { ...divProps.style, position: divProps.style.position || "relative" };
    // Within what it is offered (a carousel chosen is no wider), and greedy
    // as the view shown is (render's rules for a greedy node).
    if (horizontal && style.maxWidth == null) style.maxWidth = "100%";
    const [growW, growH] = (grows || [])[shown] || [false, false];
    if ((parentAxis === "v" && growH) || (parentAxis === "h" && growW)) { style.flexGrow = 1; style.minHeight = 0; style.minWidth = 0; }
    if ((parentAxis === "v" && growW) || (parentAxis === "h" && growH)) style.alignSelf = "stretch";
    if (parentAxis === "z") { if (growW) style.width = "100%"; if (growH) style.height = "100%"; }
    return h("div", { ...divProps, ref, style }, kids.map((kid, i) =>
      h("div", { key: `fits${i}`, "data-iso-fits": i === shown ? "shown" : "", style: { display: i === shown ? "contents" : "none" } }, kid)));
  }

  // An overlay's layer whose view floats above the screen's chrome (an
  // alignment guide moved it out of the box: a menu floated above a
  // composer). The bars are layers above the content, which nothing inside
  // the content can rise past, so the view is drawn in a layer of its own at
  // the root (as a sheet at regular width is), fixed at the overlay's place:
  // an empty anchor where the layer would be follows the page as it lays
  // out, resizes or scrolls. Its own box takes no pointer events; the view
  // takes them (above the bars, as a context menu does), below a sheet.
  function FloatingLayer({ zIndex, alignItems, justifyContent, growW, growH, children }) {
    const anchor = R.useRef(null);
    const [rect, setRect] = R.useState(null);
    R.useLayoutEffect(() => {
      const el = anchor.current;
      if (!el) return undefined;
      let frame = 0;
      const place = () => {
        const r = el.getBoundingClientRect();
        setRect((was) => (was && was.left === r.left && was.top === r.top && was.width === r.width && was.height === r.height)
          ? was : { left: r.left, top: r.top, width: r.width, height: r.height });
      };
      place();
      const observer = typeof ResizeObserver === "undefined" ? null : new ResizeObserver(place);
      if (observer) observer.observe(el);
      const moved = () => { cancelAnimationFrame(frame); frame = requestAnimationFrame(place); };
      window.addEventListener("resize", moved);
      window.addEventListener("scroll", moved, true);
      return () => {
        if (observer) observer.disconnect();
        cancelAnimationFrame(frame);
        window.removeEventListener("resize", moved);
        window.removeEventListener("scroll", moved, true);
      };
    }, []);
    return h(R.Fragment, null,
      h("div", { ref: anchor, style: { position: "absolute", inset: 0, pointerEvents: "none", visibility: "hidden" } }),
      rect ? RD.createPortal(h("div", {
        style: { position: "fixed", left: rect.left, top: rect.top, width: rect.width, height: rect.height, zIndex,
                 display: "flex", alignItems, justifyContent, pointerEvents: "none" },
      }, h("div", {
        style: { pointerEvents: HITS, display: "flex", flexDirection: "column", minWidth: 0, minHeight: 0,
                 // Offered the box's size, as in place: a greedy view, or
                 // one capped by `.frame(maxWidth:)`, takes it (up to its
                 // cap) rather than its content's.
                 width: growW ? "100%" : undefined, height: growH ? "100%" : undefined,
                 alignItems: justifyContent },
      }, children)), container) : null);
  }

  function GeometryBox({ divProps, geoId, children }) {
    const ref = R.useRef(null);
    const lastSent = R.useRef("");
    R.useLayoutEffect(() => {
      const el = ref.current;
      if (!el) return undefined;
      const edge = el.querySelector("[data-edge-scroll]");
      const report = () => {
        let w = el.clientWidth;
        let h2 = el.clientHeight;
        if (edge) {
          // The box holds the screen's edge scroll: what the reader
          // measures is the region between the bars (the safe area), as
          // SwiftUI reports it, not the scroll's full extent.
          const cs = getComputedStyle(edge);
          w = edge.clientWidth - (parseFloat(cs.paddingLeft) || 0) - (parseFloat(cs.paddingRight) || 0);
          h2 = edge.clientHeight - (parseFloat(cs.paddingTop) || 0) - (parseFloat(cs.paddingBottom) || 0);
        }
        w = Math.round(w);
        h2 = Math.round(h2);
        if (w <= 0 || h2 <= 0) return;
        // And where it is in the window, for `frame(in: .global)`: measured
        // when it or the window changes size (a phone's keyboard moves the
        // visual viewport), not as a scroll moves it, so a reader in a
        // scrolled list is not rebuilt on every frame of a scroll.
        const place = el.getBoundingClientRect();
        const value = `${w}x${h2}@${Math.round(place.left)},${Math.round(place.top)}`;
        if (lastSent.current === value) return;
        lastSent.current = value;
        sendEvent(geoId, value);
      };
      report();
      const observer = new ResizeObserver(report);
      if (edge) observer.observe(edge);
      observer.observe(el);
      window.addEventListener("resize", report);
      if (window.visualViewport) window.visualViewport.addEventListener("resize", report);
      return () => {
        observer.disconnect();
        window.removeEventListener("resize", report);
        if (window.visualViewport) window.visualViewport.removeEventListener("resize", report);
      };
    }, [geoId]);
    return h("div", { ...divProps, ref }, children);
  }

  // An app's own shape whose path depends on its size (a fixed radius, an
  // arc of a set size): its box reports the size it is laid out at
  // ("<w>x<h>" in points, to a tenth, on the shape's `.pathsize` id) and
  // draws nothing until a path asked in a size comes back (`pathFor`), not
  // the unit square's stretched to the box. While the box is resized, the last
  // such path stays, stretched, until the one asked in the new size.
  function pathSizeKey(w, h) { return `${w.toFixed(1)}x${h.toFixed(1)}`; }
  function PathSizeBox({ divProps, sizeId, pathFor, drawn, children }) {
    const ref = R.useRef(null);
    const lastSent = R.useRef("");
    R.useLayoutEffect(() => {
      const el = ref.current;
      if (!el) return undefined;
      const report = () => {
        const box = el.getBoundingClientRect();
        if (box.width <= 0 || box.height <= 0) return;
        const value = pathSizeKey(box.width, box.height);
        if (lastSent.current === value) return;
        lastSent.current = value;
        sendEvent(sizeId, value);
      };
      report();
      const observer = new ResizeObserver(report);
      observer.observe(el);
      return () => observer.disconnect();
    }, [sizeId]);
    return h("div", { ...divProps, ref }, pathFor ? drawn : null, ...children);
  }

  // starts at the newest content and follows growth while the user is at the
  // bottom; scrolling up unpins until they return (within a small slop).
  // Edge insets (docs/renderer_layers.md, "bars"): a navigation bar and a
  // `.safeAreaInset` bar are translucent chrome pinned to the edges of the
  // screen they belong to, and the screen's outermost vertical scroll flows
  // beneath them with content insets — the iOS shape — so its content can
  // always reach the top and bottom. The insets travel as CSS variables
  // (`--iso-inset-top/bottom`) from the chrome's container to the scroll,
  // which consumes them as padding and zeroes them for its descendants.
  // Content that is not a scroll is simply laid out inside the insets.
  // A video's URL as the browser can load it: a file of the guest's
  // (`file:///tmp/…`, a recording it downloaded) from its bytes, as a blob
  // URL kept for the page's life; any other URL as it is.
  const fileURLs = new Map();
  function playableURL(url) {
    if (!url || !url.startsWith("file://") || !readFile) return url;
    if (fileURLs.has(url)) return fileURLs.get(url);
    const path = decodeURIComponent(new URL(url).pathname);
    const bytes = readFile(path);
    if (!bytes) return url;
    const type = /\.webm$/i.test(path) ? "video/webm" : /\.mov$/i.test(path) ? "video/quicktime" : "video/mp4";
    const blob = URL.createObjectURL(new Blob([bytes], { type }));
    fileURLs.set(url, blob);
    return blob;
  }

  // How many split-view sidebar columns enclose the rows being rendered.
  let inSidebar = 0;
  // What the shared styling (render_style.js) reads of the walk's place.
  const styleCtx = { get inSidebar() { return inSidebar; } };
  const baseStyle = (n) => styleBase(n, styleCtx);
  const fillCSS = (n) => styleFill(n, styleCtx);
  const namedFillCSS = (name, color) => styleNamedFill(name, color, styleCtx);
  // Document scrolling (a phone-width page, opted in with `documentScroll`):
  // the screen's edge scroll is the page's own scroll, as a web page's is —
  // the browser scrolls the document (its bars collapse, content runs under
  // them and behind the keyboard), and the screen's chrome is fixed over it.
  // Presentations (sheets) keep scrolling inside themselves.
  let presentationDepth = 0;
  // The page is 0, what is presented over it 1, over that 2: each above all
  // of the one below, whatever `.zIndex` a view there has (`renderPage`).
  let presentationLevel = 0;
  const presentedZ = (above = 0) => presentationLevel ? 1000000 + presentationLevel * 100 + above : null;
  // Whether the innermost of them is a sheet, not a cover, which is a screen.
  let inSheet = false;
  const inSheetBar = () => inSheet && !isDesktop();
  /// The navigation bar's row, below the safe area.
  const barHeight = () => inSheetBar() ? 70 : 52;
  const docScroll = () => documentScroll && !isDesktop() && presentationDepth === 0;
  // Where each document-scrolled screen was, by its scroll's identity, so
  // moving between screens (they share the page's one scroll) comes back.
  const documentScrollPositions = new Map();
  // The list idiom the rows being rendered belong to ("insetGrouped" while
  // a compact list's rows render, as on an iPhone; "sidebar" in a wide
  // split view's sidebar column; plain rows otherwise).
  let currentListStyle = null;
  // `.listRowSeparator(.hidden)`: no lines between the rows of this list.
  let currentListSeparators = true;
  // `\.defaultMinListRowHeight` on this list when it is not the platform's
  // 44 (its "minRowHeight"): the least a row is tall.
  let currentListMinRowHeight = null;
  const INSET_TOP = "var(--iso-inset-top, 0px)";
  // The top safe area a pinned bar reaches into: the screen's (the status
  // bar), except in a sheet, whose top edge is below it.
  const SAFE_TOP = "var(--iso-safe-top, env(safe-area-inset-top, 0px))";
  const INSET_BOTTOM = "var(--iso-inset-bottom, 0px)";
  const edgeScrolls = new WeakSet();
  // Custom properties resolve on the element that declares them, so a box
  // that pads itself by the insets zeroes them for its descendants one
  // level down (a box-less wrapper).
  const insetsEnd = (key, kids) => h("div", {
    key, style: { display: "contents", "--iso-inset-top": "0px", "--iso-inset-bottom": "0px" },
  }, kids);
  // The outermost vertical scroll a screen's content reaches through plain
  // wrappers (boxes, single-child columns, the content side of an inset
  // stack), or null when the content is not a scroll.
  function edgeScroll(n) {
    let node = n;
    // (Deep enough for a screen's modifiers: see ComposeRenderer's.)
    for (let depth = 0; node && depth < 32; depth++) {
      if (node.k === "scroll") return node.axis === "h" ? null : node;
      const p = node.params || {};
      // `.background` / `.overlay` layers ride alongside the content.
      const ch = (node.ch || []).filter((c) => !(c.params && c.params.layer));
      if (node.k === "stack" && p.inset) { node = ch[p.inset === "top" ? 1 : 0]; continue; }
      // A ZStack of a backdrop (a colour or shape filling the screen) and
      // the content: the backdrop sits under the chrome with the rest.
      if (node.k === "stack" && node.axis === "z") {
        const content = ch.filter((c) => c.k !== "shape" && c.k !== "gradient");
        if (content.length !== 1) return null;
        node = content[0];
        continue;
      }
      if (node.k === "box" || (node.k === "stack" && node.axis === "v")) {
        if (ch.length !== 1) return null;
        node = ch[0];
        continue;
      }
      return null;
    }
    return null;
  }
  // Whether a navstack's chrome is only the 44pt bar (no large title, no
  // search field): then the bar pins over the content.
  function navStackBarOnly(n) {
    const p = n.params || {};
    return (p.displayMode === "inline" || !p.title) && (p.searchPrompt == null || p.searchPrompt === "");
  }
  // The content side of pinned chrome: fills the container; unless its
  // content is an edge scroll (which takes the insets as padding), the
  // insets become the content's own padding.
  function insetContent(key, kids, hasEdgeScroll, belowTopChrome) {
    const style = {
      display: "flex", flexDirection: "column", flex: 1, minHeight: 0, minWidth: 0,
      alignSelf: "stretch", width: "100%", position: "relative", boxSizing: "border-box",
      // Chrome at the top took the status bar's safe area.
      ...(belowTopChrome ? { "--iso-safe-top": "0px" } : {}),
    };
    if (!hasEdgeScroll) {
      style.paddingTop = INSET_TOP;
      style.paddingBottom = INSET_BOTTOM;
      return h("div", { key, style }, insetsEnd("insets-end", kids));
    }
    return h("div", { key, style }, kids);
  }
  // `.safeAreaInset(edge: .bottom/.top)`: the inset is chrome pinned at
  // that edge (translucent, extending into the device's safe area); its
  // measured height is the inset the content beneath it flows under. A top
  // one is below the chrome it is in already (a navigation bar), whose inset
  // is `--iso-inset-outer` here, and adds its own to that for the content.
  function InsetStack({ n, style, kids, edge, hasEdgeScroll, fixed }) {
    const ref = R.useRef(null);
    const barRef = R.useRef(null);
    R.useLayoutEffect(() => {
      const container = ref.current, bar = barRef.current;
      // Document-scrolled, the bar is in the page's flow (sticky): no inset.
      if (!container || !bar || fixed) return undefined;
      const apply = () => {
        const { height } = bar.getBoundingClientRect();
        if (edge === "top") container.childNodes[0].style.setProperty("--iso-inset-top", `calc(var(--iso-inset-outer, 0px) + ${height}px)`);
        else container.style.setProperty("--iso-inset-bottom", `${height}px`);
        // The scroll's inset changed without the scroll or its rows changing
        // size (the keyboard came up under a composer): a scroll pinned to
        // its end takes the end again, after the new inset.
        window.dispatchEvent(new Event("iso-insets"));
      };
      apply();
      if (typeof ResizeObserver === "undefined") return undefined;
      const observer = new ResizeObserver(apply);
      // Its border box: the keyboard coming up grows the bar's bottom padding
      // (it sits on the keyboard), which a content-box observer never sees,
      // and the scroll's inset stayed short of the keyboard.
      observer.observe(bar, { box: "border-box" });
      return () => observer.disconnect();
    }, [edge, fixed]);
    const contentIndex = edge === "top" ? 1 : 0;
    const insetIndex = edge === "top" ? 0 : 1;
    const bar = h("div", {
      key: "inset",
      ref: barRef,
      ...(fixed ? { "data-iso-inset-bar": edge } : {}),
      style: {
        // On a document-scrolled page the bar is in the page's flow, after
        // (or before) the content, and sticks to the viewport's edge as the
        // page scrolls; at the page's end it rests there, and a focused
        // field in it is scrolled above the keyboard by the browser itself.
        position: fixed ? "sticky" : "absolute", left: 0, right: 0, zIndex: 5,
        ...(edge === "top" ? { top: fixed ? INSET_TOP : "var(--iso-inset-outer, 0px)" } : { bottom: 0 }),
        display: "flex", flexDirection: "column", alignItems: "stretch",
        boxSizing: "border-box",
        // The bottom one sits on the keyboard when it is up (the surface
        // pads the keyboard's height; this stack reaches down into it).
        [edge === "top" ? "paddingTop" : "paddingBottom"]: edge === "top"
          ? SAFE_TOP
          : "calc(var(--iso-keyboard, 0px) + var(--iso-safe-bottom, env(safe-area-inset-bottom, 0px)))",
        // No fill of its own: as on iOS, the inset's content draws what it
        // wants (a composer pill), and the scroll shows through around it.
      },
    }, kids[insetIndex]);
    if (fixed) {
      // As tall as the content plus the bar (not the viewport): the page
      // scrolls through it, with the bar stuck to the viewport's edge. At
      // least the viewport's height, so a short screen's bar still sits at
      // the bottom.
      const content = h("div", { key: "content", style: { display: "flex", flexDirection: "column", flex: "1 0 auto", minWidth: 0, width: "100%", "--iso-inset-bottom": "0px" } }, kids[contentIndex]);
      return h("div", {
        ref,
        style: {
          ...style, flex: "none", height: "auto", minHeight: "100%", display: "flex", flexDirection: "column",
          position: "relative", minWidth: 0, alignSelf: "stretch",
        },
      }, edge === "top" ? [bar, content] : [content, bar]);
    }
    return h("div", {
      ref,
      style: {
        ...style, display: "flex", flexDirection: "column", position: "relative", minHeight: 0, minWidth: 0,
        ...(edge === "bottom" ? { marginBottom: "calc(-1 * var(--iso-keyboard, 0px))" } : { "--iso-inset-outer": INSET_TOP }),
      },
    }, insetContent("content", kids[contentIndex], hasEdgeScroll, edge === "top"), bar);
  }

  // A document-scrolled page's visible bottom: the window's, or the top of
  // a bottom `.safeAreaInset` bar stuck over it.
  function documentVisibleBottom() {
    let bottom = window.innerHeight;
    for (const bar of container.querySelectorAll('[data-iso-inset-bar="bottom"]')) {
      if (rendererOf(bar) !== self) continue;
      const r = bar.getBoundingClientRect();
      if (r.height > 0) bottom = Math.min(bottom, r.top);
    }
    return bottom;
  }

  // `ScrollViewProxy.scrollTo(id, anchor:)`: the core sends the latest
  // request ("id|tick|anchor") to every scroll; the one holding a view with
  // that id brings it to the anchor, once per request, after the render
  // that carries it has laid out.
  function applyScrollRequest(el, request, applied, doc) {
    if (!el || !request) return;
    const [target, tick, anchor] = request.split("|");
    if (applied.current === tick) return;
    const escaped = window.CSS && CSS.escape ? CSS.escape(target) : target.replace(/"/g, '\\"');
    const node = el.querySelector(`[data-vid="${escaped}"]`);
    if (!node) return;
    applied.current = tick;
    // Measured against what is visible: inside the scroll padding the
    // chrome over the scroll reserves (a bar, the composer), as iOS measures
    // inside the content insets.
    const cs = getComputedStyle(el);
    // A document-scrolled screen is measured against the window.
    // Its bottom bar (a composer) is in the page's flow, not an inset: what
    // is visible ends where the bar begins.
    const outer = doc ? { top: 0, bottom: documentVisibleBottom() } : el.getBoundingClientRect();
    const box = { top: outer.top + (parseFloat(cs.scrollPaddingTop) || 0), bottom: outer.bottom - (parseFloat(cs.scrollPaddingBottom) || 0) };
    box.height = box.bottom - box.top;
    const r = node.getBoundingClientRect();
    let delta;
    if (anchor === "bottom") delta = r.bottom - box.bottom;
    else if (anchor === "top") delta = r.top - box.top;
    else if (anchor === "center") delta = (r.top + r.height / 2) - (box.top + box.height / 2);
    else delta = r.top < box.top ? r.top - box.top : (r.bottom > box.bottom ? r.bottom - box.bottom : 0);
    if (doc) window.scrollBy(0, delta);
    else el.scrollTop += delta;
  }

  // A lazy List: report the rows on screen ("first,last" among the list's
  // cells) after each render and as it scrolls, so the guest builds the
  // rows around them.
  // `rows` is the row count of the build these cells came from, echoed back
  // so the guest can tell a report about rows it has since replaced (a
  // thread's loading rows, reported after its transcript arrived).
  function useListWindow(ref, windowId, doc, rows) {
    const reported = R.useRef("");
    const pending = R.useRef(false);
    const rowsRef = R.useRef(rows);
    rowsRef.current = rows;
    const report = () => {
      const el = ref.current;
      if (!el || !windowId) return;
      const cells = [...el.querySelectorAll("[data-iso-cell]")].filter((c) => c.closest("[data-iso-scroll]") === el);
      if (!cells.length) return;
      const box = doc ? { top: 0, bottom: window.innerHeight } : el.getBoundingClientRect();
      // Binary search: the first cell reaching below the top, the last
      // starting above the bottom.
      const firstBelow = (y) => {
        let lo = 0, hi = cells.length - 1, found = cells.length - 1;
        while (lo <= hi) {
          const mid = (lo + hi) >> 1;
          if (cells[mid].getBoundingClientRect().bottom > y) { found = mid; hi = mid - 1; } else lo = mid + 1;
        }
        return found;
      };
      const first = firstBelow(box.top);
      const last = Math.max(first, firstBelow(box.bottom));
      const value = rowsRef.current != null ? `${first},${last},${rowsRef.current}` : `${first},${last}`;
      if (value !== reported.current) { reported.current = value; sendEvent(windowId, value); }
    };
    R.useLayoutEffect(report);
    return () => {
      if (pending.current) return;
      pending.current = true;
      requestAnimationFrame(() => { pending.current = false; report(); });
    };
  }

  // `onScrollPhaseChange`: a browser says that a scroll moved, not why, so
  // the phase is read from the reader's input around it. A scroll while a
  // finger, the pointer (the scroll bar), the wheel or a key drives it is
  // "interacting"; one after the finger lifts is the coast ("decelerating");
  // quiet for 150 ms (or `scrollend`) with nothing held is "idle". A scroll
  // with none of those is the renderer's own (a pin to the bottom, a
  // `scrollTo`, both instant) and is not reported, as SwiftUI reports none
  // for a scroll that is not animated.
  function useScrollPhase(ref, phaseId, doc) {
    R.useEffect(() => {
      const el = ref.current;
      if (!phaseId || !el) return undefined;
      const target = doc ? window : el;
      let phase = "idle", touching = false, pressing = false, wheelAt = -1e9, keyAt = -1e9, timer = 0;
      const report = (next) => {
        if (next === phase) return;
        phase = next;
        sendEvent(phaseId, next);
      };
      const settle = () => {
        clearTimeout(timer);
        timer = 0;
        if (!touching && !pressing) report("idle");
      };
      const onScroll = () => {
        const now = performance.now();
        if (touching || pressing || now - wheelAt < 200 || now - keyAt < 600) report("interacting");
        else if (phase === "interacting" || phase === "decelerating") report("decelerating");
        else return;
        clearTimeout(timer);
        timer = setTimeout(settle, 150);
      };
      const onTouchStart = () => { touching = true; };
      const onTouchEnd = (e) => {
        if (e.touches && e.touches.length) return;
        touching = false;
        clearTimeout(timer);
        timer = setTimeout(settle, 150);
      };
      // The scroll bar (or the scroll's own empty area) under the pointer.
      const onPointerDown = (e) => { if (e.pointerType === "mouse" && e.target === el) pressing = true; };
      const onPointerUp = () => {
        if (!pressing) return;
        pressing = false;
        clearTimeout(timer);
        timer = setTimeout(settle, 150);
      };
      const onWheel = () => { wheelAt = performance.now(); };
      const onKey = (e) => { if (doc || el.contains(e.target)) keyAt = performance.now(); };
      const onScrollEnd = () => { if (!touching && !pressing && phase !== "idle") settle(); };
      target.addEventListener("scroll", onScroll, { passive: true });
      target.addEventListener("scrollend", onScrollEnd);
      el.addEventListener("touchstart", onTouchStart, { passive: true });
      window.addEventListener("touchend", onTouchEnd, { passive: true });
      window.addEventListener("touchcancel", onTouchEnd, { passive: true });
      el.addEventListener("pointerdown", onPointerDown);
      window.addEventListener("pointerup", onPointerUp);
      target.addEventListener("wheel", onWheel, { passive: true });
      window.addEventListener("keydown", onKey);
      return () => {
        clearTimeout(timer);
        target.removeEventListener("scroll", onScroll);
        target.removeEventListener("scrollend", onScrollEnd);
        el.removeEventListener("touchstart", onTouchStart);
        window.removeEventListener("touchend", onTouchEnd);
        window.removeEventListener("touchcancel", onTouchEnd);
        el.removeEventListener("pointerdown", onPointerDown);
        window.removeEventListener("pointerup", onPointerUp);
        target.removeEventListener("wheel", onWheel);
        window.removeEventListener("keydown", onKey);
      };
    }, [phaseId, doc]);
  }

  // A scroll the renderer keeps a hand on: `ScrollViewProxy.scrollTo`
  // requests, a lazy List's window, the page's scroll when it is document-
  // scrolled, and `.defaultScrollAnchor(.bottom)` (a chat log: start at the
  // bottom and stay pinned there as content grows, until the reader scrolls
  // up). One component whatever the anchor, so the anchor changing (AgentUI
  // holds the top for the moment rows are appended, then scrolls down to
  // them) keeps the scroll and its rows rather than building them again.
  function ManagedScroll({ divProps, children, request, windowId, doc, id, bottom, epoch, rows, geometryId, phaseId }) {
    const ref = R.useRef(null);
    useScrollPhase(ref, phaseId, doc);
    // `onScrollGeometryChange`: where the scroll is and how large its
    // content is, reported (in points) as either changes.
    R.useEffect(() => {
      const el = ref.current;
      if (!geometryId || !el) return;
      let reported = "";
      const report = () => {
        const top = doc ? window.scrollY : el.scrollTop;
        const height = doc ? document.documentElement.scrollHeight : el.scrollHeight;
        const viewport = doc ? window.innerHeight : el.clientHeight;
        const value = [doc ? window.scrollX : el.scrollLeft, top, el.scrollWidth, height, el.clientWidth, viewport, 0, 0, 0, 0]
          .map((v) => Number(v).toFixed(1)).join(",");
        if (value !== reported) { reported = value; sendEvent(geometryId, value); }
      };
      const target = doc ? window : el;
      target.addEventListener("scroll", report, { passive: true });
      const observer = typeof ResizeObserver === "undefined" ? null : new ResizeObserver(report);
      if (observer) { observer.observe(el); if (el.firstElementChild) observer.observe(el.firstElementChild); }
      report();
      return () => { target.removeEventListener("scroll", report); if (observer) observer.disconnect(); };
    }, [geometryId, doc]);
    const applied = R.useRef(null);
    const anchored = R.useRef(bottom);
    anchored.current = bottom;
    const pinned = R.useRef(true);
    const last = R.useRef({ top: 0, max: 0 });
    // The list's rows replaced wholesale (another conversation in the same
    // pane): a chat opens at its end, whatever the last one was scrolled to.
    const seenEpoch = R.useRef(epoch);
    if (epoch !== seenEpoch.current) {
      seenEpoch.current = epoch;
      pinned.current = true;
      last.current = { top: 0, max: 0 };
    }
    const pin = () => {
      const el = ref.current;
      if (!el || !anchored.current || !pinned.current) return;
      if (doc) {
        // Safari brings its whole toolbar back when a scroll reaches the
        // page's very end, and with the keyboard up that toolbar is taken
        // out of the viewport: the composer ends a toolbar's height above
        // the keys. While a field is edited the pin stops 2px short of
        // the end (still "at the end" to `track`), which Safari leaves be.
        const active = document.activeElement;
        const editing = !!active && (active.tagName === "INPUT" || active.tagName === "TEXTAREA" || active.isContentEditable);
        const page = document.documentElement;
        window.scrollTo(0, editing ? Math.max(0, page.scrollHeight - window.innerHeight - 2) : page.scrollHeight);
      } else el.scrollTop = el.scrollHeight;
    };
    // Only the reader scrolling up lets go of the bottom: content growing
    // between a pin and the scroll event it causes leaves a few pixels
    // below, and content shrinking pulls the scroll up with it — neither
    // is the reader leaving.
    const track = (top, max) => {
      if (top >= max - 4) pinned.current = true;
      else if (top < last.current.top - 1 && max >= last.current.max) pinned.current = false;
      last.current = { top, max };
    };
    // Document-scrolled: the page's scroll is this screen's while it is
    // shown — back where it was (or at the bottom, anchored there), and
    // reporting as the page scrolls.
    R.useLayoutEffect(() => {
      if (!doc) return undefined;
      if (!anchored.current) window.scrollTo(0, documentScrollPositions.get(id) || 0);
      const onScroll = () => {
        documentScrollPositions.set(id, window.scrollY);
        const page = document.documentElement;
        track(window.scrollY, page.scrollHeight - window.innerHeight);
        onWindowScroll();
      };
      window.addEventListener("scroll", onScroll, { passive: true });
      return () => window.removeEventListener("scroll", onScroll);
    }, [doc, id]);
    // The scroll resizing (the soft keyboard, the window) and its content
    // growing without this component re-rendering (a memoized row's own
    // update, a transcript's rows arriving): stay at the bottom through
    // both before the frame is painted, as Messages does. Its children are
    // observed afresh after every commit, as rows come and go.
    const observer = R.useRef(null);
    R.useLayoutEffect(() => {
      applyScrollRequest(ref.current, request, applied, doc);
      pin();
      const el = ref.current, watch = observer.current;
      if (el && watch) for (const child of el.children) watch.observe(child);
    });
    // The rows shown are reported after the pin above has moved the scroll
    // (layout effects run in order): reported before it, a thread opening
    // at its end reported its top — where the loading rows had left the
    // scroll — and the guest built the top, leaving the end as placeholders
    // for a frame.
    const onWindowScroll = useListWindow(ref, windowId, doc, rows);
    // Set up before the first paint, so a list whose rows land in the
    // frames right after it appears is followed from the start.
    R.useLayoutEffect(() => {
      const el = ref.current;
      if (!el) return undefined;
      const watch = typeof ResizeObserver === "undefined" ? null : new ResizeObserver(pin);
      observer.current = watch;
      if (watch) {
        watch.observe(el);
        for (const child of el.children) watch.observe(child);
      }
      const viewport = window.visualViewport;
      if (viewport) viewport.addEventListener("resize", pin);
      window.addEventListener("iso-insets", pin);
      return () => {
        observer.current = null;
        if (watch) watch.disconnect();
        if (viewport) viewport.removeEventListener("resize", pin);
        window.removeEventListener("iso-insets", pin);
      };
    }, [doc]);
    return h("div", {
      ...divProps,
      ref,
      className: bottom ? ((divProps.className || "") + " iso-anchor-bottom").trim() : divProps.className,
      onScroll: (e) => {
        const el = e.currentTarget;
        if (!doc) track(el.scrollTop, el.scrollHeight - el.clientHeight);
        if (divProps.onScroll) divProps.onScroll(e);
        onWindowScroll();
      },
    }, children);
  }

  function hostView(n, props, kids) {
    const p = n.params || {};
    switch (n.view) {
      case "navbar": return navBar(n, kids);
      case "tabbar": return tabBar(n);
      case "search":
        return h(TextInput, { n: { ...n, searchStyle: true, placeholder: p.prompt || "" } });
      case "toggle":
        return h("input", {
          type: "checkbox", role: "switch",
          className: "iso-switch",
          checked: n.v === "1",
          // Disabled, as Apple's: the switch faded and inert, its label not dimmed.
          disabled: p.disabled === "1",
          style: { opacity: p.disabled === "1" ? 0.5 : undefined,
                   backgroundColor: p.tint && n.v === "1" ? p.tint : undefined },
          onChange: (e) => sendEvent(n.edit, e.target.checked ? "1" : "0"),
        });
      case "picker":
      case "menu": {
        // A picker in a Form's or a List's row (`formRow`) is drawn as
        // SwiftUI draws it there.
        const inRow = n.view === "picker" && p.formRow === "1";
        // Disabled, as the toggle above: the control faded and inert, a
        // row's title as it was.
        const disabled = p.disabled === "1";
        const faded = disabled ? { opacity: 0.5, cursor: "default" } : {};
        if (n.view === "picker" && p.style === "segmented") {
          return h(Segmented, {
            key: props.key, options: n.options || [], selected: Number(n.v) || 0, wide: inRow,
            dark: pageDark(), disabled,
            onSelect: (i) => sendEvent(n.edit, String(i)),
          });
        }
        // `.pickerStyle(.inline)`: the choices themselves, as SwiftUI draws
        // them: iOS's rows, the chosen one checked in the tint; the Mac's
        // radio buttons (two columns wide). The label comes first where it
        // is shown: on iOS a row of its own, in a Form's row; on the Mac at
        // the start, in a Form's row with the radios in a line at its end,
        // elsewhere beside a column of them. A Mac Form's row without its
        // label has a row a choice, its radio at the end.
        if (n.view === "picker" && p.style === "inline") {
          const choices = n.options || [];
          const chosen = Number(n.v) || 0;
          const mac = isDesktop();
          const title = (mac || inRow) && p.labelsHidden !== "1" ? p.title || "" : "";
          const line = mac && inRow && title !== "", rows = inRow && title === "" || !mac;
          const size = { fontFamily: SYSTEM_FONT, fontSize: mac ? 13 : 17 };
          const ruled = (i) => rows && (i > 0 || title !== "");
          // A Form's row pads its content: what its first and last choice
          // have outside, the others have between them (52 and 37 pt a row).
          const pitch = rows && inRow ? (mac ? 6.5 : 13) : 0, minHeight = mac ? 24 : pitch ? 26 : 44;
          const radio = (i) => h("span", { key: "r", style: {
            width: 14, height: 14, borderRadius: 7, boxSizing: "border-box", flex: "0 0 auto",
            border: i === chosen ? "4px solid var(--iso-tint)" : "1px solid rgba(120,120,128,0.6)",
            background: i === chosen ? "#fff" : "transparent" } });
          const mark = (i) => (mac ? radio(i) : i === chosen ? symbolSVG(h, "checkmark", 17, "var(--iso-tint)", 600) : null);
          const buttons = choices.map((words, i) => h("button", {
            key: `o${i}`, type: "button", role: "radio", "aria-checked": i === chosen, disabled,
            onClick: (e) => { e.stopPropagation(); sendEvent(n.edit, String(i)); },
            style: {
              display: "flex", alignItems: "center", gap: rows ? 8 : 5, width: line ? "auto" : "100%", boxSizing: "content-box", minHeight, padding: 0,
              ...(pitch && ruled(i) ? { paddingTop: pitch } : {}), ...(pitch && i < choices.length - 1 ? { paddingBottom: pitch } : {}),
              border: "none", borderTop: ruled(i) ? "0.5px solid var(--iso-separator)" : "none",
              background: "none", color: "inherit", ...size, textAlign: "left", cursor: "pointer", ...faded,
            },
          }, rows ? null : mark(i), h("span", { key: "t", style: { flex: "1 1 auto", minWidth: 0 } }, words), rows ? mark(i) : null));
          const label = title ? h("span", { key: "title", "aria-hidden": true, style: {
            display: "flex", alignItems: "center", minHeight, ...(pitch ? { paddingBottom: pitch } : {}), ...(line ? { flex: "1 1 auto" } : {}), ...size,
          } }, title) : null;
          const beside = mac && !inRow && label;
          return h("div", {
            ...props, role: "radiogroup", "aria-label": p.title || undefined,
            style: { ...props.style, display: "flex", alignSelf: "stretch", width: "100%", minWidth: 0,
              ...(line ? { flexWrap: "wrap", alignItems: "center", columnGap: 12 } : beside ? { alignItems: "flex-start", columnGap: 9 } : { flexDirection: "column" }) },
          }, label, beside ? h("div", { key: "choices", style: { display: "flex", flexDirection: "column", flex: "1 1 auto", minWidth: 0 } }, buttons) : buttons);
        }
        // A pop-up panel (the platform's menu shape), not a <select>: a
        // Menu's options are its label then its actions; a picker's are
        // its choices with the current one checked.
        const isPicker = n.view === "picker";
        const options = n.options || [];
        const ofItem = (key, i) => (p[key] || "").split("\n")[i] || "";
        const selected = isPicker ? Number(n.v) || 0 : -1;
        const label = isPicker ? (options[selected] || "") : (options[0] || "Menu");
        const items = isPicker
          ? options.map((title, i) => ({ title, checked: i === selected, index: i }))
          : options.slice(1).map((title, i) => ({
              title, index: i + 1, symbol: ofItem("symbols", i), destructive: ofItem("roles", i) === "destructive",
              disabled: ofItem("disabledItems", i) === "1", tint: ofItem("tints", i) || undefined, subtitle: ofItem("subtitles", i),
            }));
        const openIt = (e) => { e.stopPropagation(); showPopMenu(e.currentTarget, items, (i) => sendEvent(n.edit, String(items[i].index)), !e.detail, p.layout); };
        // A menu picker in a row: its title leading and its value trailing,
        // in grey with up-and-down chevrons (iOS), or the pop-up button
        // there (the Mac, two columns wide). `.labelsHidden()`: the value
        // alone, where the row starts.
        if (inRow && (!p.style || p.style === "menu")) {
          const title = p.labelsHidden === "1" ? "" : (p.title || "");
          const value = isDesktop()
            ? h("button", { key: "v", type: "button", "aria-haspopup": "menu", disabled, onClick: openIt,
                style: { display: "inline-flex", alignItems: "center", gap: 6, fontSize: 13, padding: "3px 8px", borderRadius: 6,
                  border: "none", background: "rgba(120,120,128,0.14)", color: "inherit", fontFamily: MENU_FONT, cursor: "pointer", ...faded } },
                h("span", { key: "l" }, label), h("span", { key: "c", style: { fontSize: 10, opacity: 0.7 } }, "⌃⌄"))
            : h("button", { key: "v", type: "button", "aria-haspopup": "menu", disabled, onClick: openIt,
                style: { display: "inline-flex", alignItems: "center", gap: 5, padding: 0, border: "none", background: "none",
                  color: "var(--iso-secondary)", font: "inherit", cursor: "pointer", minWidth: 0, ...faded } },
                h("span", { key: "l", style: { whiteSpace: "nowrap", overflow: "hidden", textOverflow: "ellipsis" } }, label),
                symbolSVG(h, "chevron.up.chevron.down", 13, "currentColor", 600));
          return h("div", {
            ...props,
            // The row's words, body text (a row's title is not the cell's
            // own text, so nothing above sets its face).
            style: { ...props.style, display: "flex", alignItems: "center", gap: 12, flex: "1 1 auto", alignSelf: "stretch",
              width: "100%", minWidth: 0, fontFamily: SYSTEM_FONT, fontSize: isDesktop() ? (MAC_TEXT_SIZES.body || 13) : 17 },
          }, title ? h("span", { key: "t", style: { flex: "1 1 auto", minWidth: 0 } }, title) : null,
             title ? value : h("span", { key: "w", style: { display: "inline-flex" } }, value));
        }
        // A Menu with a label of the app's own (a symbol in a circle) is that
        // label, as SwiftUI draws it: no chip around it, no chevrons (those
        // are a picker's).
        if (!isPicker && p.labelContent === "1" && kids && kids.length) {
          return h("button", {
            ...props, type: "button", "aria-haspopup": "menu", disabled, onClick: openIt,
            style: { ...props.style, display: "inline-flex", alignItems: "center", padding: 0, border: "none",
              background: "none", color: "inherit", cursor: "pointer", ...faded },
          }, kids[0]);
        }
        return h("button", {
          ...props, type: "button", "aria-haspopup": "menu", disabled, onClick: openIt,
          style: { ...props.style, display: "inline-flex", alignItems: "center", gap: 6, fontSize: 15, padding: "6px 10px", borderRadius: 10,
            border: "none", background: "rgba(120,120,128,0.14)", color: "inherit", fontFamily: MENU_FONT, cursor: "pointer", ...faded },
        }, [p.labelContent === "1" && kids && kids.length
             ? h("span", { key: "l", style: { display: "inline-flex", alignItems: "center" } }, kids[0])
             : h("span", { key: "l" }, label),
           // `.menuIndicator(.hidden)`: no chevrons.
           p.indicator === "hidden" ? null : h("span", { key: "c", style: { fontSize: 11, opacity: 0.7 } }, "⌃⌄")]);
      }
      case "datepicker": {
        // The components asked for: a date input, a time input, or both
        // side by side; each sends its part ("yyyy-MM-dd", "time:HH:mm"),
        // the core keeping the other. The browser formats them for its locale.
        const parts = String((n.params || {}).components || "date").split(",");
        const time = (n.params || {}).time || "";
        const date = n.v || "";
        // `.labelsHidden()` hides the label from the eye alone.
        const title = p.title || "";
        const labelled = title && p.labelsHidden !== "1";
        const disabled = p.disabled === "1";
        // `.datePickerStyle(.graphical)`: the month in it, which the core draws.
        if (kids && kids.length) return h("div", { ...props, role: "group", ...(title ? { "aria-label": title } : {}) }, kids);
        // Disabled, as the pickers are: its fields faded and inert, its label not.
        const own = { ...(labelled ? {} : props), ...(title ? { "aria-label": title } : {}), disabled };
        if (disabled) own.style = { ...own.style, opacity: 0.5 };
        const inputs = [];
        if (parts.includes("date")) {
          inputs.push(h(DateField, { own, key: "date", type: "date", value: date, min: p.minDate, max: p.maxDate,
            send: (value) => sendEvent(n.edit, value) }));
        }
        if (parts.includes("time")) {
          inputs.push(h(DateField, { own, key: "time", type: "time", value: time, min: p.minTime, max: p.maxTime,
            send: (value) => sendEvent(n.edit, "time:" + value) }));
        }
        const value = inputs.length === 1 ? inputs[0]
          : h("span", { key: labelled ? "v" : props.key, style: { display: "inline-flex", gap: "6px" } }, inputs);
        if (!labelled) return value;
        // As SwiftUI: a phone's label leads and its value trails, over the
        // width there is (the core's to say); elsewhere the value follows.
        return h("div", {
          ...props,
          style: { ...props.style, display: "flex", alignItems: "center", gap: 8, fontFamily: SYSTEM_FONT,
            fontSize: isDesktop() ? (MAC_TEXT_SIZES.body || 13) : 17,
            ...(n.expandW ? { justifyContent: "space-between", alignSelf: "stretch", flex: "1 1 auto", minWidth: 0 } : {}) },
        }, h("span", { key: "t", style: { minWidth: 0 } }, title), value);
      }
      case "image":
        props.src = /^(https?:|data:|blob:)/.test(n.v) ? n.v : assetBase + n.v;
        props.style = { ...props.style, maxWidth: "100%", objectFit: "contain" };
        return h("img", props);
      case "webview":
        return h(WebFrame, { key: props.key, n, frameProps: props });
      case "codeeditor":
        return h(CodeEditor, { key: props.key, n });
      case "surface": {
        // A page-owned surface: the host mounts its own DOM into this
        // element (`window.isoSurfaceMount(name, element | null, send)`),
        // e.g. Shaker's running build; `send` reports back through
        // the host view's value channel. Only the page's own app calls the
        // hook: a guest could declare a `surface` host view too (the type is
        // public), but the page's hook is the page's to call, never a
        // guest's, so a guest's surface stays an inert element.
        props.style = {
          ...props.style, width: "100%", height: "100%", flex: 1,
          alignSelf: "stretch", position: "relative", overflow: "hidden", display: "flex", flexDirection: "column",
        };
        const name = n.v;
        const send = (value) => sendEvent(n.edit, value);
        props.ref = (el) => { if (!guest && window.isoSurfaceMount) window.isoSurfaceMount(name, el, send); };
        return h("div", props);
      }
      case "metal": {
        // A MetalView: a canvas of its own, a surface of the page's Metal
        // executor, drawn each animation frame (metalViews in boot.js).
        props.style = {
          ...props.style, width: "100%", height: "100%", flex: 1,
          alignSelf: "stretch", display: "block",
        };
        props["data-maximum-scale"] = (n.params || {}).maximumDisplayScale;
        if (metalViews) props.ref = (el) => metalViews.attach(el, n.v, (value) => sendEvent(n.edit, value));
        return h("canvas", props);
      }
      case "map": {
        // Real SwiftMap tiles: the wasm module draws into the page canvas,
        // which the boot layer parks inside this element (mapSurface). This
        // element owns the gestures, translated to the same camera-binding
        // commands the self-drawing renderers send ("pan:dx,dy" /
        // "zoom:dy,ax,ay,w,h" — MapSupport.applyGesture).
        props.style = {
          ...props.style, width: "100%", height: "100%", flex: 1,
          alignSelf: "stretch", position: "relative", overflow: "hidden",
          touchAction: "none",
        };
        if (mapSurface) props.ref = (el) => mapSurface.attach(el, n);
        props.onPointerDown = (e) => {
          mapDrag.active = true;
          mapDrag.x = e.clientX;
          mapDrag.y = e.clientY;
          e.currentTarget.setPointerCapture(e.pointerId);
        };
        props.onPointerMove = (e) => {
          if (!mapDrag.active) return;
          sendEvent(n.edit, `pan:${e.clientX - mapDrag.x},${e.clientY - mapDrag.y}`);
          mapDrag.x = e.clientX;
          mapDrag.y = e.clientY;
        };
        props.onPointerUp = () => { mapDrag.active = false; };
        props.onWheel = (e) => {
          const r = e.currentTarget.getBoundingClientRect();
          sendEvent(n.edit,
            `zoom:${e.deltaY},${e.clientX - r.left},${e.clientY - r.top},${r.width},${r.height}`);
        };
        return h("div", props);
      }
      case "video":
        props.src = playableURL(n.v);
        props.controls = true;
        props.playsInline = true;
        props.style = { ...props.style, width: "100%", background: "#000", objectFit: "contain" };
        return h("video", props);
      default:
        if (n.view && n.view.startsWith("html:")) {
          props.type = n.view.slice(5);
          props.value = n.v || "";
          props.onChange = (e) => sendEvent(n.edit, e.target.value);
          return h("input", props);
        }
        return h("div", props, kids);
    }
  }

  // --- Pop-up menus -------------------------------------------------------
  // One floating panel at a time, appended to the document (so it escapes
  // any clipping ancestor), dismissed by a tap outside or Escape. Items:
  // { title, subtitle, symbol, tint, destructive, disabled, checked }.
  const MENU_FONT = "-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif";
  let openMenu = null, menuOpener = null;
  function closePopMenu() {
    if (openMenu) {
      // The focus goes back to what opened it.
      if (openMenu.contains(document.activeElement)) menuOpener?.focus?.({ preventScroll: true });
      openMenu.remove();
      openMenu = menuOpener = null;
    }
    document.removeEventListener("pointerdown", onOutsidePointer, true);
    document.removeEventListener("keydown", onMenuKey, true);
  }
  function onOutsidePointer(e) { if (openMenu && !openMenu.contains(e.target)) closePopMenu(); }
  /// What can be chosen in a menu, in order.
  const menuRows = (panel) => [...panel.querySelectorAll(".iso-menu-row")].filter((row) => row.getAttribute("aria-disabled") !== "true");
  // The arrows go through a menu, Enter and Space choose, Escape and Tab leave.
  function onMenuKey(e) {
    if (!openMenu) { closePopMenu(); return; } // closed before it had begun to listen
    const rows = menuRows(openMenu), at = rows.indexOf(document.activeElement);
    if (e.key === "Tab") { closePopMenu(); return; }
    // (Buttons side by side are gone through with the arrows of their line.)
    const beside = (step) => (rows[at] && rows[at + step]?.parentNode === rows[at].parentNode && rows[at].parentNode !== openMenu ? at + step : undefined);
    const to = { ArrowDown: at + 1, ArrowUp: at < 0 ? -1 : at - 1, Home: 0, End: -1, ArrowRight: beside(1), ArrowLeft: beside(-1) }[e.key];
    if (e.key === "ArrowRight" && rows[at]?.getAttribute("aria-haspopup")) rows[at].click();
    else if (e.key === "ArrowLeft" && to === undefined && openMenu.isoBack) openMenu.isoBack();
    else if (e.key === "Escape") closePopMenu();
    else if (to !== undefined) rows.at(to === rows.length ? 0 : to)?.focus();
    else if ((e.key === "Enter" || e.key === " ") && at >= 0) {
      if (!e.repeat) rows[at].click();
      swallowRest(e.key); // the opener has the focus again
    } else return;
    e.preventDefault();
    e.stopPropagation();
  }
  // A key that chose a row is still down when the menu closes: its repeats
  // and its release are not the opener's. Another key's release doesn't end
  // this, a new press does, should the release never have come.
  let endSwallow = null;
  function swallowRest(key) {
    endSwallow?.();
    const onKey = (e) => {
      if (e.key !== key) return;
      if (e.type === "keyup" || !e.repeat) endSwallow?.();
      if (e.type === "keydown" && !e.repeat) return;
      e.preventDefault();
      e.stopPropagation();
    };
    endSwallow = () => {
      for (const type of ["keydown", "keyup"]) document.removeEventListener(type, onKey, true);
      endSwallow = null;
    };
    for (const type of ["keydown", "keyup"]) document.addEventListener(type, onKey, true);
  }
  /** `byKeyboard`: opened with a key, it has the focus from the start. */
  /// A menu's rows between two lines, under a heading if they have one (the
  /// guest's `MenuContents`); without a layout, its items in a plain list.
  function menuGroups(items, layout) {
    if (!layout) return [{ rows: items.map((item, at) => ({ item, at })) }];
    const parts = layout.split("\u001f").map((part) => part.split("\u001e"));
    let at = 0;
    const groups = () => {
      const out = [{ rows: [] }];
      while (at < parts.length) {
        const [kind, a, b] = parts[at++];
        const last = out[out.length - 1];
        const add = (row) => {
          const group = last.rows[last.rows.length - 1];
          if (group?.left > 0) { group.left -= 1; group.together.push(row); } else last.rows.push(row);
        };
        if (kind === "i" && items[Number(a)]) add({ item: b === undefined ? items[Number(a)] : { ...items[Number(a)], checked: b === "1", toggles: true }, at: Number(a) });
        // A `ControlGroup`'s buttons, side by side: three of them ("0"), the
        // rest in rows of their own, or all, symbols alone.
        else if (kind === "t") last.rows.push({ together: [], left: b === "0" ? Math.min(Number(a), 3) : Number(a), how: b });
        else if (kind === "l") out.push({ rows: [] });
        else if (kind === "h") last.heading = a;
        else if (kind === "m") add({ item: { title: a, symbol: b }, inner: groups() });
        else if (kind === "e") return out;
      }
      return out;
    };
    return groups();
  }
  // As the system's: symbols before the titles, a column for checkmarks where
  // a row can have one, a line only between two groups. A menu inside this
  // one takes its place, with a row on top that goes back.
  function fillPopMenu(panel, groups, onPick, back) {
    const dark = pageDark(), rows = groups.flatMap((group) => group.rows);
    const checks = rows.some(({ item }) => item && item.checked !== undefined);
    const element = (tag, css, text) => { const e = document.createElement(tag); e.style.cssText = css; if (text !== undefined) e.textContent = text; return e; };
    const line = () => { const e = element("div", `height:0.5px;margin:6px 18px;background:${dark ? "rgba(255,255,255,0.17)" : "rgba(0,0,0,0.15)"};`); e.setAttribute("role", "separator"); return e; };
    const choice = (row, item, choose) => {
      row.className = "iso-menu-row";
      row.tabIndex = -1;
      row.setAttribute("role", item.checked === undefined ? "menuitem" : item.toggles ? "menuitemcheckbox" : "menuitemradio");
      if (item.checked !== undefined) row.setAttribute("aria-checked", String(item.checked));
      if (item.disabled) row.setAttribute("aria-disabled", "true");
      row.isoChoose = true;
      row.onclick = (e) => { e.stopPropagation(); if (!item.disabled) choose(row); };
    };
    const addTogether = (together, how, opens) => {
      const alone = how !== "0";
      // (As much room at a palette's ends as between its symbols.)
      const line = element("div", `display:flex;padding:0 calc(8px + ${how === "2" ? 50 / (together.length + 1) : 0}%);`);
      line.setAttribute("role", "group");
      for (const { item, at, inner } of together) {
        const cell = element("div", "flex:1 1 0;min-width:0;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:7px;box-sizing:border-box;padding:12px 4px;border-radius:14px;font-size:12px;font-weight:500;cursor:pointer;user-select:none;"
          + (item.checked ? "background:rgba(120,120,128,0.28);" : "") + (item.destructive && !item.disabled ? "color:#ff383c;" : "") + (item.disabled ? "opacity:0.3;cursor:default;" : ""));
        choice(cell, item, inner ? opens(item, inner) : () => { closePopMenu(); onPick(at); });
        if (inner) cell.setAttribute("aria-haspopup", "menu");
        const icon = item.symbol ? symbolElement(item.symbol, 22, item.disabled ? undefined : item.tint) : null;
        if (icon) cell.appendChild(icon);
        if (icon && alone) cell.setAttribute("aria-label", item.title);
        else cell.appendChild(element("span", "max-width:100%;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;", item.title));
        line.appendChild(cell);
      }
      panel.appendChild(line);
    };
    const addRow = (item, choose, more) => {
      const row = element("div", "display:flex;align-items:center;gap:12px;padding:9px 18px;cursor:pointer;user-select:none;"
        + (item.destructive && !item.disabled ? "color:#ff383c;" : "") + (item.disabled ? "opacity:0.3;cursor:default;" : ""));
      choice(row, item, choose);
      if (more) row.setAttribute("aria-haspopup", "menu");
      if (checks) row.appendChild(element("span", "width:12px;margin-right:-4px;flex:none;font-weight:600;", item.checked ? "✓" : ""));
      const icon = item.symbol ? symbolElement(item.symbol, 20, item.disabled ? undefined : item.tint) : null;
      if (icon) row.appendChild(icon);
      const title = element("span", "flex:1;" + (more === "back" ? "font-weight:600;" : ""), item.title);
      if (item.subtitle) title.appendChild(element("div", "font-size:13px;opacity:0.55;", item.subtitle));
      row.appendChild(title);
      if (more) { const chevron = symbolElement(more === "back" ? "chevron.down" : "chevron.right", 14); if (chevron) row.appendChild(chevron); }
      panel.appendChild(row);
      return row;
    };
    panel.replaceChildren();
    panel.isoBack = back?.go;
    if (back) { addRow({ title: back.title }, back.go, "back"); panel.appendChild(line()); }
    groups.filter((group) => group.rows.length).forEach((group, i) => {
      if (i > 0) panel.appendChild(line());
      if (group.heading) panel.appendChild(element("div", `padding:6px 18px 4px ${checks ? 38 : 18}px;font-size:13px;font-weight:600;opacity:0.45;`, group.heading));
      const opens = (item, inner) => () => {
        fillPopMenu(panel, inner, onPick, { title: item.title, go: () => { fillPopMenu(panel, groups, onPick, back); keepOnScreen(panel); focusRow(panel, item.title); } });
        keepOnScreen(panel);
        focusRow(panel);
      };
      for (const { item, at, inner, together, how } of group.rows) {
        if (together) for (let i = 0; i < together.length; i += 6) addTogether(together.slice(i, i + 6), how, opens);
        else addRow(item, inner ? opens(item, inner) : () => { closePopMenu(); onPick(at); }, inner ? "menu" : undefined);
      }
    });
  }
  /// The chosen row, or the one named, or the first that can be chosen.
  function focusRow(panel, title) {
    const rows = menuRows(panel);
    const wanted = title === undefined ? rows.find((row) => row.getAttribute("aria-checked") === "true") : rows.find((row) => (row.getAttribute("aria-label") ?? row.textContent.replace("✓", "")) === title);
    (wanted || rows[panel.isoBack && rows.length > 1 && title === undefined ? 1 : 0])?.focus();
  }
  // Below the anchor (or at the pointer), kept on screen.
  function keepOnScreen(panel) {
    const anchor = menuOpener;
    const r = anchor.getBoundingClientRect ? anchor.getBoundingClientRect() : { left: anchor.x, right: anchor.x, top: anchor.y, bottom: anchor.y };
    const w = panel.offsetWidth, hgt = panel.offsetHeight;
    const x = Math.min(Math.max(8, r.left), window.innerWidth - w - 8);
    let y = r.bottom + 6;
    if (y + hgt > window.innerHeight - 8) y = Math.max(8, r.top - hgt - 6);
    panel.style.left = x + "px"; panel.style.top = y + "px";
  }
  function showPopMenu(anchor, items, onPick, byKeyboard = false, layout = "") {
    closePopMenu();
    const dark = pageDark();
    const panel = document.createElement("div");
    panel.setAttribute("role", "menu");
    panel.style.cssText = "position:fixed;z-index:60;min-width:200px;max-width:320px;max-height:calc(100vh - 16px);padding:8px 0;border-radius:20px;"
      + "font-family:" + MENU_FONT + ";font-size:15px;overflow:hidden auto;box-sizing:border-box;"
      + (dark ? "background:rgba(44,44,46,0.92);color:#fff;" : "background:rgba(250,250,250,0.92);color:#000;")
      + "backdrop-filter:blur(30px) saturate(180%);-webkit-backdrop-filter:blur(30px) saturate(180%);"
      + "box-shadow:0 8px 40px rgba(0,0,0,0.28),0 0 0 0.5px rgba(0,0,0,0.12);";
    fillPopMenu(panel, menuGroups(items, layout), onPick);
    document.body.appendChild(panel);
    openMenu = panel;
    menuOpener = anchor;
    keepOnScreen(panel);
    if (byKeyboard) focusRow(panel);
    setTimeout(() => {
      document.addEventListener("pointerdown", onOutsidePointer, true);
      document.addEventListener("keydown", onMenuKey, true);
    }, 0);
  }
  function symbolGlyph(name) {
    const map = { "trash": "🗑", "pencil": "✎", "archivebox": "🗄", "square.and.pencil": "✎", "tray.and.arrow.up": "⤴", "xmark.circle": "⊗", "doc.on.doc": "⧉", "arrow.clockwise": "↻", "checkmark": "✓" };
    return map[name] || "";
  }
  /// A symbol as a detached SVG element (for the imperative pop-up panel).
  function symbolElement(name, size, color) {
    const entry = symbolEntry(name);
    if (!entry) return null;
    const ns = "http://www.w3.org/2000/svg";
    const svg = document.createElementNS(ns, "svg");
    svg.setAttribute("viewBox", "0 0 24 24"); svg.setAttribute("width", size); svg.setAttribute("height", size);
    svg.setAttribute("fill", entry.fill ? "currentColor" : "none"); svg.setAttribute("stroke", "currentColor");
    svg.setAttribute("stroke-width", entry.fill ? "1.5" : "2"); svg.setAttribute("stroke-linecap", "round"); svg.setAttribute("stroke-linejoin", "round");
    svg.style.cssText = "display:block;flex-shrink:0;" + (color ? "color:" + color + ";" : "");
    const path = document.createElementNS(ns, "path"); path.setAttribute("d", entry.d); svg.appendChild(path);
    if (entry.inner) { const inner = document.createElementNS(ns, "path"); inner.setAttribute("d", entry.inner); inner.setAttribute("fill", "none"); inner.setAttribute("stroke", "#fff"); inner.setAttribute("stroke-width", "2.2"); svg.appendChild(inner); }
    return svg;
  }
  /// Row actions as encoded by the guest: index␞title␞symbol␞d?␞tint␞1? (disabled)␞subtitle? per item, ␟ between.
  function decodeRowActions(text) {
    return String(text || "").split("\u001f").filter(Boolean).map((part) => {
      const [index, title, symbol, flag, tint, off, subtitle] = part.split("\u001e");
      return { index: Number(index), title, symbol, destructive: flag === "d", tint: tint || undefined, disabled: off === "1", subtitle };
    });
  }
  /// Long press (450 ms, still) or a secondary click opens the row's menu.
  function attachContextMenu(props, n) {
    const items = decodeRowActions(n.params.ctxitems);
    const open = (x, y) => showPopMenu({ x, y }, items, (i) => sendEvent(n.params.ctxmenu, String(items[i].index)), false, n.params.ctxlayout);
    const prevDown = props.onPointerDown, prevUp = props.onPointerUp, prevClick = props.onClick;
    let timer = null, fired = false, startX = 0, startY = 0;
    props.onContextMenu = (e) => { e.preventDefault(); e.stopPropagation(); open(e.clientX, e.clientY); };
    props.onPointerDown = (e) => {
      if (prevDown) prevDown(e);
      if (e.button !== 0) return;
      fired = false; startX = e.clientX; startY = e.clientY;
      timer = setTimeout(() => { fired = true; open(startX, startY + 8); }, 450);
    };
    props.onPointerMove = (e) => { if (timer && (Math.abs(e.clientX - startX) > 8 || Math.abs(e.clientY - startY) > 8)) { clearTimeout(timer); timer = null; } };
    const end = (e) => { if (timer) { clearTimeout(timer); timer = null; } if (prevUp) prevUp(e); };
    props.onPointerUp = end;
    props.onPointerCancel = end;
    props.onClick = (e) => { if (fired) { fired = false; e.stopPropagation(); e.preventDefault(); return; } if (prevClick) prevClick(e); };
    props.style = { ...props.style, WebkitTouchCallout: "none", userSelect: "none" };
  }

  // Swipe actions on a list row: the content slides with a horizontal drag
  // and the buttons show in the space it leaves; a full swipe performs the
  // first one. Rows spring back on release short of halfway.
  function SwipeRow({ n, divProps, children }) {
    const leading = decodeRowActions((n.params || {}).swipeLeading);
    const trailing = decodeRowActions((n.params || {}).swipeTrailing);
    const full = (n.params || {}).swipeFull === "1";
    const [dx, setDx] = R.useState(0);
    const drag = R.useRef({ active: false, x: 0, y: 0, decided: false, horizontal: false });
    const width = 84;
    const perform = (item) => { setDx(0); sendEvent(n.params.swipe, String(item.index)); };
    const onDown = (e) => { if (e.pointerType === "mouse" && e.button !== 0) return; drag.current = { active: true, x: e.clientX, y: e.clientY, decided: false, horizontal: false, base: dx }; };
    const onMove = (e) => {
      const d = drag.current; if (!d.active) return;
      const mx = e.clientX - d.x, my = e.clientY - d.y;
      if (!d.decided) { if (Math.abs(mx) < 6 && Math.abs(my) < 6) return; d.decided = true; d.horizontal = Math.abs(mx) > Math.abs(my); if (d.horizontal) e.currentTarget.setPointerCapture(e.pointerId); }
      if (!d.horizontal) return;
      let next = d.base + mx;
      if (next < 0 && !trailing.length) next = 0;
      if (next > 0 && !leading.length) next = 0;
      setDx(next);
    };
    const onUp = (e) => {
      const d = drag.current; if (!d.active) return; d.active = false;
      const rowWidth = e.currentTarget.getBoundingClientRect().width;
      if (dx < 0 && trailing.length) {
        if (full && -dx > rowWidth * 0.6) { perform(trailing[0]); return; }
        setDx(-dx > width * trailing.length * 0.5 ? -width * trailing.length : 0);
      } else if (dx > 0 && leading.length) {
        if (full && dx > rowWidth * 0.6) { perform(leading[0]); return; }
        setDx(dx > width * leading.length * 0.5 ? width * leading.length : 0);
      } else setDx(0);
    };
    const button = (item, i, side) => h("button", {
      key: side + i, type: "button",
      onClick: (e) => { e.stopPropagation(); perform(item); },
      style: { width, border: "none", padding: 0, display: "flex", flexDirection: "column", alignItems: "center", justifyContent: "center", gap: 4, color: "#fff", fontFamily: MENU_FONT, fontSize: 13, cursor: "pointer",
        background: item.destructive ? "#ff383c" : (i === 0 ? (side === "t" ? "#ff8d28" : "#34c759") : "#8e8e93") },
    }, [item.symbol ? (symbolSVG(h, item.symbol, 18, "#fff", 400, { verticalAlign: "0" }) || h("span", { key: "g", style: { fontSize: 18 } }, symbolGlyph(item.symbol))) : null, h("span", { key: "t" }, item.title)]);
    // The wrapper is the row in its parent's layout (it takes the node's
    // growth and stretch; content-sized, a row of text and a spacer sat
    // centred in its cell), and the content fills the wrapper.
    const layout = {};
    for (const key of ["flex", "flexGrow", "flexShrink", "flexBasis", "alignSelf", "width", "minWidth", "maxWidth", "gridArea", "gridRow", "gridColumn"]) {
      if (divProps.style[key] !== undefined) layout[key] = divProps.style[key];
    }
    const outer = { ...layout, position: "relative", overflow: "hidden", touchAction: "pan-y", display: "flex", flexDirection: "column", alignItems: "stretch" };
    // The buttons exist only while revealed (a closed row is just its content).
    return h("div", { style: outer, onPointerDown: onDown, onPointerMove: onMove, onPointerUp: onUp, onPointerCancel: onUp },
      dx > 0 && leading.length ? h("div", { key: "l", style: { position: "absolute", left: 0, top: 0, bottom: 0, display: "flex", width: dx } }, leading.map((it, i) => button(it, i, "l"))) : null,
      dx < 0 && trailing.length ? h("div", { key: "r", style: { position: "absolute", right: 0, top: 0, bottom: 0, display: "flex", justifyContent: "flex-end", width: -dx } }, trailing.map((it, i) => button(it, i, "t"))) : null,
      h("div", { key: "c", ...divProps, style: { ...divProps.style, alignSelf: "stretch", flex: "1 1 auto", transform: dx ? `translateX(${dx}px)` : undefined, transition: drag.current.active ? "none" : "transform 0.2s ease-out", // Opaque only while it slides over the buttons: at rest the row is
        // its cell's ground, whatever that is.
        background: divProps.style.background || (dx ? "var(--iso-cell-bg, Canvas)" : undefined) } }, children));
  }

  /// A concatenated Text's spans: `length:flags[:r,g,b,a]` per run, ";"
  /// between (flags ⊂ b i m u s t, `w600` its weight, `z34` its size), applied
  /// over the text's own style. A run's size is its text style's (`runStyles`)
  /// where it has one, relative to the text's.
  function styledRuns(h, n, encoded) {
    const chars = Array.from(n.v), size = textSize(n);
    const styles = String(n.params.runStyles || "").split(";");
    let at = 0;
    return String(encoded).split(";").map((part, i) => {
      const [len, flags = "", color] = part.split(":");
      const slice = chars.slice(at, at + Number(len)).join("");
      at += Number(len);
      const style = {};
      const weight = /w(\d+)/.exec(flags), own = /z([\d.]+)/.exec(flags);
      if (weight) style.fontWeight = Number(weight[1]);
      else if (flags.includes("b")) style.fontWeight = 600;
      if (flags.includes("i")) style.fontStyle = "italic";
      if (flags.includes("m")) { style.fontFamily = MONO_FONT; style.fontSize = "0.92em"; }
      if (own && size > 0) style.fontSize = `${textSize({ size: Number(own[1]), params: { textStyle: styles[i] } }) / size}em`;
      if (flags.includes("t")) style.fontVariantNumeric = "tabular-nums";
      const decorations = [flags.includes("u") ? "underline" : "", flags.includes("s") ? "line-through" : ""].filter(Boolean);
      if (decorations.length) style.textDecoration = decorations.join(" ");
      if (color) { const c = color.split(",").map(Number); style.color = `rgba(${Math.round(c[0] * 255)},${Math.round(c[1] * 255)},${Math.round(c[2] * 255)},${c[3] == null ? 1 : c[3]})`; }
      return h("span", { key: i, style }, slice);
    });
  }

  // A mask layer as a CSS clip-path: a shape (or a box holding one) at
  // its frame's width and height, placed by the layer's alignment within
  // the masked box, rounded as the shape is. Null for a mask that isn't a
  // shape.
  function maskClipPath(mask) {
    let node = mask, width = mask.width, height = mask.height;
    while (node && node.k === "box" && (node.ch || []).length === 1) {
      node = node.ch[0];
      if (width == null) width = node.width;
      if (height == null) height = node.height;
    }
    if (!node || node.k !== "shape") return null;
    const [ah, av] = ((mask.params || {}).layerAlign || "center,center").split(",");
    const edges = (size, align) => {
      if (size == null) return ["0px", "0px"];
      const rest = `calc(100% - ${size}px)`;
      const half = `calc((100% - ${size}px) / 2)`;
      return align === "start" ? ["0px", rest] : align === "end" ? [rest, "0px"] : [half, half];
    };
    const [left, right] = edges(width, ah);
    const [top, bottom] = edges(height, av);
    const shape = (node.params || {}).shape || node.shape || "";
    // A circle is the largest that fits its frame, centred in it (not the
    // frame's capsule).
    if (shape === "circle") {
      const centre = (size, align) => size == null || align === "center" ? "50%"
        : align === "start" ? `${size / 2}px` : `calc(100% - ${size / 2}px)`;
      const at = `at ${centre(width, ah)} ${centre(height, av)}`;
      const sides = [width, height].filter((v) => v != null);
      return `circle(${sides.length === 2 ? `${Math.min(...sides) / 2}px` : "closest-side"} ${at})`;
    }
    const radius = shape === "capsule" ? "9999px" : node.radius ? `${node.radius}px` : "0px";
    return `inset(${top} ${right} ${bottom} ${left} round ${radius})`;
  }

  // A circle is the largest its frame holds, in the middle: `drawn` in a square
  // of that size over the box, by container units, where the frame isn't known
  // to be square (one that is has the circle on the box itself).
  function inCircle(style, drawn) {
    const side = "min(100cqw, 100cqh)";
    return h("div", {
      key: "circle",
      style: { position: "absolute", left: 0, top: 0, right: 0, bottom: 0, display: "grid", placeItems: "center", containerType: "size", pointerEvents: "none" },
    }, h("div", { style: { width: side, height: side, boxSizing: "border-box", borderRadius: "50%", ...style } }, drawn));
  }

  // A request presentation: the browser's own picker (a file input, with
  // `capture` for the camera), answered with the stored files' paths ("" when
  // cancelled). Nothing is drawn.
  function PickerRequest({ n }) {
    // A layout effect: it runs inside the commit, so a commit made during
    // the reader's tap opens the picker while Safari still counts the tap.
    R.useLayoutEffect(() => {
      const p = n.params || {};
      // `.fileExporter`: the document downloaded under its name (the
      // browser asks where, or saves to Downloads), answered with the name.
      if (p.request === "export") {
        const bytes = Uint8Array.from(atob(p.data || ""), (c) => c.charCodeAt(0));
        const url = URL.createObjectURL(new Blob([bytes], { type: p.type || "application/octet-stream" }));
        const link = document.createElement("a");
        link.href = url;
        link.download = p.name || "Untitled";
        link.style.display = "none";
        document.body.appendChild(link);
        link.click();
        link.remove();
        setTimeout(() => URL.revokeObjectURL(url), 60_000);
        sendEvent(p.result, link.download);
        return undefined;
      }
      const input = document.createElement("input");
      input.type = "file";
      if (p.accept && p.accept !== "*/*") input.accept = p.accept;
      if (p.multiple === "1") input.multiple = true;
      if (p.request === "camera") input.capture = "environment";
      input.style.display = "none";
      let answered = false;
      const answer = (value) => {
        if (answered) return;
        answered = true;
        input.remove();
        sendEvent(p.result, value);
      };
      input.addEventListener("change", async () => {
        let files = Array.from(input.files || []);
        const max = Number(p.max || 0);
        if (max > 0) files = files.slice(0, max);
        answer((await storeFiles(files)).join("\n"));
      });
      input.addEventListener("cancel", () => answer(""));
      document.body.appendChild(input);
      input.click();
      return () => { if (!answered) input.remove(); };
    }, []);
    return null;
  }

  // The fill of the backdrop a content paints behind itself (a Form's
  // grouped ground: a full-bleed shape under its scroll in a ZStack),
  // through plain wrappers and a navigation stack.
  function backdropFill(start) {
    let node = start;
    for (let depth = 0; node && depth < 32; depth++) {
      const ch = (node.ch || []).filter((c) => !(c.params && c.params.layer));
      if (node.k === "hostView" && node.view === "navstack") { node = ch[0]; continue; }
      if (node.k === "stack" && node.axis === "z") {
        const first = ch[0];
        return first && first.k === "shape" && first.expandH && first.fill ? fillCSS(first) : null;
      }
      if ((node.k === "box" || (node.k === "stack" && node.axis === "v")) && ch.length === 1) { node = ch[0]; continue; }
      return null;
    }
    return null;
  }

  // The ground a compact pane shows behind its content: a backdrop the
  // content draws, a grouped list's grey, else the page's.
  function paneGround(node, dark) {
    const fill = backdropFill(node);
    if (fill) return fill;
    let content = node;
    if (content && content.k === "hostView" && content.view === "navstack") content = (content.ch || [])[0];
    const scroll = edgeScroll(content);
    const p = (scroll && scroll.params) || {};
    if (p.list && p.listStyle !== "plain") return GROUPED_BACKGROUND(dark);
    return dark ? "#000" : "#fff";
  }

  // Whether a presentation's content is a grouped list (through its
  // navigation stack and plain wrappers).
  function sheetHoldsGroupedList(n) {
    let content = (n.ch || [])[0];
    if (content && content.k === "hostView" && content.view === "navstack") content = (content.ch || [])[0];
    const scroll = edgeScroll(content);
    const p = (scroll && scroll.params) || {};
    return !!p.list && p.listStyle !== "plain";
  }

  /// What is presented over the rest: a dialog, which has the focus that a
  /// button behind it had, and gives it back. Escape presses its cancel
  /// button, or closes it (`onEscape`) where it has none; without `onEscape`
  /// it stays.
  function Modal({ role = "dialog", panelRef, kids, onEscape, ...props }) {
    const own = R.useRef(null), ref = panelRef || own;
    // With the panel itself: an Escape before the next turn is taken too.
    R.useLayoutEffect(() => {
      const panel = ref.current;
      if (panel) panel.isoEscape = onEscape && ((e) => {
        e.preventDefault();
        const cancel = panel.querySelector("[data-iso-cancel]:not(:disabled,[aria-disabled])");
        if (cancel) cancel.click();
        else onEscape();
      });
    });
    R.useEffect(() => {
      const panel = ref.current, focused = document.activeElement;
      const isLost = !focused || focused === document.body;
      if (!panel || (isLost ? !keyPressed : !focused.matches?.(BUTTONS) || panel.contains(focused))) return undefined;
      // The button may be drawn anew around what it presents: by its id.
      const id = isLost ? keyPressed : focused.getAttribute("data-tap");
      panel.focus({ preventScroll: true });
      return () => setTimeout(() => {
        const now = document.activeElement;
        if (now && now !== document.body && now.isConnected) return;
        const opener = !isLost && focused.isConnected ? focused : id && findOwn(`[data-tap="${CSS.escape(id)}"]`);
        opener?.focus({ preventScroll: true });
      });
    }, []);
    return h("div", { ...props, ref, role, "aria-modal": "true", tabIndex: -1 }, kids);
  }

  function presentation(n, kids) {
    if ((n.params || {}).request) return h(PickerRequest, { key: n.dismiss, n });
    const isAlert = n.style === "alert";
    // Panel chrome colors ride the node, scheme-resolved by the serializer
    // (Color.secondaryBackground / Color.primary) — never hardcode a light
    // palette here, or dark-scheme presented content renders white-on-white.
    // A sheet is its content's ground all the way up, behind the grabber
    // too, as an iPhone draws it: a Form's grouped backdrop, or a grouped
    // list's.
    const backdrop = n.style !== "alert" ? backdropFill((n.ch || [])[0]) : null;
    const panelBg = backdrop
      || (n.style !== "alert" && sheetHoldsGroupedList(n) ? (pageDark() ? (isDesktop() ? MAC_DARK_PAGE : "#1c1c1e") : GROUPED_BACKGROUND(false)) : null)
      || rgba(n.bg) || "#fff";
    const headColor = n.color ? rgba(n.color) : undefined;
    const messageColor = n.color
      ? rgba([n.color[0], n.color[1], n.color[2], n.color[3] * 0.65])
      : "rgba(0,0,0,0.6)";
    if (isAlert) {
      const head = [];
      if (n.title) {
        head.push(h("div", {
          key: "t",
          style: { fontWeight: 600, fontSize: 17, textAlign: "center", color: headColor },
        }, n.title));
      }
      if (n.message) {
        head.push(h("div", {
          key: "m",
          style: { fontSize: 14, color: messageColor, textAlign: "center" },
        }, n.message));
      }
      kids = [h("div", {
        key: "head",
        style: {
          display: "flex", flexDirection: "column", gap: 8,
          marginBottom: kids.length ? 14 : 0,
          fontFamily: "-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif",
        },
      }, head), ...kids];
    }
    // Sheets: Apple's shapes. Compact width → a bottom sheet with a grabber,
    // sliding up over a scrim, resting at its detents (`.presentationDetents`:
    // medium = half, large = full, the default), dragged down to dismiss
    // unless `.interactiveDismissDisabled`. Regular width → a centered
    // modal card sized to its content (a growing content — a
    // NavigationStack / List / Form — gets a fixed height so it scrolls
    // inside). `.fullScreenCover`: the panel IS the screen.
    const compact = window.innerWidth < 700;
    const child = (n.ch || [])[0] || {};
    const greedy = !!child.growH || !!child.expandH;
    const params = n.params || {};
    const cover = !!(params.cover === "1");
    const detents = (params.detents || "large").split(",");
    // `.presentationDragIndicator(.automatic)`: shown when there is a
    // detent to drag to.
    const grabber = (params.grabber === "1" || (params.grabber !== "0" && detents.length > 1)) && !cover && compact;
    const canDismiss = params.nodismiss !== "1" && !cover;
    // What is presented takes every tap over it, its empty parts too: drawn
    // where it is presented from, it may be in an upper ZStack layer, which
    // lets them through, or under a view that takes none.
    if (cover) {
      return h(Modal, { kids, style: { position: "fixed", inset: 0, ...PRESENTED_HITS, display: "flex", zIndex: presentedZ() ?? 20, background: panelBg, flexDirection: "column", alignItems: "stretch" } });
    }
    if (isAlert) {
      return h("div", {
        style: { position: "fixed", inset: 0, ...PRESENTED_HITS, display: "flex", zIndex: presentedZ() ?? 20, alignItems: "center", justifyContent: "center", background: "rgba(0,0,0,0.35)" },
        // A dialog goes at a click beside it; an alert waits for a button.
        onClick: canDismiss ? () => sendEvent(n.dismiss, "") : undefined,
      }, h(Modal, {
        role: "alertdialog", "aria-label": n.title || undefined, kids,
        onEscape: () => sendEvent(n.dismiss, ""),
        onClick: (e) => e.stopPropagation(),
        style: { background: panelBg, borderRadius: 14, minWidth: 280, maxWidth: 420, padding: 20, boxShadow: "0 12px 40px rgba(0,0,0,0.3)", display: "flex", flexDirection: "column", alignItems: "center" },
      }));
    }
    const sheet = h(Sheet, { key: n.dismiss, n, kids, zIndex: presentedZ() ?? 20, compact, greedy, panelBg, detents, grabber, canDismiss });
    // At regular width the sheet belongs to the window, as the Mac's does:
    // centred on it, everything behind dimmed — drawn at the root, not in
    // the column that presented it (whose own containing block, a column
    // with a transform or a filter, would hold a fixed layer to itself).
    return compact ? sheet : RD.createPortal(sheet, container, n.dismiss);
  }

  /// The sheet panel with its entrance animation, detents and drag-to-dismiss.
  function Sheet({ n, kids, zIndex, compact, greedy, panelBg, detents, grabber, canDismiss }) {
    const [shown, setShown] = R.useState(false);
    // Regular width, a growing content (a Form, a List): the Mac's sheet is
    // as tall as its rows, up to most of the window. Laid out at the most it
    // may be, then fitted to what its scroll holds.
    const panelRef = R.useRef(null);
    const [fitted, setFitted] = R.useState(null);
    const [asked, setAsked] = R.useState(0);
    R.useLayoutEffect(() => {
      const panel = panelRef.current;
      if (!compact && panel) setAsked(Math.ceil(sheetContentWidth(panel)) + (greedy ? 0 : 32));
      if (compact || !greedy) return;
      const needed = panel && sheetContentHeight(panel);
      if (!needed) return;
      const most = Math.min(window.innerHeight * 0.85, 760);
      const next = Math.round(Math.max(240, Math.min(needed, most)));
      if (fitted == null || Math.abs(next - fitted) > 1) setFitted(next);
    });
    const [detent, setDetent] = R.useState(detents.includes("medium") ? "medium" : "large");
    const [dragY, setDragY] = R.useState(0);
    const drag = R.useRef({ active: false, y: 0, dragging: false });
    R.useEffect(() => { const id = requestAnimationFrame(() => setShown(true)); return () => cancelAnimationFrame(id); }, []);
    const dismiss = () => { setShown(false); setTimeout(() => sendEvent(n.dismiss, ""), 220); };
    // The large detent reaches the status bar, as iOS 26's does.
    const heightFor = (d) => d === "medium" ? "50%" : "calc(100% - max(env(safe-area-inset-top, 0px), 10px))";
    // The grabber and the sheet's own top edge take the drag; the content
    // scrolls as usual.
    const onDown = (e) => { if (!compact) return; drag.current = { active: true, y: e.clientY, dragging: false }; };
    const onMove = (e) => {
      const d = drag.current; if (!d.active) return;
      const dy = e.clientY - d.y;
      if (!d.dragging) { if (Math.abs(dy) < 6) return; d.dragging = true; e.currentTarget.setPointerCapture(e.pointerId); }
      setDragY(Math.max(0, dy));
    };
    const onUp = () => {
      const d = drag.current; if (!d.active) return; d.active = false;
      const h = window.innerHeight;
      if (dragY > h * 0.18 && (detent === "large" ? (detents.includes("medium") ? false : canDismiss) : canDismiss)) { dismiss(); return; }
      if (dragY > h * 0.18 && detent === "large" && detents.includes("medium")) { setDetent("medium"); setDragY(0); return; }
      if (dragY > h * 0.18 && !canDismiss) { setDragY(0); return; }
      setDragY(0);
    };
    // iOS 26: at the medium detent the sheet floats, glass inset 8pt from
    // the screen's edges with its corners rounded all round; at the large
    // one it meets the edges, its top corners the screen's.
    const floating = detent === "medium";
    const panelStyle = compact
      ? {
          background: floating ? (pageDark() ? "rgba(30,30,32,0.78)" : "rgba(247,247,249,0.78)") : panelBg,
          ...(floating ? {
            backdropFilter: "blur(30px) saturate(1.8)", WebkitBackdropFilter: "blur(30px) saturate(1.8)",
            borderRadius: 42, marginBottom: 8, width: "calc(100% - 16px)",
            "--iso-sheet-grouped-bg": "transparent",
            "--iso-sheet-cell-bg": pageDark() ? "rgba(255,255,255,0.08)" : "rgba(0,0,0,0.05)",
          } : { borderTopLeftRadius: 50, borderTopRightRadius: 50, width: "100%" }),
          boxSizing: "border-box", height: heightFor(detent),
          overflow: "hidden", padding: greedy ? 0 : "8px 16px 16px",
          boxShadow: "0 -8px 32px rgba(0,0,0,0.25)",
          display: "flex", flexDirection: "column", alignItems: "stretch",
          transform: shown ? `translateY(${dragY}px)` : "translateY(100%)",
          transition: drag.current.dragging ? "none" : "transform 0.24s cubic-bezier(0.2,0.8,0.2,1)",
          paddingBottom: greedy || floating ? 0 : "calc(16px + var(--iso-safe-bottom, env(safe-area-inset-bottom, 0px)))",
        }
      : {
          background: panelBg, borderRadius: 14, boxSizing: "border-box",
          width: greedy ? `min(${Math.max(560, asked)}px, calc(100% - 64px))` : "auto",
          minWidth: 280, maxWidth: `min(${Math.max(640, asked)}px, calc(100% - 64px))`,
          // The Mac's: as tall as its content (a Form's rows too), up to most
          // of the window, then it scrolls inside; centred on the window.
          height: greedy ? (fitted != null ? fitted : "min(85%, 760px)") : "auto", maxHeight: "min(85%, 760px)",
          overflow: "hidden", padding: greedy ? 0 : 16, boxShadow: "0 12px 40px rgba(0,0,0,0.35)",
          display: "flex", flexDirection: "column", alignItems: "stretch",
          transform: shown ? "scale(1)" : "scale(0.97)", opacity: shown ? 1 : 0,
          transition: "transform 0.2s cubic-bezier(0.2,0.8,0.2,1), opacity 0.18s ease-out",
        };
    return h("div", {
      style: {
        // The dynamic viewport: on a phone browser the layout viewport runs
        // under the collapsed toolbar, and a sheet sized to it would keep
        // its last rows there.
        position: "fixed", inset: 0, height: "100dvh", ...PRESENTED_HITS, display: "flex", zIndex,
        alignItems: compact ? "flex-end" : "center", justifyContent: "center",
        // The Mac dims its window a quarter behind a sheet; a phone more.
        background: shown ? (compact ? "rgba(0,0,0,0.35)" : "rgba(0,0,0,0.25)") : "rgba(0,0,0,0)", transition: "background 0.22s",
      },
      onClick: () => { if (canDismiss) dismiss(); },
    }, h(Modal, {
      panelRef, onEscape: canDismiss ? () => dismiss() : undefined,
      onClick: (e) => e.stopPropagation(),
      onPointerDown: onDown, onPointerMove: onMove, onPointerUp: onUp, onPointerCancel: onUp,
      style: panelStyle, kids: [grabber ? h("div", {
         key: "grab",
         style: {
           width: 60, height: 4, borderRadius: 2, background: "rgba(120,120,128,0.45)",
           // Over a screen of its own (a navigation bar, a list), as iOS has
           // it; above any other content, which takes no inset for it.
           ...(greedy ? { position: "absolute", top: 6, left: "calc(50% - 30px)", zIndex: 6, pointerEvents: "none" }
             : { alignSelf: "center", margin: "6px 0 2px", flex: "none" }),
         },
       }) : null,
       // The body keeps the home indicator's inset below its last row.
       h("div", { key: "body", className: "iso-sheet-body", style: { flex: "1 1 auto", minHeight: 0, display: "flex", flexDirection: "column", alignItems: "stretch", overflowY: greedy ? "hidden" : "auto", "--iso-safe-top": "0px", ...(pageDark() && !(compact && detent === "medium") ? { "--iso-sheet-grouped-bg": compact ? "#1c1c1e" : MAC_DARK_PAGE, "--iso-sheet-cell-bg": compact ? "#2c2c2e" : "#2b2b2d" } : {}), "--iso-inset-bottom": compact ? "var(--iso-safe-bottom, env(safe-area-inset-bottom, 0px))" : "0px" } }, kids)] }));
  }

  let renderDepth = 0;

  // One list row, rendered with the list context it was reached under (the
  // render walk carries that context in these module variables; a memoized
  // row renders later, outside the walk, so it puts them back itself).
  // Lazy lists: a row not built this frame is a placeholder the height the
  // row last had here (keyed by the row's identity).
  const rowHeights = new Map();

  const ListCell = R.memo(function ListCell({ n, axis, listStyle, separators, minRow, sidebar, splitBack, depth }) {
    R.useLayoutEffect(() => {
      if (!n.key || (n.params || {}).placeholder) return;
      const escaped = window.CSS && CSS.escape ? CSS.escape(n.key) : n.key.replace(/"/g, '\\"');
      const el = findOwn(`[data-iso-key="${escaped}"]`);
      if (el) rowHeights.set(n.key, el.getBoundingClientRect().height);
    });
    if ((n.params || {}).placeholder) {
      return h("div", {
        "data-iso-cell": "1", "data-iso-key": n.key,
        style: { height: rowHeights.get(n.key) || 60, flex: "0 0 auto", alignSelf: "stretch" },
      });
    }
    const saved = [currentListStyle, currentListSeparators, currentListMinRowHeight, inSidebar, currentSplitBack, renderDepth, inListCell, heightIsFree, widthIsFree];
    currentListStyle = listStyle; currentListSeparators = separators; currentListMinRowHeight = minRow; inSidebar = sidebar;
    currentSplitBack = splitBack; renderDepth = depth; inListCell = !sidebar; heightIsFree = true; widthIsFree = false;
    try { return render(n, "cell", axis); }
    finally { [currentListStyle, currentListSeparators, currentListMinRowHeight, inSidebar, currentSplitBack, renderDepth, inListCell, heightIsFree, widthIsFree] = saved; }
  }, (a, b) => a.n === b.n && a.axis === b.axis && a.listStyle === b.listStyle
    && a.separators === b.separators && a.minRow === b.minRow && a.sidebar === b.sidebar);

  // A span of a lazy list's rows off screen (params "spanKeys", "spanPrefix",
  // "spanSuffix": FlatTreeEncoder.rowSpanParams): the placeholder cell of
  // each row it stands for, as a placeholder row alone is drawn (ListCell),
  // keyed and sized by the row's identity. One node in the tree, as the
  // patch has it; behind a memo, so a span the patch left alone is skipped.
  const RowSpan = R.memo(function RowSpan({ n }) {
    const p = n.params || {};
    const prefix = p.spanPrefix || "", suffix = p.spanSuffix || "";
    return p.spanKeys.split("\u001e").map((middle) => {
      const key = prefix + middle + suffix;
      return h("div", {
        key, "data-iso-cell": "1", "data-iso-key": key,
        style: { height: rowHeights.get(key) || 60, flex: "0 0 auto", alignSelf: "stretch" },
      });
    });
  }, (a, b) => a.n === b.n);

  // Inside a List or Form row (not the sidebar's): at regular width a
  // button of the automatic style there is the Mac's push button.
  let inListCell = false;
  // Inside an inset-grouped list's section header, where a text whose font is
  // left to its container is the header's: iOS 26's 17pt semibold, whether the
  // section was given a title or a view.
  let inListHeader = false;

  // What the render walk carries down besides the node (the module
  // variables above and below), as a child saw it when its parent rendered:
  // a child rendered later, on its own (NodeView), puts it back first.
  function saveContext() {
    return {
      listStyle: currentListStyle, separators: currentListSeparators, minRow: currentListMinRowHeight,
      sidebar: inSidebar, splitBack: currentSplitBack, column: currentDesktopColumn, depth: renderDepth,
      cell: inListCell, header: inListHeader, sized: sizedByFrame, capped: widthCappedByParent, scrolled: scrolledDown, free: heightIsFree, freeWidth: widthIsFree, presented: presentationDepth, sheet: inSheet,
      pill: pendingTabPill, page: pageKey,
    };
  }
  function restoreContext(c) {
    currentListStyle = c.listStyle; currentListSeparators = c.separators; currentListMinRowHeight = c.minRow;
    inSidebar = c.sidebar; currentSplitBack = c.splitBack; currentDesktopColumn = c.column; renderDepth = c.depth;
    inListCell = c.cell; inListHeader = c.header; sizedByFrame = c.sized; widthCappedByParent = c.capped; scrolledDown = c.scrolled; heightIsFree = c.free; widthIsFree = c.freeWidth; presentationDepth = c.presented; inSheet = c.sheet;
    pendingTabPill = c.pill;
  }
  // Whether a child would render the same under either context. A split
  // pane's Back and a taken desktop column are compared by what they are,
  // not by their objects (made again each time their pane renders): a
  // child rendered under one is drawn the same under the next.
  function sameContext(a, b) {
    return a.listStyle === b.listStyle && a.separators === b.separators && a.minRow === b.minRow
      && a.sidebar === b.sidebar && !a.splitBack === !b.splitBack && a.depth === b.depth && a.cell === b.cell && a.header === b.header
      && a.capped === b.capped && a.scrolled === b.scrolled && a.free === b.free && a.freeWidth === b.freeWidth && a.presented === b.presented && a.sheet === b.sheet && a.page === b.page
      && (a.sized === b.sized || (!!a.sized && !!b.sized && a.sized.w === b.sized.w && a.sized.h === b.sized.h))
      && (a.column ? a.column.column : null) === (b.column ? b.column.column : null);
  }

  // One node of the tree behind a memo: a patch that leaves its node alone
  // (the flat tree keeps the object, and every object under it, when
  // nothing under it changed) skips it and its subtree, so a change renders
  // the changed node and its path, never their siblings' subtrees.
  function renderNodeView({ n, k, axis, ctx }) {
    const saved = saveContext();
    restoreContext(ctx);
    try { return render(n, k, axis); }
    finally { restoreContext(saved); }
  }
  const NodeView = R.memo(renderNodeView, (a, b) => a.n === b.n && a.k === b.k && a.axis === b.axis && sameContext(a.ctx, b.ctx));

  // A child of the node being rendered, as an element: behind its memo;
  // or rendered now, where the walk's order is what it reads: within the
  // two levels under a tab view where its pill waits for a navigation stack
  // to take it, and in a desktop column whose stack is taken by the first
  // one the walk reaches (one with no stack in its first sixteen levels).
  function renderChild(c, key, axis) {
    const pill = pendingTabPill;
    const column = currentDesktopColumn;
    if ((pill && !pill.consumed && renderDepth + 1 - pill.depth <= 2) || (column && !column.taken && !column.rooted)) {
      return render(c, key, axis);
    }
    return h(NodeView, { key, n: c, k: key, axis, ctx: saveContext() });
  }

  // The page the tree was last rendered for (its size, its appearance) and
  // a generation bumped when something outside the tree that rendering reads
  // changed (an image registered under a source): every node is rendered
  // again when it differs.
  let pageKey = "";
  let generation = 0;
  const currentPageKey = () => `${window.innerWidth}x${window.innerHeight}|${pageDark() ? 1 : 0}|${generation}`;

  // How many nodes the renderer has rendered (`window.__isoPatchStats`).
  const renderStats = { nodes: 0 };

  // The compositor's attributes, written to a node's element in place
  // (docs/host_updates.md, "Web now"): flat_tree's applyPatch hands an
  // attributes op that changes only a node's transform and opacity to
  // `layers`, which sets them on the element its node rendered to, so the
  // frame is a style write on one element: no render, no diff, no layout.
  const layerElements = new WeakMap();
  const layerRefs = new WeakMap();
  // The style each node was last rendered with: what the DOM core compares
  // its next one to, so a layer write goes into it too. Left as it was, a
  // node moved in place and then rendered back where it was last rendered
  // would compare equal, and stay where it had been moved.
  const layerStyles = new WeakMap();
  function hasLayer(n) {
    return n.offsetX != null || n.offsetY != null || n.scale != null || n.opacity != null
      || (n.params != null && (n.params.rotation != null || n.params.fx != null));
  }
  function layerRef(n) {
    let ref = layerRefs.get(n);
    if (!ref) {
      let attached = null;
      ref = (el) => {
        if (el) { attached = el; layerElements.set(n, el); }
        else if (attached) { if (layerElements.get(n) === attached) layerElements.delete(n); attached = null; }
      };
      layerRefs.set(n, ref);
    }
    return ref;
  }
  // A commit not yet made (a render scheduled, not yet run): its elements
  // were made from the nodes as they were, and would put an older layer
  // back over one written now, so until it lands an op goes the long way.
  let commitPending = false;
  // Nodes whose layers this tree's patches changed, not on their elements
  // yet: written as the tree is rendered, or, where the patches changed more
  // than layers, as that commit lands. Written at once, some views would
  // move a frame before the text and sizes the same patch gave the others.
  const layersToWrite = new Set();
  function writeLayers() {
    for (const n of layersToWrite) writeLayer(n);
    layersToWrite.clear();
  }
  function Committed({ children }) {
    R.useLayoutEffect(() => { commitPending = false; writeLayers(); if (focusWishes.size) moveFocus(); });
    return children;
  }
  // Elements being moved now, and when they last were: `will-change` keeps
  // each on a compositor layer of its own while it moves (its content not
  // painted again each frame), dropped once it has been still a while for
  // what it was rendered with (a clipped card's shadow has one).
  const moving = new Map();
  let stillTimer = 0;
  function sweepStill() {
    stillTimer = 0;
    const now = performance.now();
    for (const [el, { at, rendered }] of moving) {
      if (now - at < 200) continue;
      el.style.willChange = rendered;
      moving.delete(el);
    }
    if (moving.size) stillTimer = setTimeout(sweepStill, 200);
  }
  function writeLayer(n) {
    // Rendered as another node by the same patches: that has its layer.
    const el = layerElements.get(n);
    if (!el) return;
    const transform = layerTransform(n);
    el.style.transform = transform === undefined ? "" : transform;
    el.style.opacity = n.opacity == null ? "" : String(n.opacity);
    const style = layerStyles.get(n);
    if (style) { style.transform = transform; style.opacity = n.opacity; }
    const rendered = moving.has(el) ? moving.get(el).rendered : el.style.willChange || "";
    if (!moving.has(el)) el.style.willChange = rendered ? `transform, opacity, ${rendered}` : "transform, opacity";
    moving.set(el, { at: performance.now(), rendered });
    if (!stillTimer) stillTimer = setTimeout(sweepStill, 200);
  }
  const layers = {
    has(n) {
      if (commitPending) return false;
      const el = layerElements.get(n);
      return !!el && el.isConnected;
    },
    write(n) { layersToWrite.add(n); },
  };

  // The fixed frame (`.frame(width:height:)`) directly around the node being
  // rendered, if any: which of its dimensions are set.
  let sizedByFrame = null;
  // Whether the node being rendered sits in a box or a VStack (whose width
  // bounds it), not a horizontal stack, a scroll or a ZStack.
  let widthCappedByParent = false;
  // Whether the node being rendered is what a vertical scroll scrolls.
  let scrolledDown = false;
  // Whether the node being rendered has as much height, or width, as it
  // wants: it is in a scroll of that axis or a `.fixedSize`, with no frame or
  // layer of a size of its own between.
  let heightIsFree = false, widthIsFree = false;
  function childIsFree(n, child, axis) {
    const params = n.params || {};
    if ((axis === "v" ? n.height : n.width) != null || params.aspect || (child.params && child.params.layer)) return false;
    const free = axis === "v" ? heightIsFree : widthIsFree;
    if (n.k === "scroll") return (n.axis === "h" ? "h" : "v") === axis || free;
    if (n.k !== "box" && n.k !== "stack") return false;
    return free || !!(params.fixed && params.fixed.includes(axis));
  }
  // Whether a resizable picture with no height of its own is in a node: with
  // all the width it wants (a horizontal scroll), it is as tall as it can be.
  function takesHeight(n) {
    if (n.height != null || (n.params || {}).maxH != null || (n.params || {}).layer) return false;
    if (n.k === "image") return !!n.resizable;
    return (n.k === "box" || n.k === "stack") && (n.ch || []).some(takesHeight);
  }
  // Whether a node fills the width (`.frame(maxWidth: .infinity)`), or is a
  // background, padding or the like round one that does.
  // (And so does a column with one in it: a picture over its caption.)
  function fillsWidth(n) {
    if (n.expandW) return true;
    if (n.k === "stack" && n.axis === "v" && n.width == null && n.growW) return (n.ch || []).some(fillsWidth);
    if (n.k !== "box" || n.width != null || (n.params || {}).maxW != null || (n.params || {}).fixed) return false;
    const content = (n.ch || []).filter((c) => !(c.params && c.params.layer));
    return content.length === 1 && fillsWidth(content[0]);
  }
  function render(n, key, parentAxis) {
    renderDepth += 1;
    renderStats.nodes += 1;
    const presented = n.k === "presentation";
    const sheetBefore = inSheet;
    if (presented) {
      presentationDepth += 1;
      inSheet = (n.params || {}).cover !== "1";
    }
    // A Form's row is a row as a List's is (`inListCell`).
    const formRow = !!(n.params && n.params.form === "row");
    const cellBefore = inListCell;
    if (formRow) inListCell = true;
    const headerBefore = inListHeader;
    const cell = (n.params || {}).cell;
    if (cell) inListHeader = cell === "header" && currentListStyle === "insetGrouped" && !isDesktop();
    try {
      const element = renderNode(n, key, parentAxis);
      // A box or a stack drawn as an element of its own, its transform and
      // opacity exactly its node's: the element its layer is written to
      // (`layers`). Not the root's wrapper, a `.position`ed view (its
      // transform centres it too) or one whose element has a ref already.
      if (element && (n.k === "box" || n.k === "stack") && key !== "root" && element.ref == null
          && typeof element.type === "string" && hasLayer(n) && !(n.params && n.params.posX !== undefined)) {
        const style = element.props.style;
        if (style && style.transform === layerTransform(n) && style.opacity === n.opacity) {
          element.ref = layerRef(n);
          layerStyles.set(n, style);
        }
      }
      return element;
    } finally {
      renderDepth -= 1;
      if (presented) presentationDepth -= 1;
      inSheet = sheetBefore;
      if (formRow) inListCell = cellBefore;
      inListHeader = headerBefore;
    }
  }

  // A node's fixed frame, looking through wrapper boxes (a `.frame(width:)`
  // under an `.overlay` or a tap) — the minimum a stack layer keeps.
  function fixedSize(n) {
    let node = n;
    for (let depth = 0; node && depth < 6; depth++) {
      // A GeometryReader is sized by its parent, never by what it built —
      // its content was built for a size the host reported (or guessed
      // before the first report), and letting that size back out as a
      // minimum would pin the guess in place, with no way to correct it.
      if (node.params && node.params.geo) break;
      const w = node.width != null ? node.width : undefined;
      const h2 = node.height != null ? node.height : undefined;
      if (w != null || h2 != null) return { w: w != null ? w : 0, h: h2 != null ? h2 : 0 };
      if (node.k !== "box") break;
      const content = (node.ch || []).filter((c) => !(c.params && c.params.layer));
      if (content.length !== 1) break;
      node = content[0];
    }
    return { w: 0, h: 0 };
  }

  // How large a view is whatever its room: a frame's own size, and a stack's,
  // a padding's or a background's of the frames in it. (SwiftUI's stacks are
  // never smaller than that; the first frame of a size around one that is
  // longer says, by its alignment, over which edge it goes.) Nothing for what
  // gives way, a word or a resizable picture, which the browser sizes, nor for
  // a picture of its own size, known only once it is there.
  const NOT_RIGID = { w: 0, h: 0 };
  const rigidSizes = new WeakMap();
  function rigidSize(n) {
    const params = n.params || {};
    if (n.width != null && n.height != null) return { w: n.width, h: n.height };
    if (n.k !== "box" && n.k !== "stack" && n.width == null && n.height == null && params.minW == null && params.minH == null) return NOT_RIGID;
    let size = rigidSizes.get(n);
    if (size) return size;
    let w = 0, h = 0;
    // (Sized by what is around them: a GeometryReader, a `.position`, a row
    // of a list, a screen with a bar; and by the browser a Grid. Of a
    // `ViewThatFits` only one is drawn.)
    if ((n.k === "box" || n.k === "stack") && !params.geo && params.posX === undefined && !params.cell && !params.inset
        && !params.grid && !params.gridRow && params.fits === undefined && params.spanKeys == null) {
      const content = (n.ch || []).filter((c) => !(c.params && c.params.layer));
      const along = n.k === "stack" && n.axis !== "z" ? n.axis : null;
      for (const c of content) {
        const of = rigidSize(c);
        w = along === "h" ? w + of.w : Math.max(w, of.w);
        h = along === "v" ? h + of.h : Math.max(h, of.h);
      }
      const gaps = (n.spacing != null ? n.spacing : 8) * (content.length - 1);
      if (along === "h" && w > 0) w += gaps;
      if (along === "v" && h > 0) h += gaps;
      if (n.padding) {
        if (w > 0) w += n.padding[1] + n.padding[3];
        if (h > 0) h += n.padding[0] + n.padding[2];
      }
      if (params.maxW != null) w = Math.min(w, Number(params.maxW));
      if (params.maxH != null) h = Math.min(h, Number(params.maxH));
    }
    // (Its own minimum is its own, whatever it is.)
    if (params.minW != null) w = Math.max(w, Number(params.minW));
    if (params.minH != null) h = Math.max(h, Number(params.minH));
    size = { w: n.width != null ? n.width : w, h: n.height != null ? n.height : h };
    rigidSizes.set(n, size);
    return size;
  }

  // The width cap of a `.frame(maxWidth:)` at or under a chain of wrapper
  // boxes (a modifier's: a background, a padding, an offset), with the
  // paddings on the way: what those boxes are at most, as in SwiftUI a
  // modifier's box is its frame's size, the lesser of the cap and what it
  // is offered. Null when there is no cap, or the chain has a width of its
  // own or a greedy node on the way.
  function cappedWidth(n) {
    let extra = 0;
    let node = n;
    for (let depth = 0; node && depth < 8; depth++) {
      if (node.width != null || (node.params && node.params.geo)) return null;
      if (node.params && node.params.maxW != null) return extra + Number(node.params.maxW);
      if (node.growW || node.expandW) return null;
      if (node.k !== "box") return null;
      if (node.padding) extra += (node.padding[1] || 0) + (node.padding[3] || 0);
      const content = (node.ch || []).filter((c) => !(c.params && c.params.layer));
      if (content.length !== 1) return null;
      node = content[0];
    }
    return null;
  }

  function renderNode(n, key, parentAxis) {
    // `.allowsHitTesting(false)` on a host view: around it, as many make
    // their own elements. The box takes no part in the layout.
    if (n.k === "hostView" && (n.params || {}).nohit === "1") {
      return h("div", { key, style: { display: "contents", ...NO_HITS } },
        renderNode({ ...n, params: { ...n.params, nohit: undefined } }, key, parentAxis));
    }
    if (n.k === "hostView" && (n.view === "navbar" || n.view === "tabbar")) {
      // Bars ignore box decorations; they are chrome rows. A bar's child is
      // a `.principal` item's own view.
      return h(R.Fragment, { key }, hostView(n, {}, (n.ch || []).map((c, i) => render(c, `${i}:${c.k}`, "h"))));
    }
    if (key === "root") {
      // The root view keeps its own size, centered in the canvas — the way
      // SwiftUI (and the native renderers) place a content-sized root — so
      // `.background` on a root VStack wraps the content instead of
      // painting the whole screen. Greedy roots (navigation, lists,
      // spacers) still fill the canvas via the ZStack-layer rules.
      return h("div", {
        key,
        style: { width: "100%", height: "100%", display: "flex", alignItems: "center", justifyContent: "center", minHeight: 0, minWidth: 0 },
      }, render(n, "root-node", "z"));
    }
    const props = interactive(n, { key, style: baseStyle(n) });
    const s = props.style;
    // Greedy nodes fill their parent: grow along the parent's main axis,
    // stretch across it (SwiftUI greediness, computed by the serializer).
    if ((parentAxis === "v" && n.growH) || (parentAxis === "h" && n.growW)) {
      s.flexGrow = 1;
      s.minHeight = 0;
      s.minWidth = 0;
    }
    // (Across a column by its width: what is stretched starts at the start
    // where the frames in it are wider than the column, whatever that aligns.)
    if (parentAxis === "v" && n.growW && rigidSize(n).w > 0) s.width = "100%";
    else if ((parentAxis === "v" && n.growW) || (parentAxis === "h" && n.growH)) {
      s.alignSelf = "stretch";
    }
    // What a vertical scroll scrolls lies over both its edges where the frames
    // in it are wider than it is.
    if (scrolledDown && rigidSize(n).w > 0) s.marginLeft = `min(0px, calc(50% - ${rigidSize(n).w / 2}px))`;
    // A `Grid`'s line that is not a row (a divider) spans every column.
    const gridLine = (n.params || {}).gridLine;
    if (gridLine != null && !(n.params || {}).gridRow) {
      s.gridRow = Number(gridLine) + 1;
      s.gridColumn = "1 / -1";
    }
    // A flex child may not shrink below its content by default, so one long
    // word (a resume command, an address) widens the whole row. SwiftUI
    // squeezes such a child and lets it truncate; a fixed frame keeps its
    // size through the minimum set with its width.
    // A wrapper round a fixed frame (a button whose label has a set size)
    // keeps that size: SwiftUI's stack gives its rigid children their size
    // first, where flexbox would shrink them with the rest.
    if (parentAxis === "h" && n.width == null) {
      if (n.k === "box" && fixedSize(n).w > 0) s.flexShrink = 0;
      else s.minWidth = 0;
    }
    if (parentAxis === "v" && n.height == null) s.minHeight = 0;
    // A VStack or a modifier's box proposes its own width to its content,
    // which is never wider unless it is fixed (a frame, `.fixedSize`): a
    // column's child left at its content's width would run past it (a
    // one-line command beside two buttons ran under them).
    if (widthCappedByParent && n.width == null && s.maxWidth == null) s.maxWidth = "100%";
    if (parentAxis === "h" && widthIsFree && !heightIsFree && takesHeight(n)) s.alignSelf = "stretch";
    // In a ZStack layer, greedy nodes fill the stack (e.g. a shape backdrop).
    if (parentAxis === "z") {
      if (n.growW) s.width = "100%";
      if (n.growH) s.height = "100%";
    }
    // `.frame(maxWidth/Height: .infinity)` along the parent's main axis means
    // "fill the remaining space", which in CSS is flex-grow — NOT a 100%
    // preferred size, which would overflow the row and shrink the fixed
    // siblings. Across the main axis it is a plain 100%.
    if (n.expandW) {
      if (parentAxis === "h") {
        s.flexGrow = 1;
        s.flexBasis = widthIsFree ? "auto" : 0;
        s.minWidth = 0;
      } else {
        s.width = "100%";
      }
    }
    // Beside others that fill the width it has an equal share of it, with a
    // background or padding of its own too.
    if (!n.expandW && parentAxis === "h" && n.growW && !widthIsFree && fillsWidth(n)) s.flexBasis = 0;
    if (n.expandH) {
      if (parentAxis === "v") {
        // With nothing to fill, a view that fills the height is as tall as
        // its content (cards of one height in a row, in a scroll).
        s.flexGrow = 1;
        s.flexBasis = heightIsFree ? "auto" : 0;
        s.minHeight = 0;
      } else {
        s.height = "100%";
      }
    }
    // Finite frame bounds: a `.frame(maxWidth: 400)` view is flexible up to
    // the cap (it takes what it is offered, then stops growing).
    const bounds = n.params || {};
    if (bounds.maxW != null && n.width == null) {
      s.maxWidth = Number(bounds.maxW); if (!n.expandW) s.width = "100%"; s.boxSizing = "border-box";
      // Capped, it is not greedy any more: it takes up to its cap and sits
      // where its parent aligns it (SwiftUI centres a `.frame(maxWidth: 320)`
      // box inside an `.infinity` frame) instead of growing from the edge.
      // (In a column growing is its height, which has no cap.)
      if (parentAxis !== "v") s.flexGrow = 0;
      if (s.alignSelf === "stretch") delete s.alignSelf;
    }
    // A wrapper round a capped frame takes its size, not its content's: the
    // box's width, up to the cap.
    if (bounds.maxW == null && n.k === "box") {
      const cap = cappedWidth(n);
      if (cap != null) {
        s.maxWidth = cap; s.width = "100%"; s.boxSizing = "border-box";
        if (parentAxis !== "v") s.flexGrow = 0;
        if (s.alignSelf === "stretch") delete s.alignSelf;
      }
    }
    if (bounds.maxH != null && n.height == null) {
      s.maxHeight = Number(bounds.maxH); s.boxSizing = "border-box";
      // Round greedy content (a ScrollView in `.frame(maxHeight: 92)`) it is
      // its cap, as SwiftUI gives the content min(offer, cap), shrinking if
      // its column is squeezed. Left to its content's height, a scroll's
      // zero basis made it 0px tall: a composer's suggestions never showed.
      const content = (n.ch || []).filter((c) => !(c.params && c.params.layer));
      if (!n.expandH && content.some((c) => c.growH || c.expandH)) {
        s.height = Number(bounds.maxH);
        s.flexShrink = 1;
        s.minHeight = 0;
      }
    }
    if (bounds.minW != null) s.minWidth = Number(bounds.minW);
    if (bounds.minH != null) s.minHeight = Number(bounds.minH);
    // SwiftUI fixed frames don't compress; keep flexbox from shrinking them
    // along the parent's main axis.
    if (parentAxis === "h" && n.width != null) s.flexShrink = 0;
    if (parentAxis === "v" && n.height != null) s.flexShrink = 0;
    const childAxis = n.k === "stack" ? n.axis : "v";
    // Key children by kind (and stack axis / host-view kind), not bare index:
    // when navigation swaps a whole subtree, a same-position node of a
    // different kind must REMOUNT, not be incrementally patched — React's
    // style diffing across such transitions has left stale inline styles
    // (e.g. a dropped flex-grow centering a re-visited pane).
    let tabPill = null;
    if (n.k === "hostView" && n.view === "tabs" && (n.params || {}).style === "tabBarOnly"
        && (n.params || {}).barHidden !== "1") {
      const tp = n.params;
      const labels = [];
      for (let i = 0; i < Number(tp.count || 0); i++) labels.push(tp["label" + i] || "");
      tabPill = {
        options: labels, badges: labels.map((_, i) => tp["badge" + i]), selected: Number(tp.selected || 0), consumed: false,
        depth: renderDepth + 1, // the selected tab's root, rendered next
        onSelect: (i) => sendEvent(n.edit, String(i)),
      };
      pendingTabPill = tabPill;
    }
    // A screen's chrome (a navstack, a safe-area inset stack): find the
    // content's edge scroll before the children render, so the scroll takes
    // the chrome's insets as padding and flows beneath it — and, on a
    // document-scrolled page, is the page's scroll. Every navstack claims
    // it, not only one whose bar pins over the content: under a large title
    // the scroll takes no top inset, but it is still the screen's scroll
    // (unclaimed, it was a bounded scroll inside the page's content-sized
    // chain, and a Form under a large title came out with no height at all
    // on a phone-width page).
    let ownsEdgeScroll = false;
    const navContent = n.k === "hostView" && n.view === "navstack"
      ? ((n.ch || []).length === 1 || ((n.params || {}).principalContent === "1" && (n.ch || []).length === 2) ? n.ch[0] : null)
      : null;
    if (navContent) {
      const target = edgeScroll(navContent);
      if (target) { edgeScrolls.add(target); ownsEdgeScroll = true; }
    } else if (n.k === "stack" && (n.params || {}).inset && (n.ch || []).length === 2) {
      const target = edgeScroll(n.ch[(n.params || {}).inset === "top" ? 1 : 0]);
      if (target) { edgeScrolls.add(target); ownsEdgeScroll = true; }
    }
    // A compact list renders inset-grouped (iPhone); its rows read the
    // style while they render.
    const isList = n.k === "scroll" && !!(n.params || {}).list;
    // `.listStyle(.plain)`: rows straight on the page with hairlines (the
    // Messages inbox); otherwise a phone shows the grouped card.
    const plainList = isList && !isDesktop() && (n.params || {}).listStyle === "plain";
    const insetGrouped = isList && !isDesktop() && !plainList;
    const sidebarList = isList && isDesktop() && inSidebar > 0;
    const previousSeparators = currentListSeparators;
    if (isList) currentListSeparators = (n.params || {}).separators !== "0";
    const previousMinRowHeight = currentListMinRowHeight;
    if (isList) currentListMinRowHeight = (n.params || {}).minRowHeight != null ? Number(n.params.minRowHeight) : null;
    const previousListStyle = currentListStyle;
    if (insetGrouped) currentListStyle = "insetGrouped";
    else if (plainList) currentListStyle = "plain";
    else if (sidebarList) currentListStyle = "sidebar";
    const isSplit = n.k === "hostView" && n.view === "navsplit";
    let kids;
    try {
      kids = (n.ch || []).map((c, i) => {
        // Children key on their identity (the view's, `ForEach` ids in it),
        // so a row keeps its DOM when rows come and go around it; the
        // runtime's own unkeyed nodes key on position.
        const childKey = c.key != null ? `k${c.key}|${c.k}` : `${i}:${c.k}${c.axis || ""}${c.view || ""}`;
        // A list row renders behind a memo: a patch that leaves the row's
        // node alone (the flat tree keeps its object) skips it entirely, as
        // a collection view leaves its unchanged cells alone.
        if (c.params && c.params.spanKeys != null) return h(RowSpan, { key: childKey, n: c });
        if (c.params && c.params.cell) {
          return h(ListCell, {
            key: childKey, n: c, axis: childAxis, listStyle: currentListStyle,
            separators: currentListSeparators, minRow: currentListMinRowHeight, sidebar: inSidebar,
            splitBack: currentSplitBack, depth: renderDepth,
          });
        }
        // The split's first column is its sidebar.
        if (isSplit && i === 0) inSidebar++;
        // A frame's own size is its child's to fill (a 1pt hairline is
        // `Rectangle().frame(height: 1)`): no minimum of the shape's own.
        // Nor has one behind or over a box, which is as large as the box
        // (`Divider().overlay(.red)`).
        const sizedBefore = sizedByFrame, layered = !!(c.params && c.params.layer);
        sizedByFrame = n.k === "box"
          ? { w: layered || n.width != null, h: layered || n.height != null, ...(n.padding ? {} : { width: n.width, height: n.height }) } : null;
        const cappedBefore = widthCappedByParent, scrolledBefore = scrolledDown, freeBefore = [heightIsFree, widthIsFree];
        [heightIsFree, widthIsFree] = [childIsFree(n, c, "v"), childIsFree(n, c, "h")];
        widthCappedByParent = n.k === "box" || (n.k === "stack" && n.axis === "v");
        scrolledDown = n.k === "scroll" && n.axis !== "h";
        try { return renderChild(c, childKey, childAxis); }
        finally { sizedByFrame = sizedBefore; widthCappedByParent = cappedBefore; scrolledDown = scrolledBefore; [heightIsFree, widthIsFree] = freeBefore; if (isSplit && i === 0) inSidebar--; }
      });
    } finally {
      currentListStyle = previousListStyle;
      currentListSeparators = previousSeparators;
      currentListMinRowHeight = previousMinRowHeight;
    }
    if (tabPill) pendingTabPill = null;

    switch (n.k) {
      case "stack": {
        // `Grid`: a CSS grid of auto columns — each as wide as its widest
        // cell, shrinking toward its narrowest (text wrapping, its row
        // growing) when the grid is offered less, as a table does.
        if ((n.params || {}).grid) {
          const rows = (n.ch || []).filter((c) => (c.params || {}).gridRow);
          s.display = "grid";
          s.gridTemplateColumns = `repeat(${Number(n.params.grid)}, auto)`;
          s.columnGap = rows.length && rows[0].spacing != null ? rows[0].spacing : 8;
          s.rowGap = n.spacing != null ? n.spacing : 8;
          s.justifyContent = "start";
          s.minWidth = rigidSize(n).w;
          s.maxWidth = "100%";
          return h("div", props, kids);
        }
        // A `GridRow`: no box of its own; its cells go straight into the
        // grid's columns, on its line.
        if ((n.params || {}).gridRow) {
          const line = Number((n.params || {}).gridLine || 0) + 1;
          return h(R.Fragment, { key }, kids.map((kid, i) => h("div", {
            key: i,
            style: {
              gridRow: line, gridColumn: i + 1,
              justifySelf: alignCSS[n.alignH] || "center", alignSelf: alignCSS[n.alignV] || "center",
              display: "flex", flexDirection: "column", minWidth: 0, maxWidth: "100%",
            },
          }, kid)));
        }
        // The desktop has the Mac's toolbar, not a bottom bar: a `.bottomBar`
        // of buttons draws nothing here (its navigation stack's bar has
        // them: liftedBarButtons).
        if (isDesktop() && liftedBottomBar(n) && kids.length === 2) kids = [kids[0], h("div", { key: "lifted" })];
        if ((n.params || {}).inset && kids.length === 2) {
          return h(InsetStack, { key, n, style: s, kids, edge: n.params.inset, hasEdgeScroll: ownsEdgeScroll, fixed: docScroll() && ownsEdgeScroll });
        }
        // A `Toggle`'s row (its label, a spacer, the switch): the switch's
        // name is the label's words, or the toggle's `.accessibilityLabel`.
        if (n.axis === "h" && kids.length === 3 && n.ch[2].view === "toggle") {
          const own = props.ref, name = (n.params || {}).a11yLabel;
          props.ref = (row) => {
            if (typeof own === "function") own(row); else if (own) own.current = row;
            const words = name ?? row?.childNodes[0]?.textContent;
            if (row && words) row.querySelector('[role="switch"]')?.setAttribute("aria-label", words);
          };
        }
        if (n.axis === "z") {
          // Layers stretch over the whole stack; each aligns its child by
          // the ZStack's alignment (SwiftUI's ZStack(alignment:)).
          const place = `${alignCSS[n.alignV] || "center"} ${alignCSS[n.alignH] || "center"}`;
          s.display = "grid";
          s.placeItems = "stretch";
          // Never narrower than its layers' minimum (a 44pt avatar under a
          // presence dot kept its size while the row squeezed the stack).
          s.minWidth = "min-content";
          s.minHeight = rigidSize(n).h;
          kids = kids.map((kid, i) => {
            const c = (n.ch || [])[i] || {};
            return h("div", {
              key: i,
              style: {
                gridArea: "1 / 1", display: "grid", placeItems: place,
                // A fixed-size layer keeps its size as the stack's minimum
                // (an avatar under a presence dot); flexible layers may shrink.
                minWidth: rigidSize(c).w, minHeight: rigidSize(c).h,
                width: c.growW ? "100%" : undefined,
                height: c.growH ? "100%" : undefined,
                // Each layer stacks above the previous even when an earlier
                // layer contains positioned content (the map's canvas).
                position: "relative", zIndex: i,
                // A layer spans the whole stack, but only its content is
                // hittable: the empty part lets taps through to the layers
                // below (a send button over a text field must not swallow
                // taps on the field). Inherited: the child below re-enables
                // it (all of the bottom layer, what can be hit above it).
                pointerEvents: "none",
              },
            }, h("div", {
              // The bottom layer takes the pointer over its box; those above
              // it only where they have something to hit (a full-size layer
              // of controls over a map must leave the map its drags).
              className: i > 0 ? "iso-pass" : undefined,
              style: {
                pointerEvents: i > 0 ? undefined : HITS, display: "flex",
                minWidth: rigidSize(c).w, minHeight: rigidSize(c).h,
                width: c.growW ? "100%" : undefined, height: c.growH ? "100%" : undefined,
              },
            }, kid));
          });
        } else {
          s.display = "flex";
          s.flexDirection = n.axis === "h" ? "row" : "column";
          s.alignItems = n.axis === "h"
            ? (baselineCSS[(n.params || {}).alignBaseline] || alignCSS[n.alignV] || "center")
            : (alignCSS[n.alignH] || "center");
          // Never shorter than the frames in it, so what doesn't fit lies
          // over its parent's edges as the parent aligns it, not over its own
          // end. (No `justifyContent`: one stretched, with nothing in it that
          // grows, begins at its start as before.)
          const least = rigidSize(n);
          s.minHeight = least.h;
          s.minWidth = least.w;
          s.gap = n.spacing != null ? n.spacing : 8;
        }
        return h("div", props, kids);
      }
      case "text": {
        const tag = textTag(n, props);
        // `.layoutPriority`: a higher one keeps its room, a lower one gives
        // its room up first.
        const priority = Number((n.params || {}).layoutPriority || 0);
        if (priority > 0) s.flexShrink = 0;
        else if (priority < 0) s.flexShrink = 1 + Math.min(1000, -priority * 10);
        s.fontSize = textSize(n);
        s.fontWeight = textWeight(n);
        s.color = rgba(n.color);
        s.whiteSpace = "pre-wrap";
        if (inListHeader && (n.params || {}).autoFont === "1") {
          Object.assign(s, { fontSize: 17, lineHeight: "22px", fontWeight: 600 });
          if (n.params.autoColor === "1") s.color = "rgba(120,120,128,0.95)";
        }
        // Text with nowhere to break (a URL, a path) breaks where the line
        // ends, as SwiftUI's does, rather than running past its container
        // (and widening the page). Text that has such a run may also be
        // squeezed by its row to the width there is (`anywhere`); ordinary
        // words keep their width, so a label beside it is not broken in
        // the middle of a word to make room.
        if (/\S{20,}/.test(n.v || "")) s.overflowWrap = "anywhere";
        else { s.overflowWrap = "break-word"; s.minWidth = "min-content"; }
        s.fontFamily = fontFamilyCSS(n.params);
        synthesizeBold(s, (n.params || {}).family, s.fontWeight, s.fontSize);
        // `.monospacedDigit()`: tabular figures.
        if ((n.params || {}).tnum === "1") s.fontVariantNumeric = "tabular-nums";
        // `.tracking` / `.kerning`: points (CSS pixels) between characters.
        if ((n.params || {}).tracking) s.letterSpacing = `${Number(n.params.tracking)}px`;
        // `.lineSpacing`: points between the lines, so none above the first
        // or below the last (CSS puts half of it on each side of a line).
        const spacing = Number((n.params || {}).lineSpacing);
        if (spacing > 0 && n.lines !== 1 && !(n.params || {}).symbol) {
          s.lineHeight = `calc(1.2em + ${spacing}px)`;
          s.marginBlock = `${-spacing / 2}px`;
        }
        // `.multilineTextAlignment` reaches the text itself.
        if (n.alignH === "center") s.textAlign = "center";
        else if (n.alignH === "trailing") s.textAlign = "right";
        if (n.lines === 1) {
          // One line: truncate with an ellipsis (a box clamp lets a long
          // token overflow the row instead).
          s.whiteSpace = "nowrap"; s.overflow = "hidden"; s.textOverflow = "ellipsis"; s.minWidth = 0;
          // Never wider than the cell it sits in (a flex item sizes to its
          // content otherwise and runs past an inset group's edge).
          s.maxWidth = "100%";
          // `.truncationMode(.head)` (a path, "…/Developer/visor"): laid
          // right to left, the line overflows and takes its ellipsis at its
          // left edge; the words themselves, isolated, stay left to right.
          if ((n.params || {}).truncation === "head" && !(n.params || {}).symbol) {
            s.direction = "rtl";
            s.textAlign = n.alignH === "center" ? "center" : n.alignH === "trailing" ? "right" : "left";
            const head = (content) => h(tag, props, h("span", { dir: "ltr", style: { unicodeBidi: "isolate" } }, content));
            if ((n.params || {}).runs) return head(styledRuns(h, n, n.params.runs));
            return head(n.v);
          }
        } else if (n.lines) {
          s.display = "-webkit-box";
          s.WebkitLineClamp = n.lines;
          // `.truncationMode`: CSS only truncates at the end; head/middle fall
          // back to it (the native hosts do the real thing).
          if ((n.params || {}).truncation) { s.textOverflow = "ellipsis"; s.overflow = "hidden"; }
          s.WebkitBoxOrient = "vertical";
          s.overflow = "hidden";
        }
        // `.minimumScaleFactor`: drawn smaller when it does not fit, down
        // to the factor (measured once laid out: CSS has no shrink-to-fit).
        const minScale = Number((n.params || {}).minScale);
        if (minScale > 0 && minScale < 1 && !(n.params || {}).symbol) {
          const size = s.fontSize;
          props.ref = (el) => { if (el) fitText(el, size, minScale); };
        }
        if ((n.params || {}).symbol) {
          const svg = symbolSVG(h, n.params.symbol, s.fontSize, s.color, n.weight, undefined, n.params.symbol2);
          if (svg) {
            s.display = "inline-flex"; s.alignItems = "center"; s.justifyContent = "center"; s.lineHeight = 1;
            props.className = ((props.className || "") + " iso-symbol").trim();
            return h(tag, props, svg);
          }
        }
        if ((n.params || {}).runs) return h(tag, props, styledRuns(h, n, n.params.runs));
        return h(tag, props, n.v);
      }
      case "spacer":
        s.flexGrow = 1;
        if (n.min != null) { s.minWidth = n.min; s.minHeight = n.min; }
        return h("div", props);
      case "divider":
        // Upright in a row (it grows down), its modifiers' boxes columns.
        if (n.growH && !n.growW) {
          s.width = 1;
          s.flex = parentAxis === "h" ? "0 0 1px" : "1 1 auto";
          s.alignSelf = parentAxis === "h" ? "stretch" : "center";
        } else {
          s.alignSelf = parentAxis === "z" ? "center" : "stretch";
          s.height = 1;
          s.flex = "0 0 1px";
        }
        s.background = "rgba(120,120,128,0.3)";
        return h("div", props);
      case "scroll":
        if (n.axis === "h") {
          // A horizontal scroll is as tall as its content (a strip of
          // thumbnails in a column), and takes the width it is given.
          s.flex = "0 0 auto";
          s.alignSelf = "stretch";
          s.minWidth = 0;
          s.maxWidth = "100%";
          s.overflowX = "auto";
          s.overflowY = "hidden";
          // Its content starts at the leading edge, as SwiftUI's does.
          s.display = "flex";
          s.flexDirection = "row";
          s.justifyContent = "flex-start";
          s.alignItems = "flex-start";
          props["data-iso-hscroll"] = "1";
          // But pictures in it take the height it is offered.
          if (!heightIsFree && n.height == null && (n.ch || []).some(takesHeight)) {
            s.flex = "1 1 0";
            s.minHeight = 0;
            s.alignItems = "stretch";
          }
        } else {
          s.flex = "1 1 0";
          s.alignSelf = "stretch";
          s.minHeight = 0;
          s.minWidth = 0;
          s.overflowY = "auto";
          // Only up and down: content wider than it is cut off, not reached
          // by a sideways scroll (which "auto" on one axis allows on both).
          s.overflowX = "hidden";
        }
        // `.scrollIndicators(.hidden)`.
        if ((n.params || {}).indicators === "hidden") {
          s.scrollbarWidth = "none";
          props.className = ((props.className || "") + " iso-no-scrollbar").trim();
        }
        // `.scrollDisabled(true)`: laid out the same, not scrollable.
        const scrollDisabled = (n.params || {}).scrollDisabled === "1";
        if (scrollDisabled) {
          if (n.axis === "h") s.overflowX = "hidden"; else s.overflowY = "hidden";
        }
        // The screen's edge scroll on a document-scrolled page: its content
        // runs on past it into the page, and the page scrolls.
        const documentScrolled = edgeScrolls.has(n) && docScroll();
        if (documentScrolled) {
          // As tall as its content: the page scrolls it.
          s.overflowY = "visible";
          s.overflowX = "visible";
          s.flex = "1 0 auto";
          props["data-document-scroll"] = "1";
        }
        s.overscrollBehavior = "contain";
        props["data-iso-scroll"] = "1";
        if (edgeScrolls.has(n)) {
          // The screen's edge scroll: chrome insets become content insets,
          // and end here (nested scrolls are not under the chrome).
          const pad = n.padding || [0, 0, 0, 0];
          s.paddingTop = `calc(${Number(pad[0]) || 0}px + ${INSET_TOP})`;
          // (Document-scrolled, it also clears the keyboard, which covers
          // the page's end: the last row can come up above the composer.)
          s.paddingBottom = `calc(${Number(pad[2]) || 0}px + ${INSET_BOTTOM})`;
          s.scrollPaddingTop = INSET_TOP;
          s.scrollPaddingBottom = INSET_BOTTOM;
          s.boxSizing = "border-box";
          props["data-edge-scroll"] = "1";
          kids = insetsEnd("insets-end", kids);
        }
        if (insetGrouped) {
          const dark = pageDark();
          // In a sheet the grouped ground and cells take the sheet's own
          // (elevated) colours, as iOS raises a sheet's grouped list.
          // (`.scrollContentBackground(.hidden)`: what is behind shows.)
          s.background = (n.params || {}).contentBg === "hidden" ? "transparent" : `var(--iso-sheet-grouped-bg, ${GROUPED_BACKGROUND(dark)})`;
          s["--iso-cell-bg"] = `var(--iso-sheet-cell-bg, ${CELL_BACKGROUND(dark)})`;
          s["--iso-separator"] = SEPARATOR(dark);
          kids = h("div", { key: "grouped", className: "iso-ig" }, kids);
        }
        // `.scrollDismissesKeyboard(.immediately / .interactively)`: a scroll
        // (or a touch drag) blurs the focused field, closing the soft keyboard.
        if ((n.params || {}).dismissKeyboard && (n.params || {}).dismissKeyboard !== "never") {
          // Only the reader's own drag: the scroll's programmatic moves (it
          // follows the keyboard coming up, staying at its bottom) must not
          // close the keyboard they are making room for.
          const dismiss = () => {
            const active = document.activeElement;
            if (active && (active.tagName === "INPUT" || active.tagName === "TEXTAREA")) active.blur();
          };
          props.onTouchStart = (e) => { e.currentTarget.__isoTouchY = e.touches[0] ? e.touches[0].clientY : null; };
          props.onTouchMove = (e) => {
            const start = e.currentTarget.__isoTouchY;
            if (start != null && e.touches[0] && Math.abs(e.touches[0].clientY - start) > 12) dismiss();
          };
        }
        // `.defaultScrollAnchor(.bottom)` (a chat log): start at the bottom
        // and stay pinned there as content grows, until the user scrolls up.
        const request = (n.params || {}).scrollTo;
        const windowId = (n.params || {}).window;
        const bottom = (n.params || {}).anchor === "bottom";
        const geometryId = (n.params || {}).geometry;
        const phaseId = (n.params || {}).phase;
        if (bottom || request || windowId || documentScrolled || geometryId || phaseId) {
          return h(ManagedScroll, { key, divProps: props, request, windowId, doc: documentScrolled, id: n.key || key, bottom, epoch: (n.params || {}).epoch, rows: (n.params || {}).rows, geometryId, phaseId }, kids);
        }
        return h("div", props, kids);
      case "image": {
        const given = resolveImageSource(n.src);
        const src = /^(https?:|data:|blob:)/.test(given) ? given : assetBase + n.src + (n.src.includes(".") ? "" : ".png");
        props.src = src;
        // Its size as SwiftUI gives it. Not `.resizable()`: its own,
        // whatever it is offered, spilling over a smaller frame. `.resizable()`
        // alone: all it is offered, stretched. `.scaledToFit()`: the largest
        // box of its proportions inside that. `.scaledToFill()`: all of it,
        // the picture covering it and spilling over (a `.clipped()` around
        // it cuts that; Safari and Firefox always cut it).
        const perPoint = Number((n.params || {}).perPoint) || 1;
        const scaling = !n.resizable ? "own" : !n.fit ? "fill" : (n.params || {}).stretch ? "stretch" : "fit";
        // Where it has as much room as it wants one way, the other way's
        // offer sizes it; its own size where neither has an end.
        const freeW = widthIsFree && n.width == null, freeH = heightIsFree && n.height == null;
        // The picture, with how large a browser is to think it. (`src` with a
        // density beside it would be a second choice of one size.)
        // (A comma at an address's end would end it there: with an empty
        // fragment after it, it doesn't.)
        const give = (size) => {
          props.srcSet = `${src.replace(/\s/g, encodeURIComponent).replace(/,$/, ",#")} ${size}`;
          if (size !== "1w" || src.startsWith("data:")) delete props.src;
        };
        if (n.width == null && n.height == null && scaling !== "own") {
          s.minWidth = 0; s.minHeight = 0;
          if (freeW && freeH) {
            Object.assign(s, { flexShrink: 0, maxWidth: "none" });
            if (perPoint !== 1) give(`${perPoint}x`);
          }
          else if (scaling === "stretch") {
            s.width = freeW ? "auto" : 0; s.height = freeH || parentAxis === "h" ? "auto" : "100%";
            // (Wide as it is offered by its least width: its pixels don't
            // count when what is around it shares out a row.)
            if (!freeW) s.minWidth = parentAxis === "h" ? 0 : "100%";
            if (freeW || freeH) s.flexGrow = s.flexShrink = 0;
            // (An equal share of what its stack has left.)
            else if (parentAxis === "h" || parentAxis === "v") s.flexBasis = 0;
            // Its own length where there is no end, which an <img> would
            // take from its proportions.
            if (freeW || freeH) {
              const own = (img) => { if (img && img.naturalWidth) img.style[freeH ? "height" : "width"] = `${(freeH ? img.naturalHeight : img.naturalWidth) / perPoint}px`; };
              props.onLoad = (e) => own(e.currentTarget || e.target);
              props.ref = own;
            }
          } else if (freeH) Object.assign(s, { width: "100%", height: "auto" });
          else if (freeW) Object.assign(s, { width: "auto", height: parentAxis === "h" ? "auto" : "100%", maxWidth: "none", flexShrink: 0 });
          else if (scaling === "fill") Object.assign(s, { width: 0, minWidth: parentAxis === "h" ? 0 : "100%", height: "100%" });
          else {
            // An <img> only ever shrinks to its limits, keeping its
            // proportions. So it is told its picture is 500 times as large,
            // and shrinks to the largest box that fits.
            give("1w");
            props.sizes = "500px";
            s.maxWidth = s.maxHeight = "100%";
          }
        } else if (scaling === "own") {
          if (perPoint !== 1) give(`${perPoint}x`);
          Object.assign(s, { maxWidth: "none", flexShrink: 0, minWidth: "auto", minHeight: "auto" });
        }
        const drawn = { own: "fill", stretch: "fill", fit: "contain", fill: "cover" }[scaling];
        s.objectFit = drawn;
        if (scaling === "fill") s.overflow = "visible";
        // `.renderingMode(.template)`: the picture's shape (its alpha) in
        // the colour, as a mask over a fill; the <img> keeps its size, its
        // own pixels moved out of its box.
        const template = (n.params || {}).template;
        if (template) {
          const mask = `url("${src.replace(/"/g, '\\"')}")`;
          s.objectPosition = "-99999px 0";
          s.overflow = "clip";
          s.backgroundColor = template;
          s.maskImage = s.WebkitMaskImage = mask;
          s.maskSize = s.WebkitMaskSize = drawn === "fill" ? "100% 100%" : drawn;
          s.maskRepeat = s.WebkitMaskRepeat = "no-repeat";
          s.maskPosition = s.WebkitMaskPosition = "center";
        }
        return h("img", props);
      }
      case "textField":
        return h(TextInput, { key: n.id || key, n: { ...n, baseStyle: s } });
      case "slider": {
        // Its length in steps, or a fraction: any, however long its range.
        const steps = Number((n.params || {}).steps) || 0;
        const length = steps || 1;
        props.type = "range";
        props.min = 0;
        props.max = length;
        props.step = steps ? 1 : "any";
        props.value = (n.v || 0) * length;
        props.disabled = !n.edit;
        props.className = [props.className, "iso-range", isDesktop() && "iso-range-mac"].filter(Boolean).join(" ");
        s["--iso-at"] = Math.min(1, Math.max(0, Number(n.v) || 0));
        s.alignSelf = "stretch";
        return h(SliderInput, { key: n.id || key, n, length, props });
      }
      case "progress":
        // `.progressViewStyle(.linear)` with no value: an indeterminate bar.
        if (n.v == null && (n.params || {}).pstyle === "linear") {
          props.role = "progressbar";
          Object.assign(s, { alignSelf: "stretch", flex: "none", height: 4, borderRadius: 2, overflow: "hidden",
                             position: "relative", background: "rgba(120,120,128,0.24)" });
          return h("div", props, h("div", { className: "iso-indeterminate" }));
        }
        // `.progressViewStyle(.circular)` with a value: a ring filled to it.
        if (n.v != null && (n.params || {}).pstyle === "circular") {
          const fraction = Math.min(1, Math.max(0, Number(n.v) || 0));
          props.role = "progressbar";
          props["aria-valuemin"] = 0;
          props["aria-valuemax"] = 1;
          props["aria-valuenow"] = fraction;
          Object.assign(s, { width: 22, height: 22, flex: "none" });
          const ring = 2 * Math.PI * 9;
          return h("svg", { ...props, viewBox: "0 0 22 22" },
            h("circle", { cx: 11, cy: 11, r: 9, fill: "none", stroke: "rgba(120,120,128,0.3)", strokeWidth: 2.5 }),
            h("circle", { cx: 11, cy: 11, r: 9, fill: "none", stroke: "var(--iso-tint)", strokeWidth: 2.5,
                          strokeDasharray: `${fraction * ring} ${ring}`, transform: "rotate(-90 11 11)", strokeLinecap: "round" }));
        }
        if (n.v == null) {
          props.className = ((props.className || "") + " iso-spinner").trim();
          // `.controlSize`: the small spinner is 16px (Apple's), mini 12.
          const size = (n.params || {}).size;
          if (size === "small") { s.width = 16; s.height = 16; s.borderWidth = 2; }
          else if (size === "mini") { s.width = 12; s.height = 12; s.borderWidth = 1.5; }
          else if (size === "large") { s.width = 32; s.height = 32; s.borderWidth = 3; }
          return h("div", props);
        }
        // A linear bar as iOS draws one: a 4pt capsule track with the fill
        // in the tint (the accent unless `.tint` says otherwise), rather
        // than the browser's own <progress>, which differs per browser.
        const fraction = Math.min(1, Math.max(0, Number(n.v) || 0));
        props.role = "progressbar";
        props["aria-valuemin"] = 0;
        props["aria-valuemax"] = 1;
        props["aria-valuenow"] = fraction;
        s.alignSelf = "stretch";
        s.flex = "none";
        s.height = 4;
        s.borderRadius = 2;
        s.overflow = "hidden";
        s.position = "relative";
        s.background = "rgba(120,120,128,0.24)";
        return h("div", props, h("div", {
          style: { position: "absolute", left: 0, top: 0, bottom: 0, width: `${fraction * 100}%`, borderRadius: 2, background: "var(--iso-tint)" },
        }));
      case "shape":
      case "gradient": {
        const held = sizedByFrame || {};
        const across = n.width ?? held.width, down = n.height ?? held.height;
        const centred = n.shape === "circle" && !(across != null && across === down);
        // `.trim` on a circle: the stroked arc of a ring, drawn as SVG.
        const trim = (n.params || {}).trim;
        if (trim && n.shape === "circle" && n.stroke) {
          const [from, to] = trim.split(",").map(Number);
          const width = n.strokeWidth || 1;
          const span = Math.max(0, Math.min(1, (to || 0) - (from || 0)));
          if (centred || (n.width == null && n.height == null)) {
            // Sized from outside (a frame on a wrapper: a rotation, an
            // overlay): the ring fills its box, the arc measured in
            // fractions of the circle (pathLength 1) and the radius from
            // the box's own width.
            const filled = { display: "block", overflow: "visible", width: "100%", height: "100%" };
            const ring = (more) => h("svg", more, h("circle", {
              pathLength: 1,
              fill: "none", stroke: rgba(n.stroke), strokeWidth: width, strokeLinecap: "round",
              strokeDasharray: `${span} 1`,
              style: {
                cx: "50%", cy: "50%", r: `calc(50% - ${width / 2}px)`,
                transformBox: "fill-box", transformOrigin: "center",
                transform: `rotate(${360 * (from || 0)}deg)`,
              },
            }));
            if (!centred) return ring({ ...props, style: { ...s, ...filled } });
            if (n.width == null) s.width = "100%";
            if (n.height == null) s.height = "100%";
            s.position = s.position || "relative";
            return h("div", props, inCircle({}, ring({ style: filled })), ...kids);
          }
          const size = n.width || n.height;
          const radius = (size - width) / 2;
          const circumference = 2 * Math.PI * radius;
          return h("svg", {
            ...props,
            width: size, height: size, viewBox: `0 0 ${size} ${size}`,
            style: { ...s, display: "block", overflow: "visible" },
          }, h("circle", {
            cx: size / 2, cy: size / 2, r: radius,
            fill: "none", stroke: rgba(n.stroke), strokeWidth: width, strokeLinecap: "round",
            strokeDasharray: `${circumference * span} ${circumference}`,
            // SVG starts at 3 o'clock, as SwiftUI's trim does.
            transform: `rotate(${360 * (from || 0)} ${size / 2} ${size / 2})`,
          }));
        }
        // An app's own shape: its path in the unit square (the `path`
        // param: M/L/Z/R/Q/E), drawn as SVG stretched to the box.
        const custom = (n.params || {}).path;
        if (custom) {
          if (n.width == null && !n.expandW && !(sizedByFrame && sizedByFrame.w)) s.minWidth = 10;
          if (n.height == null && !n.expandH && !(sizedByFrame && sizedByFrame.h)) s.minHeight = 10;
          s.position = s.position || "relative";
          const width = n.strokeWidth || 1;
          const drawn = h("svg", {
            key: "path", viewBox: "0 0 1 1", preserveAspectRatio: "none",
            style: { position: "absolute", left: 0, top: 0, width: "100%", height: "100%", display: "block", overflow: "visible", pointerEvents: "none" },
          }, h("path", {
            d: svgPathData(custom),
            fill: n.fill ? rgba(n.fill) : "none",
            stroke: n.stroke ? rgba(n.stroke) : "none", strokeWidth: width, vectorEffect: "non-scaling-stroke",
            ...svgStrokeStyle((n.params || {}).strokeStyle),
          }));
          const sizeId = (n.params || {}).pathSize;
          if (sizeId) {
            return h(PathSizeBox, { key, divProps: props, sizeId, pathFor: (n.params || {}).pathFor || "", drawn }, kids);
          }
          return h("div", props, drawn, ...kids);
        }
        if (n.shape === "circle" && !centred) s.borderRadius = "50%";
        if (n.shape === "capsule") s.borderRadius = 9999;
        if (n.fill) s.background = fillCSS(n);
        // What the box would draw, the circle in it draws.
        const round = {};
        if (centred) {
          s.position = s.position || "relative";
          for (const name of ["background", "boxShadow", "backdropFilter", "WebkitBackdropFilter"]) {
            if (s[name] == null) continue;
            round[name] = s[name];
            delete s[name];
          }
        }
        // A StrokeStyle's dashes, caps and joins (the `strokeStyle` param, as
        // Apple's host and Compose read it), which a border can't draw: the
        // outline as SVG over the box, inset half its width as the border is.
        // (A capsule's corner is half its shorter side, which an SVG rect
        // can't say: it keeps the border, solid.)
        const strokeStyle = (n.params || {}).strokeStyle;
        if (n.stroke && strokeStyle && n.shape !== "capsule") {
          const width = n.strokeWidth || 1;
          const inset = width / 2;
          const paint = { fill: "none", stroke: rgba(n.stroke), strokeWidth: width, ...svgStrokeStyle(strokeStyle) };
          // As attributes what needs no calc() (older WebKit takes few of
          // SVG 2's geometry properties as CSS); the sizes, in style.
          const outline = n.shape === "circle"
            ? h("ellipse", { ...paint, cx: "50%", cy: "50%", style: { rx: `calc(50% - ${inset}px)`, ry: `calc(50% - ${inset}px)` } })
            : h("rect", { ...paint, x: inset, y: inset, rx: Math.max(0, (n.radius || 0) - inset),
                style: { width: `calc(100% - ${width}px)`, height: `calc(100% - ${width}px)` } });
          if (n.width == null && !n.expandW && !(sizedByFrame && sizedByFrame.w)) s.minWidth = 10;
          if (n.height == null && !n.expandH && !(sizedByFrame && sizedByFrame.h)) s.minHeight = 10;
          s.position = s.position || "relative";
          s.display = "grid";
          s.placeItems = "center";
          const dashed = h("svg", {
            key: "stroke",
            style: { position: "absolute", left: 0, top: 0, width: "100%", height: "100%", display: "block", overflow: "visible", pointerEvents: "none" },
          }, outline);
          return h("div", props, centred ? inCircle({ ...round, position: "relative" }, dashed) : dashed, ...kids);
        }
        if (n.stroke) (centred ? round : s).border = `${n.strokeWidth || 1}px solid ${rgba(n.stroke)}`;
        if (n.width == null && !n.expandW && !(sizedByFrame && sizedByFrame.w)) s.minWidth = 10;
        if (n.height == null && !n.expandH && !(sizedByFrame && sizedByFrame.h)) s.minHeight = 10;
        s.display = "grid";
        s.placeItems = "center";
        if (centred) return h("div", props, inCircle(round), ...kids);
        return h("div", props, kids);
      }
      case "hostView":
        if (n.view === "navstack") return navStack(n, key, kids, ownsEdgeScroll);
        if (n.view === "navsplit") return navSplit(n, key, kids);
        if (n.view === "tabs") {
          if ((n.params || {}).style === "sidebarAdaptable") {
            return h(SidebarTabs, { key, n, kids });
          }
          // `.toolbarVisibility(.hidden, for: .tabBar)` on the tab shown, or
          // the selected tab's navigation bar took the pill: content only.
          if ((n.params || {}).barHidden === "1"
              || ((n.params || {}).style === "tabBarOnly" && tabPill && tabPill.consumed)) {
            return h("div", {
              key,
              style: { display: "flex", flexDirection: "column", flex: 1, minHeight: 0, alignSelf: "stretch", width: "100%" },
            }, kids);
          }
          if ((n.params || {}).style === "tabBarOnly") {
            // iPad / macOS-15 `.tabBarOnly` with a non-navigation tab root:
            // a centered segmented pill in a slim strip at the TOP.
            const p = n.params || {};
            const dark = p.dark === "1";
            const count = Number(p.count || 0);
            const labels = [];
            for (let i = 0; i < count; i++) labels.push(p["label" + i] || "");
            return h("div", {
              key,
              style: { display: "flex", flexDirection: "column", flex: 1, minHeight: 0, alignSelf: "stretch", width: "100%" },
            },
              h("div", {
                key: "topbar",
                style: {
                  display: "flex", justifyContent: "center", alignItems: "center", flex: "none",
                  padding: "6px 12px", background: "transparent",
                },
              }, h(Segmented, {
                options: labels, badges: labels.map((_, i) => p["badge" + i]), selected: Number(p.selected || 0), dark, compact: true,
                onSelect: (i) => sendEvent(n.edit, String(i)),
              })),
              h("div", { key: "content", style: { display: "flex", flexDirection: "column", flex: 1, minHeight: 0 } }, kids));
          }
          // Semantic tabs → the selected tab's content over the bottom bar.
          return h("div", {
            key,
            style: { display: "flex", flexDirection: "column", flex: 1, minHeight: 0, alignSelf: "stretch", width: "100%" },
          },
            h("div", { key: "content", style: { display: "flex", flexDirection: "column", flex: 1, minHeight: 0 } }, kids),
            h(R.Fragment, { key: "bar" }, tabBar({ edit: n.edit, params: n.params })));
        }
        return hostView(n, props, kids);
      case "presentation":
        return presentation(n, kids);
      default: {
        // `.background(view)` / `.overlay(view)` layers: absolutely placed
        // over the box's area, behind (z -1) or over (z 1) the content.
        const layerOf = (i) => (((n.ch || [])[i] || {}).params || {}).layer;
        // Whether a layer's subtree has anything that answers to a pointer:
        // a tap, a drag, an edit channel, or a kind that handles its own
        // input (a scroll, a control, a map).
        const layerUsable = (node) => {
          if (!node) return false;
          if (node.tap || node.drag || node.edit) return true;
          if (LAYER_INPUT_KINDS.has(node.k)) return true;
          return (node.ch || []).some(layerUsable);
        };
        // A layer capped by `.frame(maxWidth:)` under the modifiers around
        // it is offered the box's width, as SwiftUI's overlays offer their
        // size: it takes the lesser of its cap and the box, not its
        // content's width (a menu `.frame(maxWidth: 360)` over a composer).
        const layerCappedW = (node) => cappedWidth(node) != null;
        if ((n.ch || []).some((c) => c.params && c.params.layer)) {
          s.position = "relative";
          s.zIndex = 0;
          const wrap = (kid, i, z) => {
            // `.overlay(alignment:)` / `.background(alignment:)`.
            const [ah, av] = ((((n.ch || [])[i] || {}).params || {}).layerAlign || "center,center").split(",");
            // A view its alignment guide moved out of the box floats above
            // the screen's bars (param "float"): a layer of its own.
            if ((((n.ch || [])[i] || {}).params || {}).float === "1") {
              return h(FloatingLayer, {
                key: `layer${i}`,
                zIndex: presentedZ(50) ?? 10,
                alignItems: av === "start" ? "flex-start" : av === "end" ? "flex-end" : "center",
                justifyContent: ah === "start" ? "flex-start" : ah === "end" ? "flex-end" : "center",
                growW: !!((n.ch || [])[i] || {}).growW || layerCappedW((n.ch || [])[i]),
                growH: !!((n.ch || [])[i] || {}).growH,
              }, kid);
            }
            // The layer box itself is pointer-transparent (a corner pencil
            // must not swallow the page's touch scrolling). Its content is
            // pointer-transparent too unless something in it can be used:
            // a stroked border or a shape backdrop fills the box, and a
            // greedy layer that takes pointer events sits on top of every
            // button beneath it.
            const usable = layerUsable((n.ch || [])[i]);
            return h("div", {
              key: `layer${i}`,
              style: {
                // Not clipped to the box, as SwiftUI's overlays and
                // backgrounds aren't: a view moved out of it (a menu floated
                // above a composer by its alignment guide) still shows.
                position: "absolute", inset: 0, display: "flex", zIndex: z, overflow: "visible",
                pointerEvents: "none",
                alignItems: av === "start" ? "flex-start" : av === "end" ? "flex-end" : "center",
                justifyContent: ah === "start" ? "flex-start" : ah === "end" ? "flex-end" : "center",
              },
            }, h("div", {
              style: {
                // A column, as the box's content is laid out: a layer's view
                // greedy across (rows `.frame(maxWidth: .infinity)`)
                // stretches across it, one greedy down grows down it.
                pointerEvents: usable ? HITS : "none", display: "flex", flexDirection: "column", minWidth: 0, minHeight: 0,
                // A greedy layer (a shape backdrop, a stroked border) fills
                // the box; content-sized layers sit at their alignment.
                width: (n.ch || [])[i] && ((n.ch || [])[i].growW || layerCappedW((n.ch || [])[i])) ? "100%" : undefined,
                height: (n.ch || [])[i] && (n.ch || [])[i].growH ? "100%" : undefined,
                // A capped layer at its alignment within the box's width.
                alignItems: ah === "start" ? "flex-start" : ah === "end" ? "flex-end" : "center",
              },
            }, kid));
          };
          kids = kids.map((kid, i) => {
            const layer = layerOf(i);
            return layer === "background" ? wrap(kid, i, -1) : layer === "overlay" ? wrap(kid, i, 1) : kid;
          });
          // `.mask(alignment:_:)`: the box clipped to its mask's shape, at
          // its fixed width and height (else the box's) and alignment.
          // A shape mask is what a CSS clip-path draws; a mask of other
          // views (text, a gradient's fade) isn't, and leaves it unmasked.
          const maskIndex = (n.ch || []).findIndex((c) => c.params && c.params.layer === "mask");
          if (maskIndex >= 0) {
            const clip = maskClipPath(n.ch[maskIndex]);
            if (clip) s.clipPath = clip;
            kids = kids.filter((_, i) => layerOf(i) !== "mask");
          }
        }
        if (kids.length > 0) {
          s.display = "flex";
          // A positioning context for `.position`ed children.
          if (!s.position) s.position = "relative";
          s.flexDirection = "column";
          s.alignItems = alignCSS[n.alignH] || "center";
          s.justifyContent = alignCSS[n.alignV] || "center";
          // Shrinkable by default, down to the frames in it, or to a
          // `.frame(minWidth:minHeight:)` of its own (a chat log that is at
          // least the viewport tall, bottom-aligned).
          const least = rigidSize(n);
          s.minHeight = least.h;
          s.minWidth = least.w;
        }
        // Semantic list rows carry a `cell` role instead of baked-in
        // chrome — this host's row idiom: comfortable padding, a minimum
        // touch height, and a hairline separator.
        const { outline, part } = n.params || {};
        if (outline != null && n.tap) props["aria-expanded"] = outline === "1" ? "true" : "false";
        if (part === "chevron") {
          props.className = ((props.className || "") + " iso-chevron").trim();
          // (The row says what it is, and whether it is open.)
          if (!n.tap) props["aria-hidden"] = "true";
          else props["aria-label"] = "Expand or collapse";
        }
        if ((n.params || {}).cell) {
          props["data-iso-cell"] = "1";
          if (n.key) props["data-iso-key"] = n.key;
        }
        if ((n.params || {}).cell === "row") {
          const selected = (n.params || {}).selected === "1";
          // `.listRowSeparator(.hidden)` on this row, or the list's.
          const separators = currentListSeparators && (n.params || {}).noSeparator !== "1";
          // In an outline: a level further in for each group around it.
          const indent = 20 * Number((n.params || {}).level || 0);
          if (indent) s["--iso-indent"] = `${indent}px`;
          // Rows off screen skip layout and paint (sized as last laid out),
          // the way a collection view only lays out what is visible.
          s.contentVisibility = "auto";
          s.containIntrinsicSize = "auto 44px";
          // A row with a view behind it (`.listRowBackground(view)`) draws
          // its own ground and selection: the list paints neither.
          const ownBg = (n.params || {}).rowOwnBg === "1";
          if (currentListStyle === "sidebar" && ownBg) {
            // The sidebar's width, its padding the app's (the sides it left
            // to the list the Mac's).
            s.padding = rowPadding(n.params, [5, 10, 5, 10]); s.minHeight = 28; s.width = "100%";
            s.boxSizing = "border-box"; s.justifyContent = "center"; s.fontSize = 13;
          } else if (currentListStyle === "sidebar") {
            // macOS sidebar rows: compact, no separators, a rounded accent
            // selection with a white label.
            s.padding = `5px 10px 5px ${10 + indent}px`; s.minHeight = 28; s.margin = "1px 10px"; s.borderRadius = 6; s.width = "calc(100% - 20px)"; s.alignSelf = "flex-start";
            s.boxSizing = "border-box"; s.justifyContent = "center"; s.fontSize = 13;
            props.className = ((props.className || "") + " iso-sb-row" + (selected ? " iso-sb-selected" : "")).trim();
            // The Mac's selected row in a focused sidebar (its selected
            // content colour), not the plain system blue.
            if (selected) s.background = "var(--iso-mac-selection)";
          } else {
            // The platform's row metrics, unless the app set its own:
            // `.listRowInsets` on the row ("top,leading,bottom,trailing"),
            // `\.defaultMinListRowHeight` on the list.
            const rowInsets = rowInsetValues(n.params, currentListStyle === "insetGrouped" ? [13, 16, 13, 16] : [11, 16, 11, 16]);
            rowInsets[1] += indent;
            s.padding = `${rowInsets[0]}px ${rowInsets[3]}px ${rowInsets[2]}px ${rowInsets[1]}px`;
            // The separator runs under the content, from its leading inset
            // to its trailing one, as iOS draws it.
            s["--iso-sep-l"] = `${rowInsets[1]}px`;
            s["--iso-sep-r"] = `${rowInsets[3]}px`;
            // iOS 26's inset-grouped rows are 52pt at the least.
            s.minHeight = currentListMinRowHeight != null ? currentListMinRowHeight : currentListStyle === "insetGrouped" ? 52 : 44;
            s.boxSizing = "border-box";
            s.justifyContent = "center";
            if (currentListStyle === "insetGrouped") {
              // Selected, the cell is the system blue with its text white, as
              // an iPad's inset-grouped sidebar has it.
              props.className = ((props.className || "") + " iso-ig-row" + (separators ? "" : " iso-no-sep")
                + (selected && !ownBg ? " iso-ig-selected" : "")).trim();
              if (selected && !ownBg) s.background = "var(--iso-tint)";
            } else if (currentListStyle === "plain") {
              // Messages' inbox: the row on the page, a hairline from the
              // text column, a gray highlight for the selected row.
              props.className = ((props.className || "") + " iso-plain-row" + (separators ? "" : " iso-no-sep")).trim();
              if (selected && !ownBg) s.background = "rgba(120,120,128,0.22)";
            } else {
              if (separators) s.borderBottom = "1px solid rgba(120,120,128,0.2)";
              if (separators && indent) s.borderImage = `linear-gradient(to right, transparent ${indent}px, rgba(120,120,128,0.2) ${indent}px) 1`;
              if (selected && !ownBg) s.background = "rgba(0,136,255,0.18)";
            }
          }
        }
        if ((n.params || {}).cell === "footer" && currentListStyle === "insetGrouped") {
          props.className = ((props.className || "") + " iso-ig-footer").trim();
        }
        if ((n.params || {}).cell === "header") {
          if (currentListStyle === "insetGrouped") {
            // A header-less section's header is only the gap before it.
            const empty = !(n.ch || []).some((c) => c.k !== "box" || (c.ch || []).length);
            props.className = ((props.className || "") + " iso-ig-header" + (empty ? " iso-ig-gap" : "")).trim();
          }
          else if (currentListStyle === "sidebar") props.className = ((props.className || "") + " iso-sb-header").trim();
          else if (currentListStyle === "plain" && !(n.ch || []).some((c) => c.k !== "box" || (c.ch || []).length)) {
            // A plain list's header-less section runs on from the one before
            // it, as an iPhone's does: no gap.
            props.className = ((props.className || "") + " iso-plain-gap").trim();
          }
        }
        // A GeometryReader wrapper: measure the box the host actually laid
        // out and report it back ("<w>x<h>" on the `.geo` id), so the guest
        // rebuilds the reader's content against its CONTAINER, not the
        // canvas. The guest ignores same-size re-reports (empty patch), so
        // remounts converge.
        if ((n.params || {}).geo) {
          return h(GeometryBox, { key, divProps: props, geoId: n.params.geo }, kids);
        }
        if ((n.params || {}).fits) {
          return h(FitsBox, { key, divProps: props, axes: n.params.fits, parentAxis, grows: (n.ch || []).map((c) => [!!c.growW, !!c.growH]) }, kids);
        }
        if ((n.params || {}).ctxmenu) attachContextMenu(props, n);
        if ((n.params || {}).swipe) return h(SwipeRow, { key, n, divProps: props }, kids);
        return h(props.href ? "a" : "div", props, kids);
      }
    }
  }

  // The app's view and what is presented over it: on the wire the view is
  // in a stack with its sheets while it has any. The view is drawn in the
  // same place with and without them, or a web page or a map in it would
  // start again each time a sheet opens or closes.
  function renderPage(tree) {
    const [view, ...presented] = tree?.k === "stack" && tree.axis === "z" ? tree.ch || [] : [];
    const over = presented.length > 0 && presented.every((node) => node.k === "presentation") ? presented : [];
    // (What a page has around the app stays above it, as menus do.)
    if (container.style) container.style.isolation = over.length ? "isolate" : "";
    if (!over.length) return [render(tree, "root", "v")];
    const elements = [render(view, "root", "v")];
    renderDepth += 1;
    try {
      over.forEach((node, index) => {
        presentationLevel = index + 1;
        elements.push(render(node, node.key || `presented${index}`, "z"));
      });
    } finally {
      renderDepth -= 1;
      presentationLevel = 0;
    }
    return elements;
  }

  let lastTree = null;
  return {
    unmount() { root.unmount(); },
    // `now`: committed before this returns (layout effects included), as a
    // reader's gesture needs; otherwise whenever the DOM core schedules it.
    // The same tree as last time (a patch applied in place, or none) on the
    // same page renders nothing (`now` still commits one scheduled before).
    render(tree, now = false) {
      const page = currentPageKey();
      if (tree === lastTree && page === pageKey) {
        if (!commitPending) writeLayers();
        else if (now) RD.flushSync();
        return;
      }
      lastTree = tree;
      pageKey = page;
      commitPending = true;
      const element = h(Committed, null, renderPage(tree));
      if (now) RD.flushSync(() => root.render(element));
      else root.render(element);
    },
    // Something the nodes' rendering reads outside the tree changed (an
    // image's bytes): the next render renders every node again.
    invalidate() { generation += 1; },
    // For flat_tree's applyPatch: the compositor's attributes in place.
    layers,
    // A `Link`'s address while its press is being answered.
    get following() { return following; },
    stats: renderStats,
  };
}
