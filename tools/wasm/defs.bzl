"""Rules for assembling, serving, and wrapping the static wasm application."""

load("@bazel_skylib//rules:copy_file.bzl", "copy_file")
load("@rules_cc//cc:defs.bzl", "cc_library")
load("//swift_ffi/rules:swift_wasm_reactor.bzl", "HOST_ENTRIES")
load("//swift_ffi/rules:js_swift_wasm_library.bzl", "js_swift_wasm_library")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_shell//shell:sh_binary.bzl", "sh_binary")
load("@rules_swift//swift:providers.bzl", "SwiftInfo")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

# What an app's module may hold. Named, not --all-features: Binaryen also uses
# what it is allowed. With GC it writes the types in GC's encoding, and with
# tail calls it makes them, which Safari has only had since 18.2.
_WASM_OPT_FLAGS = [
    "-Oz",
    "--enable-bulk-memory",
    "--enable-bulk-memory-opt",
    "--enable-exception-handling",
    "--enable-extended-const",
    "--enable-multivalue",
    "--enable-mutable-globals",
    "--enable-nontrapping-float-to-int",
    "--enable-reference-types",
    "--enable-sign-ext",
    "--enable-simd",
    "--enable-threads",
    "--strip-debug",
    "--strip-producers",
]

# A module that holds tail calls already isn't valid without them, and is
# refused at once: it is optimized with them, saying so. Refused again, the
# first refusal is the reason.
_WASM_OPT = """
if refused=$("$@" 2>&1); then exit 0; fi
if "$@" --enable-tail-call > /dev/null 2>&1; then
  echo "wasm-opt: the app's own code has wasm tail calls, which Safari before 18.2 can't load" >&2
else
  echo "$refused" | head -c 4000 >&2
  exit 1
fi
"""

def _optimized(ctx, wasm):
    """The app's module through Binaryen's wasm-opt: a third smaller."""
    tools = [f for f in ctx.files.wasm_opt if f.basename == "wasm-opt"]
    if not tools:
        return wasm
    out = ctx.actions.declare_file(ctx.label.name + "_optimized.wasm")
    ctx.actions.run_shell(
        command = _WASM_OPT,
        tools = ctx.files.wasm_opt,
        inputs = [wasm],
        outputs = [out],
        arguments = [ctx.actions.args().add(tools[0]).add(wasm).add_all(_WASM_OPT_FLAGS).add("-o", out)],
        mnemonic = "OptimizeWasm",
        progress_message = "Optimizing %s's app.wasm" % ctx.label,
    )
    return out

def _static_site_impl(ctx):
    out = ctx.actions.declare_directory(ctx.label.name)
    wasm = _optimized(ctx, ctx.file.wasm)

    commands = ["mkdir -p {out}/runtime {out}/assets".format(out = out.path)]
    commands.append("cp {src} {out}/index.html".format(src = ctx.file.index.path, out = out.path))
    commands.append("cp {src} {out}/app.wasm".format(src = wasm.path, out = out.path))
    for page in ctx.files.extra_pages:
        commands.append("cp {src} {out}/{name}".format(
            src = page.path,
            out = out.path,
            name = page.basename,
        ))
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
    for asset in ctx.files.assets:
        commands.append("cp {src} {out}/assets/{name}".format(
            src = asset.path,
            out = out.path,
            name = asset.basename,
        ))

    # `Font.custom`'s fonts: fonts/<file>, listed in fonts/fonts.json, which
    # boot.js reads (runtime/fonts.js adds each to document.fonts under its
    # PostScript, full, family and file names). The list is written for
    # every site, `[]` without fonts, so a page never asks for a missing one.
    commands.append("mkdir -p {out}/fonts".format(out = out.path))
    for font in ctx.files.fonts:
        commands.append("cp {src} {out}/fonts/{name}".format(
            src = font.path,
            out = out.path,
            name = font.basename,
        ))
    commands.append("printf '%s' '{list}' > {out}/fonts/fonts.json".format(
        list = json.encode([font.basename for font in ctx.files.fonts]),
        out = out.path,
    ))

    # The notices of the third-party parts in the app, Isomer's list and then
    # the app's own, at the site's root (docs/third_party_notices.md).
    for notice in [ctx.file._isomer_notices] + ctx.files.notices:
        commands.append(
            "{{ [ ! -e {out}/{name} ] || {{ echo 'static_site: two files of the site are named {name}' >&2; exit 1; }}; }}".format(
                name = notice.basename,
                out = out.path,
            ),
        )
        commands.append("cp {src} {out}/{name}".format(
            src = notice.path,
            out = out.path,
            name = notice.basename,
        ))

    # Bazel's outputs are read-only, and so are their copies: what follows
    # writes into the pages and app.wasm, which only root could without this.
    commands.append("chmod -R u+w {out}".format(out = out.path))

    # Verify every relative ES-module import in the served JS resolves to a
    # file in the site. A broken module graph evaluates NOTHING at runtime —
    # the page renders as a silent blank — so turn the miss into a build
    # error naming the file. (Import specifiers are static strings here; a
    # simple grep is faithful, comments' own lines left out.)
    commands.append(r"""
cd {out} && for js in *.js runtime/*.js; do
  [ -f "$js" ] || continue
  dir=$(dirname "$js")
  grep -vE "^[[:space:]]*//" "$js" \
    | grep -oE "(from|import)[[:space:]]+['\"](\./|\.\./)[^'\"]+['\"]" \
    | grep -oE "['\"][^'\"]+['\"]" | tr -d "'\"" | while read -r spec; do
      target="$dir/$spec"
      norm=$(cd "$(dirname "$target")" 2>/dev/null && pwd)/$(basename "$target")
      rel=${{norm#"$(pwd)"/}}
      if [ ! -f "$rel" ]; then
        echo "static_site: $js imports '$spec' but the site has no such file" >&2
        exit 1
      fi
    done || exit 1
done""".format(out = out.path))

    # Cache stamping: a static host (GitHub Pages) serves with a short
    # max-age and no service worker, so a returning browser ran the OLD
    # runtime modules (bare relative imports) for minutes after a publish and
    # a Home Screen app until relaunched. Every relative module import,
    # worker and wasm reference gets `?v=<content hash of the site>`, so a
    # new publish is fetched on the next load; the file names stay.
    # (The shell is already inside the site directory from the check above.)
    commands.append(r"""V=$(cat index.html *.js runtime/*.js *.wasm | cksum | cut -d' ' -f1) && [ -n "$V" ] && \
perl -pi -e 's/((?:from|import)\s*\(?\s*["\x27])(\.{1,2}\/[^"\x27?]+?\.js)(["\x27])/$1$2?v='"$V"'$3/g; s/(new\s+Worker\s*\(\s*["\x27])(\.\/[^"\x27?]+?\.js)(["\x27])/$1$2?v='"$V"'$3/g; s/(["\x27])(\.\/[^"\x27?]+?\.wasm)(["\x27])/$1$2?v='"$V"'$3/g' *.html *.js runtime/*.js && \
perl -pi -e 's/(<script[^>]*\ssrc=")(\.\/[^"?]+?\.js)(")/$1$2?v='"$V"'$3/g' *.html""")

    # The page names its wasm and its modules in its head, at their stamped
    # addresses, so the browser asks for them all at once; and the site's
    # other pages are written from it.
    commands.append('cd "$OLDPWD" && {tool} {out}{pages}'.format(
        tool = ctx.executable._site_preload.path,
        out = out.path,
        pages = " " + ctx.file.pages.path if ctx.file.pages else "",
    ))

    # The app's first screen in each page, as HTML.
    prerenderer = []
    if ctx.file.prerender_node:
        prerenderer = [ctx.file.prerender_node] + ctx.files._prerender
        script = [f for f in ctx.files._prerender if f.basename == "prerender.mjs"][0]
        commands.append("{node} {script} {out} {pages}".format(
            node = ctx.file.prerender_node.path,
            script = script.path,
            out = out.path,
            pages = "--pages " + ctx.file.pages.path if ctx.file.pages else "index.html",
        ))
        commands.append("{{ grep -q data-iso-prebuilt {out}/index.html || {{ echo 'static_site: no first screen was written into index.html' >&2; exit 1; }}; }}".format(out = out.path))

    # app.wasm in parts, the first with what those screens run.
    splitter = [f for f in ctx.files.wasm_split if f.basename == "wasm-split"]
    if prerenderer and splitter:
        prerenderer = prerenderer + ctx.files.wasm_split + [ctx.executable._split]
        commands.append("{split} --wasm-split {wasm_split} --node {node} --prerender {script} {out} {pages}".format(
            split = ctx.executable._split.path,
            wasm_split = splitter[0].path,
            node = ctx.file.prerender_node.path,
            script = script.path,
            out = out.path,
            pages = "--pages " + ctx.file.pages.path if ctx.file.pages else "index.html",
        ))

    ctx.actions.run_shell(
        tools = [ctx.executable._site_preload] + prerenderer,
        inputs = [ctx.file.index, wasm] + ctx.files.extra_pages + ctx.files.runtime_js + ctx.files.root_js + ctx.files.assets + ctx.files.fonts + ctx.files.notices + [ctx.file._isomer_notices] + ctx.files.pages,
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
        # Binaryen's wasm-opt, for a module to ship; none leaves it as linked.
        "wasm_opt": attr.label(cfg = "exec"),
        # Extra root-level pages and scripts (a page's workers / ES modules).
        # Pages and scripts at the site's root, and reactors the page runs
        # beside its own (the Isomer app's gallery.wasm).
        "extra_pages": attr.label_list(allow_files = [".html", ".js", ".wasm"]),
        "runtime_js": attr.label_list(allow_files = [".js"]),
        "root_js": attr.label_list(allow_files = [".js"]),
        "assets": attr.label_list(allow_files = True),
        # .ttf/.otf files for `Font.custom`, served from fonts/.
        "fonts": attr.label_list(allow_files = [".ttf", ".otf"]),
        # The app's own third-party notices, beside Isomer's.
        "notices": attr.label_list(allow_files = True),
        "_isomer_notices": attr.label(
            allow_single_file = True,
            default = Label("//shared/notices:IsomerThirdPartyNotices.txt"),
        ),
        # The site's pages, index.html among them: site_pages' JSON
        # (tools/site_docs/defs.bzl).
        "pages": attr.label(allow_single_file = [".json"]),
        # Node, to write the app's first screen into its pages with
        # (tools/wasm/prerender); none leaves the page as it is.
        "prerender_node": attr.label(allow_single_file = True, cfg = "exec"),
        "_prerender": attr.label(
            default = Label("//tools/wasm/prerender"),
            cfg = "exec",
        ),
        # Binaryen's wasm-split, for a prerendered site's app.wasm to come in
        # parts (tools/wasm/split); none leaves it whole.
        "wasm_split": attr.label(cfg = "exec"),
        "_split": attr.label(
            default = Label("//tools/wasm/split"),
            executable = True,
            cfg = "exec",
        ),
        "_site_preload": attr.label(
            default = Label("//tools/wasm/site_preload"),
            executable = True,
            cfg = "exec",
        ),
    },
    doc = "Assembles index.html + app.wasm + JS runtime + assets into one directory.",
)

def _tool_with_data_impl(ctx):
    # The tool under this target's name (a symlink: it is the tool), with
    # the data in its runfiles; the arguments are the target's `args`.
    executable = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.symlink(output = executable, target_file = ctx.executable.tool, is_executable = True)
    runfiles = ctx.runfiles(files = ctx.files.data)
    runfiles = runfiles.merge(ctx.attr.tool[DefaultInfo].default_runfiles)
    for target in ctx.attr.data:
        runfiles = runfiles.merge(target[DefaultInfo].default_runfiles)
    return [DefaultInfo(executable = executable, runfiles = runfiles)]

_TOOL_WITH_DATA_ATTRS = {
    "data": attr.label_list(allow_files = True),
    "tool": attr.label(executable = True, cfg = "target", mandatory = True),
}

# A tool run with data of the target's (`bazel run`): web_server's.
_tool_run = rule(
    implementation = _tool_with_data_impl,
    attrs = _TOOL_WITH_DATA_ATTRS,
    executable = True,
)

# The same as a test (`bazel test`): site_imports_test's.
_tool_test = rule(
    implementation = _tool_with_data_impl,
    attrs = _TOOL_WITH_DATA_ATTRS,
    test = True,
)

def web_server(name, site, port = "8080", query = "", **kwargs):
    """`bazel run`-able dev server for a static_site target.

    Serves on localhost and opens the default browser (append `-- --no-open`
    to suppress). `query` is appended to the opened URL (e.g.
    "renderer=dom" selects the layered renderer binding). The server is
    //tools/wasm/serve (Swift; serve.py, on rules_python, until 0.54).
    """
    _tool_run(
        name = name,
        tool = Label("//tools/wasm/serve"),
        args = ["$(rootpath %s)" % site, port, query],
        data = [site],
        **kwargs
    )

def _windows_electron_package_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".zip")

    # The win64 repo root is two levels above any file in it (e.g.
    # resources/default_app.asar); locate it from the first file.
    electron_files = ctx.attr._electron_win.files.to_list()
    electron_root = None
    for f in electron_files:
        if f.basename == "electron.exe":
            electron_root = f.dirname
            break
    if electron_root == None:
        fail("electron.exe not found in @electron_win64")

    site = ctx.attr.site.files.to_list()[0]

    command = """
set -euo pipefail
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/{app_name}"
cp -R {electron_root}/. "$STAGE/{app_name}/"
chmod -R u+w "$STAGE/{app_name}"
rm -f "$STAGE/{app_name}/BUILD.bazel" "$STAGE/{app_name}/REPO.bazel" \\
    "$STAGE/{app_name}/WORKSPACE" "$STAGE/{app_name}/MODULE.bazel"
mv "$STAGE/{app_name}/electron.exe" "$STAGE/{app_name}/{app_name}.exe"
mkdir -p "$STAGE/{app_name}/resources/app"
cp {main_js} "$STAGE/{app_name}/resources/app/main.js"
cp {package_json} "$STAGE/{app_name}/resources/app/package.json"
cp -R {site} "$STAGE/{app_name}/resources/app/site"
"{jar}" cMf "$PWD/{out}" -C "$STAGE" {app_name}
""".format(
        app_name = ctx.attr.app_name,
        electron_root = electron_root,
        main_js = ctx.file.main_js.path,
        package_json = ctx.file.package_json.path,
        site = site.path,
        jar = ctx.file._jar.path,
        out = out.path,
    )

    ctx.actions.run_shell(
        command = command,
        inputs = depset(
            [ctx.file.main_js, ctx.file.package_json, site],
            transitive = [ctx.attr._electron_win.files, ctx.attr._jdk_files.files],
        ),
        outputs = [out],
        mnemonic = "WindowsElectronPackage",
        progress_message = "Packaging %s for Windows x64" % ctx.attr.app_name,
    )
    return [DefaultInfo(files = depset([out]))]

windows_electron_package = rule(
    implementation = _windows_electron_package_impl,
    attrs = {
        "app_name": attr.string(mandatory = True),
        "main_js": attr.label(allow_single_file = True, mandatory = True),
        "package_json": attr.label(allow_single_file = True, mandatory = True),
        "site": attr.label(mandatory = True),
        "_electron_win": attr.label(default = Label("@electron_win64//:all")),
        "_jar": attr.label(
            default = Label("@hermetic_jdk//:jar_bin"),
            allow_single_file = True,
        ),
        "_jdk_files": attr.label(default = Label("@hermetic_jdk//:all")),
    },
    doc = "Zips the wasm app with the Windows x64 Electron runtime: unzip " +
          "on any 64-bit Windows machine and run <app_name>.exe.",
)

def electron_application(name, site, main_js, package_json, env = {}, extra_files = [], **kwargs):
    """`bazel run`-able Electron shell around a static_site target.

    Launches the hermetically downloaded Electron with the package directory
    (main.js + package.json); the site location is passed via ISO_SITE_DIR.
    """
    script_name = name + "_run.sh"
    write_file(
        name = name + "_script",
        out = script_name,
        content = [
            "#!/bin/bash",
            "set -euo pipefail",
            'RUNFILES_ROOT="$PWD/.."',
            'ELECTRON="$(cat "$RUNFILES_ROOT/$1")"',
            'APP_DIR="$RUNFILES_ROOT/$(dirname "$2")"',
            'export ISO_SITE_DIR="$RUNFILES_ROOT/$3"',
        ] + [
            'export {}="{}"'.format(key, value)
            for key, value in env.items()
        ] + [
            'exec "$ELECTRON" "$APP_DIR"',
        ],
        is_executable = True,
    )
    sh_binary(
        name = name,
        srcs = [script_name],
        args = [
            "$(rlocationpath %s)" % Label("@electron//:electron_path.txt") + "",
            "$(rlocationpath %s)" % package_json,
            "$(rlocationpath %s)" % site,
        ],
        data = [
            main_js,
            package_json,
            site,
            Label("@electron//:electron_path.txt"),
        ] + extra_files,
        **kwargs
    )


# --- Isomer adoption-level macros (docs/adoption_levels.md) ----------

# The runtime's browser-ready ES modules, served raw under runtime/;
# boot.js resolves this app's bindings at ../app_bridge.js (site root).
_ISO_RUNTIME_JS = [
    Label("//wasm/libraries/swift_ui:runtime/boot.js"),
    Label("//wasm/libraries/swift_ui:runtime/bundle_provider.js"),
    Label("//wasm/libraries/swift_ui:runtime/flat_tree.js"),
    Label("//wasm/libraries/swift_ui:runtime/dom_renderer.js"),
    # The DOM core the renderer's components run on (React DOM's part it uses).
    Label("//wasm/libraries/swift_ui:runtime/dom_core.js"),
    Label("//wasm/libraries/swift_ui:runtime/field_text.js"),
    # The web renderers' shared styling (dom_renderer.js imports it).
    Label("//wasm/libraries/swift_ui:runtime/render_style.js"),
    # `Map` drawn by the page, as images (boot.js and hot_host.js import it).
    Label("//wasm/libraries/swift_ui:runtime/map_surface.js"),
    Label("//wasm/libraries/swift_ui:runtime/react_embed.js"),
    Label("//wasm/libraries/swift_ui:runtime/raster.js"),
    Label("//wasm/libraries/swift_ui:runtime/symbols.js"),
    Label("//wasm/libraries/swift_ui:runtime/platform_services.js"),
    Label("//wasm/libraries/swift_ui:runtime/imported_files.js"),
    # The app's files over WASI, kept in IndexedDB (boot.js, hot_host.js
    # and imported_files.js import it).
    Label("//wasm/libraries/swift_ui:runtime/file_system.js"),
    # URLSession's transports over fetch and WebSocket (boot.js and
    # hot_host.js import it).
    Label("//wasm/libraries/swift_ui:runtime/network.js"),
    # CoreLocation's provider over Geolocation (boot.js and session_host.js
    # import it).
    Label("//wasm/libraries/swift_ui:runtime/location.js"),
    # `.sensoryFeedback`'s vibrations (boot.js and hot_host.js import it).
    Label("//wasm/libraries/swift_ui:runtime/haptics.js"),
    # `.onShake`'s accelerometer (boot.js imports it).
    Label("//wasm/libraries/swift_ui:runtime/shake.js"),
    # An app's wasm in parts (boot.js and session_host.js import it).
    Label("//wasm/libraries/swift_ui:runtime/split_module.js"),
    # `Font.custom`'s bundled fonts, loaded before the first frame (boot.js
    # imports it).
    Label("//wasm/libraries/swift_ui:runtime/fonts.js"),
    # The page serving the app's session to a head elsewhere (webview.html: a
    # native app's web view, web-view mode, docs/modes.md) and the session's
    # messages it reads and writes.
    Label("//wasm/libraries/swift_ui:runtime/session_host.js"),
    Label("//wasm/libraries/swift_ui:runtime/session_messages.js"),
    # Isomer's Metal executor: the only navigator.gpu code.
    Label("//metal/runtime:runtime_js"),
]

# What Isomer's hosts look up in a reactor by name: swift_ffi's entries and
# the iso_hot bridge (WasmView's, Android's, the web's feature bundles).
ISOMER_HOST_ENTRIES = HOST_ENTRIES + ["iso_hot_*"]

# What a shipped reactor leaves out of ICU's data (icu_data_library), by
# item (without the package's prefix):
#   - the converters of legacy character sets (5.7 MB): converting from or
#     to one (Shift JIS, a Windows code page) fails; Unicode's forms, ASCII
#     and Latin-1 need no data;
#   - the dictionaries for finding words in Chinese, Japanese, Thai, Lao,
#     Khmer and Burmese text (3 MB): there words are then found
#     character by character.
# Nothing a locale formats or sorts with: every locale's data stays.
ICU_DROP = [
    "*.cnv",
    "brkitr/*.dict",
]

def icu_data_library(name, wasm, drop = ICU_DROP, locales = None, visibility = None):
    """ICU's data for a reactor, less `drop` (fnmatch patterns over its items'
    names; ICU_DROP by default): a cc_library (`<name>`, whole) defining the
    same symbol as the SDK's ICU archive, whose member is then never
    loaded. `wasm` is the reactor linked with every symbol exported (the
    data is read from it: tools/wasm/icu_data). Add it to the deps of the
    shipped link only. A reactor without ICU gets a library defining
    nothing. `locales` (language codes) keeps only those languages' locale
    data (tools/wasm/icu_data).

    The full Foundation links all of ICU's data: 34 MB of Visor's 60 MB
    reactor, 13 MB of its 21 MB compressed.
    """
    native.genrule(
        name = name + "_object",
        srcs = [wasm],
        outs = [name + ".o"],
        cmd = "$(location %s) $< $@ %s > /dev/null" % (
            Label("//tools/wasm/icu_data"),
            " ".join(["'%s'" % pattern for pattern in drop] +
                     (["locales=%s" % ",".join(locales)] if locales else [])),
        ),
        tools = [Label("//tools/wasm/icu_data")],
        tags = ["manual"],
    )
    cc_library(
        name = name,
        srcs = [":" + name + "_object"],
        alwayslink = True,
        tags = ["manual"],
        visibility = visibility,
    )

def web_runtime(name, bridge, **kwargs):
    """The scripts of a page that starts a wasm app on Isomer, as a directory.

    It has what an `isomer_web_app` site has but its page, its assets and the
    app's wasm: `app_bridge.js` (`bridge`: the bindings, `ffi_generate`'s),
    the runtime it imports, hot_host.js, and `runtime/`, boot.js among them.
    `@isomer//wasm/libraries/swift_ui:web_runtime` is the one for an app
    that adds no bindings of its own.
    """
    assemble_directory(
        name = name,
        spec = {
            bridge: "app_bridge.js",
            Label("//swift_ffi/runtime/js:swift_ffi_runtime.js"): "swift_ffi_runtime.js",
            Label("//wasm/libraries/swift_ui:runtime/hot_host.js"): "hot_host.js",
        } | {
            js: "runtime/" + ("isomer_metal_webgpu.js" if js.name == "runtime_js" else js.name.removeprefix("runtime/"))
            for js in _ISO_RUNTIME_JS
        },
        **kwargs
    )

def isomer_web_app(
        name,
        swift_library,
        index,
        assets = [],
        fonts = [],
        notices = [],
        extra_pages = [],
        query = "renderer=dom",
        icu_locales = None,
        pages = None,
        prerender = False,
        site_visibility = None,
        check_site_imports = True,
        visibility = None):
    """An Isomer web application: generates the wasm reactor and its
    JavaScript bindings from `swift_library` (the app's SwiftUI code,
    alwayslink, deps on //wasm/libraries/swift_ui), assembles the static site
    around `index`, and declares a `bazel run` dev server. Swift and Bazel
    alone build it: no Python, Node or TypeScript (since 0.54).
    `icu_locales` (language codes) keeps only those languages' ICU locale
    data in an app that has ICU. `fonts` are .ttf/.otf files for
    `Font.custom`, served from the site's fonts/ and loaded before the first
    frame; a font is found by its PostScript, full or family name (as on
    iOS) or its file's name (runtime/fonts.js). `notices` are the files with
    the app's own third-party notices, served from the site's root beside
    IsomerThirdPartyNotices.txt, which every site has
    (docs/third_party_notices.md). `prerender` writes the app's first screen
    into the page as HTML while the site is built (tools/wasm/prerender), for
    the DOM renderer: a visitor, or a search engine that runs no wasm, reads
    it before the app has loaded, and the app's first frame takes its place.
    The app is started for it, light and dark, at every width of the window,
    with nothing stored and no network but the site's own files.
    `pages` (a `site_pages` target, tools/site_docs/defs.bzl) gives the site a
    page at each of its addresses, `index` with that page's title and
    description: the app shows what the address asks for (`.onOpenURL`), and
    each page is prerendered as the app draws it there.

    Built with `-c opt`, the app's module goes through Binaryen's wasm-opt,
    which takes a third off it (README, "Web release size"), and with
    `prerender` too it comes in parts: app.wasm with what the first screen
    runs, and the rest, which the page downloads behind it (tools/wasm/split).

    Declares:
      <name>       `bazel run` dev server opening `index` with `query`
      <name>_site  the static site directory (for Electron wrappers etc.)
    """
    # The bridge is ES modules as generated: app_bridge.js (the bindings,
    # named so boot.js's `../app_bridge.js` import resolves at the site
    # root), swift_ffi_runtime.js (the shared runtime it imports), and the
    # app_bridge.wasm reactor; their .d.ts beside them stay out of the site.
    js_swift_wasm_library(
        name = "app_bridge",
        # Shipped exporting only what the page calls (swift_ffi's entries),
        # read from a link exporting everything: exported whole, a module
        # kept every function and value in the program (Visor's: 83 MB, of
        # which 10 MB of export names), where the page calls some sixty.
        exports = "host",
        export_entries = ISOMER_HOST_ENTRIES,
        # ICU's data, less what ICU_DROP leaves out (an app on the -i18n
        # Swift SDK; nothing for one on the plain SDK, which links no ICU).
        reactor_deps = [":app_bridge_icu"],
        linkopts = [
            # wasm-ld defaults the linear stack to ~1 MiB, which Swift's deeply
            # recursive view-tree / generic-metadata instantiation overflows.
            "-Xlinker",
            "-z",
            "-Xlinker",
            "stack-size=16777216",
        ] + select({
            # Optimized, without its function names (9.6 MB of Visor's): a
            # build to debug keeps them for the browser's stack traces.
            Label("//tools/wasm:opt"): ["-Xlinker", "--strip-all"],
            "//conditions:default": [],
        }),
        module_name = "SwiftUI",
        swift = swift_library,
    )

    icu_data_library(
        name = "app_bridge_icu",
        wasm = ":app_bridge_all.wasm",
        # With ICU (the -i18n Swift SDK's Foundation, which links the SDK's
        # ICU): only these languages' locale data, when given.
        locales = icu_locales,
    )

    static_site(
        name = name + "_site",
        assets = assets,
        extra_pages = extra_pages + [
            # The page a native app runs this app in, out of sight, drawing
            # it over the session protocol (web-view mode, docs/modes.md).
            Label("//wasm/libraries/swift_ui:webview.html"),
        ],
        fonts = fonts,
        index = index,
        notices = notices,
        pages = pages,
        prerender_node = Label("//tools/wasm/prerender:node") if prerender else None,
        # The generic iso_hot host sits at the site root beside the ffi
        # runtime it imports (it runs feature bundles compiled outside bazel —
        # Shaker's user builds on the web).
        root_js = [":app_bridge", Label("//wasm/libraries/swift_ui:runtime/hot_host.js")],
        runtime_js = _ISO_RUNTIME_JS,
        visibility = site_visibility,
        wasm = ":app_bridge.wasm",
        wasm_opt = select({
            Label("//tools/wasm:opt"): Label("//tools/wasm_mixed:wasm_opt"),
            "//conditions:default": None,
        }),
        wasm_split = select({
            Label("//tools/wasm:opt"): Label("//tools/wasm_mixed:wasm_split"),
            "//conditions:default": None,
        }) if prerender else None,
    )

    # Every module the site's pages import is in it (a missing one leaves
    # the page blank). A site that is whole only once combined with another
    # (`combine_sites`) opts out and declares the test on the combination.
    if check_site_imports:
        site_imports_test(
            name = name + "_site_imports_test",
            site = ":%s_site" % name,
            entries = ["index.html", "webview.html"],
        )

    web_server(
        name = name,
        query = query,
        site = ":%s_site" % name,
        visibility = visibility,
    )

def reactor_artifact(name, wasm, visibility = None):
    """The reactor a host bundles: an alias `<name>` to `wasm`, the reactor's
    `transition_binary` (its output is `<x>.wasm`).

    Apps put `:<name>` in their resources/assets, named after the resource the
    host looks up (e.g. `example_full`). Until 0.38 `--config=release` swapped
    in a wamrc-lowered native `.aot` here; WasmKit, the engine on every host
    since, interprets the `.wasm` itself.
    """
    native.alias(
        name = name,
        actual = wasm,
        visibility = visibility,
    )

def _assemble_directory_impl(ctx):
    out = ctx.actions.declare_directory(ctx.label.name)
    commands = []
    inputs = []
    for target, dest in ctx.attr.spec.items():
        files = target[DefaultInfo].files.to_list()
        if len(files) != 1:
            fail("assemble_directory: %s must yield exactly one file" % target.label)
        inputs.append(files[0])
        commands.append("mkdir -p $(dirname %s/%s)" % (out.path, dest))
        commands.append("cp %s %s/%s" % (files[0].path, out.path, dest))
    ctx.actions.run_shell(
        inputs = inputs,
        outputs = [out],
        command = " && ".join(commands),
        mnemonic = "AssembleDirectory",
        progress_message = "Assembling %s" % ctx.label,
    )
    return [DefaultInfo(files = depset([out]))]

assemble_directory = rule(
    implementation = _assemble_directory_impl,
    attrs = {
        "spec": attr.label_keyed_string_dict(
            allow_files = True,
            mandatory = True,
            doc = "file label -> destination path inside the directory",
        ),
    },
    doc = "Copies each labeled file to its destination path inside one tree artifact.",
)

def site_imports_test(name, site, entries = ["index.html"], optional = [], **kwargs):
    """Fails when a site's directory lacks a module its pages import.

    A browser drops a page's whole module graph over one missing file, so the
    page is blank and only the console says why. Declare this beside every
    site assembled from a list of files (`assemble_directory`): when the
    runtime gains an import, the test names the file the list has to gain.

    `site` is the directory target; `entries` the pages or modules to walk
    from, relative to it; `optional` the modules a page imports dynamically
    and this site deliberately leaves out.
    """
    _tool_test(
        name = name,
        tool = Label("//tools/wasm/site_imports_check"),
        size = "small",
        args = ["$(rootpath %s)" % site] + entries + (["--optional"] + optional if optional else []),
        data = [site],
        **kwargs
    )

def _wasm_platform_transition_impl(_settings, attr):
    return {"//command_line_option:platforms": [attr.platform]}

_wasm_platform_transition = transition(
    implementation = _wasm_platform_transition_impl,
    inputs = ["//command_line_option:platforms"],
    outputs = ["//command_line_option:platforms"],
)

_PER_MODULE_SWIFTCOPT = str(Label("@rules_swift//swift:per_module_swiftcopt"))

# The core of SwiftUI in Isomer's Swift package, by the label rules_swift
# reads its copts under (tools/library_evolution/defs.bzl).
_NO_SWIFTUI_MACROS = "{}=-DISOMER_NO_SWIFTUI_MACROS".format(
    Label("@swiftpkg_isomer//:IsomerSwiftUICore.rspm.__impl"),
)

def _wasm_sdk_transition_impl(settings, attr):
    copts = list(settings[_PER_MODULE_SWIFTCOPT])
    if not attr.swiftui_macros and _NO_SWIFTUI_MACROS not in copts:
        copts.append(_NO_SWIFTUI_MACROS)
    return {
        "//command_line_option:platforms": [attr.platform],
        _PER_MODULE_SWIFTCOPT: copts,
    }

_wasm_sdk_transition = transition(
    implementation = _wasm_sdk_transition_impl,
    inputs = [_PER_MODULE_SWIFTCOPT],
    outputs = ["//command_line_option:platforms", _PER_MODULE_SWIFTCOPT],
)

_SWIFT_TOOLCHAIN_TYPE = Label("@rules_swift//toolchains:toolchain_type")
_CC_TOOLCHAIN_TYPE = Label("@bazel_tools//tools/cpp:toolchain_type")

def _wasm_toolchain_files_impl(ctx):
    # The wasm Swift toolchain's own inputs: the Swift SDK bundle (its WASI
    # sysroot and static resources, Foundation's family among them) and the
    # host compiler. The bundle's filegroup is private to rules_swift's
    # repository; toolchain resolution reaches it.
    files = []
    toolchain = ctx.toolchains[_SWIFT_TOOLCHAIN_TYPE].swift_toolchain
    for config in toolchain.tool_configs.values():
        for tool in config.additional_tools:
            if type(tool) == "File":
                files.append(tool)

    # And the C toolchain's: the linker (lld) the Swift toolchain links with.
    transitive = []
    cc = ctx.toolchains[_CC_TOOLCHAIN_TYPE]
    if cc:
        transitive.append(cc.cc.all_files)
    return [DefaultInfo(files = depset(files, transitive = transitive))]

wasm_toolchain_files = rule(
    implementation = _wasm_toolchain_files_impl,
    toolchains = [
        _SWIFT_TOOLCHAIN_TYPE,
        config_common.toolchain_type(_CC_TOOLCHAIN_TYPE, mandatory = False),
    ],
    doc = "The files of the Swift and C toolchains resolved for the target " +
          "platform (built for wasm32: the host compiler, lld and the wasm " +
          "Swift SDK among them). wasm_sdk_bundle takes the SDK's Foundation " +
          "from them; a check that compiles against a bundle, its tools.",
)

# The Swift SDK's Foundation family, which wasm_sdk_bundle carries. Since 0.56
# Foundation on the web is the Swift SDK's (Isomer's Swift SDKs,
# docs/hermetic_toolchains.md): nothing in a build depends on a Foundation
# of Bazel's, so the bundle's deps bring none, and a compiler that carries a
# wasm SDK's resources of its own (Shaker's staged ones: corelibs'
# Foundation, or none) would meet another Foundation than the bundle's
# SwiftUI was built against. So the bundle carries the registered SDK's:
# its modules, its C modules and its archives, as it carried
# @isomer//:foundation's before.
#
# Modules (wasi/<Name>.swiftmodule/<triple>.swiftmodule): the plain SDK's,
# then the -i18n one's (FoundationInternationalization), when there.
_SDK_FOUNDATION_MODULES = [
    "Combine",
    "CoreGraphics",
    "DequeModule",
    "Foundation",
    "FoundationEssentials",
    "FoundationNetworking",
    "InternalCollectionsUtilities",
    "IsomerDispatchTime",
    "IsomerFoundation",
    "OrderedCollections",
    "_RopeModule",
]
_SDK_I18N_MODULES = [
    "FoundationInternationalization",
    "IsomerFoundationInternationalization",
]

# Dispatch on wasm (Isomer's Swift SDKs since 6.4.2.6): Foundation is built
# against it, so a compile that imports Foundation needs its module, and the
# link its archive (Foundation's own archive doesn't carry it). An SDK from
# before it has neither.
_SDK_DISPATCH_MODULES = ["Dispatch"]
_SDK_DISPATCH_ARCHIVES = ["libDispatch.a"]

# C modules: the SDK's directory (its headers and module map) → the
# module's name. ICU's headers include each other as
# <_foundation_unicode/…>, so the directory keeps its name in the bundle.
_SDK_FOUNDATION_CLANG_MODULES = {"_FoundationCShims": "_FoundationCShims"}
_SDK_I18N_CLANG_MODULES = {"_foundation_unicode": "_FoundationICU"}

# The archives the link takes them from, in link order. Foundation's carries
# IsomerFoundation, IsomerDispatchTime and the thread identity's C,
# FoundationEssentials' the collections and the C shims: the SDK's archives
# of those alone repeat them (a whole-archive link of both fails on
# duplicate symbols), so they stay out.
_SDK_FOUNDATION_ARCHIVES = [
    "libFoundationNetworking.a",
    "libFoundation.a",
    "libFoundationEssentials.a",
    "libCoreGraphics.a",
    "libCombine.a",
]
_SDK_I18N_ARCHIVES = [
    "libIsomerFoundationInternationalization.a",
    "libFoundationInternationalization.a",
    "lib_FoundationICU.a",
]

_SWIFT_STATIC = "/swift.xctoolchain/usr/lib/swift_static/"

def _sdk_foundation(files):
    """The Foundation family among the wasm toolchains' `files`: a struct of
    `modules` (name → .swiftmodule), `clang_modules` (name → struct of the
    bundle's directory, headers and module map) and `archives` (in link
    order), or None when the SDK has no Foundation of Isomer's."""
    swiftmodules = {}
    archives = {}
    clang_files = {}
    for f in files:
        if _SWIFT_STATIC not in f.path:
            continue
        before, rest = f.path.split(_SWIFT_STATIC, 1)
        triple = before.split("/")[-1]
        if not triple.startswith("wasm32-"):
            continue
        parts = rest.split("/")
        if len(parts) == 3 and parts[0] == "wasi" and parts[1].endswith(".swiftmodule") and parts[2] == triple + ".swiftmodule":
            swiftmodules[parts[1][:-len(".swiftmodule")]] = f
        elif len(parts) == 2 and parts[0] == "wasi" and parts[1].endswith(".a"):
            archives[parts[1]] = f
        elif len(parts) == 2 and (parts[0] in _SDK_FOUNDATION_CLANG_MODULES or parts[0] in _SDK_I18N_CLANG_MODULES):
            clang_files.setdefault(parts[0], []).append(f)
    if "Foundation" not in swiftmodules or "IsomerFoundation" not in swiftmodules:
        return None
    module_names = list(_SDK_FOUNDATION_MODULES)
    clang_names = dict(_SDK_FOUNDATION_CLANG_MODULES)
    archive_names = list(_SDK_FOUNDATION_ARCHIVES)
    if "FoundationInternationalization" in swiftmodules:
        module_names += _SDK_I18N_MODULES
        clang_names.update(_SDK_I18N_CLANG_MODULES)
        archive_names += _SDK_I18N_ARCHIVES
    if "Dispatch" in swiftmodules:
        module_names += _SDK_DISPATCH_MODULES
        archive_names += _SDK_DISPATCH_ARCHIVES
    missing = [name for name in module_names if name not in swiftmodules]
    missing += [name for name in clang_names if name not in clang_files]
    missing += [name for name in archive_names if name not in archives]
    if missing:
        fail("wasm_sdk_bundle: the wasm Swift SDK's Foundation has no %s (is one of Isomer's Swift SDKs registered? README, \"Isomer's Swift SDKs\")" % ", ".join(missing))
    clang_modules = {}
    for directory, name in clang_names.items():
        module_map = [f for f in clang_files[directory] if f.basename == "module.modulemap"]
        if not module_map:
            fail("wasm_sdk_bundle: the wasm Swift SDK's %s has no module.modulemap" % directory)
        clang_modules[name] = struct(
            directory = directory,
            headers = [f for f in clang_files[directory] if f.basename != "module.modulemap"],
            module_map = module_map[0],
            # The bundle's include/, so <_foundation_unicode/…> resolves.
            include = "include",
        )
    return struct(
        modules = {name: swiftmodules[name] for name in module_names},
        clang_modules = clang_modules,
        archives = [archives[name] for name in archive_names],
    )

def _wasm_sdk_bundle_impl(ctx):
    # The transitive .swiftmodules (what user code compiles AGAINST) and the
    # transitive static archives (what the user's object links WITH), in
    # topological order, under the wasm32 transition.
    modules = {}
    # Clang modules the Swift modules import (e.g. swift_ffi's `SwiftABI` C
    # ABI header): shipped as include/<Name>/{headers, module.modulemap} so
    # the out-of-band compile can resolve them (-fmodule-map-file).
    clang_modules = {}
    for dep in ctx.attr.deps:
        for module in dep[SwiftInfo].transitive_modules.to_list():
            if module.swift and module.swift.swiftmodule:
                modules[module.name] = module.swift.swiftmodule
            elif module.clang:
                cc = module.clang.compilation_context or module.compilation_context
                if cc:
                    headers = list(cc.direct_public_headers) or cc.headers.to_list()
                    if headers:
                        # The module's own map when it has one beside its
                        # headers (a map Bazel generates names them by paths
                        # from where it was written): it knows which headers
                        # are textual (_FoundationCShims' unguarded .inc.h,
                        # included twice as a `header`).
                        own_map = module.clang.module_map if type(module.clang.module_map) == "File" else None
                        if own_map and any([h.dirname != own_map.dirname for h in headers]):
                            own_map = None
                        clang_modules[module.name] = struct(
                            directory = module.name,
                            headers = headers,
                            module_map = own_map,
                            include = "include/" + module.name,
                        )
    # One archive a library: the same library built in two configurations
    # (the slim SwiftUI's "own_swift_ui" beside the default one, whose
    # libraries below SwiftUI are the same build) is one archive, or the link
    # pulls objects from both and fails on duplicate symbols. Its short path
    # is the library's whatever the configuration.
    archives = []
    seen = {}
    for dep in ctx.attr.deps:
        for linker_input in dep[CcInfo].linking_context.linker_inputs.to_list():
            for lib in linker_input.libraries:
                file = lib.static_library or lib.pic_static_library
                if file and file.short_path not in seen:
                    seen[file.short_path] = True
                    archives.append(file)

    # The Swift SDK's Foundation family (above), unless the deps bring a
    # Foundation of their own.
    if ctx.attr.sdk_foundation and "Foundation" not in modules:
        foundation = _sdk_foundation(ctx.files._toolchain_files)
        if not foundation:
            fail("wasm_sdk_bundle: the wasm Swift SDK has no Foundation of Isomer's (is one of Isomer's Swift SDKs registered? README, \"Isomer's Swift SDKs\"); sdk_foundation = False bundles none")
        for name, swiftmodule in foundation.modules.items():
            modules[name] = swiftmodule
        for name, clang_module in foundation.clang_modules.items():
            clang_modules[name] = clang_module
        archives.extend(foundation.archives)

    out = ctx.actions.declare_directory(ctx.label.name)
    manifest = struct(
        modules = [
            struct(name = name, path = "modules/%s.swiftmodule" % name)
            for name in sorted(modules.keys())
        ],
        # Indexed to keep link order while avoiding basename collisions.
        archives = [
            "lib/%d_%s" % (i, f.basename)
            for i, f in enumerate(archives)
        ],
        clang_modules = [
            struct(
                name = name,
                modulemap = "include/%s/module.modulemap" % clang_modules[name].directory,
                include = clang_modules[name].include,
            )
            for name in sorted(clang_modules.keys())
        ],
    )
    commands = ["mkdir -p {out}/modules {out}/lib".format(out = out.path)]
    for name in sorted(clang_modules.keys()):
        directory = clang_modules[name].directory
        commands.append("mkdir -p {out}/include/{directory}".format(out = out.path, directory = directory))
        for h in clang_modules[name].headers:
            commands.append("cp %s %s/include/%s/%s" % (h.path, out.path, directory, h.basename))
        if clang_modules[name].module_map:
            commands.append("cp %s %s/include/%s/module.modulemap" % (clang_modules[name].module_map.path, out.path, directory))
            continue
        # printf, not a heredoc: this runs mid-chain (" && "), where a
        # heredoc terminator would never match and swallow the rest.
        lines = ["module %s {" % name] + [
            "  header \"%s\"" % h.basename
            for h in clang_modules[name].headers
        ] + ["  export *", "}"]
        commands.append("printf '%s\\n' {lines} > {out}/include/{directory}/module.modulemap".format(
            lines = " ".join(["'%s'" % line for line in lines]),
            out = out.path,
            directory = directory,
        ))
    for name in sorted(modules.keys()):
        commands.append("cp {src} {out}/modules/{name}.swiftmodule".format(
            src = modules[name].path,
            out = out.path,
            name = name,
        ))
    for i, f in enumerate(archives):
        commands.append("cp %s %s/lib/%d_%s" % (f.path, out.path, i, f.basename))
    # The SDK's files are read-only in its repository; the copies needn't be.
    commands.append("chmod -R u+w %s" % out.path)
    # The manifest, with the host's entries ("exports") added: a link with
    # them and --gc-sections keeps what the hosts reach, not every function
    # of every archive.
    base_manifest = ctx.actions.declare_file(ctx.label.name + "_manifest.json")
    ctx.actions.write(base_manifest, json.encode_indent(manifest))
    commands.append("{tool} {base} {out}/manifest.json {archives} -- {patterns}".format(
        tool = ctx.executable._sdk_exports.path,
        base = base_manifest.path,
        out = out.path,
        archives = " ".join(["%s/lib/%d_%s" % (out.path, i, f.basename) for i, f in enumerate(archives)]),
        patterns = " ".join(["'%s'" % p for p in ISOMER_HOST_ENTRIES]),
    ))
    header_inputs = []
    for clang_module in clang_modules.values():
        header_inputs.extend(clang_module.headers)
        if clang_module.module_map:
            header_inputs.append(clang_module.module_map)
    ctx.actions.run_shell(
        inputs = list(modules.values()) + archives + header_inputs + [base_manifest],
        tools = [ctx.executable._sdk_exports],
        outputs = [out],
        command = " && ".join(commands),
        mnemonic = "WasmSdkBundle",
        progress_message = "Bundling wasm SDK %s" % ctx.label,
    )
    return [DefaultInfo(files = depset([out]))]

wasm_sdk_bundle = rule(
    implementation = _wasm_sdk_bundle_impl,
    attrs = {
        "deps": attr.label_list(
            cfg = _wasm_sdk_transition,
            providers = [SwiftInfo, CcInfo],
            mandatory = True,
        ),
        "platform": attr.label(mandatory = True),
        "swiftui_macros": attr.bool(
            default = True,
            doc = "Off for an SDK whose compiler can run no compiler plugin " +
                  "(one in a browser or on a phone): SwiftUI in it declares " +
                  "`State` as the property wrapper alone and has no `@Entry` " +
                  "(docs/swiftui_macros.md).",
        ),
        "sdk_foundation": attr.bool(
            default = True,
            doc = "Carry the registered wasm Swift SDK's Foundation, CoreGraphics " +
                  "and Combine (with FoundationInternationalization and ICU from " +
                  "the -i18n SDK): their modules, C modules and archives. On by " +
                  "default; skipped when `deps` bring a Foundation of their own.",
        ),
        "_sdk_exports": attr.label(
            default = Label("//tools/wasm/sdk_exports"),
            executable = True,
            cfg = "exec",
        ),
        "_toolchain_files": attr.label(
            default = Label("//tools/wasm:wasm_toolchain_files"),
            cfg = _wasm_platform_transition,
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
    doc = "Collects `deps`' transitive wasm32 .swiftmodules + static archives, " +
          "and the registered wasm Swift SDK's Foundation family, " +
          "into one directory with a manifest.json — the compile-against/" +
          "link-with SDK an out-of-band toolchain (Shaker) uses " +
          "to build user Swift code into a `iso_hot` reactor without bazel.",
)

def _combine_sites_impl(ctx):
    out = ctx.actions.declare_directory(ctx.label.name)
    commands = ["mkdir -p " + out.path]
    inputs = []
    for target, dest in ctx.attr.sites.items():
        files = target.files.to_list()
        if len(files) != 1:
            fail("combine_sites: %s must produce exactly one site directory" % target.label)
        inputs.append(files[0])
        sub = out.path if dest in ("", ".") else out.path + "/" + dest
        commands.append("mkdir -p %s && cp -R %s/. %s/ && chmod -R u+w %s" % (sub, files[0].path, sub, sub))
    ctx.actions.run_shell(
        inputs = inputs,
        outputs = [out],
        command = " && ".join(commands),
        mnemonic = "CombineSites",
        progress_message = "Combining static sites into %s" % ctx.label.name,
    )
    return [DefaultInfo(files = depset([out]))]

combine_sites = rule(
    implementation = _combine_sites_impl,
    attrs = {
        "sites": attr.label_keyed_string_dict(
            allow_files = True,
            doc = "static_site directories → the subdirectory each lands in ('.' = the root).",
        ),
    },
    doc = "One static site out of several: e.g. a front page at the root and an app under a subdirectory.",
)
