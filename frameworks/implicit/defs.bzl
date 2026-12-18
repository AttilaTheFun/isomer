"""`implicit_frameworks`: Isomer's frameworks as a Swift toolchain's implicit
dependencies (docs/hermetic_toolchains.md, "Isomer's frameworks without a
dependency").

The Android and web Swift toolchains an application registers name
`@isomer//:implicit_frameworks` as their `implicit_deps` (rules_swift's
`swift.android_sdk(implicit_deps = …)` and `swift.wasm_sdk(implicit_deps =
…)`), so every Swift library built for Android or the web sees SwiftUI and
the frameworks beside it as it sees Foundation: the way Apple's SDK supplies
them, with no dependency named.

Isomer's frameworks are Swift libraries built with that toolchain, so they
can't depend on it in the configuration they supply it in: SwiftUI's
toolchain would then depend on SwiftUI. They are reached through
`one_configuration` (foundation/defs.bzl), which on Android and the web
builds them with rules_swift's `swift.no_toolchain_implicit_deps` feature on
for the whole configuration (`//frameworks/implicit:building`); there the toolchain's
implicit frameworks are none, so the toolchain built for them carries none.
The application's own references to them (`@isomer//:swift_ui`) go through the
same `one_configuration`, so the explicit and implicit dependencies are one
build of each framework, linked once.

This rule needs no Swift toolchain of its own (a `swift_library_group` would,
and would be a cycle): it forwards its dependencies' Swift and C providers,
merged.
"""

load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_swift//swift:providers.bzl", "SwiftInfo")

def _implicit_frameworks_impl(ctx):
    merged = cc_common.merge_cc_infos(
        cc_infos = [dep[CcInfo] for dep in ctx.attr.deps if CcInfo in dep],
    )
    return [
        DefaultInfo(),
        # What compiling against them needs (their modules and headers), not
        # what linking them needs: Swift libraries link whole (alwayslink),
        # so their objects in every Android binary would bring SwiftUI's
        # `App.main` and its host entry point into binaries that never import
        # SwiftUI. The application links them through its own dependency on
        # Isomer (isomer_android_library), as an Apple app links the SDK's
        # frameworks it uses.
        CcInfo(compilation_context = merged.compilation_context),
        SwiftInfo(
            swift_infos = [dep[SwiftInfo] for dep in ctx.attr.deps if SwiftInfo in dep],
        ),
    ]

implicit_frameworks = rule(
    implementation = _implicit_frameworks_impl,
    attrs = {
        "deps": attr.label_list(providers = [[SwiftInfo], [CcInfo]]),
    },
    doc = "Forwards `deps`' Swift providers and C compilation contexts (not their linking), merged, needing no Swift toolchain.",
)
