// The page side of the surface check: makes the WebGPU executor for a
// canvas, loads the check's reactor (bytes the driver put in
// window.__metalCheckWasm), connects them, then drives each step and checks
// what the reactor says it saw. Lines go to window.__metalCheck for the
// driver (tools/metal/run_metal_check.js), which also freezes the page when
// asked (window.__metalCheck.request = "freeze": another tab in front for a second).
import { load } from "./surface_check_web.js";
// @ts-ignore: plain JavaScript (esbuild bundles it; nothing typechecks here).
import { createIsomerMetalHost } from "./isomer_metal_webgpu.js";

const w = window as any;
const check: { lines: string[]; done: boolean; request?: string } = (w.__metalCheck = { lines: [], done: false });
const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
const expect = (ok: boolean, what: string) => check.lines.push(`${ok ? "ok" : "FAIL"} ${what}`);

const canvas = document.createElement("canvas");
canvas.style.width = "80px";
canvas.style.height = "60px";
canvas.width = 160;
canvas.height = 120;
document.body.appendChild(canvas);

function dispatch(type: string, init: any) {
  const rect = canvas.getBoundingClientRect();
  const Event = type === "wheel" ? WheelEvent : PointerEvent;
  canvas.dispatchEvent(new Event(type, {
    bubbles: true, cancelable: true, clientX: rect.left + init.x, clientY: rect.top + init.y, ...init,
  }));
}

(async () => {
  try {
    const host = await createIsomerMetalHost(canvas);
    const bridge = await load(w.__metalCheckWasm.buffer);
    host.connect(bridge);
    const state = () => Object.fromEntries(
      (bridge.surfaceCheckState() as string).split("\n").map((line) => line.split(/=(.*)/s).slice(0, 2)));
    const frames = () => Number(state().frames);

    check.lines.push(`started: ${bridge.surfaceCheckStart()}`);

    // C++ on a second canvas: metal-cpp's CA::MetalLayer, Isomer's display
    // link and input handler (metal/cpp/tests/SurfaceTriangle.cpp).
    const second = document.createElement("canvas");
    second.style.width = "64px";
    second.style.height = "48px";
    second.width = 64;
    second.height = 48;
    document.body.appendChild(second);
    const secondID = host.addSurface(second);
    const cppStarted = bridge.surfaceCheckCppStart(secondID);
    expect(cppStarted === "started", `C++: CA::MetalLayer on surface ${secondID}, a display link (${cppStarted})`);
    await sleep(1000);
    let s = state();
    const fps = Number(s.frames);
    expect(fps >= 20, `display link: ${fps} frames in a second`);
    expect(s.timestampsIncrease === "true", "display link: target timestamps increase");
    expect(s.secondDrawableNil === "true", "a second nextDrawable in one frame is nil");
    expect(s.drawableSize === "160x120", `drawableSize is the canvas's backing store (${s.drawableSize})`);
    expect(s.bounds === "80x60", `bounds are its CSS size (${s.bounds})`);
    expect(Number(s.scale) === (window.devicePixelRatio || 1), `contentsScale is devicePixelRatio (${s.scale})`);

    const cpp = Object.fromEntries((bridge.surfaceCheckCppState() as string).split(" ").map((p: string) => p.split("=")));
    expect(Number(cpp.frames) >= 20, `C++: ${cpp.frames} frames drawn and presented in a second`);
    {
      const rect = second.getBoundingClientRect();
      second.dispatchEvent(new PointerEvent("pointerdown", {
        bubbles: true, clientX: rect.left + 5, clientY: rect.top + 6, pointerId: 3, pointerType: "mouse", buttons: 1,
      }));
      const after = (bridge.surfaceCheckCppState() as string);
      expect(after.includes("events=1") && after.endsWith("last=pointer 0 5,6"), `C++: its surface's input (${after})`);
    }
    bridge.surfaceCheckCppStop();

    // Input: a mouse press and drag, a touch, a pinch's ctrl+wheel.
    dispatch("pointerdown", { x: 10, y: 20, pointerId: 1, pointerType: "mouse", buttons: 1, isPrimary: true });
    dispatch("pointermove", { x: 15, y: 25, pointerId: 1, pointerType: "mouse", buttons: 1 });
    dispatch("pointerup", { x: 15, y: 25, pointerId: 1, pointerType: "mouse", buttons: 0 });
    dispatch("pointerdown", { x: 40, y: 30, pointerId: 7, pointerType: "touch", buttons: 1, shiftKey: true });
    dispatch("pointerup", { x: 40, y: 30, pointerId: 7, pointerType: "touch", buttons: 0 });
    dispatch("wheel", { x: 20, y: 20, deltaX: 0, deltaY: -3, ctrlKey: true });
    s = state();
    const events = s.events.split("; ");
    expect(events[0] === "pointer began 1 10,20 mouse b1 m0", `pointer began: ${events[0]}`);
    expect(events[1] === "pointer moved 1 15,25 mouse b1 m0", `pointer moved: ${events[1]}`);
    expect(events[2] === "pointer ended 1 15,25 mouse b0 m0", `pointer ended: ${events[2]}`);
    expect(events[3] === "pointer began 7 40,30 touch b1 m1", `a touch with shift: ${events[3]}`);
    expect(events[5] === "wheel 0,-3 at 20,20 m2", `a pinch, as ctrl+wheel: ${events[5]}`);

    // A resize: the page's canvas larger, then the app's drawable size.
    canvas.style.width = "120px";
    canvas.style.height = "90px";
    canvas.width = 240;
    canvas.height = 180;
    await sleep(300);
    s = state();
    expect(s.bounds === "120x90", `after a resize, bounds follow (${s.bounds})`);
    expect(s.drawableSize === "240x180", `and drawableSize the backing store (${s.drawableSize})`);
    bridge.surfaceCheckSetDrawableSize(100, 50);
    expect(canvas.width === 100 && canvas.height === 50, `setting drawableSize sets the backing store (${canvas.width}x${canvas.height})`);

    // Paused: no frames; resumed: frames again.
    bridge.surfaceCheckPause(true);
    await sleep(100);
    let before = frames();
    await sleep(400);
    expect(frames() - before <= 1, `paused: ${frames() - before} frames in 400 ms`);
    bridge.surfaceCheckPause(false);
    before = frames();
    await sleep(400);
    expect(frames() - before >= 5, `resumed: ${frames() - before} frames in 400 ms`);

    // A frame rate asked for: at most 30 a second.
    bridge.surfaceCheckRate(30);
    before = frames();
    await sleep(1000);
    const capped = frames() - before;
    expect(capped <= 33 && (fps < 45 || capped < fps * 0.75), `at most 30 a second: ${capped} (the display gives ${fps})`);
    bridge.surfaceCheckRate(0);

    // A hidden page (the driver puts another tab in front for a second): no
    // frames while hidden, none made up after, and frames again.
    await sleep(300);
    let atHidden = -1, atShown = -1;
    const onVisibility = () => {
      if (document.visibilityState === "hidden") atHidden = frames();
      else if (atHidden >= 0 && atShown < 0) atShown = frames();
    };
    document.addEventListener("visibilitychange", onVisibility);
    check.request = "freeze";
    while (check.request !== "resumed") await sleep(20);
    while (atShown < 0) await sleep(10);
    document.removeEventListener("visibilitychange", onVisibility);
    const resumedAt = frames();
    await sleep(250);
    const after = frames() - resumedAt;
    expect(atHidden >= 0, "the page was hidden");
    expect(atShown - atHidden <= 1, `hidden: ${atShown - atHidden} frames`);
    expect(after <= Math.ceil(fps * 0.25 * 1.5) + 2, `shown again without a burst: ${after} frames in 250 ms (the display gives ${fps} a second)`);
    const resumed = frames();
    await sleep(750);
    expect(frames() - resumed >= 10, `and frames come again: ${frames() - resumed} in the 750 ms after`);
  } catch (error) {
    check.lines.push(`FAIL ${error}`);
  }
  check.done = true;
})();
