// Exercise the executor through MetalCommands.swift's wire format. The
// stand-in device records the descriptors and bindings at each draw.
import assert from "node:assert/strict";
import { createIsomerMetalHost } from "./isomer_metal_webgpu.js";

globalThis.GPUShaderStage = { VERTEX: 1, FRAGMENT: 2, COMPUTE: 4 };
globalThis.GPUBufferUsage = { COPY_SRC: 4, COPY_DST: 8, INDEX: 16, VERTEX: 32, UNIFORM: 64, STORAGE: 128, INDIRECT: 256 };
console.warn = (...args) => assert.fail(args.join(" "));

function stream(commands) {
  const words = [];
  for (const value of commands.flat(Infinity)) {
    if (typeof value === "number") { words.push(value); continue; }
    const bytes = typeof value === "string" ? new TextEncoder().encode(value) : value;
    const padded = new Int32Array(Math.ceil(bytes.length / 4));
    new Uint8Array(padded.buffer).set(bytes);
    words.push(bytes.length, ...padded);
  }
  return new Uint8Array(new Int32Array(words).buffer);
}

function deferred() {
  let resolve, reject;
  const promise = new Promise((ok, fail) => { resolve = ok; reject = fail; });
  return { promise, resolve, reject };
}

function testBridge() {
  let id = 0;
  return {
    metalConnect() { id++; },
    metalConnectionID: () => id,
    metalConnectionClosed(connection) { assert.equal(connection, id); },
  };
}

async function fixture(overrides = {}, bridge = testBridge(), getCompilationInfo) {
  const limits = {
    maxUniformBufferBindingSize: 64, maxUniformBuffersPerShaderStage: 1,
    minUniformBufferOffsetAlignment: 256, minStorageBufferOffsetAlignment: 64, ...overrides,
  };
  const calls = [], modules = [];
  function pass() {
    let pipeline;
    const groups = [];
    function record() {
      for (const [i, layout] of pipeline.layout.bindGroupLayouts.entries()) assert.equal(groups[i].layout, layout);
      calls.push({ pipeline, groups: groups.slice() });
    }
    return {
      setPipeline(p) { pipeline = p; }, setBindGroup(i, g) { groups[i] = g; },
      draw: record, dispatchWorkgroups: record, end() {},
    };
  }
  const store = descriptor => descriptor;
  const queue = {
    submit() {},
    writeBuffer(buffer, offset, data, start = 0, size = data.length - start) {
      buffer.bytes ??= new Uint8Array(buffer.size);
      const source = data.subarray(start, start + size);
      buffer.bytes.set(new Uint8Array(source.buffer, source.byteOffset, source.byteLength), offset);
    },
  };
  const loss = deferred();
  const device = {
    limits, queue, lost: loss.promise, pushErrorScope() {}, async popErrorScope() {},
    createCommandEncoder: () => ({ beginRenderPass: pass, beginComputePass: pass, finish() {} }),
    createShaderModule(d) {
      const module = { ...d, getCompilationInfo };
      modules.push(module);
      return module;
    },
    createBuffer: store, createBindGroupLayout: store, createBindGroup: store,
    createPipelineLayout: store, createRenderPipeline: store, createComputePipeline: store,
  };
  const gpu = { requestAdapter: async () => ({ features: new Set(), requestDevice: async () => device }) };
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: { gpu } });
  const host = await createIsomerMetalHost(null);
  host.connect(bridge);
  return { host, lose: loss.resolve, calls, modules, send: (...commands) => host.metalPerform(stream(commands), 0) };
}

const storage = "read-only-storage";
const constant = (group, index, uniformSize, binding = index) =>
  ({ group, binding, index, uniformSize, kind: storage, name: `value${index}` });
const shader = (id, stage, bindings, code) =>
  [6, id, code, JSON.stringify({ stage, entry: "main", bindings, workgroupOverrides: stage === "kernel" })];
const pipeline = (fragment, id = 3, depthFormat) =>
  [7, id, JSON.stringify({ vertex: 1, fragment, depthFormat, vertexBuffers: [], colors: [] })];
const begin = [20, 0, -1, 0, 0, 0, 0, 0, -1, 0, 0, 0, 0, 0, 1, 1, 22, 3];
const bind = (stage, index, id, offset) => [23, stage, index, id, offset];
const draw = [33, 3, 0, 3, 1, 0];
const dispatch = x => [42, 1, 1, 1, x, 1, 1, x, 1, 1];
const types = (call, group = 0) => call.groups[group].layout.entries.map(e => e.buffer.type);
const resource = (call, group, entry = 0) => call.groups[group].entries[entry].resource;

// One large allocation bound at the same Metal index, two independent
// stages with different types, sizes and an allowance of one uniform each.
const vs = "@group(0) @binding(3) var<storage, read> value5: mat4x4<f32>;";
const fs = "@group(1) @binding(3) var<storage, read> value5: vec4<f32>;";
const vertex = shader(1, "vertex", [constant(0, 5, 64, 3)], vs);
{
  const { send, calls } = await fixture();
  send(vertex, shader(2, "fragment", [constant(1, 5, 16, 3)], fs), pipeline(2),
    [1, 9, 131072, 0], begin, bind(0, 5, 9, 0), bind(1, 5, 9, 0), draw, draw,
    bind(0, 5, 9, 64), draw, bind(1, 5, 9, 64), draw, bind(0, 5, 9, 0), draw,
    bind(1, 5, 9, 0), draw, bind(0, 5, 9, 256), draw, [28, 1], draw);
  const [a, repeat, vertexStorage, bothStorage, fragmentStorage, restored, moved, culled] = calls;
  assert.equal(calls.length, 8);
  assert.equal(a.pipeline.vertex.module.code, vs.replace("storage, read", "uniform"));
  assert.equal(a.pipeline.fragment.module.code, fs.replace("storage, read", "uniform"));
  assert.equal(resource(a, 0).buffer, resource(a, 1).buffer);
  assert.ok(resource(a, 0).buffer.usage & GPUBufferUsage.UNIFORM);
  for (const [stage, size] of [64, 16].entries()) {
    assert.deepEqual(a.groups[stage].layout.entries[0].buffer, { type: "uniform", minBindingSize: size });
    assert.equal(resource(a, stage).size, size);
    assert.equal(a.groups[stage], repeat.groups[stage]);
    assert.equal(a.groups[stage], restored.groups[stage]);
  }
  assert.deepEqual(types(vertexStorage), [storage]);
  assert.equal(vertexStorage.pipeline.vertex.module.code, vs);
  assert.equal(vertexStorage.pipeline.fragment.module, a.pipeline.fragment.module);
  assert.equal(resource(vertexStorage, 0).size, 131072 - 64);
  assert.deepEqual(types(bothStorage, 1), [storage]);
  assert.equal(bothStorage.pipeline.fragment.module.code, fs);
  assert.deepEqual(types(fragmentStorage), ["uniform"]);
  assert.deepEqual(types(fragmentStorage, 1), [storage]);
  assert.equal(a.pipeline, restored.pipeline);
  assert.equal(a.pipeline, moved.pipeline);
  assert.equal(resource(moved, 0).offset, 256);
  assert.notEqual(a.pipeline, culled.pipeline);
  send([1, 10, 256, 0], begin, bind(0, 5, 10, 0), bind(1, 5, 10, 0), draw);
  assert.equal(calls[8].pipeline, a.pipeline);
  assert.notEqual(resource(calls[8], 0).buffer, resource(a, 0).buffer);
}

// Identical buffer and offset. Only the fragment's declaration fits.
{
  const { send, calls } = await fixture({ maxUniformBufferBindingSize: 16 });
  send(vertex, shader(2, "fragment", [constant(1, 5, 16, 3)], fs), pipeline(2),
    [1, 9, 256, 0], begin, bind(0, 5, 9, 0), bind(1, 5, 9, 0), draw);
  assert.deepEqual(types(calls[0]), [storage]);
  assert.deepEqual(types(calls[0], 1), ["uniform"]);
  assert.equal(resource(calls[0], 0).buffer, resource(calls[0], 1).buffer);
}

// A legal uniform offset need not be aligned for storage.
{
  const { send, calls } = await fixture({ minUniformBufferOffsetAlignment: 64, minStorageBufferOffsetAlignment: 256 });
  send(vertex, pipeline(null), [1, 9, 128, 0], begin, bind(0, 5, 9, 64), draw);
  assert.deepEqual(types(calls[0]), ["uniform"]);
  assert.equal(resource(calls[0], 0).offset, 64);
}

// No metadata, over the device size limit, malformed size, and a stale
// declaration all stay storage. A misaligned candidate frees its slot.
{
  const { send, calls } = await fixture();
  const bindings = [undefined, 128, 3, 4, 4, 4].map((size, i) => constant(0, i, size));
  const code = bindings.map(b => `@group(0) @binding(${b.binding}) var<storage, read> ${b.name}: f32;`).join("\n");
  bindings[3].name = "other";
  send(shader(1, "vertex", bindings, code), pipeline(null), [1, 9, 512, 0], begin,
    bindings.map(b => bind(0, b.index, 9, 0)), draw, bind(0, 4, 9, 64), draw);
  assert.deepEqual(types(calls[0]), [storage, storage, storage, storage, "uniform", storage]);
  assert.deepEqual(types(calls[1]), [storage, storage, storage, storage, storage, "uniform"]);
  assert.equal(resource(calls[1], 0, 5).size, 4);
  assert.equal(calls[1].pipeline.vertex.module.code, code.replace("storage, read> value5", "uniform> value5"));
}

for (const limits of [{ maxUniformBuffersPerShaderStage: 0 }, { minUniformBufferOffsetAlignment: undefined }]) {
  const { send, calls } = await fixture(limits);
  send(vertex, pipeline(null), [1, 9, 256, 0], begin, bind(0, 5, 9, 0), draw);
  assert.equal(calls[0].pipeline.vertex.module.code, vs);
  assert.deepEqual(types(calls[0]), [storage]);
}

// Evict a shared shader variant through a different pipeline. An existing
// layout still owns its compiled pipeline, even after module eviction.
{
  const { send, calls, modules } = await fixture({ maxUniformBuffersPerShaderStage: 4 });
  const bindings = Array.from({ length: 4 }, (_, i) => constant(0, i, 4));
  const code = bindings.map(b => `@group(0) @binding(${b.binding}) var<storage, read> ${b.name}: f32;`).join("\n");
  const use = mask => [bindings.map(b => bind(0, b.index, 9, mask & (1 << b.index) ? 0 : 64)), draw];
  send(shader(1, "vertex", bindings, code), pipeline(null), pipeline(null, 4), [1, 9, 512, 0], begin, use(0),
    [22, 4], Array.from({ length: 9 }, (_, i) => use(i + 1)), [22, 3], use(0));
  assert.equal(calls[0].pipeline, calls[10].pipeline);
  assert.equal(modules.length, 10);
  send(begin, [22, 4], use(1));
  assert.notEqual(calls[1].pipeline, calls[11].pipeline);
  assert.deepEqual(types(calls[11]), ["uniform", storage, storage, storage]);
}

// Touch the oldest layout and its module (via a second pipeline). Adding
// a ninth mask evicts mask 1 instead of the recently used mask 0.
{
  const { send, calls } = await fixture({ maxUniformBuffersPerShaderStage: 4 });
  const bindings = Array.from({ length: 4 }, (_, i) => constant(0, i, 4));
  const code = bindings.map(b => `@group(0) @binding(${b.binding}) var<storage, read> ${b.name}: f32;`).join("\n");
  const use = mask => [bindings.map(b => bind(0, b.index, 9, mask & (1 << b.index) ? 0 : 64)), draw];
  send(shader(1, "vertex", bindings, code), pipeline(null), pipeline(null, 4), [1, 9, 512, 0], begin,
    Array.from({ length: 8 }, (_, i) => use(i)), use(0), [22, 4], use(0), [22, 3], use(8), use(0), use(1));
  assert.equal(calls[0].pipeline, calls[11].pipeline);
  assert.equal(calls[0].pipeline.vertex.module, calls[9].pipeline.vertex.module);
  assert.notEqual(calls[1].pipeline, calls[12].pipeline);
  assert.notEqual(calls[1].pipeline.vertex.module, calls[12].pipeline.vertex.module);
}

// Keep one hot state while a second changes every frame. At 129 distinct
// states the first cold one is gone, but the second is still cached.
for (const compute of [false, true]) {
  const { send, calls } = await fixture();
  const bias = n => [35, new Int32Array(new Float32Array([n]).buffer)[0], 0, 0];
  const frame = n => compute
    ? [[40, 41, 3], bind(2, 5, 9, 0), dispatch(1), dispatch(n + 1)]
    : [begin, bind(0, 5, 9, 0), draw, bias(n), draw];
  send(compute ? [shader(1, "kernel", [constant(0, 5, 64, 3)], vs), [8, 3, 1]]
    : [vertex, pipeline(null, 3, 252)], [1, 9, 256, 0]);
  for (let i = 1; i <= 128; ++i) send(frame(i));
  send(frame(2));
  send(frame(1));
  assert.equal(calls[0].pipeline, calls[256].pipeline);
  assert.equal(calls[3].pipeline, calls[257].pipeline);
  assert.notEqual(calls[1].pipeline, calls[259].pipeline);
}

// The grid is in group 1 but consumes the same kernel-stage budget.
// The final 8 bytes occupy a zero-padded slot. Offset 512 is beyond it,
// even though the reused GPU buffer has ample spare capacity.
{
  const { send, calls } = await fixture({ maxUniformBuffersPerShaderStage: 2 });
  const grid = { group: 1, binding: 0, index: -1, name: "_isomer_grid", kind: "grid" };
  const code = `@group(0) @binding(0) var<storage, read> value0: vec4<f32>;
@group(0) @binding(1) var<storage, read> value1: f32;
@group(1) @binding(0) var<uniform> _isomer_grid: vec3<u32>;`;
  send([11, new Uint8Array(508).fill(255)]);
  send(shader(1, "kernel", [constant(0, 0, 16), constant(0, 1, 4), grid], code), [8, 3, 1],
    [11, new Uint8Array(264).fill(7)], [40, 41, 3], bind(2, 0, -2, 256), bind(2, 1, -2, 0),
    dispatch(8), bind(2, 0, -2, 512), dispatch(8), bind(2, 0, -2, 0), dispatch(8), dispatch(4));
  assert.deepEqual(types(calls[0]), ["uniform", storage]);
  assert.deepEqual(types(calls[1]), [storage, "uniform"]);
  const arena = resource(calls[0], 0).buffer.bytes;
  assert.deepEqual(arena.slice(0, 264), new Uint8Array(264).fill(7));
  assert.deepEqual(arena.slice(264, 512), new Uint8Array(248));
  assert.equal(resource(calls[0], 0).offset, 256);
  assert.equal(resource(calls[0], 0).size, 16);
  assert.equal(resource(calls[0], 1).size, 16);
  assert.equal(resource(calls[1], 1).offset, 256);
  assert.equal(calls[0].pipeline, calls[2].pipeline);
  assert.notEqual(calls[0].pipeline, calls[3].pipeline);
  assert.equal(calls[3].pipeline.compute.constants._isomer_wg_x, 4);
}

// A replacement can use the same IDs and shader source. Only the surviving
// independent host should keep its existing pipeline, layout and arena.
for (const lost of [true, false]) {
  const bridge = testBridge();
  const pending = [];
  function compilationInfo() {
    const info = deferred();
    pending.push(info);
    return info.promise;
  }
  const eager = shader(4, "vertex", [constant(0, 5, undefined, 3)], vs);
  const frame = [begin, bind(0, 5, -2, 0), draw];
  const scene = value => [vertex, pipeline(null), [11, new Uint8Array(64).fill(value)], frame];
  const first = await fixture({}, bridge, compilationInfo);
  const peer = await fixture({ maxUniformBuffersPerShaderStage: 0 });
  first.send(eager, scene(1));
  peer.send(scene(2));
  assert.deepEqual(types(first.calls[0]), ["uniform"]);
  assert.deepEqual(types(peer.calls[0]), [storage]);
  assert.equal(pending.length, 2);
  if (lost) {
    first.lose({ reason: "unknown" });
    await Promise.resolve();
    assert(first.host.stopped);
  }
  const next = await fixture({}, bridge, compilationInfo);
  assert(first.host.stopped);
  next.send(eager, scene(3));
  assert.equal(pending.length, 4);
  const a = first.calls[0], b = next.calls[0];
  assert.deepEqual(types(b), ["uniform"]);
  assert.notEqual(a.pipeline.vertex.module, b.pipeline.vertex.module);
  assert.notEqual(a.pipeline, b.pipeline);
  assert.notEqual(a.groups[0].layout, b.groups[0].layout);
  assert.notEqual(resource(a, 0).buffer, resource(b, 0).buffer);

  // Resolve both eager and lazy diagnostics after retirement. Only the
  // replacement's live diagnostics should be reported.
  const warnings = [], warn = console.warn;
  console.warn = (_, message) => warnings.push(message);
  try {
    if (!lost) first.lose({ reason: "destroyed" });
    const error = message => ({ messages: [{ type: "error", lineNum: 4, linePos: 2, message }] });
    pending[0].resolve(error("old"));
    pending[1].reject(new Error("old rejection"));
    pending[2].resolve(error("live"));
    pending[3].reject(new Error("live rejection"));
    await Promise.resolve();
    assert.deepEqual(warnings, ["main: 4:2 live", "live rejection"]);
  } finally {
    console.warn = warn;
  }
  first.send(frame);
  peer.send(frame);
  next.send(frame);
  assert.equal(first.calls.length, 1);
  for (const [instance, value] of [[peer, 2], [next, 3]]) {
    const [before, after] = instance.calls;
    assert.equal(before.pipeline, after.pipeline);
    assert.equal(before.groups[0].layout, after.groups[0].layout);
    assert.equal(resource(before, 0).buffer, resource(after, 0).buffer);
    assert.equal(resource(after, 0).buffer.bytes[0], value);
    instance.host.disconnect();
  }
}
