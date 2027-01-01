// The little app of tap_renders.html, in the place of a wasm module's exports:
// the page gives its isoHostEvent and isoRender.
export const Dependencies = {};
export async function load() {
  return {
    metalConnectionID() { return 0; }, metalConnect() {}, metalConnectionClosed() {},
    isoStart(host) { this.host = host; },
    isoSetDisplayScale() {}, isoSetColorScheme() {}, isoSetReduceMotion() {}, isoSetScenePhase() {},
    isoOpenURL() {}, isoResize() {}, isoPointerEvent() {}, isoKeyEvent() { return false; },
  };
}
