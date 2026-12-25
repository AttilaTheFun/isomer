# Third-party notices

An app built with Isomer contains other people's work: the C library in a web
app's WebAssembly, AndroidX in an Android app, Swift's own runtime. Their
licenses ask that the app carry their notices. Isomer's rules put them in for
you, in one file, `IsomerThirdPartyNotices.txt`:

| App | Where the file is |
| --- | --- |
| Web (`isomer_web_app`, `static_site`) | the site's root |
| Android (`isomer_android_app`, `isomer_android_webview_app`, and an app with an `isomer_android_library`, `isomer_wasm_android_library` or `isomer_android_aar`) | `assets/` |
| iOS and macOS | the bundle's resources |
| Linux and Windows | the program's runfiles, under `shared/notices/` |

It is the same file in every app, so it lists parts that yours may not have
(the top of it says so).

## What is left to you

- **Show it or not, as you like.** The licenses ask that the notices come with
  the app; many apps also have a page of them. The file is plain text:
  `Bundle.main` finds it on Apple's platforms, `AssetManager` on Android, and
  the page can fetch `IsomerThirdPartyNotices.txt`.
- **A Linux or Windows program copied out of Bazel's output** takes the file
  with it, from its runfiles or from `@isomer//shared/notices:IsomerThirdPartyNotices.txt`.
- **An app that Isomer's rules don't put together** (Isomer as a Swift package
  in Xcode, or a site or an APK assembled by rules of your own) copies
  [shared/notices/IsomerThirdPartyNotices.txt](../shared/notices/IsomerThirdPartyNotices.txt)
  from the release it uses.
- **What you add yourself**: your own dependencies, fonts and icons aren't in
  Isomer's file. Put their notices in a file of your own, under another name,
  beside it:

```starlark
isomer_web_app(
    name = "app",
    notices = ["MyAppNotices.txt"],  # the site's root
    …
)

isomer_android_app(
    name = "app",
    assets = [":images", "MyAppNotices.txt"],  # assets/
    …
)

ios_application(
    name = "app",
    resources = ["MyAppNotices.txt"],
    …
)
```

  The Storybook does so for its fonts and its crash reporter
  (`//isomer/storybook:notices` in `examples/`).

## Keeping the list right

[shared/notices/parts.json](../shared/notices/parts.json) lists each part: its
version, what it is for, the platforms that have it, its license, and the URL
of its own license and notice files at that version. `leftOut` names the
dependencies that no app contains, and why. The file is written from it:

```sh
bazel run --symlink_prefix=/ //tools/notices -- write "$PWD"
```

`//tools/notices:check_test` needs no network. It fails when a Swift package,
an Android library or an archive in `MODULE.bazel` is added or moves and the
list doesn't follow. It can't see code copied into Isomer's own sources, or
what a new Swift toolchain or NDK brings: list those by hand, in the same
change.

`//isomer/tests/notices` (in `examples/`) opens the built apps and fails for
one without the file.
