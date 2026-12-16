// The Isomer module's `.onShake` in a browser: the runtime's platform
// command "shake" ("1" while a view has one, "0" when none has) turns the
// accelerometer on and off, and a shake calls back. A phone's browser has
// one; iOS's Safari asks the user first, and only from a tap, so the
// permission is asked at the next touch. A desktop's browser has none,
// and there a shake never comes.

// The sum of the three axes' change between two readings (m/s², gravity
// included) a shake passes, and the time between two shakes.
const THRESHOLD = 25;
const QUIET_MS = 1000;

/** Creates the page's shake listener: `listen(on)` follows the runtime's
 *  command, and `shaken()` runs on each shake while it listens. */
export function createShakeListener(shaken) {
  let listening = false;
  let last = null;
  let lastShake = 0;
  let asking = false;

  const onMotion = (event) => {
    const a = event.accelerationIncludingGravity;
    if (!a || a.x == null) return;
    if (last) {
      const delta = Math.abs(a.x - last.x) + Math.abs(a.y - last.y) + Math.abs(a.z - last.z);
      const now = Date.now();
      if (delta > THRESHOLD && now - lastShake > QUIET_MS) {
        lastShake = now;
        shaken();
      }
    }
    last = { x: a.x, y: a.y, z: a.z };
  };

  const askOnTouch = () => {
    window.removeEventListener("touchend", askOnTouch);
    asking = false;
    DeviceMotionEvent.requestPermission().catch(() => {});
  };

  return {
    listen(on) {
      if (typeof window === "undefined" || typeof DeviceMotionEvent === "undefined" || on === listening) return;
      listening = on;
      if (on) {
        last = null;
        window.addEventListener("devicemotion", onMotion);
        if (typeof DeviceMotionEvent.requestPermission === "function" && !asking) {
          asking = true;
          window.addEventListener("touchend", askOnTouch);
        }
      } else {
        window.removeEventListener("devicemotion", onMotion);
      }
    },
  };
}
