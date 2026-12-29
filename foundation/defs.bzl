"""`one_configuration`: a library reached in one configuration however its
dependents were configured.

rules_swift_package_manager builds a SwiftPM package's targets at the
package's own minimum OS version for the Apple platform type in effect
(SwiftProtobuf's macOS 10.13), and it does so on every platform, wasm and
Android included: `--apple_platform_type` stays `macos` there, or is `ios`
when the wasm build is a resource of an iOS app (an app's web site inside
its iOS app; a package declaring iOS 17 beside an app at 18). A library such a package depends on (Isomer's
SwiftUI through `@isomer//:swift_ui`, Foundation through `@isomer//:foundation`
until 0.56 made it the Swift SDK's) would then be built twice, at the
package's minimum and at the rest of the build's, and both copies linked:
duplicate symbols. Reached through this rule it is built once, with the
minimum OS versions cleared (they mean nothing off Apple platforms, where
these libraries build), and without the Swift language features a consumer
may set for its whole build (`--features=swift.enable_v6`, upcoming ones,
warnings as errors, library evolution): Isomer's package's modules and what
they are built from are a repository of their own, which a consumer's
REPO.bazel can't reach, and they build in the language mode and with the
warnings they are tested with. Other features pass
through as given. Isomer's own modules among them are built resilient only
when the build asks with `--@isomer//:library_evolution`, which this
rule's transition carries to them as rules_swift's per-module copts
(tools/library_evolution/defs.bzl).
"""

load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_swift//swift:providers.bzl", "SwiftInfo")
load(
    "//tools/library_evolution:defs.bzl",
    "LIBRARY_EVOLUTION_INPUTS",
    "LIBRARY_EVOLUTION_OUTPUTS",
    "package_library_evolution",
)

# Every option rules_swift_package_manager's minimum-OS transition sets
# (swiftpkg/internal/minimum_os_platforms.bzl there).
_OPTIONS = [
    "//command_line_option:ios_minimum_os",
    "//command_line_option:macos_minimum_os",
    "//command_line_option:minimum_os_version",
    "//command_line_option:tvos_minimum_os",
    "//command_line_option:watchos_minimum_os",
]

# Swift features that change the language or the module's form, which a
# consumer may set on the command line for its own code: dropped here.
_SWIFT_LANGUAGE_FEATURES = [
    "swift.enable_v6",
    "swift.treat_warnings_as_errors",
    "swift.enable_library_evolution",
    "swift.emit_swiftinterface",
]
_SWIFT_LANGUAGE_PREFIXES = ["swift.upcoming.", "swift.experimental."]

def _language_feature(feature):
    name = feature[1:] if feature.startswith("-") else feature
    if name in _SWIFT_LANGUAGE_FEATURES:
        return True
    for prefix in _SWIFT_LANGUAGE_PREFIXES:
        if name.startswith(prefix):
            return True
    return False

# Which build of isomer's Swift package's modules `actual` is ("" for the
# one every application links). A build with a SwiftUI that isn't the
# package's builds them apart ("own_swift_ui"): Apple's SwiftUI beside
# Isomer's tree views, a core compiled in place (Shaker's slim reactor
# SwiftUI, IsomerCore, the core's tests). The package's modules share one
# output directory, and the package's SwiftUI, built there for an application
# in the same build, would shadow that build's own in its compiles
# (SwiftCompile runs unsandboxed, .bazelrc).
_CONFIGURATION = str(Label("//foundation:configuration"))

# Turned on where Isomer's frameworks are the Swift toolchain's implicit
# dependencies (Android and the web: frameworks/implicit/defs.bzl), for the
# whole configuration they are built in, so that the toolchain built for them
# carries none (they would depend on themselves): rules_swift's opt-out, which
# //frameworks/implicit:building selects on. A feature, not a flag of
# Isomer's: the build's tools, built for the execution platform, take the
# host's features, so they stay in the configuration they are built in
# without it (a flag would follow them there, and build them twice).
# `in_app_configuration` keeps it: what Isomer's frameworks depend on can't
# depend on them in turn. So a library an app may also link itself, such as
# SwiftProtobuf, must not be one of them: the app's link would have two builds
# of it (examples/isomer/tests/own_swift_protobuf).
_BUILDING_FRAMEWORKS = "swift.no_toolchain_implicit_deps"

# What `_clear_minimum_os` changes, kept so `in_app_configuration` can give
# it back (below).
_CHANGED = _OPTIONS + ["//command_line_option:features", _CONFIGURATION] + LIBRARY_EVOLUTION_OUTPUTS

# `--@isomer//:swift_protobuf_in_app_configuration` (BUILD.bazel), and where
# `_clear_minimum_os` keeps the configuration it was reached in while that is
# on: `_CHANGED`'s values as they were, as JSON, set by the outermost
# one_configuration and cleared again by `in_app_configuration`.
_IN_APP = str(Label("//:swift_protobuf_in_app_configuration"))
_APP_CONFIGURATION = str(Label("//foundation:app_configuration"))

def _clear_minimum_os_impl(settings, attr):
    cleared = {option: None for option in _OPTIONS}
    cleared["//command_line_option:features"] = [
        feature
        for feature in settings["//command_line_option:features"]
        if not _language_feature(feature)
    ]
    cleared[_CONFIGURATION] = attr.configuration or settings[_CONFIGURATION]
    # The package's modules resilient when `--@isomer//:library_evolution`
    # asks (tools/library_evolution/defs.bzl): the one place their copts can
    # be set, as every dependent reaches them through here.
    cleared.update(package_library_evolution(settings))
    app = settings[_APP_CONFIGURATION]
    if settings[_IN_APP] and not app:
        app = json.encode({option: _json_value(settings[option]) for option in _CHANGED})
    cleared[_APP_CONFIGURATION] = app
    if attr.building_frameworks and _BUILDING_FRAMEWORKS not in cleared["//command_line_option:features"]:
        cleared["//command_line_option:features"] = cleared["//command_line_option:features"] + [_BUILDING_FRAMEWORKS]
    return cleared

_clear_minimum_os = transition(
    implementation = _clear_minimum_os_impl,
    inputs = _CHANGED + [
        setting
        for setting in LIBRARY_EVOLUTION_INPUTS
        if setting not in _CHANGED
    ] + [_IN_APP, _APP_CONFIGURATION],
    outputs = _CHANGED + [_APP_CONFIGURATION],
)

def _json_scalar(value):
    """A value JSON can hold: as it is, or its string.

    Bazel 8 gives a transition some native options as objects of their own
    (`--macos_minimum_os` as an `Option`), which `json.encode` refuses; their
    string is what the option was set from, and what a transition may set it
    back to.
    """
    if value == None or type(value) in ["string", "int", "bool"]:
        return value
    return str(value)

def _json_value(value):
    """A setting's value as JSON can hold it (`_json_scalar`), a list's or a
    dict's items each so: options hold scalars, or lists (`--features`) and
    dicts of them, never deeper. (Starlark has no recursion, so the items go
    through `_json_scalar`, not through this.)
    """
    if type(value) == "list":
        return [_json_scalar(item) for item in value]
    if type(value) == "dict":
        return {key: _json_scalar(item) for key, item in value.items()}
    return _json_scalar(value)

def _back_in_app_impl(settings, _attr):
    app = settings[_APP_CONFIGURATION]
    if not app:
        return {option: settings[option] for option in _CHANGED + [_APP_CONFIGURATION]}
    restored = json.decode(app)
    restored[_APP_CONFIGURATION] = ""
    features = "//command_line_option:features"
    if _BUILDING_FRAMEWORKS in settings[features] and _BUILDING_FRAMEWORKS not in restored[features]:
        restored[features] = restored[features] + [_BUILDING_FRAMEWORKS]
    return restored

_back_in_app = transition(
    implementation = _back_in_app_impl,
    inputs = _CHANGED + [_APP_CONFIGURATION],
    outputs = _CHANGED + [_APP_CONFIGURATION],
)

def _one_configuration_impl(ctx):
    actual = ctx.attr.actual[0]
    providers = [actual[DefaultInfo]]
    for provider in [SwiftInfo, CcInfo, OutputGroupInfo]:
        if provider in actual:
            providers.append(actual[provider])
    return providers

_one_configuration = rule(
    implementation = _one_configuration_impl,
    attrs = {
        "building_frameworks": attr.bool(
            doc = "Whether `actual` is built as Isomer's frameworks are where they are the toolchain's implicit dependencies (`one_configuration` sets it).",
        ),
        # Named `actual` so swift_ffi's analyzer aspect walks through it as it
        # does through an alias.
        "actual": attr.label(
            cfg = _clear_minimum_os,
            mandatory = True,
            providers = [[SwiftInfo], [CcInfo]],
        ),
        "configuration": attr.string(
            doc = "A build of the package's modules apart from the one applications link (`_CONFIGURATION`).",
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
    doc = "Forwards `actual`'s Swift and C providers, `actual` built with the minimum OS versions cleared.",
)

def one_configuration(name, **kwargs):
    """`actual`, built with the minimum OS versions cleared (`_one_configuration`).

    On Android and the web, where Isomer's frameworks are the Swift
    toolchain's implicit dependencies, also in the frameworks' own
    configuration (frameworks/implicit/defs.bzl), so that every build of
    them, reached explicitly or implicitly, is one.

    Args:
        name: The target's name.
        **kwargs: `_one_configuration`'s attributes.
    """
    _one_configuration(
        name = name,
        building_frameworks = select({
            Label("@platforms//os:android"): True,
            Label("@platforms//os:wasi"): True,
            "//conditions:default": False,
        }),
        **kwargs
    )

in_app_configuration = rule(
    implementation = _one_configuration_impl,
    attrs = {
        "actual": attr.label(
            cfg = _back_in_app,
            mandatory = True,
            providers = [[SwiftInfo], [CcInfo]],
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
    doc = """Forwards `actual`'s Swift and C providers, `actual` built in the
configuration the outermost `one_configuration` above it was reached in,
while `--@isomer//:swift_protobuf_in_app_configuration` is on; otherwise in
the configuration it is reached in, as an alias would be.

What Isomer's package's modules depend on outside the package
(SwiftProtobuf, `//:package_swift_protobuf`) is reached through it, so that
an app linking the same library itself links one build of it, not a second
one in the package's configuration (on Apple's platforms, two archives that
`-ObjC` loads both of).""",
)
