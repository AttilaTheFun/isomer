// An app's wasm in parts: app.wasm, which has what the app's first screen
// runs, and the rest, which the page downloads behind it (tools/wasm/split;
// Binaryen's wasm-split makes the parts).
//
// The first part has every one of the module's exports, its data and its
// table. Where the table held a function of another part it holds a
// placeholder: an import named by its slot. A part, instantiated over the
// first one's memory, table and functions, writes its functions over their
// placeholders, so from then on a call goes where it always went.
//
// A placeholder called before its part is here (the app went at once where
// its first screen doesn't) loads the part there and then, and the page waits:
// wasm can't wait for a promise with the page's own functions on the stack.
// Browsers allow such a request, and compiling 8 MB so, which is why the rest
// is in parts smaller than that.
//
// Each part says what it is in an "isomer.parts" section, as JSON: the first,
// { build, parts: [{ name, file }] }, `file` being beside app.wasm; the
// others, { build }. A part of another build, published between the page's two
// requests, is refused and not run. (Two splits of one module are two builds.)
//
// When a part can't be had there and then (the network is gone, or the site
// has another build), the call that needed it throws, out of the middle of
// whatever the app was doing. An app cut off so can't be trusted to go on: the
// page asks nothing more of it (`broken`) and is loaded again, as soon as the
// part can be had. It is loaded again for its parts once: then it has them all
// before the app starts (`isCautious`), so no call can need one.

function partsSection(module) {
  const [section] = WebAssembly.Module.customSections(module, "isomer.parts");
  return section ? JSON.parse(new TextDecoder().decode(section)) : null;
}

/** A part of another build than the first: the site was published anew. */
export class OtherBuildError extends Error {}

// Set from the time the page loads itself again for its parts until it has
// them all.
const RELOADED = "isomer.parts.reloaded";

function hasReloaded() {
  try { return !!sessionStorage.getItem(RELOADED); } catch (_) {
    // No storage for this site: a page loaded again by hand counts too.
    return globalThis.performance?.getEntriesByType?.("navigation")[0]?.type === "reload";
  }
}

/** Loads the page again, unless that has been tried: whether it does. */
function reloadOnce() {
  if (hasReloaded()) return false;
  try { sessionStorage.setItem(RELOADED, "1"); } catch (_) {}
  location.reload();
  return true;
}

/** `ms` from now, or once the network is back. */
const pause = (ms) => new Promise((done) => {
  setTimeout(done, ms);
  globalThis.addEventListener?.("online", done, { once: true });
});

/** The bytes at `url`, now: the page waits. */
function bytesNow(url) {
  const request = new XMLHttpRequest();
  request.open("GET", url, false);
  // A page's synchronous request can't ask for bytes, only for text: of this
  // text, each character's low byte is one.
  request.overrideMimeType("text/plain; charset=x-user-defined");
  request.send();
  if (request.status !== 200 && request.status !== 0) throw new Error(`${url}: ${request.status}`);
  return Uint8Array.from(request.responseText, (character) => character.charCodeAt(0));
}

const compileFrom = async (url, signal, cache) => {
  const response = await fetch(url, { signal, cache });
  if (!response.ok) throw new Error(`${url}: ${response.status}`);
  return (response.headers.get("content-type") ?? "").startsWith("application/wasm")
    ? WebAssembly.compileStreaming(response) : WebAssembly.compile(await response.arrayBuffer());
};

/**
 * What `load` needs for a module in parts, as its `parts` option; null for a
 * whole module. `url` is where the first part came from. `compile(url, signal,
 * cache)` and `now(url)` are the page's own requests, which a build tool's
 * differ from.
 */
export function moduleParts(module, url, { compile = compileFrom, now = bytesNow } = {}) {
  const section = partsSection(module);
  if (!section?.parts) return null;
  if (!url) throw new Error("This wasm module comes in parts, which are beside it: load it by its address, not its bytes alone");
  let first = null;
  // The part that was refused may be what the browser kept for this address:
  // it asks the site whether that is still so.
  const isCautious = hasReloaded();
  const parts = section.parts.map(({ name, file }) => {
    let here;
    const joining = new Promise((done) => { here = done; });
    const address = new URL(file, new URL(url, globalThis.document?.baseURI ?? globalThis.location?.href));
    address.search = String(url).match(/\?[^#]*/)?.[0] ?? ""; // the site's stamp (?v=…)
    return { name, url: address.href, compiled: null, joined: false, joining, here, preparing: null, stop: null };
  });

  function checked(part, compiled) {
    if (partsSection(compiled)?.build !== section.build) throw new OtherBuildError(`${part.url} is another build's`);
    part.compiled = compiled;
    return part;
  }

  let isBroken = false, breaks;
  const broken = new Promise((done) => { breaks = done; });

  /** What the app was doing was cut off for want of `part`. */
  function fail(part, error) {
    if (!isBroken) {
      isBroken = true;
      breaks(error);
      loadAgain(part, error);
    }
    return error;
  }

  async function loadAgain(part, error) {
    console.warn(`[isomer] the app was cut off, so the page is loaded again: ${error.message ?? error}`);
    for (let wait = 1000; !(error instanceof OtherBuildError); wait = Math.min(wait * 2, 60000)) {
      try { await prepare(part); break; } catch (again) {
        error = again;
        if (!(again instanceof OtherBuildError)) await pause(wait);
      }
    }
    if (!reloadOnce()) console.error("[isomer] the page was loaded again already, and its app still lacks a part");
  }

  function join(part) {
    // All that a part takes is the first one's, under one name.
    new WebAssembly.Instance(part.compiled, { primary: first.exports });
    part.joined = true;
    part.here();
    part.compiled = null;
  }

  /** A part the app can't wait for: the page waits instead. */
  function joinNow(part) {
    if (part.joined) return;
    try {
      if (!part.compiled) {
        console.info(`[isomer] ${part.url} was needed before it was here: the page waits for it`);
        // Where it is on its way already, the browser gives this request the
        // same bytes as they come; that one is of no more use after it. A
        // later try starts afresh.
        try { checked(part, new WebAssembly.Module(now(part.url))); } finally {
          part.stop?.abort();
          part.preparing = null;
        }
      }
      join(part);
    } catch (error) {
      throw fail(part, error);
    }
  }

  const imports = {};
  for (const part of parts) {
    imports[`placeholder.${part.name}`] = new Proxy({}, {
      has: () => true,
      get: (_, slot) => {
        let calling = false;
        return (...values) => {
          joinNow(part);
          // Its part has been put in place, and the slot still leads here.
          if (calling) throw fail(part, new OtherBuildError(`${part.url} lacks the function of slot ${slot}`));
          calling = true;
          try { return first.exports.__indirect_function_table.get(Number(slot))(...values); } finally { calling = false; }
        };
      },
    });
  }

  /** Downloads and compiles a part, off the page's thread. */
  function prepare(part) {
    if (part.joined || part.compiled) return Promise.resolve();
    if (part.preparing) return part.preparing;
    const stop = part.stop = new AbortController();
    const preparing = part.preparing = (async () => {
      try {
        const compiled = await compile(part.url, stop.signal, isCautious ? "no-cache" : "default");
        if (!part.joined) checked(part, compiled);
      } catch (error) {
        if (part.preparing === preparing) part.preparing = null;
        if (!part.joined) throw error;
      }
    })();
    return preparing;
  }

  return {
    imports,
    attach(instance) { first = instance; },
    /** Asks for the part the app is most likely to want next. */
    begin() { prepare(parts[0]).catch(() => {}); }, // `join` says, and tries again
    /** Has every part in place, each as soon as it can be: the one likely
     *  wanted next first, the others after it and `loaded` (what the app
     *  itself is downloading), together. */
    async join(loaded = null) {
      const put = async (part) => {
        await prepare(part);
        if (!part.joined && !isBroken) join(part);
      };
      const [next, ...others] = parts;
      await put(next);
      await loaded?.();
      await Promise.all(others.map(put));
    },
    /** Resolves once the part likely wanted next is in place: what draws a
     *  MetalView is in it, or in the first. */
    next: parts[0].joining,
    /** Resolves once every part is. */
    all: Promise.all(parts.map((part) => part.joining)),
    get isWhole() { return parts.every((part) => part.joined); },
    /** Resolves when the app has been cut off: ask nothing more of it. The
     *  page is loaded again by itself. */
    broken,
    get isBroken() { return isBroken; },
    /** Whether the page was loaded again for its parts: have them all before
     *  the app starts. */
    isCautious,
  };
}

/** Has every later call to `app` (what `load` gave) do nothing: whoever holds
 *  it, an app that was cut off isn't asked again. */
export function silence(app) {
  for (const name of Object.getOwnPropertyNames(Object.getPrototypeOf(app))) {
    if (name !== "constructor") Object.defineProperty(app, name, { value: () => undefined });
  }
}

/**
 * Has every part in place, once `shown` resolves (the app's first screen,
 * where that is all the first part is for), those the app is least likely to
 * want once `loaded()` does, trying again when the network fails; a page whose
 * site has since been published anew is loaded again, once.
 */
export async function joinParts(parts, shown = null, loaded = null) {
  await shown;
  for (let wait = 1000; !parts.isBroken; wait = Math.min(wait * 2, 60000)) {
    try {
      await parts.join(loaded);
      if (parts.isWhole) try { sessionStorage.removeItem(RELOADED); } catch (_) {}
      return;
    } catch (error) {
      if (parts.isBroken) return;
      if (error instanceof OtherBuildError) {
        if (reloadOnce()) return new Promise(() => {}); // nothing more happens on this page
        throw error;
      }
      console.warn(`[isomer] the rest of the app: ${error.message ?? error}`);
      await pause(wait);
    }
  }
}
