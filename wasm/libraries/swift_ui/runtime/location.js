// Isomer's CoreLocation in a browser: IsomerLocationHost's `LocationHost`
// (shared/isomer_location_host) over the page's Geolocation API, injected as
// the guest's dependency under `isomerLocation` (`installInjectedLocationHost`
// installs it as CoreLocation's provider when the runtime starts).
//
// - Geolocation is the browser's only in a secure context (HTTPS, or
//   localhost). Elsewhere location is denied at once: a request fails with
//   CLError.denied rather than waiting on a prompt that never comes.
// - The authorization is the Permissions API's (`geolocation`): granted is
//   when-in-use, denied is denied, prompt is not determined; a change in the
//   browser's settings is told to the guest.
// - The browser asks the user when a page first asks for a position, so
//   `requestAuthorization` asks for one (and keeps nothing of it).
// - Nothing here logs a position.

// IsomerLocationAuthorization's (CLAuthorizationStatus') values.
const NOT_DETERMINED = 0, RESTRICTED = 1, DENIED = 2, AUTHORIZED_WHEN_IN_USE = 4;
// IsomerLocationFailure's.
const UNKNOWN = 0, FAILURE_DENIED = 1;
// GeolocationPositionError's PERMISSION_DENIED.
const PERMISSION_DENIED = 1;

const failure = (code) => ({
  failure: code, latitude: 0, longitude: 0, altitude: 0, horizontalAccuracy: -1, verticalAccuracy: -1,
  course: -1, courseAccuracy: -1, speed: -1, speedAccuracy: -1, timestamp: 0,
});

const finite = (value, fallback) => (typeof value === "number" && Number.isFinite(value) ? value : fallback);

function fix(position) {
  const c = position.coords;
  const hasAltitude = typeof c.altitude === "number" && Number.isFinite(c.altitude);
  return {
    failure: -1,
    latitude: c.latitude,
    longitude: c.longitude,
    altitude: hasAltitude ? c.altitude : 0,
    horizontalAccuracy: finite(c.accuracy, -1),
    verticalAccuracy: hasAltitude ? finite(c.altitudeAccuracy, -1) : -1,
    course: finite(c.heading, -1),
    courseAccuracy: -1,
    speed: finite(c.speed, -1),
    speedAccuracy: -1,
    timestamp: position.timestamp / 1000,
  };
}

/** The page's location as the injected dependency the guest's runtime
 *  installs, built with `Dependencies`, the generated builders of the page's
 *  bindings. Empty when the bindings have none (a module without
 *  IsomerLocationHost). `bridge()` answers the page's bridge, for the
 *  exports continuous updates report through (it's there by then). */
export function browserLocationHost(Dependencies, bridge, options = {}) {
  if (!Dependencies || !Dependencies.locationHost) return {};
  return { isomerLocation: Dependencies.locationHost(() => createLocationHost({ ...options, bridge })) };
}

/** `LocationHost` over `navigator.geolocation`. */
export function createLocationHost({
  bridge,
  geolocation = globalThis.navigator?.geolocation,
  permissions = globalThis.navigator?.permissions,
  secure = globalThis.isSecureContext !== false,
} = {}) {
  // The Permissions API's answer, kept as it changes (it answers later).
  let permission = secure && geolocation ? "prompt" : "denied";
  let watch = null;
  const changed = () => bridge?.()?.isomerLocationAuthorizationChanged?.();
  if (secure && geolocation && permissions?.query) {
    permissions.query({ name: "geolocation" }).then((status) => {
      const update = () => {
        const before = permission;
        permission = status.state;
        if (permission !== before) changed();
      };
      update();
      status.onchange = update;
    }, () => { /* no Permissions API for geolocation: prompt until asked */ });
  }
  const authorization = () => {
    if (!geolocation) return RESTRICTED;
    if (!secure) return DENIED;
    if (permission === "granted") return AUTHORIZED_WHEN_IN_USE;
    if (permission === "denied") return DENIED;
    return NOT_DETERMINED;
  };
  const position = (desiredAccuracy, maximumAge) => new Promise((resolve) => {
    geolocation.getCurrentPosition(
      (p) => { permission = "granted"; resolve(fix(p)); },
      (e) => {
        if (e.code === PERMISSION_DENIED) permission = "denied";
        resolve(failure(e.code === PERMISSION_DENIED ? FAILURE_DENIED : UNKNOWN));
      },
      { enableHighAccuracy: desiredAccuracy <= 100, timeout: 10000, maximumAge },
    );
  });
  return {
    servicesEnabled() { return !!geolocation && secure; },
    authorization,
    reducedAccuracy() { return false; },
    async requestAuthorization(always) {
      // A page is asked by the browser when it first wants a position.
      if (authorization() !== NOT_DETERMINED) return authorization();
      await position(1000, Infinity);
      return authorization();
    },
    async requestLocation(desiredAccuracy) {
      if (!geolocation || !secure) return failure(FAILURE_DENIED);
      return position(desiredAccuracy, 0);
    },
    startUpdates(desiredAccuracy, distanceFilter) {
      if (watch !== null) geolocation?.clearWatch(watch);
      watch = null;
      const report = (value) => bridge?.()?.isomerLocationUpdated?.(value);
      if (!geolocation || !secure) { report(failure(FAILURE_DENIED)); return; }
      watch = geolocation.watchPosition(
        (p) => { permission = "granted"; report(fix(p)); },
        (e) => {
          if (e.code === PERMISSION_DENIED) permission = "denied";
          report(failure(e.code === PERMISSION_DENIED ? FAILURE_DENIED : UNKNOWN));
        },
        { enableHighAccuracy: desiredAccuracy <= 100, maximumAge: 0 },
      );
    },
    stopUpdates() {
      if (watch !== null) geolocation?.clearWatch(watch);
      watch = null;
    },
  };
}
