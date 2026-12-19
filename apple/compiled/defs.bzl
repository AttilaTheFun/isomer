"""Features compiled into an Apple app against Isomer's frameworks.

    isomer_compiled_feature(
        name = "feature",
        deps = [":app"],   # the app's swift_library: `import SwiftUI` is Isomer's
    )

`deps` build in the feature's configuration (//apple/compiled:feature on,
its module mapping, the app's entry point renamed `iso_feature_main` so it
does not collide with the host app's `main`); the rule hands their linking
information (not their modules) to the host app, which drives the feature
through the iso_hot render ABI (apple/libraries/native_runtime) the way it
drives a wasm reactor. A feature's library depends on
`@isomer//:swift_ui` and `@isomer//apple/libraries/compiled_swift_ui:hot_bridge`.
"""

load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_swift//swift:swift_module_mapping.bzl", "swift_module_mapping")
load(":aliases.bzl", "FEATURE_ALIASES")

load("@rules_swift//swift:providers.bzl", "SwiftInfo")

_HOST_SETTINGS = str(Label("//apple/compiled:host_settings"))
_FEATURE = str(Label("//apple/compiled:feature"))
_MAPPING = str(Label("//apple/compiled:mapping"))
_MAPPING_FLAG = str(Label("@rules_swift//swift:module_mapping"))
_COPT = str(Label("@rules_swift//swift:copt"))

# The app's synthesized `main`, renamed: the host app has its own, and
# HotBridge calls the feature's by this name (iso_hot_start).
_ENTRY_POINT = ["-Xfrontend", "-entry-point-function-name", "-Xfrontend", "iso_feature_main"]

def _feature_transition_impl(settings, attr):
    return {
        _HOST_SETTINGS: json.encode({
            _MAPPING_FLAG: str(settings[_MAPPING_FLAG]),
            _COPT: settings[_COPT],
        }),
        _FEATURE: True,
        _MAPPING_FLAG: attr.mapping,
        _COPT: settings[_COPT] + [c for c in _ENTRY_POINT if c not in settings[_COPT]],
    }

_feature_transition = transition(
    implementation = _feature_transition_impl,
    inputs = [_COPT, _MAPPING_FLAG],
    outputs = [_FEATURE, _MAPPING_FLAG, _COPT, _HOST_SETTINGS],
)

def _isomer_compiled_feature_impl(ctx):
    return [
        DefaultInfo(files = depset(transitive = [dep[DefaultInfo].files for dep in ctx.attr.libraries])),
        # The host links the feature without importing its compile settings.
        CcInfo(linking_context = cc_common.merge_cc_infos(
            cc_infos = [dep[CcInfo] for dep in ctx.attr.libraries],
        ).linking_context),
    ]

_compiled_feature = rule(
    implementation = _isomer_compiled_feature_impl,
    attrs = {
        "mapping": attr.string(mandatory = True),
        # rules_swift's Clang module aspect follows attributes named deps.
        # Keep it from forwarding feature defines and module maps to the host.
        "libraries": attr.label_list(
            cfg = _feature_transition,
            providers = [CcInfo],
            doc = "The feature's libraries, built against Isomer's frameworks.",
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
    doc = "A feature compiled against Isomer's frameworks, linked into an Apple host app (its C linking only).",
)

def isomer_compiled_feature(name, deps, module_aliases = {}, **kwargs):
    """Link a feature whose Swift imports resolve to Isomer's frameworks.

    Args:
        name: Name of the linking target.
        deps: Swift libraries containing the feature.
        module_aliases: Additional module names to isolate when both the host
            and the feature link the same UI library. For example, mapping
            Storybook to MetalStorybook lets both sides import Storybook.
        **kwargs: Other arguments for the linking target, including visibility.
    """
    mapping = _MAPPING
    if module_aliases:
        aliases = dict(FEATURE_ALIASES)
        for source, target in module_aliases.items():
            if "IsomerFFI" in (source, target) or source in aliases or target in aliases.values() or target in module_aliases or target in FEATURE_ALIASES:
                fail("Conflicting feature module alias: {} -> {}".format(source, target))
            aliases[source] = target

        # rules_swift resolves this label from every dependency's toolchain.
        # Keep the caller's repository when the app uses Isomer externally.
        mapping_name = name + "_module_mapping"
        swift_module_mapping(
            name = mapping_name,
            aliases = aliases,
            visibility = ["//visibility:public"],
        )
        mapping = str(native.package_relative_label(":" + mapping_name))

    _compiled_feature(name = name, libraries = deps, mapping = mapping, **kwargs)

# A dependency shared across the boundary must be independent of SwiftUI.
# Restore the incoming mapping and copts exactly, including user flags that
# also occur in the entry-point options. No feature settings reach the host.
def _host_library_transition_impl(settings, _attr):
    if not settings[_HOST_SETTINGS]:
        return {}
    restored = json.decode(settings[_HOST_SETTINGS])
    restored[_HOST_SETTINGS] = ""
    restored[_FEATURE] = False
    return restored

_host_library_transition = transition(
    implementation = _host_library_transition_impl,
    inputs = [_HOST_SETTINGS],
    outputs = [_FEATURE, _MAPPING_FLAG, _COPT, _HOST_SETTINGS],
)

def _host_library_impl(ctx):
    actual = ctx.attr.actual[0]
    return [actual[p] for p in [DefaultInfo, SwiftInfo, CcInfo, OutputGroupInfo] if p in actual]

compiled_feature_host_library = rule(
    implementation = _host_library_impl,
    attrs = {
        "actual": attr.label(
            cfg = _host_library_transition,
            mandatory = True,
            providers = [SwiftInfo, CcInfo],
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
    doc = "Import a SwiftUI-independent library in the enclosing Apple host's configuration.",
)
