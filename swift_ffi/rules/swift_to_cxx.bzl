"""The headers a C++ file including a Swift module's generated header needs.

A `swift_library` built with `-cxx-interoperability-mode=default` and
`generates_header = True` writes a header whose C++ section includes
`<swiftToCxx/_SwiftCxxInteroperability.h>` (and, through it,
`_SwiftStdlibCxxOverlay.h`: `swift::String`, `swift::Array`,
`swift::Optional`). Those come with the Swift toolchain
(`usr/lib/swift/swiftToCxx`), not with a Swift SDK: the header finds them
beside the clang resource directory a host build uses, but a wasm build's
clang takes its resource directory from the SDK, which has none, so the
include fails. The wasm cc toolchain (rules_swift's, over the Swift
toolchain's clang) carries the toolchain's `swiftToCxx` among its compiler
inputs: this finds them there and puts their directory on the include path.
Elsewhere (a toolchain whose files hold no `swiftToCxx`: the host's own,
where the header finds it, or the NDK's) it gives nothing.
"""

load("@rules_cc//cc:find_cc_toolchain.bzl", "find_cc_toolchain", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

_MARKER = "/swiftToCxx/_SwiftCxxInteroperability.h"

def _swift_to_cxx_headers_impl(ctx):
    cc_toolchain = find_cc_toolchain(ctx)
    found = [f for f in cc_toolchain.all_files.to_list() if f.path.endswith(_MARKER)]
    if not found:
        return [CcInfo()]
    root = found[0].path[:-len(_MARKER)]
    headers = [
        f
        for f in cc_toolchain.all_files.to_list()
        if f.path.startswith(root + "/swiftToCxx/") and f.path.endswith(".h")
    ]
    return [CcInfo(compilation_context = cc_common.create_compilation_context(
        headers = depset(headers),
        system_includes = depset([root]),
    ))]

swift_to_cxx_headers = rule(
    implementation = _swift_to_cxx_headers_impl,
    toolchains = use_cc_toolchain(),
    fragments = ["cpp"],
    doc = "The Swift toolchain's `swiftToCxx` headers on the include path, for C++ including a generated Swift header (wasm); nothing where the toolchain has none.",
)
