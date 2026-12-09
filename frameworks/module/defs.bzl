"""What isomer_frameworks' flag is when a root hasn't set it."""

def _unset_impl(_ctx):
    fail("""
@isomer_frameworks//:isomer is not set, so Isomer's SwiftUI (and the rest of
Apple's frameworks off Apple) isn't in this build, which isn't for an Apple
platform. Depend on isomer and add this line to your .bazelrc:

    build --@isomer_frameworks//:isomer=@isomer//:swift_ui

(isomer's docs/platform_modules.md, "Libraries shared with Apple-only graphs")
""")

unset = rule(
    implementation = _unset_impl,
    doc = "Fails, naming the .bazelrc line to add: isomer_frameworks' flag unset off Apple.",
)
