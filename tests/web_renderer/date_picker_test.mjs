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

// A range's limits are the browser's to show. Past them (typed: half a year, at
// first) a date waits until the field is left, and the core brings it back.
{
  const sent = [];
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent: (id, value) => sent.push(value) });
  renderer.render({ k: "stack", axis: "v", ch: [{
    k: "hostView", view: "datepicker", v: "2026-03-10", edit: "date",
    params: { title: "Due", components: "date,time", time: "12:00", minDate: "2026-03-10", minTime: "09:15", maxDate: "2027-03-20" },
  }] });
  await committed();
  const [date, time] = container.all().filter((element) => element.localName === "input");
  const limit = (element, name) => element[name] ?? element.attributes[name] ?? null;
  check("the limits", [limit(date, "min"), limit(date, "max"), limit(time, "min"), limit(time, "max")], ["2026-03-10", "2027-03-20", "09:15", null]);
  const type = async (element, value) => { element.value = value; element.dispatchEvent({ type: "input", target: element }); await committed(); };
  const leave = async (element) => { element.dispatchEvent({ type: "focusout", target: element }); await committed(); };
  await type(date, "0002-03-10");
  check("half a year stays in the field", [sent.splice(0), date.value], [[], "0002-03-10"]);
  await type(date, "2027-03-01");
  check("a date in it is sent at once", sent.splice(0), ["2027-03-01"]);
  await type(date, "2031-03-01");
  check("past it, not yet", sent.splice(0), []);
  await leave(date);
  check("but as the field is left", [sent.splice(0), date.value], [["2031-03-01"], "2026-03-10"]);
  await type(time, "08:00");
  await leave(time);
  check("a time too", [sent.splice(0), time.value], [["time:08:00"], "12:00"]);
}

// A year left unfinished is no date: the field shows the app's again and sends
// nothing, whatever limits there are.
for (const limits of [{}, { maxDate: "2027-03-20" }, { minDate: "2026-03-10" }]) {
  const sent = [];
  const container = body.appendChild(new FakeNode("div"));
  const renderer = createDOMTreeRenderer({ container, sendEvent: (id, value) => sent.push(value) });
  renderer.render({ k: "stack", axis: "v", ch: [{
    k: "hostView", view: "datepicker", v: "2026-03-12", edit: "date", params: { title: "Due", components: "date", time: "12:00", ...limits },
  }] });
  await committed();
  const [date] = container.all().filter((element) => element.localName === "input");
  for (const typed of ["0002-04-15", ""]) {
    date.value = typed;
    date.dispatchEvent({ type: "input", target: date });
    await committed();
    date.dispatchEvent({ type: "focusout", target: date });
    await committed();
    check(`${typed || "nothing"} left in it, limits ${JSON.stringify(limits)}`, [sent.splice(0), date.value], [[], "2026-03-12"]);
  }
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
