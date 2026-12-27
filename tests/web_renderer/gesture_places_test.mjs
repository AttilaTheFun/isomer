// Where a tap and a drag are, for an app that asks: in the view (moved and
// scaled as it is drawn) or in the window. A drag with no distance to move
// first begins with the press and ends with it.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");
const text = { k: "text", v: "Go" };

async function draw(node) {
  const container = body.appendChild(new FakeNode("div"));
  const events = [];
  createDOMTreeRenderer({ container, sendEvent: (id, value) => events.push(`${id}=${value}`) })
    .render({ k: "stack", axis: "v", ch: [node] });
  await committed();
  // The view, drawn at (10, 20) at twice its size.
  const place = (element) => {
    element.offsetWidth = 50;
    element.getBoundingClientRect = () => ({ left: 10, top: 20, right: 110, bottom: 60, x: 10, y: 20, width: 100, height: 40 });
    return element;
  };
  return { events, place, all: container.all() };
}
const send = (element, type, x, y, more = {}) => element.dispatchEvent({
  type, target: element, currentTarget: element, clientX: x, clientY: y, pointerId: 1, pointerType: "touch",
  button: 0, detail: 1, preventDefault() {}, stopPropagation() {}, ...more,
});

for (const [space, expected] of [["local", "20,10"], ["global", "50,40"]]) {
  const { events, place, all } = await draw({ k: "box", tap: "tap", params: { tapAt: space }, ch: [text] });
  const element = place(all.find((e) => e.attributes["data-tap"] === "tap"));
  send(element, "click", 50, 40);
  check(`a tap's place (${space})`, events, [`tap=${expected}`]);
  events.length = 0;
  send(element, "click", 0, 0, { detail: 0 });
  check(`a keyboard's press has none (${space})`, events, ["tap="]);
}
{
  const { events, place, all } = await draw({ k: "box", tap: "tap", ch: [text] });
  send(place(all.find((e) => e.attributes["data-tap"] === "tap")), "click", 50, 40);
  check("a tap that doesn't ask", events, ["tap="]);
}

const dragged = (all) => all.find((e) => e.listeners.pointermove?.size);
{
  const { events, place, all } = await draw({ k: "box", drag: "drag", params: { dragMin: "0", dragAt: "1" }, ch: [text] });
  const element = place(dragged(all));
  let captured = 0;
  element.setPointerCapture = () => { captured += 1; };
  send(element, "pointerdown", 50, 40);
  send(element, "pointerup", 50, 40);
  check("a still press with no least distance", events, ["drag=changed:0,0,20,10", "drag=ended:0,0,20,10"]);
  check("the press is captured", captured, 1);
  events.length = 0;
  send(element, "pointerdown", 50, 40);
  send(element, "pointermove", 56, 48);
  send(element, "pointerup", 56, 48);
  check("a drag says where it began", events,
        ["drag=changed:0,0,20,10", "drag=changed:6,8,20,10", "drag=ended:6,8,20,10"]);
}
{
  // A finger the browser takes over to scroll the page: the drag didn't end.
  const { events, place, all } = await draw({ k: "box", drag: "drag", params: { dragMin: "0", dragAt: "1", magnify: "pinch" }, ch: [text] });
  const element = place(dragged(all));
  send(element, "pointerdown", 50, 40);
  send(element, "pointercancel", 50, 40);
  check("a press the browser takes over", events, ["drag=changed:0,0,20,10", "drag=cancelled", "pinch=cancelled"]);
  events.length = 0;
  send(element, "pointerdown", 50, 40);
  send(element, "pointerup", 50, 40);
  check("the press after it", events, ["drag=changed:0,0,20,10", "drag=ended:0,0,20,10", "pinch=ended:1"]);
}
{
  // A button inside keeps its press until the finger moves.
  const { place, all } = await draw({ k: "box", drag: "drag", params: { dragMin: "0", dragAt: "1" }, ch: [{ k: "box", tap: "inner", ch: [text] }] });
  const element = place(dragged(all)), inner = all.find((e) => e.attributes["data-tap"] === "inner");
  let captured = 0;
  element.setPointerCapture = () => { captured += 1; };
  send(element, "pointerdown", 50, 40, { target: { closest: () => inner } });
  send(element, "pointermove", 51, 40);
  check("a button inside keeps a press", captured, 0);
  send(element, "pointermove", 58, 40);
  check("a drag from it is the view's", captured, 1);
}
{
  const { events, place, all } = await draw({ k: "box", drag: "drag", params: { dragMin: "10", dragAt: "1", dragSpace: "global" }, ch: [text] });
  const element = place(dragged(all));
  send(element, "pointerdown", 50, 40);
  send(element, "pointerup", 50, 40);
  check("a still press of an ordinary drag", events, []);
  send(element, "pointerdown", 50, 40);
  send(element, "pointermove", 70, 40);
  send(element, "pointerup", 70, 40);
  check("a drag in the window", events, ["drag=changed:20,0,50,40", "drag=ended:20,0,50,40"]);
}
{
  const { events, place, all } = await draw({ k: "box", drag: "drag", params: { dragMin: "10" }, ch: [text] });
  const element = place(dragged(all));
  send(element, "pointerdown", 50, 40);
  send(element, "pointermove", 70, 40);
  send(element, "pointerup", 70, 40);
  check("a drag that doesn't ask", events, ["drag=changed:20,0", "drag=ended:20,0"]);
}

if (failures) { console.log(`${failures} failed`); process.exit(1); }
console.log("gesture_places: all passed");
process.exit(0);
