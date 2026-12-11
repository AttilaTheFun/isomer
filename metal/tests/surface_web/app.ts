// The page side of the surface check: makes the WebGPU executor for a
// canvas, loads the check's reactor (bytes the driver put in
// window.__metalCheckWasm), connects them, then drives each step and checks
// what the reactor says it saw. Lines go to window.__metalCheck for the
// driver (tools/metal/run_metal_check.js), which also acts on the page when
// asked (window.__metalCheck.request): "freeze" (another tab in front for a
// second), "scale:2" (devicePixelRatio 2), "moves:x,y" (a real mouse drag of
// eight moves from x,y).
import { load } from "./surface_check_web.js";
// @ts-ignore: plain JavaScript (esbuild bundles it; nothing typechecks here).
import { createIsomerMetalHost } from "./isomer_metal_webgpu.js";

const w = window as any;
const check: { lines: string[]; done: boolean; request?: string } = (w.__metalCheck = { lines: [], done: false });
const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
const expect = (ok: boolean, what: string) => check.lines.push(`${ok ? "ok" : "FAIL"} ${what}`);
async function ask(request: string) {
  check.request = request;
  while (check.request !== "resumed") await sleep(20);
  check.request = undefined;
}

// Sized by CSS alone: its backing store follows.
const canvas = document.createElement("canvas");
canvas.style.width = "80px";
canvas.style.height = "60px";
canvas.style.display = "block";
document.body.style.margin = "0";
document.body.appendChild(canvas);

function dispatch(type: string, init: any) {
  const Event = type === "wheel" ? WheelEvent : PointerEvent;
  canvas.dispatchEvent(new Event(type, { bubbles: true, cancelable: true, ...init }));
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
    second.style.display = "block";
    document.body.appendChild(second);
    const secondID = host.addSurface(second);
    const cppStarted = bridge.surfaceCheckCppStart(secondID);
    expect(cppStarted === "started", `C++: CA::MetalLayer on surface ${secondID}, a display link (${cppStarted})`);
    await sleep(1000);
    let s = state();
    const fps = Number(s.frames);
    expect(fps >= 20, `display link: ${fps} frames in a second`);
    expect(s.timestampsIncrease === "true", "display link: target timestamps increase");
    const skew = Number(s.clockSkew);
    expect(skew > -0.005 && skew < 0.1, `targetTimestamp and CACurrentMediaTime are one clock (target is ${skew} s ahead)`);
    expect(s.secondDrawableNil === "true", "a second nextDrawable in one frame is nil");
    expect(bridge.surfaceCheckDrawableLater() === "drawable", "a drawable is free again in a later task");
    expect(s.drawableSize === "80x60", `the backing store follows the CSS size (${s.drawableSize}), none set by hand`);
    expect(s.bounds === "80x60", `bounds are the content box (${s.bounds})`);
    expect(Number(s.scale) === 1, `contentsScale is devicePixelRatio (${s.scale})`);

    const cpp = Object.fromEntries((bridge.surfaceCheckCppState() as string).split(" ").map((p: string) => p.split("=")));
    expect(Number(cpp.frames) >= 20, `C++: ${cpp.frames} frames drawn in a second`);
    // What presentDrawable presents: a pixel of the next presented drawable,
    // read back after its frame (the triangle's orange in the middle, the
    // navy clear in a corner), and as many presents as frames.
    {
      const [middle, corner] = await Promise.all([host.probePresented(secondID, 32, 24), host.probePresented(secondID, 2, 2)]);
      const near = (got: number[] | null, want: number[]) => !!got && got.every((v, i) => Math.abs(v - want[i]) <= 2);
      expect(near(middle, [255, 128, 0, 255]), `C++: the presented triangle is orange (${middle})`);
      expect(near(corner, [0, 0, 128, 255]), `C++: around it, the clear colour (${corner})`);
      const framesNow = Number(Object.fromEntries((bridge.surfaceCheckCppState() as string).split(" ").map((p: string) => p.split("="))).frames);
      const presents = host.presents(secondID);
      expect(presents > 0 && Math.abs(presents - framesNow) <= 1, `C++: one present a frame (${presents} presents, ${framesNow} frames)`);
    }
    {
      const rect = second.getBoundingClientRect();
      second.dispatchEvent(new PointerEvent("pointerdown", {
        bubbles: true, clientX: rect.left + 5, clientY: rect.top + 6, pointerId: 3, pointerType: "mouse", buttons: 1,
      }));
      const after = (bridge.surfaceCheckCppState() as string);
      expect(after.includes("events=1") && after.endsWith("last=pointer 0 5,6"), `C++: its surface's input (${after})`);
    }
    {
      const cppState = () => Object.fromEntries(
        [...(bridge.surfaceCheckCppState() as string).matchAll(/(\w+)=(\S*)/g)].map((m) => [m[1], Number(m[2])]));
      // How a drawable is presented: its presentedTime set a frame on, and
      // the page's present count, for each way.
      const presentsIn = async (mode: number) => {
        bridge.surfaceCheckCppMode(mode);
        const before = host.presents(secondID);
        await sleep(400);
        const state = cppState();
        return { presents: host.presents(secondID) - before, presented: state.presented, unpresented: state.unpresented };
      };
      let way = await presentsIn(0);
      expect(way.presents >= 5 && way.presented >= 5 && way.unpresented <= 1,
        `C++: presentDrawable before commit presents, presentedTime set (${JSON.stringify(way)})`);
      way = await presentsIn(1);
      expect(way.presents >= 5 && way.presented >= 5 && way.unpresented <= 1,
        `C++: a drawable's own present() presents (${JSON.stringify(way)})`);
      way = await presentsIn(2);
      expect(way.presents === 0 && way.presented <= 1 && way.unpresented >= 5,
        `C++: presentDrawable after commit is refused (${JSON.stringify(way)})`);
      bridge.surfaceCheckCppMode(0);

      // A handler that removes itself from inside its call, on a pointer's
      // end: the end arrives, nothing after it; the host releases both the
      // handler it replaced and itself.
      const rect = second.getBoundingClientRect();
      const press = (type: string) => second.dispatchEvent(new PointerEvent(type, {
        bubbles: true, clientX: rect.left + 10, clientY: rect.top + 10, pointerId: 4, pointerType: "mouse",
        buttons: type === "pointerdown" ? 1 : 0,
      }));
      let state = cppState();
      const events = state.events, released = state.released;
      bridge.surfaceCheckCppRemoveHandlerOnEnd();
      press("pointerdown");
      press("pointerup");
      press("pointerdown");
      state = cppState();
      expect(state.events - events === 2 && !bridge.surfaceCheckHasHandlerOn(secondID),
        `C++: a handler removed from inside itself on the end (${state.events - events} events, then none)`);
      expect(state.released - released === 2, `C++: the replaced and the removed handlers released (${state.released - released})`);

      // A display link destroyed from inside its own frame function.
      bridge.surfaceCheckCppSelfDestroyingLink();
      await sleep(300);
      const temporary = cppState().temporary;
      await sleep(200);
      expect(temporary === 3 && cppState().temporary === 3, `C++: a link destroyed in its third frame, none after (${temporary})`);

      // The surface removed: its handler released with it.
      bridge.surfaceCheckCppRemoveHandlerOnEnd();
      const releasedBefore = cppState().released;
      bridge.surfaceCheckCppStop();
      host.removeSurface(secondID);
      expect(cppState().released - releasedBefore === 1, "C++: removeSurface releases its handler");
    }
    second.remove();

    // devicePixelRatio 2 (a zoom, another screen): the scale and the
    // backing store follow.
    await ask("scale:2");
    await sleep(300);
    s = state();
    expect(Number(s.scale) === 2, `at devicePixelRatio 2, contentsScale is 2 (${s.scale})`);
    expect(s.drawableSize === "160x120", `and the backing store is the content box in device pixels (${s.drawableSize})`);

    // A CSS resize: the backing store follows.
    canvas.style.width = "120px";
    canvas.style.height = "90px";
    await sleep(300);
    s = state();
    expect(s.bounds === "120x90", `after a resize, bounds follow (${s.bounds})`);
    expect(s.drawableSize === "240x180", `and the backing store (${s.drawableSize})`);

    // drawableSize set between a frame's nextDrawable and its commit: that
    // frame's drawable keeps its size, the next frame's has the new one.
    bridge.surfaceCheckResizeInFrame(100, 50);
    await sleep(300);
    s = state();
    expect(s.resizeWidths === "240,100", `a size set mid-frame applies from the next frame (widths ${s.resizeWidths})`);
    expect(canvas.width === 100 && canvas.height === 50, `setting drawableSize sets the backing store (${canvas.width}x${canvas.height})`);
    // The app's size from then on: a CSS resize no longer changes it.
    canvas.style.width = "140px";
    await sleep(300);
    s = state();
    expect(canvas.width === 100 && s.bounds === "140x90", `once the app sets it, a CSS resize changes bounds only (${canvas.width}, ${s.bounds})`);

    // A drawable kept past its frame and presented later: refused.
    const staleBefore = host.staleDrawables;
    bridge.surfaceCheckPresentStale();
    expect(host.staleDrawables === staleBefore + 1, `a drawable used after its frame's task is refused (${host.staleDrawables - staleBefore})`);

    // Input on a bordered, padded, scaled canvas: points from the content
    // box, in the canvas's own coordinates.
    canvas.style.border = "3px solid black";
    canvas.style.padding = "5px";
    canvas.style.transformOrigin = "0 0";
    canvas.style.transform = "scale(1.5)";
    await sleep(100);
    const rect = canvas.getBoundingClientRect();
    const at = (x: number, y: number) => ({ clientX: rect.left + (3 + 5 + x) * 1.5, clientY: rect.top + (3 + 5 + y) * 1.5 });
    dispatch("pointerdown", { ...at(10, 20), pointerId: 1, pointerType: "mouse", buttons: 1, isPrimary: true });
    dispatch("pointermove", { ...at(15, 25), pointerId: 1, pointerType: "mouse", buttons: 1 });
    dispatch("pointerup", { ...at(15, 25), pointerId: 1, pointerType: "mouse", buttons: 0 });
    dispatch("pointerdown", { ...at(40, 30), pointerId: 7, pointerType: "touch", buttons: 1, shiftKey: true });
    dispatch("pointerup", { ...at(40, 30), pointerId: 7, pointerType: "touch", buttons: 0 });
    dispatch("wheel", { ...at(20, 20), deltaX: 0, deltaY: -3, ctrlKey: true });
    s = state();
    let events = s.events.split("; ");
    expect(events[0] === "pointer began 1 10,20 mouse b1 m0 c1", `pointer began, in content-box points: ${events[0]}`);
    expect(events[1] === "pointer moved 1 15,25 mouse b1 m0 c1", `pointer moved: ${events[1]}`);
    expect(events[2] === "pointer ended 1 15,25 mouse b0 m0 c1", `pointer ended: ${events[2]}`);
    expect(events[3] === "pointer began 7 40,30 touch b1 m1 c1", `a touch with shift: ${events[3]}`);
    expect(events[5] === "wheel 0,-3 at 20,20 m2", `a pinch, as ctrl+wheel: ${events[5]}`);

    // A real mouse drag (the browser's own events): each move's coalesced
    // count, which together are the moves made.
    const before = events.length;
    const start = at(30, 30);
    await ask(`moves:${start.clientX},${start.clientY}`);
    await sleep(200);
    events = state().events.split("; ").slice(before);
    const moves = events.filter((e) => e.startsWith("pointer moved") && e.includes(" b1 "));
    const coalesced = moves.reduce((sum, e) => sum + Number(e.split(" c")[1]), 0);
    expect(moves.length >= 1 && coalesced === 8, `eight moves, as ${moves.length} events whose coalesced counts add up to ${coalesced}`);

    // Paused: no frames; resumed: frames again.
    bridge.surfaceCheckPause(true);
    await sleep(100);
    let count = frames();
    await sleep(400);
    expect(frames() - count <= 1, `paused: ${frames() - count} frames in 400 ms`);
    bridge.surfaceCheckPause(false);
    count = frames();
    await sleep(400);
    expect(frames() - count >= 5, `resumed: ${frames() - count} frames in 400 ms`);

    // A frame rate asked for: at most 30 a second.
    bridge.surfaceCheckRate(30);
    count = frames();
    await sleep(1000);
    const capped = frames() - count;
    expect(capped >= 26 && capped <= 33, `at most 30 a second: ${capped} (the display gives ${fps})`);
    bridge.surfaceCheckRate(0);

    // A hidden page (another tab in front for a second): no frames while
    // hidden, none made up after, and frames again.
    await sleep(300);
    let atHidden = -1, atShown = -1;
    const onVisibility = () => {
      if (document.visibilityState === "hidden") atHidden = frames();
      else if (atHidden >= 0 && atShown < 0) atShown = frames();
    };
    document.addEventListener("visibilitychange", onVisibility);
    await ask("freeze");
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

    // The surface removed: its input handler goes with it.
    host.removeSurface(1);
    expect(!bridge.surfaceCheckHasHandler(), "removeSurface takes the surface's input handler away");
  } catch (error) {
    check.lines.push(`FAIL ${error}`);
  }
  check.done = true;
})();
