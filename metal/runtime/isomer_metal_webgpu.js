// Isomer's Metal on WebGPU: performs the command streams Isomer's `Metal`
// module records (metal/isomer_metal/backend/MetalCommands.swift is the
// format; keep the two in step).
//
// Usage (before the app makes its Metal device):
//   const metalHost = await createIsomerMetalHost(canvas);
//   metalHost.connect(bridge);
//
// It is also the host of QuartzCore's layers on its canvases
// (docs/metal_surfaces.md): their sizes and scales (a ResizeObserver says
// when they change), one drawable a task, requestAnimationFrame's frames for
// CAMetalDisplayLink (asked for one at a time, so a hidden page piles none
// up), and pointer and wheel input for IsomerSurfaceInput.
//
// What Metal sets while encoding and WebGPU fixes in a pipeline (the
// primitive type, cull mode and winding, depth-stencil state, depth bias)
// picks a variant of the pipeline, made when first drawn with. Shaders'
// resources are bound by the scheme of the translator (ShaderReflection
// .swift): group 0 a vertex or kernel function's, group 1 a fragment
// function's (or a kernel's grid size).

const PIXEL_FORMATS = {
  10: "r8unorm", 12: "r8snorm", 13: "r8uint", 14: "r8sint",
  20: "r16unorm", 22: "r16snorm", 23: "r16uint", 24: "r16sint", 25: "r16float",
  30: "rg8unorm", 32: "rg8snorm", 33: "rg8uint", 34: "rg8sint",
  53: "r32uint", 54: "r32sint", 55: "r32float",
  60: "rg16unorm", 62: "rg16snorm", 63: "rg16uint", 64: "rg16sint", 65: "rg16float",
  70: "rgba8unorm", 71: "rgba8unorm-srgb", 72: "rgba8snorm", 73: "rgba8uint", 74: "rgba8sint",
  80: "bgra8unorm", 81: "bgra8unorm-srgb",
  90: "rgb10a2unorm", 91: "rgb10a2uint", 92: "rg11b10ufloat", 93: "rgb9e5ufloat",
  103: "rg32uint", 104: "rg32sint", 105: "rg32float",
  110: "rgba16unorm", 112: "rgba16snorm", 113: "rgba16uint", 114: "rgba16sint", 115: "rgba16float",
  123: "rgba32uint", 124: "rgba32sint", 125: "rgba32float",
  250: "depth16unorm", 252: "depth32float", 253: "stencil8", 255: "depth24plus-stencil8",
  260: "depth32float-stencil8",
};

const BYTES_PER_PIXEL = {
  10: 1, 12: 1, 13: 1, 14: 1, 20: 2, 22: 2, 23: 2, 24: 2, 25: 2, 30: 2, 32: 2, 33: 2, 34: 2,
  53: 4, 54: 4, 55: 4, 60: 4, 62: 4, 63: 4, 64: 4, 65: 4, 70: 4, 71: 4, 72: 4, 73: 4, 74: 4,
  80: 4, 81: 4, 90: 4, 91: 4, 92: 4, 93: 4, 103: 8, 104: 8, 105: 8, 110: 8, 112: 8, 113: 8,
  114: 8, 115: 8, 123: 16, 124: 16, 125: 16, 252: 4, 253: 1,
};

const VERTEX_FORMATS = {
  1: "uint8x2", 3: "uint8x4", 4: "sint8x2", 6: "sint8x4", 7: "unorm8x2", 9: "unorm8x4",
  10: "snorm8x2", 12: "snorm8x4", 13: "uint16x2", 15: "uint16x4", 16: "sint16x2", 18: "sint16x4",
  19: "unorm16x2", 21: "unorm16x4", 22: "snorm16x2", 24: "snorm16x4", 25: "float16x2", 27: "float16x4",
  28: "float32", 29: "float32x2", 30: "float32x3", 31: "float32x4", 32: "sint32", 33: "sint32x2",
  34: "sint32x3", 35: "sint32x4", 36: "uint32", 37: "uint32x2", 38: "uint32x3", 39: "uint32x4",
  41: "unorm10-10-10-2", 42: "unorm8x4-bgra", 45: "uint8", 46: "sint8", 47: "unorm8", 48: "snorm8",
  49: "uint16", 50: "sint16", 51: "unorm16", 52: "snorm16", 53: "float16",
};

const BLEND_FACTORS = [
  "zero", "one", "src", "one-minus-src", "src-alpha", "one-minus-src-alpha", "dst", "one-minus-dst",
  "dst-alpha", "one-minus-dst-alpha", "src-alpha-saturated", "constant", "one-minus-constant",
  "constant", "one-minus-constant", "src1", "one-minus-src1", "src1-alpha", "one-minus-src1-alpha",
];
const BLEND_OPERATIONS = ["add", "subtract", "reverse-subtract", "min", "max"];
const COMPARE = ["never", "less", "equal", "less-equal", "greater", "not-equal", "greater-equal", "always"];
const STENCIL_OPERATIONS = [
  "keep", "zero", "replace", "increment-clamp", "decrement-clamp", "invert", "increment-wrap", "decrement-wrap",
];
const TOPOLOGIES = ["point-list", "line-list", "line-strip", "triangle-list", "triangle-strip"];
const CULL_MODES = ["none", "front", "back"];
const ADDRESS_MODES = ["clamp-to-edge", "mirror-repeat", "repeat", "mirror-repeat", "clamp-to-edge", "clamp-to-edge"];
const VIEW_DIMENSIONS = {
  texture1d: "1d", texture1dArray: "2d-array", texture2d: "2d", texture2dArray: "2d-array",
  texture2dMS: "2d", texture3d: "3d", textureCube: "cube", textureCubeArray: "cube-array",
  depth2d: "2d", depth2dArray: "2d-array", depth2dMS: "2d", depthCube: "cube",
};
// MTLTextureType → the view a shader binds.
const TYPE_VIEW = ["1d", "2d-array", "2d", "2d-array", "2d", "cube", "cube-array", "3d", "2d-array", "1d"];
const ARENA = -2;
const PIPELINE_VARIANT_LIMIT = 128;

// Different bound offsets may select different subsets of a shader's
// constants. Keep a bounded number of those subsets and of GPU pipelines
// for each one. Map iteration starts at the least recently used entry.
function cachedVariant(cache, key) {
  const value = cache.get(key);
  if (value && cache.size > 1) {
    cache.delete(key);
    cache.set(key, value);
  }
  return value;
}

function cacheVariant(cache, key, value, limit) {
  if (cache.size >= limit) cache.delete(cache.keys().next().value);
  cache.set(key, value);
  return value;
}

const OPTIONAL_FEATURES = [
  "depth32float-stencil8", "float32-filterable", "rg11b10ufloat-renderable", "bgra8unorm-storage",
  "dual-source-blending", "texture-compression-bc", "unorm16-texture-formats", "snorm16-texture-formats",
];

const MIPMAP_SHADER = /* wgsl */ `
@group(0) @binding(0) var source: texture_2d<f32>;
@group(0) @binding(1) var linear: sampler;
struct Out { @builtin(position) position: vec4<f32>, @location(0) uv: vec2<f32> };
@vertex fn vs(@builtin(vertex_index) i: u32) -> Out {
  let p = vec2<f32>(f32((i << 1u) & 2u), f32(i & 2u));
  return Out(vec4<f32>(p * 2.0 - 1.0, 0.0, 1.0), vec2<f32>(p.x, 1.0 - p.y));
}
@fragment fn fs(in: Out) -> @location(0) vec4<f32> {
  return textureSampleLevel(source, linear, in.uv, 0.0);
}`;

// Use one wrapper per runtime. Replacement is keyed by bridge object identity.
// The device owns its surfaces, command tokens and input callbacks.
const connectedExecutors = new WeakMap();

// How each canvas's context is configured: the device and the format. A canvas
// can have more than one surface, and be another executor's after a lost GPU.
const configurations = new WeakMap();

function failureMessage(error) {
  return String(error?.message || error || "GPU command failed") || "GPU command failed";
}

/** Makes the executor for a canvas (surface 1). */
export async function createIsomerMetalHost(canvas, { powerPreference = "high-performance", alphaMode = "opaque" } = {}) {
  const adapter = await navigator.gpu?.requestAdapter({ powerPreference });
  if (!adapter) throw new Error("WebGPU unavailable");
  const requiredFeatures = OPTIONAL_FEATURES.filter((f) => adapter.features.has(f));
  const device = await adapter.requestDevice({ requiredFeatures });
  const executor = new Executor(device, adapter, alphaMode);
  if (canvas) executor.addSurface(1, canvas);
  const host = {
    metalPerform(commands, token) { executor.perform(commands, token); },
    metalSurfaceWidth(surface) { return executor.surfaces.get(surface)?.canvas.width ?? 0; },
    metalSurfaceHeight(surface) { return executor.surfaces.get(surface)?.canvas.height ?? 0; },
    metalAdapterName() {
      const info = adapter.info || {};
      return info.description || [info.vendor, info.architecture].filter(Boolean).join(" ") || "WebGPU";
    },
    metalSurfacePointWidth(surface) { return executor.contentSize(surface)[0]; },
    metalSurfacePointHeight(surface) { return executor.contentSize(surface)[1]; },
    metalSurfaceScale(surface) { return executor.surfaces.has(surface) ? executor.surfaceScale(executor.surfaces.get(surface)) : 0; },
    metalSetSurfaceSize(surface, width, height) {
      const entry = executor.surfaces.get(surface);
      if (!entry || width <= 0 || height <= 0) return;
      // The app's size from now on: the surface's own no longer sizes it.
      entry.appSized = true;
      executor.setBacking(entry, width, height);
    },
    metalTakeDrawable(surface) { return executor.takeDrawable(surface); },
    metalRequestFrame(surface) { executor.requestFrame(surface); },
    metalWatchInput(surface, watch) { executor.watchInput(surface, watch); },
    /** Hands the executor to the app (its swift_ffi bridge). */
    connect(bridge) { executor.connect(bridge, host); },
    /** Subscribe before connecting. A known loss or replacement is
     *  delivered immediately. Returns a function to stop observing. */
    onStop(callback) { return executor.onStop(callback); },
    /** Retire this device. A later mount needs a fresh host. */
    disconnect() { executor.disconnect(); },
    get stopped() { return !executor.bridge || !!executor.closed; },
    /** Another canvas: its surface number, for IsomerMetalLayer(surface:).
     *  `maximumScale` (0 for none) bounds its pixels per point below the
     *  display's (MetalView's maximumDisplayScale). */
    addSurface(otherCanvas, maximumScale = 0) {
      if (executor.closed) return 0;
      const id = ++executor.lastSurface;
      executor.addSurface(id, otherCanvas, maximumScale);
      return id;
    },
    /** Another bound for a surface's pixels per point, from now on. */
    setMaximumScale(id, maximumScale) {
      const entry = executor.surfaces.get(id);
      if (!entry || entry.maximumScale === maximumScale) return;
      entry.maximumScale = maximumScale;
      executor.rescale(id, entry);
    },
    /** A canvas the page no longer draws to. */
    removeSurface(id) {
      executor.removeSurface(id);
    },
    /** Drawables refused because they were used after their frame's task. */
    get staleDrawables() { return executor.staleDrawables; },
    /** Present commands in successfully completed streams. */
    presents(surface) { return executor.surfaces.get(surface)?.presents ?? 0; },
    /** For a check: a pixel (drawable pixels) of the next drawable presented
     *  on `surface`, as [r, g, b, a], or null. */
    probePresented(surface, x, y) {
      const entry = executor.surfaces.get(surface);
      if (!entry) return Promise.resolve(null);
      const pending = entry.pending;
      return new Promise((resolve) => {
        const probe = { x, y, resolve(pixel) {
          if (!pending.delete(probe)) return;
          probe.buffer?.destroy();
          probe.buffer = probe.object = null;
          resolve(pixel);
        } };
        pending.add(probe);
        entry.probes.push(probe);
      });
    },
    device,
  };
  return host;
}

class Reader {
  constructor(bytes) {
    if (bytes.byteOffset % 4 !== 0) bytes = bytes.slice();
    this.bytes = bytes;
    this.ints = new Int32Array(bytes.buffer, bytes.byteOffset, bytes.byteLength >> 2);
    this.floats = new Float32Array(bytes.buffer, bytes.byteOffset, bytes.byteLength >> 2);
    this.position = 0;
  }
  get done() { return this.position >= this.ints.length; }
  int() { return this.ints[this.position++]; }
  uint() { return this.ints[this.position++] >>> 0; }
  float() { return this.floats[this.position++]; }
  data() {
    const count = this.int();
    const start = this.position * 4;
    this.position += (count + 3) >> 2;
    return this.bytes.subarray(start, start + count);
  }
  string() { return new TextDecoder().decode(this.data()); }
}

class Executor {
  constructor(device, adapter, alphaMode) {
    this.device = device;
    this.uniformAlignment = device.limits?.minUniformBufferOffsetAlignment;
    this.storageAlignment = device.limits?.minStorageBufferOffsetAlignment ?? 256;
    this.queue = device.queue;
    this.alphaMode = alphaMode;
    this.objects = new Map();
    this.surfaces = new Map();
    this.lastSurface = 1;
    this.samplerCache = new Map();
    this.warned = new Set();
    this.arena = null;
    this.arenaLength = 0;
    this.arenaTail = new Uint8Array(256);
    this.gridArena = null;
    this.bridge = null;
    this.connection = 0;
    this.connected = false;
    this.closed = null;
    this.listeners = new Set();
    this.pending = new Set();
    this.mipmapPipelines = new Map();
    this.staleDrawables = 0;
    this.onError = (event) => this.warn(failureMessage(event.error));
    device.addEventListener?.("uncapturederror", this.onError);
    // One listener per device. Racing each command against device.lost
    // would retain every completed frame until the device went away.
    device.lost?.then(({ reason, message }) => {
      this.stop({ lost: true, reason: reason ?? "unknown", message: message ?? "" });
    });
  }

  connect(bridge, host) {
    if (this.bridge === bridge || (this.connected && this.closed)) return;
    if (this.connected) throw new Error("Metal host already connected");
    const prior = connectedExecutors.get(bridge);
    if (this.closed) {
      // A device can be lost even before requestDevice returns to the
      // caller. Report that loss once, without displacing a live host.
      if (!this.closed.lost || prior) return;
      this.connected = true;
      bridge.metalConnect(host);
      const id = bridge.metalConnectionID?.();
      if (id) bridge.metalConnectionClosed(id, true, this.closed.reason, this.closed.message);
      return;
    }
    prior?.disconnect();
    // A completion or stop callback can itself install a replacement.
    if (this.closed || connectedExecutors.has(bridge)) return this.disconnect();
    this.connected = true;
    this.bridge = bridge;
    connectedExecutors.set(bridge, this);
    try {
      bridge.metalConnect(host);
      if (this.bridge !== bridge || !bridge.metalConnectionID) return;
      // A new bridge with no active Swift backend is already retired.
      // Never route its tokens through the untagged legacy callback.
      this.connection = bridge.metalConnectionID();
      if (!this.connection) this.disconnect();
    } catch (error) {
      this.disconnect();
      throw error;
    }
  }

  onStop(callback) {
    if (this.closed) {
      callback(this.closed);
      return () => {};
    }
    const notify = (event) => callback(event);
    this.listeners.add(notify);
    return () => this.listeners.delete(notify);
  }

  disconnect() {
    this.stop({ lost: false, reason: "", message: "" });
  }

  stop(event) {
    if (this.closed) return;
    this.closed = Object.freeze(event);
    const bridge = this.bridge;
    this.bridge = null;
    if (bridge) connectedExecutors.delete(bridge);
    // Cancel browser work before calling back into Swift. Swift removes
    // input handlers for the whole connection, even on replacement.
    for (const id of this.surfaces.keys()) this.removeSurface(id);
    if (this.askAgain) {
      document.removeEventListener("visibilitychange", this.askAgain);
      document.removeEventListener("resume", this.askAgain);
    }
    this.scaleQuery?.removeEventListener?.("change", this.scaleChanged);
    if (this.taskChannel) {
      this.afterTaskWork = [];
      this.taskChannel.port1.close();
      this.taskChannel.port2.close();
    }
    this.device.removeEventListener?.("uncapturederror", this.onError);
    for (const task of this.pending) {
      this.releaseReads(task);
      task.probes.length = task.presents.length = 0;
    }
    this.pending.clear();
    this.objects.clear();
    this.samplerCache.clear();
    this.mipmapPipelines.clear();
    this.arena = this.gridArena = this.mipmapSampler = null;
    this.arenaLength = 0;
    this.arenaTail = null;
    const { lost, reason, message } = event;
    if (!lost) this.device.destroy?.();
    try {
      if (this.connection) bridge.metalConnectionClosed(this.connection, lost, reason, message);
    } finally {
      for (const notify of this.listeners) {
        this.listeners.delete(notify);
        try { notify(event); } catch (error) { console.error("[isomer metal]", error); }
      }
    }
  }

  warn(message) {
    if (this.warned.has(message) || this.warned.size > 100) return;
    this.warned.add(message);
    console.warn("[isomer metal]", message);
  }

  addSurface(id, canvas, maximumScale = 0) {
    const context = canvas.getContext("webgpu");
    const entry = {
      id, canvas, context, taken: false, frame: null, listeners: [], observer: null, appSized: false, maximumScale, drawables: [],
      presents: 0, probes: [], pending: new Set(),
    };
    this.surfaces.set(id, entry);
    this.watchSurface(id, entry);
  }

  removeSurface(id) {
    const entry = this.surfaces.get(id);
    if (!entry) return;
    this.surfaces.delete(id);
    if (entry.frame != null) cancelAnimationFrame(entry.frame);
    entry.observer?.disconnect();
    for (const probe of entry.pending) probe.resolve(null);
    entry.probes = [];
    for (const [type, listener] of entry.listeners) entry.canvas.removeEventListener(type, listener);
    if (entry.listeners.length) entry.canvas.style.touchAction = entry.touchAction;
    this.retireDrawables(entry);
    // Chromium keeps a configured context after its canvas has gone, with a
    // texture of the canvas's size. What was drawn has been submitted. (Once
    // the executor has stopped, its device's textures go with the device, and
    // the page keeps its last picture.)
    if (configurations.get(entry.context)?.device === this.device && !this.surfacesOn(entry.context).length) {
      configurations.delete(entry.context);
      if (!this.closed) entry.context.unconfigure?.();
    }
    // Its input handler goes with it.
    this.bridge?.isomerSurfaceRemoved?.(id);
  }

  /** The surfaces whose canvas has this context: one, as a rule. */
  surfacesOn(context) { return [...this.surfaces.values()].filter((entry) => entry.context === context); }

  /** A canvas's content box in CSS pixels (points): inside its padding. */
  contentSize(id) {
    const canvas = this.surfaces.get(id)?.canvas;
    if (!canvas) return [0, 0];
    const style = getComputedStyle(canvas);
    const padX = (parseFloat(style.paddingLeft) || 0) + (parseFloat(style.paddingRight) || 0);
    const padY = (parseFloat(style.paddingTop) || 0) + (parseFloat(style.paddingBottom) || 0);
    return [Math.max(0, canvas.clientWidth - padX), Math.max(0, canvas.clientHeight - padY)];
  }

  /** Sets a canvas's backing store: after the task while a drawable of it
   *  is out (resizing the canvas would swap the texture under it), so a
   *  size set between nextDrawable and commit applies from the next frame. */
  setBacking(entry, width, height) {
    const apply = () => {
      if (this.surfaces.get(entry.id) !== entry) return;
      if (entry.canvas.width !== width) entry.canvas.width = width;
      if (entry.canvas.height !== height) entry.canvas.height = height;
    };
    if (entry.taken) this.afterTask(apply);
    else apply();
  }

  // MARK: Surfaces as QuartzCore's host

  /** One drawable a task: a canvas's current texture is the task's, and the
   *  next comes once the browser has presented it. */
  takeDrawable(id) {
    const entry = this.surfaces.get(id);
    if (!entry || entry.taken || !this.bridge) return false;
    entry.taken = true;
    this.afterTask(() => {
      entry.taken = false;
      this.retireDrawables(entry);
    });
    return true;
  }

  /** A frame is over (its animation frame callback and the microtasks it
   *  queued have run, or the task that took a drawable has ended): its
   *  drawables are refused from now on, as the browser presents the
   *  canvas's texture before any later task. */
  retireDrawables(entry) {
    for (const [id, object] of entry.drawables) {
      if (this.objects.get(id) === object) this.objects.set(id, this.staleDrawable(object.format, object.width, object.height));
    }
    entry.drawables = [];
  }

  /** What a drawable becomes once its frame's task is over: a texture no one
   *  sees, made (and counted, with a warning) the first time it is used, so
   *  a drawable kept past its frame never draws into a later frame's. */
  staleDrawable(format, width, height) {
    const executor = this;
    let texture = null;
    return {
      kind: "texture", type: 2, format, drawable: false, stale: true, width, height,
      get texture() {
        if (!texture) {
          executor.staleDrawables += 1;
          executor.warn("a CAMetalDrawable was used after its frame's task: refused (acquire one a frame, and present it in that frame)");
          texture = executor.device.createTexture({
            size: [width || 1, height || 1], format: PIXEL_FORMATS[format] || "bgra8unorm",
            usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC | GPUTextureUsage.COPY_DST,
          });
        }
        return texture;
      },
      destroy() { texture?.destroy(); },
    };
  }

  /** A pixel of a presented drawable, for a check: copied out after the
   *  frame's commands, as [r, g, b, a] (0-255), or null. */
  readProbe(probe, object) {
    const { x, y } = probe;
    const buffer = probe.buffer = this.device.createBuffer({ size: 256, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ });
    const encoder = this.device.createCommandEncoder();
    encoder.copyTextureToBuffer({ texture: object.texture, origin: { x, y } }, { buffer, bytesPerRow: 256 }, [1, 1]);
    this.queue.submit([encoder.finish()]);
    const bgra = object.texture.format.startsWith("bgra");
    probe.pixel = buffer.mapAsync(GPUMapMode.READ).then(() => {
      if (!probe.buffer) return null;
      const [a, b, c, d] = new Uint8Array(buffer.getMappedRange(0, 4));
      return bgra ? [c, b, a, d] : [a, b, c, d];
    }).catch(() => null);
  }

  /** `work` once the current task has ended (a message's task follows it). */
  afterTask(work) {
    if (!this.taskChannel) {
      this.taskChannel = new MessageChannel();
      this.afterTaskWork = [];
      this.taskChannel.port1.onmessage = () => {
        const queued = this.afterTaskWork;
        this.afterTaskWork = [];
        for (const item of queued) item();
      };
    }
    if (this.afterTaskWork.length === 0) this.taskChannel.port2.postMessage(0);
    this.afterTaskWork.push(work);
  }

  /** One animation frame for a surface: the app's isomerSurfaceFrame. */
  requestFrame(id) {
    const entry = this.surfaces.get(id);
    if (!entry || entry.frame != null || !this.bridge) return;
    this.watchResumes();
    const frame = entry.frame = requestAnimationFrame((timestamp) => {
      if (this.surfaces.get(id) !== entry || entry.frame !== frame) return;
      entry.frame = null;
      this.checkScale();
      this.bridge?.isomerSurfaceFrame?.(id, timestamp);
      // After the microtasks the frame queued (work it handed on), before
      // any later task.
      queueMicrotask(() => this.retireDrawables(entry));
    });
  }

  /** A page frozen (or discarded and restored) may drop a frame it was
   *  asked for: shown or resumed again, each surface waiting for one asks
   *  anew, so its display links go on (one frame, not those missed). */
  watchResumes() {
    if (this.askAgain || typeof document === "undefined") return;
    const askAgain = this.askAgain = () => {
      if (document.visibilityState !== "visible") return;
      for (const [id, entry] of this.surfaces) {
        if (entry.frame == null) continue;
        cancelAnimationFrame(entry.frame);
        entry.frame = null;
        this.requestFrame(id);
      }
    };
    document.addEventListener("visibilitychange", askAgain);
    document.addEventListener("resume", askAgain);
  }

  /** A surface's size and scale: its backing store follows its content box
   *  in device pixels (unless the app has set its drawableSize), and the app
   *  hears of each change. */
  watchSurface(id, entry) {
    if (typeof ResizeObserver === "function") {
      entry.observer = new ResizeObserver((entries) => {
        if (this.surfaces.get(id) !== entry) return;
        const last = entries[entries.length - 1];
        const box = last?.contentBoxSize?.[0];
        if (!box) return;
        const scale = this.surfaceScale(entry);
        const width = Math.round(box.inlineSize * scale), height = Math.round(box.blockSize * scale);
        // The device pixels the box snaps to, when they agree with
        // devicePixelRatio (they differ from the product by a pixel at
        // most; an emulated scale, as DevTools sets, leaves them unscaled).
        const device = last.devicePixelContentBoxSize?.[0];
        const snapped = device && Math.abs(device.inlineSize - width) <= 1 && Math.abs(device.blockSize - height) <= 1;
        this.surfaceResized(id, entry, snapped ? device.inlineSize : width, snapped ? device.blockSize : height);
      });
      try {
        entry.observer.observe(entry.canvas, { box: "device-pixel-content-box" });
      } catch (_) {
        entry.observer.observe(entry.canvas);
      }
    }
    this.watchScale();
  }

  surfaceResized(id, entry, width, height) {
    if (!entry.appSized && width > 0 && height > 0) this.setBacking(entry, width, height);
    this.bridge?.isomerSurfaceChanged?.(id);
  }

  /** devicePixelRatio's changes (a page zoomed, a window moved to another
   *  screen), which a ResizeObserver doesn't always report: through a
   *  `resolution` media query, and checked again before each frame (an
   *  emulated scale, as DevTools sets, may change no media query). */
  watchScale() {
    this.scale ??= globalThis.devicePixelRatio || 1;
    if (this.scaleQuery || typeof matchMedia !== "function" || this.closed) return;
    this.scaleQuery = matchMedia(`(resolution: ${this.scale}dppx)`);
    this.scaleChanged = () => {
      this.scaleQuery = null;
      this.checkScale();
      this.watchScale();
    };
    this.scaleQuery.addEventListener("change", this.scaleChanged, { once: true });
  }

  /** When devicePixelRatio has changed: every surface's backing store and
   *  scale again. */
  checkScale() {
    const scale = globalThis.devicePixelRatio || 1;
    if (scale === this.scale) return;
    this.scale = scale;
    for (const [id, entry] of this.surfaces) this.rescale(id, entry);
  }

  /** A surface's pixels per point: the display's, up to its own maximum. */
  surfaceScale(entry) {
    const scale = globalThis.devicePixelRatio || 1;
    return entry.maximumScale > 0 ? Math.min(scale, entry.maximumScale) : scale;
  }

  /** The backing store again, for a scale that changed. */
  rescale(id, entry) {
    const [width, height] = this.contentSize(id), scale = this.surfaceScale(entry);
    this.surfaceResized(id, entry, Math.round(width * scale), Math.round(height * scale));
  }

  /** A surface's pointer and wheel input, to the app, while it has a handler
   *  (IsomerSurfaceInput); the canvas then takes its touches itself, rather
   *  than scroll or zoom the page. */
  watchInput(id, watch) {
    const entry = this.surfaces.get(id);
    if (!entry) return;
    const { canvas } = entry;
    if (!entry.listeners.length && watch) entry.touchAction = canvas.style.touchAction;
    for (const [type, listener] of entry.listeners) canvas.removeEventListener(type, listener);
    entry.listeners = [];
    if (!watch) {
      canvas.style.touchAction = entry.touchAction ?? "";
      return;
    }
    canvas.style.touchAction = "none";
    const modifiers = (e) => (e.shiftKey ? 1 : 0) | (e.ctrlKey ? 2 : 0) | (e.altKey ? 4 : 0) | (e.metaKey ? 8 : 0);
    const kinds = { mouse: 0, touch: 1, pen: 2 };
    // Points from the content box's top left: offsetX and offsetY are from
    // the padding box, in the canvas's own (untransformed) coordinates.
    const location = (e) => {
      const style = getComputedStyle(canvas);
      return [e.offsetX - (parseFloat(style.paddingLeft) || 0), e.offsetY - (parseFloat(style.paddingTop) || 0)];
    };
    const pointer = (phase) => (e) => {
      if (this.surfaces.get(id) !== entry || !this.bridge?.isomerSurfacePointer) return;
      const [x, y] = location(e);
      // Capture keeps a drag's moves coming off the canvas; a pointer the
      // browser has no record of can't be captured, and isn't lost for it.
      if (phase === 0) { try { canvas.setPointerCapture?.(e.pointerId); } catch (_) {} }
      const coalesced = phase === 1 ? (e.getCoalescedEvents?.().length || 1) : 1;
      const pressure = e.pressure || (e.buttons ? 0.5 : 0);
      this.bridge.isomerSurfacePointer(
        id, phase, e.pointerId, x, y, kinds[e.pointerType] ?? 0, e.buttons, pressure, modifiers(e), coalesced);
    };
    const wheel = (e) => {
      if (this.surfaces.get(id) !== entry || !this.bridge?.isomerSurfaceWheel) return;
      e.preventDefault();
      const [x, y] = location(e);
      // Lines and pages to points, as browsers mostly report pixels.
      const scale = e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? canvas.clientHeight : 1;
      this.bridge.isomerSurfaceWheel(id, e.deltaX * scale, e.deltaY * scale, x, y, modifiers(e));
    };
    const listeners = [
      ["pointerdown", pointer(0)], ["pointermove", pointer(1)], ["pointerup", pointer(2)],
      ["pointercancel", pointer(3)], ["wheel", wheel],
    ];
    for (const [type, listener] of listeners) {
      canvas.addEventListener(type, listener, type === "wheel" ? { passive: false } : undefined);
    }
    entry.listeners = listeners;
  }

  // MARK: Streams

  perform(bytes, token) {
    if (!this.bridge) return;
    const task = { token, buffers: [], reads: [], probes: [], presents: [] };
    this.pending.add(task);
    // Decode borrowed Wasm memory and pop the scope synchronously. Keep
    // every wait, even if starting a later map or popping the scope throws.
    const waits = [];
    try {
      this.device.pushErrorScope("validation");
      try {
        this.submit(bytes, task, waits);
      } finally {
        waits.push(this.device.popErrorScope().then(error => { if (error) throw error; }));
      }
    } catch (error) {
      waits.push(Promise.reject(error));
    }
    Promise.all(waits).then(
      () => this.settled(task, ""),
      error => this.settled(task, failureMessage(error)),
    );
  }

  settled(task, failure) {
    if (!task.reads.length) return this.finish(task, failure);
    // Multiple submissions can write the same Swift buffer or texture.
    // Their validation scopes and maps can settle in a different order.
    // Return staging bytes in submission order so an older readback can
    // never overwrite newer data. Non-reading frames need no such wait.
    task.failure = failure;
    for (const read of this.pending) {
      if (!read.reads.length) continue;
      if (read.failure === undefined) break;
      this.finish(read, read.failure);
    }
  }

  submit(bytes, task, waits) {
    const reader = new Reader(bytes);
    const frame = { encoder: null, pass: null, kind: null, state: null, reads: [], probes: task.probes,
      presents: task.presents, bindGroups: new Map(), gridOffset: 0 };
    while (!reader.done) {
      const opcode = reader.uint();
      const handler = this.handlers[opcode];
      if (!handler) throw new Error(`unknown command ${opcode}`);
      handler.call(this, reader, frame);
    }
    if (frame.pass) frame.pass.end();
    if (task.token && frame.reads.length) {
      frame.encoder ??= this.device.createCommandEncoder();
      for (const read of frame.reads) {
        const result = this.encodeRead(frame.encoder, read, task);
        if (!result) throw new Error(`Cannot read GPU resource ${read.id}`);
        task.reads.push(result);
      }
    }
    if (frame.encoder) this.queue.submit([frame.encoder.finish()]);
    for (const probe of task.probes) {
      this.readProbe(probe, probe.object);
      probe.object = null;
    }
    if (task.token) {
      waits.push(this.queue.onSubmittedWorkDone());
      for (const buffer of task.buffers) waits.push(buffer.mapAsync(GPUMapMode.READ));
    }
  }

  releaseReads(task) {
    for (const buffer of task.buffers) buffer.destroy();
    task.reads.length = task.buffers.length = 0;
  }

  finish(task, failure) {
    // Loss and replacement already drained Swift's map. A stale promise
    // cannot complete work on a new device, even if tokens are reused.
    if (!this.pending.delete(task)) return;
    let bytes = new Uint8Array(0);
    if (!failure && task.reads.length) {
      try { bytes = this.readbackBytes(task.reads); }
      catch (error) { failure = failureMessage(error); }
    }
    this.releaseReads(task);
    if (failure) this.warn(failure);
    else for (const id of task.presents) {
      const surface = this.surfaces.get(id);
      if (surface) surface.presents += 1;
    }
    for (const probe of task.probes) {
      if (failure) probe.resolve(null);
      else probe.pixel.then(probe.resolve);
    }
    if (!task.token) return;
    if (this.connection) this.bridge.metalFinished(this.connection, task.token, bytes, failure);
    // An old bridge can only express success.
    else if (!failure) this.bridge.metalCompleted(task.token, bytes);
  }

  ensureEncoder(frame) {
    frame.encoder ??= this.device.createCommandEncoder();
    return frame.encoder;
  }

  endPass(frame) {
    if (frame.pass) frame.pass.end();
    frame.pass = null;
    frame.kind = null;
    frame.state = null;
  }

  // MARK: Resources

  buffer(id) {
    if (id === ARENA) return this.arena;
    return this.objects.get(id)?.buffer;
  }

  textureView(id, level = 0, slice = 0, depthPlane = 0) {
    const object = this.objects.get(id);
    if (!object) return null;
    if (object.drawable) return object.texture.createView();
    if (object.view && level === 0 && slice === 0) return object.view;
    return object.texture.createView({
      dimension: object.type === 7 ? "3d" : "2d",
      baseMipLevel: level + (object.baseLevel || 0), mipLevelCount: 1,
      baseArrayLayer: object.type === 7 ? 0 : slice + (object.baseSlice || 0), arrayLayerCount: 1,
    });
  }

  makeTexture(id, type, format, width, height, depth, layers, levels, samples, usage) {
    const gpuFormat = PIXEL_FORMATS[format];
    if (!gpuFormat) {
      this.warn(`pixel format ${format} is not supported on WebGPU`);
      return;
    }
    const isDepth = format >= 250;
    let gpuUsage = GPUTextureUsage.COPY_SRC | GPUTextureUsage.COPY_DST | GPUTextureUsage.TEXTURE_BINDING;
    if (usage & 2 && !isDepth) gpuUsage |= GPUTextureUsage.STORAGE_BINDING;
    if (usage & 4 || (levels > 1 && !isDepth)) gpuUsage |= GPUTextureUsage.RENDER_ATTACHMENT;
    if (samples > 1) gpuUsage = GPUTextureUsage.RENDER_ATTACHMENT | (usage & 1 ? GPUTextureUsage.TEXTURE_BINDING : 0);
    const texture = this.device.createTexture({
      dimension: type === 7 ? "3d" : type === 0 || type === 9 ? "1d" : "2d",
      size: { width, height: type === 0 || type === 9 ? 1 : height, depthOrArrayLayers: type === 7 ? depth : layers },
      format: gpuFormat, mipLevelCount: levels, sampleCount: samples, usage: gpuUsage,
    });
    const viewDimension = TYPE_VIEW[type];
    const view = texture.createView({ dimension: viewDimension });
    this.objects.set(id, { kind: "texture", texture, view, type, format, width, height, depth, layers, levels });
  }

  handlers = {
    // createBuffer: id, length, storage mode
    1(r) {
      const id = r.int(), length = r.int();
      r.int();
      const buffer = this.device.createBuffer({
        size: Math.max(4, (length + 3) & ~3),
        usage: GPUBufferUsage.STORAGE | GPUBufferUsage.VERTEX | GPUBufferUsage.INDEX | GPUBufferUsage.UNIFORM
          | GPUBufferUsage.INDIRECT | GPUBufferUsage.COPY_SRC | GPUBufferUsage.COPY_DST,
      });
      this.objects.set(id, { kind: "buffer", buffer, length });
    },
    // writeBuffer: id, offset, bytes
    2(r) {
      const id = r.int(), offset = r.int(), data = r.data();
      const buffer = this.buffer(id);
      if (buffer && data.length) this.queue.writeBuffer(buffer, offset, data, 0, Math.min(data.length, buffer.size - offset) & ~3);
    },
    // createTexture
    3(r) {
      const id = r.int(), type = r.int(), format = r.int(), width = r.int(), height = r.int(), depth = r.int();
      const layers = r.int(), levels = r.int(), samples = r.int(), usage = r.int();
      this.makeTexture(id, type, format, width, height, depth, layers, levels, samples, usage);
    },
    // writeTexture
    4(r) {
      const id = r.int(), level = r.int(), slice = r.int(), x = r.int(), y = r.int(), z = r.int();
      const width = r.int(), height = r.int(), depth = r.int(), bytesPerRow = r.int(), bytesPerImage = r.int();
      const data = r.data();
      const object = this.objects.get(id);
      if (!object) return;
      this.queue.writeTexture(
        { texture: object.texture, mipLevel: level, origin: { x, y, z: object.type === 7 ? z : slice } },
        data, { bytesPerRow, rowsPerImage: Math.max(1, Math.floor(bytesPerImage / Math.max(bytesPerRow, 1))) },
        { width, height, depthOrArrayLayers: depth },
      );
    },
    // createSampler
    5(r) {
      const id = r.int(), min = r.int(), mag = r.int(), mip = r.int(), s = r.int(), t = r.int(), rr = r.int();
      const compare = r.int(), anisotropy = r.int(), lodMin = r.float(), lodMax = r.float();
      r.int();
      const filtering = min === 1 && mag === 1 && mip === 2;
      const sampler = this.device.createSampler({
        minFilter: min ? "linear" : "nearest", magFilter: mag ? "linear" : "nearest",
        mipmapFilter: mip === 2 ? "linear" : "nearest",
        addressModeU: ADDRESS_MODES[s], addressModeV: ADDRESS_MODES[t], addressModeW: ADDRESS_MODES[rr],
        compare: compare >= 0 ? COMPARE[compare] : undefined,
        maxAnisotropy: filtering ? Math.max(1, Math.min(anisotropy, 16)) : 1,
        lodMinClamp: lodMin, lodMaxClamp: mip === 0 ? lodMin : lodMax,
      });
      this.objects.set(id, { kind: "sampler", sampler });
    },
    // createShader: id, WGSL, reflection
    6(r) {
      const id = r.int(), code = r.string(), reflection = JSON.parse(r.string());
      this.objects.set(id, this.shader(code, reflection));
    },
    // createRenderPipeline: id, descriptor JSON
    7(r) {
      const id = r.int(), descriptor = JSON.parse(r.string());
      const vertex = this.objects.get(descriptor.vertex);
      const fragment = descriptor.fragment != null ? this.objects.get(descriptor.fragment) : null;
      this.objects.set(id, this.pipeline({ kind: "render", descriptor, vertex, fragment }));
    },
    // createComputePipeline: id, shader
    8(r) {
      const id = r.int(), shader = this.objects.get(r.int());
      this.objects.set(id, this.pipeline({ kind: "compute", shader }));
    },
    // destroy: id
    9(r) {
      const id = r.int();
      const object = this.objects.get(id);
      if (!object) return;
      if (object.kind === "buffer") object.buffer.destroy();
      if (object.kind === "texture" && !object.drawable && !object.isView) object.stale ? object.destroy() : object.texture.destroy();
      this.objects.delete(id);
    },
    // createTextureView
    10(r) {
      const id = r.int(), source = this.objects.get(r.int()), format = r.int(), type = r.int();
      const baseLevel = r.int(), levels = r.int(), baseSlice = r.int(), slices = r.int();
      if (!source) return;
      const view = source.texture.createView({
        format: PIXEL_FORMATS[format], dimension: TYPE_VIEW[type],
        baseMipLevel: baseLevel, mipLevelCount: levels, baseArrayLayer: baseSlice, arrayLayerCount: slices,
      });
      const object = { ...source, view, type, format, baseLevel, baseSlice, isView: true };
      this.objects.set(id, object);
      // A drawable's is refused with it, once the drawable's frame is over.
      source.surface?.drawables.push([id, object]);
    },
    // writeArena: bytes
    11(r) {
      const data = r.data();
      const size = (data.length + 255) & ~255;
      this.arenaLength = size;
      if (!this.arena || this.arena.size < size) {
        this.arena?.destroy();
        this.arena = this.device.createBuffer({
          size: Math.max(size * 2, 64 << 10),
          usage: GPUBufferUsage.STORAGE | GPUBufferUsage.VERTEX | GPUBufferUsage.INDEX | GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST,
        });
      }
      // CommandBuffer.arenaAppend zero-pads up to the next 256-byte slot
      // only when another argument follows. Complete the final slot too,
      // so short inline values can use the same uniform layout every draw.
      const full = data.length & ~255;
      if (full) this.queue.writeBuffer(this.arena, 0, data, 0, full);
      if (full < data.length) {
        this.arenaTail.set(data.subarray(full));
        this.arenaTail.fill(0, data.length - full);
        this.queue.writeBuffer(this.arena, full, this.arenaTail);
      }
    },

    // MARK: Render passes

    20(r, frame) {
      this.endPass(frame);
      const colorCount = r.int();
      const colorAttachments = [];
      const formats = [];
      let sampleCount = 1;
      for (let i = 0; i < colorCount; i++) {
        const id = r.int(), level = r.int(), slice = r.int(), depthPlane = r.int(), load = r.int(), store = r.int();
        const clearValue = { r: r.float(), g: r.float(), b: r.float(), a: r.float() };
        const resolve = r.int(), resolveLevel = r.int(), resolveSlice = r.int();
        const object = this.objects.get(id);
        if (id < 0 || !object) { colorAttachments.push(null); formats.push(null); continue; }
        sampleCount = object.texture.sampleCount || 1;
        const attachment = {
          view: this.textureView(id, level, slice), loadOp: load === 1 ? "load" : "clear", clearValue,
          storeOp: store === 1 || store === 3 || store === 4 ? "store" : "discard",
        };
        if (object.type === 7) attachment.depthSlice = depthPlane;
        if (resolve >= 0 && (store === 2 || store === 3)) attachment.resolveTarget = this.textureView(resolve, resolveLevel, resolveSlice);
        colorAttachments.push(attachment);
        formats.push(object.texture.format);
      }
      const depthID = r.int(), depthLevel = r.int(), depthSlice = r.int(), depthLoad = r.int(), depthStore = r.int(), clearDepth = r.float();
      const stencilID = r.int(), stencilLevel = r.int(), stencilSlice = r.int(), stencilLoad = r.int(), stencilStore = r.int(), clearStencil = r.uint();
      const width = r.int(), height = r.int();
      let depthStencilAttachment;
      let depthFormat = null;
      const depthObject = this.objects.get(depthID >= 0 ? depthID : stencilID);
      if (depthObject) {
        const format = depthObject.texture.format;
        depthFormat = format;
        sampleCount = depthObject.texture.sampleCount || sampleCount;
        depthStencilAttachment = { view: this.textureView(depthID >= 0 ? depthID : stencilID, depthID >= 0 ? depthLevel : stencilLevel, depthID >= 0 ? depthSlice : stencilSlice) };
        if (format.startsWith("depth")) {
          Object.assign(depthStencilAttachment, {
            depthLoadOp: depthLoad === 1 ? "load" : "clear", depthStoreOp: depthStore === 1 || depthStore === 3 ? "store" : "discard",
            depthClearValue: clearDepth,
          });
        }
        if (format.includes("stencil")) {
          Object.assign(depthStencilAttachment, {
            stencilLoadOp: stencilLoad === 1 ? "load" : "clear", stencilStoreOp: stencilStore === 1 ? "store" : "discard",
            stencilClearValue: clearStencil,
          });
        }
      }
      frame.pass = this.ensureEncoder(frame).beginRenderPass({ colorAttachments, depthStencilAttachment });
      frame.kind = "render";
      frame.state = {
        width, height, pipeline: null, variant: null, buffers: [new Map(), new Map()], textures: [new Map(), new Map()],
        samplers: [new Map(), new Map()], cull: 0, winding: 0, depthStencil: null, depthBias: null, formats, depthFormat, sampleCount,
      };
    },
    // endEncoding
    21(r, frame) { this.endPass(frame); },
    // setRenderPipeline
    22(r, frame) { frame.state.pipeline = this.objects.get(r.int()); },
    // setBuffer: stage, index, id, offset
    23(r, frame) {
      const stage = r.int(), index = r.int(), id = r.int(), offset = r.int();
      frame.state.buffers[stage === 2 ? 0 : stage].set(index, { id, offset });
    },
    // setTexture
    24(r, frame) {
      const stage = r.int(), index = r.int(), id = r.int();
      frame.state.textures[stage === 2 ? 0 : stage].set(index, id);
    },
    // setSampler
    25(r, frame) {
      const stage = r.int(), index = r.int(), id = r.int();
      frame.state.samplers[stage === 2 ? 0 : stage].set(index, id);
    },
    // setViewport
    26(r, frame) {
      const x = r.float(), y = r.float(), w = r.float(), h = r.float(), near = r.float(), far = r.float();
      frame.pass.setViewport(x, y, Math.max(w, 0), Math.max(h, 0), Math.min(Math.max(near, 0), 1), Math.min(Math.max(far, 0), 1));
    },
    // setScissor
    27(r, frame) {
      const { width, height } = frame.state;
      const x = Math.min(Math.max(r.int(), 0), width), y = Math.min(Math.max(r.int(), 0), height);
      const w = Math.min(Math.max(r.int(), 0), width - x), h = Math.min(Math.max(r.int(), 0), height - y);
      frame.pass.setScissorRect(x, y, w, h);
    },
    28(r, frame) { frame.state.cull = r.int(); },
    29(r, frame) { frame.state.winding = r.int(); },
    // setDepthStencil
    30(r, frame) {
      const depthCompare = r.int(), depthWrite = r.int();
      const face = () => ({ compare: r.int(), fail: r.int(), depthFail: r.int(), pass: r.int(), readMask: r.uint(), writeMask: r.uint() });
      const front = face(), back = face();
      frame.state.depthStencil = { depthCompare, depthWrite, front, back };
    },
    31(r, frame) { frame.pass.setBlendConstant({ r: r.float(), g: r.float(), b: r.float(), a: r.float() }); },
    32(r, frame) {
      const front = r.uint();
      r.uint();
      frame.pass.setStencilReference(front);
    },
    // draw: primitive, start, count, instances, base instance
    33(r, frame) {
      const primitive = r.int(), start = r.int(), count = r.int(), instances = r.int(), baseInstance = r.int();
      if (this.prepareDraw(frame, primitive, null)) frame.pass.draw(count, instances, start, baseInstance);
    },
    // drawIndexed
    34(r, frame) {
      const primitive = r.int(), count = r.int(), indexType = r.int(), indexBuffer = r.int(), indexOffset = r.int();
      const instances = r.int(), baseVertex = r.int(), baseInstance = r.int();
      const format = indexType === 0 ? "uint16" : "uint32";
      if (!this.prepareDraw(frame, primitive, format)) return;
      const buffer = this.buffer(indexBuffer);
      if (!buffer) return;
      frame.pass.setIndexBuffer(buffer, format, indexOffset);
      frame.pass.drawIndexed(count, instances, 0, baseVertex, baseInstance);
    },
    35(r, frame) { frame.state.depthBias = { bias: r.float(), slope: r.float(), clamp: r.float() }; },
    36(r) {
      if (r.int() === 1) this.warn("triangle fill mode .lines is not supported on WebGPU");
    },

    // MARK: Compute passes

    40(r, frame) {
      this.endPass(frame);
      frame.pass = this.ensureEncoder(frame).beginComputePass();
      frame.kind = "compute";
      frame.state = { pipeline: null, buffers: [new Map()], textures: [new Map()], samplers: [new Map()] };
    },
    41(r, frame) { frame.state.pipeline = this.objects.get(r.int()); },
    // dispatch: groups, threads per group, grid
    42(r, frame) {
      const gx = r.int(), gy = r.int(), gz = r.int(), tx = r.int(), ty = r.int(), tz = r.int();
      const grid = [r.int(), r.int(), r.int()];
      const pipeline = this.selectedPipeline(frame.state);
      if (!pipeline) return;
      const key = `${tx},${ty},${tz}`;
      let variant = cachedVariant(pipeline.variants, key);
      if (!variant) {
        const constants = {};
        if (pipeline.shader.reflection.workgroupOverrides) Object.assign(constants, { _isomer_wg_x: tx, _isomer_wg_y: ty, _isomer_wg_z: tz });
        variant = this.device.createComputePipeline({
          layout: pipeline.layout, compute: { module: pipeline.shader.module, entryPoint: pipeline.shader.reflection.entry, constants },
        });
        cacheVariant(pipeline.variants, key, variant, PIPELINE_VARIANT_LIMIT);
      }
      frame.pass.setPipeline(variant);
      const group0 = this.bindGroup(frame, pipeline.layouts[0], pipeline.bindings[0], 0);
      if (group0 === false) return;
      frame.pass.setBindGroup(0, group0);
      if (pipeline.bindings[1].length) {
        const offset = this.writeGrid(frame, grid);
        frame.pass.setBindGroup(1, this.device.createBindGroup({
          layout: pipeline.layouts[1], entries: [{ binding: 0, resource: { buffer: this.gridArena, offset, size: 16 } }],
        }));
      } else {
        frame.pass.setBindGroup(1, this.device.createBindGroup({ layout: pipeline.layouts[1], entries: [] }));
      }
      frame.pass.dispatchWorkgroups(gx, gy, gz);
    },

    // MARK: Blit passes

    50(r, frame) { this.endPass(frame); this.ensureEncoder(frame); frame.kind = "blit"; },
    // copyBufferToBuffer
    51(r, frame) {
      const source = this.buffer(r.int()), sourceOffset = r.int(), destination = this.buffer(r.int());
      const destinationOffset = r.int(), size = r.int();
      if (source && destination) frame.encoder.copyBufferToBuffer(source, sourceOffset, destination, destinationOffset, (size + 3) & ~3);
    },
    // copyBufferToTexture
    52(r, frame) {
      const buffer = this.buffer(r.int()), offset = r.int(), bytesPerRow = r.int(), bytesPerImage = r.int();
      const width = r.int(), height = r.int(), depth = r.int();
      const texture = this.objects.get(r.int()), slice = r.int(), level = r.int(), x = r.int(), y = r.int(), z = r.int();
      if (!buffer || !texture) return;
      const rowsPerImage = Math.max(1, Math.floor(bytesPerImage / Math.max(bytesPerRow, 1)));
      const destination = (row) => ({ texture: texture.texture, mipLevel: level, origin: { x, y: y + row, z: texture.type === 7 ? z : slice } });
      if (bytesPerRow % 256 === 0 || height === 1) {
        frame.encoder.copyBufferToTexture({ buffer, offset, bytesPerRow, rowsPerImage }, destination(0), { width, height, depthOrArrayLayers: depth });
      } else {
        for (let row = 0; row < height; row++) {
          frame.encoder.copyBufferToTexture({ buffer, offset: offset + row * bytesPerRow }, destination(row), { width, height: 1, depthOrArrayLayers: 1 });
        }
      }
    },
    // copyTextureToBuffer
    53(r, frame) {
      const texture = this.objects.get(r.int()), slice = r.int(), level = r.int(), x = r.int(), y = r.int(), z = r.int();
      const width = r.int(), height = r.int(), depth = r.int();
      const buffer = this.buffer(r.int()), offset = r.int(), bytesPerRow = r.int(), bytesPerImage = r.int();
      if (!buffer || !texture) return;
      const rowsPerImage = Math.max(1, Math.floor(bytesPerImage / Math.max(bytesPerRow, 1)));
      const source = (row) => ({ texture: texture.texture, mipLevel: level, origin: { x, y: y + row, z: texture.type === 7 ? z : slice } });
      if (bytesPerRow % 256 === 0 || height === 1) {
        frame.encoder.copyTextureToBuffer(source(0), { buffer, offset, bytesPerRow, rowsPerImage }, { width, height, depthOrArrayLayers: depth });
      } else {
        for (let row = 0; row < height; row++) {
          frame.encoder.copyTextureToBuffer(source(row), { buffer, offset: offset + row * bytesPerRow }, { width, height: 1, depthOrArrayLayers: 1 });
        }
      }
    },
    // copyTextureToTexture
    54(r, frame) {
      const source = this.objects.get(r.int()), sourceSlice = r.int(), sourceLevel = r.int();
      const sx = r.int(), sy = r.int(), sz = r.int(), width = r.int(), height = r.int(), depth = r.int();
      const destination = this.objects.get(r.int()), destinationSlice = r.int(), destinationLevel = r.int();
      const dx = r.int(), dy = r.int(), dz = r.int();
      if (!source || !destination) return;
      frame.encoder.copyTextureToTexture(
        { texture: source.texture, mipLevel: sourceLevel, origin: { x: sx, y: sy, z: source.type === 7 ? sz : sourceSlice } },
        { texture: destination.texture, mipLevel: destinationLevel, origin: { x: dx, y: dy, z: destination.type === 7 ? dz : destinationSlice } },
        { width, height, depthOrArrayLayers: depth },
      );
    },
    // fillBuffer
    55(r, frame) {
      const buffer = this.buffer(r.int()), offset = r.int(), length = r.int(), value = r.int();
      if (!buffer) return;
      if (value === 0 && offset % 4 === 0 && length % 4 === 0) {
        frame.encoder.clearBuffer(buffer, offset, length);
        return;
      }
      const size = (length + 3) & ~3;
      const fill = this.device.createBuffer({ size, usage: GPUBufferUsage.COPY_SRC, mappedAtCreation: true });
      new Uint8Array(fill.getMappedRange()).fill(value);
      fill.unmap();
      frame.encoder.copyBufferToBuffer(fill, 0, buffer, offset & ~3, size);
    },
    // generateMipmaps
    56(r, frame) {
      const texture = this.objects.get(r.int());
      if (texture) this.generateMipmaps(frame.encoder, texture);
    },

    // MARK: Readback

    60(r, frame) { frame.reads.push({ kind: 1, id: r.int() }); },
    61(r, frame) { frame.reads.push({ kind: 2, id: r.int(), slice: r.int(), level: r.int() }); },

    // MARK: Surfaces

    // acquireDrawable: surface, id, pixel format
    70(r) {
      const surfaceID = r.int(), id = r.int(), format = r.int();
      const surface = this.surfaces.get(surfaceID);
      if (!surface) return;
      if (!surface.taken) {
        // Acquired after its frame's task: the canvas's current texture is
        // the next frame's by now, or another surface's, so this one is
        // refused.
        this.objects.set(id, this.staleDrawable(format, surface.canvas.width, surface.canvas.height));
        return;
      }
      const gpuFormat = PIXEL_FORMATS[format] || "bgra8unorm";
      const current = configurations.get(surface.context);
      if (current?.device !== this.device || current.format !== gpuFormat) {
        // The canvas's texture goes with its old configuration.
        for (const entry of this.surfacesOn(surface.context)) this.retireDrawables(entry);
        surface.context.configure({ device: this.device, format: gpuFormat, alphaMode: this.alphaMode, usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC | GPUTextureUsage.COPY_DST });
        configurations.set(surface.context, { device: this.device, format: gpuFormat });
      }
      // The frame's drawable; refused once the frame's task is over (see
      // takeDrawable), even when this op ran in the frame.
      const texture = surface.context.getCurrentTexture();
      const object = { kind: "texture", texture, type: 2, format, drawable: true, surface, width: texture.width, height: texture.height };
      this.objects.set(id, object);
      surface.drawables.push([id, object]);
    },
    // Present when the task ends. Count successful streams and supply
    // the requested probe pixel only after the command passes validation.
    71(r, frame) {
      const surfaceID = r.int(), id = r.int();
      const surface = this.surfaces.get(surfaceID);
      if (!surface) return;
      frame.presents.push(surfaceID);
      const object = this.objects.get(id);
      const probe = surface.probes.shift();
      if (probe && object?.texture) {
        probe.object = object;
        frame.probes.push(probe);
      } else if (probe) probe.resolve(null);
    },
  };

  // MARK: Pipelines and bindings

  compileShader(code, reflection) {
    const module = this.device.createShaderModule({ code });
    module.getCompilationInfo?.().then((info) => {
      if (this.closed) return;
      for (const m of info.messages) if (m.type === "error") this.warn(`${reflection.entry}: ${m.lineNum}:${m.linePos} ${m.message}`);
    }, (error) => { if (!this.closed) this.warn(failureMessage(error)); });
    return { kind: "shader", module, reflection };
  }

  // One WGSL module per stage. Only the translator can certify that the
  // uniform layout matches Metal. Verify its exact declaration before
  // changing either the WGSL or the corresponding reflected binding.
  shader(code, reflection) {
    const limits = this.device.limits;
    const maxSize = limits?.maxUniformBufferBindingSize ?? 0;
    let slots = limits?.maxUniformBuffersPerShaderStage ?? 0;
    const candidates = [];
    for (const [index, b] of reflection.bindings.entries()) {
      if (b.kind === "uniform" || b.kind === "grid") slots--;
      if (b.kind !== "read-only-storage" || !Number.isSafeInteger(b.uniformSize) || b.uniformSize <= 0 ||
          b.uniformSize % 4 || b.uniformSize > maxSize) continue;
      const declaration = `@group(${b.group}) @binding(${b.binding}) var<storage, read> ${b.name}:`;
      const start = code.indexOf(declaration);
      if (start < 0 || (start && code[start - 1] !== "\n")) continue;
      candidates.push({ index, binding: b, declaration });
    }
    if (!(this.uniformAlignment > 0 && slots > 0 && candidates.length)) return this.compileShader(code, reflection);
    return { kind: "shader", code, reflection, candidates, slots, variants: new Map() };
  }

  uniformKey(shader, buffers) {
    if (!shader?.candidates) return "";
    // One bit per candidate in reflection order. Only a change in binding
    // types needs another module, regardless of buffer IDs and offsets.
    let key = "", slots = shader.slots;
    for (const { binding: b } of shader.candidates) {
      const bound = buffers.get(b.index);
      if (bound && bound.offset >= 0 && bound.offset % this.uniformAlignment === 0 &&
          bound.offset + b.uniformSize <= (bound.id === ARENA ? this.arenaLength : this.objects.get(bound.id)?.length)) {
        key += "1";
        if (--slots === 0) break;
      } else key += "0";
    }
    return key;
  }

  selectedShader(shader, key) {
    if (!key) return shader;
    const cached = cachedVariant(shader.variants, key);
    if (cached) return cached;
    let code = shader.code;
    const bindings = shader.reflection.bindings.slice();
    for (let i = 0; i < key.length; i++) {
      if (key[i] !== "1") continue;
      const { index, binding, declaration } = shader.candidates[i];
      code = code.replace(declaration, declaration.replace("var<storage, read>", "var<uniform>"));
      bindings[index] = { ...binding, kind: "uniform" };
    }
    const variant = this.compileShader(code, { ...shader.reflection, bindings });
    return cacheVariant(shader.variants, key, variant, 8);
  }

  pipeline(p) {
    const { vertex, fragment, shader } = p;
    if (vertex?.candidates || fragment?.candidates || shader?.candidates) return { ...p, selections: new Map() };
    const bindings = [
      (shader ?? vertex).reflection.bindings.filter((b) => b.group === 0),
      (shader ?? fragment)?.reflection.bindings.filter((b) => b.group === 1) ?? [],
    ];
    const layouts = [
      this.bindGroupLayout(bindings[0], shader ? GPUShaderStage.COMPUTE : GPUShaderStage.VERTEX),
      this.bindGroupLayout(bindings[1], shader ? GPUShaderStage.COMPUTE : GPUShaderStage.FRAGMENT),
    ];
    const layout = this.device.createPipelineLayout({ bindGroupLayouts: layouts });
    return { ...p, bindings, layouts, layout, variants: new Map() };
  }

  selectedPipeline({ pipeline, buffers }) {
    if (!pipeline?.selections) return pipeline;
    const { kind, descriptor, vertex, fragment, shader } = pipeline;
    const first = this.uniformKey(shader ?? vertex, buffers[0]);
    const second = this.uniformKey(fragment, buffers[1]);
    const key = `${first}/${second}`;
    const cached = cachedVariant(pipeline.selections, key);
    if (cached) return cached;
    // Each selection owns its layouts and its render-state/workgroup cache.
    const selected = shader
      ? this.pipeline({ kind, shader: this.selectedShader(shader, first) })
      : this.pipeline({ kind, descriptor, vertex: this.selectedShader(vertex, first), fragment: this.selectedShader(fragment, second) });
    return cacheVariant(pipeline.selections, key, selected, 8);
  }

  bindGroupLayout(bindings, visibility) {
    const entries = bindings.map((b) => {
      const entry = { binding: b.binding, visibility };
      switch (b.kind) {
        case "read-only-storage": entry.buffer = { type: visibility === GPUShaderStage.VERTEX || b.kind === "read-only-storage" ? "read-only-storage" : "storage" }; break;
        case "storage": entry.buffer = { type: "storage" }; break;
        case "uniform": case "grid":
          entry.buffer = { type: "uniform" };
          if (b.uniformSize) entry.buffer.minBindingSize = b.uniformSize;
          break;
        case "texture":
          entry.texture = {
            sampleType: b.sampleType === "depth" ? "depth" : b.sampleType === "float" ? "float" : b.sampleType,
            viewDimension: VIEW_DIMENSIONS[b.dimension] || "2d", multisampled: b.dimension === "texture2dMS" || b.dimension === "depth2dMS",
          };
          break;
        case "storage-texture":
          entry.storageTexture = { access: b.access, format: b.format, viewDimension: VIEW_DIMENSIONS[b.dimension] || "2d" };
          break;
        case "sampler": entry.sampler = { type: "filtering" }; break;
        case "comparison-sampler": entry.sampler = { type: "comparison" }; break;
        case "inline-sampler": entry.sampler = { type: b.sampler.compare ? "comparison" : "filtering" }; break;
      }
      return entry;
    });
    return this.device.createBindGroupLayout({ entries });
  }

  renderVariant(frame, pipeline, primitive, stripIndexFormat) {
    const state = frame.state;
    const d = pipeline.descriptor;
    const key = JSON.stringify([primitive, stripIndexFormat, state.cull, state.winding, state.depthStencil, state.depthBias]);
    let variant = cachedVariant(pipeline.variants, key);
    if (variant) return variant;
    const buffers = d.vertexBuffers.map((layout) => ({
      arrayStride: layout.stride, stepMode: layout.step === 2 ? "instance" : "vertex",
      attributes: layout.attributes.map((a) => ({ shaderLocation: a.location, format: VERTEX_FORMATS[a.format], offset: a.offset })),
    }));
    const targets = d.colors.map((c) => {
      if (!c.format || !PIXEL_FORMATS[c.format]) return null;
      const target = { format: PIXEL_FORMATS[c.format], writeMask: ((c.writeMask & 8) >> 3) | ((c.writeMask & 4) >> 1) | ((c.writeMask & 2) << 1) | ((c.writeMask & 1) << 3) };
      if (c.blend) {
        target.blend = {
          color: { srcFactor: BLEND_FACTORS[c.srcRGB], dstFactor: BLEND_FACTORS[c.dstRGB], operation: BLEND_OPERATIONS[c.opRGB] },
          alpha: { srcFactor: BLEND_FACTORS[c.srcAlpha], dstFactor: BLEND_FACTORS[c.dstAlpha], operation: BLEND_OPERATIONS[c.opAlpha] },
        };
        for (const part of [target.blend.color, target.blend.alpha]) {
          if (part.operation === "min" || part.operation === "max") { part.srcFactor = "one"; part.dstFactor = "one"; }
        }
      }
      return target;
    });
    const descriptor = {
      layout: pipeline.layout,
      vertex: { module: pipeline.vertex.module, entryPoint: pipeline.vertex.reflection.entry, buffers },
      primitive: {
        topology: TOPOLOGIES[primitive],
        stripIndexFormat: primitive === 2 || primitive === 4 ? stripIndexFormat ?? undefined : undefined,
        frontFace: state.winding === 0 ? "cw" : "ccw", cullMode: CULL_MODES[state.cull],
      },
      multisample: { count: d.sampleCount || 1, alphaToCoverageEnabled: !!d.alphaToCoverage },
    };
    if (pipeline.fragment) {
      descriptor.fragment = { module: pipeline.fragment.module, entryPoint: pipeline.fragment.reflection.entry, targets };
    }
    const depthFormat = PIXEL_FORMATS[d.depthFormat] || PIXEL_FORMATS[d.stencilFormat];
    if (depthFormat) {
      const ds = state.depthStencil || {
        depthCompare: 7, depthWrite: 0,
        front: { compare: 7, fail: 0, depthFail: 0, pass: 0, readMask: 0xffffffff, writeMask: 0xffffffff },
        back: { compare: 7, fail: 0, depthFail: 0, pass: 0, readMask: 0xffffffff, writeMask: 0xffffffff },
      };
      const face = (f) => ({ compare: COMPARE[f.compare], failOp: STENCIL_OPERATIONS[f.fail], depthFailOp: STENCIL_OPERATIONS[f.depthFail], passOp: STENCIL_OPERATIONS[f.pass] });
      descriptor.depthStencil = {
        format: depthFormat,
        depthWriteEnabled: depthFormat.startsWith("depth") ? !!ds.depthWrite : undefined,
        depthCompare: depthFormat.startsWith("depth") ? COMPARE[ds.depthCompare] : undefined,
        stencilFront: face(ds.front), stencilBack: face(ds.back),
        stencilReadMask: ds.front.readMask, stencilWriteMask: ds.front.writeMask,
        depthBias: state.depthBias ? Math.round(state.depthBias.bias) : 0,
        depthBiasSlopeScale: state.depthBias?.slope ?? 0, depthBiasClamp: state.depthBias?.clamp ?? 0,
      };
    }
    variant = this.device.createRenderPipeline(descriptor);
    return cacheVariant(pipeline.variants, key, variant, PIPELINE_VARIANT_LIMIT);
  }

  prepareDraw(frame, primitive, stripIndexFormat) {
    const state = frame.state;
    const pipeline = this.selectedPipeline(state);
    if (!pipeline) return false;
    const variant = this.renderVariant(frame, pipeline, primitive, stripIndexFormat);
    if (state.variant !== variant) {
      frame.pass.setPipeline(variant);
      state.variant = variant;
    }
    const vertexGroup = this.bindGroup(frame, pipeline.layouts[0], pipeline.bindings[0], 0);
    if (vertexGroup === false) return false;
    frame.pass.setBindGroup(0, vertexGroup);
    const fragmentGroup = this.bindGroup(frame, pipeline.layouts[1], pipeline.bindings[1], 1);
    if (fragmentGroup === false) return false;
    frame.pass.setBindGroup(1, fragmentGroup);
    pipeline.descriptor.vertexBuffers.forEach((layout, slot) => {
      const bound = state.buffers[0].get(layout.index);
      const buffer = bound && this.buffer(bound.id);
      if (buffer) frame.pass.setVertexBuffer(slot, buffer, bound.offset);
      else this.warn(`no buffer at index ${layout.index} for vertex fetch`);
    });
    return true;
  }

  /** A bind group for a stage's bindings as bound now; false when one is missing. */
  bindGroup(frame, layout, bindings, stage) {
    const state = frame.state;
    const entries = [];
    const keyParts = [];
    for (const b of bindings) {
      let resource;
      switch (b.kind) {
        case "read-only-storage": case "storage": case "uniform": {
          const bound = state.buffers[stage].get(b.index);
          const buffer = bound && this.buffer(bound.id);
          if (!buffer) { this.warn(`${b.name}: no buffer at index ${b.index}`); return false; }
          const uniform = b.kind === "uniform";
          const alignment = uniform ? this.uniformAlignment ?? 256 : this.storageAlignment;
          if (bound.offset % alignment !== 0) { this.warn(`${b.name}: buffer offset ${bound.offset} is not a multiple of ${alignment} (WebGPU's alignment)`); return false; }
          const size = uniform && b.uniformSize ? b.uniformSize : (buffer.size - bound.offset) & ~3;
          resource = { buffer, offset: bound.offset, size };
          keyParts.push(`${bound.id}@${bound.offset}`);
          break;
        }
        case "texture": case "storage-texture": {
          const id = state.textures[stage].get(b.index);
          const object = this.objects.get(id);
          if (!object) { this.warn(`${b.name}: no texture at index ${b.index}`); return false; }
          resource = object.view || object.texture.createView();
          keyParts.push(`t${id}`);
          break;
        }
        case "sampler": case "comparison-sampler": {
          const id = state.samplers[stage].get(b.index);
          const object = this.objects.get(id);
          if (!object) { this.warn(`${b.name}: no sampler at index ${b.index}`); return false; }
          resource = object.sampler;
          keyParts.push(`s${id}`);
          break;
        }
        case "inline-sampler": {
          const key = JSON.stringify(b.sampler);
          let sampler = this.samplerCache.get(key);
          if (!sampler) {
            sampler = this.device.createSampler(b.sampler);
            this.samplerCache.set(key, sampler);
          }
          resource = sampler;
          break;
        }
        default: continue;
      }
      entries.push({ binding: b.binding, resource });
    }
    const key = keyParts.join(",");
    let cached = frame.bindGroups.get(layout);
    if (!cached) frame.bindGroups.set(layout, (cached = new Map()));
    let group = cached.get(key);
    if (!group) {
      group = this.device.createBindGroup({ layout, entries });
      cached.set(key, group);
    }
    return group;
  }

  writeGrid(frame, grid) {
    const offset = frame.gridOffset;
    frame.gridOffset += 256;
    if (!this.gridArena || this.gridArena.size < frame.gridOffset) {
      const size = Math.max(frame.gridOffset * 2, 16 << 10);
      const old = this.gridArena;
      this.gridArena = this.device.createBuffer({ size, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
      if (old && offset > 0) this.warn("grid arena grew mid-stream");
    }
    this.queue.writeBuffer(this.gridArena, offset, new Uint32Array([grid[0], grid[1], grid[2], 0]));
    return offset;
  }

  generateMipmaps(encoder, texture) {
    const format = texture.texture.format;
    let pipeline = this.mipmapPipelines.get(format);
    if (!pipeline) {
      const module = this.device.createShaderModule({ code: MIPMAP_SHADER });
      pipeline = this.device.createRenderPipeline({
        layout: "auto", vertex: { module, entryPoint: "vs" }, fragment: { module, entryPoint: "fs", targets: [{ format }] },
        primitive: { topology: "triangle-list" },
      });
      this.mipmapPipelines.set(format, pipeline);
    }
    this.mipmapSampler ??= this.device.createSampler({ minFilter: "linear", magFilter: "linear" });
    const layers = texture.type === 7 ? 1 : texture.texture.depthOrArrayLayers;
    for (let layer = 0; layer < layers; layer++) {
      for (let level = 1; level < texture.texture.mipLevelCount; level++) {
        const view = (l) => texture.texture.createView({ dimension: "2d", baseMipLevel: l, mipLevelCount: 1, baseArrayLayer: layer, arrayLayerCount: 1 });
        const pass = encoder.beginRenderPass({ colorAttachments: [{ view: view(level), loadOp: "clear", storeOp: "store" }] });
        pass.setPipeline(pipeline);
        pass.setBindGroup(0, this.device.createBindGroup({
          layout: pipeline.getBindGroupLayout(0),
          entries: [{ binding: 0, resource: view(level - 1) }, { binding: 1, resource: this.mipmapSampler }],
        }));
        pass.draw(3);
        pass.end();
      }
    }
  }

  // MARK: Readback

  encodeRead(encoder, read, task) {
    const allocate = (size) => {
      const buffer = this.device.createBuffer({ size, usage: GPUBufferUsage.MAP_READ | GPUBufferUsage.COPY_DST });
      task.buffers.push(buffer);
      return buffer;
    };
    if (read.kind === 1) {
      const buffer = this.buffer(read.id);
      if (!buffer) return null;
      const staging = allocate(buffer.size);
      encoder.copyBufferToBuffer(buffer, 0, staging, 0, buffer.size);
      return { ...read, buffer: staging, length: this.objects.get(read.id).length };
    }
    const object = this.objects.get(read.id);
    const bpp = object && BYTES_PER_PIXEL[object.format];
    if (!object || !bpp || object.format >= 250) return null;
    const width = Math.max(object.width >> read.level, 1), height = Math.max(object.height >> read.level, 1);
    const rowBytes = width * bpp, paddedRow = (rowBytes + 255) & ~255;
    const staging = allocate(paddedRow * height);
    encoder.copyTextureToBuffer(
      { texture: object.texture, mipLevel: read.level, origin: { x: 0, y: 0, z: read.slice } },
      { buffer: staging, bytesPerRow: paddedRow, rowsPerImage: height }, { width, height, depthOrArrayLayers: 1 },
    );
    return { ...read, buffer: staging, rowBytes, paddedRow, height };
  }

  readbackBytes(results) {
    const parts = [];
    let total = 0;
    for (const s of results) {
      const mapped = new Uint8Array(s.buffer.getMappedRange());
      let bytes;
      if (s.kind === 1) {
        bytes = mapped.slice(0, s.length);
      } else {
        bytes = new Uint8Array(s.rowBytes * s.height);
        for (let row = 0; row < s.height; row++) bytes.set(mapped.subarray(row * s.paddedRow, row * s.paddedRow + s.rowBytes), row * s.rowBytes);
      }
      s.buffer.unmap();
      const header = new Int32Array([s.kind, s.id, s.slice || 0, s.level || 0, bytes.length]);
      parts.push(new Uint8Array(header.buffer), bytes);
      total += 20 + ((bytes.length + 3) & ~3);
    }
    const out = new Uint8Array(total);
    let offset = 0;
    for (let i = 0; i < parts.length; i += 2) {
      out.set(parts[i], offset);
      offset += 20;
      out.set(parts[i + 1], offset);
      offset += (parts[i + 1].length + 3) & ~3;
    }
    return out;
  }
}
