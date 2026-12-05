"""Patches a consumer applies to Isomer's Swift package.

An app builds Isomer's Swift from the `isomer` Swift package (taken by
revision in its Package.swift, as `@swiftpkg_isomer`) and the rest (the
Kotlin renderer, the rules) from the `isomer` Bazel module. A
`git_override(patches = …)` of the module reaches only the second, and the
app can't add its own `swift_deps.configure_package` for `isomer`:
rules_swift_package_manager keeps one tag a package, and Isomer's own (its
SwiftProtobuf and wire messages, MODULE.bazel) replaces the root's.

So Isomer's tag applies the patch in `@isomer_swift_package_patches`, empty
unless the app replaces that repository with its own, which holds an
`isomer.patch` (one file; several diffs may follow one another in it),
applied to the package's root with `-p1`. The same file can be the
module's `git_override` patch: one patch for both copies. In the app's
MODULE.bazel:

    new_local_repository = use_repo_rule(
        "@bazel_tools//tools/build_defs/repo:local.bzl", "new_local_repository")
    new_local_repository(
        name = "my_isomer_patches",
        path = "third_party/isomer",  # holds isomer.patch
        build_file_content = 'exports_files(["isomer.patch"])',
    )
    isomer_patches = use_extension(
        "@isomer//tools/patches:swift_package_patches.bzl", "isomer_swift_package_patches")
    override_repo(isomer_patches, isomer_swift_package_patches = "my_isomer_patches")

    git_override(
        module_name = "isomer",
        ...,
        patches = ["//third_party/isomer:isomer.patch"],
        patch_strip = 1,
    )
"""

# A patch that changes nothing an app builds: it adds a note at the package's
# root (a patch with no diff at all isn't one every patch tool takes).
_NO_PATCHES = """\
--- /dev/null
+++ b/.isomer-swift-package-patches
@@ -0,0 +1 @@
+No patches: an app's own replace @isomer_swift_package_patches (tools/patches/swift_package_patches.bzl).
"""

def _no_patches_impl(repository_ctx):
    repository_ctx.file("isomer.patch", _NO_PATCHES)
    repository_ctx.file("BUILD.bazel", 'exports_files(["isomer.patch"])\n')

_no_patches = repository_rule(
    implementation = _no_patches_impl,
    doc = "The default `@isomer_swift_package_patches`: no patches.",
)

def _isomer_swift_package_patches_impl(module_ctx):
    _no_patches(name = "isomer_swift_package_patches")
    return module_ctx.extension_metadata(reproducible = True)

isomer_swift_package_patches = module_extension(
    implementation = _isomer_swift_package_patches_impl,
    doc = "Declares `@isomer_swift_package_patches`, which an app may override (`override_repo`) with its own patches to Isomer's Swift package.",
)
