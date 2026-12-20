# Calling Swift from C++ on wasm

Swift's C++ interoperability works both ways with Isomer's wasm SDKs
(isomer-6.4.2.x): Swift calling C++ (a C++ header imported as a module), and C++
calling Swift ("reverse" interop: a Swift module's generated header, its
functions and types in a C++ namespace named after the module). Both build for
`wasm32-unknown-wasip1` (the plain and -i18n SDKs) and
`wasm32-unknown-wasip1-threads` (the threads SDK).
`examples//isomer/tests/wasm_reverse_cxx` checks it on both targets, run in
headless Chrome, with each pull request.

## The build

```starlark
load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("@rules_swift//swift:swift.bzl", "swift_binary", "swift_interop_hint", "swift_library")
load("@isomer//tools/platforms:transition.bzl", "transition_binary")

# Swift for C++: C++ interop on, and the generated header written.
swift_library(
    name = "geometry",
    srcs = ["Geometry.swift"],
    copts = ["-cxx-interoperability-mode=default"],
    generated_header_name = "Geometry-Swift.h",
    generates_header = True,
    module_name = "Geometry",
)

# C++ calling Swift.
cc_library(
    name = "renderer",
    srcs = ["Renderer.cpp"],
    hdrs = ["Renderer.h"],
    aspect_hints = [":renderer_module"],
    copts = ["-std=c++17", "-fno-exceptions"],  # the plain SDKs: no C++ exceptions
    deps = [
        ":geometry",
        "@isomer//swift_ffi/rules:swift_to_cxx",  # SDKs before isomer-6.4.2.11 only (below)
    ],
)

# Swift calling that C++ in turn (forward interop): optional.
swift_interop_hint(name = "renderer_module", module_name = "Renderer")

swift_binary(
    name = "app",
    srcs = ["main.swift"],
    copts = ["-cxx-interoperability-mode=default"],
    deps = [":renderer"],
)

transition_binary(
    name = "app_wasm",
    binary = ":app",
    platform = "@isomer//tools/platforms:wasm32",  # or @isomer//swift_ffi/rules:wasm32-wasip1-threads
)
```

```swift
// Geometry.swift
public func area(width: Int, height: Int) -> Int { width * height }

public struct Size {
    public var width: Double, height: Double
    public init(width: Double, height: Double) { self.width = width; self.height = height }
    public var area: Double { width * height }
    public func scaled(by factor: Double) -> Size { Size(width: width * factor, height: height * factor) }
}

public final class Counter {
    public private(set) var value = 0
    public init() {}
    public func increment(by amount: Int) { value += amount }
}
```

```cpp
// Renderer.cpp
#include "path/to/package/Geometry-Swift.h"  // by its path in the workspace

int draw() {
    int a = Geometry::area(3, 4);                         // a function
    auto size = Geometry::Size::init(2.0, 3.0);           // init(width:height:)
    double scaledArea = size.scaled(2.0).getArea();       // a method, a property
    auto counter = Geometry::Counter::init();             // a class: retained and released
    counter.increment(2);                                 // like a shared_ptr
    swift::String name("wasm");                           // Swift's String
    std::string text = (std::string)Geometry::greeting(name);
    // ...
}
```

- **The generated header is included by its workspace path**
  (`<package>/<generated_header_name>`): the `swift_library`'s `CcInfo` carries
  it, and the output tree's root is on the include path.
- **The swiftToCxx headers:** the generated header includes
  `<swiftToCxx/_SwiftCxxInteroperability.h>`, which comes with the Swift
  toolchain (`usr/lib/swift/swiftToCxx`). A host build finds it beside its
  clang's resource directory; a wasm build's clang takes its resource
  directory from the SDK. Isomer's wasm SDKs carry the headers from
  isomer-6.4.2.11, where that path finds them, so nothing more is needed.
  With an older SDK the include fails ("unknown type name
  'SWIFT_PRIVATE_ATTR'"): add `@isomer//swift_ffi/rules:swift_to_cxx`, which
  finds the toolchain's copy among the wasm cc toolchain's files and puts it on
  the include path (nothing where the toolchain has none).
- **Names in C++:** a type's initializers are `T::init(…)`; a property is
  `getName()` (and `setName(…)` when it can be set), except a `Bool` named
  `is…`, which keeps its name (`isLeading()`); argument labels are dropped
  (`size.scaled(2.0)`).

## What crosses, and what doesn't

Checked on both wasm targets (`wasm_reverse_cxx`'s checks):

| Swift | In C++ |
| --- | --- |
| Functions, `public` | `Module::function(…)` |
| Structs | value types: `init`, properties, methods; copied as Swift copies them |
| Classes (`final`) | reference counted handles: a copy retains, the destructor releases |
| Enums without payloads | `Module::E::caseName()`, and `switch` over the value |
| Enums with payloads | `E::caseName(payload)`, `isCaseName()`, `getCaseName()` |
| `String`, `[T]`, `T?` | `swift::String` (from a C string; `(std::string)` converts), `swift::Array<T>` (`init()`, `append`), `swift::Optional<T>` (`isSome()`, `getUnsafelyUnwrapped()`) |
| `std.string` and other C++ types in a Swift signature | the C++ type itself (the CxxStdlib overlay is needed on the Swift side: below) |

Left out of the header, which says why in a comment (`// Unavailable in
C++: …`), so C++ can't call them:

- **`async` functions** ("async global function … can not be exposed to C++").
  Call them from a synchronous Swift function that starts a `Task`, and hand
  the result back through a C++ callback the Swift side stores.
- **Throwing functions** ("can not yet be represented in C++ as it may throw an
  error"). Wrap them in a Swift function that returns an optional or a result
  enum.
- **Main-actor (and other actor-isolated) functions** ("actor-isolated global
  function … can not be exposed to C++"). Expose a `nonisolated` wrapper; it
  runs on the calling thread.
- **Closure parameters** ("Parameter … of type '(Int) -> Int' is not
  representable in C++"). Pass a C function pointer and a context, or let C++
  hold a Swift object whose method Swift calls.

## C++ exceptions and the CxxStdlib overlay

- **The plain and -i18n wasm SDKs have no C++ exception runtime.** C++ that
  throws compiles, but the link fails (`undefined symbol:
  __cxa_allocate_exception`, `__cxa_throw`). Compile it with `-fno-exceptions`,
  or register a `…_wasm-exceptions` SDK (README, "Isomer's Swift SDKs") or
  build for the threads SDK, which have WebAssembly exceptions. The generated
  header itself throws nothing and needs no exceptions.
- **`String` to `std.string` and back on the Swift side** (`std.string("…")`,
  `String(cxxString)`) is the CxxStdlib overlay's: in the threads SDK and the
  `…_wasm-exceptions` SDKs, not in the plain and -i18n ones. There,
  `import CxxStdlib` and `std.string` as a type still work (`s.size()`), but
  the conversions don't compile ("no exact matches in call to initializer").
  On the C++ side `swift::String` converts to `std::string` with every SDK.

## Threads (the threads SDK)

Swift called from C++ threads works (the check calls Swift from two
`std::thread`s at once, 2,000 calls, sharing one class instance): Swift's
reference counts are atomic there, and the generated thunks are plain calls.
What Swift doesn't check from C++ is isolation: the actor-isolated functions
are left out for that reason, and a `nonisolated` wrapper over main-actor state
is as unsafe from a C++ thread as an `@unchecked Sendable` type would be. The
plain and -i18n SDKs have no threads.

## Reverse interop or a C ABI

Isomer's own metal-cpp (docs/metal_cpp.md) is C++ headers over a C ABI
(`metal/cpp/c/IsomerMetalC.h`) that Swift implements with `@_cdecl`, rather than
C++ calling a generated Swift header. That is the better choice when:

- **the C++ is a library others build:** a C ABI is stable across Swift
  versions and compiler settings, while a generated header is tied to the
  compiler that wrote it (its thunks call Swift's mangled symbols, and its
  `swiftToCxx` headers are that toolchain's);
- **the C++ side must build without Swift's interop flags:** reverse interop
  needs the Swift module built with `-cxx-interoperability-mode=default`, which
  changes how that module imports every C and C++ header, and its clients
  must then be built with it too;
- **the headers must match another API exactly** (metal-cpp's `NS::` and
  `MTL::` classes, ownership and signatures), so the same C++ source builds
  against Apple's metal-cpp: the C++ surface is written by hand, the C ABI is
  only its backend;
- **the code crosses a module boundary at run time** (a side module, a
  reactor's host): only C functions are a contract both sides can link
  against separately.

Reverse interop is the better choice for an app's own C++ calling the app's
own Swift, built together: no hand-written C layer, Swift's structs, classes,
enums and strings used directly. A renderer in C++ over metal-cpp, inside a
Swift app, can use both: metal-cpp's headers for Metal, and a generated header
for the app's Swift (its state, its callbacks into the UI). Natively (Apple's
platforms, Linux, Windows), swift_ffi's `cc_swift_library` is a third way: it
generates idiomatic C++ (RAII wrappers, `std::function` closures) over a C
ABI for an annotated Swift module (docs/swift_ffi/structure.md).
