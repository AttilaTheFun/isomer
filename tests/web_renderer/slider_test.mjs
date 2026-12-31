// A `Slider` is the browser's own: with no step it takes any value, however
// long its range; with one, a key moves it a whole step. A disabled one is
// the browser's disabled one.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");
const read = (element, name) => String(element.attributes[name] ?? element[name] ?? "");

async function draw(node) {
  const container = body.appendChild(new FakeNode("div")), events = [];
  createDOMTreeRenderer({ container, sendEvent: (...event) => events.push(event) })
    .render({ k: "stack", axis: "v", ch: [{ k: "slider", v: "0.5", edit: "edit", ...node }] });
  await committed();
  const input = container.all().find((element) => element.localName === "input");
  const move = (value) => {
    input.value = value;
    const event = { target: input, currentTarget: input, preventDefault() {}, stopPropagation() {} };
    for (const type of ["input", "change"]) input.dispatchEvent({ ...event, type });
    return events.pop();
  };
  const send = (target, type, more = {}) => target.dispatchEvent({ type, target, currentTarget: target, button: 0, preventDefault() {}, stopPropagation() {}, ...more });
  const said = (act) => { events.length = 0; act({ send, input, set: (value) => { input.value = value; send(input, "input"); } }); return events.map(([, value]) => value); };
  return { said, of: ["min", "max", "step", "value"].map((name) => read(input, name)), off: input.disabled === true || "disabled" in input.attributes, move,
           at: String(input.style["--iso-at"] ?? input.style.getPropertyValue?.("--iso-at")) };
}

{
  const { of, off, move, at } = await draw({});
  check("with no step, any value", [of, off], [["0", "1", "any", "0.5"], false]);
  check("its track is filled to its value", at, "0.5");
  check("as it is", move("0.0625"), ["edit", "0.0625"]);
}
{
  const { of, move } = await draw({ params: { steps: "4.0" } });
  check("with four steps, four", of, ["0", "4", "1", "2"]);
  check("the third is three quarters along", move("3"), ["edit", "0.75"]);
}
{
  const { said } = await draw({ params: { editing: "1" } });
  const press = (pointerType, end) => said(({ send, input, set }) => {
    send(input, "pointerdown", { pointerType });
    set("0.6"); set("0.7"); set("0.8");
    send(window, end);
    send(window, end);
  });
  check("a drag begins and ends once", press("mouse", "pointerup"), ["begin", "0.6", "0.7", "0.8", "end"]);
  check("a cancelled one too", press("mouse", "pointercancel"), ["begin", "0.6", "0.7", "0.8", "end"]);
  check("a held key is one edit", said(({ send, input, set }) => {
    send(input, "keydown"); set("0.81"); send(input, "keydown"); set("0.82"); send(input, "keyup");
  }), ["begin", "0.81", "0.82", "end"]);
  check("a key that changes nothing is none", said(({ send, input }) => { send(input, "keydown"); send(input, "keyup"); }), []);
  check("leaving it ends a key's", said(({ send, input, set }) => { send(input, "keydown"); set("0.9"); send(input, "focusout"); send(input, "keyup"); }),
        ["begin", "0.9", "end"]);
  check("any other change is one of its own", said(({ set }) => set("0.1")), ["begin", "0.1", "end"]);
}
{
  const { said } = await draw({});
  check("a guest that doesn't ask hears only values", said(({ send, input, set }) => {
    send(input, "pointerdown", { pointerType: "mouse" }); set("0.6"); send(window, "pointerup"); set("0.7");
  }), ["0.6", "0.7"]);
}
/** A finger put down at `from` on a slider 100 long whose thumb is at 50, and
 *  moved by each of `moves`, the browser's own slider jumping under it: what
 *  the guest hears, and how many moves the page could not scroll with. */
async function finger(from, moves, { lift = "touchend", node = {} } = {}) {
  const { said } = await draw({ ...node, params: { editing: "1", ...node.params } });
  let kept = 0;
  const found = said(({ send, input, set }) => {
    const touch = (type, x, y) => send(input, type, { cancelable: true, preventDefault() { kept += 1; }, changedTouches: [{ identifier: 7, clientX: from + x, clientY: y }] });
    send(input, "pointerdown", { pointerType: "touch" });
    touch("touchstart", 0, 0);
    set("0.1");
    for (const [x, y] of moves) { touch("touchmove", x, y); set("0.2"); }
    touch(lift, 0, 0);
    set("0.3");
  });
  return [found, kept];
}
check("a finger moves the thumb from where it was", await finger(50, [[10, 1], [20, 30]]), [["begin", "0.6", "0.7", "end"], 2]);
check("and from just beside it", await finger(60, [[10, 1], [20, 30]]), [["begin", "0.6", "0.7", "end"], 2]);
check("no further than its end", await finger(50, [[80, 1], [90, 1]]), [["begin", "1", "end"], 2]);
check("one that is taken away ends it too", await finger(50, [[10, 1]], { lift: "touchcancel" }), [["begin", "0.6", "end"], 1]);
check("straight up, the page doesn't scroll", await finger(50, [[0, -30]]), [["begin", "end"], 1]);
check("one on the track is the page's", await finger(5, [[3, -30], [60, -40]]), [[], 0]);
check("a tap does nothing", await finger(5, []), [[], 0]);
check("with steps, a step at a time", await finger(50, [[10, 1], [20, 1], [30, 1]], { node: { params: { steps: "4.0" } } }), [["begin", "0.75", "end"], 3]);
check("a disabled one stays", await finger(50, [[10, 1]], { node: { edit: undefined } }), [[], 0]);

check("a disabled one", (await draw({ edit: undefined })).off, true);

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
