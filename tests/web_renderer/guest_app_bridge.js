// Stands for a page's generated bindings (app_bridge.js) in
// guest_host_test.mjs: the secure store's builder, its calls in JSON.
const text = (value) => new TextEncoder().encode(JSON.stringify(value));

export const Dependencies = {
  hTTPHost: (provide) => ({ factory: true, key: "http", dispatcher: () => text(typeof provide()) }),
  webSocketHost: (provide) => ({ factory: true, key: "socket", dispatcher: () => text(typeof provide()) }),
  secureStoreHost: (provide) => ({
    factory: true,
    key: "store",
    dispatcher(args) {
      const [method, service, key, value] = JSON.parse(new TextDecoder().decode(args));
      const answer = provide()[method](service, key, new TextEncoder().encode(value));
      return text(method === "read" ? { found: answer.found, value: new TextDecoder().decode(answer.value) } : answer);
    },
  }),
};
