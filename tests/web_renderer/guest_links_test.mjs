// What a guest's tree and commands may open on the web (dom_renderer.js's
// guestLink and its `remote` trees): web pages, email and phone numbers, and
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
  addEventListener() {}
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
globalThis.window = { innerWidth: 1000, innerHeight: 800, addEventListener() {}, removeEventListener() {} };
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
async function frame(node, remote) {
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent() {}, remote });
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
check("a remote web view's page", address(await frame(webView("https://example.com/"), true)), "https://example.com/");
check("a remote web view runs no script here", address(await frame(webView(SCRIPT), true)), "about:blank");
check("nor hidden behind a space and a line break",
  address(await frame(webView(" java\nscript:alert(1)"), true)), "about:blank");
check("the app's own is as it says", address(await frame(webView(SCRIPT), false)), SCRIPT);
{
  const html = { page: "1", load: "1", html: "<script></script>" };
  const remote = await frame(webView("", html), true);
  check("a remote app's HTML is shown", remote.srcdoc, "<script></script>");
  check("in an origin of its own", remote.attributes.sandbox, "allow-scripts allow-forms allow-popups");
  check("the app's own in the page's", (await frame(webView("", html), false)).attributes.sandbox, undefined);
}

console.log(failures ? `${failures} failed` : "all passed");
// The DOM core's message ports would keep Node running.
process.exit(failures ? 1 : 0);
