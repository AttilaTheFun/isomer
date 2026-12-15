"""`rs_swift_library`: Rust consuming a bridged module across its C ABI — the
Rust peer of `cc_swift_library`. isomer doesn't depend on rules_rust: the
caller passes its own `rust_library` rule (from its rules_rust), so a module
that never uses Rust doesn't take it."""

load(":bridge_cc_library.bzl", "bridge_cc_library")
load(":utils.bzl", "ffi_generate")

def rs_swift_library(
        name,
        swift,
        rust_library,
        module_name = None,
        deps = [],
        visibility = None,
        **kwargs):
    """Rust bindings over a `bridge_cc_library`: a `rust_library` (`:<name>`)
    of generated idiomatic Rust (v1 surface: scalars, String, byte vectors,
    structs, throwing functions).

    Takes the annotated `swift_library` directly; the C ABI layer is created
    internally (no consumer-written bridge target). `rust_library` is
    rules_rust's rule, loaded by the caller:

        load("@rules_rust//rust:defs.bzl", "rust_library")
        load("@isomer//swift_ffi/rules:rs_swift_library.bzl", "rs_swift_library")

        rs_swift_library(name = "greeter_rust", swift = ":greeter", rust_library = rust_library)
    """
    bridge_cc_library(
        name = name + "_bridge",
        swift = swift,
        module_name = module_name,
        tags = ["manual"],
    )
    ffi_generate(
        name = name + "_gen_rs",
        dep = swift,
        kind = "rust",
        output_name = name + ".rs",
        module_name = module_name,
    )
    rust_library(
        name = name,
        srcs = [":" + name + "_gen_rs"],
        crate_name = name,
        crate_root = ":" + name + "_gen_rs",
        edition = "2021",
        deps = [":" + name + "_bridge"] + deps,
        visibility = visibility,
        **kwargs
    )
