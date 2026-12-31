// A key pressed in a field changes what was typed and nothing else, although
// the DOM's controls hold their text with every line break as LF (a textarea)
// or with none (an input): a file with CRLF line endings keeps them.

import { FakeControl, FakeNode, committed, openPage } from "./fake_page.mjs";
import { editedText, shownOffset, shownText, textOffset } from "./field_text.js";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  if (!ok || !name.startsWith("random")) console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

// The functions.
check("CRLF is shown as LF", shownText("a\r\nb\rc\n", true), "a\nb\nc\n");
check("typing keeps CRLF", editedText("a\r\nb\r\nc", true, "a\nxb\nc"), "a\r\nxb\r\nc");
check("Return in a CRLF text", editedText("a\r\nb", true, "a\nb\n"), "a\r\nb\r\n");
check("Return in an LF text", editedText("a\nb", true, "a\nb\n"), "a\nb\n");
check("a CRLF deleted", editedText("a\r\nb\r\nc", true, "ab\nc"), "ab\r\nc");
check("mixed line endings stay", editedText("a\r\nb\nc", true, "a\nb\nxc"), "a\r\nb\nxc");
check("Return where the breaks are gone", editedText("ab", true, "a\nb", "\r\n"), "a\r\nb");
check("an input shows no line break", shownText("a\nb\r\nc", false), "abc");
check("typing in it keeps them", editedText("a\nb\r\nc", false, "abcx"), "a\nb\r\ncx");
check("deleting beside one", [editedText("a\nb", false, "b"), editedText("a\nb", false, "a")], ["\nb", "a\n"]);
check("places in the text", [0, 1, 2, 3, 4].map((at) => textOffset("a\r\nb\r\n", true, at)), [0, 1, 3, 4, 6]);
check("and in the control", [0, 1, 3, 4, 6].map((at) => shownOffset("a\r\nb\r\n", true, at)), [0, 1, 2, 3, 4]);

// Random edits, by whole characters, against a list of them.
let seed = 7;
const below = (n) => (seed = (seed * 48271) % 2147483647) % n;
for (let round = 0; round < 2000 && !failures; round += 1) {
  const kinds = ["a", "b", ["\n", "\r\n", "\r"][below(3)]];
  const some = (n) => Array.from({ length: n }, () => kinds[below(3)]);
  const model = [kinds[2], ...some(below(12))];
  let text = model.join("");
  for (let step = 0; step < 10; step += 1) {
    const at = below(model.length + 1);
    model.splice(at, below(3), ...some(below(3)));
    text = editedText(text, true, shownText(model.join(""), true), kinds[2]);
    check("random edits", text, model.join(""));
  }
}

// Any mix of line breaks: after an edit the text shows what the control does,
// and has as many lines.
check("a CR and an LF that meet stay two breaks", editedText("a\rX\nb", true, "a\n\nb"), "a\r\n\nb");
check("a break put after a CR, and a CR before an LF", [editedText("a\nb\rc", true, "a\nb\n\nc"), editedText("a\rb\nc", true, "a\nbx\n\nc")],
      ["a\nb\r\n\nc", "a\rbx\r\n\nc"]);
for (let round = 0; round < 4000 && !failures; round += 1) {
  const lines = below(2) === 0;
  const some = (n, from) => Array.from({ length: n }, () => from[below(from.length)]).join("");
  let text = some(below(12), ["a", "b", "\n", "\r\n", "\r"]);
  for (let step = 0; step < 6; step += 1) {
    const shown = shownText(text, lines), at = below(shown.length + 1), end = Math.min(shown.length, at + below(3));
    const words = some(below(3), lines ? ["c", "d", "\n"] : ["c", "d"]);
    const control = shown.slice(0, at) + words + shown.slice(end);
    text = editedText(text, lines, control);
    check("random mixed edits", shownText(text, lines), control);
    if (lines) check("random: as many lines", text.split(/\r\n|\r|\n/).length, control.split("\n").length);
  }
}

// The renderer.
const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");

async function open(v, params, selection) {
  const container = body.appendChild(new FakeNode("div"));
  const sent = [];
  const renderer = createDOMTreeRenderer({ container, sendEvent: (id, value) => sent.push([id, value]) });
  const draw = async (v, sel) => {
    renderer.render({ k: "stack", axis: "v", ch: [
      { k: "textField", v, placeholder: "", edit: "edit", params: { ...params, selId: "selection", ...(sel ? { sel } : {}) } }] });
    await committed();
  };
  await draw(v, selection);
  return { field: container.all().find((element) => element instanceof FakeControl), sent, draw };
}

for (const [kind, params] of [["TextEditor", { editor: "1", axis: "v" }], ["a growing field", { axis: "v" }]]) {
  const { field, sent, draw } = await open("one\r\ntwo\r\nthree", params, "5,5,1");
  check(`${kind}: the app's caret`, [field.value, field.selectionStart], ["one\ntwo\nthree", 4]);
  field.type("x");
  check(`${kind}: one key`, sent, [["edit", "one\r\nxtwo\r\nthree"], ["selection", "6,6"]]);
  await draw("one\r\nxtwo\r\nthree");
  check(`${kind}: the caret stays`, field.selectionStart, 5);
  sent.length = 0;
  field.type("y");
  field.type("\n");
  check(`${kind}: two keys before a frame`, sent.filter(([id]) => id === "edit").map(([, text]) => text),
        ["one\r\nxytwo\r\nthree", "one\r\nxy\r\ntwo\r\nthree"]);
  await draw("another\r\ntext");
  check(`${kind}: a text the app sets`, field.value, "another\ntext");
}
{
  const { field, sent } = await open("one\ntwo", {}, "7,7,1");
  field.type("x");
  check("a TextField keeps a line break it can't show", [field.value, sent[0]], ["onetwox", ["edit", "one\ntwox"]]);
}

{
  // The code editor, whose Tab key types four spaces.
  const container = body.appendChild(new FakeNode("div"));
  const sent = [];
  const renderer = createDOMTreeRenderer({ container, sendEvent: (id, value) => sent.push([id, value]) });
  const draw = async (v) => {
    renderer.render({ k: "stack", axis: "v", ch: [{ k: "hostView", view: "codeeditor", v, edit: "edit", params: { lang: "swift" } }] });
    await committed();
  };
  await draw("one\r\ntwo\r\n");
  const field = container.all().find((element) => element instanceof FakeControl);
  field.setSelectionRange(4, 4);
  let stays = false;
  field.dispatchEvent({ type: "keydown", key: "Tab", target: field, currentTarget: field, preventDefault() { stays = true; }, stopPropagation() {} });
  await committed();
  check("Tab in the code editor", [stays, sent], [true, [["edit", "one\r\n    two\r\n"]]]);
  await draw("one\r\n    two\r\n");
  check("its caret is after the spaces", [field.value, field.selectionStart, field.selectionEnd], ["one\n    two\n", 8, 8]);
  field.type("x");
  check("and a key there", sent[1], ["edit", "one\r\n    xtwo\r\n"]);
}

// Typed as soon as a frame shows: into the text of that frame, which the
// field holds as the rest of the frame does.
for (const [kind, field] of [
  ["the code editor", { k: "hostView", view: "codeeditor", params: { lang: "swift" } }],
  ["a TextEditor", { k: "textField", placeholder: "", params: { editor: "1", axis: "v" } }],
  ["a TextField", { k: "textField", placeholder: "", params: {} }],
]) {
  const container = body.appendChild(new FakeNode("div"));
  const sent = [];
  const renderer = createDOMTreeRenderer({ container, sendEvent: (id, value) => { sent.push(value); frame(value, "edited"); } });
  // (An app that keeps what is typed, and shows it a frame later.)
  const frame = (v, status) => renderer.render({ k: "stack", axis: "v", ch: [{ k: "text", v: status }, { ...field, v, edit: "edit" }] });
  frame("old", "ready");
  await committed();
  const control = container.all().find((element) => element instanceof FakeControl);
  const shows = (status) => container.all().some((element) => element.textContent === status);
  frame("the app's", "running");
  for (let turn = 0; turn < 50 && !shows("running"); turn += 1) await new Promise((resolve) => setImmediate(resolve));
  const seen = control.value;
  control.setSelectionRange(0, control.value.length);
  control.type("typed");
  // (Chrome says a text of several lines put in at once in an event for each
  // line and break, the field holding all of it from the first.)
  for (let event = 0; event < 3; event += 1) control.type("");
  const typed = control.value;
  await committed();
  check(`${kind}: typed as a frame shows`, [seen, typed, control.value, [...new Set(sent)]], ["the app's", "typed", "typed", ["typed"]]);
}

if (failures) process.exit(1);
process.exit(0);
