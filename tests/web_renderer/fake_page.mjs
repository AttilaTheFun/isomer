// A page for tests of the component renderer: the document it draws in, whose
// elements can be looked up by an attribute, and pressed.

export class FakeNode {
  constructor(name, text = null) {
    Object.assign(this, { localName: name, nodeValue: text, childNodes: [], parentNode: null, dataset: {}, attributes: {}, listeners: {} });
    this.style = { setProperty(key, value) { this[key] = value; }, removeProperty(key) { delete this[key]; } };
  }
  get ownerDocument() { return globalThis.document; }
  get nextSibling() {
    const around = this.parentNode ? this.parentNode.childNodes : [];
    return around[around.indexOf(this) + 1] || null;
  }
  get children() { return this.childNodes.filter((child) => child.localName !== "#text"); }
  get isConnected() { return this === document.body || !!(this.parentNode && this.parentNode.isConnected); }
  get textContent() { return this.nodeValue ?? this.childNodes.map((child) => child.textContent).join(""); }
  set textContent(text) { this.childNodes = text ? [new FakeNode("#text", text)] : []; }
  insertBefore(node, before) {
    if (node.parentNode) node.parentNode.removeChild(node);
    const at = before ? this.childNodes.indexOf(before) : this.childNodes.length;
    this.childNodes.splice(at, 0, node);
    node.parentNode = this;
    return node;
  }
  appendChild(node) { return this.insertBefore(node, null); }
  removeChild(node) {
    this.childNodes.splice(this.childNodes.indexOf(node), 1);
    node.parentNode = null;
    return node;
  }
  replaceChildren(...nodes) { while (this.childNodes.length) this.removeChild(this.childNodes[0]); nodes.forEach((node) => this.appendChild(node)); }
  remove() { if (this.parentNode) this.parentNode.removeChild(this); }
  contains(node) { return !!node && (node === this || this.contains(node.parentNode)); }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  setAttributeNS(_, name, value) { this.setAttribute(name, value); }
  getAttribute(name) { return this.attributes[name] ?? null; }
  hasAttribute(name) { return name in this.attributes || this[name] !== undefined; }
  removeAttribute(name) { delete this.attributes[name]; delete this[name]; }
  addEventListener(type, listener) { (this.listeners[type] ||= new Set()).add(listener); }
  removeEventListener(type, listener) { this.listeners[type]?.delete(listener); }
  dispatchEvent(event) { for (const listener of [...(this.listeners[event.type] || [])]) listener(event); return true; }
  focus() {}
  blur() {}
  setPointerCapture() {}
  releasePointerCapture() {}
  scrollTo() {}
  scrollIntoView() {}
  getContext() { return null; }
  animate() { return { cancel() {}, finished: Promise.resolve() }; }
  getBoundingClientRect() {
    const height = this.laidOutHeight ?? 40;
    return { left: 0, top: 0, right: 100, bottom: height, x: 0, y: 0, width: 100, height };
  }
  /** Every element in it, in the document's order. */
  all() { return this.children.flatMap((child) => [child, ...child.all()]); }
  /** `[name]` and `[name="value"]`, alone or in a list; anything else (a
   *  class, a tag) finds nothing. */
  matches(selector) {
    return selector.split(",").some((one) => {
      const name = /^\s*\.([\w-]+)\s*$/.exec(one);
      if (name) return String(this.className ?? this.attributes.className ?? "").split(" ").includes(name[1]);
      const parts = /^\s*\[([\w-]+)(?:="(.*)")?\]\s*$/.exec(one);
      return !!parts && parts[1] in this.attributes && (parts[2] === undefined || this.attributes[parts[1]] === parts[2]);
    });
  }
  querySelectorAll(selector) { return this.all().filter((element) => element.matches(selector)); }
  querySelector(selector) { return this.querySelectorAll(selector)[0] || null; }
  closest(selector) { return this.localName === "#text" || !this.matches(selector) ? this.parentNode?.closest(selector) ?? null : this; }
}

/** An input or a textarea, which holds text as a browser's does: a textarea
 *  with every line break as LF, an input with none. */
export class FakeControl extends FakeNode {
  #text = "";
  selectionStart = 0;
  selectionEnd = 0;
  get value() { return this.#text; }
  set value(value) {
    const next = this.localName === "textarea" ? String(value).replace(/\r\n?/g, "\n") : String(value).replace(/[\r\n]/g, "");
    if (next !== this.#text) this.selectionStart = this.selectionEnd = next.length;
    this.#text = next;
  }
  setSelectionRange(start, end) { this.selectionStart = start; this.selectionEnd = end; }
  /** Types over the selection, as a key does. */
  type(words) {
    const at = this.selectionStart;
    this.#text = this.#text.slice(0, at) + words + this.#text.slice(this.selectionEnd);
    this.selectionStart = this.selectionEnd = at + words.length;
    this.dispatchEvent({ type: "input", target: this, currentTarget: this, preventDefault() {}, stopPropagation() {} });
  }
}

/** Puts a page in place, and answers its body. */
export function openPage() {
  class Observer { observe() {} unobserve() {} disconnect() {} takeRecords() { return []; } }
  Object.assign(globalThis, { ResizeObserver: Observer, IntersectionObserver: Observer, MutationObserver: Observer });
  const page = new FakeNode("#document");
  const body = new FakeNode("body");
  globalThis.document = Object.assign(page, {
    body, head: new FakeNode("head"), documentElement: new FakeNode("html"), activeElement: null,
    createElement: (name) => (name === "input" || name === "textarea" ? new FakeControl(name) : new FakeNode(name)),
    createElementNS: (_, name) => new FakeNode(name),
    createTextNode: (text) => new FakeNode("#text", text),
    getElementById: () => null,
  });
  page.appendChild(body);
  const view = new FakeNode("#window");
  globalThis.window = Object.assign(view, {
    innerWidth: 1000, innerHeight: 800, scrollX: 0, scrollY: 0, CSS: { escape: (text) => text },
    matchMedia: () => ({ matches: false, addEventListener() {}, removeEventListener() {} }),
  });
  globalThis.CSS = window.CSS;
  globalThis.requestAnimationFrame ||= (callback) => setTimeout(callback, 0);
  globalThis.cancelAnimationFrame ||= clearTimeout;
  globalThis.getComputedStyle = window.getComputedStyle = () => ({ getPropertyValue: () => "" });
  return body;
}

/**
 * Past the DOM core's own scheduling: messages to itself, a commit's and then
 * its effects'. One long timer can end before them, on a machine too busy to
 * have read them; each of these waits for a turn in which they are read.
 */
export async function committed() {
  for (let turn = 0; turn < 10; turn += 1) await new Promise((resolve) => setTimeout(resolve, 2));
}
