# The Android Storybook on apksim

CI checks the Compose Storybook on Android with
[apksim](https://github.com/aglose/apksim) (Apache-2.0): Android 17's
framework and an app's own code, its native libraries too, run headless in
one JVM, with no emulator and no KVM. CI's image carries it at
`/opt/apksim`, built from source at a pinned tag.

`apksim_storybook` works in five steps:

1. It launches the Storybook's APK on apksim, with its control channel.
2. It opens every story in the sidebar's order, by its link
   (`iso://story/<id>`).
3. It waits until the story settles: no frame wanted and nothing due on the
   main thread.
4. It takes a picture of the story.
5. It compares that picture with main's.

```sh
cd examples
bazel run @isomer//tools/android/apksim_storybook -- \
  --apk-target //isomer/android/storybook_android_application:storybook_android_application_apk \
  --storybook isomer/storybook --out ../.ci/apksim [--goldens ../.ci/apksim-main]
```

- **Runs are stable.** apksim draws the same pixels run after run, so a
  picture that differs from main's is the change's own. The run fails when:
  - the app ends;
  - a story draws nothing;
  - a settled story's picture differs from main's;
  - two pictures can't be compared (apksim's diff gives no answer).
- **Which pictures count.** A pull request compares against its base, a
  release against its own commit. Both use the exact main cache
  (`apksim-main-<commit>`, which a release run on main saves) or, on a
  miss, the pictures of that tree (`apksim-tree-<tree>`, kept for 14 days).
  A PR cache is not visible to another PR. The tree artifact must come from
  a successful `pr` job of this repository whose head had the tree that was
  merged. The reader checks the run, the tree, the archive and the files
  against the base's Storybook. It reads those pictures only for comparison,
  outside the checkout. They never supply the release's pictures, apps or
  site. `reference/` here is that reader, CI's step before this one.
- **No pictures kept.** When neither source has the exact set, as after 14
  days, the job makes it: it checks out the base commit, runs that commit's
  own `apksim_storybook`, and goes back to its checkout. Nothing has to be
  started by hand. In a release the base is the commit itself, so there the
  comparison then only shows that two runs draw the same. A kept set that
  isn't what it is said to be fails the check instead. A run comparing no
  stories fails too. A release takes no list and permits no differences.
- **Changing pictures on purpose:** a pull request lists what its pictures
  do in `expected-changes.txt` here, one `<kind> <story>` a line
  (`--expected-changes`). The run passes only when it finds exactly that:
  - `changed`: settled, and drawn otherwise than main's;
  - `new`: main has no picture of it. When the base has the story all the
    same, only this line lets its picture be missing there;
  - `gone`: main has a picture of it, and it isn't a story any more;
  - `unsettled`: it settled in main's run (`unsettled.txt`) and doesn't now.

  Otherwise the summary says what the list would be. Look at each picture
  before it goes in; the `diff-<id>.png` maps show what moved. A picture
  that couldn't be compared fails the run, listed or not. The label
  `android-pictures-change` is a mark for people and changes nothing here.
- **A list is one pull request's.** It counts only when the file differs from
  the base's, so the one an earlier pull request left is no list. Replace it
  whole. If it would come out the same as the one before, say why these
  pictures change in a comment (`#`), and the file differs.
- **Spinners:** a story that never settles, such as an indeterminate
  spinner, is pictured but not compared.
- **Speed:** about 85 s for the 104 stories on a Nimbus runner, with a peak
  of 0.3 GB. Waydroid took 199 s for its 16 stories and 488 s for the
  proof's pictures.

## What stays on Waydroid

Work that wakes the main thread from another thread runs on apksim too:
its looper never fires the file-descriptor events Isomer's main-queue
eventfd uses, so the startup check (#652) hands that wake to a watcher
thread there. `.task`, `state.task` and the wasm page app settle on apksim
as on a phone.

apksim is not a whole Android system. These run on a real Android
(Waydroid in the release job: `tools/ci/hosted_android_test.sh`,
`hosted_headful_test.sh`, the proof):

- **Web views:** apksim has no browser engine, so a page stays blank. The
  web-view Storybook (`webview.apk`) and `isomer.webview` are affected.
- **The headful driver,** which drives the app from outside, as the
  proof's and the headful tests' runs do.
- **GL surfaces:** a `GLSurfaceView` draws nothing on apksim. The GPU
  renderer and SwiftMap's map surface are affected.
- **The release's Android proof,** with the system bars as a phone draws
  them.

## Insets

`tools/android/apksim_insets` is another check on apksim. Android tells an
app the window's insets just after the first frame, and again whenever a
system bar or the keyboard comes or goes, and no view may lose its state at
that. The check opens one screen for each container
(`examples/isomer/android/insets_probe_android_application`), changes the
insets, and fails if a view that was on screen is made again.
Its last screens hold navigation stacks in a grid, in a `ViewThatFits` and with
`.fixedSize()`: it fails there if the app ends, or if a stack that has room
doesn't show its view.
`tools/ci/container_build.sh pr` runs it.

```sh
cd examples
bazel run @isomer//tools/android/apksim_insets -- --out ../.ci/apksim-insets \
  --apk-target //isomer/android/insets_probe_android_application:insets_probe_android_application_apk
```

## Gestures

`tools/android/apksim_gestures` sends real touches to the renderer's own
Compose nodes (`examples/isomer/tests/android_gestures`): a drag in a view that
the app moves back to its place under the finger must still end as a drag, one
the system takes must be cancelled, and a view at rest must let a tap through
to the button behind it. `tools/ci/container_build.sh pr` runs it.

```sh
cd examples
bazel run @isomer//tools/android/apksim_gestures -- --out ../.ci/apksim-gestures \
  --apk-target //isomer/tests/android_gestures:gestures_apk
```
