// An app's screen at every width of the window, from drawings of a few of them
// (first_screen.mjs draws, prerender.mjs writes the page).
//
// The app measures its window (a GeometryReader) and gives what it draws
// lengths in points, so a page drawn at one width is wrong at another. But
// between two of an app's breakpoints a length is a straight line of the
// window's width: 88% of it, say, or that less 40. So a stretch of widths is
// drawn at both its ends and in its middle. Where the three are one tree whose
// lengths lie on lines, it is done; otherwise it is halved, down to the pixel
// where the layout breaks. CSS then says each line (a + b·100vw) and each break
// (@media).

// The windows an app is started in: a phone's, a tablet's and a desktop's, and
// the widths each is made to be, from a small phone's to a large display's. The
// three aren't one app made wider: an app may keep what a wide window had it do
// (show the first of a list's pages, say), which one that starts on a phone
// never did. `widths` are where the first stretches end, `width` where it starts.
export const WINDOWS = [
  { name: "phone", width: 390, height: 844, widths: [280, 390, 699] },
  { name: "tablet", width: 820, height: 1180, widths: [700, 820, 1099] },
  { name: "desktop", width: 1280, height: 800, widths: [1100, 1280, 1440, 1920, 2560] },
];

// An app whose screen is another at each width (it writes the width as text,
// say) has no lines to find: after so many drawings of a window nothing more is
// halved, and the page has no more than so many trees, the narrowest stretches
// going first.
const DRAWINGS = 150, TREES = 6;

const LENGTH = /(?<![\w.#-])-?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?px\b/g;
const NUMBER = /-?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?/g;
const SVG = new Set(["svg", "g", "path", "rect", "circle", "ellipse", "line", "polygon", "polyline", "mask", "clipPath",
                     "linearGradient", "radialGradient", "stop", "pattern", "use", "text", "image"]);

/** The screen with each length of its styles as `write(index, length)` gives
 *  it, and an element's attributes as `keep(name, attributes)` does. */
function rewritten(screen, write, keep = (_, attributes) => attributes) {
  let index = 0;
  const node = (of) => {
    if (typeof of === "string") return of;
    const [name, attributes, style, children] = of;
    const css = Object.entries(style).map(([property, value]) =>
      [property, value.includes("url(") ? value : value.replace(LENGTH, (length) => write(index++, parseFloat(length)))]);
    return [name, keep(name, attributes), Object.fromEntries(css), typeof children === "string" ? children : children.map(node)];
  };
  return screen.map(node);
}

/** A screen's tree, the same text at widths that differ by lengths alone, and
 *  those lengths. Two things are neither, and are as one drawing had them: the
 *  numbers of an SVG's own attributes, which aren't CSS and can't follow the
 *  width, and the names of the app's handlers, which nothing in the page uses
 *  before the app draws its own. */
function measured(screen) {
  const lengths = [];
  const tree = rewritten(screen, (_, length) => { lengths.push(length); return "?"; }, (name, attributes) =>
    Object.fromEntries(Object.entries(attributes).map(([key, value]) => [key, key === "data-tap" ? "?"
      : SVG.has(name) && !/^(data-.*|id|class|href)$/.test(key) ? value.replace(NUMBER, "?") : value])));
  return { screen, tree: JSON.stringify(tree), lengths };
}

/** Whether a length is on the line between two others, nearly exactly, or to
 *  half a point for an app that rounds what it measures. */
function onLine(low, middle, high, share) {
  const isRounded = Math.abs(high - low) > 4 && [low, middle, high].every((length) => Number.isInteger(length * 2));
  return Math.abs(low + (high - low) * share - middle) <= (isRounded ? 0.5 : 0.02);
}
const isLine = (a, b, c) => a.tree === b.tree && b.tree === c.tree
  && a.lengths.every((length, index) => onLine(length, b.lengths[index], c.lengths[index], (b.width - a.width) / (c.width - a.width)));

/** A window drawn at as many widths as it takes: between two beside each other
 *  the screen is on their line, or they are a pixel apart. `draw(width)` gives
 *  a screen as PageNode's plain() does. The answer is `{ drawn, trees }`: each
 *  width's lengths and which tree it has, and a screen of each tree. */
export async function drawings(draw, { width: first, widths }) {
  const drawn = new Map();
  const at = async (width) => {
    if (!drawn.has(width)) drawn.set(width, { width, ...measured(await draw(width)) });
    return drawn.get(width);
  };
  await at(first);
  const halve = async (low, high) => {
    if (high.width - low.width <= 1 || drawn.size >= DRAWINGS) return;
    const middle = await at((low.width + high.width) >> 1);
    if (isLine(low, middle, high)) return;
    await halve(low, middle);
    await halve(middle, high);
  };
  for (let index = 1; index < widths.length; index += 1) await halve(await at(widths[index - 1]), await at(widths[index]));
  const trees = new Map();
  for (const { tree, screen } of drawn.values()) if (!trees.has(tree)) trees.set(tree, screen);
  const names = [...trees.keys()];
  return {
    drawn: [...drawn.values()].sort((a, b) => a.width - b.width).map(({ width, tree, lengths }) => ({ width, tree: names.indexOf(tree), lengths })),
    trees: [...trees],
  };
}

/** The drawings in stretches, each as long as its first and last have all
 *  between them on their line. */
function stretches(drawn) {
  const found = [];
  for (let first = 0; first < drawn.length;) {
    let last = first;
    while (last + 1 < drawn.length && drawn[last + 1].tree === drawn[first].tree
      && drawn.slice(first + 1, last + 1).every((middle) => isLine(drawn[first], middle, drawn[last + 1]))) last += 1;
    found.push({ from: drawn[first].width, low: drawn[first], high: drawn[last] });
    // Where the line only bends, the next starts at the bend; where the layout
    // breaks, past it.
    const next = drawn[last + 1];
    first = next && last > first && next.tree === drawn[last].tree && next.width - drawn[last].width > 1 ? last : last + 1;
  }
  return found;
}

const rounded = (number, digits) => String(+number.toFixed(digits) || 0);
/** A length on a stretch's line, as CSS. */
function onStretch({ low, high }, index) {
  const [from, to] = [low.lengths[index], high.lengths[index]];
  const slope = high.width > low.width ? (to - from) / (high.width - low.width) : 0;
  const share = rounded(slope * 100, 4), base = rounded(from - slope * low.width, 2);
  if (share === "0") return `${rounded(from, 2)}px`;
  return base === "0" ? `${share}vw` : `calc(${base}px + ${share}vw)`;
}

/** An app's screens by the window's width, from its windows' drawings. Each is
 *  `{ from, screen, lengths }`: shown from the width `from` until the next
 *  one's, its lengths that follow the window as `var(--iso-wN)`, and what those
 *  are from a width on, `[from, { name: CSS }]` in order. */
export function screensByWidth(windows) {
  const screens = new Map(windows.flatMap(({ trees }) => trees));
  const drawn = windows.flatMap(({ drawn, trees }) => drawn.map((drawing) => ({ ...drawing, tree: trees[drawing.tree][0] })));
  const runs = [];
  for (const stretch of stretches(drawn)) {
    if (runs.at(-1)?.[0].low.tree === stretch.low.tree) runs.at(-1).push(stretch);
    else runs.push([stretch]);
  }
  while (runs.length > TREES) {
    const reach = runs.map((run, index) => (runs[index + 1]?.[0].from ?? Infinity) - run[0].from);
    runs.splice(reach.indexOf(Math.min(...reach)), 1);
  }
  runs[0][0].from = 0;
  return runs.map((run) => {
    const names = new Map(), rules = run.map(({ from }) => [from, {}]);
    const screen = rewritten(screens.get(run[0].low.tree), (index) => {
      const values = run.map((stretch) => onStretch(stretch, index));
      if (values.every((value) => value === values[0]) && !values[0].includes("vw")) return values[0];
      const key = values.join();
      if (!names.has(key)) {
        names.set(key, `--iso-w${names.size}`);
        values.forEach((value, at) => { if (value !== values[at - 1]) rules[at][1][names.get(key)] = value; });
      }
      return `var(${names.get(key)})`;
    });
    return { from: run[0].from, screen, lengths: rules.filter(([, set]) => Object.keys(set).length) };
  });
}
