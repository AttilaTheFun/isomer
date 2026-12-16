// run_metal_check.js <bundle.js> <reactor.wasm> — runs Isomer's Metal check
// (metal/tests/web, metal/tests/surface_web) in headless Chrome with WebGPU
// and prints what it reported; exits 1 on a FAIL line or no "done". No
// server: the reactor's bytes and the bundle go to an empty file:// page (a
// secure context, as WebGPU requires) over the DevTools protocol. A page
// asks for something by setting window.__metalCheck.request, and is told
// "resumed" once it is done: "freeze" hides it for a second (another tab in
// front), "scale:N" emulates devicePixelRatio N, "moves:x,y" drags the
// mouse from x,y by eight moves (the browser's own input events). CHROME
// names another Chrome (Linux's), CHROME_FLAGS adds flags (SwiftShader's
// WebGPU).
const { spawn } = require("child_process");
const fs = require("fs");
const [bundlePath, wasmPath, waitSeconds = "30"] = process.argv.slice(2);
const bundle = fs.readFileSync(bundlePath, "utf8");
const wasm = fs.readFileSync(wasmPath).toString("base64");
const chrome = process.env.CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
// Chrome keeps only the last --disable-features: the caller's join its own
// features that reach out on their own (BrowserDriving.swift's quietFeatures).
const callerFlags = (process.env.CHROME_FLAGS || "").split(" ").filter(Boolean);
const isDisable = (flag) => flag.startsWith("--disable-features=");
const disabledFeatures = ["NetworkTimeServiceQuerying", "DnsOverHttpsUpgrade", "AimEnabled", "PreconnectToSearch", "AutofillServerCommunication",
  ...callerFlags.filter(isDisable).flatMap((flag) => flag.slice("--disable-features=".length).split(",")).filter(Boolean)];
const extraFlags = [`--disable-features=${disabledFeatures.join(",")}`, ...callerFlags.filter((flag) => !isDisable(flag))];
const profile = fs.mkdtempSync("/tmp/metal-check-profile-");
const blank = `${profile}/blank.html`;
fs.writeFileSync(blank, "<!doctype html><title>metal check</title><body></body>");
const port = 9333 + Math.floor(Math.random() * 500);
const proc = spawn(chrome, ["--headless=new",
    // Chrome's own background traffic (updates, sync, autofill, metrics) off: a runner reaches only the hosts a job needs.
    "--disable-background-networking", "--disable-component-update", "--disable-default-apps", "--disable-sync", "--disable-domain-reliability", "--metrics-recording-only", "--enable-unsafe-webgpu", "--enable-features=Vulkan", "--use-mock-keychain",
  "--password-store=basic", `--remote-debugging-port=${port}`, `--user-data-dir=${profile}`, "--no-first-run", ...extraFlags, `file://${blank}`],
  { stdio: "ignore" });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const finish = (code) => { proc.kill(); try { fs.rmSync(profile, { recursive: true, force: true }); } catch (_) {} process.exit(code); };
(async () => {
  let targets = null;
  for (let i = 0; i < 50 && !targets; i++) { await sleep(200); try { targets = await (await fetch(`http://127.0.0.1:${port}/json`)).json(); } catch (_) {} }
  const page = targets.find((t) => t.type === "page");
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((r) => (ws.onopen = r));
  let id = 0; const pending = new Map();
  ws.onmessage = (e) => {
    const m = JSON.parse(e.data);
    if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); }
    if (m.method === "Runtime.consoleAPICalled") console.log("  console:", m.params.args.map((a) => a.value ?? a.description).join(" "));
    if (m.method === "Runtime.exceptionThrown") console.log("  exception:", m.params.exceptionDetails.exception?.description || m.params.exceptionDetails.text);
  };
  const send = (method, params = {}) => new Promise((r) => { const n = ++id; pending.set(n, r); ws.send(JSON.stringify({ id: n, method, params })); });
  await send("Runtime.enable");
  await send("Runtime.evaluate", { expression: `window.__metalCheckWasm = Uint8Array.from(atob(${JSON.stringify(wasm)}), (c) => c.charCodeAt(0)); 0` });
  const loaded = await send("Runtime.evaluate", { expression: bundle });
  if (loaded.result.exceptionDetails) console.log("  load exception:", JSON.stringify(loaded.result.exceptionDetails).slice(0, 500));
  let state = null;
  for (let i = 0; i < +waitSeconds * 10; i++) {
    await sleep(100);
    const r = await send("Runtime.evaluate", { expression: "JSON.stringify(window.__metalCheck)", returnByValue: true });
    state = JSON.parse(r.result.result.value || "null");
    if (state?.done) break;
    if (state?.request?.startsWith("scale:")) {
      await send("Emulation.setDeviceMetricsOverride", {
        width: 0, height: 0, mobile: false, deviceScaleFactor: Number(state.request.slice(6)),
      });
      await send("Runtime.evaluate", { expression: "window.__metalCheck.request = 'resumed'; 0" });
    }
    if (state?.request?.startsWith("moves:")) {
      const [x, y] = state.request.slice(6).split(",").map(Number);
      const mouse = (type, dx, buttons) => send("Input.dispatchMouseEvent", {
        type, x: x + dx, y: y + dx, button: buttons || type !== "mouseMoved" ? "left" : "none", buttons, clickCount: type === "mouseMoved" ? 0 : 1,
      });
      await mouse("mouseMoved", 0, 0);
      await mouse("mousePressed", 0, 1);
      for (let i = 1; i <= 8; i++) await mouse("mouseMoved", i * 2, 1);
      await mouse("mouseReleased", 16, 0);
      await send("Runtime.evaluate", { expression: "window.__metalCheck.request = 'resumed'; 0" });
    }
    if (state?.request === "freeze") {
      // Hidden for a second: another tab in front, then this one again (a
      // frozen page's lifecycle, set by CDP, stays hidden when resumed).
      const browser = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
      const bws = new WebSocket(browser.webSocketDebuggerUrl);
      await new Promise((r) => (bws.onopen = r));
      let bid = 0; const bpending = new Map();
      bws.onmessage = (e) => { const m = JSON.parse(e.data); if (m.id && bpending.has(m.id)) { bpending.get(m.id)(m); bpending.delete(m.id); } };
      const bsend = (method, params = {}) => new Promise((r) => { const n = ++bid; bpending.set(n, r); bws.send(JSON.stringify({ id: n, method, params })); });
      const other = await bsend("Target.createTarget", { url: "about:blank" });
      await bsend("Target.activateTarget", { targetId: other.result.targetId });
      await sleep(200);
      const hidden = await send("Runtime.evaluate", { expression: "document.visibilityState", returnByValue: true });
      console.log("  visibility with another tab in front:", hidden.result?.result?.value);
      await sleep(800);
      await bsend("Target.activateTarget", { targetId: page.id });
      await bsend("Target.closeTarget", { targetId: other.result.targetId });
      bws.close();
      await sleep(100);
      await send("Runtime.evaluate", { expression: "window.__metalCheck.request = 'resumed'; 0" });
    }
  }
  for (const line of state?.lines ?? []) console.log(line);
  const failed = !state?.done || state.lines.some((l) => l.startsWith("FAIL"));
  if (!state?.done) console.log("FAIL the check did not finish");
  ws.close();
  finish(failed ? 1 : 0);
})().catch((e) => { console.error(e); finish(1); });
