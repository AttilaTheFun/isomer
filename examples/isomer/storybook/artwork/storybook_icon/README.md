# Storybook icon

`Storybook.icon` is the Icon Composer document for the Storybook: an open
book on a deep indigo ground, code on its left page and the controls it
makes on its right, in the Playground's orange, blue and purple. The iOS
and Mac apps compile it through `app_icons`. `Storybook-1024.png` is its
1024 px export for the web site's favicon and touch icon, and
`ic_launcher.png` that at 192 px for Android; regenerate them after an edit
with Icon Composer's own ictool (the one in Xcode's usr/bin rejects these
flags):

    "/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool" \
      Storybook.icon --export-image --output-file Storybook-1024.png \
      --platform iOS --rendition Default --width 1024 --height 1024 --scale 1
    sips -z 192 192 Storybook-1024.png --out ic_launcher.png

## Xcode's own images of it

`Storybook.icon/Flattened` holds the icon as Xcode draws it on a Mac: a PNG
for each of its 16 images, and `index.json`, with the digest of the icon's
sources and the Xcode that drew them. The published iPhone and Mac apps are
built in juicebox, whose emulated GPU draws an icon a level or two off here
and there, so the release job puts these images in before it signs the apps
(build_tools' `icons put`, `//tools/ci_tools:icons` in the examples' module).
It fails when the icon's sources changed since, the apps were built with
another Xcode, an image is missing, or anything but the icon's pixels would
change. The Storybook's other catalog (`isomer/storybook/assets`, iso-glyph
and iso-logo) shares the apps' `Assets.car`, so the job names it (`--catalog`).

Render them again after any change to the icon, and for each new Xcode, on a
Mac with that Xcode (never in juicebox), from `examples`:

    bazel run //tools/ci_tools:icons -- render isomer/storybook/artwork/storybook_icon/Storybook.icon

Without a Mac, CI leases one: push the branch, then

    gh workflow run build.yml --ref <branch> -f run=icons

and unpack the run's `icon` artifact over the folder
(`gh run download <run> -n icon -D examples/isomer/storybook/artwork/storybook_icon/Storybook.icon/Flattened`).
Commit the folder with the change that asked for it.
