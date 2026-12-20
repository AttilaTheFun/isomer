// IsomerSwiftUIMacros implements the macros in shared/swift_ui_core/Macros.swift.
// Only the Xcode comparison target builds these types as SwiftUIMacros.

import SwiftCompilerPlugin
import SwiftSyntaxMacros

@main
struct SwiftUIMacrosPlugin: CompilerPlugin {
    let providingMacros: [any Macro.Type] = [
        StateMacro.self,
        StatePropertyWrapperStorageMacro.self,
        StateProjectedValueMacro.self,
        StateInitialStoredValueMacro.self,
        ProjectedValueMacro.self,
        EntryMacro.self,
        EntryDefaultValueMacro.self,
        EntryTypeCheckMacro.self,
        EntryTypeCheckClassMacro.self,
    ]
}
