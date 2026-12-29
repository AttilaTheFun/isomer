// An angular gradient begins where SwiftUI's does, at the trailing edge or its
// own angle, about its own centre, and one that spans part of the circle
// leaves the rest to its last colour and its first. Every kind's colours mix
// in Oklab, as SwiftUI's do.

import { gradientCSS } from "./render_style.js";

let failures = 0;
function check(name, found, expected) {
  const ok = found === expected;
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${found}, expected ${expected}`);
}

const red = { c: [1, 0, 0, 1], l: 0 }, blue = { c: [0, 0, 1, 1], l: 1 };
const angular = (spec) => gradientCSS({ gradient: JSON.stringify({ kind: "angular", c: [0.5, 0.5], a0: 0, a1: 2 * Math.PI, stops: [red, blue], ...spec }) });
const words = (css) => css.replace(/rgba\(255, ?0, ?0, ?1\)/g, "red").replace(/rgba\(0, ?0, ?255, ?1\)/g, "blue");
check("once round, from the trailing edge", words(angular({})), "conic-gradient(from 90deg at 50% 50% in oklab, red 0%,blue 100%)");
check("from its own angle and centre", words(angular({ c: [0, 1], a0: Math.PI / 2, a1: 2.5 * Math.PI })), "conic-gradient(from 180deg at 0% 100% in oklab, red 0%,blue 100%)");
check("half round", words(angular({ a1: Math.PI })), "conic-gradient(from 90deg at 50% 50% in oklab, red 0%,blue 50%,blue 75%,red 75%)");

const drawn = (spec) => words(gradientCSS({ gradient: JSON.stringify({ stops: [red, blue], ...spec }) }));
check("linear", drawn({ kind: "linear", p0: [0, 0.5], p1: [1, 0.5] }), "linear-gradient(90deg in oklab, red 0%,blue 100%)");
check("radial", drawn({ kind: "radial", c: [0.5, 0.5], sr: 0, er: 40 }), "radial-gradient(circle 40px at 50% 50% in oklab, red 0%,blue 100%)");
check("elliptical", drawn({ kind: "radial", c: [0.5, 0.5], ell: [0, 0.5] }), "radial-gradient(ellipse 50% 50% at 50% 50% in oklab, red 0%,blue 100%)");

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
