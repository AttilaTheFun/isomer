// A GPU that draws nothing, for the run that notes what an app runs
// (first_screen.mjs): the page's Metal executor (metal/runtime) makes its
// buffers, textures and pipelines of it and hands it every pass, as in a page,
// so the app's own drawing runs. What is read back is zeros.

/** Takes any call, and is any object a call gives. */
const taking = (known = {}) => new Proxy(known, {
  get: (own, name) => name in own ? own[name] : typeof name === "symbol" || name === "then" ? undefined : () => taking(),
});

const buffer = ({ size, usage }) => taking({
  size, usage, mapAsync: async () => {}, getMappedRange: (offset = 0, length = size - offset) => new ArrayBuffer(length),
});

const texture = ({ size, format, usage, dimension = "2d", mipLevelCount = 1, sampleCount = 1 }) => {
  const [width, height = 1, depthOrArrayLayers = 1] = Array.isArray(size) ? size : [size.width, size.height, size.depthOrArrayLayers];
  return taking({ width, height, depthOrArrayLayers, format, usage, dimension, mipLevelCount, sampleCount });
};

/** `navigator.gpu`, and the constants a page has with it. */
export function standInGPU() {
  const flags = (...names) => Object.fromEntries(names.map((name, bit) => [name, 1 << bit]));
  Object.assign(globalThis, {
    GPUBufferUsage: flags("MAP_READ", "MAP_WRITE", "COPY_SRC", "COPY_DST", "INDEX", "VERTEX", "UNIFORM", "STORAGE", "INDIRECT", "QUERY_RESOLVE"),
    GPUTextureUsage: flags("COPY_SRC", "COPY_DST", "TEXTURE_BINDING", "STORAGE_BINDING", "RENDER_ATTACHMENT"),
    GPUShaderStage: flags("VERTEX", "FRAGMENT", "COMPUTE"),
    GPUMapMode: flags("READ", "WRITE"),
    GPUColorWrite: { ...flags("RED", "GREEN", "BLUE", "ALPHA"), ALL: 15 },
  });
  const device = taking({
    features: new Set(), limits: {}, lost: new Promise(() => {}),
    queue: taking({ onSubmittedWorkDone: async () => {} }),
    createBuffer: buffer, createTexture: texture, popErrorScope: async () => null,
    createShaderModule: () => ({ getCompilationInfo: async () => ({ messages: [] }) }),
  });
  return {
    getPreferredCanvasFormat: () => "bgra8unorm",
    requestAdapter: async () => ({ features: new Set(), limits: {}, info: {}, requestDevice: async () => device }),
  };
}

/** Makes `element` a canvas such a GPU presents to. */
export function asCanvas(element) {
  let format = "bgra8unorm";
  element.width ??= Math.max(1, element.clientWidth);
  element.height ??= Math.max(1, element.clientHeight);
  element.getContext = () => taking({
    configure: (options) => { format = options.format; },
    getCurrentTexture: () => texture({ size: [element.width, element.height], format }),
  });
  return element;
}
