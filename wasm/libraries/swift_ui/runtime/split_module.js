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
// requests, is refused and not run.

function partsSection(module) {
  const [section] = WebAssembly.Module.customSections(module, "isomer.parts");
  return section ? JSON.parse(new TextDecoder().decode(section)) : null;
}

/** A part of another build than the first: the site was published anew. */
export class OtherBuildError extends Error {}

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

const compileFrom = async (url, signal) => {
  const response = await fetch(url, { signal });
  if (!response.ok) throw new Error(`${url}: ${response.status}`);
  return (response.headers.get("content-type") ?? "").startsWith("application/wasm")
    ? WebAssembly.compileStreaming(response) : WebAssembly.compile(await response.arrayBuffer());
};

/**
 * What `load` needs for a module in parts, as its `parts` option; null for a
 * whole module. `url` is where the first part came from. `compile(url)` and
 * `now(url)` are the page's own requests, which a build tool's differ from.
 */
export function moduleParts(module, url, { compile = compileFrom, now = bytesNow } = {}) {
  const section = partsSection(module);
  if (!section?.parts) return null;
  if (!url) throw new Error("This wasm module comes in parts, which are beside it: load it by its address, not its bytes alone");
  let first = null;
  const parts = section.parts.map(({ name, file }) => {
    let here;
    const joining = new Promise((done) => { here = done; });
    const address = new URL(file, new URL(url, globalThis.document?.baseURI ?? globalThis.location?.href));
    address.search = String(url).match(/\?[^#]*/)?.[0] ?? ""; // the site's stamp (?v=…)
    return { name, url: address.href, compiled: null, joined: false, joining, here, preparing: null, stop: new AbortController() };
  });

  function checked(part, compiled) {
    if (partsSection(compiled)?.build !== section.build) throw new OtherBuildError(`${part.url} is another build's`);
    part.compiled = compiled;
    return part;
  }

  function join(part) {
    if (part.joined) return;
    if (!part.compiled) {
      console.info(`[isomer] ${part.url} was needed before it was here: the page waits for it`);
      part.stop.abort(); // what is still on its way
      checked(part, new WebAssembly.Module(now(part.url)));
    }
    // All that a part takes is the first one's, under one name.
    new WebAssembly.Instance(part.compiled, { primary: first.exports });
    part.joined = true;
    part.here();
    part.compiled = null;
  }

  const imports = {};
  for (const part of parts) {
    imports[`placeholder.${part.name}`] = new Proxy({}, {
      has: () => true,
      get: (_, slot) => (...values) => {
        join(part);
        return first.exports.__indirect_function_table.get(Number(slot))(...values);
      },
    });
  }

  /** Downloads and compiles a part, off the page's thread. */
  const prepare = (part) => part.preparing ??= part.joined ? null
    : compile(part.url, part.stop.signal).then((compiled) => { if (!part.joined) checked(part, compiled); })
      .catch((error) => { part.preparing = null; if (!part.joined) throw error; });

  return {
    imports,
    attach(instance) { first = instance; },
    /** Asks for the part the app is most likely to want next. */
    begin() { prepare(parts[0]).catch(() => {}); }, // `join` says, and tries again
    /** Has every part in place, each as soon as it can be: the one likely
     *  wanted next first, the others after it, together. */
    async join() {
      const [next, ...others] = parts;
      await prepare(next);
      join(next);
      await Promise.all(others.map(async (part) => { await prepare(part); join(part); }));
    },
    /** Resolves once the part likely wanted next is in place: what draws a
     *  MetalView is in it, or in the first. */
    next: parts[0].joining,
    /** Resolves once every part is. */
    all: Promise.all(parts.map((part) => part.joining)),
    get isWhole() { return parts.every((part) => part.joined); },
  };
}

/**
 * Has every part in place, once `shown` resolves (the app's first screen,
 * where that is all the first part is for), trying again when the network
 * fails; a page whose site has since been published anew is loaded again,
 * once.
 */
export async function joinParts(parts, shown = null) {
  await shown;
  const key = "isomer.parts.reloaded";
  for (let wait = 1000; ; wait = Math.min(wait * 2, 60000)) {
    try {
      await parts.join();
      try { sessionStorage.removeItem(key); } catch (_) {}
      return;
    } catch (error) {
      if (error instanceof OtherBuildError) {
        let again = false;
        try { again = !sessionStorage.getItem(key); sessionStorage.setItem(key, "1"); } catch (_) {}
        if (again) return location.reload();
        throw error;
      }
      console.warn(`[isomer] the rest of the app: ${error.message ?? error}`);
      await new Promise((done) => setTimeout(done, wait));
    }
  }
}
