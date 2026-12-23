// The maps the page draws itself (map_surface.js): the same place at the same
// point as swift_map's engine (swift_map/swift_map/tests has these numbers
// too), the tiles it asks for, and what it keeps on the page as it moves.

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}
const near = (name, found, expected, within = 1e-6) =>
  check(name, found.every((n, i) => Math.abs(n - expected[i]) <= within) || found, true);

// A document: what the map asks of one.
class FakeNode {
  constructor(name) {
    Object.assign(this, { localName: name, childNodes: [], parentNode: null, attributes: {}, style: {}, src: "" });
  }
  set textContent(_) { for (const child of [...this.childNodes]) child.remove(); }
  appendChild(node) {
    node.remove();
    this.childNodes.push(node);
    node.parentNode = this;
    return node;
  }
  remove() {
    if (this.parentNode) this.parentNode.childNodes.splice(this.parentNode.childNodes.indexOf(this), 1);
    this.parentNode = null;
  }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  all(name) { return this.childNodes.flatMap((child) => [...(child.localName === name ? [child] : []), ...child.all(name)]); }
}
const images = [];
globalThis.document = {
  createElement(name) {
    const node = new FakeNode(name);
    if (name === "img") images.push(node);
    return node;
  },
  createElementNS: (_, name) => new FakeNode(name),
};
const observers = new Set();
globalThis.ResizeObserver = class {
  constructor(callback) { this.callback = callback; }
  observe() { observers.add(this); }
  disconnect() { observers.delete(this); }
};
globalThis.window = { devicePixelRatio: 2 };

const { camera, createMapSurface, mercator, parseMarkers, parseShapes, projection, visibleTiles } =
  await import("./map_surface.js");

const SF = "37.7749,-122.4194,11,0,0";
const element = (width = 512, height = 512) => Object.assign(new FakeNode("div"), { clientWidth: width, clientHeight: height });
const map = (v, params = {}) => ({ edit: "7", v, params });
const names = (list) => list.map((img) => img.src.replace("https://tile.openstreetmap.org/", "")).sort();
const settled = () => new Promise((resolve) => setTimeout(resolve, 5));

{
  const at = mercator(37.7749, -122.4194);
  check("a place's tile", [Math.floor(at.x * 2048), Math.floor(at.y * 2048)], [327, 791]);
  const level = projection(400, 800, 0, 0);
  check("a level map is not transformed", level.css, null);
  for (const [bearing, tilt] of [[0, 0], [30, 0], [0, 45], [200, 60]]) {
    const plane = projection(400, 800, bearing, tilt);
    const flat = plane.unproject(90, 130), back = plane.project(200 + flat.x, 400 + flat.y);
    near(`there and back at ${bearing} degrees, tilted ${tilt}`, [back.x, back.y], [90, 130]);
    if (!plane.css) continue;
    // The browser's reading of the matrix is `project`.
    const m = plane.css.slice(9, -1).split(",").map(Number), w = m[3] * 50 + m[7] * 60 + m[15], put = plane.project(50, 60);
    near("  and in CSS", [(m[0] * 50 + m[4] * 60 + m[12]) / w, (m[1] * 50 + m[5] * 60 + m[13]) / w], [put.x, put.y]);
  }
  const turned = projection(400, 800, 90, 0).project(200, 300);
  near("facing east, north is to the left", [turned.x, turned.y], [100, 400]);
  const tilted = projection(400, 800, 0, 45);
  check("tilted, the far edge recedes", tilted.project(200, 0).y > 0 && tilted.project(0, 0).x > 0, true);
  const world = camera("80,0,1,-90,75", 800);
  check("the camera is held to what can be shown", [world.y, world.bearing, world.tilt], [0.5, 270, 60]);
  const edge = camera("0,179.9,2,0,0", 400), plane = projection(400, 400, 0, 0);
  check("past the world's edge it repeats",
    [...new Set(visibleTiles(edge, 400, 400, plane).map((tile) => `${tile.x}=${tile.column}`))], ["3=3", "4=0"]);
}
{
  const surface = createMapSurface(), el = element();
  surface.attach(el, map(SF));
  check("the tiles are stacked in a layer of their own, under the overlays",
    [el.all("img")[0].parentNode.style.cssText.includes("isolation:isolate"), el.all("svg").every((svg) => !svg.all("img").length)], [true, true]);
  check("the tiles in view are asked for", [images.length, names(images)[4]], [9, "11/327/791.png"]);
  check("and are not seen before they are here", images.every((img) => img.style.visibility === "hidden"), true);
  images.forEach((img) => img.onload());
  check("then are", images.every((img) => img.style.visibility === "visible"), true);
  const one = images.find((img) => img.src.endsWith("11/327/791.png")), centre = mercator(37.7749, -122.4194);
  const [x, y] = one.style.transform.match(/-?[\d.]+/g).map(Number);
  near("each at its place, to the pixel", [x, y],
    [327 * 256 - centre.x * 2048 * 256 + 256, 791 * 256 - centre.y * 2048 * 256 + 256], 0.25);
  check("a point a pixel of its image", [one.style.width, one.style.height], ["256px", "256px"]);

  // A render gives the element back in the same turn.
  surface.attach(null, map(SF));
  surface.attach(el, map("37.7749,-122.4194,12,0,0"));
  await settled();
  const closer = images.slice(9);
  check("zoomed in, the closer tiles are asked for", closer.length > 0 && closer.every((img) => img.src.includes("/12/")), true);
  const kept = el.all("img").filter((img) => img.style.visibility === "visible");
  check("over the ones that are here, twice the size",
    [kept.length > 0, kept.every((img) => img.src.includes("/11/") && img.style.width === "512px")], [true, true]);
  closer.forEach((img) => img.onload());
  check("which then go", el.all("img").every((img) => img.src.includes("/12/")), true);

  const before = images.length;
  surface.attach(el, map("51.5,-0.12,12,0,0"));
  const london = images.slice(before);
  surface.attach(el, map(SF));
  check("a tile out of view before it came is let go", london.every((img) => img.src === "" && !img.parentNode), true);
  check("one that is here is not asked for again", images.length, before + london.length);

  surface.attach(null, map(SF));
  await settled();
  check("a map that is gone leaves nothing", [el.childNodes.length, observers.size], [0, 0]);
}
{
  const surface = createMapSurface({ tiles: "none" }), el = element(), before = images.length;
  const params = {
    annotations: "a|37.7749|-122.4194|1|0|0|1|10|Here", polylines: "r|0,0,1,0.5|4|37.7749,-122.4194;37.78,-122.41",
    polygons: "p|0,1,0,0.25|0,1,0,1,3|37.7,-122.5;37.7,-122.4;37.8,-122.4",
  };
  surface.attach(el, map(SF, params));
  check("ISO_MAP_TILES=none asks for no tile", images.length, before);
  const [marker] = el.all("circle"), [area, line] = el.all("path");
  check("a marker at its place", [marker.attributes.cx, marker.attributes.cy, marker.attributes.fill],
    ["256.00", "256.00", "rgba(255,0,0,1)"]);
  check("an area", [area.attributes.fill, area.attributes["stroke-width"], area.attributes.d.endsWith("Z")],
    ["rgba(0,255,0,0.25)", "3", true]);
  check("a line", [line.attributes.fill, line.attributes.stroke, line.attributes.d.startsWith("M256.00 256.00L")],
    ["none", "rgba(0,0,255,0.5)", true]);
  surface.attach(el, map(SF, {}));
  check("taken off the map again", [el.all("circle").length, el.all("path").length], [0, 0]);
  surface.close();
  check("specs with nothing in them", [parseMarkers("").length, parseShapes("", "").length], [0, 0]);
}
if (failures) process.exit(1);
