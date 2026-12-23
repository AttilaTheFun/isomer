// `Map`'s "map" elements drawn by the page itself: OpenStreetMap's tiles as
// images, the overlays as SVG, all under one CSS transform. It needs no GPU
// and nothing from the app's module, so it draws the maps of a project run in
// the page (hot_host.js), and of an app in a browser without WebGPU (boot.js),
// where SwiftMap's engine can't. The arithmetic is swift_map's
// (TileMath, Projection, MapEngine), so both put the same place at the same
// point.

const TILES = "https://tile.openstreetmap.org/{z}/{x}/{y}.png";
const TILE = 256, MIN_ZOOM = 1, MAX_ZOOM = 19, MAX_TILT = 60, MAX_LATITUDE = 85.05112877980659;
/** How far from the middle tile the tiles go: a steep tilt sees the world. */
const SPREAD = 12;
/** Tiles kept once they are out of sight. */
const KEPT = 96;
const SVG = "http://www.w3.org/2000/svg";
const clamp = (value, low, high) => Math.min(Math.max(value, low), high);
const mod = (value, by) => ((value % by) + by) % by;

/** Latitude and longitude on the world's square, 0 to 1 each way. */
export function mercator(latitude, longitude) {
  const phi = clamp(latitude, -MAX_LATITUDE, MAX_LATITUDE) * Math.PI / 180;
  return { x: (longitude + 180) / 360, y: (1 - Math.log(Math.tan(phi) + 1 / Math.cos(phi)) / Math.PI) / 2 };
}

/** The camera's view of the map's plane (swift_map's Projection.swift).
 *  `css`: the plane's points to the screen's, null for no change.
 *  `project` and `unproject`: one point there, and back (from the centre). */
export function projection(width, height, bearing, tilt) {
  const halfWidth = Math.max(width / 2, 1), halfHeight = Math.max(height / 2, 1);
  const distance = Math.max(1.5 * height, 1);
  const sinTilt = Math.sin(tilt * Math.PI / 180), cosTilt = Math.cos(tilt * Math.PI / 180);
  const rho = -bearing * Math.PI / 180, cos = Math.cos(rho), sin = Math.sin(rho);
  // About the centre: turned, then the far edge receding (w grows with it).
  const project = (x, y) => {
    const dx = x - halfWidth, dy = y - halfHeight;
    const right = cos * dx - sin * dy, down = sin * dx + cos * dy;
    const w = 1 - (sinTilt * down) / distance;
    return { x: halfWidth + right / w, y: halfHeight + (cosTilt * down) / w, w };
  };
  const unproject = (screenX, screenY) => {
    const across = screenX - halfWidth, along = screenY - halfHeight;
    const down = along / (cosTilt + (along * sinTilt) / distance);
    const right = across * (1 - (sinTilt * down) / distance);
    return { x: cos * right + sin * down, y: -sin * right + cos * down };
  };
  let css = null;
  if (bearing || tilt) {
    // `project` as a matrix: the three rows for x, y and w.
    const wx = -(sinTilt * sin) / distance, wy = -(sinTilt * cos) / distance;
    const w0 = 1 - wx * halfWidth - wy * halfHeight;
    const row = (forX, forY, half) => {
      const a = forX + half * wx, b = forY + half * wy;
      return [a, b, half * w0 - forX * halfWidth - forY * halfHeight];
    };
    const [xx, xy, x0] = row(cos, -sin, halfWidth);
    const [yx, yy, y0] = row(cosTilt * sin, cosTilt * cos, halfHeight);
    css = `matrix3d(${[xx, yx, 0, wx, xy, yy, 0, wy, 0, 0, 1, 0, x0, y0, 0, w0].map((n) => +n.toFixed(12)).join(",")})`;
  }
  return { css, project, unproject };
}

/** The map's `value`: "latitude,longitude,zoom,bearing,tilt", held to what
 *  can be shown in `height` points (MapEngine.clamped). `x`, `y`: the centre
 *  on the world's square, which is `world` points a side. */
export function camera(value, height) {
  const [latitude = 0, longitude = 0, zoom = MIN_ZOOM, bearing = 0, tilt = 0] =
    String(value || "").split(",").map((part) => Number(part) || 0);
  const shown = { zoom: clamp(zoom, MIN_ZOOM, MAX_ZOOM), bearing: mod(bearing, 360), tilt: clamp(tilt, 0, MAX_TILT) };
  const world = TILE * 2 ** shown.zoom, half = height / 2 / world;
  const centre = mercator(latitude, longitude);
  return { ...shown, world, x: mod(centre.x, 1), y: world <= height ? 0.5 : clamp(centre.y, half, 1 - half) };
}

/** The tiles that cover the map: `x` runs on past the world's edge, where
 *  the world repeats (`column` is the tile's own). */
export function visibleTiles(view, width, height, plane) {
  const z = clamp(Math.round(view.zoom), 0, MAX_ZOOM), count = 2 ** z, span = view.world / count;
  const corners = [[0, 0], [width, 0], [0, height], [width, height]].map(([x, y]) => plane.unproject(x, y));
  const range = (axis, centre) => {
    const at = (offset) => Math.floor((centre * view.world + offset) / span);
    const middle = at(0), offsets = corners.map((corner) => corner[axis]);
    return [Math.max(at(Math.min(...offsets)), middle - SPREAD), Math.min(at(Math.max(...offsets)), middle + SPREAD)];
  };
  const [left, right] = range("x", view.x), [top, bottom] = range("y", view.y);
  const tiles = [];
  for (let y = Math.max(top, 0); y <= Math.min(bottom, count - 1); y++) {
    for (let x = left; x <= right; x++) tiles.push({ z, x, y, column: mod(x, count) });
  }
  return tiles;
}

// The overlays' specs (swift_map's MapOverlaySpec.swift).
const color = (parts) => {
  const [r, g, b, a] = parts.map(Number);
  return `rgba(${Math.round(r * 255)},${Math.round(g * 255)},${Math.round(b * 255)},${a})`;
};
const points = (text) => text.split(";").filter(Boolean).map((pair) => mercator(...pair.split(",").map(Number)));
const records = (spec, separator) => (spec || "").split(separator).filter(Boolean).map((record) => record.split("|"));

export function parseShapes(polygons, polylines) {
  return [
    ...records(polygons, "\n").filter((fields) => fields.length === 4).map(([, fill, stroke, path]) => {
      const outline = stroke ? stroke.split(",") : null;
      return {
        closed: true, points: points(path), fill: color(fill.split(",")),
        stroke: outline ? color(outline.slice(0, 4)) : "none", width: outline ? Number(outline[4]) : 0,
      };
    }),
    ...records(polylines, "\n").filter((fields) => fields.length === 4).map(([, stroke, width, path]) => ({
      closed: false, points: points(path), fill: "none", stroke: color(stroke.split(",")), width: Number(width),
    })),
  ].filter((shape) => shape.points.length > 1);
}

export function parseMarkers(annotations) {
  return records(annotations, ";").filter((fields) => fields.length >= 8).map((fields) => ({
    ...mercator(Number(fields[1]), Number(fields[2])), color: color(fields.slice(3, 7)), radius: Number(fields[7]),
  }));
}

/** One map in one element. */
class ImageMap {
  constructor(el, template) {
    this.el = el;
    this.template = template;
    this.tiles = new Map(); // "z/x/y" -> { img, z, x, y, state }, the last shown last
    const layer = (parent, css) => {
      const div = parent.appendChild(document.createElement("div"));
      div.style.cssText = "position:absolute;inset:0;" + css;
      return div;
    };
    const drawing = (parent) => {
      const svg = parent.appendChild(document.createElementNS(SVG, "svg"));
      svg.style.cssText = "position:absolute;left:0;top:0;width:100%;height:100%;overflow:visible";
      return svg;
    };
    // The gestures are the element's own.
    this.root = layer(el, "isolation:isolate;overflow:hidden;pointer-events:none;background:#f2efe9");
    this.root.setAttribute("aria-hidden", "true");
    this.plane = layer(this.root, "transform-origin:0 0");
    // Isolated: the tiles are stacked by zoom, all under the overlays.
    this.ground = layer(this.plane, "isolation:isolate");
    this.shapes = drawing(this.plane);
    this.marks = drawing(this.root);
    this.observer = new ResizeObserver(() => this.draw());
    this.observer.observe(el);
  }

  show(node) {
    this.node = node;
    this.draw();
  }

  close() {
    this.observer.disconnect();
    for (const tile of this.tiles.values()) this.forget(tile);
    this.root.remove();
  }

  /** Lets a tile go, its download with it. */
  forget(tile) {
    tile.img.onload = tile.img.onerror = null;
    if (tile.state === "pending") tile.img.src = "";
    tile.img.remove();
    this.tiles.delete(tile.key);
  }

  request({ z, x, y, column }) {
    const key = `${z}/${x}/${y}`, img = document.createElement("img");
    const tile = { key, z, x, y, img, state: "pending" };
    // Tiles are also asked for in pages that are cross-origin isolated.
    img.crossOrigin = "anonymous";
    img.decoding = "async";
    img.alt = "";
    img.style.cssText = `position:absolute;left:0;top:0;max-width:none;z-index:${z};transform-origin:0 0`;
    img.style.visibility = "hidden";
    img.onload = () => { tile.state = "ready"; img.style.visibility = "visible"; this.draw(); };
    img.onerror = () => { tile.state = "failed"; };
    img.src = this.template.replace("{z}", z).replace("{x}", column).replace("{y}", y);
    this.tiles.set(key, tile);
    return tile;
  }

  draw() {
    const width = this.el.clientWidth, height = this.el.clientHeight;
    if (!this.node || width < 2 || height < 2) return;
    const view = camera(this.node.v, height), plane = projection(width, height, view.bearing, view.tilt);
    const left = view.x * view.world - width / 2, top = view.y * view.world - height / 2;
    this.plane.style.transform = plane.css || "none";

    // The tiles in view, and under those still on their way the nearest
    // ones above them that are here.
    const shown = new Set();
    for (const at of this.template ? visibleTiles(view, width, height, plane) : []) {
      const tile = this.tiles.get(`${at.z}/${at.x}/${at.y}`) || this.request(at);
      shown.add(tile);
      for (let up = 1; tile.state !== "ready" && up <= Math.min(6, at.z); up++) {
        const above = this.tiles.get(`${at.z - up}/${at.x >> up}/${at.y >> up}`);
        if (above?.state === "ready") { shown.add(above); break; }
      }
    }
    const pixels = window.devicePixelRatio || 1;
    // Edges on whole pixels, so neighbours meet; turned or tilted there are
    // none, and they overlap a little.
    const edge = plane.css ? (n) => n : (n) => Math.round(n * pixels) / pixels;
    const overlap = plane.css ? 0.5 : 0;
    for (const tile of shown) {
      const span = view.world / 2 ** tile.z;
      const x = edge(tile.x * span - left), y = edge(tile.y * span - top);
      tile.img.style.width = edge((tile.x + 1) * span - left) - x + overlap + "px";
      tile.img.style.height = edge((tile.y + 1) * span - top) - y + overlap + "px";
      tile.img.style.transform = `translate(${x}px, ${y}px)`;
      if (tile.img.parentNode !== this.ground) this.ground.appendChild(tile.img);
      this.tiles.delete(tile.key); // now the last shown
      this.tiles.set(tile.key, tile);
    }
    let spare = this.tiles.size - shown.size - KEPT;
    for (const tile of [...this.tiles.values()]) {
      if (shown.has(tile)) continue;
      // One out of view before it came isn't waited for; one that failed is
      // asked for again when it is back in view.
      if (tile.state !== "ready" || spare-- > 0) this.forget(tile);
      else tile.img.remove();
    }
    this.drawOverlays(view, plane, left, top, width, height);
  }

  drawOverlays(view, plane, left, top, width, height) {
    const { annotations = "", polygons = "", polylines = "" } = this.node.params || {};
    const element = (parent, name, attributes) => {
      const child = parent.appendChild(document.createElementNS(SVG, name));
      for (const [key, value] of Object.entries(attributes)) child.setAttribute(key, value);
      return child;
    };
    const spec = JSON.stringify([annotations, polygons, polylines]);
    if (spec !== this.spec) {
      this.spec = spec;
      this.shapes.textContent = this.marks.textContent = "";
      this.paths = parseShapes(polygons, polylines).map((shape) => ({
        ...shape,
        path: element(this.shapes, "path", {
          fill: shape.fill, stroke: shape.stroke, "stroke-width": shape.width,
          "stroke-linejoin": "round", "stroke-linecap": "round",
        }),
      }));
      this.markers = parseMarkers(annotations).map((marker) => ({
        ...marker,
        circle: element(this.marks, "circle", {
          r: marker.radius + 0.75, fill: marker.color, stroke: "#fff", "stroke-width": 1.5,
        }),
      }));
    }
    // The nearer way around the world, as the engine draws them.
    const across = (x) => {
      const flat = x * view.world - left;
      return flat - Math.round((flat - width / 2) / view.world) * view.world;
    };
    for (const shape of this.paths) {
      const shift = across(shape.points[0].x) - shape.points[0].x * view.world;
      const line = shape.points.map((point) =>
        `${(point.x * view.world + shift).toFixed(2)} ${(point.y * view.world - top).toFixed(2)}`);
      shape.path.setAttribute("d", `M${line.join("L")}${shape.closed ? "Z" : ""}`);
    }
    // Markers stay upright and their own size, whatever the tilt.
    for (const marker of this.markers) {
      const at = plane.project(across(marker.x), marker.y * view.world - top);
      marker.circle.setAttribute("cx", at.x.toFixed(2));
      marker.circle.setAttribute("cy", at.y.toFixed(2));
      marker.circle.style.display = at.w > 0 ? "" : "none";
    }
  }
}

/** What the DOM renderer hands its "map" elements to (`mapSurface`): any
 *  number of maps. `tiles`: another source, a template of the same form, or
 *  "none", as the ISO_MAP_TILES a native app is launched with. */
export function createMapSurface({ tiles } = {}) {
  const template = tiles === "none" ? "" : tiles || TILES;
  const maps = new Map(); // the node's event id -> { map, closing }
  const close = (id) => {
    maps.get(id)?.map.close();
    maps.delete(id);
  };
  return {
    attach(el, node) {
      const id = node.edit || "map";
      let entry = maps.get(id);
      if (!el) {
        // A render takes the element away and gives it back at once: only
        // one that stays away has gone.
        if (entry) entry.closing = setTimeout(() => close(id), 0);
        return;
      }
      if (entry && entry.map.el !== el) {
        clearTimeout(entry.closing);
        close(id);
        entry = undefined;
      }
      if (entry) clearTimeout(entry.closing);
      else maps.set(id, entry = { map: new ImageMap(el, template) });
      entry.map.show(node);
    },
    close() { for (const id of [...maps.keys()]) close(id); },
  };
}
