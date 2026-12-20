import SwiftUI

#if !ISOMER_SWIFTUI
#error("The feature must receive its own compile settings")
#endif

// The serialized interface must still name the real implementation type
// when the host reads it without the feature's aliases.
public func featureToken() -> SwiftUI.ProbeToken {
    ProbeToken.shared
}
