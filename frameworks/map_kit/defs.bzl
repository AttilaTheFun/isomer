"""Name-only module labels for Swift cross-import overlays.

The toolchain builds the labels before any client. Depending on SwiftUI
itself here would cycle through its host macro plugin. The overlay rule
takes the module names separately, so these labels need only supply SwiftInfo.
"""

load("@rules_swift//swift:providers.bzl", "SwiftInfo")

def _module_name_impl(_ctx):
    return [SwiftInfo()]

module_name = rule(
    implementation = _module_name_impl,
    doc = "An empty SwiftInfo for a module named by the overlay rule.",
)
