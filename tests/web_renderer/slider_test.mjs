// A `Slider` is the browser's own: with no step it takes any value, however
// long its range; with one, a key moves it a whole step. A disabled one is
// the browser's disabled one.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");
const read = (element, name) => String(element.attributes[name] ?? element[name] ?? "");

async function draw(node) {
  const container = body.appendChild(new FakeNode("div")), events = [];
  createDOMTreeRenderer({ container, sendEvent: (...event) => events.push(event) })
    .render({ k: "stack", axis: "v", ch: [{ k: "slider", v: "0.5", edit: "edit", ...node }] });
  await committed();
  const input = container.all().find((element) => element.localName === "input");
  const move = (value) => {
    input.value = value;
    const event = { target: input, currentTarget: input, preventDefault() {}, stopPropagation() {} };
    for (const type of ["input", "change"]) input.dispatchEvent({ ...event, type });
    return events.pop();
  };
  return { of: ["min", "max", "step", "value"].map((name) => read(input, name)), off: input.disabled === true || "disabled" in input.attributes, move };
}

{
  const { of, off, move } = await draw({});
  check("with no step, any value", [of, off], [["0", "1", "any", "0.5"], false]);
  check("as it is", move("0.0625"), ["edit", "0.0625"]);
}
{
  const { of, move } = await draw({ params: { steps: "4.0" } });
  check("with four steps, four", of, ["0", "4", "1", "2"]);
  check("the third is three quarters along", move("3"), ["edit", "0.75"]);
}
check("a disabled one", (await draw({ edit: undefined })).off, true);

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
