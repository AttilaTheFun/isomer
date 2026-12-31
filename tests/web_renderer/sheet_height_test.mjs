// How tall a desktop sheet is: as its content, the tallest column's in a
// split view, and never less than a frame's `minHeight`; and how wide a
// frame asks it to be.

import { sheetContentHeight, sheetContentWidth } from "./dom_renderer.js";

let failures = 0;
function check(name, found, expected) {
  const ok = found === expected;
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${found}, expected ${expected}`);
}

/** A box laid out by hand: its top and height, as drawn at `scale`. */
class Box {
  constructor(height, { top = 0, style = {}, marks = [], own = null } = {}, children = []) {
    Object.assign(this, { height, top, marks, own, children, scrollTop: 0, parentElement: null });
    this.style = { height: "", alignSelf: "stretch", ...style };
    for (const child of children) child.parentElement = this;
  }
  // `own`: how tall it is when it is as tall as its content.
  get offsetHeight() { return this.style.height === "max-content" ? this.own : this.height; }
  get clientHeight() { return this.offsetHeight; }
  getBoundingClientRect() {
    return { top: this.top * scale, bottom: (this.top + this.height) * scale, height: this.height * scale };
  }
  contains(other) { return other === this || this.children.some((child) => child.contains(other)); }
  querySelectorAll(selector) {
    return this.children.flatMap((child) => [
      ...(child.marks.some((mark) => selector.includes(`[${mark}]`)) ? [child] : []), ...child.querySelectorAll(selector)]);
  }
}
let scale = 1;
globalThis.getComputedStyle = (box) => box.style;

const scroll = (height, held, top = 0, inside = []) =>
  new Box(height, { top, marks: ["data-iso-scroll"], style: { overflowY: "auto" } }, [new Box(held, { top }), ...inside]);
const column = (height, children, own = null) => new Box(height, { marks: ["data-iso-column"], own }, children);
const panel = (height, children) => new Box(height, {}, children);
/** A column under a 52 point bar. */
const barred = (height, held) => column(height, [new Box(52), scroll(height - 52, held, 52)]);

check("a form's rows", sheetContentHeight(panel(740, [scroll(740, 300)])), 300);
check("under a bar", sheetContentHeight(panel(740, [barred(740, 300)])), 352);
check("nothing that scrolls", sheetContentHeight(panel(740, [new Box(740)])), null);
check("the taller column, the second",
  sheetContentHeight(panel(740, [column(740, [scroll(740, 90)]), barred(740, 400)])), 452);
check("the taller column, the first",
  sheetContentHeight(panel(740, [column(740, [scroll(740, 500)]), barred(740, 400)])), 500);
check("the same once fitted",
  sheetContentHeight(panel(452, [column(452, [scroll(452, 90)]), barred(452, 400)])), 452);
check("a column that doesn't scroll",
  sheetContentHeight(panel(740, [column(740, [scroll(740, 90)]), column(740, [new Box(740)], 310)])), 310);
check("a scroll in a scroll, which keeps its own height",
  sheetContentHeight(panel(740, [scroll(740, 300, 0, [scroll(200, 900)])])), 300);

const framed = (height) => panel(height, [
  new Box(Math.max(height, 440), { style: { minHeight: "440px" } }, [scroll(Math.max(height, 440), 90)])]);
check("a frame's minHeight", sheetContentHeight(framed(740)), 440);
check("the same in a panel too short for it", sheetContentHeight(framed(240)), 440);

const wide = (style, children = [new Box(90), new Box(90)]) => new Box(440, { style }, children);
check("no frame, no width asked", sheetContentWidth(panel(740, [barred(740, 300)])), 0);
check("a frame's minWidth", sheetContentWidth(panel(440, [new Box(440, {}, [wide({ minWidth: "600px" })])])), 600);
check("a frame's width", sheetContentWidth(panel(440, [wide({ width: "800px" })])), 800);
check("a width that isn't points", sheetContentWidth(panel(440, [wide({ width: "100%" })])), 0);
check("one around what scrolls, under a bar",
  sheetContentWidth(panel(440, [wide({}, [new Box(52), wide({ minWidth: "700px" }, [scroll(380, 90)])])])), 700);
check("one beside something else is not the sheet's",
  sheetContentWidth(panel(440, [wide({}, [new Box(52), wide({ width: "900px" })])])), 0);

scale = 0.97;
check("while the sheet opens, scaled down",
  Math.round(sheetContentHeight(panel(740, [column(740, [scroll(740, 90)]), barred(740, 400)]))), 452);

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
