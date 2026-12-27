// A browser's location that has not been asked for yet, as for a visitor's first
// time, for the first screen's run (first_screen.mjs).

const HERE = { latitude: 0, longitude: 0, accuracy: 10, altitude: null, altitudeAccuracy: null, heading: null, speed: null };
const REFUSED = { code: 1, message: "location is denied" };

/** `options` for browserLocationHost (runtime/location.js), and `answer(state)`,
 *  which has the browser say "granted", "denied" or "prompt" from then on. What
 *  asks for a position waits, as behind the browser's question, until it's
 *  allowed (0° N 0° E) or denied. */
export function standInLocation() {
  const status = { state: "prompt", onchange: null };
  const asked = new Set(), watches = new Map();
  let watch = 0;
  const reply = (success, failure) => {
    if (status.state === "granted") success({ coords: HERE, timestamp: Date.now() });
    else failure?.(REFUSED);
  };
  return {
    options: {
      secure: true,
      geolocation: {
        getCurrentPosition(...request) {
          if (status.state === "prompt") asked.add(request);
          else setTimeout(() => reply(...request), 0);
        },
        watchPosition(...request) {
          const id = watch += 1;
          watches.set(id, request);
          // Not if it has been cleared by then.
          if (status.state !== "prompt") setTimeout(() => { if (watches.has(id)) reply(...request); }, 0);
          return id;
        },
        clearWatch(id) { watches.delete(id); },
      },
      permissions: { query: async () => status },
    },
    answer(state) {
      status.state = state;
      status.onchange?.();
      if (state === "prompt") return;
      for (const request of [...asked, ...watches.values()]) reply(...request);
      asked.clear();
    },
  };
}
