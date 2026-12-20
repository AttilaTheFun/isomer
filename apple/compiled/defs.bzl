"""Build feature code against the host's portable SDK and link it into an Apple app."""

load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_swift//swift:swift.bzl", "swift_library")
load("//swift_ui_macros:defs.bzl", "SWIFT_UI_MACROS_PLUGINS")
load(":aliases.bzl", "FEATURE_ALIASES")

_SDK = Label("//apple/libraries/compiled_swift_ui:sdk")
_BRIDGE = Label("//apple/libraries/compiled_swift_ui:hot_bridge")
_ENTRY_POINT = ["-Xfrontend", "-entry-point-function-name", "-Xfrontend", "iso_feature_main"]

def isomer_feature_library(name, module_name, entry_point = False, module_aliases = {}, deps = [], copts = [], plugins = [], **kwargs):
    """Compile one application library with the feature's import spellings.

    Args:
        name: Target name.
        module_name: Real name, distinct from any native build of this library.
        entry_point: Set on the one library containing the feature's @main.
        module_aliases: Public names of other dual-built app libraries and
            their feature module names. Omit this library's own mapping.
        deps: Other app libraries and shared services.
        copts: Additional flags for this compile.
        plugins: Additional compiler plugins.
        **kwargs: Remaining swift_library attributes.
    """
    aliases = dict(FEATURE_ALIASES)
    reserved = FEATURE_ALIASES.keys() + FEATURE_ALIASES.values() + [
        "IsomerFFI",
        "IsomerSwiftUI",
        "IsomerTreeMessages",
        "IsomerNetworkHost",
        "IsomerFoundation",
        "HotBridge",
        "SwiftProtobuf",
        module_name,
    ]
    for source, target in module_aliases.items():
        if source in reserved or target in reserved or target in module_aliases or target in aliases.values():
            fail("Conflicting feature module alias: {} -> {}".format(source, target))
        aliases[source] = target

    # Only copts stay local to this target. Propagating defines or changing
    # the configuration here would also change SDK or native host compiles.
    flags = ["-DISOMER_SWIFTUI"]
    for source, target in aliases.items():
        flags.extend(["-module-alias", source + "=" + target])
    swift_library(
        name = name,
        module_name = module_name,
        copts = copts + flags + (_ENTRY_POINT if entry_point else []),
        deps = deps + [_SDK] + ([_BRIDGE] if entry_point else []),
        plugins = plugins + SWIFT_UI_MACROS_PLUGINS,
        **kwargs
    )

def _link_impl(ctx):
    libraries = ctx.attr.libraries
    return [
        DefaultInfo(files = depset(transitive = [dep[DefaultInfo].files for dep in libraries])),
        CcInfo(linking_context = cc_common.merge_cc_infos(
            cc_infos = [dep[CcInfo] for dep in libraries],
        ).linking_context),
    ]

_link = rule(
    implementation = _link_impl,
    attrs = {
        # rules_swift's Clang module aspect follows attributes named deps.
        # The host needs the feature's link inputs only.
        "libraries": attr.label_list(providers = [CcInfo], allow_empty = False),
    },
)

def isomer_compiled_feature(name, deps, **kwargs):
    """Link an application feature through the iso_hot ABI.

    Args:
        name: Linking target.
        deps: Feature libraries including the entry point.
        **kwargs: Other linking target attributes.
    """
    _link(name = name, libraries = deps, **kwargs)
