"""A target built for a platform as a consumer that wants every module of its
build resilient builds it: `--features=swift.enable_library_evolution` and
`--@isomer//:library_evolution` both on, whatever the command line says.
What build_test checks here."""

_LIBRARY_EVOLUTION = str(Label("@isomer//:library_evolution"))
_FEATURE = "swift.enable_library_evolution"

def _evolution_transition_impl(settings, attr):
    features = list(settings["//command_line_option:features"])
    if _FEATURE not in features:
        features.append(_FEATURE)
    return {
        "//command_line_option:platforms": str(attr.platform),
        "//command_line_option:features": features,
        _LIBRARY_EVOLUTION: True,
    }

_evolution_transition = transition(
    implementation = _evolution_transition_impl,
    inputs = ["//command_line_option:features"],
    outputs = ["//command_line_option:platforms", "//command_line_option:features", _LIBRARY_EVOLUTION],
)

def _with_library_evolution_impl(ctx):
    return [DefaultInfo(files = ctx.attr.library[0][DefaultInfo].files)]

with_library_evolution = rule(
    implementation = _with_library_evolution_impl,
    attrs = {
        "library": attr.label(cfg = _evolution_transition, mandatory = True),
        "platform": attr.label(mandatory = True, doc = "The platform `library` is built for."),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
    doc = """Builds `library` for `platform` with library evolution on for the whole
    build (the `swift.enable_library_evolution` feature on the command line,
    which reaches every repository's Swift but those that turn it off) and
    Isomer's modules resilient (`--@isomer//:library_evolution`).""",
)
