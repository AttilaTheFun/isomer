// A disabled `Picker` in each of its styles: its buttons are the browser's
// own disabled ones (no press, no key, no focus) and faded; an enabled one's
// are neither.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");

const isOff = (element) => element.disabled === true || element.attributes.disabled !== undefined;
const isFaded = (element) => {
  for (let at = element; at && at !== body; at = at.parentNode) if (String(at.style.opacity) === "0.5") return true;
  return false;
};

const styles = {
  menu: { style: "menu" }, "menu in a row": { style: "menu", formRow: "1", title: "Colour" },
  segmented: { style: "segmented" }, "segmented in a row": { style: "segmented", formRow: "1" },
  inline: { style: "inline", formRow: "1" },
};
for (const [name, params] of Object.entries(styles)) {
  for (const disabled of [false, true]) {
    const container = body.appendChild(new FakeNode("div"));
    const renderer = createDOMTreeRenderer({ container, sendEvent: () => {} });
    const picker = { k: "hostView", view: "picker", v: "0", options: ["Red", "Green"],
                     ...(disabled ? {} : { edit: "pick" }), params: { ...params, ...(disabled ? { disabled: "1" } : {}) } };
    renderer.render({ k: "stack", axis: "v", ch: [picker] });
    await committed();
    const buttons = container.all().filter((element) => element.localName === "button");
    check(`${name}, ${disabled ? "disabled" : "enabled"}`,
      [buttons.length > 0, buttons.every(isOff), buttons.some(isOff), buttons.every(isFaded), buttons.some(isFaded)],
      [true, disabled, disabled, disabled, disabled]);
  }
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
