// Test the real executor with a deliberately controllable queue. This checks
// notification ordering and token ownership, independent of a physical GPU.
import assert from "node:assert/strict";
import {createIsomerMetalHost} from "./mount/runtime/isomer_metal_webgpu.js";

function deferred() {
  let resolve, reject;
  const promise = new Promise((ok, no) => { resolve = ok; reject = no; });
  return {promise, resolve, reject};
}
const tick = () => new Promise(resolve => setImmediate(resolve));
const empty = new Uint8Array();
const stream = (...words) => new Uint8Array(new Int32Array(words).buffer);
globalThis.GPUBufferUsage = {MAP_READ:1,COPY_SRC:2,COPY_DST:4,UNIFORM:8,INDIRECT:16,INDEX:32,STORAGE:64,VERTEX:128};
globalThis.GPUTextureUsage = {RENDER_ATTACHMENT:1,COPY_SRC:2,COPY_DST:4};
globalThis.GPUMapMode = {READ:1};
let id = 0;
function app() {
  const finishes = [], losses = [], attached = [];
  return {
    finishes, losses, attached,
    metalConnect(host) { this.id = ++id; attached.push(host); },
    metalConnectionID() { return this.id; },
    metalConnectionClosed(...args) { losses.push(args); },
    metalFinished(tag, token, bytes, reason) {
      assert(bytes instanceof Uint8Array);
      finishes.push([tag, token, bytes.length, reason]);
    },
    metalCompleted() { throw new Error("unexpected untagged response"); }
  };
}

async function setup(canvas = null) {
  const gone = deferred(), jobs = [], maps = [], buffers = [];
  const dev = {
    depth: 0, bad: null, subscriptions: 0, destroyed: 0,
    get lost() { this.subscriptions++; return gone.promise; },
    destroy() { this.destroyed++; },
    pushErrorScope(type) {
      assert.equal(type, "validation");
      if (this.pushFailure) throw this.pushFailure;
      this.depth++;
    },
    popErrorScope() {
      assert.equal(--this.depth, 0);
      if (this.popFailure) throw this.popFailure;
      return Promise.resolve(this.bad);
    },
    queue: {
      submit() { if (dev.submitFailure) throw dev.submitFailure; },
      onSubmittedWorkDone() {
        if (dev.waitFailure) throw dev.waitFailure;
        const job = deferred();
        jobs.push(job);
        return job.promise;
      },
    },
    createCommandEncoder() {
      return {
        finish() { return {}; },
        copyTextureToBuffer() {},
        copyBufferToBuffer() { if (dev.copyFailure) throw dev.copyFailure; },
      };
    },
    createBuffer({size}) {
      const buffer = {
        size, destroyed: 0, mappedReads: 0,
        mapAsync() {
          if (dev.throwMapAt === maps.length + 1) throw new Error("map threw");
          const job = deferred();
          maps.push(job);
          return job.promise;
        },
        getMappedRange() {
          this.mappedReads++;
          if (dev.readFailure) throw dev.readFailure;
          return new Uint8Array([50,100,200,255]).buffer;
        },
        unmap() {},
        destroy() { this.destroyed++; },
      };
      buffers.push(buffer);
      return buffer;
    },
  };
  Object.defineProperty(globalThis, "navigator", {configurable:true,
    value:{gpu:{requestAdapter: async () => ({features: new Set(), requestDevice:async () => dev})}}});
  return {gone, jobs, dev, maps, buffers, host:await createIsomerMetalHost(canvas)};
}

// Success, a rejected queue, a validation error, and a malformed opcode.
// Transient failure does not prevent the next successful submission.
{
  const {host, dev, jobs} = await setup();
  const bridge = app();
  host.connect(bridge);
  host.connect(bridge);
  assert.equal(bridge.attached.length, 1);
  const tag = bridge.id;
  host.metalPerform(empty, 12);
  jobs.shift().resolve();
  await tick();
  host.metalPerform(empty, 13);
  jobs.shift().reject(new Error("queue failed"));
  await tick();
  dev.bad = new Error("invalid operation");
  host.metalPerform(empty, 14);
  jobs.shift().resolve();
  await tick();
  dev.bad = null;
  host.metalPerform(new Uint8Array(new Uint32Array([9999]).buffer), 15);
  await tick();
  host.metalPerform(empty, 16);
  jobs.shift().resolve();
  await tick();
  assert.equal(dev.depth, 0);
  assert.equal(dev.subscriptions, 1);
  assert.equal(host.stopped, false);
  assert.deepEqual(bridge.losses, []);
  assert.deepEqual(bridge.finishes, [[tag,12,0,""], [tag,13,0,"queue failed"],
    [tag,14,0,"invalid operation"], [tag,15,0,"unknown command 9999"], [tag,16,0,""]]);
}

// A device upload can precede any command buffer. Delay a validation
// failure past a valid commit, then fail the same upload inside a commit.
{
  const {host, dev, jobs} = await setup();
  const bridge = app(), scope = deferred();
  host.connect(bridge);
  dev.createTexture = ({size}) => ({size, createView() { return {}; }});
  const origins = [];
  dev.queue.writeTexture = ({texture, origin}, bytes, layout, extent) => {
    origins.push(origin.x);
    if (origin.x + extent.width > texture.size.width) dev.bad = scope.promise;
  };
  const create = stream(3,31,2,70,1,1,1,1,1,1,1); // 1 × 1 RGBA8
  const upload = x => stream(4,31,0,0,x,0,0,1,1,1,4,4, 4,0xff);
  const warnings = [], previous = console.warn;
  try {
    console.warn = (...args) => warnings.push(args);
    host.metalPerform(new Uint8Array([...create, ...upload(1)]), 0);
    assert.equal(jobs.length, 0);
    dev.bad = null;
    host.metalPerform(upload(0), 17);
    jobs.shift().resolve();
    await tick();
    assert.deepEqual(bridge.finishes, [[bridge.id,17,0,""]]);
    scope.resolve({message:"texture write out of bounds"});
    await tick();
    assert.deepEqual(warnings, [["[isomer metal]", "texture write out of bounds"]]);
    assert.deepEqual(bridge.finishes, [[bridge.id,17,0,""]]);
    host.metalPerform(upload(1), 18);
    jobs.shift().resolve();
    await tick();
    assert.deepEqual(origins, [1,0,1]);
    assert.deepEqual(bridge.finishes, [[bridge.id,17,0,""], [bridge.id,18,0,"texture write out of bounds"]]);
    assert.equal(dev.depth, 0);
  } finally {
    console.warn = previous;
  }
}

// Loss invalidates the whole connection, including work with no callback
// from WebGPU. The Swift side is responsible for draining its own promises.
for (const timing of ["before", "idle", "pending"]) {
  const {host, gone, jobs} = await setup();
  const bridge = app();
  const events = [];
  const cancel = host.onStop(event => events.push(event));
  const canceled = host.onStop(() => events.push("unexpected"));
  canceled();
  canceled();
  if (timing !== "before") host.connect(bridge);
  if (timing === "pending") {
    host.metalPerform(empty, 6);
    host.metalPerform(empty, 7);
  }
  gone.resolve({reason:"unknown",message:"VK_ERROR_DEVICE_LOST"});
  await tick();
  if (timing === "before") host.connect(bridge);
  await tick();
  assert.equal(host.stopped, true);
  cancel();
  const event = {lost:true,reason:"unknown",message:"VK_ERROR_DEVICE_LOST"};
  assert.deepEqual(events, [event]);
  const unsubscribe = host.onStop(value => events.push(value));
  assert.deepEqual(events, [event,event]); // synchronous, even with no pending work
  unsubscribe();
  host.disconnect();
  host.connect(bridge);
  host.metalPerform(empty, 123);
  assert.equal(bridge.attached.length, 1);
  assert.deepEqual(bridge.losses, [[bridge.id,true,"unknown","VK_ERROR_DEVICE_LOST"]]);
  if (jobs.length) {
    jobs.shift().resolve();
    jobs.shift().reject(new Error("late"));
    await tick();
  }
  assert.deepEqual(bridge.finishes, []);
}

// Replace a device with work outstanding. Both submissions deliberately
// use token 1. Late completions and loss of the first device are stale.
{
  const a = await setup(), b = await setup(), bridge = app();
  a.host.connect(bridge);
  const first = bridge.id;
  a.host.metalPerform(empty, 1);
  b.host.connect(bridge);
  const second = bridge.id;
  assert.notEqual(first, second);
  b.host.metalPerform(empty, 1);
  a.jobs.shift().resolve();
  a.gone.resolve({reason:"unknown",message:"old device"});
  await tick();
  assert.deepEqual(bridge.finishes, []);
  assert.deepEqual(bridge.losses, [[first,false,"",""]]);
  b.jobs.shift().resolve();
  await tick();
  assert.deepEqual(bridge.finishes, [[second,1,0,""]]);
  b.host.disconnect();
  b.host.disconnect();
  assert.deepEqual(bridge.losses, [[first,false,"",""],[second,false,"",""]]);
}

// Queue completion is only half the result. Late validation still wins.
// Starting a new scope while the first is pending must remain legal.
{
  const {host, dev, jobs} = await setup();
  const bridge = app();
  host.connect(bridge);
  const scope = deferred();
  dev.bad = scope.promise;
  host.metalPerform(empty, 1);
  jobs.shift().resolve();
  await tick();
  assert.deepEqual(bridge.finishes, []);
  dev.bad = null;
  host.metalPerform(empty, 2);
  jobs.shift().resolve();
  await tick();
  scope.resolve({message:"late validation"});
  await tick();
  const rejected = deferred();
  dev.bad = rejected.promise;
  host.metalPerform(empty, 3);
  rejected.reject(new Error("bad scope"));
  await tick();
  jobs.shift().reject(new Error("late queue failure"));
  dev.bad = null;
  for (const [i, key] of ["pushFailure","popFailure","waitFailure"].entries()) {
    dev[key] = new Error(key);
    host.metalPerform(empty, 4 + i);
    dev[key] = null;
    if (jobs.length) jobs.shift().reject(new Error("late"));
    await tick();
  }
  host.metalPerform(empty, 0);
  await tick();
  assert.deepEqual(jobs, []);
  assert.equal(dev.depth, 0);
  assert.deepEqual(bridge.finishes, [[bridge.id,2,0,""], [bridge.id,1,0,"late validation"],
    [bridge.id,3,0,"bad scope"], [bridge.id,4,0,"pushFailure"], [bridge.id,5,0,"popFailure"],
    [bridge.id,6,0,"waitFailure"]]);
  assert.equal(host.stopped, false);
}

// A real readBuffer command, with both queue and map pending. Verify raw
// bytes on success and cleanup even if copy or submit throws synchronously.
const read = () => stream(1,81,4,0, 60,81);
// Reading the same buffer twice must leave the latest bytes in Swift.
// The second mapping and validation can finish before the first.
for (const mode of ["both", "validation", "loss"]) {
  const {host, dev, jobs, maps, buffers, gone} = await setup();
  const bridge = app();
  const answers = [];
  bridge.metalFinished = (_, token, bytes, failure) => answers.push([token, bytes.length, failure]);
  host.connect(bridge);
  const delayed = deferred();
  dev.bad = delayed.promise;
  host.metalPerform(read(), 41);
  dev.bad = null;
  host.metalPerform(stream(60,81), 42);
  jobs.forEach(job => job.resolve());
  maps[1].resolve();
  maps[0].resolve();
  await tick();
  assert.deepEqual(answers, []);
  if (mode === "loss") {
    gone.resolve({ reason: "unknown", message: "stopped" });
    await tick();
  }
  delayed.resolve(mode === "validation" ? { message: "late failure" } : null);
  await tick();
  const first = mode === "validation" ? [41,0,"late failure"] : [41,24,""];
  assert.deepEqual(answers, mode === "loss" ? [] : [first,[42,24,""]]);
  assert.equal(buffers.length, 3);
  for (const staging of buffers.slice(1)) assert.equal(staging.destroyed, 1);
  host.disconnect();
}

for (const mode of ["read", "copyFailure", "submitFailure", "readFailure", "mapRejected",
                    "queueRejected", "lost", "replace", "secondMapThrows"]) {
  const {host, dev, jobs, maps, buffers, gone} = await setup();
  const bridge = app();
  const answers = [];
  bridge.metalFinished = (id, token, bytes, failure) => answers.push([id, token, [...bytes], failure]);
  host.connect(bridge);
  const connection = bridge.id;
  if (mode.endsWith("Failure")) dev[mode] = new Error(mode);
  if (mode === "secondMapThrows") dev.throwMapAt = 2;
  host.metalPerform(mode === "secondMapThrows" ? stream(1,81,4,0, 60,81, 60,81) : read(), 22);
  if (mode === "lost") gone.resolve({reason:"destroyed", message:"gone"});
  if (mode === "replace") (await setup()).host.connect(bridge);
  if (mode === "queueRejected") jobs[0].reject(new Error(mode));
  if (mode === "mapRejected") maps[0].reject(new Error(mode));
  if (mode === "read" || mode === "readFailure") {
    jobs[0].resolve();
    await tick();
    assert.deepEqual(answers, []);
    maps[0].resolve();
  }
  await tick();
  assert.equal(dev.depth, 0);
  assert.equal(buffers.length, mode === "secondMapThrows" ? 3 : 2);
  for (const buffer of buffers.slice(1)) assert.equal(buffer.destroyed, 1);
  if (mode === "lost" || mode === "replace") {
    assert.deepEqual(answers, []);
    assert.deepEqual(bridge.losses, mode === "lost"
      ? [[connection,true,"destroyed","gone"]] : [[connection,false,"",""]]);
    assert.equal(dev.destroyed, mode === "lost" ? 0 : 1);
  } else if (mode === "read") {
    const payload = [...stream(1,81,0,0,4),50,100,200,255];
    assert.deepEqual(answers, [[connection,22,payload,""]]);
  } else {
    const failure = mode === "secondMapThrows" ? "map threw" : mode;
    assert.deepEqual(answers, [[connection,22,[],failure]]);
  }
  const completed = answers.length;
  for (const job of jobs) job.reject(new Error("late wait"));
  for (const map of maps) map.resolve();
  await tick();
  assert.equal(answers.length, completed);
  assert.equal(buffers[1].mappedReads, mode === "read" || mode === "readFailure" ? 1 : 0);
  for (const buffer of buffers.slice(1)) assert.equal(buffer.destroyed, 1);
}

// Older generated bindings can report a successful empty stream, but
// cannot turn a submission failure, validation failure or loss into success.
{
  const {host, jobs, gone, dev} = await setup();
  const successes = [];
  host.connect({metalConnect() {}, metalCompleted(token) { successes.push(token); }});
  host.metalPerform(empty, 1);
  jobs.shift().resolve();
  host.metalPerform(empty, 2);
  jobs.shift().reject(new Error("failed"));
  dev.bad = new Error("validation");
  host.metalPerform(empty, 3);
  jobs.shift().resolve();
  await tick();
  dev.bad = null;
  host.metalPerform(empty, 4);
  gone.resolve({reason:"unknown",message:"device unavailable"});
  await tick();
  jobs.shift().resolve();
  await tick();
  assert.deepEqual(successes, [1]);
}

// A generated bridge returning zero has no active backend. A retired
// host cannot be used to drive the next backend through metalCompleted.
{
  const {host, jobs, dev} = await setup();
  const bridge = app();
  bridge.metalConnectionID = () => 0;
  host.connect(bridge);
  assert.equal(host.stopped, true);
  host.metalPerform(empty, 1);
  assert.deepEqual(jobs, []);
  assert.equal(dev.destroyed, 1);
  assert.deepEqual(bridge.losses, []);
}

// A callback that mounts another executor while replacing the old one
// must leave the most recent connection intact.
{
  const a = await setup(), b = await setup(), c = await setup(), bridge = app();
  a.host.connect(bridge);
  const first = bridge.id;
  a.host.onStop(() => c.host.connect(bridge));
  b.host.connect(bridge);
  assert.equal(a.host.stopped, true);
  assert.equal(b.host.stopped, true);
  assert.equal(c.host.stopped, false);
  assert.deepEqual(bridge.attached, [a.host,c.host]);
  assert.deepEqual(bridge.losses, [[first,false,"",""]]);
  c.host.metalPerform(empty, 1);
  c.jobs[0].resolve();
  await tick();
  assert.deepEqual(bridge.finishes, [[bridge.id,1,0,""]]);
  c.host.disconnect();
}

// A lost request that finished late may not evict a live replacement.
{
  const a = await setup(), b = await setup(), bridge = app();
  a.gone.resolve({reason:"unknown",message:"obsolete request"});
  await tick();
  b.host.connect(bridge);
  a.host.connect(bridge);
  assert.deepEqual(bridge.attached, [b.host]);
  assert.deepEqual(bridge.losses, []);
  assert.equal(b.host.stopped, false);
  b.host.disconnect();
}

// Test queued callbacks that have already escaped cancellation. Every
// replacement deliberately reuses surface 3 and the identical canvas.
function target() {
  const listeners = new Map();
  return {
    listeners,
    addEventListener(kind, callback) { listeners.set(kind, callback); },
    removeEventListener(kind, callback) { if (listeners.get(kind) === callback) listeners.delete(kind); },
  };
}
globalThis.document = {...target(), visibilityState:"visible"};
globalThis.getComputedStyle = () => ({});
const queries = [], observers = [], ports = [], frames = new Map();
let nextFrame = 0;
globalThis.matchMedia = () => {
  const query = target();
  queries.push(query);
  return query;
};
globalThis.ResizeObserver = class {
  constructor(callback) { this.callback = callback; observers.push(this); }
  observe(canvas) { this.current = canvas; }
  disconnect() { this.current = null; }
};
globalThis.MessageChannel = class {
  constructor() {
    this.port1 = {close() { this.closed = true; }};
    this.port2 = {postMessage() {}, close() { this.closed = true; }};
    ports.push(this);
  }
};
globalThis.requestAnimationFrame = callback => {
  const frame = nextFrame++;
  frames.set(frame, callback);
  return frame;
};
globalThis.cancelAnimationFrame = frame => frames.delete(frame);
function canvas() {
  const context = {
    configure() {},
    getCurrentTexture() { return {width:24, height:12, format:"bgra8unorm"}; },
  };
  return {...target(), width:24, height:12, clientWidth:24, clientHeight:12,
    style:{touchAction:"pan-y"}, getContext() { return context; }};
}
function present(surface) { return stream(70,surface,90,80, 71,surface,90); }

for (const mode of ["lost", "replace", "disconnect"]) {
  const a = await setup(canvas()), b = await setup(canvas()), bridge = app();
  const events = [];
  for (const key of ["Frame","Changed","Removed","Pointer","Wheel"]) {
    bridge["isomerSurface" + key] = id => events.push([key,id]);
  }
  const el = canvas();
  a.host.connect(bridge);
  const stops = [];
  a.host.onStop(event => stops.push(event));
  const first = bridge.id;
  a.host.addSurface(canvas());
  const surface = a.host.addSurface(el);
  assert.equal(surface, 3);
  a.host.metalWatchInput(surface, true);
  a.host.metalWatchInput(surface, true);
  const oldPointer = el.listeners.get("pointerdown");
  const oldResize = observers.at(-1);
  const oldQuery = queries.at(-2);
  const oldScale = oldQuery.listeners.get("change");
  a.host.metalRequestFrame(surface);
  a.host.metalRequestFrame(surface);
  assert.equal(frames.size, 1);
  const oldFrame = [...frames.values()][0];
  const oldResume = document.listeners.get("resume");
  assert(a.host.metalTakeDrawable(surface));
  a.host.metalSetSurfaceSize(surface, 888, 555);
  const channel = ports.at(-1);
  const activeProbe = a.host.probePresented(surface, 2, 3);
  const queuedProbe = a.host.probePresented(surface, 4, 5);
  a.host.metalPerform(present(surface), 1);
  assert.equal(a.maps.length, 1);
  if (mode === "lost") a.gone.resolve({reason:"unknown",message:"gone"});
  if (mode === "disconnect") a.host.disconnect();
  if (mode === "replace") b.host.connect(bridge);
  await tick();
  assert.equal(a.host.stopped, true);
  assert.equal(stops.length, 1);
  assert.equal(stops[0].lost, mode === "lost");
  assert.equal(bridge.losses.length, 1);
  assert.equal(bridge.losses[0][0], first);
  assert.equal(await queuedProbe, null);
  assert.equal(await activeProbe, null);
  assert.equal(a.buffers[0].destroyed, 1);
  assert.equal(frames.size, 0);
  assert.equal(document.listeners.size, 0);
  assert.equal(el.listeners.size, 0);
  assert.equal(el.style.touchAction, "pan-y");
  assert.equal(oldResize.current, null);
  assert.equal(oldQuery.listeners.size, 0);
  assert(channel.port1.closed && channel.port2.closed);
  if (mode !== "replace") b.host.connect(bridge);
  b.host.addSurface(canvas());
  assert.equal(b.host.addSurface(el), surface);
  oldFrame(123);
  oldResize.callback([{contentBoxSize:[{inlineSize:33,blockSize:66}]}]);
  oldResume();
  oldScale();
  oldPointer({pointerId:1});
  channel.port1.onmessage();
  a.host.removeSurface(surface);
  a.host.disconnect();
  a.gone.resolve({reason:"destroyed",message:"late"});
  a.maps[0].resolve();
  a.jobs[0].resolve();
  await tick();
  assert.equal(el.width, 24);
  assert.equal(el.height, 12);
  assert.equal(a.buffers[0].mappedReads, 0);
  assert.equal(a.host.addSurface(el), 0);
  assert.equal(a.host.metalTakeDrawable(surface), false);
  assert.equal(await a.host.probePresented(surface, 0, 0), null);
  assert.equal(b.host.metalSurfaceWidth(surface), 24);
  assert.equal(bridge.losses.length, 1);
  assert.deepEqual(bridge.finishes, []);
  assert.deepEqual(events, []);
  b.host.removeSurface(surface);
  assert.deepEqual(events, [["Removed",surface]]);
  b.host.disconnect();
  assert.equal(b.dev.destroyed, 1);
}

// A probe that mapped before validation still waits for the whole
// submission. A later remove cancels any unmapped probes without a hang.
for (const mode of ["success", "invalid", "removed"]) {
  const {host, dev, jobs, maps, buffers} = await setup(canvas());
  const bridge = app();
  host.connect(bridge);
  const scope = deferred();
  dev.bad = scope.promise;
  const probe = host.probePresented(1, 0, 0);
  let complete = false;
  probe.then(() => { complete = true; });
  assert(host.metalTakeDrawable(1));
  host.metalPerform(present(1), 8);
  if (mode !== "removed") maps[0].resolve();
  jobs[0].resolve();
  await tick();
  assert.equal(complete, false);
  scope.resolve(mode === "invalid" ? new Error(mode) : null);
  await tick();
  if (mode === "removed") host.removeSurface(1);
  assert.deepEqual(await probe, mode === "success" ? [200,100,50,255] : null);
  assert.equal(host.presents(1), mode === "success" ? 1 : 0);
  assert.equal(buffers[0].destroyed, 1);
  maps[0].reject(new Error("late"));
  host.disconnect();
  await tick();
}
console.log("PASS command errors, validation, loss, replacement, surface teardown and probes");
