# SwiftUI's macros

Since the iOS 27 SDK, Apple's SwiftUI declares `@State` and `@Entry` as
macros, implemented by Xcode's `SwiftUIMacros` plugin. Isomer's SwiftUI
declares them the same way (`shared/swift_ui_core/Macros.swift`), and
`//swift_ui_macros:SwiftUIMacros` implements them. Its module name is
`IsomerSwiftUIMacros` so the compiler can load it alongside the SDK's
`SwiftUIMacros` when building Apple apps on Linux. The Xcode comparison
target uses the SDK name because it expands Apple's declarations.

## How the plugin works

The plugin is built for the host, as swift_ffi's is. Every library that
compiles the SwiftUI core lists it in `plugins`
(`swift_ui_macros/defs.bzl`), and rules_swift then loads it for every
module that depends on one.

Its expansions are Apple's, learned only black-box: small views were
compiled against Apple's SwiftUI and the compiler printed the expansions
(`-Xfrontend -dump-macro-expansions`). Apple's plugin was not opened.

The @State part comes from the clean-room plugin in
AttilaTheFun/rules_applecross (`tools/apple_tools/swiftui_macros`,
Apache 2.0), with observers added. @Entry is new.

The expansions use the app's spelling, `SwiftUI`. On Apple, compiled
features map that name to the host-built `IsomerSwiftUICore`. On other
platforms the `SwiftUI` façade re-exports the core. Portable SDK sources
use `@_PlainState` internally so they can import modules by their real names.

If you load the plugin manually for a prebuilt Isomer module, update
`-load-plugin-executable <path>#SwiftUIMacros` to
`-load-plugin-executable <path>#IsomerSwiftUIMacros`. Use a plugin built
with the same module name as the module's `#externalMacro` declarations.
Bazel and SwiftPM select it automatically.

| Macro | Notes |
| --- | --- |
| `@State`, `@State(initialValue:)`, `@State(wrappedValue:)` | A private state with an initial value is stored as `LazyState`, its value made once, when the view is first installed. Other states are stored as `State`. `willSet` and `didSet` run as closures around the write, with the old value read first when `didSet` uses it. |
| `_StatePropertyWrapperStorage`, `_StateInitialStoredValue`, `_StateProjectedValue`, `_PropertyWrapperProjectedValue` | The helpers the `@State` expansion uses. |
| `@Entry` | Works in `EnvironmentValues`, `Transaction`, `ContainerValues` and `FocusedValues`. Isomer has keys for `EnvironmentValues` only so far. A default made by a call gets Apple's `_typeCheck`, and a class default gets its warning. A closure-typed entry gets Apple's warning. |
| `__EntryDefaultValue`, `_SwiftUIEntryTypeCheck` | The helpers the `@Entry` expansion uses. |

Not implemented:
- `@Animatable` and `@AnimatableIgnored`: Isomer has no `Animatable` yet.
- `_EntryDefaultValue`.
- `_SwiftUIState`.
- `#Preview` and `@Previewable`.

## The storage behind them

`State` and `LazyState` are stored as Apple's are (State.swift). A `State`
holds its value inline and an optional reference to its location; a
`LazyState` holds the closure that makes its value (or the value) and the
same reference. Making a view's value allocates nothing for its states.

- **The location** (`_StateLocation`) is the one object a state costs: made
  once, when its view is first connected, kept by the runtime for as long
  as the view lives, and shared by every binding to the state.
- **Connecting** writes each location into the runtime's own copy of the
  view, found by the view type's layout (DynamicPropertyLayout.swift),
  before `body` runs on that copy (`_connectedBody`). The view's value as
  given is left unconnected: the reuse checks compare it with the next
  frame's, and compare a state by its location.
- **`$state`** is a binding to the location itself, with no closures.
- **An app's and a scene's** properties are connected once, as the app is
  installed, under the place `app`.

## Where the macros are declared

The macros are declared only by **Swift 6.4 and later**:
`#if compiler(>=6.4)`.
- **Why:** Apple's expansion gives a private `@State` a private property
  with an init accessor. Swift 6.3.2 then made the view's memberwise
  initializer private, so `Foo(x: 1)` became inaccessible. Swift 6.4 does
  not.
- **Apple platforms:** builds use Xcode's 6.4, so they have the macros.
  That includes the apps compiled against Isomer
  (`storybook_isomer_ios_application`) and the hosted cores.
- **Other platforms:** wasm, Android, Linux and Windows build with
  swift.org 6.4.2 since 0.41, so they have the macros too. Until then they
  built with 6.3.2, where `@State` was the property wrapper alone.

`wasm/libraries/hot_swift_ui` never declares them
(`-DISOMER_NO_SWIFTUI_MACROS`). It is the SwiftUI Shaker's compilers
build against, in a browser or on an iPhone, and no compiler plugin can run
there. A `wasm_sdk_bundle` of the whole SwiftUI for such a compiler leaves
them out with `swiftui_macros = False`.

## Checks

- `bazel test //swift_ui_macros:tests` checks the expansions as swift-syntax
  lays them out.
- `swift_ui_macros/compare_with_xcode.sh` compiles `swift_ui_macros/probes/`
  against Apple's SwiftUI twice:
  - **With Apple's plugin, and with ours** (built to name `SwiftUICore`).
  - **Then compares** what the compiler prints.
  - **All seven are identical**, whitespace included: `StateBasics`,
    `StateVariants`, `Observers`, `ObserversMultiline`, `ObserversEdges`,
    `Entry` and `EntryDefaults`.
  - **How the observer probes came to match** (from rules_applecross#84,
    where the same plugin is kept): every line of the setter carries its
    own indentation, which the expansion's formatter keeps.
    - An observer's first body line goes at 4 when its closure is the
      setter's first statement, otherwise at 8.
    - Later lines keep their place in the source, relative to the first.
    - Each closure ends at 8.
  - **How `@Entry` came to match:** it is laid out by hand with its
    formatter off (`formatMode = .disabled`), so a default such as `{}` is
    kept as written.
- `//tests/renderer:mock_renderer_test`'s `checkStateMacro` checks two
  things:
  - a private state's initial value is made once, under 6.4;
  - `didSet` runs after the write.
