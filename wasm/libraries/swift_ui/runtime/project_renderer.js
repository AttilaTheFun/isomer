// Optional site-root module for hosts of hot Wasm projects. Add this file
// to isomer_web_app.extra_pages and :project_renderer to the app's deps.
// Import it on the first WebGPU Run, inside runHotBundle's webGPUHost
// callback so a missing module or GPU can still fall back to DOM.
import { boot } from "./runtime/boot.js";

export async function mountProject(shell, container, sendEvent) {
  const executor = await shell.ensureMetalHost();
  if (executor.stopped) throw new Error("Project Metal device stopped");
  if (getComputedStyle(container).position === "static") container.style.position = "relative";
  const canvas = document.createElement("canvas");
  canvas.style.cssText = "width:100%;height:100%;display:block;touch-action:none";
  container.appendChild(canvas);
  let surface, bridge, observer, disposeOverlays;
  let unmounted = false;
  function unmount() {
    if (unmounted) return;
    unmounted = true;
    observer?.disconnect();
    disposeOverlays?.();
    if (surface != null && !executor.stopped) executor.removeSurface(surface);
    bridge?.close();
    canvas.remove();
  }
  try {
    surface = executor.addSurface(canvas);
    const project = {
      executor,
      create(host) {
        const created = shell.bridge.isoCreateProject(host, { treeEvent: sendEvent }, surface,
          canvas.clientWidth || window.innerWidth, canvas.clientHeight || window.innerHeight);
        if (!created.ok) throw created.error;
        bridge = created.value;
        return bridge;
      },
    };
    ({ disposeOverlays } = await boot({ canvas, embedded: true, rendererName: "webGPU", project }));
    if (executor.stopped) throw new Error("Project Metal device stopped");
    observer = new ResizeObserver(() => {
      if (!unmounted && !executor.stopped && canvas.isConnected) bridge.isoResize(canvas.clientWidth, canvas.clientHeight);
    });
    observer.observe(canvas);
    return { bridge, unmount };
  } catch (error) {
    unmount();
    throw error;
  }
}
