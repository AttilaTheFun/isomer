// The rehearsal of Swift's tasks (swift_ffi/swift_ffi/TaskRehearsal.swift),
// which a web app in parts has in its first one: run on a copy of a reactor
// that notes the functions it runs, it ends, and what its page would
// otherwise fetch a part for, at some timings only, is among them.
import { readFileSync } from "node:fs";
import { load } from "./greeter_web.js";

const bytes = readFileSync(process.argv[2]);

/** The names of the module's own functions, by their place in it. */
function functionNames(bytes) {
  let at = 8;
  const number = () => {
    let result = 0;
    for (let shift = 0; ; shift += 7) {
      const byte = bytes[at++];
      result += (byte & 0x7f) * 2 ** shift;
      if (byte < 0x80) return result;
    }
  };
  const word = () => {
    const size = number();
    at += size;
    return new TextDecoder().decode(bytes.subarray(at - size, at));
  };
  const limits = () => {
    const flags = number();
    number();
    if (flags & 1) number();
  };
  const names = new Map();
  let imported = 0;
  while (at < bytes.length) {
    const kind = bytes[at++];
    const size = number(), end = at + size;
    if (kind === 2) {
      for (let left = number(); left > 0; left -= 1) {
        word();
        word();
        const what = bytes[at++];
        if (what === 0) {
          number();
          imported += 1;
        } else if (what === 1) {
          at += 1;
          limits();
        } else if (what === 2) {
          limits();
        } else {
          at += 2;
        }
      }
    } else if (kind === 0 && word() === "name") {
      while (at < end) {
        const part = bytes[at++];
        const partSize = number(), next = at + partSize;
        if (part === 1) {
          for (let left = number(); left > 0; left -= 1) {
            const index = number();
            names.set(index - imported, word());
          }
        }
        at = next;
      }
    }
    at = end;
  }
  return names;
}

let instance;
await load(bytes, { parts: { imports: {}, attach: (started) => { instance = started; } } });
const { memory, __write_profile: write, swift_ffi_task_rehearse: rehearse } = instance.exports;
const names = functionNames(bytes);

/** The names of the functions that have run: the module writes a hash of
 *  itself, then a number for each function, 0 for one that hasn't. */
function ran() {
  const at = memory.buffer.byteLength, size = write(at, 0);
  memory.grow(Math.ceil(size / 65536));
  write(at, size);
  const order = new Uint32Array(memory.buffer.slice(at + 8, at + size));
  return new Set([...names].filter(([index]) => order[index]).map(([, name]) => name));
}

const wanted = [
  "swift_task_escalate", "swift_task_cancel", "swift_task_future_wait_throwing",
  "swift_task_addCancellationHandler", "swift_task_addPriorityEscalationHandler",
  "swift_continuation_await", "swift_continuation_resume", "swift_continuation_throwingResumeWithError",
  "swift_taskGroup_wait_next_throwing", "swift_taskGroup_waitAll", "swift_taskGroup_cancelAll",
  "swift_asyncLet_finish", "swift_task_localValuePush", "swift_task_enqueueGlobalWithDelay",
];
const before = ran();
if (before.has("swift_task_escalate")) throw new Error("the reactor's start escalates a task: this shows nothing");
rehearse(1);
const start = performance.now();
while (!rehearse(0)) {
  if (performance.now() - start > 10_000) throw new Error("the rehearsal never ended");
  await new Promise((turn) => setTimeout(turn, 1));
}
const took = Math.round(performance.now() - start);
const after = ran();
if (process.argv.includes("--list")) console.log([...after].filter((name) => !before.has(name)).join("\n"));
const missing = wanted.filter((name) => !after.has(name));
if (missing.length) throw new Error(`the rehearsal didn't run ${missing.join(", ")}`);
console.log(`ok: ${after.size - before.size} functions besides the ${before.size} of the start, in ${took} ms`);
