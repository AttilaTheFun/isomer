// What a page boots its app with, for the run that notes what the app runs
// (first_screen.mjs): the page's own script, run up to there.
import { standInGPU } from "./gpu.mjs";

const define = (name, value) => Object.defineProperty(globalThis, name, { value, configurable: true, writable: true });

/** The services the page of `script` (bootScript, prerender.mjs) gives its app,
 *  and the environment boot.js gives an app whose page keeps a choice of
 *  renderer. The script finds a GPU, as in most browsers: a page may say it
 *  needs one, and boot nothing, where there is none. */
export async function pageOptions(script) {
  navigator.gpu = standInGPU();
  // The same each time it is built.
  crypto.getRandomValues = (bytes) => bytes.fill(7);
  const kept = new Map();
  const storage = { getItem: (key) => kept.get(key) ?? null, setItem: (key, value) => { kept.set(key, String(value)); }, removeItem: (key) => { kept.delete(key); } };
  define("localStorage", storage);
  define("sessionStorage", storage);
  const options = await new Promise((boots) => {
    globalThis.isoPageBoots = (options) => { boots(options); return new Promise(() => {}); };
    import(script).then(() => setTimeout(() => boots({}), 100), (error) => {
      console.error(`prerender: the page's script: ${error.message}`);
      boots({});
    });
  });
  return { dependencies: options.dependencies, environment: options.rendererPreferenceKey
    && { ISOMER_COMPONENT_RENDERER: "DOM", ISOMER_RENDERER_ACTIVE: "DOM", ISOMER_RENDERER_NEXT: "DOM" } };
}
