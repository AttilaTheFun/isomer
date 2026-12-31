// A `DatePicker`'s label: beside its fields, or for the reader alone with
// `.labelsHidden()`. A disabled one's fields are the browser's own disabled ones.

import { FakeNode, committed, openPage } from "./fake_page.mjs";

let failures = 0;
function check(name, found, expected) {
  const ok = JSON.stringify(found) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(ok ? `ok ${name}` : `FAIL ${name}: ${JSON.stringify(found)}, expected ${JSON.stringify(expected)}`);
}

const body = openPage();
const { createDOMTreeRenderer } = await import("./dom_renderer.js");

const isOff = (element) => element.disabled === true || element.attributes.disabled !== undefined;
const named = (element) => element.attributes["aria-label"];
for (const [components, types] of [["date", ["date"]], ["time", ["time"]], ["date,time", ["date", "time"]]]) {
  for (const [labelsHidden, disabled] of [["", ""], ["1", ""], ["", "1"]]) {
    const container = body.appendChild(new FakeNode("div"));
    const renderer = createDOMTreeRenderer({ container, sendEvent: () => {} });
    renderer.render({ k: "stack", axis: "v", ch: [{
      k: "hostView", view: "datepicker", v: "2026-11-01", edit: "date",
      params: { title: "Leaves", components, time: "12:00", labelsHidden, disabled },
    }] });
    await committed();
    const inputs = container.all().filter((element) => element.localName === "input");
    const labels = container.all().filter((element) => element.localName === "span" && element.textContent === "Leaves");
    check(`${components}${labelsHidden && ", label hidden"}${disabled && ", disabled"}`,
      [inputs.map((input) => input.attributes.type ?? input.type), inputs.map(named), labels.length,
       inputs.every((input) => isOff(input) === (disabled === "1"))],
      [types, types.map(() => "Leaves"), labelsHidden ? 0 : 1, true]);
  }
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
