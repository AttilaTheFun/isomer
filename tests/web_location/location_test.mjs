// CoreLocation's LocationHost on the web (wasm/libraries/swift_ui/runtime/
// location.js) in Node, called as the generated dispatcher calls it, over a
// Geolocation and a Permissions API played here.

import { createLocationHost } from "./location.js";
import { standInLocation } from "./stand_in/location.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}
const tick = () => new Promise((resolve) => setTimeout(resolve, 0));

/** A Geolocation that answers each request with `answer` (a position or an error). */
function geolocation(answer) {
  const watches = new Map();
  let next = 1;
  return {
    watches,
    getCurrentPosition(success, failure) {
      const a = answer();
      setTimeout(() => (a.code ? failure(a) : success(a)), 0);
    },
    watchPosition(success, failure) {
      const id = next++;
      watches.set(id, { success, failure });
      return id;
    },
    clearWatch(id) { watches.delete(id); },
  };
}

const position = {
  coords: { latitude: 51.5, longitude: -0.12, accuracy: 8, altitude: null, altitudeAccuracy: null, heading: NaN, speed: null },
  timestamp: 1_765_000_000_000,
};
const deniedError = { code: 1, message: "User denied Geolocation" };

// Outside a secure context: denied at once, nothing waits.
{
  const host = createLocationHost({ geolocation: geolocation(() => position), secure: false });
  check("insecure: services off", host.servicesEnabled(), false);
  check("insecure: denied", host.authorization(), 2);
  check("insecure: a fix fails denied", (await host.requestLocation(10)).failure, 1);
  check("insecure: the prompt answers denied", await host.requestAuthorization(false), 2);
  const reports = [];
  createLocationHost({ geolocation: geolocation(() => position), secure: false, bridge: () => ({ isomerLocationUpdated: (f) => reports.push(f.failure) }) })
    .startUpdates(10, -1);
  check("insecure: updates fail denied", reports, [1]);
}

// No Geolocation at all: restricted.
{
  const host = createLocationHost({ geolocation: undefined, secure: true });
  check("no geolocation: restricted", host.authorization(), 1);
  check("no geolocation: services off", host.servicesEnabled(), false);
}

// Secure, not yet asked: the prompt is the first position asked for.
{
  const host = createLocationHost({ geolocation: geolocation(() => position), secure: true });
  check("not determined at first", host.authorization(), 0);
  check("asked and granted", await host.requestAuthorization(false), 4);
  const fix = await host.requestLocation(10);
  check("a fix", [fix.failure, fix.latitude, fix.longitude, fix.horizontalAccuracy], [-1, 51.5, -0.12, 8]);
  check("unknown altitude, course and speed are -1", [fix.verticalAccuracy, fix.course, fix.speed], [-1, -1, -1]);
  check("timestamp in seconds", fix.timestamp, 1_765_000_000);
}

// Denied by the user.
{
  const host = createLocationHost({ geolocation: geolocation(() => deniedError), secure: true });
  check("asked and denied", await host.requestAuthorization(false), 2);
  check("a fix fails denied", (await host.requestLocation(10)).failure, 1);
}

// The Permissions API's state, and a change of it told to the guest.
{
  let status;
  const permissions = { query: async () => (status = { state: "granted", onchange: null }) };
  let changes = 0;
  const host = createLocationHost({
    geolocation: geolocation(() => position), permissions, secure: true,
    bridge: () => ({ isomerLocationAuthorizationChanged: () => { changes += 1; } }),
  });
  await tick();
  check("granted already", host.authorization(), 4);
  status.state = "denied";
  status.onchange();
  check("revoked in the browser's settings", host.authorization(), 2);
  check("the guest told of each change", changes, 2);
}

// An app that uses location reads each answer as it is told of it, not later;
// here by the browser that a page's first screen is built with
// (tools/wasm/prerender), which hasn't been asked at first.
{
  const place = standInLocation();
  const told = [];
  const host = createLocationHost({ ...place.options, bridge: () => ({ isomerLocationAuthorizationChanged: () => told.push(host.authorization()) }) });
  await tick();
  check("not asked yet: nothing to tell", [host.servicesEnabled(), host.authorization(), told], [true, 0, []]);
  for (const state of ["granted", "denied", "prompt"]) place.answer(state);
  check("each answer told at once", told, [4, 2, 0]);
}

// And one that asks as it starts has its answer, and its location, once the
// browser is answered.
{
  const place = standInLocation();
  const host = createLocationHost(place.options);
  let answered = null;
  host.requestAuthorization(false).then((status) => { answered = status; });
  await tick();
  check("asked: it waits for the answer", answered, null);
  place.answer("granted");
  await tick();
  check("and has it", answered, 4);
  check("a fix where it's allowed", (await host.requestLocation(10)).failure, -1);
  place.answer("denied");
  check("none where it's denied", (await host.requestLocation(10)).failure, 1);
}

// Updates stopped before the first one came: none comes.
{
  const place = standInLocation();
  place.answer("granted");
  const reports = [];
  const host = createLocationHost({ ...place.options, bridge: () => ({ isomerLocationUpdated: (f) => reports.push(f.failure) }) });
  await tick();
  host.startUpdates(10, -1);
  host.stopUpdates();
  await tick();
  check("stopped at once: nothing reported", reports, []);
  host.startUpdates(10, -1);
  await tick();
  check("started again: one position", reports, [-1]);
}

// Continuous updates: each position reported, stopped when asked.
{
  const geo = geolocation(() => position);
  const reports = [];
  const host = createLocationHost({ geolocation: geo, secure: true, bridge: () => ({ isomerLocationUpdated: (f) => reports.push(f.latitude) }) });
  host.startUpdates(10, -1);
  check("one watch", geo.watches.size, 1);
  for (const { success } of geo.watches.values()) success(position);
  check("its positions reported", reports, [51.5]);
  host.stopUpdates();
  check("stopped", geo.watches.size, 0);
}

if (failures) {
  console.log(`${failures} failed`);
  process.exit(1);
}
console.log("ok all");
