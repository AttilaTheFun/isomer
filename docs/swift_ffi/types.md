# The type system and C ABI

What can cross the bridge, what it looks like on each side, and the naming and
marshaling conventions the generated code follows. This is the authoritative
reference; the README carries only the summary table. See
[ownership.md](ownership.md) for the lifetime rules and
[structure.md](structure.md) for where the code implementing all of this lives.

## Bridgeable types

Values are copied at the boundary; exported interfaces cross as owned handles.

| Swift                | C ABI                      | Kotlin        | TypeScript    |
| -------------------- | -------------------------- | ------------- | ------------- |
| `Int`                | word-sized int¹            | `Long`        | `number`      |
| `Int32`              | `int32_t`                  | `Int`         | `number`      |
| `Double`             | `double`                   | `Double`      | `number`      |
| `Bool`               | `int8` (0/1)               | `Boolean`     | `boolean`     |
| `String`             | `(ptr, len)` UTF-8 / box²  | `String`      | `string`      |
| `[UInt8]`            | `(ptr, len)`               | `ByteArray`   | `Uint8Array`  |
| `Data` (Foundation)  | `(ptr, len)`³              | `ByteArray`   | `Uint8Array`  |
| closure, as a parameter⁴ | `bridge_closure *` / foreign id | function type | function |
| closure, as a return⁴ | +1 closure handle         | function type | function      |
| `@ExportedStruct`    | packed field buffer        | data class    | object        |
| exported interface   | opaque handle              | wrapper class | wrapper class |
| `Void` return        | —                          | `Unit`        | `void`        |

¹ **Swift `Int` is the platform word**: 64-bit on Android (`jlong`), 32-bit on
wasm32 (`i32` — TS `number`, no BigInt). Use `Int32` when you need a
guaranteed width. The generator and this table encode the same rule — keep
them in sync when changing either.

² A `String` *parameter* passes in as `(pointer, byteLength)` UTF-8, copied
into a `Swift.String`. A `String` *return* is a +1 box handle the consumer
drains and then releases (`string_len` / `string_copy` / `string_release`).
JNI uses `jbyteArray` in both directions.

³ `Data` crosses exactly as `[UInt8]` does: the same `.bytes` wire form, the
same consumer types (C++ `std::vector<uint8_t>`, Rust `Vec<u8>`), copied in
one bulk copy each way. It works wherever `[UInt8]` does: parameters and
returns, interface methods, struct fields, `Result` and async payloads, and
closures. Foundation is the SDK's on every platform swift_ffi builds for, so
`IsomerFFI` needs no dependency for it (FoundationEssentials where the
toolchain has it).

⁴ **Closures** over bridgeable value types (scalars, strings, bytes,
structs, enums, `Result`, the lists; generic parameters in generic exports),
throwing or not. *Into* Swift, a consumer's function (a Kotlin lambda, a C++
`std::function`, a JavaScript function) crosses as a dispatcher, as a direct
parameter of an `@ExportedFunction` or an `@escaping` parameter of an
`@ExportedInterface` method. *Out of* Swift, an exported function's returned
closure (`func makeCounter() -> (Int) -> Int`), or Swift's closure argument
to a consumer's implementation of an interface method, crosses as a +1
closure handle behind a native function that keeps the Swift closure alive
until the consumer's value goes: Kotlin a function type (its
`swiftffi.SwiftClosureHandle` released by the finalizer), C++ a
`std::function` (released with its last copy), JavaScript a function
(released by the FinalizationRegistry), C the handle with
`swift_ffi_closure_call` / `swift_ffi_closure_release`. Each call runs the
closure again: a consumer that wants a deferred, cached value wraps one in its
own lazy (Kotlin's `lazy { f() }`). A Swift throw surfaces as the consumer's
error (`SwiftError`).

The allow-list lives in two places, deliberately: per-declaration checks at
macro time (`swift_ffi_plugin_library/BridgeTypes.swift`, over the scalars in
`BridgeValueType.swift`), and the authoritative whole-module validation after
IR merge (`swift_ffi_generator_library/Generator+Validation.swift`). Macro
checks are heuristic (a capitalized identifier *might* be an exported
interface); the generator has the whole module and gives the real diagnosis.

## Effects: `throws`, `Result`, `async`

Effects bridge on free functions and on interface methods alike.

- **On free functions:** as below.
- **On a method a consumer implements** (a Kotlin object for an
  `@ExportedInterface`), the generated dispatcher answers Swift as follows:
  - `async`: a Kotlin `suspend` function, run as a coroutine; its result or
    failure resumes the Swift caller.
  - `throws`: any `Throwable` the implementation throws reaches the Swift
    caller as an `Error` carrying its message.
  - A method not declared `throws` has no way to report one. An exception
    thrown there is a crash in the generated caller, so declare `throws` on a
    method whose implementation can fail.
- **Lists**, as parameters or results, cross both ways: `[Int]`, `[Int32]`,
  `[Double]`, `[Bool]` and `[String]`, as Kotlin's `List<Long>`, `List<Int>`,
  `List<Double>`, `List<Boolean>` and `List<String>`. The generator refuses any
  other list (nested, or of structs), rather than emit one that fails at run
  time.
- **One call at a time on an instance in an async call.** An async call given
  a Swift-owned instance uses it from its own task. While that call runs, the
  consumer makes no other call on the same instance: its methods aren't
  serialised, so a call alongside the task would race it. Debug builds hold
  this. The instance counts as in flight until the task lets it go, and a call
  on it meanwhile stops with a message saying so. A `@MainActor` protocol's
  calls are serialised on the main actor already, and aren't checked.

`examples/swift_ffi/shared`'s `NameSource` exercises each, implemented in
Kotlin by the Android example.

- **`throws` / `Result<T, E>`** both bridge the same way: the C ABI grows a
  trailing `void **error_out` slot; Kotlin receives `Result<T>` (failures wrap
  the generated `SwiftError`, thrown as a pending JNI exception on Android);
  TypeScript receives a `Result` discriminated union.
- **`async`** becomes a Kotlin `suspend` function (stdlib `suspendCoroutine`
  over generated `Completion_<fn>` objects) and a TypeScript `Promise` (a
  call-id registry with per-function completion imports).
- **`async throws`** composes: a suspend/Promise of `Result`.

Two platform notes behind `async`:

- **wasm**: the glue installs `swift_task_enqueueGlobal_hook`, forwarding jobs
  through a `task_enqueue` import to a host microtask that calls the
  `task_run` export (JavaScriptKit's pattern). Timers are not wired yet, so
  `Task.sleep` has no driver.
- **Android**: Swift concurrency needs libdispatch. rules_swift's Android
  toolchain links `-ldispatch -lBlocksRuntime` itself (upstreamed in
  bazelbuild/rules_swift#1830) because autolink extraction cannot see the
  C++-object dependencies inside `libswift_Concurrency.a`. Unused symbols are
  GC'd, so this is free for code that doesn't use concurrency. No consumer or
  rule flags needed.

## Symbol naming

- **C symbols**: `swift_ffi_<module_lowercased>_<name>` for free functions;
  `swift_ffi_<m>_<Proto>_<method>` for interface methods; one `…_release` per
  interface. Runtime helpers:
  `swift_ffi_alloc` / `dealloc` / `string_len` / `string_copy` /
  `string_release`.
- **JNI symbols**: `Java_<pkg with _>_<Class>Native_<name>Raw`. The `Raw`
  suffix is camelCase-appended **without an underscore** — an underscore would
  JNI-mangle to `_1` and break the symbol match.
- **TypeScript** escapes JS reserved words in generated identifiers (a Swift
  argument label `for` becomes `for_`).

## Generated-shape constraints (do not "simplify" these)

- **Kotlin**: the externals live on an `internal object <Class>Native` whose
  members are *public*, fronted by a public `object <Class>` facade. Kotlin
  mangles the JVM names of `internal` members (`greetingRaw$module`), which
  silently breaks the `Java_*` symbol match and surfaces only at runtime as
  `UnsatisfiedLinkError`. The two-object shape is load-bearing.
- **Interface callbacks over wasm** are `@_extern(wasm)` imports in module
  `"swift_ffi"`; the reactor builds with
  `-enable-experimental-feature Extern`. The `ts` generator kind pairs with
  `swift-glue-wasm`; plain C pairs with `swift-glue-c`.

## What is rejected today

- **Closures returned from interface methods** (`func make() -> () -> Int` in
  an `@ExportedInterface`): a consumer's implementation would have to hand back
  a dispatcher that outlives the call it came from. The macro says so; return
  a closure from an `@ExportedFunction`, or take a closure parameter instead.
- **Non-`@escaping` closure parameters of interface methods**: a consumer's
  implementation receives Swift's closure as a handle it may keep, so the
  protocol must say `@escaping`.
- **Closures on async functions and methods** (parameters, and returns of
  async exports), **async closures**, **closures over interfaces** (an
  `any P` element) and **nested closures** (a closure taking or returning
  one).
- **Closures on the wasm hosts** (`swift_wasm_library`, `c_host_library`) and
  in Rust: their generators leave out functions and interface methods with
  closures and say so in a comment, as they do for generics.
- Interface-typed *returns* from consumer-implemented (foreign) interface
  implementations are rejected by the generator; every other interface
  direction works (see [ownership.md](ownership.md)).

[generics.md](generics.md) has the design history of generics and closures.
