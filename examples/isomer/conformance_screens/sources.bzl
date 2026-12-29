"""Swift source files of someone else's repository, at a commit, each by its hash.

One file at a time, not the repository's archive: these apps are a few
kilobytes in repositories of hundreds of megabytes.
"""

def _swift_sources_impl(ctx):
    for path, sha256 in ctx.attr.files.items():
        ctx.download(
            url = "https://raw.githubusercontent.com/{}/{}/{}".format(ctx.attr.repository, ctx.attr.commit, path.replace(" ", "%20")),
            output = path[len(ctx.attr.strip_prefix):] if path.startswith(ctx.attr.strip_prefix) else path,
            sha256 = sha256,
        )
    ctx.file("BUILD.bazel", 'exports_files(glob(["**"]))\nfilegroup(name = "srcs", srcs = glob(["**/*.swift"]), visibility = ["//visibility:public"])\nfilegroup(name = "license", srcs = ["LICENSE"], visibility = ["//visibility:public"])\n')

swift_sources = repository_rule(
    implementation = _swift_sources_impl,
    attrs = {
        "commit": attr.string(mandatory = True),
        "files": attr.string_dict(mandatory = True, doc = "Each file's path in the repository, and its SHA-256."),
        "repository": attr.string(mandatory = True, doc = "owner/name on GitHub."),
        "strip_prefix": attr.string(),
    },
)
