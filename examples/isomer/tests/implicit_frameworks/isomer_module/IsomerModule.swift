// A library that names no dependency at all and checks, at compile time,
// that the toolchain's implicit frameworks include the Isomer module, as
// `@isomer//:swift_ui` does: `#if canImport(Isomer)` is true, with no
// dependency named. Were it false, code that guards Isomer's additions
// with it would take its fallback silently; here the build stops.
#if !canImport(Isomer)
#error("The toolchain's implicit frameworks don't include the Isomer module")
#endif

import Isomer
import SwiftUI

/// Isomer's additions, reached through the implicit frameworks alone.
public enum IsomerModuleCheck {
    public static let clipboard = Clipboard.self
}
