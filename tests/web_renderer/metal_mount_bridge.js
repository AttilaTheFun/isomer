// The exports of the reactor boot.js uses. Record even attempted removals
// on a dead host, which the executor itself would silently discard.
export const Dependencies = {};
export async function load() {
  const hosts = [], removed = [], frames = [], gone = [];
  const entries = new Set();
  let handlers = new Map();
  function forget(token) {
    gone.push(token);
    entries.delete(token);
  }
  return {
    hosts, removed, frames, gone, entries,
    draws: 0, maps: 0, resizes: 0, presses: 0,
    metalConnect(host) {
      const connection = hosts.push(host);
      const remove = host.removeSurface;
      host.removeSurface = id => {
        removed.push([connection, id]);
        remove.call(host, id);
      };
    },
    metalConnectionID() { return hosts.length; },
    metalConnectionClosed() {},
    scales: [],
    isoSetDisplayScale(scale) { this.scales.push(scale); },
    isoSetColorScheme() {},
    isoSetReduceMotion() {},
    isoStart(host) { this.host = host; },
    isoOpenURL() {},
    isoRender() { this.draws++; },
    isoResize() { this.resizes++; },
    isoPointerEvent() { this.presses++; },
    isoMapSurfaceRender() { this.maps++; },
    // Swift installs the new handlers before sending the patch. A MetalView
    // entry outlives its handler until the page forgets that specific token.
    installTreeHandlers(slots) {
      handlers = new Map(slots);
      for (const token of handlers.values()) if (token !== "map") entries.add(token);
    },
    isoMetalViewFrame(token, id) { if (entries.has(token)) frames.push([token, id]); },
    isoMetalViewUnmount: forget,
    isoHostEvent(id, value) {
      if (value === "gone" && handlers.has(id)) forget(handlers.get(id));
    },
  };
}
