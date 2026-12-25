"""Rules for assembling and serving the static wasm web application."""

load("//tools/wasm:defs.bzl", _web_server = "web_server")

def _static_site_impl(ctx):
    out = ctx.actions.declare_directory(ctx.label.name)

    commands = ["mkdir -p {out}/runtime".format(out = out.path)]
    commands.append("cp {src} {out}/index.html".format(src = ctx.file.index.path, out = out.path))
    commands.append("cp {src} {out}/map.wasm".format(src = ctx.file.wasm.path, out = out.path))
    for js in ctx.files.runtime_js:
        commands.append("cp {src} {out}/runtime/{name}".format(
            src = js.path,
            out = out.path,
            name = js.basename,
        ))
    for js in ctx.files.root_js:
        commands.append("cp {src} {out}/{name}".format(
            src = js.path,
            out = out.path,
            name = js.basename,
        ))

    # The third-party notices (docs/third_party_notices.md).
    commands.append("cp {src} {out}/".format(src = ctx.file._isomer_notices.path, out = out.path))

    ctx.actions.run_shell(
        inputs = [ctx.file.index, ctx.file.wasm, ctx.file._isomer_notices] + ctx.files.runtime_js + ctx.files.root_js,
        outputs = [out],
        command = " && ".join(commands),
        mnemonic = "AssembleStaticSite",
        progress_message = "Assembling static site %s" % ctx.label,
    )
    return [DefaultInfo(files = depset([out]))]

static_site = rule(
    implementation = _static_site_impl,
    attrs = {
        "index": attr.label(allow_single_file = [".html"], mandatory = True),
        "wasm": attr.label(allow_single_file = [".wasm"], mandatory = True),
        "runtime_js": attr.label_list(allow_files = [".js"]),
        "root_js": attr.label_list(allow_files = [".js"]),
        "_isomer_notices": attr.label(
            allow_single_file = True,
            default = Label("//shared/notices:IsomerThirdPartyNotices.txt"),
        ),
    },
    doc = "Assembles index.html + map.wasm + the JS runtime into one directory.",
)

def web_server(name, site, port = "8080", query = "", **kwargs):
    """`bazel run`-able dev server for a static_site target.

    Serves on localhost and opens the default browser (append `-- --no-open`
    to suppress, e.g. for headless verification). isomer's own server: it
    finds the site wherever the runfiles put it (this directory's copy looked
    one level too shallow once swift_map moved under isomer).
    """
    _web_server(name = name, site = site, port = port, query = query, **kwargs)
