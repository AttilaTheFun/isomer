// The document a page's DOM renderer draws its first screen into while the
// site is built (first_screen.mjs): elements that keep what is written to them,
// and answer nothing about layout. dom_core.js and dom_renderer.js ask no more
// of a document than this for a first frame.

const hyphenated = (name) => name.startsWith("--") ? name
  : name.replace(/^Webkit/, "-webkit").replace(/^webkit(?=[A-Z])/, "-webkit").replace(/[A-Z]/g, (c) => "-" + c.toLowerCase());

class Style {
  setProperty(name, value) { if (value === "" || value == null) delete this[name]; else this[name] = value; }
  removeProperty(name) { delete this[name]; }
  getPropertyValue(name) { return this[name] ?? ""; }
  get cssText() { return Object.entries(this).filter(([, v]) => v !== "" && v != null).map(([k, v]) => `${hyphenated(k)}:${v}`).join(";"); }
  set cssText(text) {
    for (const key of Object.keys(this)) delete this[key];
    for (const part of String(text).split(";")) {
      const at = part.indexOf(":");
      if (at > 0) this[part.slice(0, at).trim()] = part.slice(at + 1).trim();
    }
  }
}
export class PageNode {
  /** Each element's size, for a run whose renderer reports on the layout (a
   *  list's rows on screen, a GeometryReader's size): every element has this
   *  one, and is found by an attribute. Otherwise none has a size, and nothing
   *  is found, so the page is written as it was built. */
  static size = null;
  constructor(name, text = null) {
    Object.assign(this, { localName: name, nodeValue: text, childNodes: [], parentNode: null, attributes: {}, namespaceURI: "" });
    this.style = new Style();
    this.dataset = new Proxy(this.attributes, {
      get: (own, key) => own["data-" + hyphenated(String(key))],
      set: (own, key, value) => { own["data-" + hyphenated(String(key))] = String(value); return true; },
      deleteProperty: (own, key) => delete own["data-" + hyphenated(String(key))],
      has: (own, key) => ("data-" + hyphenated(String(key))) in own,
    });
    this.classList = { add() {}, remove() {}, toggle() {}, contains: () => false };
  }
  get tagName() { return this.localName.toUpperCase(); }
  get nodeType() { return this.localName === "#text" ? 3 : 1; }
  get parentElement() { return this.parentNode; }
  get isConnected() { return true; }
  get firstChild() { return this.childNodes[0] || null; }
  get lastChild() { return this.childNodes.at(-1) || null; }
  get children() { return this.childNodes.filter((n) => n.nodeType === 1); }
  get firstElementChild() { return this.children[0] || null; }
  get nextSibling() { const near = this.parentNode?.childNodes ?? []; return near[near.indexOf(this) + 1] || null; }
  set textContent(text) { this.childNodes = text === "" ? [] : [new PageNode("#text", String(text))]; }
  get textContent() { return this.nodeType === 3 ? this.nodeValue : this.childNodes.map((n) => n.textContent).join(""); }
  insertBefore(node, before) {
    node.parentNode?.removeChild(node);
    this.childNodes.splice(before ? this.childNodes.indexOf(before) : this.childNodes.length, 0, node);
    node.parentNode = this;
    return node;
  }
  appendChild(node) { return this.insertBefore(node, null); }
  append(...nodes) { for (const node of nodes) this.appendChild(node); }
  removeChild(node) { this.childNodes.splice(this.childNodes.indexOf(node), 1); node.parentNode = null; return node; }
  remove() { this.parentNode?.removeChild(this); }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  setAttributeNS(_, name, value) { this.setAttribute(name, value); }
  getAttribute(name) { return this.attributes[name] ?? null; }
  hasAttribute(name) { return name in this.attributes; }
  removeAttribute(name) { delete this.attributes[name]; }
  addEventListener() {}
  removeEventListener() {}
  dispatchEvent() { return true; }
  getBoundingClientRect() {
    const { width, height } = PageNode.size ?? { width: 0, height: 0 };
    return { left: 0, top: 0, right: width, bottom: height, x: 0, y: 0, width, height };
  }
  querySelector(selector) { return this.querySelectorAll(selector)[0] ?? null; }
  querySelectorAll(selector) {
    return PageNode.size ? this.children.flatMap((child) => [...(child.matches(selector) ? [child] : []), ...child.querySelectorAll(selector)]) : [];
  }
  closest(selector) { return !PageNode.size ? null : this.matches(selector) ? this : this.parentNode?.closest(selector) ?? null; }
  matches(selector) {
    const [, name, , value] = (PageNode.size && /^\[([\w-]+)(="(.*)")?\]$/.exec(selector)) || [];
    return name in this.attributes && (value === undefined || this.attributes[name] === value);
  }
  contains() { return false; }
  focus() {}
  blur() {}
  scrollTo() {}
  scrollIntoView() {}
  animate() { return { cancel() {}, finished: Promise.resolve(), addEventListener() {} }; }
  getAnimations() { return []; }
  get offsetWidth() { return PageNode.size?.width ?? 0; }
  get offsetHeight() { return PageNode.size?.height ?? 0; }
  get clientWidth() { return PageNode.size?.width ?? 0; }
  get clientHeight() { return PageNode.size?.height ?? 0; }
  get scrollHeight() { return PageNode.size?.height ?? 0; }
  get scrollWidth() { return PageNode.size?.width ?? 0; }
  /** This element for another thread: [name, attributes, style, children or
   *  its markup], a text as a string. */
  plain() {
    if (this.nodeType === 3) return this.nodeValue;
    const attributes = { ...this.attributes };
    if (this.id) attributes.id = this.id;
    if (this.className) attributes.class = this.className;
    // Properties the DOM core sets that HTML writes as attributes.
    for (const name of ["checked", "selected", "muted", "disabled"]) if (this[name] === true) attributes[name] = "";
    const style = Object.fromEntries(Object.entries(this.style)
      .filter(([, value]) => value !== "" && value != null).map(([name, value]) => [hyphenated(name), String(value)]));
    return [this.localName, attributes, style, this.markup ?? this.childNodes.map((node) => node.plain())];
  }
  set innerHTML(text) { this.markup = text; this.childNodes = []; }
  get innerHTML() { return this.markup ?? ""; }
}
