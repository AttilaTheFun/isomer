// A key pressed in a field changes what was typed and nothing else, although
// the DOM's controls hold their text with every line break as LF (a textarea)
// or with none (an input): a file with CRLF line endings keeps them.

import { FakeNode, committed, openPage } from "./fake_page.mjs";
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

// The renderer, whose textarea and input hold text as a browser's do.
class Control extends FakeNode {
  #text = "";
  selectionStart = 0;
  selectionEnd = 0;
  get value() { return this.#text; }
  set value(text) {
    const next = this.localName === "textarea" ? text.replace(/\r\n?/g, "\n") : text.replace(/[\r\n]/g, "");
    if (next !== this.#text) this.selectionStart = this.selectionEnd = next.length;
    this.#text = next;
  }
  setSelectionRange(start, end) { this.selectionStart = start; this.selectionEnd = end; }
  /** Types over the selection, as a key does. */
  type(words) {
    const at = this.selectionStart;
    this.#text = this.#text.slice(0, at) + words + this.#text.slice(this.selectionEnd);
    this.selectionStart = this.selectionEnd = at + words.length;
    const event = { type: "input", target: this, currentTarget: this, preventDefault() {}, stopPropagation() {} };
    for (let node = this; node; node = node.parentNode) node.dispatchEvent(event);
  }
}

const body = openPage();
const create = document.createElement;
document.createElement = (name) => (name === "textarea" || name === "input" ? new Control(name) : create(name));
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
  return { field: container.all().find((element) => element instanceof Control), sent, draw };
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

if (failures) process.exit(1);
process.exit(0);
