// A disabled `Picker` in each of its styles: its buttons are the browser's
// own disabled ones (no press, no key, no focus) and faded; an enabled one's
// are neither. And what an inline one shows of its label.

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

// An inline picker's label: in a Form's row the first of its rows on a phone
// and at the start of the line of radios on a desktop, where it is also
// beside the choices out of a row. Its group's name for a screen reader
// wherever it is. Without it a desktop's row has a row a choice.
for (const [name, width, params, words, line] of [
  ["in a phone's row", 390, { formRow: "1" }, ["Colour", "Red", "Green"], false],
  ["under a heading", 390, { formRow: "1", labelsHidden: "1" }, ["Red", "Green"], false],
  ["outside a row", 390, {}, ["Red", "Green"], false],
  ["in a desktop's row", 1000, { formRow: "1" }, ["Colour", "Red", "Green"], true],
  ["without its label", 1000, { formRow: "1", labelsHidden: "1" }, ["Red", "Green"], false],
  ["beside its label", 1000, {}, ["Colour", "RedGreen"], false],
]) {
  window.innerWidth = width;
  const container = body.appendChild(new FakeNode("div"));
  createDOMTreeRenderer({ container, sendEvent: () => {} }).render({ k: "stack", axis: "v", ch: [
    { k: "hostView", view: "picker", v: "0", edit: "pick", options: ["Red", "Green"], params: { style: "inline", title: "Colour", ...params } }] });
  await committed();
  const group = container.all().find((element) => element.attributes.role === "radiogroup");
  check(`an inline picker ${name}`, [group.attributes["aria-label"], group.childNodes.map((row) => row.textContent), group.style.flexWrap === "wrap"],
    ["Colour", words, line]);
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
