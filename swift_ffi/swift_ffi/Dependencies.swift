// The dependency-injection story (docs/wasm_di.md): a host embeds a bridged
// feature and injects services keyed by an @ExportedEnum; the guest looks
// them up through this module-neutral API. A host injects an instance
// (`any Counter`) or a factory closure (`() -> any Counter`, constructing the
// service where the guest first asks), so a lookup reads both shapes:
//
//     let key = GreeterDependencyKey.counter
//     if let counter = (dependencies[key] as? () -> any Counter)?()
//         ?? dependencies[key] as? any Counter {
//         counter.increment()
//     }
//
// In-process (compiled) embeddings install real instances or factories with
// `installDependencies`. Wasm reactors resolve through the fixed
// `swift_ffi.dependency_get` import instead: the host answers with the
// interface's registry key + a foreign id, and the proxy factory that
// `swift_ffi_[ns_]register_<Interface>` (a macro-expanded export the host's
// generated loader calls at setup) registered for that key constructs a
// typed dispatcher-backed proxy.

import SwiftABI

/// The guest-side dependency dictionary, keyed by any String-raw-value key
/// (typically an `@ExportedEnum`).
public struct SwiftFFIDependencies {
    /// Creates the (stateless) dictionary facade; use the shared
    /// `dependencies` global instead of constructing your own.
    public init() {}

    /// Resolves the dependency installed under `key` (any String-raw enum —
    /// typically an `@ExportedEnum`), or nil when the host injected nothing
    /// for it. Cast the result to the shapes a host may inject, e.g.
    /// `(dependencies[Key.foo] as? () -> any FooService)?() ?? dependencies[Key.foo] as? any FooService`.
    /// A factory is called on every lookup: a caller that wants one instance
    /// keeps what it got (a `static let`, say).
    public subscript(key: some RawRepresentable<String>) -> Any? {
        if let resolver = swiftFFIDependencyResolver {
            return resolver(key.rawValue)
        }
        #if os(WASI)
        return swiftFFIWasmResolve(key.rawValue)
        #else
        return nil
        #endif
    }
}

/// An in-process resolver (compiled embeddings). When nil, wasm reactors
/// fall through to the `dependency_get` import; everywhere else lookups
/// resolve to nil.
public nonisolated(unsafe) var swiftFFIDependencyResolver: ((String) -> Any?)?

/// In-process injection for compiled embeddings, where the host and the
/// feature share one process (no reactor, no proxies): the host installs its
/// dictionary before the feature's first resolution, keyed by the same
/// String-raw enum the guest resolves with. Each value is an `@ExportedInterface`
/// instance (`any P`) or a factory closure of one (`() -> any P`). Wasm hosts
/// inject through the `dependency_get` import instead and never call this.
public func installDependencies<Key: RawRepresentable<String> & Hashable>(
    _ entries: [Key: Any]
) {
    let byRawValue = Dictionary(uniqueKeysWithValues: entries.map { ($0.key.rawValue, $0.value) })
    // Installs ACCUMULATE: a host installs its core table and then optional
    // services (an image picker, device motion, preferences) in separate
    // calls; the newest entry for a key wins, earlier tables stay reachable.
    let previous = swiftFFIDependencyResolver
    swiftFFIDependencyResolver = { key in byRawValue[key] ?? previous?(key) }
}

/// The dependencies the embedding host injected.
public nonisolated(unsafe) let dependencies = SwiftFFIDependencies()

// MARK: - The wasm proxy-factory registry

/// Constructs a typed dispatcher-backed proxy for one `@ExportedInterface`:
/// `instance` yields `any P`, `factory` a closure `() -> any P` answering
/// the proxy (both erased to `Any` for the registry — the closures carry the
/// real types, so consumer casts like `as? () -> any P` succeed).
public struct SwiftFFIDependencyFactory {
    let instance: (any SwiftFFIDispatcher) -> Any
    let factory: (any SwiftFFIDispatcher) -> Any

    public init(
        instance: @escaping (any SwiftFFIDispatcher) -> Any,
        factory: @escaping (any SwiftFFIDispatcher) -> Any
    ) {
        self.instance = instance
        self.factory = factory
    }
}

private nonisolated(unsafe) var swiftFFIDependencyFactories: [String: SwiftFFIDependencyFactory] = [:]

/// Registers the proxy factory for one interface under its symbolic registry
/// key (`swift_ffi_[<ns>_]<Interface>`). Called by the macro-expanded
/// `register_<Interface>` exports — hosts invoke those at setup when they
/// inject dependencies.
public func swiftFFIRegisterDependencyFactory(
    key: String, factory: SwiftFFIDependencyFactory
) {
    swiftFFIDependencyFactories[key] = factory
}

#if os(WASI)

/// Resolves one key through the host: `dependency_get` answers with a blob
/// `.list([.bool(factory), .string(registry key), .int32(foreign id)])`
/// (packed (len << 32) | ptr, +1 via swift_ffi_alloc), matched to a
/// registered factory by the registry key. `factory` set: the guest sees a
/// factory closure (`() -> any P`); clear: the instance (`any P`).
func swiftFFIWasmResolve(_ key: String) -> Any? {
    let keyBytes = Array(key.utf8)
    let packed = keyBytes.withUnsafeBytes {
        swift_ffi_wasm_dependency_get($0.baseAddress, Int32($0.count))
    }
    guard packed != 0 else { return nil }
    let blob = SwiftFFIBridge.unpackForeignBytes(packed)
    guard case .list(let items)? = try? SwiftFFIBlob.decode(blob),
        items.count == 3,
        case .bool(let factoryFlag) = items[0],
        case .string(let registryKey) = items[1],
        case .int32(let id) = items[2],
        let factory = swiftFFIDependencyFactories[registryKey]
    else { return nil }
    let dispatcher = SwiftFFIWasmDispatcher(id: id)
    return factoryFlag ? factory.factory(dispatcher) : factory.instance(dispatcher)
}

#endif  // os(WASI)
