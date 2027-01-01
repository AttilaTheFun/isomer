// A `Button` is reached and pressed with the keyboard, and says what it is; a
// view that only has a tap gesture isn't one, as in SwiftUI. A menu's items are
// gone through with the arrows, and Tab stays in what is presented.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
FakeNode.prototype.click = function () {
  this.onclick?.({ stopPropagation() {} });
  this.dispatchEvent({ type: "click", target: this, currentTarget: this, detail: 0, preventDefault() {}, stopPropagation() {} });
};
FakeNode.prototype.focus = function () { document.activeElement = this; };
FakeNode.prototype.getClientRects = () => [{}];
const { createDOMTreeRenderer, tabInModal } = await import("./dom_renderer.js");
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
// A Toggle in the button style is a button that is in or not; another button
// says nothing of it.
for (const [toggle, expected] of [["1", "true"], ["0", "false"], [undefined, null]]) {
  const button = await draw(box({ feedback: 1, params: { button: "bordered", ...(toggle && { buttonToggle: toggle }) } }));
  check(`a button-style toggle's ${toggle}`, [read(button, "role"), read(button, "aria-pressed")], ["button", expected]);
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
  let stopped = false;
  send(button, "click", { detail: 1, stopPropagation() { stopped = true; } });
  check("a disabled button leaves the tap to its parent", [events, stopped], [[], false]);
}
{
  // A disclosure group's own row says whether it is open; its chevron is
  // read apart only where it has a tap of its own.
  const row = (open, chevron) => box({ feedback: 1, params: { cell: "row", outline: open, level: "2" }, ch: [
    { k: "stack", axis: "h", ch: [{ k: "text", v: "Group" }, { k: "box", params: { part: "chevron" }, ch: [{ k: "text", v: ">" }], ...chevron }] }] });
  const shut = await draw(row("0")), open = await draw(row("1", { tap: "open", feedback: 1 }));
  const chevron = (element) => element.all().find((e) => `${read(e, "class")} ${read(e, "className")}`.includes("iso-chevron"));
  check("a disclosure group's row says it is shut or open", [read(shut, "aria-expanded"), read(open, "aria-expanded")], ["false", "true"]);
  check("its chevron is hidden from a screen reader, or a button", [read(chevron(shut), "aria-hidden"), read(chevron(open), "role")], ["true", "button"]);
  check("it starts 20 points further in a level", [shut.style.padding, shut.style["--iso-indent"]], ["11px 16px 11px 56px", "40px"]);
}
{
  const view = await draw(box({}));
  check("a tap gesture makes no button", [read(view, "role"), stop(view)], [null, -1]);
}

{
  // A menu opened with a key, and one with the pointer.
  const picker = async (detail) => {
    events.length = 0;
    const container = body.appendChild(new FakeNode("div"));
    createDOMTreeRenderer({ container, sendEvent: (id, value) => events.push([id, value]) }).render({ k: "stack", axis: "v", ch: [
      { k: "hostView", view: "picker", v: "1", edit: "edit", options: ["Small", "Medium", "Large"], params: { style: "menu" } }] });
    await committed();
    const button = container.all().find((element) => element.localName === "button");
    button.focus();
    send(button, "click", { detail });
    await committed();
    const menu = body.children.at(-1);
    return { button, rows: menu.children, role: read(menu, "role") };
  };
  const menuKey = (name) => { const event = { type: "keydown", key: name, target: document.activeElement, preventDefault() {}, stopPropagation() {} }; document.dispatchEvent(event); };
  const at = (rows) => rows.indexOf(document.activeElement);
  {
    const { button, rows, role } = await picker(0);
    check("a menu opened with a key has the focus on its choice", [read(button, "aria-haspopup"), role, at(rows)], ["menu", "menu", 1]);
    check("its items say which is chosen", rows.map((row) => read(row, "aria-checked")), ["false", "true", "false"]);
    const path = ["ArrowDown", "ArrowDown", "ArrowUp", "Home", "End"].map((name) => { menuKey(name); return at(rows); });
    check("the arrows go through them, and round", path, [2, 0, 2, 0, 2]);
    menuKey(" ");
    const prevented = (type, key, more) => {
      const event = { type, key, defaultPrevented: false, preventDefault() { this.defaultPrevented = true; }, stopPropagation() {}, ...more };
      document.dispatchEvent(event);
      return event.defaultPrevented;
    };
    check("the rest of that key's press isn't the button's it goes back to, whatever else is let go first",
          [prevented("keyup", "ArrowDown"), prevented("keydown", " ", { repeat: true }), prevented("keyup", " ")], [false, true, true]);
    check("the next press is", [prevented("keydown", " "), prevented("keyup", " ")], [false, false]);
    check("Space chooses, and the focus goes back", [events, document.activeElement === button, rows[0].isConnected], [[["edit", "2"]], true, false]);
  }
  {
    const { button } = await picker(0);
    menuKey("Enter");
    check("as Enter does", [events, document.activeElement === button], [[["edit", "1"]], true]);
    const again = { type: "keydown", key: "Enter", defaultPrevented: false, preventDefault() { this.defaultPrevented = true; }, stopPropagation() {} };
    document.dispatchEvent(again);
    check("a release that never came doesn't take the next press", again.defaultPrevented, false);
  }
  {
    const { button } = await picker(0);
    menuKey("Escape");
    check("Escape closes it", [events, document.activeElement === button], [[], true]);
  }
  {
    const { button, rows } = await picker(1);
    check("one opened with the pointer leaves the focus", document.activeElement === button, true);
    menuKey("ArrowDown");
    check("until an arrow", at(rows), 0);
    menuKey("Escape");
  }
}
{
  // A `Menu`'s and a `.contextMenu`'s items: symbols, a red one, disabled ones.
  const press = (name) => document.dispatchEvent({ type: "keydown", key: name, target: document.activeElement, preventDefault() {}, stopPropagation() {} });
  const looks = (rows) => rows.map((row) => [row.textContent, row.children.length, String(row.style.cssText).includes("#ff383c"),
                                             String(row.style.cssText).includes("opacity"), read(row, "aria-disabled")]);
  const expected = [["Off", 1, false, true, "true"], ["Rename", 2, false, false, null], ["Gone", 1, false, true, "true"], ["Delete", 2, true, false, null]];
  events.length = 0;
  const container = body.appendChild(new FakeNode("div"));
  createDOMTreeRenderer({ container, sendEvent: (id, value) => events.push([id, value]) }).render({ k: "stack", axis: "v", ch: [
    { k: "hostView", view: "menu", v: "0", edit: "edit", options: ["More", "Off", "Rename", "Gone", "Delete"],
      params: { label: "More", symbols: "\npencil\n\ntrash", roles: "\n\n\ndestructive", disabledItems: "1\n\n1\n" } },
    box({ tap: undefined, params: { ctxmenu: "ctx", ctxitems: ["0\x1eOff\x1e\x1e\x1e\x1e1", "1\x1eRename\x1epencil\x1e\x1e",
                                                               "2\x1eGone\x1e\x1e\x1e\x1e1", "3\x1eDelete\x1etrash\x1ed\x1e"].join("\x1f") } })] });
  await committed();
  const button = container.all().find((element) => element.localName === "button");
  const row = container.all().find((element) => element.listeners.contextmenu);
  const open = async (element, type, more) => { send(element, type, more); await committed(); return body.children.at(-1).children; };
  let rows = await open(button, "click", { detail: 0 });
  check("a menu's items show their symbol, their role and what is disabled", looks(rows), expected);
  const path = [rows.indexOf(document.activeElement), ...["ArrowDown", "ArrowDown", "ArrowUp"].map((name) => { press(name); return rows.indexOf(document.activeElement); })];
  check("the arrows pass over disabled ones", path, [1, 3, 1, 3]);
  rows[0].click();
  check("a disabled one does nothing, and the menu stays", [events, rows[0].isConnected], [[], true]);
  rows[3].click();
  check("another is chosen", [events, rows[0].isConnected], [[["edit", "4"]], false]);
  rows = await open(row, "contextmenu", { clientX: 10, clientY: 10 });
  check("a context menu's items look the same", looks(rows), expected);
  rows[2].click();
  rows[1].click();
  check("and do", events, [["edit", "4"], ["ctx", "1"]]);
}
{
  // A menu's sections, submenus and checkmarks, and the same in the bar.
  const press = async (name) => { document.dispatchEvent({ type: "keydown", key: name, target: document.activeElement, preventDefault() {}, stopPropagation() {} }); await committed(); };
  const items = ["First", "On", "Off", "Inside", "Deeper", "Last"];
  const layout = ["i\x1e0", "l", "h\x1eHeading", "i\x1e1\x1e1", "i\x1e2\x1e0", "l", "m\x1eMore\x1eleaf", "i\x1e3", "m\x1eEven more\x1e", "i\x1e4", "e", "e", "i\x1e5"].join("\x1f");
  const container = body.appendChild(new FakeNode("div"));
  events.length = 0;
  createDOMTreeRenderer({ container, sendEvent: (id, value) => events.push([id, value]) }).render({ k: "stack", axis: "v", ch: [
    { k: "hostView", view: "menu", v: "0", edit: "edit", options: ["Menu", ...items], params: { label: "Menu", layout, subtitles: "\n\n\n\n\nUnder it", tints: "\n#ff0000ff\n\n\n\n", symbols: "\ntrash\n\n\n\n" } },
    { k: "hostView", view: "navbar", edit: "bar", params: { title: "Title", back: "0", trailingItems: "Plain\nMenu", trailingMenuItems: "\n" + items.map((title, i) => `${i}\x1e${title}\x1e\x1e\x1e`).join("\x1f") + "\x1d" + layout } }] });
  await committed();
  const button = (title) => container.all().find((element) => element.localName === "button" && element.textContent.startsWith(title));
  const panel = () => body.children.at(-1);
  const shown = () => panel().children.map((row) => read(row, "role") === "separator" ? "-"
    : read(row, "role") ? (read(row, "aria-checked") === "true" ? "✓" : "") + (row.children.find((part) => String(part.style.cssText).includes("flex:1"))?.textContent) + (read(row, "aria-haspopup") ? " >" : "") : `# ${row.textContent}`);
  const outer = ["First", "-", "# Heading", "✓On", "Off", "-", "More >", "LastUnder it"];
  button("Menu").focus();
  send(button("Menu"), "click", { detail: 0 });
  await committed();
  check("a menu has its lines, its heading, its checkmark and its submenu", shown(), outer);
  check("a toggle says that it is one", panel().children.filter((row) => read(row, "role") === "menuitemcheckbox").length, 2);
  check("a symbol has its row's tint", panel().children[3].children.some((part) => String(part.style.cssText).includes("#ff0000ff")), true);
  check("the focus is on what is on", document.activeElement.textContent.includes("On"), true);
  await press("ArrowDown"); await press("ArrowDown"); await press("ArrowRight");
  check("a submenu takes its place, with a way back", shown(), ["More >", "-", "Inside", "Even more >"]);
  check("the focus is on its first row", document.activeElement.textContent, "Inside");
  await press("ArrowDown"); await press("Enter");
  check("and another in it", shown(), ["Even more >", "-", "Deeper"]);
  await press("ArrowLeft"); await press("ArrowLeft");
  check("the left arrow goes back, to where it was", [shown(), document.activeElement.textContent], [outer, "More"]);
  await press("ArrowLeft");
  check("and stays in the outermost", shown(), outer);
  panel().children[6].click(); await committed();
  panel().children[3].click(); await committed();
  panel().children[2].click();
  check("what is chosen in it is the menu's, by its place in all of it", events, [["edit", "5"]]);
  send(button("Menu"), "click", { detail: 1 }); await committed();
  panel().children[0].click();
  const bar = container.all().filter((element) => element.localName === "button" && read(element, "aria-haspopup") === "menu").at(-1);
  send(bar, "click", { detail: 1 }); await committed();
  check("the bar's menu is the same", shown().slice(0, 7), outer.slice(0, 7));
  panel().children[3].click();
  send(button("Plain"), "click", { detail: 1 });
  check("and reports its row; a plain item is itself", events.slice(-2), [["bar", "trailingMenu:1:1"], ["bar", "trailingItem:0"]]);
}
{
  // A `ControlGroup`'s buttons in a menu: three side by side and the rest in
  // rows, or all of them, symbols alone. The arrows go along them too.
  const press = async (name) => { document.dispatchEvent({ type: "keydown", key: name, target: document.activeElement, preventDefault() {}, stopPropagation() {} }); await committed(); };
  const items = ["Cut", "Copy", "Bold", "Share", "After", "Star", "Moon", "Inside"];
  const layout = ["t\x1e4\x1e0", "i\x1e0", "i\x1e1", "i\x1e2\x1e1", "i\x1e3", "l", "i\x1e4", "t\x1e3\x1e2", "i\x1e5", "i\x1e6", "m\x1eMore\x1eleaf", "i\x1e7", "e"].join("\x1f");
  const container = body.appendChild(new FakeNode("div"));
  events.length = 0;
  createDOMTreeRenderer({ container, sendEvent: (id, value) => events.push([id, value]) }).render({ k: "stack", axis: "v", ch: [
    { k: "hostView", view: "menu", v: "0", edit: "edit", options: ["Menu", ...items], params: { label: "Menu", layout, symbols: "\n\n\n\n\nstar\nmoon\n", disabledItems: "\n1\n\n\n\n\n\n" } }] });
  await committed();
  const button = container.all().find((element) => element.localName === "button");
  const panel = () => body.children.at(-1);
  const name = (row) => read(row, "aria-label") ?? row.textContent.replace("✓", "");
  const shown = () => panel().children.map((row) => read(row, "role") === "separator" ? "-" : read(row, "role") === "group" ? row.children.map(name) : name(row));
  send(button, "click", { detail: 0 }); await committed();
  check("a control group's buttons stand side by side", shown(), [["Cut", "Copy", "Bold"], "Share", "-", "After", ["Star", "Moon", "More"]]);
  check("one that is on says so", panel().children[0].children.map((cell) => read(cell, "aria-checked")), [null, null, "true"]);
  check("the focus is on it", name(document.activeElement), "Bold");
  await press("ArrowLeft");
  check("the left arrow goes along them, over a disabled one", name(document.activeElement), "Cut");
  await press("ArrowRight"); await press("ArrowRight");
  check("the right arrow too, and stays on their line", name(document.activeElement), "Bold");
  await press("ArrowDown"); await press("ArrowDown"); await press("ArrowDown"); await press("ArrowRight"); await press("ArrowRight"); await press("Enter");
  check("a menu among them opens", shown(), ["More", "-", "Inside"]);
  await press("ArrowLeft");
  check("and goes back to where it was", name(document.activeElement), "More");
  await press("ArrowLeft"); await press("Enter");
  check("and a chosen one is the menu's, by its place", events, [["edit", "7"]]);
}
{
  // What a button's key presents has the focus, and gives it back to the
  // button, which is drawn anew around it.
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent() {} });
  const opener = box({ feedback: 1, params: { button: "plain" } });
  const sheet = { k: "presentation", style: "sheet", dismiss: "dismiss", ch: [{ k: "text", v: "Presented" }] };
  const show = async (node) => { renderer.render({ k: "stack", axis: "v", ch: [node] }); await committed(); };
  const button = () => container.all().find((element) => element.attributes["data-tap"] === "press");
  await show(opener);
  button().focus();
  key(button(), "Enter");
  const was = button();
  document.activeElement = body; // as a browser does with what is taken away
  await show({ k: "stack", axis: "z", ch: [opener, sheet] });
  check("what is presented is a dialog with the focus",
        [read(document.activeElement, "role"), read(document.activeElement, "aria-modal"), document.activeElement.textContent], ["dialog", "true", "Presented"]);
  document.activeElement = body;
  await show(opener);
  check("and gives it back", [document.activeElement === button(), button() === was], [true, false]);
}
{
  // Escape, on what is presented.
  const presented = (container) => container.all().find((element) => read(element, "aria-modal") === "true");
  const escape = async (node, { cancel, field, atOnce } = {}) => {
    events.length = 0;
    const container = body.appendChild(new FakeNode("div"));
    const renderer = createDOMTreeRenderer({ container, sendEvent: (id, value) => events.push([id, value]) });
    const opener = box({});
    const show = (ch) => renderer.render({ k: "stack", axis: "z", ch });
    show([opener]);
    await committed();
    show([opener, node]);
    if (atOnce) while (!presented(container)) await new Promise(setImmediate);
    else await committed();
    const modal = presented(container);
    modal.querySelector = (selector) => cancel && selector.startsWith("[data-iso-cancel]")
      ? container.all().find((element) => "data-iso-cancel" in element.attributes) ?? null : null;
    document.querySelectorAll = (selector) => selector.includes("aria-modal") ? [modal] : [];
    const event = { type: "keydown", key: "Escape", target: field ?? modal, defaultPrevented: false, preventDefault() { this.defaultPrevented = true; }, stopPropagation() {} };
    document.dispatchEvent(event);
    await new Promise((done) => setTimeout(done, 250)); // a sheet slides away first
    document.querySelectorAll = () => [];
    return [event.defaultPrevented, events.map(([id]) => id)];
  };
  const sheet = (params) => ({ k: "presentation", style: "sheet", dismiss: "dismiss", params, ch: [box({ feedback: 1, params: { button: "plain", role: "cancel" } })] });
  check("Escape closes a sheet", await escape(sheet()), [true, ["dismiss"]]);
  check("in the very turn it is presented", await escape(sheet(), { atOnce: true }), [true, ["dismiss"]]);
  check("by its cancel button where it has one", await escape(sheet(), { cancel: true }), [true, ["press"]]);
  check("one that isn't to be dismissed stays", await escape(sheet({ nodismiss: "1" }), { cancel: true }), [false, []]);
  check("as a cover does", await escape(sheet({ cover: "1" })), [false, []]);
  check("an alert takes its cancel action", await escape({ ...sheet(), style: "alert" }, { cancel: true }), [true, ["press"]]);
  check("Escape clears a search field first", await escape(sheet(), { field: { type: "search", value: "word" } }), [false, []]);
}
{
  // A click beside an alert leaves it up, and closes a dialog.
  const beside = async (params) => {
    events.length = 0;
    const container = body.appendChild(new FakeNode("div"));
    createDOMTreeRenderer({ container, sendEvent: (id, value) => events.push([id, value]) })
      .render({ k: "stack", axis: "z", ch: [box({}), { k: "presentation", style: "alert", title: "Sure?", dismiss: "dismiss", params, ch: [box({})] }] });
    await committed();
    const dimmed = container.all().find((element) => element.childNodes.some((child) => read(child, "role") === "alertdialog"));
    dimmed.click();
    return events.map(([id]) => id);
  };
  check("a click beside a dialog closes it", await beside(), ["dismiss"]);
  check("a click beside an alert doesn't", await beside({ nodismiss: "1" }), []);
}
{
  // A button whose style shows its press: told of it, wherever the pointer
  // is let go, and never by another pointer.
  const button = await draw(box({ params: { pressable: "1", press: "held" } }));
  button.getBoundingClientRect = () => ({ left: 10, top: 20, right: 110, bottom: 60 });
  const pointer = (on, type, x, y, more = {}) => {
    events.length = 0;
    on.dispatchEvent({ type, target: on, currentTarget: on, clientX: x, clientY: y, pointerId: 1, isPrimary: true, button: 0,
                       preventDefault() {}, stopPropagation() {}, ...more });
    return events.map(([id, value]) => `${id}=${value}`).join();
  };
  const way = (steps) => steps.map((step) => pointer(...step));
  check("held, off it, back on it, let go", way([
    [button, "pointerdown", 50, 40], [window, "pointermove", 60, 40], [window, "pointermove", 60, 90], [window, "pointermove", 60, 95],
    [window, "pointermove", 60, 50], [window, "pointerup", 60, 50], [window, "pointermove", 60, 40],
  ]), ["held=1", "", "held=0", "", "held=1", "held=0", ""]);
  check("a scroll takes it", way([[button, "pointerdown", 50, 40], [window, "pointercancel", 50, 45], [window, "pointerup", 50, 45]]),
        ["held=1", "held=0", ""]);
  check("another finger doesn't", way([
    [button, "pointerdown", 50, 40], [button, "pointerdown", 55, 40, { pointerId: 2, isPrimary: false }],
    [window, "pointerup", 50, 45, { pointerId: 2 }], [window, "pointerup", 50, 45],
  ]), ["held=1", "", "", "held=0"]);
  check("nor the mouse's other button", pointer(button, "pointerdown", 50, 40, { button: 2 }), "");
  // And with a key, which runs the action as it goes down.
  const keyed = (steps) => {
    events.length = 0;
    for (const [on, type, name, more] of steps) send(on, type, { key: name, ...more });
    return events.map(([id, value]) => id + value).join(" ");
  };
  check("a key holds it until it comes up", keyed([
    [button, "keydown", " "], [button, "keydown", " ", { repeat: true }], [window, "keyup", "a"], [window, "keyup", " "], [window, "keyup", " "],
  ]), "held1 press held0");
  check("or the focus leaves", keyed([[button, "keydown", "Enter"], [button, "blur"], [window, "keyup", "Enter"]]), "held1 press held0");
  const off = await draw(box({ params: { pressable: "1", press: "held", disabled: "1" } }));
  check("a disabled button isn't held", pointer(off, "pointerdown", 50, 40), "");
}
{
  const stops = ["first", "middle", "last"].map(() => Object.assign(new FakeNode("button"), { tabIndex: 0 })), behind = new FakeNode("button");
  const sheet = new FakeNode("div");
  stops.forEach((stop) => sheet.appendChild(stop));
  sheet.querySelectorAll = () => stops;
  const to = (...from) => { const next = tabInModal(...from); return next === undefined ? "browser" : stops.indexOf(next); };
  check("with nothing presented Tab is the browser's", to(null, behind, false), "browser");
  check("Tab goes into what is presented", [to(sheet, behind, false), to(sheet, behind, true)], [0, 2]);
  check("and stays in it", [to(sheet, stops[0], false), to(sheet, stops[2], false), to(sheet, stops[0], true), to(sheet, sheet, true)], ["browser", 0, 2, 2]);
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
