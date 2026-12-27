// A `Button` is reached and pressed with the keyboard, and says what it is; a
// view that only has a tap gesture isn't one, as in SwiftUI.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
FakeNode.prototype.click = function () {
  this.dispatchEvent({ type: "click", target: this, currentTarget: this, detail: 0, preventDefault() {}, stopPropagation() {} });
};
const { createDOMTreeRenderer } = await import("./dom_renderer.js");
const read = (element, name) => element.attributes[name] ?? element.attributes[name.toLowerCase()] ?? element[name] ?? null;

const events = [];
async function draw(node) {
  events.length = 0;
  const container = body.appendChild(new FakeNode("div"));
  createDOMTreeRenderer({ container, sendEvent: (id, value) => events.push([id, value]) }).render({ k: "stack", axis: "v", ch: [node] });
  await committed();
  return container.all().find((element) => element.attributes["data-tap"] === "press");
}
const box = (more) => ({ k: "box", tap: "press", ch: [{ k: "text", v: "Open" }], ...more });
function send(element, type, more = {}) {
  const event = { type, target: element, currentTarget: element, defaultPrevented: false,
                  preventDefault() { this.defaultPrevented = true; }, stopPropagation() {}, ...more };
  element.dispatchEvent(event);
  return event;
}
const key = (element, name, more) => send(element, "keydown", { key: name, ...more });
const stop = (element) => Number(read(element, "tabIndex") ?? -1);

for (const [name, node] of [
  ["a Button", box({ feedback: 1, params: { button: "automatic" } })],
  ["a plain one", box({ feedback: 1, params: { button: "plain" } })],
  ["one of the app's own style", box({ params: { pressable: "1" } })],
  ["a NavigationLink", box({ feedback: 1 })],
  ["a row that opens", box({ feedback: 1, params: { cell: "row" } })],
]) {
  const button = await draw(node);
  check(`${name} is a button Tab reaches`, [read(button, "role"), stop(button)], ["button", 0]);
  check(`${name}: Enter and Space press it`, [key(button, "Enter").defaultPrevented, key(button, " ").defaultPrevented, events],
        [true, true, [["press", ""], ["press", ""]]]);
}
{
  const button = await draw(box({ feedback: 1, params: { button: "plain" } }));
  check("a held key presses once", [key(button, "Enter", { repeat: true }).defaultPrevented, events], [true, []]);
  key(button, "a"); key(button, "Enter", { metaKey: true }); key(button, "Enter", { defaultPrevented: true });
  key(button, "Enter", { target: button.childNodes[0] });
  check("other keys, and those of what is inside it, don't", events, []);
  check("a pointer's press leaves the focus where it is", send(button, "mousedown").defaultPrevented, true);
  const field = new FakeNode("input");
  field.closest = () => field;
  button.appendChild(field);
  check("but not that of a field inside it", send(button, "mousedown", { target: field }).defaultPrevented, false);
}
{
  const button = await draw(box({ params: { button: "plain", disabled: "1" } }));
  check("a disabled one says so and is passed over", [read(button, "role"), read(button, "aria-disabled"), stop(button)], ["button", "true", -1]);
}
{
  const view = await draw(box({}));
  check("a tap gesture makes no button", [read(view, "role"), stop(view)], [null, -1]);
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
