"""`swift_library_group_with_notices`: Linux's and Windows' SwiftUI bring the
third-party notices to the programs built with them."""

load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_swift//swift:providers.bzl", "SwiftInfo")
load("@rules_swift//swift:swift_library_group.bzl", "swift_library_group")

def _with_notices_impl(ctx):
    actual = ctx.attr.actual
    return [
        DefaultInfo(files = actual[DefaultInfo].files, runfiles = ctx.runfiles(files = [ctx.file._notices])),
        actual[CcInfo],
        actual[SwiftInfo],
        coverage_common.instrumented_files_info(ctx, dependency_attributes = ["actual"]),
    ]

_with_notices = rule(
    implementation = _with_notices_impl,
    attrs = {
        # Named `actual` so swift_ffi's analyzer aspect walks through it as
        # it does through an alias.
        "actual": attr.label(mandatory = True, providers = [SwiftInfo, CcInfo]),
        "_notices": attr.label(
            allow_single_file = True,
            default = Label("//shared/notices:IsomerThirdPartyNotices.txt"),
        ),
    },
)

def swift_library_group_with_notices(name, deps, **kwargs):
    """A swift_library_group whose dependents have the notices among their
    runfiles (a swift_library_group passes on no runfiles of its `deps`)."""
    swift_library_group(
        name = name + "_group",
        deps = deps,
        **kwargs
    )
    _with_notices(
        name = name,
        actual = ":%s_group" % name,
        **kwargs
    )
