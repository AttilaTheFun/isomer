// A `Toggle`'s switch is named by its label. A text field is named by its `.accessibilityLabel`, not by its placeholder,
// and shows its focus when the keyboard brought it there: a pressed field, or
// one the app focuses, has its caret alone. A disabled one shows its text and
// can't be typed into.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
const root = document.documentElement;
root.toggleAttribute = (name, on) => { if (on) root.setAttribute(name, ""); else root.removeAttribute(name); };
const { createDOMTreeRenderer } = await import("./dom_renderer.js");
const read = (element, name) => element.attributes[name] ?? element[name] ?? null;

async function draw(field) {
  const container = body.appendChild(new FakeNode("div"));
  createDOMTreeRenderer({ container, sendEvent: () => {} }).render({ k: "stack", axis: "v", ch: [field] });
  await committed();
  return container.all().find((element) => element.localName === "input" || element.localName === "textarea");
}

const label = { a11yLabel: "Search symbols", a11yHint: "Finds a type", a11yId: "search" };
for (const [kind, params] of [["TextField", {}], ["SecureField", { secure: "1" }], ["TextEditor", { editor: "1", axis: "v" }], ["a growing field", { axis: "v" }]]) {
  const field = await draw({ k: "textField", v: "", placeholder: "Type name", edit: "edit", params: { ...params, ...label } });
  check(`${kind}'s name, hint and identifier`,
        [read(field, "aria-label"), read(field, "aria-description"), read(field, "data-testid"), read(field, "placeholder")],
        ["Search symbols", "Finds a type", "search", "Type name"]);
  check(`${kind} takes typing`, !!read(field, "disabled"), false);
  const off = await draw({ k: "textField", v: "Its text", placeholder: "Type name", params: { ...params, disabled: "1" } });
  check(`a disabled ${kind.replace(/^a /, "")} shows its text and takes no typing`, [off.value, read(off, "disabled") !== null && read(off, "disabled") !== false], ["Its text", true]);
  check(`${kind} leaves its focus to the page's style`, [read(field, "className") ?? read(field, "class"), field.style.outline ?? null], ["iso-field", null]);
}
{
  const field = await draw({ k: "textField", v: "", placeholder: "Type name", edit: "edit" });
  check("a field with no label has its placeholder", [read(field, "aria-label"), read(field, "placeholder")], [null, "Type name"]);
}

{
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent: () => {} });
  const row = (words, params) => ({ k: "stack", axis: "h", params, ch: [
    { k: "text", v: words }, { k: "spacer" }, { k: "hostView", view: "toggle", v: "0", edit: "edit" }] });
  const name = async (...toggle) => {
    renderer.render(row(...toggle));
    await committed();
    return read(container.all().find((element) => element.localName === "input"), "aria-label");
  };
  check("a switch's name is its label", await name("Wi-Fi"), "Wi-Fi");
  check("the label's new words", await name("Bluetooth"), "Bluetooth");
  check("its own accessibility label", await name("Wi-Fi", { a11yLabel: "Use Wi-Fi" }), "Use Wi-Fi");
  check("the same, drawn again", await name("Wi-Fi", { a11yLabel: "Use Wi-Fi" }), "Use Wi-Fi");
  // The row goes and comes back.
  const list = async (...ch) => {
    renderer.render({ k: "stack", axis: "v", ch });
    await committed();
    return container.all().filter((element) => element.localName === "input").map((element) => read(element, "aria-label"));
  };
  const labelled = row("Wi-Fi", { a11yLabel: "Use Wi-Fi" }), words = { k: "text", v: "No networks" };
  check("in a list", await list(words, labelled), ["Use Wi-Fi"]);
  check("removed", await list(words), []);
  check("the list drawn once more", await list(words), []);
  check("and back", await list(words, labelled), ["Use Wi-Fi"]);
}

const send = (type, more = {}) => document.dispatchEvent({ type, target: body, preventDefault() {}, ...more });
send("keydown", { key: "a" });
check("typing shows no ring", root.hasAttribute("data-iso-keys"), false);
send("keydown", { key: "Tab" });
check("Tab shows the focus", root.hasAttribute("data-iso-keys"), true);
send("pointerdown");
check("a press hides it", root.hasAttribute("data-iso-keys"), false);

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
