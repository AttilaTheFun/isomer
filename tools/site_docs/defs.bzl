"""Public Swift reference data and page metadata for a SwiftUI web site."""

load("@rules_swift//swift:providers.bzl", "SwiftInfo")

_INDEX = Label("//tools/site_docs:index")
_TRIPLE = "wasm32-unknown-wasip1"

def _wasm_impl(_settings, _attr):
    return {"//command_line_option:platforms": [str(Label("//swift_ffi/rules:wasm32-wasip1"))]}

_wasm = transition(
    implementation = _wasm_impl,
    inputs = [],
    outputs = ["//command_line_option:platforms"],
)

def _arguments(ctx):
    # A facade may be a configured alias into a SwiftPM build, and a module
    # shipped in the SDK doesn't have a SwiftCompile action at all. Collect
    # the same target modules as wasm_sdk_bundle, then use the compiler's
    # symbol graph extractor (the graph format used by DocC) for both.
    tools = ctx.files._tools
    extractor = None
    sdk = None
    resources = None
    for f in tools:
        if f.path.endswith("/usr/bin/swift-symbolgraph-extract"):
            extractor = f
        if not sdk and ("/%s/WASI.sdk/" % _TRIPLE) in f.path:
            sdk = f.path.split("/WASI.sdk/", 1)[0] + "/WASI.sdk"
        if not resources and ("/%s/swift.xctoolchain/usr/lib/swift_static/" % _TRIPLE) in f.path:
            resources = f.path.split("/swift_static/", 1)[0] + "/swift_static"
    if not extractor or not sdk or not resources:
        fail("site_docs requires swift-symbolgraph-extract and the WASI Swift SDK")
    files = []
    transitive = []
    imports = {}
    maps = {}
    for dep in ctx.attr.deps:
        for module in dep[SwiftInfo].transitive_modules.to_list():
            if module.swift and module.swift.swiftmodule:
                f = module.swift.swiftmodule
                files.append(f)
                # The extractor looks for documentation beside the module.
                # A sandbox only sees the files declared here.
                if module.swift.swiftdoc:
                    files.append(module.swift.swiftdoc)
                imports[f.dirname] = True
            elif module.clang:
                cc = module.clang.compilation_context or module.compilation_context
                if cc:
                    transitive.append(cc.headers)
                if type(module.clang.module_map) == "File":
                    files.append(module.clang.module_map)
                    maps[module.clang.module_map.path] = True
    flags = [
        "-target",
        _TRIPLE,
        "-minimum-access-level",
        "public",
        "-skip-synthesized-members",
    ]
    for directory in imports:
        flags.extend(["-I", directory])
    for path in maps:
        flags.extend(["-Xcc", "-fmodule-map-file=" + path])
    return struct(
        extractor = extractor,
        sdk = sdk,
        resources = resources,
        flags = flags,
        inputs = depset(files + tools, transitive = transitive),
    )

def _docs_impl(ctx):
    args = _arguments(ctx)
    sources = {}
    for module, reexports in ctx.attr.modules.items():
        sources[module] = [module] + reexports
    for module in ctx.attr.sdk_modules:
        sources[module] = [module]
    graphs = {}
    for name in [m for group in sources.values() for m in group] + ctx.attr.support_modules + ctx.attr.extensions:
        if name in graphs:
            continue
        directory = ctx.actions.declare_directory(ctx.label.name + ".graphs/" + name)
        graphs[name] = directory
        ctx.actions.run_shell(
            # SDK modules use the extractor directly, outside the rules_swift
            # symbol graph action that supplies these paths for library targets.
            # Relative Swift SDK paths break the compiler's virtual filesystem overlay.
            command = """
                set -eu
                out="$1"
                sdk="$PWD/$2"
                resources="$PWD/$3"
                shift 3
                mkdir -p "$out"
                cache="$(mktemp -d)"
                trap 'rm -rf "$cache"' EXIT
                "$@" -sdk "$sdk" -resource-dir "$resources" -module-cache-path "$cache" -output-dir "$out"
            """,
            arguments = [directory.path, args.sdk, args.resources, args.extractor.path, "-module-name", name] + args.flags,
            inputs = args.inputs,
            outputs = [directory],
            mnemonic = "SiteSymbolGraph",
            progress_message = "Extracting public Swift declarations for " + name,
        )
    results = []
    for module, group in sources.items():
        out = ctx.actions.declare_file(ctx.label.name + "/" + module + ".json")
        inputs = [graphs[m] for m in group + ctx.attr.support_modules + ctx.attr.extensions]
        ctx.actions.run(
            executable = ctx.executable._index,
            arguments = [
                "symbols",
                out.path,
                module,
                ",".join(group[1:]),
                ",".join(ctx.attr.support_modules),
            ] + [f.path for f in inputs],
            inputs = inputs,
            outputs = [out],
            mnemonic = "SiteReference",
            progress_message = "Indexing " + module,
        )
        results.append(out)
    return [DefaultInfo(files = depset(results))]

site_docs = rule(
    implementation = _docs_impl,
    doc = "Build one compact <Module>.json per public import for isomer_web_app assets.",
    attrs = {
        "deps": attr.label_list(cfg = _wasm, providers = [SwiftInfo], mandatory = True, doc = "Libraries to compile for WASI."),
        "modules": attr.string_list_dict(mandatory = True, doc = "Published module names mapped to their re-exported modules."),
        "sdk_modules": attr.string_list(doc = "Additional imports supplied by the SDK."),
        "support_modules": attr.string_list(doc = "Modules containing the definitions of public type aliases."),
        "extensions": attr.string_list(doc = "Modules adding public members under their own import names."),
        "_tools": attr.label(default = Label("//tools/wasm:wasm_toolchain_files"), cfg = _wasm),
        "_index": attr.label(default = _INDEX, executable = True, cfg = "exec"),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)

def _pages_impl(ctx):
    manifest = ctx.actions.declare_file(ctx.label.name + ".json")
    swift = ctx.actions.declare_file(ctx.label.name + ".swift")
    ctx.actions.run(
        executable = ctx.executable._index,
        arguments = ["pages", manifest.path, swift.path, ctx.attr.catalog],
        outputs = [manifest, swift],
        mnemonic = "SitePages",
    )
    return [DefaultInfo(files = depset([manifest])), OutputGroupInfo(swift = depset([swift]))]

_pages = rule(
    implementation = _pages_impl,
    attrs = {
        "catalog": attr.string(mandatory = True),
        "_index": attr.label(default = _INDEX, executable = True, cfg = "exec"),
    },
)

def site_pages(name, pages, modules, guides, examples, **kwargs):
    """Generate the prerender manifest and :<name>_swift for the navbar and sidebars.

    Args:
      name: Target producing a JSON array of id, title, description and path.
      pages: Map of "", quick-start, documentation and examples to (title, description).
      modules: Public import names to (title, description).
      guides: Guide slugs to (title, description).
      examples: Example slugs to (title, description).
      **kwargs: Common Bazel attributes, such as tags or visibility.
    """
    if sorted(pages.keys()) != ["", "documentation", "examples", "quick-start"]:
        fail("site_pages expects the home, quick-start, documentation and examples pages")
    catalog = []
    seen = {}
    for prefix, entries in [("", pages), ("documentation/", modules), ("documentation/", guides), ("examples/", examples)]:
        section = []
        for key, (title, description) in entries.items():
            if (prefix and not key) or key in (".", "..") or not all([c.isalnum() or c in "_-" for c in key.elems()]):
                fail("Invalid site path component: " + key)
            path = prefix + key + ("/" if key else "")
            # Two that differ only in capitals are one directory on a Mac's disk.
            if path.lower() in seen:
                fail("Site path %s is taken by %s" % (repr(path), repr(seen[path.lower()])))
            seen[path.lower()] = path
            section.append(dict(id = key, path = path, title = title, description = description))
        catalog.append(section)

    # The menus' own pages (SiteBrowser), which a phone opens before the app runs.
    for key in ["documentation", "examples"]:
        path = key + "/browse/"
        if path in seen:
            fail("Site path %s is the menu's" % repr(seen[path]))
        title, description = pages[key]
        catalog[0].append(dict(id = key + "/browse", path = path, title = "Browse " + title, description = description))
    _pages(name = name, catalog = json.encode(catalog), **kwargs)
    native.filegroup(name = name + "_swift", srcs = [":" + name], output_group = "swift", **kwargs)
