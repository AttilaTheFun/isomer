// What a guest's tree and commands may open on the web (dom_renderer.js's
// guestLink and its `guest` trees): web pages, email and phone numbers, and
// nothing that runs as this page.

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

// A document: what the DOM core asks of one to put a web view on the page.
class FakeNode {
  constructor(name, text = null) {
    Object.assign(this, { localName: name, nodeValue: text, childNodes: [], parentNode: null, dataset: {}, attributes: {} });
    this.style = { setProperty(key, value) { this[key] = value; } };
  }
  get nextSibling() {
    const around = this.parentNode ? this.parentNode.childNodes : [];
    return around[around.indexOf(this) + 1] || null;
  }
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
  setAttribute(name, value) { this.attributes[name] = value; }
  hasAttribute(name) { return name in this.attributes || this[name] !== undefined; }
  removeAttribute(name) { delete this.attributes[name]; delete this[name]; }
  addEventListener(name, listener) { if (name === "load") this.load = listener; }
  removeEventListener() {}
  getBoundingClientRect() { return { left: 0, top: 0, width: 100, height: 40 }; }
}
globalThis.ResizeObserver = class { observe() {} unobserve() {} disconnect() {} };
const body = new FakeNode("body");
globalThis.document = {
  body, head: new FakeNode("head"), documentElement: new FakeNode("html"),
  createElement: (name) => new FakeNode(name),
  createElementNS: (_, name) => new FakeNode(name),
  createTextNode: (text) => new FakeNode("#text", text),
  getElementById: () => null, addEventListener() {}, removeEventListener() {},
};
const listeners = new Set();
globalThis.window = {
  innerWidth: 1000, innerHeight: 800,
  addEventListener(name, listener) { if (name === "message") listeners.add(listener); },
  removeEventListener(name, listener) { listeners.delete(listener); },
};
globalThis.location = { href: "https://viewer.example/app/" };

const { createDOMTreeRenderer, guestLink } = await import("./dom_renderer.js");

for (const link of ["https://example.com/a?b#c", "HTTP://example.com", "mailto:a@example.com", "tel:+15551234"]) {
  check(`opens ${link}`, guestLink(link), link);
}
for (const link of ["javascript:alert(1)", " javascript:alert(1)", "java\nscript:alert(1)", "data:text/html,a", "blob:x",
  "file:///etc/hosts", "myapp://page", "/page", "page", ""]) {
  check(`doesn't open ${JSON.stringify(link)}`, guestLink(link), null);
}

/** The iframe a tree's web view is drawn as. */
async function frame(node, guest, sendEvent = () => {}) {
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent, guest });
  renderer.render(node);
  await new Promise((resolve) => setTimeout(resolve, 20));
  return (function find(at) {
    if (at.localName === "iframe") return at;
    for (const child of at.childNodes) { const found = find(child); if (found) return found; }
    return null;
  })(container);
}
const address = (iframe) => iframe.src ?? iframe.attributes.src;
const SCRIPT = "javascript:parent.document.title='taken'";
const webView = (v, params) => ({ k: "hostView", view: "webview", v, edit: "e", params });
check("a guest's web view's page", address(await frame(webView("https://example.com/"), true)), "https://example.com/");
check("a guest's web view runs no script here", address(await frame(webView(SCRIPT), true)), "about:blank");
check("nor hidden behind a space and a line break",
  address(await frame(webView(" java\nscript:alert(1)"), true)), "about:blank");
check("the app's own is as it says", address(await frame(webView(SCRIPT), false)), SCRIPT);
{
  const html = { page: "1", load: "1", html: "<script></script>" };
  const reports = [];
  const guest = await frame(webView("", html), true, (id, value) => reports.push(JSON.parse(value)));
  check("a guest's HTML is shown", guest.srcdoc.endsWith("<script></script>"), true);
  check("in an origin of its own", guest.attributes.sandbox, "allow-scripts allow-forms allow-popups");
  const own = await frame(webView("", html), false);
  check("the app's own in the page's", own.attributes.sandbox, undefined);
  check("as it was given", own.srcdoc, "<script></script>");

  // Its title comes in a message: only its own frame's, and only text.
  guest.contentWindow = { postMessage() {}, get location() { throw new Error("another origin's"); } };
  const say = (data, source = guest.contentWindow) => { for (const listener of [...listeners]) listener({ data, source }); };
  say({ type: "isomer:title", title: "Page" });
  guest.load();
  check("a guest's page's title", reports.at(-1).title, "Page");
  say({ type: "isomer:title", title: "Later" });
  check("as it changes", [reports.at(-1).title, reports.at(-1).history.items[0].title], ["Later", "Later"]);
  const before = reports.length;
  say({ type: "isomer:title", title: "Another frame's" }, {});
  say({ type: "isomer:title", title: { toString: () => "An object" } });
  say({ type: "other", title: "Another message" });
  say(null);
  check("nothing else is one", reports.length, before);
  guest.load();
  check("a page followed to has none", reports.at(-1).title, "");
}

console.log(failures ? `${failures} failed` : "all passed");
// The DOM core's message ports would keep Node running.
process.exit(failures ? 1 : 0);
