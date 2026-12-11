"""`isomer_ndk_toolchains`: the NDK's C++ toolchains for Isomer's Android
platforms only, beside an app's own NDK for its own.

Isomer's Android Swift SDK is built against NDK r30. An app that builds C++
of its own with another NDK can't register r30's toolchains as they come:
they match every Android target, so they would take the app's own C++ too.
This declares the same toolchains for targets that carry
`@isomer//platforms:isomer` alone (Isomer's platforms, which its rules
transition to), so the embedded Swift and its C++ link with r30, and the
app's Android targets keep resolving to its own NDK.

In the app's MODULE.bazel, r30 from hermetic_android_toolchains, and its
per-host repositories named (the extension names only `androidndk` itself):

    android = use_extension("@hermetic_android_toolchains//:extensions.bzl", "android", dev_dependency = True)
    android.ndk(api_level = 23, version = "r30")
    use_repo(android, "androidndk", "androidndk_darwin", "androidndk_linux")

    register_toolchains("//toolchains:all")     # these, not @androidndk//:all
    register_toolchains(...)                     # the app's own NDK, after

In //toolchains/BUILD.bazel:

    load("@isomer_android//:ndk_toolchains.bzl", "isomer_ndk_toolchains")

    isomer_ndk_toolchains(
        name = "isomer_ndk",
        hosts = ["darwin", "linux"],   # the hosts the app builds on
    )

Registered first, they are tried first, and Isomer's platforms take them;
other Android platforms don't match them and go on to the app's.

On Linux they need an x86_64 execution platform, as the NDK's tools are
x86_64. An arm64 Linux host that names none (`--extra_execution_platforms`,
for a host that runs x86_64 programs through Rosetta) fails as Isomer's
platform is built, with a message saying so: the last toolchain declared
here takes Isomer's platforms where no host of r30's fits, so they never fall
through to the app's own NDK.
"""

# The hosts the NDK's tools run on. Linux's are x86_64 only: on an arm64 Linux
# host these toolchains don't resolve, rather than run the tools through an
# emulation layer unasked. A host with Rosetta (or another way to run x86_64)
# names an x86_64 Linux execution platform explicitly
# (`--extra_execution_platforms`; tests/ndk_scoped_consumer has one). The
# Mac's NDK is universal.
_HOSTS = {
    "darwin": ["@platforms//os:macos"],
    "linux": ["@platforms//os:linux", "@platforms//cpu:x86_64"],
    "windows": ["@platforms//os:windows", "@platforms//cpu:x86_64"],
}

# The NDK's target systems and their CPUs (rules_android_ndk's).
_TARGETS = {
    "aarch64-linux-android": "@platforms//cpu:aarch64",
    "arm-linux-androideabi": "@platforms//cpu:armv7",
    "i686-linux-android": "@platforms//cpu:x86_32",
    "x86_64-linux-android": "@platforms//cpu:x86_64",
}

_ISOMER = Label("@isomer//platforms:isomer")

def _no_ndk_impl(ctx):
    fail(ctx.attr.message)

# The toolchain an Isomer platform gets where no host of r30's fits the
# execution platform: it fails as it is analysed, saying why, rather than
# let the build go on to the app's own NDK (which matches every Android
# target) and compile Isomer's C++ with another NDK.
_no_ndk = rule(implementation = _no_ndk_impl, attrs = {"message": attr.string()})

def isomer_ndk_toolchains(name, ndk = "androidndk", hosts = ["darwin", "linux"], targets = None, visibility = None):
    """Declares the NDK's C++ toolchains for Isomer's Android platforms only.

    One `toolchain()` per host and target system, `<name>_<host>_<target>`,
    its implementation the NDK's own cc_toolchain in `@<ndk>_<host>`, which
    the app's MODULE.bazel names in `use_repo`.

    Args:
      name: the prefix of the toolchains' names.
      ndk: the name the app's hermetic_android_toolchains extension gives
        the NDK (`androidndk` unless it was renamed with `use_repo`).
      hosts: the hosts the app builds on: "darwin", "linux", "windows".
      targets: the target systems; all four by default.
      visibility: the toolchains' visibility.
    """
    for host in hosts:
        if host not in _HOSTS:
            fail("isomer_ndk_toolchains: host %r: one of %s" % (host, ", ".join(_HOSTS.keys())))
        for target in (targets or _TARGETS.keys()):
            if target not in _TARGETS:
                fail("isomer_ndk_toolchains: target %r: one of %s" % (target, ", ".join(_TARGETS.keys())))
            native.toolchain(
                name = "%s_%s_%s" % (name, host, target),
                exec_compatible_with = _HOSTS[host],
                target_compatible_with = [
                    "@platforms//os:android",
                    _TARGETS[target],
                    _ISOMER,
                ],
                toolchain = "@%s_%s//toolchains/llvm/prebuilt/%s-x86_64:cc_toolchain_%s" % (ndk, host, host, target),
                toolchain_type = "@bazel_tools//tools/cpp:toolchain_type",
                visibility = visibility,
            )

    # Last for each target system (`:all` registers in the order of the
    # names, and `zz` sorts after the hosts'): any execution platform, and a
    # failure that says what to do.
    _no_ndk(
        name = "%s_zz_no_host" % name,
        message = (
            "isomer_ndk_toolchains: no C++ toolchain of NDK r30 runs on this execution platform " +
            "(hosts: %s; on Linux the NDK's tools are x86_64). On an arm64 Linux host that runs " % ", ".join(hosts) +
            "x86_64 programs (Rosetta), name an x86_64 Linux execution platform with " +
            "--extra_execution_platforms; Isomer's platforms don't fall back to another NDK."
        ),
        visibility = ["//visibility:private"],
    )
    for target in (targets or _TARGETS.keys()):
        native.toolchain(
            name = "%s_zz_no_host_%s" % (name, target),
            target_compatible_with = [
                "@platforms//os:android",
                _TARGETS[target],
                _ISOMER,
            ],
            toolchain = ":%s_zz_no_host" % name,
            toolchain_type = "@bazel_tools//tools/cpp:toolchain_type",
            visibility = visibility,
        )
