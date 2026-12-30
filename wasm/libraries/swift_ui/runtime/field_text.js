// A field's text beside its control's.
//
// The DOM's controls don't hold every text: a textarea's `value` has every
// line break as LF, and an input's has none. Taking `value` for the text
// would make an edit change what nobody edited, every line of a file with
// CRLF line endings at the first key. So the text stays Swift's, the control
// gets `shownText`, and an edit is found by comparing the control's text
// before and after it: only that part goes into the text (`editedText`).
//
// `lines` is whether the control is a textarea. Offsets are UTF-16 units. For
// a text the control holds as it is, nearly all, every function here answers
// what it was given.

const BREAK = /\r\n?|\n/g;

/** What a control's `value` is after being set to `text`. */
export function shownText(text, lines) {
  if (lines) return text.includes("\r") ? text.replace(/\r\n?/g, "\n") : text;
  return /[\r\n]/.test(text) ? text.replace(/[\r\n]/g, "") : text;
}

/** The line break `text` uses (its first), or "" where it has none. */
export function lineBreak(text) {
  return /\r\n?|\n/.exec(text)?.[0] ?? "";
}

// The place in the text of one in the control's. Where line breaks it doesn't
// show are at that place, it is before them, or `after`.
function place(text, lines, offset, after = false) {
  let extra = 0;  // units of the text the control doesn't have, up to here
  for (const match of text.matchAll(BREAK)) {
    const at = match.index - extra;
    if (at > offset || (at === offset && (lines || !after))) break;
    extra += match[0].length - (lines ? 1 : 0);
  }
  return offset + extra;
}

/** A selection's place in the text, from the control's. */
export function textOffset(text, lines, offset) {
  return shownText(text, lines) === text ? offset : place(text, lines, offset);
}

/** A place in the control, from the text's. */
export function shownOffset(text, lines, offset) {
  return shownText(text.slice(0, offset), lines).length;
}

// Two parts put together. Where an edit puts an LF right after a lone CR, or
// deletes what was between them, the two line breaks can't be written down as
// they are: CR and LF together are one. The CR's is then written as a CRLF, and
// the LF's stays: "\r" + "\n" is "\r\n\n", two breaks as in the control. It
// adds a character and changes none, whatever ending the text uses elsewhere.
function joined(left, right) {
  return left + (left.endsWith("\r") && right.startsWith("\n") ? "\n" : "") + right;
}

/**
 * The text after an edit that left the control with `control`: `text` with
 * only the edited part changed. `newline` is what Return writes, where the
 * text has no line break to follow any more.
 */
export function editedText(text, lines, control, newline = "") {
  const shown = shownText(text, lines);
  const wanted = lineBreak(text) || newline || "\n";
  if (shown === text && wanted === "\n") return control;
  const shorter = Math.min(shown.length, control.length);
  let head = 0, tail = 0;
  while (head < shorter && shown.charCodeAt(head) === control.charCodeAt(head)) head += 1;
  while (tail < shorter - head &&
         shown.charCodeAt(shown.length - 1 - tail) === control.charCodeAt(control.length - 1 - tail)) tail += 1;
  const removed = shown.length - tail > head;
  const from = place(text, lines, head, removed), to = place(text, lines, shown.length - tail);
  const words = control.slice(head, control.length - tail);
  return joined(joined(text.slice(0, from), wanted === "\n" ? words : words.replaceAll("\n", wanted)), text.slice(to));
}
