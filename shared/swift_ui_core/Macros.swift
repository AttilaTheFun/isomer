// SwiftUI's macros, declared as Apple's SwiftUI declares them since the iOS
// 27 SDK: `@State` is a macro (State.swift's property wrapper stays, for
// `State(initialValue:)` and code that names the type), and so is `@Entry`.
// The Bazel target //swift_ui_macros:SwiftUIMacros provides the module
// IsomerSwiftUIMacros. Its expansions use the app's spelling, SwiftUI.
// The distinct plugin name lets an Apple toolchain supply SwiftUIMacros
// for native views in the same build.
//
// Declared only by Swift 6.4 and later. Apple's expansion of a private
// `@State` adds a private property with an init accessor, which before 6.4
// made the view's memberwise initializer private (`Foo(x: 1)` inaccessible).
// Every platform's build has them since 0.41 (swift.org's 6.4.2 off Apple,
// Xcode's 6.4 on it); until then wasm, Android, Linux and Windows built with
// 6.3.2, where `@State` was the property wrapper alone.
//
// ISOMER_NO_SWIFTUI_MACROS leaves them out too, from the SwiftUI the
// Playground's compilers build against (wasm/libraries/hot_swift_ui): in a
// browser or on an iPhone no compiler plugin can run, and `@State` as the
// property wrapper alone means the same.

#if compiler(>=6.4) && !ISOMER_NO_SWIFTUI_MACROS

@attached(accessor, names: named(init), named(get), named(set)) @attached(peer, names: prefixed(`_`), prefixed(__), prefixed(`$`))
public macro State() = #externalMacro(module: "IsomerSwiftUIMacros", type: "StateMacro")

@attached(accessor, names: named(init), named(get), named(set)) @attached(peer, names: prefixed(`_`), prefixed(__), prefixed(`$`))
public macro State<Value>(initialValue: Value) = #externalMacro(module: "IsomerSwiftUIMacros", type: "StateMacro")

@attached(accessor, names: named(init), named(get), named(set)) @attached(peer, names: prefixed(`_`), prefixed(__), prefixed(`$`))
public macro State<Value>(wrappedValue: Value) = #externalMacro(module: "IsomerSwiftUIMacros", type: "StateMacro")

@attached(accessor, names: named(init), named(get), named(set))
public macro _StatePropertyWrapperStorage(initialValue: String) = #externalMacro(module: "IsomerSwiftUIMacros", type: "StatePropertyWrapperStorageMacro")

@attached(accessor, names: named(init), named(get), named(set))
public macro _StatePropertyWrapperStorage() = #externalMacro(module: "IsomerSwiftUIMacros", type: "StatePropertyWrapperStorageMacro")

@attached(accessor, names: named(get))
public macro _StateInitialStoredValue(_ initialValue: String) = #externalMacro(module: "IsomerSwiftUIMacros", type: "StateInitialStoredValueMacro")

@attached(accessor, names: named(get))
public macro _StateProjectedValue() = #externalMacro(module: "IsomerSwiftUIMacros", type: "StateProjectedValueMacro")

@attached(accessor, names: named(get))
public macro _PropertyWrapperProjectedValue() = #externalMacro(module: "IsomerSwiftUIMacros", type: "ProjectedValueMacro")

@attached(accessor) @attached(peer, names: prefixed(__Key_))
public macro Entry() = #externalMacro(module: "IsomerSwiftUIMacros", type: "EntryMacro")

@attached(accessor)
public macro __EntryDefaultValue() = #externalMacro(module: "IsomerSwiftUIMacros", type: "EntryDefaultValueMacro")

@freestanding(expression)
public macro _SwiftUIEntryTypeCheck<T>(_ type: T.Type, macroName: String, propertyName: String) -> Void = #externalMacro(module: "IsomerSwiftUIMacros", type: "EntryTypeCheckMacro")

@freestanding(expression)
public macro _SwiftUIEntryTypeCheck<T>(_ type: T.Type, macroName: String, propertyName: String) -> Void = #externalMacro(module: "IsomerSwiftUIMacros", type: "EntryTypeCheckClassMacro") where T: AnyObject

@freestanding(expression)
public macro _SwiftUIEntryTypeCheck<T>(_ type: Optional<T>.Type, macroName: String, propertyName: String) -> Void = #externalMacro(module: "IsomerSwiftUIMacros", type: "EntryTypeCheckClassMacro") where T: AnyObject

#endif
