// What a JavaScript call to Swift is written as (BlobWriter): every byte where
// it belongs however the room grows, apart from what the caller does to its
// own bytes later, and a big file as one copy rather than number by number.

import { BlobReader, BlobWriter, Types, decodeWith, encodeWith } from "./hot/swift_ffi_runtime.js";

let failures = 0;
function check(name, ok) {
  if (!ok) failures += 1;
  console.log(`${ok ? "ok" : "FAIL"} ${name}`);
}
const same = (a, b) => a.length === b.length && a.every((byte, index) => byte === b[index]);

// The same writes, number by number: what it must come to.
function plainly(writes) {
  const all = [];
  for (const [kind, value] of writes) {
    if (kind === "bytes") {
      all.push(...value);
      continue;
    }
    const b = new DataView(new ArrayBuffer(kind === "i32" ? 4 : 8));
    if (kind === "i32") b.setInt32(0, value, true);
    if (kind === "i64") b.setBigInt64(0, value, true);
    if (kind === "f64") b.setFloat64(0, value, true);
    all.push(...new Uint8Array(b.buffer));
  }
  return new Uint8Array(all);
}

check("nothing", new BlobWriter().data().length === 0);

// Every kind of write at every place around where the room first ends and is
// made twice as big.
let wrong = 0;
for (let before = 0; before < 140; before += 1) {
  for (const last of [["i32", -7], ["i64", -5n], ["f64", Math.PI], ["bytes", new Uint8Array([1, 2, 3])], ["bytes", new Uint8Array(300).fill(9)]]) {
    const writes = [["bytes", new Uint8Array(before).map((_, index) => index + 1)], last, ["i32", 42]];
    const writer = new BlobWriter();
    for (const [kind, value] of writes) writer[kind](value);
    if (!same(writer.data(), plainly(writes))) wrong += 1;
  }
}
check("every write is whole as the room grows", wrong === 0);

const own = new Uint8Array([1, 2, 3]);
const writer = new BlobWriter().bytes(own);
const first = writer.data();
own[0] = 9;
writer.i32(5);
check("the caller's bytes are copied when written", same(writer.data(), [1, 2, 3, 5, 0, 0, 0]));
check("what was given out stays as it was", same(first, [1, 2, 3]));

check("a part of a bigger buffer", same(new BlobWriter().bytes(new Uint8Array([0, 1, 2, 3]).subarray(1, 3)).data(), [1, 2]));

const text = "a façade 🙂 ".repeat(5000);
check("a long string comes back", decodeWith(Types.string, encodeWith(Types.string, text)) === text);

// 16 MB, a compiled app's size, against the same number by number here and now: some forty
// times as long, whatever else the machine does.
const file = new Uint8Array(16 << 20).map((_, index) => index * 31);
const quickest = (work) => Math.min(...[0, 1, 2].map(() => {
  const start = performance.now();
  work();
  return performance.now() - start;
}));
let sent;
const copied = quickest(() => { sent = encodeWith(Types.bytes, file); });
const counted = quickest(() => {
  const numbers = [];
  for (const byte of file) numbers.push(byte);
  return new Uint8Array(numbers);
});
const reader = new BlobReader(sent);
reader.i32();
check("a big file is whole", reader.i32() >= 0 && same(sent.subarray(sent.length - file.length), file));
check(`a big file is copied, not counted out (${copied.toFixed(1)} ms of ${counted.toFixed(1)})`, copied < counted / 4);

if (failures > 0) process.exit(1);
