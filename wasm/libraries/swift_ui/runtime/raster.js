// The services half of the web MetalRenderer: text
// measurement and CPU rasterization (text runs, gradients, shadows,
// images) via 2D canvas. NO GPU code here — Swift draws the returned RGBA
// through Metal; this only produces pixels and metrics.

import { fontFamilyCSS } from "./render_style.js";

const FONT_STACK =
  '-apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue", sans-serif';
const LINE_HEIGHT = 1.3;

function fontString(size, weight, family, design) {
  const stack = family || design
    ? fontFamilyCSS({ family, design, mono: design === "monospaced" ? "1" : undefined })
    : FONT_STACK;
  return `${weight} ${size}px ${stack}`;
}

/// Splits text into lines: explicit newlines plus greedy word wrap.
function layoutLines(ctx2d, text, size, weight, wrapWidth, family, design) {
  ctx2d.font = fontString(size, weight, family, design);
  const lines = [];
  for (const paragraph of text.split("\n")) {
    if (wrapWidth == null || ctx2d.measureText(paragraph).width <= wrapWidth) {
      lines.push(paragraph);
      continue;
    }
    let current = "";
    for (const word of paragraph.split(" ")) {
      const candidate = current.length > 0 ? current + " " + word : word;
      if (ctx2d.measureText(candidate).width <= wrapWidth || current.length === 0) {
        current = candidate;
      } else {
        lines.push(current);
        current = word;
      }
    }
    lines.push(current);
  }
  let maxWidth = 0;
  for (const line of lines) {
    maxWidth = Math.max(maxWidth, ctx2d.measureText(line).width);
  }
  return { lines, width: maxWidth, height: lines.length * size * LINE_HEIGHT };
}

function cssColor(r, g, b, a) {
  return `rgba(${(r * 255) | 0},${(g * 255) | 0},${(b * 255) | 0},${a})`;
}

// Pictures handed over by `IsomerImages.register`: their `isomer-image://`
// source -> a Blob's object URL, which every image path draws by (the browser
// decodes it off the main thread). The page's guests (hot_host.js) have
// theirs here too: `owner` is the guest, none for the page's own, and
// `picture` what was decoded before anything draws it, with the image caches
// that took it (createRasterHost's).
const registeredImages = new Map();

function setImage(source, bytes, owner) {
  const old = registeredImages.get(source);
  if (old) {
    registeredImages.delete(source);
    URL.revokeObjectURL(old.url);
    for (const images of old.caches) images.delete(source);
    old.picture?.close?.();
  }
  if (!bytes?.length) return null;
  // The Blob copies the bytes (they are a view of the wasm memory).
  const image = { url: URL.createObjectURL(new Blob([bytes])), owner, picture: null, caches: new Set() };
  registeredImages.set(source, image);
  return image;
}

/** The page's own picture: in the place of a guest's that took its name. */
export function registerImageBytes(source, bytes) {
  setImage(source, bytes, null);
}

/** Registers a guest's picture and decodes it, so that the first frame that
 *  shows it draws it: `bitmap` for the renderers that draw on a canvas, else
 *  for an `<img>`. Bytes the browser can't decode are left to whoever draws
 *  them. A guest may be anybody's: it can name only a registered picture's
 *  source, and none the page or another guest holds (false). */
export function decodeImage(source, bytes, bitmap, owner) {
  const held = registeredImages.get(source);
  if (!source?.startsWith("isomer-image://") || (held && held.owner !== owner)) return false;
  const image = setImage(source, bytes, owner);
  return image ? decoded(source, image, bytes, bitmap) : false;
}

async function decoded(source, image, bytes, bitmap) {
  try {
    if (bitmap) {
      const picture = await createImageBitmap(new Blob([bytes]));
      if (registeredImages.get(source) === image) image.picture = picture;
      else picture.close();
    } else {
      // Held, so that the browser keeps it decoded.
      image.picture = new Image();
      image.picture.src = image.url;
      await image.picture.decode();
    }
  } catch { /* drawn as any other source, or not at all */ }
}

/** Forgets a guest's picture that no frame shows any more. */
export function releaseImage(source, owner) {
  if (registeredImages.get(source)?.owner === owner) setImage(source, null, owner);
}

export function resolveImageSource(src) {
  return registeredImages.get(src)?.url ?? src;
}

export function createRasterHost({ scale = 1, invalidate = () => {} } = {}) {
  const measureCtx = new OffscreenCanvas(1, 1).getContext("2d");
  const images = new Map(); // src -> {state, width, height, bitmap}

  function imageEntry(src, isRemote) {
    let entry = images.get(src);
    if (!entry) {
      entry = { state: 0, width: 0, height: 0, bitmap: null };
      images.set(src, entry);
      const image = registeredImages.get(src);
      if (image?.owner) image.caches.add(images);
      if (image?.picture?.close) {
        const bitmap = image.picture;
        return Object.assign(entry, { state: 1, width: bitmap.width, height: bitmap.height, bitmap });
      }
      loadImage(src, isRemote, entry);
    }
    return entry;
  }

  async function loadImage(src, isRemote, entry) {
    const candidates = isRemote
      ? [resolveImageSource(src)]
      : [`assets/${src}`, `assets/${src}.png`, `assets/${src}.jpg`];
    for (const candidate of candidates) {
      try {
        const response = await fetch(candidate, { mode: isRemote ? "cors" : "same-origin" });
        if (!response.ok) continue;
        const bitmap = await createImageBitmap(await response.blob());
        entry.state = 1;
        entry.width = bitmap.width;
        entry.height = bitmap.height;
        entry.bitmap = bitmap;
        invalidate();
        return;
      } catch {
        // try the next candidate
      }
    }
    entry.state = 2;
    invalidate();
  }

  /// Render `draw` into an offscreen canvas at the display scale and pack
  /// the result as [w u32 LE][h u32 LE][RGBA8...].
  function packCanvas(cssWidth, cssHeight, draw, roundWidth = Math.round) {
    const width = Math.max(1, roundWidth(cssWidth * scale));
    const height = Math.max(1, Math.round(cssHeight * scale));
    const surface = new OffscreenCanvas(width, height);
    const ctx = surface.getContext("2d");
    ctx.scale(scale, scale);
    draw(ctx, cssWidth, cssHeight);
    const data = ctx.getImageData(0, 0, width, height).data;
    const out = new Uint8Array(8 + data.length);
    new DataView(out.buffer).setUint32(0, width, true);
    new DataView(out.buffer).setUint32(4, height, true);
    // Premultiply (getImageData is straight alpha; the textured pipeline
    // blends premultiplied).
    for (let i = 0; i < data.length; i += 4) {
      const a = data[i + 3] / 255;
      out[8 + i] = data[i] * a;
      out[8 + i + 1] = data[i + 1] * a;
      out[8 + i + 2] = data[i + 2] * a;
      out[8 + i + 3] = data[i + 3];
    }
    return out;
  }

  // The gradient over the whole canvas: an elliptical one (a radial one
  // with "ell", its radii fractions of the bounds) drawn as a circle in a
  // space squashed to the bounds' proportions.
  function fillGradient(ctx, spec, w, h) {
    const ell = spec.kind === "radial" && Array.isArray(spec.ell) ? spec.ell : null;
    if (!ell || w <= 0 || h <= 0) {
      applyGradient(ctx, spec, w, h);
      ctx.fillRect(0, 0, w, h);
      return;
    }
    const center = spec.c ?? [0.5, 0.5];
    const cx = center[0] * w, cy = center[1] * h, squash = h / w;
    ctx.save();
    ctx.translate(cx, cy);
    ctx.scale(1, squash);
    const gradient = ctx.createRadialGradient(0, 0, Math.max(ell[0] * w, 0), 0, 0, Math.max(ell[1] * w, 0.01));
    for (const stop of spec.stops ?? []) {
      const [r, g, b, a] = stop.c;
      gradient.addColorStop(Math.min(1, Math.max(0, stop.l ?? 0)), cssColor(r, g, b, a));
    }
    ctx.fillStyle = gradient;
    ctx.fillRect(-cx, -cy / squash, w, h / squash);
    ctx.restore();
  }

  function applyGradient(ctx, spec, w, h) {
    // The runtime's schema (shared/swift_ui_core/Paint.swift):
    // {kind: "solid"|"linear"|"radial"|"angular", stops: [{c: [r,g,b,a], l}],
    //  p0/p1 (linear) or c + er (radial/angular), unit coordinates}. A
    // solid one (a material's or glass's fill) has its color as its one
    // stop and no points: reading a point it hasn't threw here, and the
    // throw ended the guest (the bridge's rasterize can't fail).
    const stops = spec.stops ?? [];
    if (spec.kind === "solid") {
      const [r, g, b, a] = stops[0]?.c ?? [0, 0, 0, 0];
      ctx.fillStyle = cssColor(r, g, b, a);
      return;
    }
    const center = spec.c ?? [0.5, 0.5];
    let gradient;
    if (spec.kind === "radial") {
      const cx = center[0] * w;
      const cy = center[1] * h;
      // sr/er are radii in points (canvas space is points here).
      gradient = ctx.createRadialGradient(cx, cy, Math.max(spec.sr ?? 0, 0), cx, cy, Math.max(spec.er ?? 1, 0.01));
    } else if (spec.kind === "angular") {
      gradient = ctx.createConicGradient(spec.a0 ?? 0, center[0] * w, center[1] * h);
    } else {
      const p0 = spec.p0 ?? [0.5, 0], p1 = spec.p1 ?? [0.5, 1];
      gradient = ctx.createLinearGradient(p0[0] * w, p0[1] * h, p1[0] * w, p1[1] * h);
    }
    for (const stop of stops) {
      const [r, g, b, a] = stop.c;
      gradient.addColorStop(Math.min(1, Math.max(0, stop.l ?? 0)), cssColor(r, g, b, a));
    }
    ctx.fillStyle = gradient;
  }

  return {
    /// Pixels per point from here on; what was drawn before stays as it is.
    setScale(pixels) { scale = pixels; },
    // Canvas can measure a complete word but not reliably report interior
    // offsets. Use collapsed ranges on the same shaped word at the Swift
    // grapheme boundaries. Only words touched by a selection need a probe.
    caretPositions(text, size, weight, family, design, offsets) {
      if (!text || typeof document === "undefined" || !document.body) return [];
      const word = document.createElement("span");
      word.style.cssText = "all:initial;position:fixed;top:0;left:0;white-space:pre;visibility:hidden;pointer-events:none";
      const font = fontString(size, weight, family, design);
      word.style.font = font;
      word.textContent = text;
      document.body.appendChild(word);
      try {
        const bounds = word.getBoundingClientRect();
        if (!bounds.width) return [];
        measureCtx.font = font;
        const width = measureCtx.measureText(text).width;
        const scale = width / bounds.width;
        const range = document.createRange();
        const points = [];
        for (const offset of offsets) {
          range.setStart(word.firstChild, offset);
          range.collapse(true);
          const rect = range.getBoundingClientRect();
          if (!rect.height) return [];
          // WebKit rounds caret rectangles to CSS pixels. Pin outside
          // stops to the measured advance without imposing a direction.
          let x = (rect.left - bounds.left) * scale;
          if (offset === 0 || offset === text.length) {
            if (Math.abs(x - width) < 1 && x > width / 2) x = width;
            else if (Math.abs(x) < 1) x = 0;
          }
          points.push(x);
        }
        return points;
      } finally {
        word.remove();
      }
    },

    measureText(text, fontSize, weight, wrapWidth, family, design) {
      const layout = layoutLines(measureCtx, text, fontSize, weight, wrapWidth, family, design);
      return { width: layout.width, height: layout.height };
    },

    imageInfo(source, isRemote) {
      const entry = imageEntry(source, isRemote);
      return { state: entry.state, width: entry.width, height: entry.height };
    },

    /// The MetalRenderer's raster callback; spec kinds mirror
    /// shared/renderers/MetalRenderer.swift.
    rasterize(specJSON) {
      const spec = JSON.parse(specJSON);
      if (spec.kind === "text") {
        const wrap = spec.wrap > 0 ? spec.wrap : null;
        const layout = layoutLines(measureCtx, spec.text, spec.size, spec.weight, wrap, spec.family, spec.design);
        const width = Math.max(layout.width, 1);
        const height = Math.max(layout.height, 1);
        return packCanvas(width, height, (ctx) => {
          ctx.font = fontString(spec.size, spec.weight, spec.family, spec.design);
          ctx.textBaseline = "middle";
          ctx.fillStyle = cssColor(spec.r, spec.g, spec.b, spec.a);
          layout.lines.forEach((line, index) => {
            ctx.fillText(line, 0, (index + 0.5) * spec.size * LINE_HEIGHT);
          });
        }, Math.ceil); // Keep the last partial pixel of a shaped run.
      }
      if (spec.kind === "gradient") {
        const radius = Math.min(spec.radius ?? 0, spec.w / 2, spec.h / 2);
        return packCanvas(spec.w, spec.h, (ctx, w, h) => {
          ctx.beginPath();
          ctx.roundRect(0, 0, w, h, radius);
          ctx.clip();
          fillGradient(ctx, spec.gradient, w, h);
        });
      }
      if (spec.kind === "shadow") {
        const radius = Math.min(spec.corner ?? 0, spec.w / 2, spec.h / 2);
        const pad = spec.blur * 2;
        return packCanvas(spec.w + pad * 2, spec.h + pad * 2, (ctx) => {
          ctx.filter = `blur(${spec.blur}px)`;
          ctx.fillStyle = cssColor(spec.r, spec.g, spec.b, spec.a);
          ctx.beginPath();
          ctx.roundRect(pad, pad, spec.w, spec.h, radius);
          ctx.fill();
        });
      }
      if (spec.kind === "image") {
        const entry = imageEntry(spec.source, spec.remote);
        if (entry.state !== 1 || !entry.bitmap) return new Uint8Array(0);
        return packCanvas(entry.width, entry.height, (ctx) => {
          ctx.drawImage(entry.bitmap, 0, 0, entry.width, entry.height);
        });
      }
      return new Uint8Array(0);
    },
  };
}
